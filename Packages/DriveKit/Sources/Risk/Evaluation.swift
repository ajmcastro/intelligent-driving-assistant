import DriveCore
import Foundation
import Replay
import WorldModel

/// The whole-system evaluation over every labelled session in a folder (`ida-replay eval` and
/// `report`): alerts against `labels.json`, split by driving conditions, plus detection and tracking
/// statistics per object class. Codable so a report can be saved and compared with the next one.
public struct Evaluation: Codable, Sendable {
    /// Alert results for a set of labels.
    public struct Counts: Codable, Sendable, Equatable {
        /// "Should warn" labels, and those warned early enough.
        public var shouldWarn = 0
        public var warned = 0
        /// Pedestrian labels left out: the driver was already slowing (`LabelEvaluator.yielding`).
        public var discounted = 0
        /// Seconds before the event of each warning given, early enough or up to
        /// `Evaluator.lateWindow` late (an alert of the same kind minutes later is another moment).
        public var margins: [Double] = []
        /// Alerts in "should not warn" windows, and the length of those windows (s).
        public var falseAlerts = 0
        public var quietSeconds = 0.0

        public init() {}

        public var warnedShare: Double? { shouldWarn > 0 ? Double(warned) / Double(shouldWarn) : nil }
        /// False alerts per 30 minutes of normal driving (target < 1).
        public var falsePer30: Double? { quietSeconds > 0 ? Double(falseAlerts) / (quietSeconds / 1800) : nil }
        public var medianMargin: Double? { margins.isEmpty ? nil : margins.sorted()[margins.count / 2] }

        mutating func add(_ o: Counts) {
            shouldWarn += o.shouldWarn
            warned += o.warned
            discounted += o.discounted
            margins += o.margins
            falseAlerts += o.falseAlerts
            quietSeconds += o.quietSeconds
        }
    }

    /// Per alert kind on labelled real drives: real alerts still given, false alarms still given.
    public struct KindCounts: Codable, Sendable, Equatable {
        public var real = 0, kept = 0, wrong = 0, left = 0
        public init() {}
    }

    /// Turn-signal labels: blinking and read right; not blinking and read nothing.
    public struct SignalCounts: Codable, Sendable, Equatable {
        public var on = 0, onRead = 0, off = 0, offQuiet = 0, unmatched = 0
        public init() {}
    }

    /// Detector and tracker figures for one object class. There are no hand-drawn boxes yet, so these
    /// are not precision and recall: they show how much and how steadily each class is seen, which
    /// moves when a model changes (a quantised detector that loses far cyclists shows here first).
    public struct ClassStats: Codable, Sendable, Equatable {
        /// Detections per analysed frame, and their median confidence.
        public var perFrame = 0.0
        public var medianConfidence = 0.0
        /// Tracks (objects followed over time), median life (s), and the share living under 0.5 s:
        /// flicker, mostly false detections.
        public var tracks = 0
        public var medianTrackSeconds = 0.0
        public var shortTrackShare = 0.0
    }

    public struct Session: Codable, Sendable {
        public var name: String
        public var synthetic: Bool
        public var scenario: String?
        public var minutes: Double
        /// Which detections were used: live (recorded), replayed (`detect --road`) or synthetic.
        public var detections: String
        public var counts: Counts
        public var failures: [String]
    }

    /// Heat level the frames were paced for (nil = every frame).
    public var heat: String?
    public var replayed: Bool
    public var sessions: [Session] = []
    public var total = Counts()
    /// Real drives only, split by conditions (see `Condition`); synthetic drives are under "synthetic".
    public var byCondition: [String: Counts] = [:]
    public var byKind: [String: KindCounts] = [:]
    public var signals = SignalCounts()
    /// Real drives only.
    public var classes: [String: ClassStats] = [:]

    /// Conditions a moment is filed under: light (day/night from the camera's exposure) and speed band
    /// (a stand-in for the kind of road until the road type is logged), plus each session's `tags`
    /// in labels.json (e.g. "rain").
    public enum Condition {
        public static func names(session: RecordedSession, at t: Double, tags: [String]) -> [String] {
            var out: [String] = []
            if let day = session.isDay(at: t) { out.append(day ? "day" : "night") }
            if let kmh = session.location(at: t)?.speedKmh, kmh >= 0 {
                out.append(kmh <= 60 ? "≤ 60 km/h" : kmh <= 90 ? "60–90 km/h" : "> 90 km/h")
            }
            return out + tags
        }
    }

    public init(heat: ThermalLevel?, replayed: Bool) {
        self.heat = heat?.rawValue
        self.replayed = replayed
    }
}

public enum Evaluator {
    /// A warning more than this late (s after the event) is not counted in the warning times.
    public static let lateWindow = 10.0

    /// Detections for a session: the replayed ones in `data/detections/<name>` (or `detections/<name>`
    /// when given; with `replayed`, real drives only), else the live ones, else replayed ones when
    /// nothing was recorded live.
    public static func inputs(_ session: RecordedSession, root: URL, replayed: Bool, detections: URL? = nil) throws
        -> (frames: [DetectionFrame], road: [RoadFrame]?, source: String) {
        let dir = (detections ?? root.deletingLastPathComponent().appending(path: "detections"))
            .appending(path: session.folder.lastPathComponent)
        let replayFrames = { try JSONLines.readIfPresent(DetectionFrame.self, from: dir.appending(path: SessionLayout.detections)) }
        if replayed, !session.meta.synthetic {
            let frames = try replayFrames()
            if !frames.isEmpty {
                let road = try JSONLines.readIfPresent(RoadFrame.self, from: dir.appending(path: SessionLayout.road))
                return (frames, road.isEmpty ? nil : road, "replayed")
            }
        }
        if !session.detections.isEmpty { return (session.detections, nil, session.meta.synthetic ? "synthetic" : "live") }
        let frames = try replayFrames()
        return (frames, nil, frames.isEmpty ? "none" : "replayed")
    }

    /// Runs the pipeline on every session with labels.json under `root`.
    /// - Parameter log: each label's outcome line as it is scored (`eval` prints them).
    /// - Parameter detections: folder of replayed detections by session name (default data/detections).
    public static func run(root: URL, replayed: Bool, heat: ThermalLevel?, detections: URL? = nil,
                           log: (String, Bool) -> Void = { _, _ in }) throws -> Evaluation {
        let sessions = SessionLayout.sessions(in: root).filter {
            FileManager.default.fileExists(atPath: $0.appending(path: SessionLayout.labels).path)
        }
        var ev = Evaluation(heat: heat, replayed: replayed)
        var classAcc: [ObjectClass: (n: Int, p: [Double], lives: [Double])] = [:]
        var realFrames = 0
        for url in sessions.reversed() {
            let session = try RecordedSession(folder: url)
            let name = url.lastPathComponent
            let (frames, road, source) = try inputs(session, root: root, replayed: replayed, detections: detections)
            guard let labels = try SessionLabels.read(from: url), !frames.isEmpty else {
                log("\(name)  skipped (no detections)", true)
                continue
            }
            let result = SessionRiskRunner.run(session, detections: frames, road: road, heat: heat)
            let real = labels.scenario == nil && !session.meta.synthetic
            let tags = labels.tags ?? []
            let minutes = (session.meta.duration ?? 0) / 60
            var counts = Evaluation.Counts()
            var failures: [String] = []

            for o in LabelEvaluator.signals(labels, tracks: result.tracks, videoStart: result.videoStart) {
                log("\(name)  \(o)", o.passed)
                if !o.passed { failures.append(o.description) }
                if o.track == nil { ev.signals.unmatched += 1; continue }
                if o.label.side == "none" {
                    ev.signals.off += 1
                    if o.passed { ev.signals.offQuiet += 1 }
                } else {
                    ev.signals.on += 1
                    if o.passed { ev.signals.onRead += 1 }
                }
            }

            let starts = result.events.filter { $0.event == .start }
            let duration = session.meta.duration ?? 0
            for o in LabelEvaluator.evaluate(labels, events: result.events, videoStart: result.videoStart,
                                             tracks: result.tracks) {
                log("\(name)  \(labels.scenario ?? "")  \(o)", o.passed)
                if !o.passed, !o.discounted { failures.append(o.description) }
                let e = o.expectation
                var c = Evaluation.Counts()
                if o.discounted { c.discounted = 1 }
                if !o.discounted {
                    for k in e.kinds where real {
                        var kc = ev.byKind[k] ?? .init()
                        if e.shouldWarn { kc.real += 1; if o.passed { kc.kept += 1 } } else { kc.wrong += 1; if !o.passed { kc.left += 1 } }
                        ev.byKind[k] = kc
                    }
                }
                if e.shouldWarn, !o.discounted {
                    c.shouldWarn = 1
                    c.warned = o.passed ? 1 : 0
                    if let m = o.margin, m >= -lateWindow { c.margins = [m] }
                } else if !e.shouldWarn {
                    c.quietSeconds = min(e.to ?? duration, duration) - max(e.from ?? 0, 0)
                    c.falseAlerts = o.falseAlerts
                }
                counts.add(c)

                // File the label under its conditions: a warning by its event time, a quiet window by
                // each of its seconds, and each false alert by its own time.
                guard real else { continue }
                if e.shouldWarn {
                    let t = result.videoStart + (e.eventTime ?? e.from ?? 0)
                    for cond in Evaluation.Condition.names(session: session, at: t, tags: tags) {
                        ev.byCondition[cond, default: .init()].add(c)
                    }
                } else {
                    let from = max(e.from ?? 0, 0), to = min(e.to ?? duration, duration)
                    var s = from
                    while s < to {
                        let step = min(1, to - s)
                        for cond in Evaluation.Condition.names(session: session, at: result.videoStart + s, tags: tags) {
                            ev.byCondition[cond, default: .init()].quietSeconds += step
                        }
                        s += 1
                    }
                    let matching = starts.filter { a in
                        let rel = a.t - result.videoStart
                        return (e.kinds.isEmpty ? a.level >= .warning : e.kinds.contains(a.kind.rawValue))
                            && rel >= from && rel <= to
                    }
                    for a in matching {
                        for cond in Evaluation.Condition.names(session: session, at: a.t, tags: tags) {
                            ev.byCondition[cond, default: .init()].falseAlerts += 1
                        }
                    }
                }
            }
            if !real { ev.byCondition["synthetic", default: .init()].add(counts) }
            ev.total.add(counts)
            ev.sessions.append(.init(name: name, synthetic: session.meta.synthetic, scenario: labels.scenario,
                                     minutes: minutes, detections: source, counts: counts, failures: failures))

            // Detection and track statistics, real drives only (the synthetic boxes are drawn).
            guard real else { continue }
            realFrames += frames.count
            for f in frames {
                for d in f.det { classAcc[d.cls, default: (0, [], [])].n += 1; classAcc[d.cls]!.p.append(d.p) }
            }
            var life: [Int: (cls: ObjectClass, first: Double, last: Double)] = [:]
            for tf in result.tracks {
                for o in tf.obj where !o.coasting {
                    if let l = life[o.id] { life[o.id] = (l.cls, l.first, tf.t) } else { life[o.id] = (o.cls, tf.t, tf.t) }
                }
            }
            for l in life.values { classAcc[l.cls, default: (0, [], [])].lives.append(l.last - l.first) }
        }
        for (cls, a) in classAcc where a.n > 0 {
            let p = a.p.sorted(), lives = a.lives.sorted()
            var s = Evaluation.ClassStats()
            s.perFrame = realFrames > 0 ? Double(a.n) / Double(realFrames) : 0
            s.medianConfidence = p[p.count / 2]
            s.tracks = lives.count
            if !lives.isEmpty {
                s.medianTrackSeconds = lives[lives.count / 2]
                s.shortTrackShare = Double(lives.filter { $0 < 0.5 }.count) / Double(lives.count)
            }
            ev.classes[cls.rawValue] = s
        }
        return ev
    }
}
