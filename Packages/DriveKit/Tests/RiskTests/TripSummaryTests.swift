import DriveCore
import Foundation
import Testing
@testable import Replay
@testable import Risk

@Suite struct TripSummaryTests {
    @Test func greatCircleDistance() {
        // One minute of latitude is one nautical mile.
        #expect(abs(Geo.metres(38.7, -9.1, 38.7 + 1.0 / 60, -9.1) - 1852) < 5)
    }

    /// The road-rules demo: speeding and a red light, from the pipeline run again (no alerts.jsonl).
    @Test func demoDriveSummary() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ida-trip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try await DemoSessionBuilder.scenario(.roadRules).build(in: root)
        let session = try RecordedSession(folder: folder)
        let trip = TripSummary.build(session)

        #expect(trip.alertSource == .recomputed)
        #expect(trip.duration > 15)
        // Distance from GPS matches speed × time within 10 %.
        let fixes = session.locations
        let expected = zip(fixes, fixes.dropFirst()).reduce(0.0) { $0 + $1.0.speed * ($1.1.t - $1.0.t) }
        #expect(abs(trip.distance - expected) / expected < 0.1, "\(trip.distance) vs \(expected)")
        let average = try #require(trip.averageSpeed), top = try #require(trip.maxSpeed)
        #expect(average <= top + 0.5, "average \(average) top \(top)")
        #expect(trip.route.count >= 2)
        let kinds = Set(trip.moments.compactMap { if case .alert(let k) = $0.what { k } else { nil } })
        #expect(kinds.contains(.speeding) && kinds.contains(.redLight), "\(kinds)")
        // Every moment sits on the route and inside the video.
        for m in trip.moments {
            #expect(m.latitude != nil)
            #expect(m.videoTime >= 0 && m.videoTime <= trip.duration + 1)
        }
        #expect(trip.moments == trip.moments.sorted { $0.t < $1.t })
    }

    /// Recorded alerts win over a rerun, and an alert keeps its highest level.
    @Test func recordedAlertsAndEscalation() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ida-trip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try await DemoSessionBuilder.scenario(.steady).build(in: root)
        let session = try RecordedSession(folder: folder)
        let t0 = try #require(session.startTime)
        let events = [
            AlertEvent(t: t0 + 2, event: .start, id: 7, kind: .leadBraking, level: .caution, obj: 3, d: 25),
            AlertEvent(t: t0 + 3, event: .escalate, id: 7, kind: .leadBraking, level: .warning, obj: 3, d: 18),
            AlertEvent(t: t0 + 5, event: .end, id: 7, kind: .leadBraking, level: .warning),
            AlertEvent(t: t0 + 8, event: .start, id: 8, kind: .crossingAhead, level: .info),
        ]
        let url = folder.appending(path: SessionLayout.alerts)
        let enc = JSONEncoder()
        let text = try events.map { String(decoding: try enc.encode($0), as: UTF8.self) }.joined(separator: "\n") + "\n"
        try text.write(to: url, atomically: true, encoding: .utf8)

        let trip = TripSummary.build(session)
        #expect(trip.alertSource == .recorded)
        let alerts = trip.moments.filter { if case .alert = $0.what { true } else { false } }
        #expect(alerts.count == 2)
        #expect(alerts[0].level == .warning && alerts[0].distance == 25 && alerts[0].seconds == 3)
        #expect(abs(alerts[0].videoTime - 2) < 1e-6)
        #expect(trip.count(.warning) == 1 && trip.count(.info) == 1)
        #expect(trip.keyMoments.contains { $0.id == 7 } && !trip.keyMoments.contains { $0.id == 8 })
    }

    @Test func episodesJoinMomentsCloseInTime() {
        func m(_ id: Int, _ t: Double, _ level: AlertLevel, seconds: Double? = 0.5) -> TripSummary.Moment {
            .init(id: id, what: .alert(.forwardCollision), level: level, t: t, videoTime: t, seconds: seconds)
        }
        let trip = TripSummary(duration: 100, distance: 0, movingTime: 0, route: [], moments: [
            m(1, 10, .warning), m(2, 11, .critical), m(3, 13, .warning),  // one event
            m(4, 30, .warning, seconds: 10), m(5, 42, .warning),           // 2 s after the first ended
            m(6, 60, .caution), m(7, 80, .warning),
        ], alertSource: .recorded)
        let e = trip.episodes
        #expect(e.map(\.moments.count) == [3, 2, 1])
        #expect(e[0].lead.id == 2)
        #expect(e[2].id == 7)
    }
}
