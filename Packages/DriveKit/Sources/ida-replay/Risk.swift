import DriveCore
import Foundation
import Recording
import Replay
import Risk
import WorldModel

/// Detections to use for a session: `--detections <file or folder>`, else the live ones saved in
/// the session, else a replay run from `ida-replay detect` (data/detections/<name>).
func detectionsFor(_ session: RecordedSession, args: [String]) throws -> (frames: [DetectionFrame], source: String) {
    if let path = option("--detections", in: args) {
        var url = URL(filePath: path)
        if url.hasDirectoryPath || !path.hasSuffix(".jsonl") { url = url.appending(path: SessionLayout.detections) }
        return (try JSONLines.readIfPresent(DetectionFrame.self, from: url), url.path)
    }
    if !session.detections.isEmpty { return (session.detections, "live detections") }
    let replay = session.folder.deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "detections/\(session.folder.lastPathComponent)/\(SessionLayout.detections)")
    let frames = try JSONLines.readIfPresent(DetectionFrame.self, from: replay)
    return (frames, frames.isEmpty ? "none" : replay.path)
}

/// `ida-replay risk`: the full pipeline on one session; writes tracks.jsonl and alerts.jsonl,
/// prints the alerts and, with labels.json, whether they were right.
func runRisk(_ args: [String]) throws {
    let url = try sessionURL(args)
    let session = try RecordedSession(folder: url)
    let (frames, source) = try detectionsFor(session, args: args)
    guard !frames.isEmpty else {
        throw CLIError(description: "No detections for this session. Run `ida-replay detect` first, or pass --detections.")
    }
    let out = option("--out", in: args).map { URL(filePath: $0, directoryHint: .isDirectory) }
        ?? url.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "risk/\(url.lastPathComponent)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

    // --road <file or folder>: road frames from `ida-replay detect --road` instead of the session's.
    var road: [RoadFrame]?
    if let path = option("--road", in: args) {
        var roadURL = URL(filePath: path)
        if roadURL.hasDirectoryPath || !path.hasSuffix(".jsonl") { roadURL = roadURL.appending(path: SessionLayout.road) }
        road = try JSONLines.readIfPresent(RoadFrame.self, from: roadURL)
    }
    let result = SessionRiskRunner.run(session, detections: frames, road: road, heat: try heatOption(args))
    for (name, write) in [(SessionLayout.tracks, { (w: JSONLinesWriter) in for t in result.tracks { try w.append(t) } }),
                          (SessionLayout.alerts, { (w: JSONLinesWriter) in for e in result.events { try w.append(e) } })] {
        let file = out.appending(path: name)
        try? FileManager.default.removeItem(at: file)
        let w = try JSONLinesWriter(url: file)
        try write(w)
        try w.close()
    }

    print("Session:     \(url.lastPathComponent)")
    print("Detections:  \(source) (\(frames.count) frames)")
    let leadFrames = result.tracks.filter { $0.lead != nil }.count
    print("Tracks:      \(Set(result.tracks.flatMap { $0.obj.map(\.id) }).count) objects, lead vehicle in "
          + "\(leadFrames) of \(result.tracks.count) frames")
    let n = Double(max(result.tracks.count, 1))
    print("Lanes:       left line in \(f(100 * Double(result.laneFrames.left) / n, 0)) %, right in "
          + "\(f(100 * Double(result.laneFrames.right) / n, 0)) % of frames"
          + (road != nil ? " (road: \(option("--road", in: args)!))" : ""))
    if !result.limits.isEmpty {
        print("Limits:      " + result.limits.map { "\(f($0.t - result.videoStart, 1)) s → \($0.limit.map(String.init) ?? "none")\($0.assumed ? " (assumed)" : "")" }
            .joined(separator: ", "))
    }
    print("Alerts:")
    if result.events.isEmpty { print("  none") }
    for e in result.events {
        let rel = e.t - result.videoStart
        let figures = [e.d.map { "\(f($0, 1)) m" }, e.ttc.map { "TTC \(f($0, 2)) s" }].compactMap { $0 }
        print("  \(f(rel, 2)) s  \(e.event.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0))"
              + "\(String(describing: e.level).padding(toLength: 9, withPad: " ", startingAt: 0))"
              + "\(e.kind.english)  \(figures.joined(separator: "  "))")
    }
    if let labels = try SessionLabels.read(from: url) {
        print("Labels\(labels.scenario.map { " (\($0))" } ?? ""):")
        for o in LabelEvaluator.evaluate(labels, events: result.events, videoStart: result.videoStart) {
            print("  \(o)")
        }
    }
    print("Written:     \(out.path)")
}

/// `--heat nominal|fair|serious|critical`: only the frames the live app would analyse at that heat.
func heatOption(_ args: [String]) throws -> ThermalLevel? {
    guard let name = option("--heat", in: args) else { return nil }
    guard let level = ThermalLevel(rawValue: name) else {
        throw CLIError(description: "--heat takes \(ThermalLevel.allCases.map(\.rawValue).joined(separator: ", ")).")
    }
    return level
}

/// `ida-replay eval`: every session with labels.json in a folder; a pass/fail table and the
/// false-alert rate (M2 "done when").
func runEval(_ args: [String]) throws {
    let root = URL(filePath: args.dropFirst().first { !$0.hasPrefix("--") } ?? "data/sessions", directoryHint: .isDirectory)
    let sessions = SessionLayout.sessions(in: root).filter {
        FileManager.default.fileExists(atPath: $0.appending(path: SessionLayout.labels).path)
    }
    guard !sessions.isEmpty else { throw CLIError(description: "No sessions with labels.json in \(root.path).") }

    var shouldWarn = 0, warned = 0, quietSeconds = 0.0, falseAlerts = 0
    var margins: [Double] = []
    // Turn-signal labels: (blinking, read right) and (not blinking, read nothing).
    var skipped = 0  // pedestrian warnings not needed: the driver was already slowing
    var signals = (on: 0, onRead: 0, off: 0, offQuiet: 0, unmatched: 0)
    // Per alert kind, for labelled real drives: real alerts kept / given, false alarms left / labelled.
    var byKind: [String: (real: Int, kept: Int, wrong: Int, left: Int)] = [:]
    for url in sessions.reversed() {
        let session = try RecordedSession(folder: url)
        var (frames, _) = try detectionsFor(session, args: [])
        // --replayed: detections and road reads from `ida-replay detect --road` (data/detections/<name>)
        // when present, as for `risk --detections … --road …`. Not for synthetic drives: the sign and
        // light models read their drawings unreliably (a drawn crossing sign at 0.4 in one render, 0.9
        // in another), and they are there to test the rules.
        var road: [RoadFrame]?
        if args.contains("--replayed"), !session.meta.synthetic {
            let dir = root.deletingLastPathComponent().appending(path: "detections/\(url.lastPathComponent)")
            let replayed = try JSONLines.readIfPresent(DetectionFrame.self, from: dir.appending(path: SessionLayout.detections))
            if !replayed.isEmpty { frames = replayed }
            let r = try JSONLines.readIfPresent(RoadFrame.self, from: dir.appending(path: SessionLayout.road))
            if !r.isEmpty { road = r }
        }
        guard let labels = try SessionLabels.read(from: url), !frames.isEmpty else {
            print("\(url.lastPathComponent)  skipped (no detections)")
            continue
        }
        let result = SessionRiskRunner.run(session, detections: frames, road: road, heat: try heatOption(args))
        for o in LabelEvaluator.signals(labels, tracks: result.tracks, videoStart: result.videoStart) {
            if !args.contains("--quiet") || !o.passed { print("\(url.lastPathComponent)  \(o)") }
            if o.track == nil { signals.unmatched += 1; continue }
            if o.label.side == "none" {
                signals.off += 1
                if o.passed { signals.offQuiet += 1 }
            } else {
                signals.on += 1
                if o.passed { signals.onRead += 1 }
            }
        }
        for o in LabelEvaluator.evaluate(labels, events: result.events, videoStart: result.videoStart,
                                         tracks: result.tracks) {
            if !args.contains("--quiet") || !o.passed { print("\(url.lastPathComponent)  \(labels.scenario ?? "")  \(o)") }
            if o.discounted { skipped += 1; continue }
            for k in o.expectation.kinds where labels.scenario == nil {
                var c = byKind[k] ?? (0, 0, 0, 0)
                if o.expectation.shouldWarn { c.real += 1; if o.passed { c.kept += 1 } } else { c.wrong += 1; if !o.passed { c.left += 1 } }
                byKind[k] = c
            }
            if o.expectation.shouldWarn {
                shouldWarn += 1
                if o.passed { warned += 1 }
                if let m = o.margin { margins.append(m) }
            } else {
                let duration = session.meta.duration ?? 0
                quietSeconds += min(o.expectation.to ?? duration, duration) - max(o.expectation.from ?? 0, 0)
                falseAlerts += o.falseAlerts
            }
        }
    }
    print("")
    print("Should warn:   \(warned) / \(shouldWarn) early enough"
          + (skipped > 0 ? " (\(skipped) pedestrian label(s) left out: driver already slowing)" : "")
          + (margins.isEmpty ? "" : ", warning time min \(f(margins.min()!, 2)) s, median \(f(margins.sorted()[margins.count / 2], 2)) s"))
    if quietSeconds > 0 {
        let per30 = Double(falseAlerts) / (quietSeconds / 1800)
        print("Normal driving: \(falseAlerts) false alert(s) in \(f(quietSeconds / 60, 1)) min "
              + "(\(f(per30, 2)) per 30 min; target < 1)")
    }
    if signals.on + signals.off + signals.unmatched > 0 {
        print("\nTurn signals (labelled): read on \(signals.onRead) / \(signals.on) blinking (target ≥ 80 %), "
              + "quiet on \(signals.offQuiet) / \(signals.off) not blinking"
              + (signals.unmatched > 0 ? ", \(signals.unmatched) label(s) matched no track" : ""))
    }
    if !byKind.isEmpty {
        print("\nReal drives, by alert kind (labelled clips):")
        print("  kind              real alerts still given   false alarms still given")
        for (k, c) in byKind.sorted(by: { $0.key < $1.key }) {
            print("  " + k.padding(toLength: 18, withPad: " ", startingAt: 0)
                  + "\(c.kept) / \(c.real)".padding(toLength: 26, withPad: " ", startingAt: 0) + "\(c.left) / \(c.wrong)")
        }
    }
}

/// `ida-replay summary <session>`: what the trip-summary screen shows, as text.
func runSummary(_ args: [String]) throws {
    let session = try RecordedSession(folder: try sessionURL(args))
    let trip = TripSummary.build(session)
    print("\(session.meta.sessionId)")
    print("  \(f(trip.duration / 60, 1)) min, \(f(trip.distance / 1000, 2)) km, moving \(f(trip.movingTime / 60, 1)) min")
    print("  average \(trip.averageSpeed.map { f($0 * 3.6, 0) } ?? "–") km/h, top \(trip.maxSpeed.map { f($0 * 3.6, 0) } ?? "–") km/h")
    let levels: [AlertLevel] = [.critical, .warning, .caution, .info]
    print("  alerts (\(trip.alertSource.rawValue)): " + levels.map { "\(trip.count($0)) \($0)" }.joined(separator: ", "))
    print("  key moments: \(trip.keyMoments.count) in \(trip.episodes.count) episodes")
    for m in trip.moments {
        let d = m.distance.map { " \(f($0, 0)) m" } ?? ""
        let g: String
        if case .hardBrake(let x) = m.what { g = " \(f(x, 2)) g" } else { g = "" }
        print("  \(f(m.videoTime, 1).padding(toLength: 7, withPad: " ", startingAt: 0)) s  \(m.level)  \(m.text)\(d)\(g)")
    }
}
