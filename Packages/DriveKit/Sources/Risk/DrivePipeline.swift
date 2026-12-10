import DriveCore
import Foundation
import Tracking
import WorldModel

/// Everything after the detector, in one value: tracker → world model → risk rules → alerts.
/// Used the same way live, in replay on the phone, and by `ida-replay` on the Mac.
public struct DrivePipeline: Sendable {
    public struct Output: Sendable {
        public var snapshot: WorldSnapshot
        public var hazards: [Hazard]
        public var alerts: AlertState
        public var events: [AlertEvent]
        /// Speed limit, confirmed signs, the light ahead (M3).
        public var road: RoadState
    }

    public var tracker: ByteTracker
    public var world: WorldModel
    public var rules: RiskRules
    public var roadTracker: RoadTracker
    public var roadRules: RoadRules
    public var alerts: AlertEngine
    public var car: CarProfile

    public init(car: CarProfile) {
        self.car = car
        tracker = ByteTracker()
        world = WorldModel(config: .init(car: car))
        rules = RiskRules()
        roadTracker = RoadTracker()
        roadRules = RoadRules()
        alerts = AlertEngine()
    }

    /// Forgets tracks, signs and alerts; keeps the speed limit.
    public mutating func reset() {
        tracker.reset()
        world.reset()
        roadTracker.reset()
        alerts.reset()
    }

    /// Reset that also forgets the speed limit and road type (a replay seek: signs passed or
    /// skipped no longer tell what applies here).
    public mutating func clear() {
        reset()
        roadTracker.clear()
    }

    /// Processes one analysed frame. `ego.t` should equal `frame.t`; `road` is the same frame's
    /// lanes, lights and signs when the road models ran.
    public mutating func process(_ frame: DetectionFrame, road: RoadFrame? = nil, ego: EgoState,
                                 intrinsics k: CameraIntrinsics) -> Output {
        if let last = tracker.lastTime, frame.t < last || frame.t - last > tracker.config.resetGap {
            reset()
            // Back in time is a replay seek: the limit read later in the drive doesn't hold here.
            if frame.t < last { roadTracker.clear() }
        }
        var frame = frame
        let horizon = Geometry.horizonRow(pitch: ego.pitch, intrinsics: k) / Double(k.height)
        frame.det.removeAll { Self.isOwnCar($0, horizon: horizon) }
        let tracks = tracker.update(frame)
        let snapshot = world.update(tracks: tracks, ego: ego, intrinsics: k, road: road)
        let roadState = roadTracker.update(road, t: frame.t, intrinsics: k, speed: ego.speed,
                                           horizon: horizon)
        let hazards = rules.evaluate(snapshot, car: car) + roadRules.evaluate(roadState, world: snapshot, car: car)
        let (state, events) = alerts.update(hazards, at: frame.t)
        return Output(snapshot: snapshot, hazards: hazards, alerts: state, events: events, road: roadState)
    }
}

extension DrivePipeline {
    /// Our own bonnet or dashboard, which the detector sees as a car or train across the bottom of
    /// the image. A real vehicle right in front is as wide, but it is taller than the camera, so
    /// its top is above the horizon. (A box as wide as the image may start a little higher.)
    static func isOwnCar(_ d: Detection, horizon: Double) -> Bool {
        switch d.cls {
        case .car, .truck, .bus, .train: d.y + d.h > 0.85 && ((d.w > 0.5 && d.y > horizon + 0.05) || (d.w > 0.95 && d.y > horizon - 0.06))
        default: false
        }
    }
}

/// Builds the ego state from the latest sensor samples (live or replay).
public enum EgoEstimator {
    /// - Parameters:
    ///   - location: latest GPS fix (speed < 0 means unknown).
    ///   - recentMotion: motion samples from the last ~0.3 s (yaw rate is averaged over them).
    ///   - fallbackPitch: calibrated pitch, used when there is no motion data.
    public static func ego(at t: Double, location: LocationSample?, recentMotion: [MotionSample],
                           fallbackPitch: Double) -> EgoState {
        var speed: Double?
        if let loc = location, loc.speed >= 0, t - loc.t < 3 { speed = loc.speed }
        let yaw = recentMotion.isEmpty ? 0
            : recentMotion.map { EgoState.yawRate(deviceRotation: $0.rotationRate) }.reduce(0, +) / Double(recentMotion.count)
        let pitch = recentMotion.last.map { Geometry.pitch(deviceGravity: $0.gravity) } ?? fallbackPitch
        // In this mount Core Motion's user acceleration z is positive when the car speeds up:
        // measured against GPS speed changes on the first real drives (correlation 0.94).
        let accel = recentMotion.isEmpty ? nil
            : 9.81 * recentMotion.map(\.az).reduce(0, +) / Double(recentMotion.count)
        return EgoState(t: t, speed: speed, yawRate: yaw, pitch: pitch, accel: accel)
    }
}
