import CoreVideo
import DriveCore
import Foundation
import os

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

/// What perception produces for one frame.
public struct PerceptionResult: Sendable {
    public var detections: DetectionFrame
    /// Lanes, lights and signs (M3); nil when no road models are loaded.
    public var road: RoadFrame?
}

/// The perception pipeline used both live and in replay: frames in, detections (and road
/// features) out, latest frame only. Tracking and the world model run on the results (Risk).
public final class PerceptionEngine: Sendable {
    public let detector: Detector
    public let road: RoadReader?
    private let runner: LatestOnlyRunner<FrameInput, PerceptionResult>
    /// Set by the app (main actor), used on the camera queue, hence the lock.
    private let pace = OSAllocatedUnfairLock(initialState: (rates: AnalysisRates.full, pacer: Pacer()))

    /// - Parameter onResult: called on a background task with each frame's results and the
    ///   latency in ms (arrival → result).
    public init(detector: Detector, road: RoadReader? = nil,
                onResult: @escaping @Sendable (PerceptionResult, Double) -> Void) {
        self.detector = detector
        self.road = road
        let pace = self.pace
        runner = LatestOnlyRunner(work: { frame in
            let start = HostClock.now()
            let det = (try? await detector.detect(frame.pixelBuffer)) ?? []
            let detections = DetectionFrame(t: frame.t, i: frame.index, ms: (HostClock.now() - start) * 1000, det: det)
            let roadFrame = await road?.read(frame.pixelBuffer, t: frame.t, index: frame.index, detections: det,
                                             rates: pace.withLock { $0.rates })
            return PerceptionResult(detections: detections, road: roadFrame)
        }, deliver: { frame, result in
            onResult(result, (HostClock.now() - frame.arrival) * 1000)
        })
    }

    /// How often to analyse frames; `.full` (every frame) until set.
    public var rates: AnalysisRates {
        get { pace.withLock { $0.rates } }
        set { pace.withLock { $0.rates = newValue } }
    }

    /// Hands in a frame; returns immediately. Frames beyond the wanted rate are ignored. Call from
    /// any thread.
    public func submit(_ frame: FrameInput) {
        guard pace.withLock({ $0.pacer.due(frame.t, rate: $0.rates.detect) }) else { return }
        runner.submit(frame)
    }

    /// Drops a frame waiting to be analysed (e.g. after a seek).
    public func clearPending() { runner.clearPending() }

    /// Frames skipped because the detector was busy.
    public var skipped: Int { runner.skipped }
    public var processed: Int { runner.processed }
}
