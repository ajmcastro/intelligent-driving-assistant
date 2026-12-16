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
/// false-alert rate (M2 "done when"). The scoring itself is `Evaluator` (shared with `report`).
func runEval(_ args: [String]) throws {
    let values = Set(["--heat", "--detections"].compactMap { option($0, in: args) })
    let root = URL(filePath: args.dropFirst().first { !$0.hasPrefix("--") && !values.contains($0) } ?? "data/sessions",
                   directoryHint: .isDirectory)
    let quiet = args.contains("--quiet")
    let detections = option("--detections", in: args).map { URL(filePath: $0, directoryHint: .isDirectory) }
    let ev = try Evaluator.run(root: root, replayed: args.contains("--replayed"), heat: try heatOption(args),
                               detections: detections) { line, passed in
        if !quiet || !passed { print(line) }
    }
    guard !ev.sessions.isEmpty else { throw CLIError(description: "No sessions with labels.json in \(root.path).") }
    print("")
    print(evalSummary(ev))
}

/// The closing lines of `eval`: totals, turn signals and the per-kind table.
func evalSummary(_ ev: Evaluation) -> String {
    let t = ev.total
    var lines: [String] = []
    lines.append("Should warn:   \(t.warned) / \(t.shouldWarn) early enough"
          + (t.discounted > 0 ? " (\(t.discounted) pedestrian label(s) left out: driver already slowing)" : "")
          + (t.margins.isEmpty ? "" : ", warning time min \(f(t.margins.min()!, 2)) s, median \(f(t.medianMargin!, 2)) s"))
    if let per30 = t.falsePer30 {
        lines.append("Normal driving: \(t.falseAlerts) false alert(s) in \(f(t.quietSeconds / 60, 1)) min "
              + "(\(f(per30, 2)) per 30 min; target < 1)")
    }
    let s = ev.signals
    if s.on + s.off + s.unmatched > 0 {
        lines.append("\nTurn signals (labelled): read on \(s.onRead) / \(s.on) blinking (target ≥ 80 %), "
              + "quiet on \(s.offQuiet) / \(s.off) not blinking"
              + (s.unmatched > 0 ? ", \(s.unmatched) label(s) matched no track" : ""))
    }
    if !ev.byKind.isEmpty {
        lines.append("\nReal drives, by alert kind (labelled clips):")
        lines.append("  kind              real alerts still given   false alarms still given")
        for (k, c) in ev.byKind.sorted(by: { $0.key < $1.key }) {
            lines.append("  " + k.padding(toLength: 18, withPad: " ", startingAt: 0)
                  + "\(c.kept) / \(c.real)".padding(toLength: 26, withPad: " ", startingAt: 0) + "\(c.left) / \(c.wrong)")
        }
    }
    return lines.joined(separator: "\n")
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
