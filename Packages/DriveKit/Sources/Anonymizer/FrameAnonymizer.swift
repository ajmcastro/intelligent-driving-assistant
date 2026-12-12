import CoreImage
import CoreImage.CIFilterBuiltins
import CoreML
import CoreVideo
import Foundation
import Vision

/// A region to blur, in pixels with a lower-left origin (Core Image convention).
public struct BlurRegion: Sendable, Equatable {
    /// `head`: the top of a person box from the object detector, blurred whether or not a face was found.
    public enum Kind: String, Sendable { case face, plate, head }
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
    /// Faces and plates are also searched in these overlapping parts of the frame (normalised,
    /// lower-left origin). On the whole 1920x1080 frame Vision misses faces under ~40 px and the
    /// plate model (640 px input) misses small plates: on 200 city frames, tiles found a face in
    /// 25 of 69 frames with people instead of 5, and a plate in 121 of 130 frames with near vehicles
    /// instead of 98. Each tile is a separate model run (about 7x the time).
    public var tiles: [CGRect] = [0.0, 0.3, 0.6].flatMap { x in
        [0.0, 0.4].map { y in CGRect(x: x, y: y, width: 0.4, height: 0.6) }
    }
    /// Plate boxes wider than this share of the frame, or narrower than tall (pixels), are not plates:
    /// the model returns a few low-confidence boxes over whole cars. A car plate 2 m ahead is ~0.18 wide.
    public var plateMaxWidth = 0.2
    public var plateMinAspect = 0.9
    /// Person boxes (object detector) whose top part is blurred as a head, so faces that are turned,
    /// small or blurred by motion are still covered.
    public var personConfidence: Float = 0.3
    /// Share of the person box's height taken as the head (a standing adult's head is ~1/7).
    public var headFraction = 0.22
    /// Persons shorter than this (pixels) are too small for a face to be recognisable.
    public var minPersonHeight = 24.0

    public init() {}
}

/// Detects faces (Apple Vision, whole frame plus tiles), heads of people (optional object detector,
/// COCO "person") and number plates (optional Core ML model) and blurs them.
///
/// Stateful: keeps recent regions for the temporal hold. Use one instance per video, from one task.
public final class FrameAnonymizer: @unchecked Sendable {
    public let options: AnonymizerOptions
    public let plateModelName: String?
    private let plateRequest: CoreMLRequest?
    private let personRequest: CoreMLRequest?
    public let personModelName: String?
    private let faceRequest = DetectFaceRectanglesRequest()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var recent: [(region: BlurRegion, lastSeen: Int)] = []

    public static let faceDetectorName = "Vision.DetectFaceRectanglesRequest"

    /// - Parameter plateModelURL: a `.mlpackage`, `.mlmodel` or compiled `.mlmodelc` detector whose
    ///   output Vision understands as object detections (e.g. Ultralytics export with `nms=True`).
    /// - Parameter personModelURL: the app's object detector (COCO classes, `IDAObjectDetector`);
    ///   its "person" boxes give the head regions.
    public init(plateModelURL: URL? = nil, personModelURL: URL? = nil,
                options: AnonymizerOptions = AnonymizerOptions()) async throws {
        self.options = options
        // `Optional.map` can't take an async function, hence the `if let`s.
        if let url = plateModelURL { plateRequest = try await Self.request(url) } else { plateRequest = nil }
        plateModelName = plateModelURL?.deletingPathExtension().lastPathComponent
        if let url = personModelURL { personRequest = try await Self.request(url) } else { personRequest = nil }
        personModelName = personModelURL?.deletingPathExtension().lastPathComponent
    }

    private static func request(_ url: URL) async throws -> CoreMLRequest {
        let compiled = url.pathExtension == "mlmodelc" ? url : try await MLModel.compileModel(at: url)
        let config = MLModelConfiguration()
        config.computeUnits = .all
        let model = try MLModel(contentsOf: compiled, configuration: config)
        var request = CoreMLRequest(model: try CoreMLModelContainer(model: model))
        request.cropAndScaleAction = .scaleToFit
        return request
    }

    /// The parts of the frame searched, in pixels (lower-left origin): the whole frame, then each tile.
    func searchRects(_ size: CGSize) -> [CGRect] {
        [CGRect(origin: .zero, size: size)] + options.tiles.map {
            CGRect(x: $0.minX * size.width, y: $0.minY * size.height,
                   width: $0.width * size.width, height: $0.height * size.height).integral
        }
    }

    /// Faces and plates detected in this frame (no hold applied).
    public func detect(_ pixelBuffer: CVPixelBuffer) async throws -> [BlurRegion] {
        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        var regions: [BlurRegion] = []
        // Each tile is cropped and searched as its own image. (Vision's `regionOfInterest` does the
        // same for faces, but `CoreMLRequest` with `scaleToFit` returned boxes in mixed tile/frame
        // coordinates, so cropping is done by hand for both.)
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        for rect in searchRects(size) {
            let tile = image.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            func place(_ box: NormalizedRect) -> CGRect {
                box.toImageCoordinates(rect.size, origin: .lowerLeft).offsetBy(dx: rect.minX, dy: rect.minY)
            }
            for face in try await faceRequest.perform(on: tile) {
                regions.append(BlurRegion(rect: place(face.boundingBox), kind: .face, confidence: face.confidence))
            }
            if let plateRequest {
                for case let obj as RecognizedObjectObservation in try await plateRequest.perform(on: tile)
                where obj.confidence >= options.plateConfidence {
                    let box = place(obj.boundingBox)
                    if Self.isPlausiblePlate(box, frameWidth: size.width, options: options) {
                        regions.append(BlurRegion(rect: box, kind: .plate, confidence: obj.confidence))
                    }
                }
            }
        }
        if let personRequest {
            for case let obj as RecognizedObjectObservation in try await personRequest.perform(on: pixelBuffer)
            where obj.confidence >= options.personConfidence && obj.labels.first?.identifier == "person" {
                let box = obj.boundingBox.toImageCoordinates(size, origin: .lowerLeft)
                if let head = Self.head(of: box, options: options) {
                    regions.append(BlurRegion(rect: head, kind: .head, confidence: obj.confidence))
                }
            }
        }
        return Self.dropDuplicates(regions)
    }

    static func isPlausiblePlate(_ box: CGRect, frameWidth: Double, options: AnonymizerOptions) -> Bool {
        box.width <= options.plateMaxWidth * frameWidth && box.width >= options.plateMinAspect * box.height
    }

    /// Top of a person box (lower-left origin, so the top is `maxY`), or nil for tiny people.
    static func head(of person: CGRect, options: AnonymizerOptions) -> CGRect? {
        guard person.height >= options.minPersonHeight else { return nil }
        let h = person.height * options.headFraction
        return CGRect(x: person.minX, y: person.maxY - h, width: person.width, height: h)
    }

    /// The same face or plate found on the whole frame and in overlapping tiles counts once.
    static func dropDuplicates(_ regions: [BlurRegion]) -> [BlurRegion] {
        var out: [BlurRegion] = []
        for r in regions {
            let centre = CGPoint(x: r.rect.midX, y: r.rect.midY)
            if let i = out.firstIndex(where: { $0.kind == r.kind && $0.rect.contains(centre) }) {
                out[i].rect = out[i].rect.union(r.rect)
            } else {
                out.append(r)
            }
        }
        return out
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
