import DriveCore
import Foundation

/// How the live pipeline held up over a recording, from `perf.jsonl`: one row per time window, plus
/// the problems a long drive is meant to rule out (a stall, a rate that sinks, memory that keeps growing).
public struct PerfTimeline: Sendable {
    public struct Window: Sendable {
        /// Minutes from the first perf sample.
        public var fromMinute: Double
        public var toMinute: Double
        public var detectFps: Double
        public var targetFps: Double?
        public var latencyMsP95: Double
        public var memoryMb: Double?
        /// Least room left under iOS's memory limit in the window.
        public var memoryAvailableMb: Double?
        public var thermal: ThermalLevel
    }

    public var windows: [Window]
    public var warnings: [String]

    /// Samples are once a second; a hole longer than this means the pipeline (or the app) stopped.
    public static let maxGap = 5.0
    /// Memory rises while caches and models warm up (about 20 min in the 17 Dec soak), then should stay flat.
    public static let warmUpMinutes = 20.0
    /// Growth after the warm-up, first to last window, that counts as a leak (M6: < 50 MB from minute 20 to 60).
    public static let maxGrowthMb = 50.0
    /// Room left under the limit below which iOS may end the app soon.
    public static let minAvailableMb = 200.0

    public init(_ samples: [PerfSample], windowMinutes: Double = 10) {
        windows = []
        warnings = []
        guard let start = samples.first?.t else { return }
        func clock(_ t: Double) -> String {
            let s = Int(t - start)
            return String(format: "%d:%02d", s / 60, s % 60)
        }

        let span = (samples.last!.t - start) / 60
        let size = span < 2 * windowMinutes ? max(1, (span / 4).rounded(.up)) : windowMinutes
        var from = 0.0
        while from < span || (from == 0 && span == 0) {
            let to = from + size
            let w = samples.filter { ($0.t - start) / 60 >= from && ($0.t - start) / 60 < to }
            if !w.isEmpty {
                windows.append(Window(
                    fromMinute: from, toMinute: min(to, span),
                    detectFps: Self.median(w.map(\.detectFps)),
                    targetFps: w.compactMap(\.targetFps).isEmpty ? nil : Self.median(w.compactMap(\.targetFps)),
                    latencyMsP95: Self.median(w.map(\.latencyMsP95)),
                    memoryMb: w.compactMap(\.memoryMb).max(),
                    memoryAvailableMb: w.compactMap(\.memoryAvailableMb).filter { $0 > 0 }.min(),
                    thermal: w.map(\.thermal).max() ?? .nominal))
            }
            from = to
            if span == 0 { break }
        }

        // Stalls: holes in the once-a-second log.
        for (a, b) in zip(samples, samples.dropFirst()) where b.t - a.t > Self.maxGap {
            warnings.append("perf log stops for \(Int(b.t - a.t)) s at \(clock(a.t)).")
        }
        // Rate: a minute or more below 75 % of what the heat allows.
        var lowSince: Double?
        var reported = false
        for s in samples {
            let target = s.targetFps ?? 20
            if s.detectFps < 0.75 * target {
                if lowSince == nil { lowSince = s.t; reported = false }
                if let l = lowSince, !reported, s.t - l >= 60 {
                    warnings.append("Detection below 75 % of its target (\(Int(target))/s) for over a minute from \(clock(l)).")
                    reported = true
                }
            } else {
                lowSince = nil
            }
        }
        // Memory: growth after the warm-up (needs two windows after it), and room left.
        let settled = windows.filter { $0.fromMinute >= Self.warmUpMinutes }.compactMap(\.memoryMb)
        if settled.count >= 2, let first = settled.first, let last = settled.last, last - first > Self.maxGrowthMb {
            warnings.append(String(format: "Memory grew from %.0f to %.0f MB after the first %.0f min.",
                                   first, last, Self.warmUpMinutes))
        }
        if let least = windows.compactMap(\.memoryAvailableMb).min(), least < Self.minAvailableMb {
            warnings.append(String(format: "Only %.0f MB left under iOS's memory limit at one point.", least))
        }
    }

    static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        return s.isEmpty ? 0 : s[s.count / 2]
    }

    public var lines: [String] {
        guard !windows.isEmpty else { return ["Perf      no perf.jsonl"] }
        func f(_ v: Double?, _ d: Int = 0) -> String { v.map { String(format: "%.\(d)f", $0) } ?? "–" }
        var out = ["Perf      minutes   detect/s (target)  latency p95  memory MB  left MB  thermal"]
        for w in windows {
            let range = "\(f(w.fromMinute))–\(f(w.toMinute))".padding(toLength: 9, withPad: " ", startingAt: 0)
            let rate = "\(f(w.detectFps, 1)) (\(f(w.targetFps)))".padding(toLength: 18, withPad: " ", startingAt: 0)
            let lat = "\(f(w.latencyMsP95)) ms".padding(toLength: 12, withPad: " ", startingAt: 0)
            let mem = f(w.memoryMb).padding(toLength: 10, withPad: " ", startingAt: 0)
            let left = f(w.memoryAvailableMb).padding(toLength: 8, withPad: " ", startingAt: 0)
            out.append("          \(range) \(rate) \(lat) \(mem) \(left) \(w.thermal.rawValue)")
        }
        return out
    }
}
