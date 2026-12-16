import DriveCore
import Foundation
import Replay
import Risk
import Testing

@Suite struct EvaluationTests {
    /// Two synthetic drives on disk → the evaluator scores their labels, files them under
    /// "synthetic" (not day/night), and the result survives a JSON round trip (report.json).
    @Test func scoresSyntheticScenarios() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ida-eval-\(UUID().uuidString)/sessions")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        for s in [DemoSessionBuilder.Scenario.stoppedTraffic, .steady] {
            _ = try await DemoSessionBuilder.scenario(s).build(in: root)
            try await Task.sleep(for: .seconds(1.1))  // one-second folder names
        }
        var lines = 0
        let ev = try Evaluator.run(root: root, replayed: true, heat: nil) { _, _ in lines += 1 }
        #expect(ev.sessions.count == 2)
        #expect(ev.total.shouldWarn >= 1 && ev.total.warned == ev.total.shouldWarn)
        #expect(ev.total.falseAlerts == 0)
        #expect(ev.byCondition.keys.sorted() == ["synthetic"])
        #expect(ev.classes.isEmpty)  // detection statistics are for real drives only
        #expect(lines >= 2)
        let back = try JSONDecoder().decode(Evaluation.self, from: JSONEncoder().encode(ev))
        #expect(back.total == ev.total)
    }
}
