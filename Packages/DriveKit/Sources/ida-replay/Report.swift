import CryptoKit
import DriveCore
import Foundation
import Replay
import Risk

/// One Core ML model as a content hash, so a report says exactly which weights it measured.
struct ModelVersion: Codable, Equatable {
    var name: String
    /// First 12 hex digits of SHA-256 over the package's files (relative path + bytes, sorted).
    var sha: String
    var bytes: Int

    static func of(_ linked: URL) throws -> ModelVersion {
        let fm = FileManager.default
        // A symlinked package (a scratch model set) would otherwise enumerate as empty.
        let package = linked.resolvingSymlinksInPath()
        var files: [(String, URL)] = []
        let base = package.standardizedFileURL.path
        if let e = fm.enumerator(at: package, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in e where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                files.append((String(url.standardizedFileURL.path.dropFirst(base.count)), url))
            }
        }
        var hasher = SHA256()
        var bytes = 0
        for (rel, url) in files.sorted(by: { $0.0 < $1.0 }) {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            hasher.update(data: Data(rel.utf8))
            hasher.update(data: data)
            bytes += data.count
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return ModelVersion(name: linked.deletingPathExtension().lastPathComponent, sha: String(hex.prefix(12)), bytes: bytes)
    }

    /// Every .mlpackage directly in `folder`, by name.
    static func all(in folder: URL) -> [ModelVersion] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.pathExtension == "mlpackage" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { try? of($0) }
    }

    /// One short id for a set of models: changes when any of them does.
    static func setID(_ models: [ModelVersion]) -> String {
        let joined = models.sorted { $0.name < $1.name }.map { "\($0.name)=\($0.sha)" }.joined(separator: ",")
        return SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined().prefix(8).description
    }
}

/// `models.json` next to a replay's detections.jsonl: the models that produced them.
struct DetectionProvenance: Codable {
    var created: Date
    var detector: ModelVersion
    var road: [ModelVersion]

    static let file = "models.json"
}

/// What `ida-replay report` saves (report.json); report.md is written from it.
struct EvaluationReport: Codable {
    var created: Date
    var commit: String
    var note: String?
    /// Models the app would ship now: App/IDA/Models, plus the replay detector (models/detector).
    var models: [ModelVersion]
    var modelSet: String
    /// Sessions whose replayed detections were made with other models than these (or unknown ones):
    /// their figures are for those models, not this set.
    var staleDetections: [String]
    /// Every frame (what replay can do), the phone's analysis rates when cool ("nominal": detector
    /// 20/s, lanes 10/s, signs 4/s), and when hot ("serious").
    var full: Evaluation
    var cool: Evaluation
    var hot: Evaluation
}

/// `ida-replay report [<folder>]`: the whole evaluation at full rate and as a hot phone would run,
/// saved per model version in data/reports/<date>_<model set>/ (report.md, report.json), compared
/// with the report before it.
func runReport(_ args: [String]) throws {
    let values = Set(["--note", "--out", "--detections", "--models"].compactMap { option($0, in: args) })
    let root = URL(filePath: args.dropFirst().first { !$0.hasPrefix("--") && !values.contains($0) } ?? "data/sessions",
                   directoryHint: .isDirectory)
    let out = option("--out", in: args).map { URL(filePath: $0, directoryHint: .isDirectory) }
        ?? root.deletingLastPathComponent().appending(path: "reports", directoryHint: .isDirectory)

    // --detections <folder>: replayed detections by session name (default data/detections), e.g. made
    // with compressed models; --models <folder>: the models they came from (default App/IDA/Models).
    let detections = option("--detections", in: args).map { URL(filePath: $0, directoryHint: .isDirectory) }
        ?? root.deletingLastPathComponent().appending(path: "detections", directoryHint: .isDirectory)
    var models: [ModelVersion]
    if let folder = option("--models", in: args) {
        models = ModelVersion.all(in: URL(filePath: folder, directoryHint: .isDirectory))
    } else {
        models = (try? findFolder("App/IDA/Models")).map(ModelVersion.all(in:)) ?? []
        if let detector = try? findModel(), let v = try? ModelVersion.of(detector) {
            models.append(ModelVersion(name: "replay:" + v.name, sha: v.sha, bytes: v.bytes))
        }
    }
    guard !models.isEmpty else { throw CLIError(description: "No models found (App/IDA/Models, models/detector).") }
    let modelSet = ModelVersion.setID(models)
    let current = Set(models.map(\.sha))

    // Replayed detections made with other models don't measure this set: list them.
    var stale: [String] = []
    for url in SessionLayout.sessions(in: root) where (try? SessionMeta.read(from: url))?.synthetic != true {
        let dir = detections.appending(path: url.lastPathComponent)
        guard FileManager.default.fileExists(atPath: dir.appending(path: SessionLayout.detections).path) else { continue }
        let file = dir.appending(path: DetectionProvenance.file)
        guard let data = try? Data(contentsOf: file),
              let p = try? JSONDecoder.iso.decode(DetectionProvenance.self, from: data) else {
            stale.append("\(url.lastPathComponent) (models unknown)")
            continue
        }
        let used = [p.detector] + p.road
        if !used.allSatisfy({ current.contains($0.sha) }) { stale.append(url.lastPathComponent) }
    }

    print("Models \(modelSet): " + models.map { "\($0.name) \($0.sha)" }.joined(separator: ", "))
    print("Evaluating every frame…")
    let full = try Evaluator.run(root: root, replayed: true, heat: nil, detections: detections)
    guard !full.sessions.isEmpty else { throw CLIError(description: "No sessions with labels.json in \(root.path).") }
    print("Evaluating at the phone's rates, cool (nominal)…")
    let cool = try Evaluator.run(root: root, replayed: true, heat: .nominal, detections: detections)
    print("Evaluating as a hot phone (serious)…")
    let hot = try Evaluator.run(root: root, replayed: true, heat: .serious, detections: detections)

    let report = EvaluationReport(created: Date(), commit: gitCommit(), note: option("--note", in: args),
                                  models: models, modelSet: modelSet, staleDetections: stale, full: full, cool: cool, hot: hot)
    let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false)
        .timeSeparator(.omitted)).prefix(15)
    let folder = out.appending(path: "\(stamp)_\(modelSet)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let previous = latestReport(in: out, before: folder)
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    enc.dateEncodingStrategy = .iso8601
    try enc.encode(report).write(to: folder.appending(path: "report.json"))
    let md = reportMarkdown(report, previous: previous)
    try md.write(to: folder.appending(path: "report.md"), atomically: true, encoding: .utf8)
    print("")
    print(md)
    print("Written: \(folder.path)")
}

extension JSONDecoder {
    static var iso: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

/// Short commit, with "+" when there are uncommitted changes (as the app's build stamp).
func gitCommit() -> String {
    func git(_ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/git")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard let hash = git(["rev-parse", "--short", "HEAD"]), !hash.isEmpty else { return "unknown" }
    let dirty = !(git(["status", "--porcelain", "--untracked-files=no"]) ?? "").isEmpty
    return hash + (dirty ? "+" : "")
}

func latestReport(in folder: URL, before current: URL) -> EvaluationReport? {
    let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    return items.filter { $0.lastPathComponent < current.lastPathComponent }
        .sorted { $0.lastPathComponent > $1.lastPathComponent }
        .lazy.compactMap { try? JSONDecoder.iso.decode(EvaluationReport.self, from: Data(contentsOf: $0.appending(path: "report.json"))) }
        .first
}

func reportMarkdown(_ r: EvaluationReport, previous p: EvaluationReport?) -> String {
    func pct(_ a: Int, _ b: Int) -> String { b > 0 ? "\(a) / \(b) (\(f(100 * Double(a) / Double(b), 0)) %)" : "–" }
    func opt(_ v: Double?, _ d: Int = 2) -> String { v.map { f($0, d) } ?? "–" }
    func delta(_ now: Double?, _ before: Double?, digits: Int = 2, lowerIsBetter: Bool) -> String {
        guard let now, let before else { return "" }
        let d = now - before
        guard abs(d) >= pow(10, -Double(digits)) / 2 else { return " (=)" }
        let better = lowerIsBetter ? d < 0 : d > 0
        return " (\(d > 0 ? "+" : "")\(f(d, digits)) \(better ? "better" : "worse"))"
    }
    let real = r.full.sessions.filter { !$0.synthetic }
    var s = """
        # IDA evaluation report

        - Created: \(r.created.formatted(.iso8601))
        - Commit: \(r.commit)
        - Model set: **\(r.modelSet)**\(p.map { $0.modelSet == r.modelSet ? " (same as previous report)" : " (previous: \($0.modelSet))" } ?? "")
        - Drives: \(real.count) real (\(f(real.map(\.minutes).reduce(0, +), 0)) min), \(r.full.sessions.count - real.count) synthetic
        \(r.note.map { "- Note: \($0)\n" } ?? "")
        """
    if !r.staleDetections.isEmpty {
        s += "\n> **Replayed detections not from this model set** (run `ida-replay detect <session> --road --no-video` again): "
            + r.staleDetections.joined(separator: ", ") + "\n"
    }

    s += "\n## Alerts\n\nThe phone analyses fewer frames than replay can (and fewer still when hot), so the "
        + "middle column is what the phone does on a cool day. Changes are against the previous report.\n\n"
    s += "| | Every frame | Phone, cool | Phone, hot (serious) |\n|---|---|---|---|\n"
    let (fw, cw, hw) = (r.full.total, r.cool.total, r.hot.total)
    let pc = p?.cool.total
    s += "| Should warn, early enough | \(pct(fw.warned, fw.shouldWarn)) | \(pct(cw.warned, cw.shouldWarn))"
        + "\(delta(cw.warnedShare.map { $0 * 100 }, pc?.warnedShare.map { $0 * 100 }, digits: 0, lowerIsBetter: false)) | \(pct(hw.warned, hw.shouldWarn)) |\n"
    s += "| Warning time, median (s) | \(opt(fw.medianMargin)) | \(opt(cw.medianMargin)) | \(opt(hw.medianMargin)) |\n"
    s += "| False alerts per 30 min (target < 1) | \(opt(fw.falsePer30)) | \(opt(cw.falsePer30))"
        + "\(delta(cw.falsePer30, pc?.falsePer30, lowerIsBetter: true)) | \(opt(hw.falsePer30)) |\n"
    s += "| False alerts / normal driving | \(fw.falseAlerts) in \(f(fw.quietSeconds / 60, 1)) min | "
        + "\(cw.falseAlerts) in \(f(cw.quietSeconds / 60, 1)) min | \(hw.falseAlerts) in \(f(hw.quietSeconds / 60, 1)) min |\n"
    let (fs, cs, hs) = (r.full.signals, r.cool.signals, r.hot.signals)
    s += "| Turn signals read (target ≥ 80 %) | \(pct(fs.onRead, fs.on)) | \(pct(cs.onRead, cs.on)) | \(pct(hs.onRead, hs.on)) |\n"
    s += "| Turn signals quiet when not blinking | \(pct(fs.offQuiet, fs.off)) | \(pct(cs.offQuiet, cs.off)) | \(pct(hs.offQuiet, hs.off)) |\n"

    s += "\n## By conditions (real drives, phone cool)\n\n"
    s += "Day/night from the camera's exposure; speed band from GPS at the moment; other tags from labels.json.\n\n"
    s += "| Conditions | Should warn | False alerts | Normal driving | Per 30 min |\n|---|---|---|---|---|\n"
    let order = ["day", "night", "≤ 60 km/h", "60–90 km/h", "> 90 km/h"]
    let keys = r.cool.byCondition.keys.sorted { (order.firstIndex(of: $0) ?? 99, $0) < (order.firstIndex(of: $1) ?? 99, $1) }
    for k in keys {
        let c = r.cool.byCondition[k]!
        s += "| \(k) | \(pct(c.warned, c.shouldWarn)) | \(c.falseAlerts) | \(f(c.quietSeconds / 60, 1)) min | \(opt(c.falsePer30)) |\n"
    }
    let missing = ["day", "night", "> 90 km/h", "rain"].filter { (r.cool.byCondition[$0]?.shouldWarn ?? 0) == 0 }
    if !missing.isEmpty { s += "\nNo labelled warnings yet for: \(missing.joined(separator: ", ")).\n" }

    s += "\n## By alert kind (real drives, phone cool; every frame and hot in brackets)\n\n"
        + "| Kind | Real alerts still given | False alarms still given |\n|---|---|---|\n"
    for (k, c) in r.cool.byKind.sorted(by: { $0.key < $1.key }) {
        let fk = r.full.byKind[k] ?? .init(), hk = r.hot.byKind[k] ?? .init()
        let before = p?.cool.byKind[k]
        let note = before.map { b in b.kept == c.kept && b.left == c.left ? "" : " (was \(b.kept) / \(b.real) · \(b.left) / \(b.wrong))" } ?? ""
        s += "| \(k) | \(c.kept) / \(c.real) (\(fk.kept), \(hk.kept)) | \(c.left) / \(c.wrong) (\(fk.left), \(hk.left))\(note) |\n"
    }

    s += "\n## Detection and tracking by class (real drives, every frame)\n\n"
    s += "No hand-drawn boxes yet, so not precision/recall: how often and how steadily each class is seen. "
        + "Short tracks (< 0.5 s) are mostly false detections.\n\n"
    s += "| Class | Detections / frame | Median confidence | Tracks | Median track (s) | Short tracks |\n|---|---|---|---|---|---|\n"
    for (k, c) in r.full.classes.sorted(by: { $0.value.perFrame > $1.value.perFrame }) {
        let b = p?.full.classes[k]
        let shortDelta = b.map { delta(c.shortTrackShare * 100, $0.shortTrackShare * 100, digits: 0, lowerIsBetter: true) } ?? ""
        let tracked = c.tracks > 0
            ? "\(c.tracks) | \(f(c.medianTrackSeconds, 1)) | \(f(c.shortTrackShare * 100, 0)) %\(shortDelta)" : "not tracked | – | –"
        s += "| \(k) | \(f(c.perFrame, 2)) | \(f(c.medianConfidence, 2)) | \(tracked) |\n"
    }

    s += "\n## Sessions (phone cool)\n\n| Session | Minutes | Detections | Should warn | False alerts | Failures |\n|---|---|---|---|---|---|\n"
    for x in r.cool.sessions {
        s += "| \(x.name)\(x.scenario.map { " (\($0))" } ?? "") | \(f(x.minutes, 1)) | \(x.detections) | \(x.counts.warned) / \(x.counts.shouldWarn) | \(x.counts.falseAlerts) | \(x.failures.count) |\n"
    }

    s += "\n## Models\n\n| Model | SHA-256 (12) | Size |\n|---|---|---|\n"
    for m in r.models {
        let changed = p.map { prev in prev.models.first { $0.name == m.name }.map { $0.sha != m.sha ? " (changed)" : "" } ?? " (new)" } ?? ""
        s += "| \(m.name) | `\(m.sha)`\(changed) | \(f(Double(m.bytes) / 1_048_576, 1)) MB |\n"
    }
    return s
}
