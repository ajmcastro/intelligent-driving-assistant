import DriveCore
import Foundation

/// Rolling performance figures for the perception pipeline: analysed frames per second, model time
/// and capture-to-result latency (medians and 95th percentiles over the last `window` seconds).
///
/// Not thread-safe: feed it from one place (the runner's deliver callback hops to the main actor).
public struct PerfMeter: Sendable {
    public struct Snapshot: Sendable, Equatable {
        public var detectFps: Double = 0
        public var inferMsP50: Double = 0
        public var inferMsP95: Double = 0
        public var latencyMsP50: Double = 0
        public var latencyMsP95: Double = 0
        public init() {}
    }

    private struct Entry: Sendable {
        var resultTime: Double
        var inferMs: Double
        var latencyMs: Double
    }

    public let window: Double
    private var entries: [Entry] = []

    public init(window: Double = 2) {
        self.window = window
    }

    /// Records one analysed frame.
    /// - Parameters:
    ///   - frameTime: host time the frame was captured.
    ///   - resultTime: host time its detections were ready.
    ///   - inferMs: model run time.
    public mutating func add(frameTime: Double, resultTime: Double, inferMs: Double) {
        add(resultTime: resultTime, inferMs: inferMs, latencyMs: (resultTime - frameTime) * 1000)
    }

    /// Records one analysed frame whose latency is already known.
    public mutating func add(resultTime: Double, inferMs: Double, latencyMs: Double) {
        entries.append(Entry(resultTime: resultTime, inferMs: inferMs, latencyMs: latencyMs))
        entries.removeAll { resultTime - $0.resultTime > window }
    }

    /// Figures over the window ending at `now`.
    public func snapshot(now: Double) -> Snapshot {
        let recent = entries.filter { now - $0.resultTime <= window }
        var s = Snapshot()
        guard !recent.isEmpty else { return s }
        let span = recent.count > 1 ? max(recent.last!.resultTime - recent.first!.resultTime, 1e-3) : window
        s.detectFps = recent.count > 1 ? Double(recent.count - 1) / span : 1 / window
        let infer = recent.map(\.inferMs).sorted()
        let latency = recent.map(\.latencyMs).sorted()
        s.inferMsP50 = Self.percentile(infer, 0.5)
        s.inferMsP95 = Self.percentile(infer, 0.95)
        s.latencyMsP50 = Self.percentile(latency, 0.5)
        s.latencyMsP95 = Self.percentile(latency, 0.95)
        return s
    }

    /// Nearest-rank percentile of sorted values.
    static func percentile(_ sorted: [Double], _ q: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let rank = Int((q * Double(sorted.count)).rounded(.up)) - 1
        return sorted[min(max(rank, 0), sorted.count - 1)]
    }
}
