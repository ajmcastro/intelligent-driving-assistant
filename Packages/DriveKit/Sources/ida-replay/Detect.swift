import CoreMedia
import DriveCore
import Foundation
import Perception
import Recording
import Replay

/// `ida-replay detect`: runs the detector on every frame of a session, writes `detections.jsonl`
/// and an annotated video, and compares with the live detections saved while recording.
func runDetect(_ args: [String]) async throws {
    let url = try sessionURL(args)
    let session = try RecordedSession(folder: url)
    guard !session.frames.isEmpty else { throw CLIError(description: "Session has no frames.") }

    let modelURL = try option("--model", in: args).map { URL(filePath: $0) } ?? findModel()
    let out = option("--out", in: args).map { URL(filePath: $0, directoryHint: .isDirectory) }
        // data/sessions/<name> → data/detections/<name>
        ?? url.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "detections/\(url.lastPathComponent)", directoryHint: .isDirectory)
    let writeVideo = !args.contains("--no-video")
    var options = Detector.Options()
    if let c = option("--confidence", in: args).flatMap(Double.init) { options.minConfidence = c }

    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let detectionsURL = out.appending(path: SessionLayout.detections)
    try? FileManager.default.removeItem(at: detectionsURL)
    let detector = try await Detector(modelURL: modelURL, options: options)
    let reader = try await VideoFrameReader(url: session.videoURL)
    let writer = try JSONLinesWriter(url: detectionsURL)
    let videoURL = out.appending(path: "annotated.mov")
    var video: VideoFileWriter?
    if writeVideo {
        try? FileManager.default.removeItem(at: videoURL)
        video = try VideoFileWriter(url: videoURL, settings: VideoSettings(
            width: reader.width, height: reader.height, codec: .hevc, bitRate: 8_000_000, expectsRealTime: false))
    }
    let car = session.meta.car

    print("Detecting with \(detector.modelName) on \(session.frames.count) frames…")
    var results: [DetectionFrame] = []
    var counts: [ObjectClass: Int] = [:]
    var totalMs = 0.0
    let started = Date()
    while let frame = try reader.next() {
        guard frame.index < session.frames.count else { break }
        let t = session.frames[frame.index].t
        let begin = HostClock.now()
        let det = try await detector.detect(frame.pixelBuffer)
        let ms = (HostClock.now() - begin) * 1000
        totalMs += ms
        let result = DetectionFrame(t: t, i: frame.index, ms: ms, det: det)
        try writer.append(result)
        results.append(result)
        for d in det { counts[d.cls, default: 0] += 1 }

        if let video {
            var geometry: (Double, Double, CameraIntrinsics)?
            if let car, let k = session.intrinsics(atFrame: frame.index)?
                .scaled(toWidth: reader.width, height: reader.height) {
                let pitch = session.motion(at: t).map { Geometry.pitch(deviceGravity: $0.gravity) } ?? car.pitch
                geometry = (car.cameraHeight, pitch, k)
            }
            DetectionRenderer.draw(det, on: frame.pixelBuffer, geometry: geometry)
            _ = try video.append(frame.pixelBuffer,
                                 presentationTime: CMTime(seconds: frame.videoTime, preferredTimescale: 600))
        }
        if frame.index % 300 == 299 { print("  \(frame.index + 1) frames") }
    }
    try writer.close()
    try await video?.finish()

    let n = max(results.count, 1)
    print("""

        Frames:        \(results.count) in \(String(format: "%.1f", Date().timeIntervalSince(started))) s
        Model time:    \(String(format: "%.1f", totalMs / Double(n))) ms per frame (this Mac)
        Objects:       \(counts.sorted { $0.value > $1.value }.map { "\($0.key.rawValue) \($0.value)" }.joined(separator: ", "))
        Detections:    \(detectionsURL.path)
        """)
    if writeVideo { print("Annotated:     \(videoURL.path)") }

    // Same frames, live vs replay (task: "detections on replay match the live run").
    let live = session.detections
    if live.isEmpty {
        print("\nNo live detections in this session (recorded before M1 or without the model).")
    } else {
        print("\nLive (A) vs this replay (B), on the \(live.count) frames analysed live:")
        print(DetectionComparison(live, results))
    }
}

/// models/detector/yolo11s-coco.mlpackage in the current folder or a parent.
func findModel() throws -> URL {
    var dir = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
    for _ in 0..<6 {
        let candidate = dir.appending(path: "models/detector/yolo11s-coco.mlpackage")
        if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        dir = dir.deletingLastPathComponent()
    }
    throw CLIError(description: """
        No detector model found. Export one first (see ml/src/ida_ml/detector.py):
          cd ml && uv sync --extra export && uv run ida-export-detector
        or pass --model <path>.
        """)
}
