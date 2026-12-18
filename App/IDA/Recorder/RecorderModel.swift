import CoreLocation
import AVFoundation
import Capture
import DriveCore
import Foundation
import Link
import Observation
import os
import Perception
import Recording
import Risk
import WorldModel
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
        case idle, preparing, ready, starting, recording, finishing
        case unavailable(String)
        case failed(String)
    }

    private(set) var phase: Phase = .idle {
        didSet {
            switch phase {
            case .failed(let m), .unavailable(let m): if phase != oldValue { DiagnosticsLog.shared.record(.error, m) }
            default: break
            }
        }
    }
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
    /// True in daylight, from the camera's exposure (drives the day/night theme).
    private(set) var isDay = false
    /// Automatic start and stop (M5): records when the car moves with the phone on the mount,
    /// stops when parked. nil when off.
    private(set) var autoStatus: AutoRecorder.Status?
    private var auto = AutoRecorder()
    private var autoTarget: (root: URL, car: CarProfile)?
    /// The phone's media volume (0–1), which is what alert sounds play at. iOS doesn't let an
    /// app raise it, so the recorder warns when it is low instead.
    private(set) var volume: Float = 1

    /// Object detection on the live camera (M1).
    let perception = PerceptionModel()
    /// Tracking, distances, risk and alerts on top of the detections (M2).
    let drive = DriveModel()

    let camera = CameraSource()
    private let locationSource = LocationSource()
    private let motionSource = MotionSource()
    private let headingSource = HeadingSource()
    private let active = ActiveRecorder()
    /// Opening the files and the video encoder, between the tap and the first recorded frame.
    private var startTask: Task<Void, Never>?
    private var clock = ClockReference.current()
    private var timer: Timer?
    private var cameraReady = false
    private let daylight = OSAllocatedUnfairLock(initialState: DaylightEstimator(isDay: false))
    private let motionHistory = MotionHistory()
    private var standstill = StandstillDetector()
    /// When detection (or the camera) stopped delivering while recording; logged once per stall.
    private var stall: (detection: Double?, camera: Double?) = (nil, nil)
    /// The phone is hot: the 3D view and the map (both drawn by the graphics chip all the time) are
    /// put away until it has cooled down. Recording, detection and alerts go on.
    private(set) var savesPower = false

    #if targetEnvironment(simulator)
    /// Launch argument that shows the recorder as on a phone (no picture), to check its layout.
    static let fakeCamera = ProcessInfo.processInfo.arguments.contains("-fake-camera")
    /// Launch argument that pretends the phone is hot, to check what the screen shows then.
    static let fakeHot = ProcessInfo.processInfo.arguments.contains("-fake-hot")
    /// Simulator: day colours, to check the day theme.
    static let fakeDay = ProcessInfo.processInfo.arguments.contains("-fake-day")
    #endif

    var isRecording: Bool { phase == .recording }
    var cameraAvailable: Bool { cameraReady }

    /// Asks for permissions, configures the camera and starts all sensors (not recording yet).
    func prepare(car: CarProfile) async {
        guard phase == .idle else { return }
        phase = .preparing
        drive.configure(car: car)
        DeviceStatus.enableBatteryMonitoring()
        clock = ClockReference.current()
        startSensors()
        startTimer()
        let active = self.active
        perception.onResult = { [weak self] frame, road in
            active.current?.log(frame)
            if let road { active.current?.log(road) }
            self?.runDrivePipeline(frame, road: road)
        }
        perception.rates = .live(thermal: DeviceStatus.thermal, standing: false)
        await perception.start()

        #if targetEnvironment(simulator)
        if Self.fakeCamera {
            cameraReady = true
            phase = .ready
            // The tilt moves all the time on a real phone, and redraws the HUD.
            Task { [weak self] in
                while let self, self.cameraReady, !Task.isCancelled {
                    self.pitch = 0.02 * sin(HostClock.now())
                    self.hasMotion = true
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            return
        }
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
        let frameCount = QueueCounter()
        let inlet = perception.inlet
        let daylight = self.daylight
        let video = PhoneLink.shared.video
        camera.onFrame = { [weak self] frame in
            // Camera queue. Perception gets the frame first: it only keeps the latest one, so this
            // never blocks recording.
            inlet.submit(FrameInput(pixelBuffer: frame.pixelBuffer, t: frame.hostTime))
            // To the iPad, when one is connected (the encoder drops frames rather than wait).
            video.submit(frame.pixelBuffer, t: frame.hostTime)
            if let recorder = active.current {
                recorder.submitFrame(frame.pixelBuffer, presentationTime: frame.presentationTime,
                                     hostTime: frame.hostTime, exposure: frame.exposure, iso: frame.iso,
                                     lens: frame.lens, intrinsics: frame.intrinsics) { _ in
                    // The video can't go on (disk full, encoder lost): save what there is and say so.
                    Task { @MainActor in await self?.stopRecording() }
                }
            }
            let n = frameCount.next()
            if n % 30 == 1, let k = frame.intrinsics {
                Task { @MainActor in self?.intrinsics = k }
            }
            if n % 3 == 0 {  // 10 readings a second (the estimator's smoothing assumes this)
                let (was, day) = daylight.withLock { est in (est.isDay, est.update(exposure: frame.exposure, iso: frame.iso)) }
                if day != was { Task { @MainActor in self?.isDay = day } }
            }
        }
        camera.start()
        camera.focusFar()
        cameraReady = true
        phase = .ready
        #endif
    }

    /// The drive so far for the map: a point every 5 m, the last ~10 km.
    private(set) var trail: [CLLocationCoordinate2D] = []

    private func extendTrail(_ s: LocationSample) {
        guard s.hAcc >= 0, s.hAcc < 30 else { return }
        let p = CLLocationCoordinate2D(latitude: s.lat, longitude: s.lon)
        if let last = trail.last,
           CLLocation(latitude: last.latitude, longitude: last.longitude)
               .distance(from: CLLocation(latitude: p.latitude, longitude: p.longitude)) < 5 { return }
        trail.append(p)
        if trail.count > 2000 { trail.removeFirst(trail.count - 2000) }
    }

    /// The first focus may have been set on a garage wall: do it once more on the open road.
    private var focusedOnTheRoad = false
    private func refocusOnTheRoad(speed: Double) {
        guard !focusedOnTheRoad, cameraReady, speed > 20 / 3.6 else { return }
        focusedOnTheRoad = true
        camera.focusFar()
    }

    private func startSensors() {
        let active = self.active
        locationSource.start(clock: clock) { [weak self] sample in
            active.current?.log(sample)
            Task { @MainActor in
                self?.location = sample
                self?.refocusOnTheRoad(speed: sample.speed)
                self?.extendTrail(sample)
            }
        }
        let n = QueueCounter()
        let history = motionHistory
        motionSource.start { [weak self] sample in
            active.current?.log(sample)
            history.append(sample)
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

    /// Detections → tracks → world → alerts. Ego speed comes from GPS, yaw rate and pitch from the
    /// last 0.3 s of motion, intrinsics from the camera.
    private func runDrivePipeline(_ frame: DetectionFrame, road: RoadFrame?) {
        guard let k = intrinsics ?? camera.cameraInfo.map(RecorderView.fallbackIntrinsics) else { return }
        let ego = EgoEstimator.ego(at: frame.t, location: location, recentMotion: motionHistory.recent(until: frame.t),
                                   fallbackPitch: drive.car.pitch, daylight: daylight.withLock { $0.isDay })
        let out = drive.process(frame, road: road, ego: ego, roll: roll, intrinsics: k)
        PhoneLink.shared.publish(t: frame.t, drive: drive, status: linkStatus)
        if let recorder = active.current {
            recorder.log(TracksFrame(out.snapshot), stream: SessionLayout.tracks)
            for e in out.events { recorder.log(e, stream: SessionLayout.alerts) }
        }
    }

    /// Phone and drive status for the iPad's HUD.
    private var linkStatus: LinkStatus {
        LinkStatus(carId: drive.car.id, carName: drive.car.name, recording: isRecording, live: true,
                   speed: location.map(\.speed).flatMap { $0 >= 0 ? $0 : nil },
                   course: headingDegrees ?? location.flatMap { $0.course >= 0 ? $0.course : nil },
                   latitude: location?.lat, longitude: location?.lon, thermal: thermal,
                   battery: battery.level >= 0 ? battery.level : nil, charging: battery.level >= 0 ? battery.charging : nil,
                   intrinsics: intrinsics, daylight: isDay)
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        thermal = DeviceStatus.thermal
        #if targetEnvironment(simulator)
        if Self.fakeHot { thermal = .serious }
        if Self.fakeDay { isDay = true }
        #endif
        // Off at "serious", back on only at "nominal", so the panel doesn't come and go.
        if thermal >= .serious { savesPower = true } else if thermal == .nominal { savesPower = false }
        PhoneLink.shared.video.setEvery(thermal >= .serious ? 2 : 1)
        perception.rates = .live(thermal: thermal, standing: standstill.update(location, at: HostClock.now()))
        battery = DeviceStatus.battery
        freeBytes = DiskSpace.free()
        volume = AVAudioSession.sharedInstance().outputVolume
        if cameraReady {
            let s = camera.stats()
            fps = s.fps
            framesDropped = s.dropped
        }
        perception.refreshPerf()
        watchForStalls()
        if let recorder = active.current {
            if perception.isReady && perception.enabled {
                let p = perception.perf
                recorder.log(PerfSample(t: HostClock.now(), cameraFps: fps, detectFps: p.detectFps,
                                        inferMsP50: p.inferMsP50, inferMsP95: p.inferMsP95,
                                        latencyMsP50: p.latencyMsP50, latencyMsP95: p.latencyMsP95,
                                        skipped: perception.skipped, thermal: thermal,
                                        targetFps: perception.rates.detect,
                                        memoryMb: MemoryUsage.footprintMB(),
                                        memoryAvailableMb: MemoryUsage.availableMB()))
            }
            framesWritten = recorder.framesWritten
            recorder.log(DeviceSample(t: HostClock.now(), thermal: thermal, battery: battery.level,
                                      charging: battery.charging, fps: fps, framesWritten: framesWritten,
                                      framesDropped: framesDropped + recorder.framesSkipped, freeBytes: freeBytes))
        }
        autoTick()
    }

    // MARK: - Recording

    func toggleRecording(root: URL, car: CarProfile) async {
        if isRecording {
            if autoStatus != nil { auto.driverStopped() }
            await stopRecording()
        } else {
            startRecording(root: root, car: car)
        }
    }

    /// Turns automatic start and stop on or off. While on, the screen doesn't lock: the phone
    /// waits on the mount with the recorder open (iOS doesn't let an app use the camera from the
    /// background).
    func setAuto(_ on: Bool, root: URL, car: CarProfile) {
        autoTarget = on ? (root, car) : nil
        auto = AutoRecorder()
        #if targetEnvironment(simulator)
        auto.config.requireCharging = false  // the Simulator has no battery
        #endif
        autoStatus = on ? .needsMount : nil
        if on { UIApplication.shared.isIdleTimerDisabled = true }
    }

    private func autoTick() {
        guard let target = autoTarget, cameraReady else { return }
        let battery = DeviceStatus.battery
        let input = AutoRecorder.Input(t: HostClock.now(), speed: location?.speed, fixTime: location?.t,
                                       pitch: hasMotion ? pitch : nil, roll: hasMotion ? roll : nil,
                                       charging: battery.level < 0 ? nil : battery.charging)
        let action = auto.update(input, recording: isRecording)
        autoStatus = auto.status
        switch action {
        case .start where phase == .ready:
            startRecording(root: target.root, car: target.car)
        case .stop:
            Task { await stopRecording() }
        default:
            break
        }
    }

    func startRecording(root: URL, car: CarProfile) {
        guard phase == .ready, active.current == nil else { return }
        var info = camera.cameraInfo
        info?.intrinsics = intrinsics
        let meta = SessionMeta(sessionId: "", created: Date(), appVersion: DeviceInfo.appVersion,
                               deviceModel: DeviceInfo.modelIdentifier, osVersion: DeviceInfo.systemVersion,
                               car: car, camera: info, clock: clock)
        phase = .starting
        // Starting the video encoder can take seconds (6 s on 18 Dec 2026, the first recording after an iOS
        // update). Off the main and camera queues, detection and the screen go on meanwhile.
        startTask = Task {
            do {
                let (recorder, took) = try await Task.detached(priority: .userInitiated) {
                    let r = try SessionRecorder(root: root, meta: meta, videoSettings: .hd1080)
                    r.onSlowWrite = { s in
                        Task { @MainActor in
                            DiagnosticsLog.shared.record(.stall, String(format: "Video writing held up for %.1f s", s))
                        }
                    }
                    return (r, try await r.prepare())
                }.value
                DiagnosticsLog.shared.session = recorder.folder.lastPathComponent
                if took > 0.5 {
                    DiagnosticsLog.shared.record(.launch, String(format: "Video encoder took %.1f s to start", took))
                }
                recordingStart = Date()
                framesWritten = 0
                phase = .recording
                UIApplication.shared.isIdleTimerDisabled = true
                active.set(recorder)
            } catch {
                phase = .failed("Could not start recording: \(error.localizedDescription)")
            }
            startTask = nil
        }
    }

    func stopRecording() async {
        guard let recorder = active.current else { return }
        phase = .finishing
        active.set(nil)
        // Wait for any frame being handed over on the camera queue; `finish` writes those still waiting.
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
        DiagnosticsLog.shared.session = nil
        stall = (nil, nil)
    }

    /// M6 "the pipeline never stops": while recording, notes in the diagnostics log when detection
    /// or the camera has delivered nothing for 3 s, and how long it lasted once it is back.
    private func watchForStalls() {
        let now = HostClock.now()
        guard active.current != nil else { return }
        if perception.isReady, perception.enabled, perception.latestArrival > 0 {
            let quiet = now - perception.latestArrival
            if quiet > 3, stall.detection == nil {
                stall.detection = perception.latestArrival
                DiagnosticsLog.shared.record(.stall, "Detection stopped (no result for 3 s)")
            } else if quiet < 1, let since = stall.detection {
                stall.detection = nil
                DiagnosticsLog.shared.record(.stall, "Detection back after \(Int(now - since)) s")
            }
        }
        if fps < 0.5, stall.camera == nil, let start = recordingStart, Date().timeIntervalSince(start) > 3 {
            stall.camera = now
            DiagnosticsLog.shared.record(.stall, "Camera stopped delivering frames")
        } else if fps >= 0.5, let since = stall.camera {
            stall.camera = nil
            DiagnosticsLog.shared.record(.stall, "Camera back after \(Int(now - since)) s")
        }
    }

    /// The app left the screen: iOS stops the camera and may close the app, so save the recording now.
    /// A background task asks iOS for a few more seconds to finish the file.
    func saveBeforeBackground() async {
        guard isRecording || phase == .starting else { return }
        let app = UIApplication.shared
        var id = UIBackgroundTaskIdentifier.invalid
        id = app.beginBackgroundTask(withName: "Save drive") {
            app.endBackgroundTask(id)
            id = .invalid
        }
        await startTask?.value
        await stopRecording()
        if id != .invalid { app.endBackgroundTask(id) }
    }

    /// Stops everything (leaving the screen). Finishes a running recording first.
    func shutdown() async {
        await startTask?.value
        if isRecording { await stopRecording() }
        timer?.invalidate()
        timer = nil
        camera.stop()
        perception.stop()
        drive.reset()
        motionHistory.clear()
        locationSource.stop()
        motionSource.stop()
        headingSource.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        cameraReady = false
        phase = .idle
    }
}
