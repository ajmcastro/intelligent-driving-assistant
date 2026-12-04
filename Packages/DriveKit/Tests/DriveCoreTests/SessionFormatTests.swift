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
