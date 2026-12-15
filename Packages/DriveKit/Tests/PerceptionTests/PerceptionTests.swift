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
        #expect(ObjectClass(cocoLabel: "elephant") == .animal)  // how COCO often reads a deer or a cow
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

@Suite struct LaneExtractorTests {
    /// A 160x90 mask with two lines converging upwards and a wide stop line.
    func mask() -> [Float] {
        let w = 160, h = 90
        var m = [Float](repeating: 0, count: w * h)
        for y in 40..<h {
            let u = Double(y - 40) / Double(h - 40)
            for (x0, x1) in [(70.0, 20.0), (90.0, 140.0)] {
                let x = Int(x0 + (x1 - x0) * u)
                for dx in -1...1 where (0..<w).contains(x + dx) { m[y * w + x + dx] = 0.9 }
            }
        }
        for x in 40..<120 { m[60 * w + x] = 0.9 }  // stop line: a wide run, ignored
        return m
    }

    @Test func findsTwoLinesNearToFar() {
        let lines = LaneExtractor().extract(probs: mask(), width: 160, height: 90)
        #expect(lines.count == 2)
        for line in lines {
            #expect(line.pts.count >= 6)
            #expect(line.pts.first![1] > line.pts.last![1])  // starts at the bottom
        }
        let bottomX = lines.map { $0.pts.first![0] }.sorted()
        #expect(abs(bottomX[0] - 20.5 / 160) < 0.03)
        #expect(abs(bottomX[1] - 140.5 / 160) < 0.03)
    }

    @Test func emptyMaskGivesNoLines() {
        #expect(LaneExtractor().extract(probs: [Float](repeating: 0.1, count: 64 * 36), width: 64, height: 36).isEmpty)
    }

    @Test func squareRegionIsSquareInPixelsAndInsideTheImage() {
        let r = CropClassifier.squareRegion(x: 0.98, y: 0.0, w: 0.02, h: 0.05, imageWidth: 1920, imageHeight: 1080,
                                            margin: 0.25)
        #expect(abs(r.width * 1920 - r.height * 1080) < 1)
        #expect(r.origin.x + r.width <= 1.0001)
        #expect(r.origin.y + r.height <= 1.0001)
    }
}

@Suite struct MarkingExtractorTests {
    let w = 320, h = 180

    /// A lane mask with horizontal lines (row, x0, x1).
    func mask(_ lines: [(y: Int, x0: Int, x1: Int)]) -> [Float] {
        var m = [Float](repeating: 0, count: w * h)
        for l in lines {
            for y in l.y...(l.y + 1) { for x in l.x0..<l.x1 { m[y * w + x] = 0.9 } }
        }
        return m
    }

    /// Grey road with white bars (10 px every 20 px) between two rows.
    func zebra(top: Int, bottom: Int, x0: Int = 60, x1: Int = 260) -> LumaGrid {
        var v = [UInt8](repeating: 90, count: w * h)
        for y in top..<bottom { for x in x0..<x1 where (x - x0) % 20 < 10 { v[y * w + x] = 220 } }
        return LumaGrid(width: w, height: h, values: v)
    }

    func run(_ m: [Float], luma: LumaGrid?, drivable: [Float]? = nil) -> [RoadMarking] {
        m.withUnsafeBufferPointer { lb in
            guard let drivable else { return MarkingExtractor().extract(lanes: lb, width: w, height: h, luma: luma) }
            return drivable.withUnsafeBufferPointer {
                MarkingExtractor().extract(lanes: lb, width: w, height: h, luma: luma, drivable: $0)
            }
        }
    }

    @Test func twoLinesAcrossTheRoadAreACrossingAndStripesRaiseConfidence() throws {
        let m = mask([(150, 60, 260), (128, 80, 240)])
        let plain = try #require(run(m, luma: LumaGrid(width: w, height: h, values: .init(repeating: 90, count: w * h))).first)
        let striped = try #require(run(m, luma: zebra(top: 130, bottom: 150)).first)
        #expect(plain.kind == .crossing && striped.kind == .crossing)
        #expect(striped.p > plain.p)
        #expect(abs(striped.near[0][1] - 151.0 / Double(h)) < 0.02)
        #expect(abs((striped.far?[0][1] ?? 0) - 129.0 / Double(h)) < 0.02)
    }

    @Test func oneLineIsAStopLineAndLaneLinesAreIgnored() throws {
        var m = mask([(160, 100, 220)])
        for y in 90..<180 { m[y * w + 40 + (y - 90) / 3] = 0.9 }  // a lane line: thin, steep
        let out = run(m, luma: nil)
        #expect(out.count == 1)
        #expect(out.first?.kind == .stopLine)
    }

    @Test func barsWithoutEdgesAreACrossingOnlyOnTheRoad() {
        let m = [Float](repeating: 0, count: w * h)
        let luma = zebra(top: 120, bottom: 150)
        #expect(run(m, luma: luma).first?.kind == .crossing)
        let notRoad = [Float](repeating: 0, count: w * h)
        #expect(run(m, luma: luma, drivable: notRoad).isEmpty)
        #expect(run(m, luma: LumaGrid(width: w, height: h, values: .init(repeating: 90, count: w * h))).isEmpty)
    }
}
