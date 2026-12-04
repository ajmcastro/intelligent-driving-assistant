import CoreLocation
import DriveCore
import Foundation
#if os(iOS)
import CoreMotion
import UIKit
#endif

#if os(iOS)
/// GPS updates tuned for driving.
public final class LocationSource: @unchecked Sendable {
    private var task: Task<Void, Never>?

    public init() {}

    /// Starts updates. `handler` runs on a background task for every fix.
    /// The first start shows the "allow location" prompt.
    public func start(clock: ClockReference, handler: @escaping @Sendable (LocationSample) -> Void) {
        stop()
        task = Task.detached(priority: .userInitiated) {
            // Keeps "when in use" authorisation alive while updates run (and asks for it if needed).
            let serviceSession = CLServiceSession(authorization: .whenInUse)
            defer { serviceSession.invalidate() }
            do {
                for try await update in CLLocationUpdate.liveUpdates(.automotiveNavigation) {
                    if Task.isCancelled { break }
                    guard let loc = update.location else { continue }
                    handler(LocationSample(location: loc, clock: clock))
                }
            } catch {
                // Updates end on cancellation or when location is unavailable.
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }
}
#endif

extension LocationSample {
    public init(location loc: CLLocation, clock: ClockReference) {
        let wall = loc.timestamp.timeIntervalSince1970
        self.init(t: clock.hostTime(fromWall: wall), wall: wall,
                  lat: loc.coordinate.latitude, lon: loc.coordinate.longitude, alt: loc.altitude,
                  hAcc: loc.horizontalAccuracy, vAcc: loc.verticalAccuracy,
                  speed: loc.speed, speedAcc: loc.speedAccuracy,
                  course: loc.course, courseAcc: loc.courseAccuracy)
    }
}

#if os(iOS)
/// Device motion at 100 Hz (attitude, gravity, user acceleration, rotation rate).
public final class MotionSource: @unchecked Sendable {
    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "ida.motion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()

    public init() {}

    public var isAvailable: Bool { manager.isDeviceMotionAvailable }

    public func start(rate: Double = 100, handler: @escaping @Sendable (MotionSample) -> Void) {
        guard manager.isDeviceMotionAvailable else { return }
        manager.deviceMotionUpdateInterval = 1 / rate
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue) { motion, _ in
            guard let m = motion else { return }
            let q = m.attitude.quaternion
            handler(MotionSample(
                t: m.timestamp, qx: q.x, qy: q.y, qz: q.z, qw: q.w,
                gx: m.gravity.x, gy: m.gravity.y, gz: m.gravity.z,
                ax: m.userAcceleration.x, ay: m.userAcceleration.y, az: m.userAcceleration.z,
                rx: m.rotationRate.x, ry: m.rotationRate.y, rz: m.rotationRate.z))
        }
    }

    public func stop() { manager.stopDeviceMotionUpdates() }
}

/// Compass heading, with the device orientation set to the windshield mount (landscape, top left).
@MainActor
public final class HeadingSource: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var handler: (@Sendable (HeadingSample) -> Void)?

    public override init() {
        super.init()
        manager.delegate = self
        manager.headingFilter = 1
        // CLDeviceOrientation.landscapeLeft = top edge to the left, as on the mount.
        manager.headingOrientation = .landscapeLeft
    }

    public func start(handler: @escaping @Sendable (HeadingSample) -> Void) {
        guard CLLocationManager.headingAvailable() else { return }
        self.handler = handler
        manager.startUpdatingHeading()
    }

    public func stop() {
        manager.stopUpdatingHeading()
        handler = nil
    }

    nonisolated public func locationManager(_ manager: CLLocationManager, didUpdateHeading h: CLHeading) {
        // CLHeading.timestamp is wall-clock; stamp with host time on arrival instead.
        let sample = HeadingSample(t: HostClock.now(), magnetic: h.magneticHeading,
                                   trueHeading: h.trueHeading, accuracy: h.headingAccuracy)
        MainActor.assumeIsolated { handler?(sample) }
    }
}

/// Thermal state, battery and disk space.
@MainActor
public enum DeviceStatus {
    public static func enableBatteryMonitoring() {
        UIDevice.current.isBatteryMonitoringEnabled = true
    }

    public static var thermal: ThermalLevel { ThermalLevel(ProcessInfo.processInfo.thermalState) }

    public static var battery: (level: Double, charging: Bool) {
        let d = UIDevice.current
        let level = d.batteryLevel >= 0 ? Double(d.batteryLevel) : -1
        return (level, d.batteryState == .charging || d.batteryState == .full)
    }
}
#endif

extension ThermalLevel {
    public init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .serious
        }
    }
}
