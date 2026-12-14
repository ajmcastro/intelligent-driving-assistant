import Foundation

/// Decides between the day and night themes from the camera's own exposure, so the overlay follows
/// the real light (tunnels, dusk) rather than the clock.
///
/// Scene brightness as EV100 = log2(N² / t) − log2(ISO / 100): bright sun ≈ 13–15, overcast day
/// ≈ 9–11, dusk ≈ 6, lit streets at night ≈ 2–4. Smoothed over a few seconds, with a gap between
/// the two thresholds so the theme does not flip back and forth.
public struct DaylightEstimator: Sendable {
    public var isDay: Bool
    public private(set) var ev100: Double?
    public var dayAbove = 7.5
    public var nightBelow = 5.5
    /// iPhone main camera aperture.
    public var aperture = 1.78
    /// Weight of each new reading; at 10 readings a second this smooths over ≈ 2 s.
    public var smoothing = 0.05

    public init(isDay: Bool = true) {
        self.isDay = isDay
    }

    /// Exposure value for a shutter time (s) and ISO.
    public static func ev100(exposure t: Double, iso: Double, aperture n: Double) -> Double? {
        guard t > 0, iso > 0 else { return nil }
        return log2(n * n / t) - log2(iso / 100)
    }

    /// Feeds one frame's exposure; returns whether it is day.
    @discardableResult
    public mutating func update(exposure: Double?, iso: Double?) -> Bool {
        guard let exposure, let iso, let ev = Self.ev100(exposure: exposure, iso: iso, aperture: aperture) else {
            return isDay
        }
        let smoothed = ev100.map { $0 + smoothing * (ev - $0) } ?? ev
        ev100 = smoothed
        if isDay, smoothed < nightBelow { isDay = false }
        if !isDay, smoothed > dayAbove { isDay = true }
        return isDay
    }

    /// Day or night along a recording, from its frames' exposure, read 10 times a second as the
    /// recorder does: `(t, isDay)` whenever it changes, starting with the first frame.
    public static func timeline(_ frames: [FrameRecord]) -> [(t: Double, isDay: Bool)] {
        var est = DaylightEstimator()
        var out: [(t: Double, isDay: Bool)] = []
        var next = -Double.infinity
        for f in frames where f.t >= next {
            next = f.t + 0.1
            // The first reading sets the level: start from it rather than from "day".
            if est.ev100 == nil, let e = f.exposureS, let iso = f.iso, let ev = ev100(exposure: e, iso: iso, aperture: est.aperture) {
                est.isDay = ev > (est.dayAbove + est.nightBelow) / 2
            }
            let day = est.update(exposure: f.exposureS, iso: f.iso)
            if out.last?.isDay != day { out.append((f.t, day)) }
        }
        return out
    }
}
