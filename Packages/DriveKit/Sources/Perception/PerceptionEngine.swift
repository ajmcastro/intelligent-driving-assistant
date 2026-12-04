import CoreVideo
import DriveCore
import Foundation

/// A frame handed to perception: the image plus its host capture time.
public struct FrameInput: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    /// Host time of capture (live) or of the recorded frame (replay), see `HostClock`.
    public let t: Double
    /// Frame index in the session video, when known.
    public let index: Int?
    /// Host time the frame became available: capture time live, hand-in time in replay. Latency is
    /// measured from here.
    public let arrival: Double

    public init(pixelBuffer: CVPixelBuffer, t: Double, index: Int? = nil, arrival: Double? = nil) {
        self.pixelBuffer = pixelBuffer
        self.t = t
        self.index = index
        self.arrival = arrival ?? t
    }
}

/// The perception pipeline used both live and in replay: frames in, detections out, latest frame
/// only. M1 has one stage (the detector); tracking and the world model join in M2.
public final class PerceptionEngine: Sendable {
    public let detector: Detector
    private let runner: LatestOnlyRunner<FrameInput, DetectionFrame>

    /// - Parameter onResult: called on a background task with each frame's detections and the
    ///   latency in ms (arrival → result).
    public init(detector: Detector, onResult: @escaping @Sendable (DetectionFrame, Double) -> Void) {
        self.detector = detector
        runner = LatestOnlyRunner(work: { frame in
            let start = HostClock.now()
            let det = (try? await detector.detect(frame.pixelBuffer)) ?? []
            return DetectionFrame(t: frame.t, i: frame.index, ms: (HostClock.now() - start) * 1000, det: det)
        }, deliver: { frame, result in
            onResult(result, (HostClock.now() - frame.arrival) * 1000)
        })
    }

    /// Hands in a frame; returns immediately. Call from any thread.
    public func submit(_ frame: FrameInput) { runner.submit(frame) }

    /// Drops a frame waiting to be analysed (e.g. after a seek).
    public func clearPending() { runner.clearPending() }

    /// Frames skipped because the detector was busy.
    public var skipped: Int { runner.skipped }
    public var processed: Int { runner.processed }
}
