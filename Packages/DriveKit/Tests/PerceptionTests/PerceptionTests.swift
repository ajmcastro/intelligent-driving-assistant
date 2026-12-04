import CoreGraphics
import CoreVideo
import DriveCore
import Foundation
import ImageIO
import Testing
@testable import Perception

private let k = CameraIntrinsics(fx: 1400, fy: 1400, cx: 960, cy: 540, width: 1920, height: 1080)

@Suite struct DetectionTypeTests {
    @Test func cocoLabelsMapToRoadClasses() {
        #expect(ObjectClass(cocoLabel: "traffic light") == .trafficLight)
        #expect(ObjectClass(cocoLabel: "dog") == .animal)
        #expect(ObjectClass(cocoLabel: "Motorcycle") == .motorcycle)
        #expect(ObjectClass(cocoLabel: "toaster") == nil)
    }

    @Test func detectionJSONUsesShortKeys() throws {
        let frame = DetectionFrame(t: 12.5, i: 3, ms: 9.1,
                                   det: [Detection(cls: .trafficLight, p: 0.9, x: 0.1, y: 0.2, w: 0.05, h: 0.1)])
        let data = try JSONLines.makeEncoder().encode(frame)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"c\":\"traffic_light\""))
        #expect(try JSONLines.makeDecoder().decode(DetectionFrame.self, from: data) == frame)
    }

    @Test func groundDistanceUsesTheBoxBottom() throws {
        // A car whose bottom edge sits 100 px below the image centre, camera 1.4 m high and level:
        // distance = 1.4 / tan(atan(100 / 1400)) = 19.6 m.
        let d = Detection(cls: .car, p: 0.9, x: 0.45, y: 0.4, w: 0.1, h: (640.0 / 1080) - 0.4)
        let dist = try #require(d.groundDistance(cameraHeight: 1.4, pitch: 0, intrinsics: k))
        #expect(abs(dist - 19.6) < 0.01)
        // Traffic lights hang above the road: no ground distance.
        var light = d
        light.cls = .trafficLight
        #expect(light.groundDistance(cameraHeight: 1.4, pitch: 0, intrinsics: k) == nil)
    }

    @Test func iou() {
        let a = Detection(cls: .car, p: 1, x: 0, y: 0, w: 0.2, h: 0.2)
        #expect(abs(a.iou(a) - 1) < 1e-12)
        let b = Detection(cls: .car, p: 1, x: 0.1, y: 0, w: 0.2, h: 0.2)
        #expect(abs(a.iou(b) - 1.0 / 3) < 1e-12)
        let c = Detection(cls: .car, p: 1, x: 0.5, y: 0.5, w: 0.1, h: 0.1)
        #expect(a.iou(c) == 0)
    }
}

@Suite struct PipelineTests {
    /// Collects results from the runner's background task.
    final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Int] = []
        func add(_ v: Int) { lock.withLock { values.append(v) } }
        var all: [Int] { lock.withLock { values } }
    }

    @Test func runnerKeepsOnlyTheNewestWaitingInput() async throws {
        let sink = Sink()
        let runner = LatestOnlyRunner<Int, Int>(work: { n in
            try? await Task.sleep(for: .milliseconds(60))
            return n
        }, deliver: { _, n in sink.add(n) })
        // 10 frames arrive while the first one is being processed.
        for n in 0..<10 { runner.submit(n) }
        try await Task.sleep(for: .milliseconds(400))
        // The first frame and the newest one are processed; the 8 in between are skipped.
        #expect(sink.all == [0, 9])
        #expect(runner.skipped == 8)
        #expect(runner.processed == 2)
        // Idle again: the next frame starts at once.
        runner.submit(10)
        try await Task.sleep(for: .milliseconds(150))
        #expect(sink.all == [0, 9, 10])
    }

    @Test func perfMeterFigures() {
        var meter = PerfMeter(window: 2)
        // 21 frames at 20 fps; model 10…30 ms; each result 50 ms after capture.
        for n in 0...20 {
            let t = 100 + Double(n) * 0.05
            meter.add(frameTime: t, resultTime: t + 0.05, inferMs: 10 + Double(n))
        }
        let s = meter.snapshot(now: 101.05)
        #expect(abs(s.detectFps - 20) < 1e-6)
        #expect(abs(s.latencyMsP50 - 50) < 1e-6)
        #expect(s.inferMsP50 == 20)
        #expect(s.inferMsP95 == 29)  // nearest rank: 20th of 21 values
        // Old entries fall out of the window.
        #expect(meter.snapshot(now: 110).detectFps == 0)
    }

    @Test func comparisonPairsFramesByTimeAndBoxesByIoU() {
        let car = Detection(cls: .car, p: 0.9, x: 0.4, y: 0.5, w: 0.1, h: 0.08)
        let person = Detection(cls: .person, p: 0.8, x: 0.1, y: 0.4, w: 0.03, h: 0.1)
        var shifted = car
        shifted.x += 0.005
        let live = [DetectionFrame(t: 10.0, det: [car, person]), DetectionFrame(t: 10.1, det: [car])]
        let replay = [DetectionFrame(t: 10.0, i: 0, det: [shifted]), DetectionFrame(t: 10.0333, i: 1, det: [car]),
                      DetectionFrame(t: 10.1, i: 3, det: [car])]
        let c = DetectionComparison(live, replay)
        #expect(c.framesCompared == 2)
        #expect(c.objectsA == 3)
        #expect(c.objectsB == 2)
        #expect(c.matched == 2)
        #expect(abs(c.agreement - 0.8) < 1e-9)
    }
}

/// Runs the real model on Ultralytics' sample photo, when both exist locally (they are not in git:
/// `cd ml && uv sync --extra export && uv run ida-export-detector`).
@Suite struct DetectorModelTests {
    static let repo = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../..").standardizedFileURL
    static let model = repo.appending(path: "models/detector/yolo11s-coco.mlpackage")
    static let image = repo.appending(path: "ml/.venv/lib/python3.12/site-packages/ultralytics/assets/bus.jpg")
    static var available: Bool {
        FileManager.default.fileExists(atPath: model.path) && FileManager.default.fileExists(atPath: image.path)
    }

    @Test(.enabled(if: available)) func findsTheBusAndThePeople() async throws {
        let detector = try await Detector(modelURL: Self.model)
        let buffer = try #require(Self.pixelBuffer(Self.image))
        let found = try await detector.detect(buffer)
        #expect(found.contains { $0.cls == .bus && $0.p > 0.7 && $0.w > 0.8 })
        #expect(found.filter { $0.cls == .person && $0.p > 0.5 }.count >= 3)
        // Boxes are top-left based: the bus fills the middle of the photo, not the bottom.
        if let bus = found.first(where: { $0.cls == .bus }) {
            #expect(bus.y > 0.15 && bus.y < 0.35)
        }
    }

    static func pixelBuffer(_ url: URL) -> CVPixelBuffer? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height,
                            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                | CGBitmapInfo.byteOrder32Little.rawValue)
        ctx?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }
}
