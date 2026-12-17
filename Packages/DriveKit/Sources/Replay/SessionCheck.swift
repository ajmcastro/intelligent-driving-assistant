import DriveCore
import Foundation

/// Quality report for a recorded session: frame timing, sensor rates, coverage and device health.
public struct SessionCheck: Sendable, CustomStringConvertible {
    public struct StreamStats: Sendable {
        public var name: String
        public var count: Int
        public var first: Double?
        public var last: Double?
        public var rateHz: Double?
        /// Largest gap between consecutive samples, in seconds.
        public var maxGap: Double?
    }

    public var sessionId: String
    public var anonymization: AnonymizationInfo.Status
    public var duration: Double?
    public var frameStats: StreamStats
    /// Frames whose interval is more than 1.5× the nominal interval (dropped frames).
    public var frameGaps: Int
    public var meanFPS: Double?
    public var streams: [StreamStats]
    public var maxThermal: ThermalLevel?
    public var framesDroppedByCamera: Int?
    public var videoFrameCount: Int?
    /// Live pipeline over time (rates, latency, memory, heat), from perf.jsonl.
    public var perf: PerfTimeline
    public var warnings: [String]

    public init(session s: RecordedSession, videoFrameCount: Int? = nil) {
        sessionId = s.meta.sessionId
        anonymization = s.meta.anonymization.status
        duration = s.meta.duration
        frameStats = Self.stats("frames", s.frames.map(\.t))
        let fps = s.meta.camera?.fps ?? 30
        let nominal = 1 / fps
        let times = s.frames.map(\.t)
        frameGaps = zip(times, times.dropFirst()).filter { $1 - $0 > 1.5 * nominal }.count
        meanFPS = frameStats.rateHz
        streams = [
            Self.stats("location", s.locations.map(\.t)),
            Self.stats("motion", s.motions.map(\.t)),
            Self.stats("heading", s.headings.map(\.t)),
            Self.stats("device", s.devices.map(\.t)),
        ]
        maxThermal = s.devices.map(\.thermal).max()
        framesDroppedByCamera = s.devices.last?.framesDropped
        self.videoFrameCount = videoFrameCount
        perf = PerfTimeline(s.perf)

        var w: [String] = []
        if s.frames.isEmpty { w.append("No frames logged.") }
        if let v = videoFrameCount, v != s.frames.count {
            w.append("Video has \(v) frames but frames.jsonl has \(s.frames.count).")
        }
        if frameGaps > 0 { w.append("\(frameGaps) frame gaps longer than 1.5 frame intervals.") }
        if let m = maxThermal, m >= .serious { w.append("Thermal state reached \(m.rawValue).") }
        if let a = frameStats.first, let b = frameStats.last {
            for st in streams where st.count > 0 {
                if let f = st.first, f > a + 5 { w.append("\(st.name) starts \(String(format: "%.1f", f - a)) s after video.") }
                if let l = st.last, l < b - 5 { w.append("\(st.name) ends \(String(format: "%.1f", b - l)) s before video.") }
            }
        }
        if s.motions.isEmpty { w.append("No motion samples.") }
        if s.locations.isEmpty { w.append("No GPS fixes.") }
        w += perf.warnings
        warnings = w
    }

    static func stats(_ name: String, _ times: [Double]) -> StreamStats {
        guard let first = times.first, let last = times.last else {
            return StreamStats(name: name, count: 0)
        }
        let span = last - first
        let rate = span > 0 ? Double(times.count - 1) / span : nil
        let maxGap = zip(times, times.dropFirst()).map { $1 - $0 }.max()
        return StreamStats(name: name, count: times.count, first: first, last: last, rateHz: rate, maxGap: maxGap)
    }

    public var description: String {
        func f(_ v: Double?, _ digits: Int = 2) -> String {
            v.map { String(format: "%.\(digits)f", $0) } ?? "–"
        }
        var lines: [String] = []
        lines.append("Session   \(sessionId)  [\(anonymization.rawValue)]")
        lines.append("Duration  \(f(duration, 1)) s")
        lines.append("Frames    \(frameStats.count) logged, video \(videoFrameCount.map(String.init) ?? "?"), "
                     + "mean \(f(meanFPS)) fps, max gap \(f(frameStats.maxGap.map { $0 * 1000 }, 0)) ms, "
                     + "camera drops \(framesDroppedByCamera.map(String.init) ?? "?")")
        for s in streams {
            lines.append("\(s.name.padding(toLength: 9, withPad: " ", startingAt: 0)) \(s.count) samples, "
                         + "\(f(s.rateHz)) Hz, max gap \(f(s.maxGap)) s")
        }
        lines.append("Thermal   max \(maxThermal?.rawValue ?? "–")")
        lines += perf.lines
        lines.append(warnings.isEmpty ? "OK        no problems found" : "Warnings:")
        lines += warnings.map { "  • \($0)" }
        return lines.joined(separator: "\n")
    }
}

/// Finds strong braking moments in the motion log, to check video ↔ sensor alignment by eye:
/// open the video at the reported time and confirm the car visibly brakes there.
public enum BrakeEventFinder {
    public struct Event: Sendable {
        public var hostTime: Double
        public var videoTime: Double?
        /// Longitudinal user acceleration along device z, in g (see `longitudinal`).
        public var deceleration: Double
    }

    /// Longitudinal user acceleration in g for the windshield mount. The car's forward axis is the
    /// camera's forward axis (device −z). Core Motion reports user acceleration with the opposite
    /// sign of the physical acceleration, so braking should appear as negative `az`. Events are
    /// found by magnitude, so the alignment check works either way; confirm the sign on the first
    /// real drive and fix this comment if needed.
    public static func deceleration(_ m: MotionSample) -> Double { -m.az }

    public static func find(in s: RecordedSession, threshold: Double = 0.25, minSeparation: Double = 3,
                            limit: Int = 10) -> [Event] {
        // Smooth over ~0.1 s to remove vibration.
        let window = 10
        guard s.motions.count > window else { return [] }
        var smoothed: [(t: Double, d: Double)] = []
        var sum = 0.0
        for (i, m) in s.motions.enumerated() {
            sum += deceleration(m)
            if i >= window { sum -= deceleration(s.motions[i - window]) }
            if i >= window - 1 { smoothed.append((m.t, sum / Double(window))) }
        }
        let peaks = smoothed.filter { abs($0.d) >= threshold }.sorted { abs($0.d) > abs($1.d) }
        var chosen: [Event] = []
        for p in peaks where chosen.allSatisfy({ abs($0.hostTime - p.t) >= minSeparation }) {
            chosen.append(Event(hostTime: p.t, videoTime: s.startTime.map { p.t - $0 }, deceleration: p.d))
            if chosen.count == limit { break }
        }
        return chosen.sorted { $0.hostTime < $1.hostTime }
    }
}
