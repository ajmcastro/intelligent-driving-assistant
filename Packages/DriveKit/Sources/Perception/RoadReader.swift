import CoreML
import CoreVideo
import DriveCore
import Foundation
import os
import Vision

private let log = Logger(subsystem: "dev.local.ida", category: "road")

/// Loads a Core ML model from a `.mlpackage`/`.mlmodel` (compiled on the fly) or a `.mlmodelc`.
enum ModelLoader {
    static func load(_ url: URL) async throws -> MLModel {
        let compiled = url.pathExtension == "mlmodelc" ? url : try await MLModel.compileModel(at: url)
        let config = MLModelConfiguration()
        config.computeUnits = .all
        return try MLModel(contentsOf: compiled, configuration: config)
    }

    static func bundled(_ name: String, in bundle: Bundle) -> URL? {
        bundle.url(forResource: name, withExtension: "mlmodelc") ?? bundle.url(forResource: name, withExtension: "mlpackage")
    }
}

/// TwinLiteNet (see `ml/src/ida_ml/lanes.py`): per-pixel lane-line and drivable-area probability
/// on the frame scaled to 640x360. A model exported with `ida.full_height` in its metadata sees only
/// the bottom rows of that image (640x272 drops the sky: a third less work, same lanes), and its
/// masks are padded back to full frame here, so everything downstream sees 640x360.
public final class LaneSegmenter: @unchecked Sendable {
    public static let bundledModelName = "IDALaneSegmenter"
    private var request: CoreMLRequest
    public let extractor = LaneExtractor()
    /// Rows of the full-frame mask above what the model sees (0 for a whole-frame model).
    public let skippedRows: Int

    public init(modelURL: URL) async throws {
        let model = try await ModelLoader.load(modelURL)
        var request = CoreMLRequest(model: try CoreMLModelContainer(model: model))
        request.cropAndScaleAction = .scaleToFill
        let meta = model.modelDescription.metadata[.creatorDefinedKey] as? [String: String]
        let rows = model.modelDescription.inputDescriptionsByName.values.lazy
            .compactMap { $0.imageConstraint?.pixelsHigh }.first
        if let full = meta?["ida.full_height"].flatMap(Int.init), let rows, rows < full {
            skippedRows = full - rows
            // Vision's regions have their origin at the bottom left: this is the bottom part.
            request.regionOfInterest = NormalizedRect(x: 0, y: 0, width: 1, height: Double(rows) / Double(full))
        } else {
            skippedRows = 0
        }
        self.request = request
    }

    public static func bundled(in bundle: Bundle = .main) async throws -> LaneSegmenter? {
        guard let url = ModelLoader.bundled(bundledModelName, in: bundle) else { return nil }
        return try await LaneSegmenter(modelURL: url)
    }

    /// Zebra crossings and stop lines, from the same masks plus a greyscale copy of the frame.
    public var markingExtractor = MarkingExtractor()

    /// Lane polylines (normalised image coordinates), the drivable share ahead, and zebra
    /// crossings / stop lines.
    public func read(_ pixelBuffer: CVPixelBuffer) async throws
        -> (lanes: [LanePolyline], drivable: Double?, markings: [RoadMarking])
    {
        let observations = try await request.perform(on: pixelBuffer, orientation: .up)
        var maps: [String: ([Float], Int, Int)] = [:]
        for case let o as CoreMLFeatureValueObservation in observations {
            if let (v, w, h) = Self.floats(o.featureValue) {
                // Zero probability above the road part the model saw.
                maps[o.featureName] = skippedRows == 0 ? (v, w, h)
                    : ([Float](repeating: 0, count: skippedRows * w) + v, w, h + skippedRows)
            }
        }
        var lanes: [LanePolyline] = []
        var drivable: Double?
        if let (v, w, h) = maps["lanes"] {
            lanes = v.withUnsafeBufferPointer { extractor.extract(probs: $0, width: w, height: h) }
        }
        if let (v, w, h) = maps["drivable"] {
            drivable = v.withUnsafeBufferPointer { LaneExtractor.drivableShare(probs: $0, width: w, height: h) }
        }
        var markings: [RoadMarking] = []
        if let (lv, w, h) = maps["lanes"] {
            let luma = LumaGrid(pixelBuffer: pixelBuffer, width: w, height: h,
                                fromRow: Int(markingExtractor.config.topRow * Double(h)))
            let dv = maps["drivable"].flatMap { $0.1 == w && $0.2 == h ? $0.0 : nil }
            markings = lv.withUnsafeBufferPointer { lb in
                guard let dv else { return markingExtractor.extract(lanes: lb, width: w, height: h, luma: luma) }
                return dv.withUnsafeBufferPointer {
                    markingExtractor.extract(lanes: lb, width: w, height: h, luma: luma, drivable: $0)
                }
            }
        }
        return (lanes, drivable, markings)
    }

    /// The output map as Float, with its width and height ([1, H, W] or [H, W]).
    static func floats(_ v: MLSendableFeatureValue) -> ([Float], Int, Int)? {
        if let a = v.shapedArrayValue(of: Float16.self), a.shape.count >= 2 {
            return (a.scalars.map(Float.init), a.shape[a.shape.count - 1], a.shape[a.shape.count - 2])
        }
        if let a = v.shapedArrayValue(of: Float.self), a.shape.count >= 2 {
            return (a.scalars, a.shape[a.shape.count - 1], a.shape[a.shape.count - 2])
        }
        return nil
    }
}

/// A small image classifier run on square crops of a frame (traffic-light state, sign type).
/// Vision crops and scales the region for us (`regionOfInterest`), so no pixel copies are made.
public final class CropClassifier: @unchecked Sendable {
    private let base: CoreMLRequest
    /// Extra border around the box, like the training crops.
    public let margin: Double

    public init(modelURL: URL, margin: Double) async throws {
        var request = CoreMLRequest(model: try CoreMLModelContainer(model: try await ModelLoader.load(modelURL)))
        request.cropAndScaleAction = .scaleToFill
        base = request
        self.margin = margin
    }

    public static func bundled(_ name: String, margin: Double, in bundle: Bundle = .main) async throws -> CropClassifier? {
        guard let url = ModelLoader.bundled(name, in: bundle) else { return nil }
        return try await CropClassifier(modelURL: url, margin: margin)
    }

    /// Top class and confidence for a box (normalised, top-left origin).
    public func classify(_ pixelBuffer: CVPixelBuffer, x: Double, y: Double, w: Double, h: Double) async throws
        -> (label: String, p: Double)?
    {
        let iw = Double(CVPixelBufferGetWidth(pixelBuffer)), ih = Double(CVPixelBufferGetHeight(pixelBuffer))
        var request = base
        request.regionOfInterest = Self.squareRegion(x: x, y: y, w: w, h: h, imageWidth: iw, imageHeight: ih,
                                                     margin: margin)
        let observations = try await request.perform(on: pixelBuffer, orientation: .up)
        let best = observations.compactMap { $0 as? ClassificationObservation }.max { $0.confidence < $1.confidence }
        return best.map { ($0.identifier, Double($0.confidence)) }
    }

    /// A square (in pixels) around the box, grown by `margin`, clamped to the image, in Vision's
    /// normalised lower-left-origin coordinates.
    static func squareRegion(x: Double, y: Double, w: Double, h: Double, imageWidth iw: Double, imageHeight ih: Double,
                             margin: Double) -> NormalizedRect {
        let side = max(w * iw, h * ih) * (1 + margin)
        let nw = min(1, side / iw), nh = min(1, side / ih)
        let cx = x + w / 2, cy = y + h / 2
        let left = min(max(0, cx - nw / 2), 1 - nw)
        let top = min(max(0, cy - nh / 2), 1 - nh)
        return NormalizedRect(x: left, y: 1 - top - nh, width: nw, height: nh)
    }
}

/// One-class sign detector (YOLO11s fine-tuned on MTSD at 1280 px, see `ml/src/ida_ml/signs.py`).
public final class SignDetector: @unchecked Sendable {
    public static let bundledModelName = "IDASignDetector"
    private var request: CoreMLRequest
    public var minConfidence = 0.35
    /// Model input width over height. A model wider than the frame (e.g. 1280×480 against 16:9)
    /// reads only the top band of the frame with its shape: signs stand above the road (on the five
    /// drives to 15 Dec, 99.9 % of sign boxes ended in the top 69 % of the frame).
    public let inputAspect: Double?
    private var bandHeight: Double?

    public init(modelURL: URL) async throws {
        let model = try await ModelLoader.load(modelURL)
        var request = CoreMLRequest(model: try CoreMLModelContainer(model: model))
        request.cropAndScaleAction = .scaleToFit
        self.request = request
        inputAspect = model.modelDescription.inputDescriptionsByName.values.lazy
            .compactMap(\.imageConstraint).first.map { Double($0.pixelsWide) / Double($0.pixelsHigh) }
    }

    public static func bundled(in bundle: Bundle = .main) async throws -> SignDetector? {
        guard let url = ModelLoader.bundled(bundledModelName, in: bundle) else { return nil }
        return try await SignDetector(modelURL: url)
    }

    /// Boxes (normalised, top-left origin) and confidences.
    public func detect(_ pixelBuffer: CVPixelBuffer) async throws -> [(p: Double, x: Double, y: Double, w: Double, h: Double)] {
        let frameAspect = Double(CVPixelBufferGetWidth(pixelBuffer)) / Double(CVPixelBufferGetHeight(pixelBuffer))
        let band = inputAspect.map { min(1, frameAspect / $0) } ?? 1
        if band != bandHeight {
            // Vision's normalised rects have a bottom-left origin: the top band starts at y = 1 − band.
            request.regionOfInterest = NormalizedRect(x: 0, y: 1 - band, width: 1, height: band)
            bandHeight = band
        }
        let observations = try await request.perform(on: pixelBuffer, orientation: .up)
        return observations.compactMap { o in
            // Not `labels`: with one class Vision always reports 1.0 there (see `Detector`).
            guard let obj = o as? RecognizedObjectObservation,
                  Double(obj.confidence) >= minConfidence else { return nil }
            // These boxes come back relative to the region of interest (measured 16 Dec on the 15 Dec drive:
            // y and height were the whole-frame values ÷ 0.667), unlike Vision's face boxes: map them
            // back. The band spans the full width and starts at the top, so x is unchanged.
            let b = obj.boundingBox
            return (Double(obj.confidence), b.origin.x, (1 - b.origin.y - b.height) * band, b.width, b.height * band)
        }
    }
}

/// Reads the road from a frame: lane lines (as often as `AnalysisRates` says), traffic-light states (crops of the
/// object detector's lights) and signs (own detector + classifier, a few times a second). Each
/// part is optional: missing models are skipped, so the app works with whatever is bundled.
public final class RoadReader: @unchecked Sendable {
    public struct Options: Sendable {
        public var maxLights = 4
        public var maxSigns = 6
        /// Lights smaller than this (pixels, longer side) are unreadable.
        public var minLightPixels = 8.0
        /// Arrows need a bigger light: a lamp is about a third of the housing's height.
        public var minArrowPixels = 28.0
        public var minSignPixels = 12.0
        /// Vehicles read for brake lamps: at most this many, at least this wide (pixels), with
        /// their centre in the middle of the image (the ones that can be followed).
        public var maxLamps = 2
        public var minLampPixels = 40.0
        public var lampCentre = 0.2...0.8
        /// Vehicles read for turn signals (amber, no model): at most this many, the largest, at least
        /// this wide (pixels). Off when false.
        public var readSignals = true
        public var maxSignals = 6
        public var minSignalPixels = 60.0
        /// People read for body pose (M4): at most this many, the tallest, at least this tall
        /// (pixels), at the lane model's rate. Off when false.
        public var readPoses = true
        public var maxPoses = 4
        public var minPosePixels = 60.0
        public init() {}
    }

    public let lanes: LaneSegmenter?
    public let lights: CropClassifier?
    public let arrows: CropClassifier?
    public let signDetector: SignDetector?
    public let signClassifier: CropClassifier?
    /// Brake lamps on / off of the vehicles ahead (M4).
    public let brakeLamps: CropClassifier?
    public var options: Options
    private var lanePacer = Pacer()
    private var signPacer = Pacer()
    private var posePacer = Pacer()
    private let poseReader = PoseReader()
    /// Model errors already logged (each kind once, so a failing model doesn't flood the log).
    private var logged = Set<String>()

    private func report(_ part: String, _ error: Error) {
        guard logged.insert(part).inserted else { return }
        log.error("\(part, privacy: .public) failed: \(String(describing: error), privacy: .public)")
    }

    public static let lightModelName = "IDALightState"
    public static let arrowModelName = "IDALightArrow"
    public static let signClassifierName = "IDASignClassifier"
    public static let brakeLampModelName = "IDABrakeLamp"

    public init(lanes: LaneSegmenter?, lights: CropClassifier?, signDetector: SignDetector?,
                signClassifier: CropClassifier?, arrows: CropClassifier? = nil, brakeLamps: CropClassifier? = nil,
                options: Options = Options()) {
        self.brakeLamps = brakeLamps
        self.arrows = arrows
        self.lanes = lanes
        self.lights = lights
        self.signDetector = signDetector
        self.signClassifier = signClassifier
        self.options = options
    }

    /// Whatever road models the app bundles; nil when there are none.
    public static func bundled(in bundle: Bundle = .main) async -> RoadReader? {
        await load { ModelLoader.bundled($0, in: bundle) }
    }

    /// The road models in a folder (`IDALaneSegmenter.mlpackage` etc., as in `App/IDA/Models`).
    public static func load(from folder: URL) async -> RoadReader? {
        await load { name in
            let url = folder.appending(path: "\(name).mlpackage")
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }

    /// Loads each model `locate` finds; nil when there are none.
    static func load(locate: (String) -> URL?) async -> RoadReader? {
        func get<T>(_ name: String, _ make: (URL) async throws -> T) async -> T? {
            guard let url = locate(name) else { return nil }
            return try? await make(url)
        }
        let lanes = await get(LaneSegmenter.bundledModelName) { try await LaneSegmenter(modelURL: $0) }
        let lights = await get(lightModelName) { try await CropClassifier(modelURL: $0, margin: 0.25) }
        let arrows = await get(arrowModelName) { try await CropClassifier(modelURL: $0, margin: 0.25) }
        let signs = await get(SignDetector.bundledModelName) { try await SignDetector(modelURL: $0) }
        let signCls = await get(signClassifierName) { try await CropClassifier(modelURL: $0, margin: 0.15) }
        // Margin as the training crops (ml/src/ida_ml/brakelamp.py MARGIN).
        let lamps = await get(brakeLampModelName) { try await CropClassifier(modelURL: $0, margin: 0.05) }
        guard lanes != nil || lights != nil || (signs != nil && signCls != nil) || lamps != nil else { return nil }
        return RoadReader(lanes: lanes, lights: lights, signDetector: signs, signClassifier: signCls, arrows: arrows,
                          brakeLamps: lamps)
    }

    /// Which parts are available, for the status line ("lanes · lights · signs").
    public var summary: String {
        var parts: [String] = []
        if lanes != nil { parts.append("lanes") }
        if lights != nil { parts.append(arrows != nil ? "lights + arrows" : "lights") }
        if signDetector != nil, signClassifier != nil { parts.append("signs") }
        if brakeLamps != nil { parts.append("brake lamps") }
        if options.readPoses { parts.append("pose") }
        return parts.joined(separator: " · ")
    }

    /// Reads one frame. `detections` are the object detector's boxes for the same frame (lights
    /// are taken from them). Call one at a time (the perception engine guarantees it).
    public func read(_ pixelBuffer: CVPixelBuffer, t: Double, index: Int?, detections: [Detection],
                     rates: AnalysisRates = .full) async -> RoadFrame {
        let start = HostClock.now()
        var frame = RoadFrame(t: t, i: index)
        let iw = Double(CVPixelBufferGetWidth(pixelBuffer)), ih = Double(CVPixelBufferGetHeight(pixelBuffer))

        if lanes != nil, !lanePacer.due(t, rate: rates.lanes) {
            frame.lanesRead = false
        } else if let lanes {
            do {
                let r = try await lanes.read(pixelBuffer)
                frame.lanes = r.lanes
                frame.drivable = r.drivable.map(round4)
                frame.markings = r.markings.isEmpty ? nil : r.markings
                if r.drivable == nil { report("lanes output", CocoaError(.coderValueNotFound)) }
            } catch {
                report("lanes", error)
            }
        }

        if let lights {
            let boxes = detections.filter { $0.cls == .trafficLight && max($0.w * iw, $0.h * ih) >= options.minLightPixels }
                .sorted { $0.w * $0.h > $1.w * $1.h }
                .prefix(options.maxLights)
            for d in boxes {
                let r: (label: String, p: Double)?
                do { r = try await lights.classify(pixelBuffer, x: d.x, y: d.y, w: d.w, h: d.h) } catch {
                    report("lights", error)
                    continue
                }
                guard let r, let state = LightState(rawValue: r.label) else { continue }
                var light = LightDetection(state: state, p: round4(r.p), x: d.x, y: d.y, w: d.w, h: d.h, pd: round4(d.p))
                if let arrows, state != .off, max(d.w * iw, d.h * ih) >= options.minArrowPixels {
                    do {
                        if let a = try await arrows.classify(pixelBuffer, x: d.x, y: d.y, w: d.w, h: d.h),
                           let arrow = LightArrow(rawValue: a.label) {
                            (light.arrow, light.arrowP) = (arrow, round4(a.p))
                        }
                    } catch { report("arrows", error) }
                }
                frame.lights.append(light)
            }
        }

        if let signDetector, let signClassifier, signPacer.due(t, rate: rates.signs) {
            let boxes = ((try? await signDetector.detect(pixelBuffer)) ?? [])
                .filter { max($0.w * iw, $0.h * ih) >= options.minSignPixels }
                .sorted { $0.w * $0.h > $1.w * $1.h }
                .prefix(options.maxSigns)
            for b in boxes {
                guard let r = try? await signClassifier.classify(pixelBuffer, x: b.x, y: b.y, w: b.w, h: b.h),
                      let cls = SignClass(rawValue: r.label) else { continue }
                frame.signs.append(SignDetection(cls: cls, p: round4(r.p), pd: round4(b.p), x: b.x, y: b.y, w: b.w, h: b.h))
            }
        }
        if let brakeLamps {
            let cars = detections.filter {
                [.car, .truck, .bus].contains($0.cls) && $0.w * iw >= options.minLampPixels
                    && options.lampCentre.contains($0.x + $0.w / 2) && $0.x > 0.005 && $0.x + $0.w < 0.995
            }
            .sorted { $0.w * $0.h > $1.w * $1.h }
            .prefix(options.maxLamps)
            var lamps: [LampReading] = []
            for d in cars {
                do {
                    guard let r = try await brakeLamps.classify(pixelBuffer, x: d.x, y: d.y, w: d.w, h: d.h) else { continue }
                    let on = r.label == "on" ? r.p : 1 - r.p
                    lamps.append(LampReading(p: round4(on), x: d.x, y: d.y, w: d.w, h: d.h))
                } catch { report("brake lamps", error) }
            }
            frame.lamps = lamps
        }
        if options.readSignals {
            let cars = detections.filter {
                [.car, .truck, .bus].contains($0.cls) && $0.w * iw >= options.minSignalPixels
                    && $0.x > 0.005 && $0.x + $0.w < 0.995
            }
            .sorted { $0.w * $0.h > $1.w * $1.h }
            .prefix(options.maxSignals)
            frame.signals = cars.compactMap { d in
                AmberMeter.measure(pixelBuffer, x: d.x, y: d.y, w: d.w, h: d.h).map {
                    SignalReading(l: round4($0.left), r: round4($0.right), x: d.x, y: d.y, w: d.w, h: d.h)
                }
            }
        }
        if options.readPoses, posePacer.due(t, rate: min(rates.lanes, 10)) {
            let people = detections.filter {
                $0.cls == .person && $0.h * ih >= options.minPosePixels && $0.x > 0.005 && $0.x + $0.w < 0.995
            }
            .sorted { $0.h > $1.h }
            .prefix(options.maxPoses)
            if !people.isEmpty {
                do { frame.poses = try await poseReader.read(pixelBuffer, boxes: Array(people)) } catch { report("pose", error) }
            }
        }
        frame.ms = round4((HostClock.now() - start) * 1000)
        return frame
    }
}
