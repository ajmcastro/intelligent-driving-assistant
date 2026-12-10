import Foundation
import Testing
@testable import DriveCore

@Suite struct SessionFormatTests {
    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "ida-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func jsonLinesRoundTripUsesSnakeCase() throws {
        let dir = try tempDir()
        let url = dir.appending(path: "location.jsonl")
        let writer = try JSONLinesWriter(url: url)
        let s = LocationSample(t: 1.5, wall: 1_700_000_000, lat: 38.7, lon: -9.1, alt: 50, hAcc: 3,
                               vAcc: 4, speed: 13.9, speedAcc: 0.5, course: 90, courseAcc: 5)
        try writer.append(s)
        try writer.append(s)
        try writer.close()

        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("\"h_acc\":3"))
        #expect(text.contains("\"speed_acc\":0.5"))
        let back = try JSONLines.read(LocationSample.self, from: url)
        #expect(back == [s, s])
    }

    @Test func truncatedLastLineIsIgnored() throws {
        let dir = try tempDir()
        let url = dir.appending(path: "frames.jsonl")
        try "{\"i\":0,\"t\":1.0}\n{\"i\":1,\"t\":1.03".write(to: url, atomically: true, encoding: .utf8)
        let frames = try JSONLines.read(FrameRecord.self, from: url)
        #expect(frames.count == 1)
    }

    @Test func metaRoundTrip() throws {
        let dir = try tempDir()
        let meta = SessionMeta(sessionId: "abc", created: Date(timeIntervalSince1970: 1_800_000_000),
                               appVersion: "0.1", deviceModel: "iPhone", osVersion: "27.2",
                               car: .cx5, clock: ClockReference(wallMinusHost: 1000),
                               streams: [SessionLayout.video])
        try meta.write(to: dir)
        #expect(SessionLayout.isSession(dir))
        let back = try SessionMeta.read(from: dir)
        #expect(back == meta)
        let json = try String(contentsOf: dir.appending(path: SessionLayout.meta), encoding: .utf8)
        #expect(json.contains("\"wall_minus_host\""))
        #expect(json.contains("\"status\" : \"raw\""))
    }

    @Test func folderNameIncludesCar() {
        let date = Date(timeIntervalSince1970: 0)
        let name = SessionLayout.folderName(start: date, carId: "cx5", timeZone: TimeZone(identifier: "UTC")!)
        #expect(name == "1970-01-01T00-00-00_cx5")
    }

    @Test func clockReferenceConverts() {
        let c = ClockReference(wallMinusHost: 100)
        #expect(c.hostTime(fromWall: 150) == 50)
        #expect(c.wallTime(fromHost: 50) == 150)
    }
}

@Suite struct RoadFormatTests {
    @Test func roadFrameUsesShortKeysAndRoundTrips() throws {
        let f = RoadFrame(t: 1.5, i: 3, ms: 4.2,
                          signs: [SignDetection(cls: .speedLimit50, p: 0.9, pd: 0.7, x: 0.6, y: 0.2, w: 0.03, h: 0.05)],
                          lights: [LightDetection(state: .red, p: 0.8, x: 0.5, y: 0.1, w: 0.01, h: 0.03)],
                          lanes: [LanePolyline(pts: [[0.2, 0.9], [0.4, 0.6]], p: 0.7)], drivable: 0.95)
        let json = String(decoding: try JSONEncoder().encode(f), as: UTF8.self)
        #expect(json.contains("\"c\":\"speed_limit_50\""))
        #expect(json.contains("\"s\":\"red\""))
        #expect(try JSONDecoder().decode(RoadFrame.self, from: Data(json.utf8)) == f)
        #expect(SignClass.speedLimit120.speedLimit == 120)
        #expect(SignClass.stop.speedLimit == nil)
    }

    @Test func lightArrowIsOptionalAndRoundTrips() throws {
        let old = #"{"s":"red","p":0.8,"x":0.5,"y":0.1,"w":0.01,"h":0.03}"#
        #expect(try JSONDecoder().decode(LightDetection.self, from: Data(old.utf8)).arrow == nil)
        let l = LightDetection(state: .green, p: 0.9, x: 0.5, y: 0.1, w: 0.01, h: 0.03, arrow: .straightLeft, arrowP: 0.8)
        let json = String(decoding: try JSONEncoder().encode(l), as: UTF8.self)
        #expect(json.contains(#""a":"straight_left""#) && json.contains(#""pa":0.8"#))
        #expect(try JSONDecoder().decode(LightDetection.self, from: Data(json.utf8)) == l)
    }

    @Test func markingsAreOptionalAndRoundTrip() throws {
        let old = #"{"t":1,"signs":[],"lights":[],"lanes":[]}"#
        #expect(try JSONDecoder().decode(RoadFrame.self, from: Data(old.utf8)).markings == nil)
        let f = RoadFrame(t: 2, markings: [
            RoadMarking(kind: .crossing, p: 0.8, near: [[0.2, 0.7], [0.8, 0.7]], far: [[0.25, 0.64], [0.75, 0.64]]),
            RoadMarking(kind: .stopLine, p: 0.7, near: [[0.4, 0.8], [0.6, 0.8]]),
        ])
        let json = String(decoding: try JSONEncoder().encode(f), as: UTF8.self)
        #expect(json.contains(#""c":"stop_line""#))
        #expect(try JSONDecoder().decode(RoadFrame.self, from: Data(json.utf8)) == f)
        #expect(!RoadFrame(t: 0).isEmpty == false)
    }
}
