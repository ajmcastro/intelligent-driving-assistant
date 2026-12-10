import Foundation

/// How often each model runs, chosen from the phone's heat and whether the car is moving.
///
/// On the first drives everything ran on every camera frame (30 fps) and the phone reached
/// "serious" after 10 minutes. The lane model costs about three times as much per run as the object
/// detector, and lane lines hardly change within a tenth of a second, so it is slowed down most.
public struct AnalysisRates: Sendable, Equatable {
    /// Frames analysed per second (object detector, tracking, traffic lights, alerts).
    public var detect: Double
    /// Lane-model and sign-detector runs per second.
    public var lanes: Double
    public var signs: Double

    public init(detect: Double, lanes: Double, signs: Double) {
        self.detect = detect
        self.lanes = lanes
        self.signs = signs
    }

    /// Every frame, signs five times a second: replay and offline runs.
    public static let full = AnalysisRates(detect: .infinity, lanes: .infinity, signs: 5)

    public static func live(thermal: ThermalLevel, standing: Bool) -> AnalysisRates {
        let r = switch thermal {
        case .nominal: AnalysisRates(detect: 20, lanes: 10, signs: 4)
        case .fair: AnalysisRates(detect: 20, lanes: 7.5, signs: 3)
        case .serious: AnalysisRates(detect: 15, lanes: 5, signs: 2)
        case .critical: AnalysisRates(detect: 10, lanes: 3, signs: 1)
        }
        // Waiting at a light or in a queue: enough to see the light change and the car ahead go.
        return standing ? AnalysisRates(detect: min(r.detect, 10), lanes: min(r.lanes, 2), signs: 1) : r
    }
}

/// Picks frames so that work runs at a given rate on average, whatever rate frames arrive at.
public struct Pacer: Sendable {
    private var next = -Double.infinity
    private var last = -Double.infinity

    public init() {}

    /// - Returns: true when the frame at `t` (s) should be worked on.
    public mutating func due(_ t: Double, rate: Double) -> Bool {
        let interval = 1 / rate
        if t < last || next > t + interval { next = t }  // a seek, or the rate went up
        last = t
        guard t + 0.005 >= next else { return false }  // camera times jitter by a few ms
        next = max(next, t - interval) + interval
        return true
    }
}

/// Is the car standing still? Only with a fresh GPS speed near zero for a couple of seconds, so a
/// lost signal never slows the analysis down.
public struct StandstillDetector: Sendable {
    private var since: Double?

    public init() {}

    /// - Parameter location: the latest GPS fix.
    public mutating func update(_ location: LocationSample?, at t: Double) -> Bool {
        guard let l = location, l.speed >= 0, l.speed < 0.5, t - l.t < 3 else {
            since = nil
            return false
        }
        if since == nil || t < since! { since = t }
        return t - since! >= 2
    }
}
