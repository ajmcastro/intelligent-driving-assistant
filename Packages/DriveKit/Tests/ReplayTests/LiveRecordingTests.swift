import CoreMedia
import CoreVideo
import DriveCore
import Foundation
import os
import Testing
@testable import Recording
import Replay

/// The live path: frames handed over from the camera's queue, written on the recorder's own.
struct LiveRecordingTests {
    private func makeRecorder() throws -> (SessionRecorder, CVPixelBuffer, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "ida-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let meta = SessionMeta(sessionId: "", created: Date(), appVersion: "test", deviceModel: "test", osVersion: "test",
                               car: .cx5, camera: nil, clock: .current())
        let recorder = try SessionRecorder(root: root, meta: meta, videoSettings: VideoSettings(width: 640, height: 360))
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        return (recorder, try #require(pb), root)
    }

    private func submit(_ n: Int, to r: SessionRecorder, _ buffer: CVPixelBuffer) {
        for i in 0..<n {
            r.submitFrame(buffer, presentationTime: CMTime(value: Int64(i), timescale: 30), hostTime: Double(i) / 30) { e in
                Issue.record("write failed: \(e)")
            }
        }
    }

    /// A burst before the encoder gets to run: the hand-over returns at once, keeps at most
    /// `maxWaiting` frames, counts the rest, and `finish` writes the ones still waiting.
    @Test func burstNeverWaitsAndIsAccountedFor() async throws {
        let (r, buffer, root) = try makeRecorder()
        defer { try? FileManager.default.removeItem(at: root) }
        let start = HostClock.now()
        submit(300, to: r, buffer)
        #expect(HostClock.now() - start < 0.2)
        try await r.finish()
        #expect(r.framesWritten > 0)
        #expect(r.framesWritten + r.framesSkipped == 300)
        #expect(try RecordedSession(folder: r.folder).frames.count == r.framesWritten)
    }

    @Test func preparedRecorderWritesEveryFrameAtCameraRate() async throws {
        let (r, buffer, root) = try makeRecorder()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try await r.prepare() >= 0)
        for i in 0..<20 {
            r.submitFrame(buffer, presentationTime: CMTime(value: Int64(i), timescale: 30), hostTime: Double(i) / 30) { _ in }
            try await Task.sleep(for: .milliseconds(33))
        }
        try await r.finish()
        #expect(r.framesWritten == 20)
        #expect(r.framesSkipped == 0)
    }

    /// Stopped before the first frame (record tapped, then the app left): no broken video is left.
    @Test func preparedButNothingRecorded() async throws {
        let (r, _, root) = try makeRecorder()
        defer { try? FileManager.default.removeItem(at: root) }
        try await r.prepare()
        try await r.finish()
        #expect(!FileManager.default.fileExists(atPath: r.folder.appending(path: SessionLayout.video).path))
    }
}
