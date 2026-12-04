import CoreImage
import CoreImage.CIFilterBuiltins
import CoreML
import CoreVideo
import Foundation
import Vision

/// A region to blur, in pixels with a lower-left origin (Core Image convention).
public struct BlurRegion: Sendable, Equatable {
    public enum Kind: String, Sendable { case face, plate }
    public var rect: CGRect
    public var kind: Kind
    public var confidence: Float

    public init(rect: CGRect, kind: Kind, confidence: Float) {
        self.rect = rect
        self.kind = kind
        self.confidence = confidence
    }
}

public struct AnonymizerOptions: Sendable {
    /// Each detected box is grown by this fraction of its size on every side.
    public var margin: Double = 0.25
    /// A region stays blurred for this many frames after its last detection, so a single missed
    /// detection never shows a face or plate.
    public var holdFrames = 8
    /// Minimum plate detector confidence.
    public var plateConfidence: Float = 0.2
    /// Smallest region side in pixels (tiny boxes are grown to this).
    public var minSide: Double = 12

    public init() {}
}

/// Detects faces (Apple Vision) and number plates (optional Core ML model) and blurs them.
///
/// Stateful: keeps recent regions for the temporal hold. Use one instance per video, from one task.
public final class FrameAnonymizer: @unchecked Sendable {
    public let options: AnonymizerOptions
    public let plateModelName: String?
    private let plateRequest: CoreMLRequest?
    private let faceRequest = DetectFaceRectanglesRequest()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var recent: [(region: BlurRegion, lastSeen: Int)] = []

    public static let faceDetectorName = "Vision.DetectFaceRectanglesRequest"

    /// - Parameter plateModelURL: a `.mlpackage`, `.mlmodel` or compiled `.mlmodelc` detector whose
    ///   output Vision understands as object detections (e.g. Ultralytics export with `nms=True`).
    public init(plateModelURL: URL? = nil, options: AnonymizerOptions = AnonymizerOptions()) async throws {
        self.options = options
        if let url = plateModelURL {
            let compiled = url.pathExtension == "mlmodelc" ? url : try await MLModel.compileModel(at: url)
            let config = MLModelConfiguration()
            config.computeUnits = .all
            let model = try MLModel(contentsOf: compiled, configuration: config)
            var request = CoreMLRequest(model: try CoreMLModelContainer(model: model))
            request.cropAndScaleAction = .scaleToFit
            plateRequest = request
            plateModelName = url.deletingPathExtension().lastPathComponent
        } else {
            plateRequest = nil
            plateModelName = nil
        }
    }

    /// Faces and plates detected in this frame (no hold applied).
    public func detect(_ pixelBuffer: CVPixelBuffer) async throws -> [BlurRegion] {
        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        var regions: [BlurRegion] = []
        for face in try await faceRequest.perform(on: pixelBuffer) {
            regions.append(BlurRegion(rect: face.boundingBox.toImageCoordinates(size, origin: .lowerLeft),
                                      kind: .face, confidence: face.confidence))
        }
        if let plateRequest {
            for case let obj as RecognizedObjectObservation in try await plateRequest.perform(on: pixelBuffer)
            where obj.confidence >= options.plateConfidence {
                regions.append(BlurRegion(rect: obj.boundingBox.toImageCoordinates(size, origin: .lowerLeft),
                                          kind: .plate, confidence: obj.confidence))
            }
        }
        return regions
    }

    /// Adds this frame's detections to the hold buffer and returns everything to blur now.
    public func regionsToBlur(detections: [BlurRegion], frameIndex: Int, imageSize: CGSize) -> [BlurRegion] {
        let bounds = CGRect(origin: .zero, size: imageSize)
        for d in detections {
            var r = d
            r.rect = expand(d.rect).intersection(bounds)
            if !r.rect.isEmpty { recent.append((r, frameIndex)) }
        }
        recent.removeAll { frameIndex - $0.lastSeen > options.holdFrames }
        return recent.map(\.region)
    }

    private func expand(_ rect: CGRect) -> CGRect {
        let dx = max(rect.width * options.margin, (options.minSide - rect.width) / 2)
        let dy = max(rect.height * options.margin, (options.minSide - rect.height) / 2)
        return rect.insetBy(dx: -dx, dy: -dy)
    }

    /// Returns a new BGRA pixel buffer with every region pixelated and softened.
    public func blur(_ pixelBuffer: CVPixelBuffer, regions: [BlurRegion]) throws -> CVPixelBuffer {
        let source = CIImage(cvPixelBuffer: pixelBuffer)
        var output = source
        for region in regions {
            let rect = region.rect.integral
            let side = min(rect.width, rect.height)
            let pixellate = CIFilter.pixellate()
            pixellate.inputImage = source.cropped(to: rect).clampedToExtent()
            pixellate.center = CGPoint(x: rect.midX, y: rect.midY)
            pixellate.scale = Float(max(6, side / 5))
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = pixellate.outputImage
            blur.radius = Float(max(2, side / 12))
            guard let blurred = blur.outputImage?.cropped(to: rect) else { continue }
            output = blurred.composited(over: output)
        }
        var out: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        CVPixelBufferCreate(nil, CVPixelBufferGetWidth(pixelBuffer), CVPixelBufferGetHeight(pixelBuffer),
                            kCVPixelFormatType_32BGRA, attrs as CFDictionary, &out)
        guard let out else { throw AnonymizerError.pixelBuffer }
        context.render(output, to: out)
        return out
    }
}

public enum AnonymizerError: Error, CustomStringConvertible {
    case pixelBuffer
    case alreadyAnonymized(String)
    case frameCountMismatch(expected: Int, written: Int)
    case outputExists(String)

    public var description: String {
        switch self {
        case .pixelBuffer: "Could not create a pixel buffer."
        case .alreadyAnonymized(let id): "\(id) is already anonymized (use --force to redo)."
        case .frameCountMismatch(let e, let w): "Wrote \(w) frames but the input has \(e)."
        case .outputExists(let p): "Output \(p) already exists."
        }
    }
}
