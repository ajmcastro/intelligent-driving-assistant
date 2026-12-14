import DriveCore
import Foundation

/// Which way a vehicle signals (M4): its turn signal on one side, or both (hazard lights).
public enum TurnSignal: String, Sendable, Codable, Equatable {
    case left, right, hazard
}

/// Finds a blinking lamp from one vehicle's amber readings over time (`AmberMeter`): most of the
/// reading's variation must be at turn-signal rates (1–2.5 Hz; cars blink at about 1.5 Hz).
public struct TurnSignalDetector: Sendable {
    public struct Config: Sendable {
        /// Seconds of readings looked at.
        public var window = 2.5
        /// At least this many readings over at least `minSpan` seconds.
        public var minSamples = 12
        public var minSpan = 1.8
        /// Blink band (Hz).
        public var band = 1.0...2.5
        /// Share of the variation that must be in the band.
        public var minBandShare = 0.7
        /// Smallest swing (standard deviation of the amber share) that counts: a lamp, not noise.
        public var minSwing = 0.006
        /// A signal found stays on this long (s) after the last time it was found.
        public var hold = 1.0
        /// A blink must be found again and again for this long (s) before it counts: one window
        /// that happens to look periodic (a brake lamp coming on, a passing reflection) doesn't.
        public var confirm = 0.5
        public init() {}
    }

    public var config = Config()
    private var readings: [(t: Double, left: Double, right: Double)] = []
    private var lastSeen: (left: Double, right: Double) = (-.infinity, -.infinity)
    /// Last window in which each side blinked, confirmed or not.
    private var lastFound: (left: Double, right: Double) = (-.infinity, -.infinity)
    /// Start of the current run of windows in which each side blinks.
    private var since: (left: Double, right: Double) = (.infinity, .infinity)

    public init(config: Config = Config()) {
        self.config = config
    }

    /// Adds one reading; returns the signal shown now.
    public mutating func add(t: Double, left: Double, right: Double) -> TurnSignal? {
        readings.removeAll { t - $0.t > config.window || $0.t > t }
        readings.append((t, left, right))
        if let first = readings.first, readings.count >= config.minSamples, t - first.t >= config.minSpan {
            let times = readings.map(\.t)
            let gap = config.hold
            if Self.blinks(times, readings.map(\.left), config) {
                if t - lastFound.left > gap { since.left = t }
                lastFound.left = t
                if t - since.left >= config.confirm { lastSeen.left = t }
            }
            if Self.blinks(times, readings.map(\.right), config) {
                if t - lastFound.right > gap { since.right = t }
                lastFound.right = t
                if t - since.right >= config.confirm { lastSeen.right = t }
            }
        }
        return state(at: t)
    }

    /// The signal at `t` without a new reading (the vehicle wasn't read this frame).
    public func state(at t: Double) -> TurnSignal? {
        let l = t - lastSeen.left <= config.hold, r = t - lastSeen.right <= config.hold
        return l && r ? .hazard : l ? .left : r ? .right : nil
    }

    /// Share of the variation of `values` (sampled at `times`, not evenly) at blink rates:
    /// a periodogram from 0.4 Hz to the Nyquist rate of the sampling, Hann-weighted.
    static func blinks(_ times: [Double], _ values: [Double], _ c: Config) -> Bool {
        let n = Double(values.count)
        let mean = values.reduce(0, +) / n
        let centred = values.map { $0 - mean }
        let swing = sqrt(centred.reduce(0) { $0 + $1 * $1 } / n)
        guard swing >= c.minSwing, let t0 = times.first, let t1 = times.last, t1 > t0 else { return false }
        let span = t1 - t0
        let nyquist = min(5, 0.5 * (n - 1) / span)
        guard nyquist > c.band.lowerBound + 0.2 else { return false }
        let weights = times.map { 0.5 - 0.5 * cos(2 * .pi * ($0 - t0) / span) }
        var inBand = 0.0, total = 0.0
        var f = 0.4
        while f <= nyquist {
            var re = 0.0, im = 0.0
            for i in values.indices {
                let a = 2 * .pi * f * times[i]
                re += weights[i] * centred[i] * cos(a)
                im += weights[i] * centred[i] * sin(a)
            }
            let p = re * re + im * im
            total += p
            if c.band.contains(f) { inBand += p }
            f += 0.1
        }
        return total > 0 && inBand / total >= c.minBandShare
    }
}
