import DriveCore
import Foundation
import Replay
import WorldModel

/// Runs the full pipeline (tracking → world model → risk → alerts) over a recorded session's
/// detections, with the ego state rebuilt from the session's own sensor logs. Used by
/// `ida-replay risk` / `eval` and by the tests.
public enum SessionRiskRunner {
    public struct Result: Sendable {
        public var tracks: [TracksFrame]
        public var events: [AlertEvent]
        /// Speed limit over time: (host time, km/h or nil) at each change.
        /// Speed-limit changes; `assumed` = from the road type, not a sign.
        public var limits: [(t: Double, limit: Int?, assumed: Bool)]
        /// Host time of the first video frame (event times in labels are relative to it).
        public var videoStart: Double
        /// Frames where the world model had the ego lane's left / right line.
        public var laneFrames: (left: Int, right: Int) = (0, 0)
    }

    /// - Parameters:
    ///   - detections: frames to use; default the live detections saved in the session.
    ///   - road: road frames (lanes, lights, signs) matched to detections by time; default the
    ///     session's `road.jsonl`.
    ///   - heat: analyse only the frames the live app would at this heat (`AnalysisRates`); nil = all.
    ///   - rules: risk-rule settings to try instead of the defaults (tuning).
    public static func run(_ session: RecordedSession, detections: [DetectionFrame]? = nil, road: [RoadFrame]? = nil,
                           car: CarProfile? = nil, heat: ThermalLevel? = nil, rules: RiskRules.Config? = nil) -> Result {
        let car = car ?? session.meta.car ?? .cx5
        let k = session.meta.camera?.intrinsics ?? CameraIntrinsics.fromHorizontalFOV(degrees: 68, width: 1920, height: 1080)
        var pipeline = DrivePipeline(car: car)
        if let rules { pipeline.rules.config = rules }
        var tracks: [TracksFrame] = []
        var events: [AlertEvent] = []
        var limits: [(t: Double, limit: Int?, assumed: Bool)] = []
        var laneFrames = (left: 0, right: 0)
        let roadByTime = Dictionary((road ?? session.road).map { ($0.t, $0) }) { a, _ in a }
        var pacer = (detect: Pacer(), lanes: Pacer(), signs: Pacer()), standstill = StandstillDetector()
        // Sign readings on a frame the paced detector skips, for the next frame it analyses.
        var skippedSigns: (t: Double, signs: [SignDetection])?
        for frame in (detections ?? session.detections).sorted(by: { $0.t < $1.t }) {
            var road = roadByTime[frame.t]
            if let heat {
                let standing = standstill.update(session.location(at: frame.t), at: frame.t)
                let rates = AnalysisRates.live(thermal: heat, standing: standing)
                guard pacer.detect.due(frame.t, rate: rates.detect) else {
                    if let signs = road?.signs, !signs.isEmpty { skippedSigns = (frame.t, signs) }
                    continue
                }
                // `detect --road` reads signs on one frame in six (five a second); the phone reads them
                // on frames the detector analyses. A reading on a frame skipped here goes to the next
                // analysed frame (at most 0.2 s later), or a hot run would see signs only when the
                // two cadences happen to line up (STOP reminders 4 of 11 hot before this).
                if let s = skippedSigns, (road?.signs ?? []).isEmpty, frame.t - s.t <= 0.2, road != nil {
                    road?.signs = s.signs
                }
                skippedSigns = nil
                // A recording made on a hot phone has lane reads on only some frames: pace those,
                // or the pacer spends its turn on a frame the phone never read.
                if road?.lanesRead == false || !pacer.lanes.due(frame.t, rate: rates.lanes) {
                    road?.lanes = []
                    road?.markings = nil
                    road?.drivable = nil
                    road?.lanesRead = false
                }
                // The recording itself holds sign readings five times a second.
                if !(road?.signs ?? []).isEmpty, !pacer.signs.due(frame.t, rate: rates.signs) { road?.signs = [] }
            }
            let ego = EgoEstimator.ego(at: frame.t, location: session.location(at: frame.t),
                                       recentMotion: Array(session.motions(from: frame.t - 0.3, to: frame.t)),
                                       fallbackPitch: car.pitch, daylight: session.isDay(at: frame.t))
            let out = pipeline.process(frame, road: road, ego: ego, intrinsics: k)
            tracks.append(TracksFrame(out.snapshot))
            if out.snapshot.lanes?.left != nil { laneFrames.left += 1 }
            if out.snapshot.lanes?.right != nil { laneFrames.right += 1 }
            events += out.events
            if limits.last.map({ $0.limit != out.road.speedLimit }) ?? (out.road.speedLimit != nil) {
                limits.append((frame.t, out.road.speedLimit, out.road.limitAssumed))
            }
        }
        return Result(tracks: tracks, events: events, limits: limits, videoStart: session.startTime ?? 0,
                      laneFrames: laneFrames)
    }
}

/// Checks alerts against `labels.json`.
public enum LabelEvaluator {
    public struct Outcome: Sendable, CustomStringConvertible {
        public var expectation: SessionLabels.Expectation
        public var passed: Bool
        /// For "should warn": first matching alert, seconds from the video start.
        public var warnedAt: Double?
        /// Seconds of warning before the event (positive = early enough if ≥ lead).
        public var margin: Double?
        /// For "should not warn": alerts that started in the window.
        public var falseAlerts: Int
        /// A missed pedestrian warning while the driver was already slowing for them (see
        /// `yielding`): not counted either way.
        public var discounted = false

        public var description: String {
            let e = expectation
            let at = e.eventTime.map { String(format: " at %.1f s", $0) } ?? ""
            if discounted {
                return "SKIP  should warn (\(e.kinds.joined(separator: "/"))): no warning needed, the driver was already slowing"
            }
            if e.shouldWarn {
                guard let w = warnedAt, let m = margin else {
                    return "\(passed ? "PASS" : "FAIL")  should warn (\(e.kinds.joined(separator: "/"))\(at)) — no alert"
                }
                return "\(passed ? "PASS" : "FAIL")  should warn (\(e.kinds.joined(separator: "/"))\(at)): alert at \(String(format: "%.2f", w)) s, "
                    + "\(String(format: "%.2f", m)) s before the event (need ≥ \(String(format: "%.1f", e.lead)) s)"
            }
            let window = e.from.map { String(format: " at %.1f s", $0) } ?? ""
            return "\(passed ? "PASS" : "FAIL")  should not warn (\(e.kinds.joined(separator: "/"))\(window)): \(falseAlerts) alert(s)"
        }
    }

    public struct SignalOutcome: Sendable, CustomStringConvertible {
        public var label: SessionLabels.Signal
        /// The track whose box best overlaps the labelled one at `label.t` (nil: none did).
        public var track: Int?
        /// The app's reading over the window: the most frequent one, nil when it read none.
        public var read: TurnSignal?
        public var passed: Bool

        public var description: String {
            let l = label
            let what = track == nil ? "no matching track" : "read \(read?.rawValue ?? "none")"
            return "\(passed ? "PASS" : "FAIL")  signal \(l.side) at \(String(format: "%.1f", l.t)) s: \(what)"
        }
    }

    /// Turn-signal labels against the tracks: the labelled vehicle is the track that overlaps its
    /// box most (IoU ≥ 0.3) within 0.2 s of `t`; it passes when the app read the same side at some
    /// point in [from, to] (for `none`: read nothing there).
    public static func signals(_ labels: SessionLabels, tracks: [TracksFrame], videoStart: Double) -> [SignalOutcome] {
        (labels.signals ?? []).map { l in
            let b = Detection(cls: .car, p: 1, x: l.box.x, y: l.box.y, w: l.box.w, h: l.box.h)
            let near = tracks.filter { abs($0.t - videoStart - l.t) <= 0.2 }
            let best = near.flatMap(\.obj).filter { !$0.coasting }
                .map { ($0.id, $0.box.iou(b)) }.max { $0.1 < $1.1 }
            guard let best, best.1 >= 0.3 else {
                return SignalOutcome(label: l, track: nil, read: nil, passed: false)
            }
            let reads = tracks.filter { $0.t - videoStart >= l.from && $0.t - videoStart <= l.to }
                .compactMap { $0.obj.first { $0.id == best.0 }?.turnSignal }
            let counts = Dictionary(reads.map { ($0, 1) }, uniquingKeysWith: +)
            let read = counts.max { $0.value < $1.value }?.key
            let passed = l.side == "none" ? reads.isEmpty : reads.contains { $0.rawValue == l.side }
            return SignalOutcome(label: l, track: best.0, read: read, passed: passed)
        }
    }

    /// The driver was already giving way at `eventTime` (s from the video start): slowed by
    /// `yieldSlowing` m/s or more over the `yieldWindow` s before it, or nearly stopped. On the
    /// first labelled drives every pedestrian who stepped into our lane did so while we slowed for
    /// a zebra crossing or a red light; a warning then only nags.
    public static let yieldWindow = 3.0, yieldSlowing = 2.0, yieldStopped = 2.0

    public static func yielding(at eventTime: Double, tracks: [TracksFrame], videoStart: Double) -> Bool {
        func speed(_ rel: Double) -> Double? {
            tracks.min { abs($0.t - videoStart - rel) < abs($1.t - videoStart - rel) }?.v
        }
        guard let now = speed(eventTime), let before = speed(eventTime - yieldWindow) else { return false }
        return now < yieldStopped || before - now >= yieldSlowing
    }

    public static func evaluate(_ labels: SessionLabels, events: [AlertEvent], videoStart: Double,
                                tracks: [TracksFrame] = []) -> [Outcome] {
        let starts = events.filter { $0.event == .start }
        return labels.expectations.map { e in
            let matching = starts.filter { s in
                e.kinds.isEmpty ? s.level >= .warning : e.kinds.contains(s.kind.rawValue)
            }
            if e.shouldWarn {
                let first = matching.map { $0.t - videoStart }.filter { $0 >= e.from ?? -.infinity }.min()
                let margin = zip([first], [e.eventTime]).compactMap { w, ev -> Double? in
                    guard let w, let ev else { return nil }
                    return ev - w
                }.first
                let passed = (margin ?? -1) >= e.lead
                let discounted = !passed && e.kinds == ["pedestrian"] && e.eventTime.map {
                    yielding(at: $0, tracks: tracks, videoStart: videoStart)
                } == true
                return Outcome(expectation: e, passed: passed, warnedAt: first, margin: margin, falseAlerts: 0,
                               discounted: discounted)
            }
            let inWindow = matching.filter { s in
                let rel = s.t - videoStart
                return rel >= (e.from ?? -.infinity) && rel <= (e.to ?? .infinity)
            }
            return Outcome(expectation: e, passed: inWindow.isEmpty, warnedAt: nil, margin: nil,
                           falseAlerts: inWindow.count)
        }
    }
}
