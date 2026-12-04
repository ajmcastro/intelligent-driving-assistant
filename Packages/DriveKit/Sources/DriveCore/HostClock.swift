import Darwin
import Foundation

/// The single clock every sample in a session is stamped with.
///
/// "Host time" is `mach_absolute_time` in seconds: the same base as `CMClockGetHostTimeClock`
/// (camera frames) and `CMDeviceMotion.timestamp` (motion). It never jumps when the wall clock
/// changes, which makes it safe for synchronising streams.
public enum HostClock {
    private static let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000_000
    }()

    /// Current host time in seconds.
    public static func now() -> Double {
        Double(mach_absolute_time()) * secondsPerTick
    }

    /// Converts raw `mach_absolute_time` ticks to host seconds.
    public static func seconds(fromTicks ticks: UInt64) -> Double {
        Double(ticks) * secondsPerTick
    }

    /// Offset to convert host time to Unix wall-clock time: `wall = host + offset`.
    public static func wallMinusHostOffset() -> Double {
        Date().timeIntervalSince1970 - now()
    }
}

/// Reference stored in each session so wall-clock timestamps (e.g. GPS fixes) can be mapped to
/// host time and back.
public struct ClockReference: Codable, Sendable, Equatable {
    /// `wall_seconds = host_seconds + wallMinusHost`
    public var wallMinusHost: Double

    public init(wallMinusHost: Double) {
        self.wallMinusHost = wallMinusHost
    }

    public static func current() -> ClockReference {
        ClockReference(wallMinusHost: HostClock.wallMinusHostOffset())
    }

    public func hostTime(fromWall wall: Double) -> Double { wall - wallMinusHost }
    public func wallTime(fromHost host: Double) -> Double { host + wallMinusHost }
}
