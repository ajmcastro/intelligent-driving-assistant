import AVFoundation
import Capture
import DriveCore
import Foundation
import Observation
import os
import Recording
import UIKit

/// Holds the active recorder so the camera queue and sensor queues can reach it safely.
final class ActiveRecorder: Sendable {
    private let lock = OSAllocatedUnfairLock<SessionRecorder?>(initialState: nil)
    var current: SessionRecorder? { lock.withLock { $0 } }
    func set(_ r: SessionRecorder?) { lock.withLock { $0 = r } }
}

/// A counter used from one serial queue (camera or motion), hence `@unchecked Sendable`.
final class QueueCounter: @unchecked Sendable {
    private var value = 0
    func next() -> Int {
        value += 1
        return value
    }
}

/// Runs the camera and sensors, shows live values, and records sessions.
///
/// Swift note: `@Observable` makes SwiftUI redraw when these properties change; `@MainActor` keeps
/// them on the main thread. Sensor callbacks arrive on background queues and hop to the main actor
/// (throttled) to update what the screen shows.
@Observable
@MainActor
final class RecorderModel {
    enum Phase: Equatable {
        case idle, preparing, ready, recording, finishing
        case unavailable(String)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var location: LocationSample?
    private(set) var headingDegrees: Double?
    private(set) var pitch: Double = 0
    private(set) var roll: Double = 0
    private(set) var hasMotion = false
    private(set) var intrinsics: CameraIntrinsics?
    private(set) var fps: Double = 0
    private(set) var framesDropped = 0
    private(set) var framesWritten = 0
    private(set) var thermal: ThermalLevel = .nominal
    private(set) var battery: (level: Double, charging: Bool) = (-1, false)
    private(set) var freeBytes: Int64 = -1
    private(set) var recordingStart: Date?
    private(set) var lastSession: URL?

    let camera = CameraSource()
    private let locationSource = LocationSource()
    private let motionSource = MotionSource()
    private let headingSource = HeadingSource()
    private let active = ActiveRecorder()
    private var clock = ClockReference.current()
    private var timer: Timer?
    private var cameraReady = false

    var isRecording: Bool { phase == .recording }
    var cameraAvailable: Bool { cameraReady }

    /// Asks for permissions, configures the camera and starts all sensors (not recording yet).
    func prepare() async {
        guard phase == .idle else { return }
        phase = .preparing
        DeviceStatus.enableBatteryMonitoring()
        clock = ClockReference.current()
        startSensors()
        startTimer()

        #if targetEnvironment(simulator)
        phase = .unavailable("The Simulator has no camera. Generate a demo drive in Sessions to try replay.")
        return
        #else
        guard await CameraSource.requestAccess() else {
            phase = .unavailable(CameraSource.CameraError.notAuthorized.localizedDescription)
            return
        }
        let camera = self.camera
        do {
            try await Task.detached(priority: .userInitiated) { try camera.configure() }.value
        } catch {
            phase = .unavailable(error.localizedDescription)
            return
        }
        let active = self.active
        let frameCount = QueueCounter()
        camera.onFrame = { [weak self] frame in
            // Camera queue.
            if let recorder = active.current {
                _ = try? recorder.appendFrame(frame.pixelBuffer, presentationTime: frame.presentationTime,
                                              hostTime: frame.hostTime, exposure: frame.exposure, iso: frame.iso,
                                              intrinsics: frame.intrinsics)
            }
            if frameCount.next() % 30 == 1, let k = frame.intrinsics {
                Task { @MainActor in self?.intrinsics = k }
            }
        }
        camera.start()
        cameraReady = true
        phase = .ready
        #endif
    }

    private func startSensors() {
        let active = self.active
        locationSource.start(clock: clock) { [weak self] sample in
            active.current?.log(sample)
            Task { @MainActor in self?.location = sample }
        }
        let n = QueueCounter()
        motionSource.start { [weak self] sample in
            active.current?.log(sample)
            if n.next() % 10 == 0 {  // 10 Hz is plenty for the screen
                let g = sample.gravity
                Task { @MainActor in
                    guard let self else { return }
                    // Light smoothing so the horizon does not shake.
                    self.pitch = self.pitch * 0.7 + Geometry.pitch(deviceGravity: g) * 0.3
                    self.roll = self.roll * 0.7 + Geometry.roll(deviceGravity: g) * 0.3
                    self.hasMotion = true
                }
            }
        }
        headingSource.start { [weak self] sample in
            active.current?.log(sample)
            Task { @MainActor in self?.headingDegrees = sample.trueHeading >= 0 ? sample.trueHeading : sample.magnetic }
        }
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        thermal = DeviceStatus.thermal
        battery = DeviceStatus.battery
        freeBytes = DiskSpace.free()
        if cameraReady {
            let s = camera.stats()
            fps = s.fps
            framesDropped = s.dropped
        }
        if let recorder = active.current {
            framesWritten = recorder.framesWritten
            recorder.log(DeviceSample(t: HostClock.now(), thermal: thermal, battery: battery.level,
                                      charging: battery.charging, fps: fps, framesWritten: framesWritten,
                                      framesDropped: framesDropped + recorder.framesSkipped, freeBytes: freeBytes))
        }
    }

    // MARK: - Recording

    func toggleRecording(root: URL, car: CarProfile) async {
        if isRecording { await stopRecording() } else { startRecording(root: root, car: car) }
    }

    func startRecording(root: URL, car: CarProfile) {
        guard phase == .ready, active.current == nil else { return }
        var info = camera.cameraInfo
        info?.intrinsics = intrinsics
        let meta = SessionMeta(sessionId: "", created: Date(), appVersion: DeviceInfo.appVersion,
                               deviceModel: DeviceInfo.modelIdentifier, osVersion: DeviceInfo.systemVersion,
                               car: car, camera: info, clock: clock)
        do {
            let recorder = try SessionRecorder(root: root, meta: meta, videoSettings: .hd1080)
            active.set(recorder)
            recordingStart = Date()
            framesWritten = 0
            phase = .recording
            UIApplication.shared.isIdleTimerDisabled = true
        } catch {
            phase = .failed("Could not start recording: \(error.localizedDescription)")
        }
    }

    func stopRecording() async {
        guard let recorder = active.current else { return }
        phase = .finishing
        active.set(nil)
        // Wait for any frame being appended on the camera queue to finish.
        let queue = camera.queue
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in queue.async { c.resume() } }
        do {
            try await recorder.finish()
            lastSession = recorder.folder
            phase = .ready
        } catch {
            phase = .failed("Saving the session failed: \(error.localizedDescription)")
        }
        recordingStart = nil
    }

    /// Stops everything (leaving the screen). Finishes a running recording first.
    func shutdown() async {
        if isRecording { await stopRecording() }
        timer?.invalidate()
        timer = nil
        camera.stop()
        locationSource.stop()
        motionSource.stop()
        headingSource.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        cameraReady = false
        phase = .idle
    }
}
