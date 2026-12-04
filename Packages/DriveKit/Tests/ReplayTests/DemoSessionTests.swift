import DriveCore
import Foundation
import Testing
@testable import Replay

/// Builds one short synthetic session and checks recorder → reader round trip.
@Suite(.serialized) struct DemoSessionTests {
    static let builder: DemoSessionBuilder = {
        var b = DemoSessionBuilder()
        b.duration = 4
        b.brakeStart = 2
        b.brakeDuration = 1
        b.width = 640
        b.height = 360
        return b
    }()

    static func makeSession() async throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "ida-replay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return try await builder.build(in: root)
    }

    @Test func sessionRoundTrip() async throws {
        let folder = try await Self.makeSession()
        let s = try RecordedSession(folder: folder)
        #expect(s.meta.synthetic)
        #expect(s.meta.anonymization.status == .notApplicable)
        #expect(s.frames.count == 120)
        #expect(s.motions.count == 400)
        #expect(s.locations.count == 5)
        #expect(s.meta.streams.contains(SessionLayout.video))
        let duration = try #require(s.meta.duration)
        #expect(abs(duration - 119.0 / 30) < 1e-6)

        // Video decodes with the same number of frames as the log.
        let reader = try await VideoFrameReader(url: s.videoURL)
        var count = 0
        while let frame = try reader.next() {
            #expect(frame.index == count)
            count += 1
        }
        #expect(count == s.frames.count)
        #expect(reader.width == 640)

        let check = SessionCheck(session: s, videoFrameCount: count)
        #expect(check.frameGaps == 0)
        #expect(check.warnings.isEmpty, "\(check.warnings)")

        // Events are merged in time order.
        let events = s.events()
        #expect(zip(events, events.dropFirst()).allSatisfy { $0.time <= $1.time })
    }

    @Test func brakeEventIsFoundAtTheRightTime() async throws {
        let s = try RecordedSession(folder: try await Self.makeSession())
        let events = BrakeEventFinder.find(in: s)
        let first = try #require(events.first)
        let videoTime = try #require(first.videoTime)
        #expect(videoTime >= 2 && videoTime <= 3.1)
        #expect(abs(first.deceleration - 3.4 / 9.81) < 0.05)
    }

    @Test func timeLookupsReturnLatestSample() async throws {
        let s = try RecordedSession(folder: try await Self.makeSession())
        let start = try #require(s.startTime)
        let loc = try #require(s.location(at: start + 1.5))
        #expect(abs(loc.t - (start + 1)) < 1e-6)
        #expect(s.location(at: start - 10) == nil)
    }

    @Test func syntheticGeometryMatchesGroundDistance() {
        // The renderer and Geometry agree: the lead car's bottom edge maps back to its distance.
        let b = Self.builder
        let k = b.intrinsics
        let t = 1.0
        let d = b.leadDistance(t)
        let p = b.project(x: 0, y: b.car.cameraHeight, z: d, k: k)!
        let est = Geometry.groundDistance(imageRow: Double(p.y), cameraHeight: b.car.cameraHeight,
                                          pitch: b.pitch, intrinsics: k)!
        #expect(abs(est - d) < 1e-6)
    }
}
