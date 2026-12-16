import Foundation

/// Starts and stops recording by itself (M5 "automatic start"), so a drive needs no touch:
/// recording starts once the phone is on the mount and the car is moving, and stops when parked.
///
/// - **On the mount**: landscape with the camera near level (pitch and roll from gravity, as
///   `Geometry` gives them) and, by default, charging. A phone in a pocket, flat on a seat or held
///   in portrait is not on the mount.
/// - **Start**: on the mount and above 10 km/h (GPS) for 3 s.
/// - **Stop**: standing still for 3 min (a long red light or a queue is shorter than that); or
///   standing still with the charger cut for 15 s (most cars cut USB power with the ignition);
///   or taken off the mount for 10 s while slow.
/// - **Manual stop wins**: after the driver stops a recording by hand, it doesn't restart until
///   the car has stood still or the phone has left the mount.
///
/// Fed once a second by the recorder; it only decides, the recorder starts and stops.
public struct AutoRecorder: Sendable {
    public struct Config: Sendable {
        /// m/s.
        public var startSpeed = 10 / 3.6
        public var startAfter = 3.0
        /// Below this (m/s) the car is standing (GPS reads up to ~1 km/h when still).
        public var standingSpeed = 2 / 3.6
        public var parkedAfter = 180.0
        public var unpluggedAfter = 15.0
        public var offMountAfter = 10.0
        /// Radians: the camera within this of level (pitch) and upright (roll).
        public var maxPitch = 25 * Double.pi / 180
        public var maxRoll = 20 * Double.pi / 180
        public var requireCharging = true
        /// A GPS fix older than this (s) gives no speed.
        public var maxFixAge = 3.0
        public init() {}
    }

    public struct Input: Sendable {
        public var t: Double
        /// GPS speed (m/s) and the fix's time; nil when there is no fix.
        public var speed: Double?
        public var fixTime: Double?
        /// Camera pitch and roll (rad); nil when there is no motion data.
        public var pitch: Double?
        public var roll: Double?
        /// nil when unknown (Simulator).
        public var charging: Bool?

        public init(t: Double, speed: Double?, fixTime: Double?, pitch: Double?, roll: Double?, charging: Bool?) {
            self.t = t
            self.speed = speed
            self.fixTime = fixTime
            self.pitch = pitch
            self.roll = roll
            self.charging = charging
        }
    }

    public enum Action: Sendable, Equatable {
        case none
        case start
        case stop(StopReason)
    }

    public enum StopReason: String, Sendable {
        case parked, unplugged, offMount
    }

    /// What the driver should see while auto mode is on.
    public enum Status: Sendable, Equatable {
        case needsMount
        case needsCharger
        case waitingToMove
        /// Stopped by hand: waits for a stop before starting again.
        case pausedByDriver
        case recording
        /// Standing still while recording: stops in `seconds` unless the car moves.
        case stoppingIn(seconds: Int)
    }

    public var config: Config
    public private(set) var status: Status = .needsMount

    private var movingSince: Double?
    private var standingSince: Double?
    private var unpluggedSince: Double?
    private var offMountSince: Double?
    private var pausedByDriver = false

    public init(config: Config = Config()) {
        self.config = config
    }

    /// The driver stopped the recording by hand.
    public mutating func driverStopped() {
        pausedByDriver = true
        movingSince = nil
    }

    /// - Parameter recording: whether a recording is running now (started by hand or by this).
    public mutating func update(_ i: Input, recording: Bool) -> Action {
        let c = config
        let speed: Double? = {
            guard let s = i.speed, s >= 0, let ft = i.fixTime, i.t - ft <= c.maxFixAge else { return nil }
            return s
        }()
        let level = i.pitch.map { abs($0) <= c.maxPitch } ?? false
        let upright = i.roll.map { abs($0) <= c.maxRoll } ?? false
        let charged = !c.requireCharging || i.charging != false
        let mounted = level && upright && charged
        let standing = speed.map { $0 < c.standingSpeed } ?? false
        let slow = speed.map { $0 < c.startSpeed } ?? true

        func since(_ v: inout Double?, _ on: Bool) -> Double {
            if on { if v == nil { v = i.t } } else { v = nil }
            return v.map { i.t - $0 } ?? 0
        }
        let moving = since(&movingSince, mounted && (speed ?? 0) > c.startSpeed)
        let stood = since(&standingSince, standing)
        let unplugged = since(&unpluggedSince, c.requireCharging && i.charging == false && standing)
        let offMount = since(&offMountSince, !(level && upright) && slow)

        // A stop, or the phone leaving the mount, ends the driver's pause.
        if pausedByDriver, stood >= 3 || offMount >= 3 { pausedByDriver = false }

        var stopped: StopReason?
        if recording {
            if unpluggedSince != nil, unplugged >= c.unpluggedAfter { stopped = .unplugged }
            else if offMountSince != nil, offMount >= c.offMountAfter { stopped = .offMount }
            else if standingSince != nil, stood >= c.parkedAfter { stopped = .parked }
        }
        if let stopped {
            standingSince = nil
            unpluggedSince = nil
            offMountSince = nil
            movingSince = nil
            status = idleStatus(levelAndUpright: level && upright, charged: charged)
            return .stop(stopped)
        }
        if recording {
            if standingSince != nil, stood >= 10 {
                var left = c.parkedAfter - stood
                if unpluggedSince != nil { left = min(left, c.unpluggedAfter - unplugged) }
                status = .stoppingIn(seconds: Int(left.rounded(.up)))
            } else {
                status = .recording
            }
            return .none
        }

        status = idleStatus(levelAndUpright: level && upright, charged: charged)
        if status == .waitingToMove, movingSince != nil, moving >= c.startAfter {
            movingSince = nil
            status = .recording
            return .start
        }
        return .none
    }

    private func idleStatus(levelAndUpright: Bool, charged: Bool) -> Status {
        if !levelAndUpright { return .needsMount }
        if !charged { return .needsCharger }
        if pausedByDriver { return .pausedByDriver }
        return .waitingToMove
    }
}
