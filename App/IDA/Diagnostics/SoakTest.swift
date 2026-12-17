import Capture
import Darwin
import DriveCore
import Foundation
import Observation
import SwiftUI

/// Long-run test without a car (M6): launched with `-soak <minutes>`, the app replays the recorded
/// real drives one after another with the detector re-run, as on a drive, and every 30 s appends a
/// line to Documents/Diagnostics/soak.jsonl: memory, detection rate and latency, frames skipped. A
/// footprint that keeps climbing, or a rate that sinks, is what would stop a 2-hour drive.
///
/// The Simulator has no Neural Engine and doesn't heat up, so this checks build-up (memory, queues,
/// files left open), not speed or heat.
@Observable
@MainActor
final class SoakRunner {
    struct Sample: Codable {
        var minute: Double
        var session: String
        var video_time: Double
        var memory_mb: Double
        var detect_fps: Double
        var infer_ms_p50: Double
        var latency_ms_p95: Double
        var skipped: Int
        var thermal: String
    }

    /// From `-soak <minutes>`; nil when not asked for.
    static let minutes: Double? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-soak") else { return nil }
        return i + 1 < args.count ? Double(args[i + 1]) ?? 120 : 120
    }()

    private(set) var current: SessionSummary?
    /// Changes with every new replay, so SwiftUI builds a fresh replay screen (and model).
    private(set) var generation = 0
    private(set) var finished = false
    private var queue: [SessionSummary] = []
    private var next = 0
    private let started = Date()
    private let limit: Double
    private weak var model: ReplayModel?
    private var timer: Timer?
    private let url = DiagnosticsLog.shared.folder.appending(path: "soak.jsonl")

    init(sessions: [SessionSummary], minutes: Double) {
        // Real drives only, longest first, each long enough to matter.
        queue = sessions.filter { !$0.meta.synthetic && ($0.meta.duration ?? 0) > 60 && $0.sizeBytes > 50_000_000 }
            .sorted { ($0.meta.duration ?? 0) > ($1.meta.duration ?? 0) }
        limit = minutes
        try? FileManager.default.removeItem(at: url)
        DiagnosticsLog.shared.record(.launch, "Soak test: \(Int(minutes)) min over \(queue.count) drives")
        advance()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
    }

    /// The replay screen hands over its model when it starts.
    func attach(_ model: ReplayModel) {
        self.model = model
        model.onEnd = { [weak self] in self?.advance() }
    }

    private var elapsedMinutes: Double { Date().timeIntervalSince(started) / 60 }

    private func advance() {
        guard !queue.isEmpty, elapsedMinutes < limit else { return finish() }
        current = queue[next % queue.count]
        next += 1
        generation += 1
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        write()
        timer?.invalidate()
        model?.stop()
        current = nil
        DiagnosticsLog.shared.record(.launch, "Soak test finished after \(Int(elapsedMinutes)) min")
    }

    private func sample() {
        guard !finished else { return }
        if elapsedMinutes >= limit { finish() } else { write() }
    }

    /// Appends one line to soak.jsonl.
    private func write() {
        let perf = model?.perception.perf
        let s = Sample(minute: (elapsedMinutes * 10).rounded() / 10, session: current?.url.lastPathComponent ?? "",
                       video_time: model?.videoTime ?? 0, memory_mb: Self.footprintMB(),
                       detect_fps: perf?.detectFps ?? 0, infer_ms_p50: perf?.inferMsP50 ?? 0,
                       latency_ms_p95: perf?.latencyMsP95 ?? 0, skipped: model?.perception.skipped ?? 0,
                       thermal: DeviceStatus.thermal.rawValue)
        if let data = try? JSONEncoder().encode(s) {
            let line = data + Data("\n".utf8)
            if let h = try? FileHandle(forWritingTo: url) {
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: line)
                try? h.close()
            } else {
                try? line.write(to: url)
            }
        }
    }

    /// Memory the app is charged for (what iOS compares against its limit before ending an app).
    ///
    /// iOS concept: `task_info` is the Mach kernel call behind Xcode's memory gauge; `phys_footprint`
    /// is the figure Jetsam (iOS's out-of-memory killer) uses.
    nonisolated static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}

/// Full screen while the soak test runs: the replay of the current drive, then "finished".
struct SoakView: View {
    var runner: SoakRunner

    var body: some View {
        NavigationStack {
            if let s = runner.current {
                SessionReplayView(summary: s, soak: runner)
                    .id(runner.generation)
            } else {
                Text(runner.finished ? "Soak test finished: Documents/Diagnostics/soak.jsonl" : "No real drives to replay")
                    .padding()
            }
        }
    }
}
extension SoakRunner: Identifiable {}
