import DriveCore
import Foundation
import Replay

// ida-replay: inspect and replay recorded IDA sessions on the Mac.
// Run `swift run ida-replay help` for usage.

let usage = """
    ida-replay — inspect recorded drive sessions

    USAGE
      ida-replay list   <folder>                     List sessions inside a folder
      ida-replay check  <session>                    Quality report (frames, sensor rates, thermal; rates, memory and stalls over time)
      ida-replay events <session> [options]          Print the merged, time-ordered sensor stream
          --from <s>        start at this many seconds into the video (default 0)
          --seconds <s>     how many seconds to print (default 1)
          --kinds <list>    comma list of frame,location,motion,heading,device (default all)
      ida-replay brakes <session> [--threshold g]    Strong braking moments, to check video/sensor sync
      ida-replay summary <session>                   Trip summary: distance, speeds, alerts and hard braking
      ida-replay demo   [--out <folder>] [--duration s] [--car cx5|cx60|mx5|kodiaq|pajero]
                        [--scenario <name>|all]      Generate synthetic demo session(s); scenarios:
                                                     following, stopped-traffic, lead-braking, steady,
                                                     road-rules, lane-drift, town, arrow-lights, cut-in, pedestrian,
                                                     cyclist, animal, child
      ida-replay detect <session> [options]          Run the object detector on every frame
          --model <path>    Core ML detector (default models/detector/yolo11s-coco.mlpackage)
          --out <folder>    output (default data/detections/<session name>)
          --confidence <p>  lowest confidence kept (default 0.35)
          --no-video        skip the annotated video
          --from S --seconds N   only that part of the drive
          --road [folder]   also read lanes, lights and signs → road.jsonl (models from App/IDA/Models)
                                                     Writes detections.jsonl and annotated.mov, and
                                                     compares with the live detections if present
      ida-replay risk   <session> [options]          Tracking, distance, hazards and alerts
          --detections <path>  detections.jsonl or its folder (default: live, else data/detections/<name>)
          --road <path>        road.jsonl or its folder (default: the session's, from recording)
          --out <folder>       output (default data/risk/<session name>)
          --heat <level>       only the frames the live app would analyse when the phone is nominal,
                               fair, serious or critical (also for eval)
                                                     Writes tracks.jsonl and alerts.jsonl; checks labels.json
      ida-replay bench  <model-folder>… [--runs n] [--units all|ane|gpu|cpu]
                                                     Time every .mlpackage in each folder on this Mac, side by side
      ida-replay compare <detections A> <detections B>
                                                     Two `detect --road` runs of one drive, frame by frame
      ida-replay markings <image-folder> [options]   Crossing / stop-line finder on still images (JSON lines)
          --models <folder> lane model folder (default App/IDA/Models)
          --min-run, --max-gap, --contrast, --band-bars, --band-rows   tuning overrides
      ida-replay eval   [<folder>]                   Run `risk` on every labelled session (default data/sessions)
                        --replayed: use data/detections/<name> (detect --road) when present, real drives only; --quiet: failures only
                        --detections <folder>: replayed detections from another folder (by session name)
                                                     and report warning times and false alerts
      ida-replay report [<folder>] [--note text] [--out <folder>] [--detections <folder>] [--models <folder>]
                                                     The evaluation at every frame and as a hot phone, by
                                                     conditions, alert kind and object class; saved per model
                                                     version in data/reports/<date>_<model set>, compared
                                                     with the previous report
    """

struct CLIError: Error, CustomStringConvertible {
    var description: String
}

func option(_ name: String, in args: [String]) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func sessionURL(_ args: [String]) throws -> URL {
    guard let path = args.dropFirst().first(where: { !$0.hasPrefix("--") }) else {
        throw CLIError(description: "Missing <session> path.\n\n\(usage)")
    }
    let url = URL(filePath: path, directoryHint: .isDirectory)
    guard SessionLayout.isSession(url) else {
        throw CLIError(description: "\(path) is not a session folder (no meta.json).")
    }
    return url
}

func f(_ v: Double, _ digits: Int = 3) -> String { String(format: "%.\(digits)f", v) }

func describe(_ e: ReplayEvent, start: Double) -> String {
    let rel = f(e.time - start)
    switch e {
    case .frame(let s):
        return "\(rel)  frame     #\(s.i)" + (s.exposureS.map { "  exp 1/\(Int((1 / $0).rounded()))s" } ?? "")
            + (s.iso.map { "  iso \(Int($0))" } ?? "")
    case .location(let s):
        return "\(rel)  location  \(f(s.lat, 6)), \(f(s.lon, 6))  \(s.speedKmh.map { f($0, 1) } ?? "–") km/h  "
            + "course \(f(s.course, 0))°  ±\(f(s.hAcc, 0)) m"
    case .motion(let s):
        return "\(rel)  motion    g(\(f(s.gx, 2)), \(f(s.gy, 2)), \(f(s.gz, 2)))  "
            + "a(\(f(s.ax, 3)), \(f(s.ay, 3)), \(f(s.az, 3)))"
    case .heading(let s):
        return "\(rel)  heading   \(f(s.trueHeading, 0))° true  \(f(s.magnetic, 0))° mag"
    case .device(let s):
        return "\(rel)  device    \(s.thermal.rawValue)  battery \(Int(s.battery * 100))%  "
            + "\(f(s.fps, 1)) fps  dropped \(s.framesDropped)"
    }
}

func run(_ args: [String]) async throws {
    guard let command = args.first else {
        print(usage)
        return
    }
    switch command {
    case "list":
        let root = URL(filePath: args.count > 1 ? args[1] : ".", directoryHint: .isDirectory)
        let sessions = SessionLayout.sessions(in: root)
        if sessions.isEmpty { print("No sessions in \(root.path).") }
        for url in sessions {
            let meta = try? SessionMeta.read(from: url)
            let duration = meta?.duration.map { f($0, 0) + " s" } ?? "?"
            print("\(url.lastPathComponent)  \(duration)  \(meta?.anonymization.status.rawValue ?? "?")"
                  + (meta?.synthetic == true ? "  (synthetic)" : ""))
        }

    case "check":
        let session = try RecordedSession(folder: try sessionURL(args))
        var count = 0
        if FileManager.default.fileExists(atPath: session.videoURL.path) {
            let reader = try await VideoFrameReader(url: session.videoURL)
            while try reader.next() != nil { count += 1 }
        }
        print(SessionCheck(session: session, videoFrameCount: count))

    case "events":
        let session = try RecordedSession(folder: try sessionURL(args))
        guard let start = session.startTime else { throw CLIError(description: "Session has no frames.") }
        let from = Double(option("--from", in: args) ?? "0") ?? 0
        let seconds = Double(option("--seconds", in: args) ?? "1") ?? 1
        let kinds = option("--kinds", in: args).map { Set($0.split(separator: ",").map(String.init)) }
        for e in session.events() where e.time >= start + from && e.time < start + from + seconds {
            if let kinds, !kinds.contains(e.kind) { continue }
            print(describe(e, start: start))
        }

    case "brakes":
        let session = try RecordedSession(folder: try sessionURL(args))
        let threshold = Double(option("--threshold", in: args) ?? "0.25") ?? 0.25
        let events = BrakeEventFinder.find(in: session, threshold: threshold)
        if events.isEmpty { print("No longitudinal acceleration above \(threshold) g.") }
        print("Open video.mov at these times and check the car visibly brakes/accelerates there:")
        for e in events {
            print("  video \(e.videoTime.map { f($0, 2) } ?? "?") s   \(f(e.deceleration, 2)) g")
        }

    case "summary":
        try runSummary(args)

    case "demo":
        let out = URL(filePath: option("--out", in: args) ?? "data/sessions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let names = option("--scenario", in: args).map { $0 == "all" ? DemoSessionBuilder.Scenario.allCases.map(\.rawValue) : [$0] }
            ?? [DemoSessionBuilder.Scenario.following.rawValue]
        for name in names {
            guard let scenario = DemoSessionBuilder.Scenario(rawValue: name) else {
                throw CLIError(description: "Unknown scenario \(name).")
            }
            var builder = DemoSessionBuilder.scenario(scenario)
            if let d = option("--duration", in: args).flatMap(Double.init) { builder.duration = d }
            if let id = option("--car", in: args) {
                guard let car = CarProfile.defaults.first(where: { $0.id == id }) else {
                    throw CLIError(description: "Unknown car \(id).")
                }
                builder.car = car
            }
            let folder = try await builder.build(in: out)
            print("Demo session (\(name)) written to \(folder.path)")
            // Folder names have one-second resolution; keep scenarios apart.
            if names.count > 1 { try await Task.sleep(for: .seconds(1.1)) }
        }

    case "detect":
        try await runDetect(args)

    case "risk":
        try runRisk(args)

    case "eval":
        try runEval(args)

    case "report":
        try runReport(args)

    case "bench":
        try await runBench(args)

    case "compare":
        try runCompare(args)

    case "markings":
        try await runMarkings(args)

    case "help", "-h", "--help":
        print(usage)

    default:
        throw CLIError(description: "Unknown command \(command).\n\n\(usage)")
    }
}

do {
    try await run(Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}
