import DriveCore
import Foundation
import Observation
import os
import Perception

/// Lets the camera queue hand frames to perception without touching main-actor state.
///
/// Swift note: the live camera calls `submit` on its own background queue 30 times a second. The
/// `@Observable` model below lives on the main actor, so the camera talks to this small, lock-
/// protected box instead.
final class PerceptionInlet: Sendable {
    private let state = OSAllocatedUnfairLock<(engine: PerceptionEngine?, enabled: Bool, rates: AnalysisRates)>(
        initialState: (nil, true, .full))

    func submit(_ frame: FrameInput) {
        let engine = state.withLock { $0.enabled ? $0.engine : nil }
        engine?.submit(frame)
    }

    func set(engine: PerceptionEngine?) {
        state.withLock {
            $0.engine = engine
            engine?.rates = $0.rates
        }
    }
    func set(rates: AnalysisRates) {
        state.withLock {
            $0.rates = rates
            $0.engine?.rates = rates
        }
    }
    func set(enabled: Bool) {
        let engine: PerceptionEngine? = state.withLock {
            $0.enabled = enabled
            return $0.engine
        }
        if !enabled { engine?.clearPending() }
    }
    func clearPending() { state.withLock { $0.engine }?.clearPending() }
    var skipped: Int { state.withLock { $0.engine?.skipped ?? 0 } }
}

/// Runs the object detector on frames from the live camera or a replay and publishes the latest
/// detections and performance figures for the screen. One per screen; the loaded model is shared.
@Observable
@MainActor
final class PerceptionModel {
    enum Status: Equatable {
        case loading
        case ready(model: String)
        /// No model in the app bundle (run `uv run ida-export-detector`, then rebuild).
        case noModel
        case failed(String)
    }

    private(set) var status: Status = .loading
    /// Latest detections and the host time they arrived.
    private(set) var latest: DetectionFrame?
    /// Latest lanes, lights and signs (M3), when road models are bundled.
    private(set) var latestRoad: RoadFrame?
    /// Which road models are loaded ("lanes · lights · signs"), empty when none.
    private(set) var roadModels = ""
    private(set) var latestArrival: Double = 0
    private(set) var perf = PerfMeter.Snapshot()
    var enabled = true {
        didSet {
            inlet.set(enabled: enabled)
            if !enabled {
                latest = nil
                latestRoad = nil
            }
        }
    }
    /// How often each model runs. Replay analyses every frame; the recorder lowers this with heat.
    var rates = AnalysisRates.full {
        didSet { if rates != oldValue { inlet.set(rates: rates) } }
    }
    /// Called on the main actor with every result, e.g. to log it while recording.
    var onResult: ((DetectionFrame, RoadFrame?) -> Void)?

    /// Thread-safe entry point for frames (see `PerceptionInlet`).
    let inlet = PerceptionInlet()
    private var meter = PerfMeter()

    var isReady: Bool { if case .ready = status { true } else { false } }
    var skipped: Int { inlet.skipped }

    /// Loads the bundled detector (once per app run) and starts the pipeline.
    func start() async {
        guard !isReady else { return }
        status = .loading
        do {
            guard let detector = try await Self.sharedDetector() else {
                status = .noModel
                return
            }
            let road = await Self.sharedRoadReader()
            roadModels = road?.summary ?? ""
            let engine = PerceptionEngine(detector: detector, road: road) { [weak self] result, latencyMs in
                Task { @MainActor in self?.handle(result, latencyMs: latencyMs) }
            }
            inlet.set(engine: engine)
            status = .ready(model: detector.modelName)
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func stop() {
        inlet.set(engine: nil)
        latest = nil
        latestRoad = nil
    }

    /// Forget the current result (after a seek in replay).
    func reset() {
        inlet.clearPending()
        latest = nil
        latestRoad = nil
    }

    /// Recomputes the performance figures (call about once a second).
    func refreshPerf() {
        perf = meter.snapshot(now: HostClock.now())
    }

    private func handle(_ result: PerceptionResult, latencyMs: Double) {
        guard enabled else { return }
        let now = HostClock.now()
        latest = result.detections
        latestRoad = result.road
        latestArrival = now
        meter.add(resultTime: now, inferMs: (result.detections.ms ?? 0) + (result.road?.ms ?? 0), latencyMs: latencyMs)
        onResult?(result.detections, result.road)
    }

    // MARK: - Shared models

    private static var roadTask: Task<RoadReader?, Never>?

    /// Lane, light and sign models, loaded once. Missing ones are skipped (see `RoadReader`).
    private static func sharedRoadReader() async -> RoadReader? {
        if let task = roadTask { return await task.value }
        let task = Task.detached(priority: .userInitiated) { await RoadReader.bundled() }
        roadTask = task
        return await task.value
    }

    private static var detectorTask: Task<Detector?, Error>?

    /// Loading a Core ML model takes about a second; do it once and share it.
    private static func sharedDetector() async throws -> Detector? {
        if let task = detectorTask { return try await task.value }
        let task = Task.detached(priority: .userInitiated) { try await Detector.bundled() }
        detectorTask = task
        do {
            return try await task.value
        } catch {
            detectorTask = nil
            throw error
        }
    }
}
