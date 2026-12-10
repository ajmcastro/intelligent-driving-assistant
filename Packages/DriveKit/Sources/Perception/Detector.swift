import CoreML
import CoreVideo
import DriveCore
import Foundation
import ImageIO
import Vision

/// Runs the object detector (YOLO11 exported to Core ML with NMS, see `ml/src/ida_ml/detector.py`)
/// through Vision, which scales the camera frame to the model's input and hands back labelled boxes.
///
/// Core ML picks the Neural Engine on iPhone/iPad/Mac (`computeUnits = .all`); the Simulator falls
/// back to the CPU, so it is much slower there.
///
/// Swift note: `final class … @unchecked Sendable` because Vision requests aren't marked Sendable;
/// callers must run one `detect` at a time (`LatestOnlyRunner` guarantees that).
public final class Detector: @unchecked Sendable {
    public struct Options: Sendable {
        /// Lowest confidence kept. Low on purpose: the tracker's second round uses weak boxes
        /// (0.25–0.5) to keep tracks alive; the exported model's own NMS stops at about 0.25.
        public var minConfidence = 0.25
        /// Classes kept (all road-relevant ones by default).
        public var classes = Set(ObjectClass.allCases)
        public init() {}
    }

    public let options: Options
    /// Model file name without extension, for logs and reports.
    public let modelName: String
    private var request: CoreMLRequest

    /// File name the app bundles the model under (`App/IDA/Models/IDAObjectDetector.mlpackage`).
    public static let bundledModelName = "IDAObjectDetector"

    /// - Parameter modelURL: `.mlpackage`/`.mlmodel` (compiled here) or compiled `.mlmodelc`.
    public init(modelURL: URL, options: Options = Options()) async throws {
        self.options = options
        let compiled = modelURL.pathExtension == "mlmodelc" ? modelURL : try await MLModel.compileModel(at: modelURL)
        let config = MLModelConfiguration()
        config.computeUnits = .all
        let model = try MLModel(contentsOf: compiled, configuration: config)
        var request = CoreMLRequest(model: try CoreMLModelContainer(model: model))
        // Letterbox: the whole frame is seen, no edges are cropped away.
        request.cropAndScaleAction = .scaleToFit
        self.request = request
        modelName = modelURL.deletingPathExtension().lastPathComponent
    }

    /// The detector bundled with the app, if present.
    public static func bundled(in bundle: Bundle = .main, options: Options = Options()) async throws -> Detector? {
        guard let url = bundle.url(forResource: bundledModelName, withExtension: "mlmodelc")
                ?? bundle.url(forResource: bundledModelName, withExtension: "mlpackage") else { return nil }
        return try await Detector(modelURL: url, options: options)
    }

    /// Detections in one frame. The buffer is used as is (the landscape mount needs no rotation).
    public func detect(_ pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation = .up) async throws
        -> [Detection]
    {
        let observations = try await request.perform(on: pixelBuffer, orientation: orientation)
        var result: [Detection] = []
        // The model's score is `obj.confidence`. Vision rescales `labels` so they sum to 1: the top
        // label is about 0.99 even for a 0.25 guess, so it only tells which class it is.
        for case let obj as RecognizedObjectObservation in observations {
            guard let top = obj.labels.first, let cls = ObjectClass(cocoLabel: top.identifier),
                  options.classes.contains(cls), Double(obj.confidence) >= options.minConfidence else { continue }
            // Vision boxes are normalised with the origin at the bottom-left; ours at the top-left.
            let b = obj.boundingBox
            result.append(Detection(cls: cls, p: Double(obj.confidence), x: b.origin.x,
                                    y: 1 - b.origin.y - b.height, w: b.width, h: b.height))
        }
        return result
    }
}
