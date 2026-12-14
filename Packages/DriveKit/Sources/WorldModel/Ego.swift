import DriveCore
import Foundation

/// What the car itself is doing, from the phone's sensors (and OBD in Part 2).
public struct EgoState: Sendable, Codable, Equatable {
    public var t: Double
    /// Speed over ground in m/s (GPS), nil when unknown.
    public var speed: Double?
    /// Turn rate in rad/s, positive = turning right (gyroscope, see `yawRate(deviceRotation:)`).
    public var yawRate: Double
    /// Camera pitch in rad (positive = looking down), from gravity or calibration.
    public var pitch: Double
    /// Forward acceleration in m/s² (negative = braking) from the accelerometer, nil when unknown.
    public var accel: Double?
    /// Daylight, from the camera's exposure (`DaylightEstimator`); nil when unknown. Cues that
    /// only work by day (brake lamps against tail lights) check it.
    public var daylight: Bool?

    public init(t: Double, speed: Double?, yawRate: Double = 0, pitch: Double, accel: Double? = nil,
                daylight: Bool? = nil) {
        self.daylight = daylight
        self.accel = accel
        self.t = t
        self.speed = speed
        self.yawRate = yawRate
        self.pitch = pitch
    }

    /// Yaw rate (positive = turning right) from Core Motion's device rotation rate, for the
    /// windshield mount (camera y = −device x, see `Geometry`). Turning right is a positive rotation
    /// about the camera's +y (down) axis, so yaw = −rx.
    ///
    /// Confirmed on the first real drives (10 Dec 2026) against the GPS course.
    public static func yawRate(deviceRotation r: Vector3) -> Double { -r.x }
}

/// The corridor the car will drive through if it keeps its current speed and turn rate
/// ("ego path"). Lanes replace this in M3 when visible.
public struct EgoPath: Sendable, Codable, Equatable {
    /// 1/turn radius in 1/m, positive = bending right.
    public var curvature: Double
    /// Half the corridor width in metres (half the car's width plus a margin).
    public var halfWidth: Double
    /// How far ahead the corridor is meaningful.
    public var length: Double
    /// Middle of the car relative to the camera (m, positive right), see `MountEstimator`.
    public var offset = 0.0

    public init(curvature: Double, halfWidth: Double, length: Double = 80) {
        self.curvature = curvature
        self.halfWidth = halfWidth
        self.length = length
    }

    /// Builds the corridor from speed and yaw rate. Below walking pace the curvature is not
    /// meaningful (division by a tiny speed), so the path is straight.
    public static func from(ego: EgoState, car: CarProfile, margin: Double = 0.25) -> EgoPath {
        let v = ego.speed ?? 0
        let k = v > 2 ? max(-0.15, min(0.15, ego.yawRate / v)) : 0
        return EgoPath(curvature: k, halfWidth: car.width / 2 + margin)
    }

    /// Lateral position (m, positive right) of the path centre at forward distance z (arc ≈ z²·k/2).
    public func centre(at z: Double) -> Double { offset + curvature * z * z / 2 }
}
