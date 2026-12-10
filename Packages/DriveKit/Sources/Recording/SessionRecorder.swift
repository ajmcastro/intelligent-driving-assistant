@preconcurrency import AVFoundation
import CoreMedia
import DriveCore
import Foundation

/// Records one drive into a session folder (docs/03-architecture.md §3.4).
///
/// - Video frames: call `appendFrame` from the camera's serial queue.
/// - Sensor samples: call `log(_:)` from any thread; writes are serialised on an internal queue.
/// - Call `finish()` once at the end.
public final class SessionRecorder: @unchecked Sendable {
    public let folder: URL
    public private(set) var meta: SessionMeta

    private let video: VideoFileWriter
    private let logQueue = DispatchQueue(label: "ida.recorder.logs", qos: .utility)
    private var writers: [String: JSONLinesWriter] = [:]  // logQueue only
    private var logErrors = 0  // logQueue only
    private var lastFlush = HostClock.now()  // logQueue only
    /// Logs reach the disk at least this often (s), so a crash loses little. Slow streams such as GPS
    /// would otherwise sit in memory for minutes.
    private let flushInterval = 2.0

    // Camera queue only.
    private var frameIndex = 0
    private var firstFrameTime: Double?
    private var lastFrameTime: Double?
    private var lastIntrinsics: CameraIntrinsics?

    /// Creates the session folder inside `root` and opens all files.
    public init(root: URL, meta: SessionMeta, videoSettings: VideoSettings) throws {
        let name = SessionLayout.folderName(start: meta.created, carId: meta.car?.id)
        var folder = root.appending(path: name, directoryHint: .isDirectory)
        // Avoid clashing with an existing folder (two sessions started in the same second).
        var suffix = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = root.appending(path: "\(name)-\(suffix)", directoryHint: .isDirectory)
            suffix += 1
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        self.meta = meta
        self.meta.sessionId = folder.lastPathComponent
        video = try VideoFileWriter(url: folder.appending(path: SessionLayout.video), settings: videoSettings)
        for name in [SessionLayout.frames, SessionLayout.location, SessionLayout.motion,
                     SessionLayout.heading, SessionLayout.device, SessionLayout.detections, SessionLayout.perf,
                     SessionLayout.tracks, SessionLayout.alerts, SessionLayout.road] {
            writers[name] = try JSONLinesWriter(url: folder.appending(path: name))
        }
        try self.meta.write(to: folder)  // early write so a crashed session is still readable
    }

    public var framesWritten: Int { video.framesWritten }
    public var framesSkipped: Int { video.framesSkipped }

    /// Appends a camera frame. Must be called on one serial queue.
    /// - Parameters:
    ///   - hostTime: capture time in host seconds.
    ///   - intrinsics: current intrinsics; only written to `frames.jsonl` when they change.
    @discardableResult
    public func appendFrame(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime, hostTime: Double,
                            exposure: Double? = nil, iso: Double? = nil, lens: Double? = nil,
                            intrinsics: CameraIntrinsics? = nil) throws -> Bool {
        guard try video.append(pixelBuffer, presentationTime: presentationTime) else { return false }
        let changed = intrinsics != nil && intrinsics != lastIntrinsics
        if changed { lastIntrinsics = intrinsics }
        let record = FrameRecord(i: frameIndex, t: hostTime, exposureS: exposure, iso: iso, lens: lens,
                                 intrinsics: changed ? intrinsics : nil)
        frameIndex += 1
        if firstFrameTime == nil { firstFrameTime = hostTime }
        lastFrameTime = hostTime
        log(record, to: SessionLayout.frames)
        return true
    }

    public func log(_ sample: LocationSample) { log(sample, to: SessionLayout.location) }
    public func log(_ sample: MotionSample) { log(sample, to: SessionLayout.motion) }
    public func log(_ sample: HeadingSample) { log(sample, to: SessionLayout.heading) }
    public func log(_ sample: DeviceSample) { log(sample, to: SessionLayout.device) }
    public func log(_ frame: DetectionFrame) { log(frame, to: SessionLayout.detections) }
    public func log(_ sample: PerfSample) { log(sample, to: SessionLayout.perf) }
    public func log(_ frame: RoadFrame) { log(frame, to: SessionLayout.road) }
    /// Any line for a named stream (tracks and alerts are written by the app, whose types live in
    /// modules Recording doesn't depend on).
    public func log<T: Encodable & Sendable>(_ value: T, stream: String) { log(value, to: stream) }

    private func log<T: Encodable & Sendable>(_ value: T, to stream: String) {
        logQueue.async {
            do {
                try self.writers[stream]?.append(value)
                let now = HostClock.now()
                if now - self.lastFlush >= self.flushInterval {
                    self.lastFlush = now
                    for w in self.writers.values { try w.flush() }
                }
            } catch {
                self.logErrors += 1
            }
        }
    }

    /// Updates metadata (e.g. camera info once known). Written at `finish()`.
    public func updateMeta(_ change: @Sendable (inout SessionMeta) -> Void) {
        logQueue.sync { change(&meta) }
    }

    /// Closes all files and writes the final `meta.json`. Call after the camera has stopped
    /// delivering frames. If the video fails, the logs are still saved before the error is thrown.
    @discardableResult
    public func finish() async throws -> SessionMeta {
        var videoError: (any Error)?
        do { try await video.finish() } catch { videoError = error }
        let duration: Double? = if let a = firstFrameTime, let b = lastFrameTime { b - a } else { nil }
        let folder = self.folder
        let saved = try logQueue.sync {
            for (_, w) in writers { try w.close() }
            writers.removeAll()
            meta.duration = duration
            let fm = FileManager.default
            meta.streams = ([SessionLayout.video] + SessionLayout.logs).filter {
                fm.fileExists(atPath: folder.appending(path: $0).path)
            }
            try meta.write(to: folder)
            return meta
        }
        if let videoError { throw videoError }
        return saved
    }
}
