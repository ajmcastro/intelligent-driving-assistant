import CoreGraphics
import CoreVideo
import DriveCore
import Foundation
import Replay
import Testing
@testable import Anonymizer

private func makeBuffer(width: Int = 320, height: Int = 180) -> CVPixelBuffer {
    var pb: CVPixelBuffer?
    let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
    let buffer = pb!
    // Fine checkerboard so blurring is measurable.
    CVPixelBufferLockBaseAddress(buffer, [])
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    for y in 0..<height {
        for x in 0..<width {
            let v: UInt8 = ((x / 2 + y / 2) % 2 == 0) ? 255 : 0
            let p = base + y * stride + x * 4
            p[0] = v; p[1] = v; p[2] = v; p[3] = 255
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    return buffer
}

private func pixel(_ b: CVPixelBuffer, _ x: Int, _ yTop: Int) -> UInt8 {
    CVPixelBufferLockBaseAddress(b, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    let base = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
    return base[yTop * CVPixelBufferGetBytesPerRow(b) + x * 4]
}

@Suite struct AnonymizerTests {
    @Test func blurChangesOnlyTheRegion() async throws {
        let anon = try await FrameAnonymizer()
        let src = makeBuffer()
        // Region in lower-left-origin pixels: x 100–160, y 60–120 → top-origin rows 60–120.
        let region = BlurRegion(rect: CGRect(x: 100, y: 60, width: 60, height: 60), kind: .face, confidence: 1)
        let out = try anon.blur(src, regions: [region])
        // Inside: checkerboard destroyed, so neighbouring pixels are (almost) equal.
        let a = Int(pixel(out, 128, 88)), b = Int(pixel(out, 130, 88))
        #expect(abs(a - b) < 40)
        // Outside: untouched.
        #expect(pixel(out, 10, 10) == pixel(src, 10, 10))
        #expect(pixel(out, 12, 10) == pixel(src, 12, 10))
    }

    @Test func regionsAreHeldForSomeFramesAfterLastDetection() async throws {
        var options = AnonymizerOptions()
        options.holdFrames = 3
        let anon = try await FrameAnonymizer(options: options)
        let size = CGSize(width: 320, height: 180)
        let face = BlurRegion(rect: CGRect(x: 50, y: 50, width: 20, height: 20), kind: .face, confidence: 0.9)
        #expect(anon.regionsToBlur(detections: [face], frameIndex: 0, imageSize: size).count == 1)
        for i in 1...3 {
            #expect(anon.regionsToBlur(detections: [], frameIndex: i, imageSize: size).count == 1)
        }
        #expect(anon.regionsToBlur(detections: [], frameIndex: 4, imageSize: size).isEmpty)
    }

    @Test func regionsAreExpandedAndClipped() async throws {
        let anon = try await FrameAnonymizer()
        let size = CGSize(width: 100, height: 100)
        let edge = BlurRegion(rect: CGRect(x: 90, y: 90, width: 20, height: 20), kind: .plate, confidence: 1)
        let r = try #require(anon.regionsToBlur(detections: [edge], frameIndex: 0, imageSize: size).first)
        #expect(r.rect.maxX <= 100 && r.rect.maxY <= 100)
        #expect(r.rect.minX < 90)  // grown by the margin
    }

    @Test func headIsTheTopOfAPersonBox() {
        let options = AnonymizerOptions()
        // Lower-left origin: the person's top is maxY = 300.
        let head = try! #require(FrameAnonymizer.head(of: CGRect(x: 100, y: 100, width: 50, height: 200), options: options))
        #expect(head.maxY == 300)
        #expect(abs(head.height - 44) < 0.001)
        #expect(head.minX == 100 && head.width == 50)
        #expect(FrameAnonymizer.head(of: CGRect(x: 0, y: 0, width: 5, height: 10), options: options) == nil)
    }

    @Test func sameFaceFromSeveralTilesCountsOnce() {
        let a = BlurRegion(rect: CGRect(x: 100, y: 100, width: 20, height: 20), kind: .face, confidence: 0.9)
        let b = BlurRegion(rect: CGRect(x: 102, y: 101, width: 21, height: 20), kind: .face, confidence: 0.8)
        let plate = BlurRegion(rect: CGRect(x: 105, y: 105, width: 10, height: 4), kind: .plate, confidence: 0.5)
        let far = BlurRegion(rect: CGRect(x: 400, y: 100, width: 20, height: 20), kind: .face, confidence: 0.9)
        let out = FrameAnonymizer.dropDuplicates([a, b, plate, far])
        #expect(out.count == 3)
        #expect(out[0].rect == a.rect.union(b.rect))
    }

    @Test func tilesCoverTheWholeFrame() {
        let tiles = AnonymizerOptions().tiles
        for x in stride(from: 0.0, through: 1.0, by: 0.05) {
            for y in stride(from: 0.0, through: 1.0, by: 0.05) {
                #expect(tiles.contains { $0.insetBy(dx: -1e-9, dy: -1e-9).contains(CGPoint(x: x, y: y)) })
            }
        }
    }

    @Test func anonymizesAWholeSession() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ida-anon-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var builder = DemoSessionBuilder()
        builder.duration = 2
        builder.width = 640
        builder.height = 360
        let input = try await builder.build(in: root)
        let output = root.appending(path: "out", directoryHint: .isDirectory)

        let summary = try await SessionAnonymizer().run(input: input, output: output)
        #expect(summary.frames == 60)
        let s = try RecordedSession(folder: output)
        #expect(s.frames.count == 60)
        #expect(s.motions.count == 200)
        #expect(s.meta.anonymization.faceDetector?.hasPrefix(FrameAnonymizer.faceDetectorName) == true)
        #expect(s.meta.anonymization.plateDetector == nil)
        #expect(s.meta.anonymization.framesProcessed == 60)
        // Synthetic input stays "not applicable"; a real session would become "anonymized".
        #expect(s.meta.anonymization.status == .notApplicable)
        let reader = try await VideoFrameReader(url: s.videoURL)
        var count = 0
        while try reader.next() != nil { count += 1 }
        #expect(count == 60)
        // The input was not modified.
        #expect(try SessionMeta.read(from: input).anonymization.status == .notApplicable)
        #expect(!FileManager.default.fileExists(
            atPath: root.appending(path: ".out.partial").path))
    }
}

@Suite struct AnonymizerTileTests {
    @Test func searchRectsAreTheFrameThenTilesInPixels() async throws {
        let anon = try await FrameAnonymizer()
        let rects = anon.searchRects(CGSize(width: 1920, height: 1080))
        #expect(rects.count == 7)
        #expect(rects[0] == CGRect(x: 0, y: 0, width: 1920, height: 1080))
        #expect(rects.dropFirst().allSatisfy { $0.width == 768 && $0.height == 648 })
        #expect(rects.contains(CGRect(x: 1152, y: 432, width: 768, height: 648)))  // top right
    }

    @Test func wholeCarBoxesAreNotPlates() {
        let o = AnonymizerOptions()
        #expect(FrameAnonymizer.isPlausiblePlate(CGRect(x: 0, y: 0, width: 150, height: 40), frameWidth: 1920, options: o))
        #expect(FrameAnonymizer.isPlausiblePlate(CGRect(x: 0, y: 0, width: 50, height: 40), frameWidth: 1920, options: o))  // motorbike
        #expect(!FrameAnonymizer.isPlausiblePlate(CGRect(x: 0, y: 0, width: 540, height: 200), frameWidth: 1920, options: o))
        #expect(!FrameAnonymizer.isPlausiblePlate(CGRect(x: 0, y: 0, width: 134, height: 151), frameWidth: 1920, options: o))
    }
}
