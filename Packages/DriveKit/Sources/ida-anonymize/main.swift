import Anonymizer
import DriveCore
import Foundation

// ida-anonymize: blur faces and number plates in recorded sessions.
// See docs/07-privacy-and-anonymization.md.

let usage = """
    ida-anonymize — blur faces and number plates in a recorded session

    USAGE
      ida-anonymize <session> [options]

    OPTIONS
      --out <folder>     where the anonymised session folder is created (default: data/anonymized)
      --plates <model>   Core ML number-plate detector (.mlpackage / .mlmodelc).
                         Default: models/plates/plate-detector-s.mlpackage in this folder or a parent.
      --no-plates        blur faces only (NOT enough for sessions you keep)
      --people <model>   object detector whose "person" boxes get their head blurred too.
                         Default: App/IDA/Models/IDAObjectDetector.mlpackage in this folder or a parent.
      --no-people        rely on face detection alone (misses faces turned away or far off)
      --delete-raw       delete the input session after a successful run
      --force            re-run on a session that is already anonymised

    The input is never modified. A contact sheet (anonymization_review.jpg) is written into the
    output session: look at it before using the session for anything.
    """

func option(_ name: String, in args: [String]) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func run(_ args: [String]) async throws {
    if args.isEmpty || args.contains("--help") || args.contains("-h") {
        print(usage)
        return
    }
    let valueOptions: Set<String> = ["--out", "--plates", "--people"]
    var positional: [String] = []
    var skip = false
    for a in args {
        if skip { skip = false; continue }
        if valueOptions.contains(a) { skip = true; continue }
        if !a.hasPrefix("--") { positional.append(a) }
    }
    guard let path = positional.first else { print(usage); exit(2) }
    let input = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
    guard SessionLayout.isSession(input) else {
        throw CLIError("\(path) is not a session folder (no meta.json).")
    }

    let outRoot = URL(filePath: option("--out", in: args) ?? "data/anonymized", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: outRoot, withIntermediateDirectories: true)
    let output = outRoot.appending(path: input.lastPathComponent, directoryHint: .isDirectory).standardizedFileURL
    guard output != input else { throw CLIError("--out must be a different folder from the input's.") }

    var plates: URL?
    if !args.contains("--no-plates") {
        plates = option("--plates", in: args).map { URL(filePath: $0) } ?? findUpwards("models/plates/plate-detector-s.mlpackage")
        guard plates != nil else {
            throw CLIError("""
                No number-plate model found. Export one first (see ml/src/ida_ml/plates.py):
                  cd ml && uv sync --extra export && uv run ida-export-plates
                or pass --no-plates to blur faces only.
                """)
        }
    } else {
        FileHandle.standardError.write(Data("warning: --no-plates: number plates will NOT be blurred.\n".utf8))
    }

    var people: URL?
    if !args.contains("--no-people") {
        people = option("--people", in: args).map { URL(filePath: $0) }
            ?? findUpwards("App/IDA/Models/IDAObjectDetector.mlpackage")
        guard people != nil else {
            throw CLIError("""
                No object detector found for blurring people's heads. Export it first:
                  cd ml && uv sync --extra export && uv run ida-export-detector
                or pass --no-people to rely on face detection alone.
                """)
        }
    } else {
        FileHandle.standardError.write(Data("warning: --no-people: faces turned away or far off may stay sharp.\n".utf8))
    }

    var anonymizer = SessionAnonymizer(plateModelURL: plates, personModelURL: people)
    anonymizer.force = args.contains("--force")
    let start = Date()
    let summary = try await anonymizer.run(input: input, output: output) { done, total in
        let pct = total > 0 ? Int(Double(done) / Double(total) * 100) : 0
        FileHandle.standardError.write(Data("\r  \(done)/\(total) frames (\(pct)%)".utf8))
    }
    FileHandle.standardError.write(Data("\n".utf8))
    let secs = Date().timeIntervalSince(start)
    print("""
        Anonymised session: \(summary.output.path)
          frames            \(summary.frames) (\(String(format: "%.1f", Double(summary.frames) / max(secs, 0.001))) fps)
          frames blurred    \(summary.framesWithRegions)
          face detections   \(summary.faces)
          plate detections  \(summary.plates)\(summary.plateDetector == nil ? "  (plates NOT checked)" : "")
          person heads      \(summary.heads)\(summary.personDetector == nil ? "  (people NOT checked)" : "")
          review sheet      \(summary.reviewSheet?.path ?? "none (nothing detected)")
        """)
    if args.contains("--delete-raw") {
        try FileManager.default.removeItem(at: input)
        print("Deleted raw session \(input.path)")
    }
}

/// Looks for `path` in this folder or a parent, so the tool works from the repo root and from
/// Packages/DriveKit alike.
func findUpwards(_ path: String) -> URL? {
    var dir = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
    for _ in 0..<6 {
        let candidate = dir.appending(path: path)
        if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        dir = dir.deletingLastPathComponent()
    }
    return nil
}

struct CLIError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

do {
    try await run(Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}
