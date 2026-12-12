import CoreGraphics
import CoreImage
import CoreMedia
import DriveCore
import Foundation
import ImageIO
import Recording
import Replay
import UniformTypeIdentifiers

/// Blurs faces and plates in a whole session and writes an anonymised copy.
/// See docs/07-privacy-and-anonymization.md.
public struct SessionAnonymizer: Sendable {
    public struct Summary: Sendable {
        public var output: URL
        public var frames: Int
        public var framesWithRegions: Int
        public var faces: Int
        public var plates: Int
        public var heads: Int
        public var plateDetector: String?
        public var personDetector: String?
        public var reviewSheet: URL?
    }

    public static let toolVersion = "ida-anonymize 0.2"
    public static let reviewSheetName = "anonymization_review.jpg"

    public var plateModelURL: URL?
    /// Object detector whose "person" boxes give head regions (see `FrameAnonymizer`).
    public var personModelURL: URL?
    public var options = AnonymizerOptions()
    public var force = false

    public init(plateModelURL: URL? = nil, personModelURL: URL? = nil) {
        self.plateModelURL = plateModelURL
        self.personModelURL = personModelURL
    }

    /// Anonymises `input` into `output` (a new session folder). `progress` gets (done, total).
    public func run(input: URL, output: URL,
                    progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> Summary {
        let session = try RecordedSession(folder: input)
        if session.meta.anonymization.status == .anonymized && !force {
            throw AnonymizerError.alreadyAnonymized(session.meta.sessionId)
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: output.path) { throw AnonymizerError.outputExists(output.path) }
        let staging = output.deletingLastPathComponent()
            .appending(path: ".\(output.lastPathComponent).partial", directoryHint: .isDirectory)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)

        let anonymizer = try await FrameAnonymizer(plateModelURL: plateModelURL, personModelURL: personModelURL,
                                                   options: options)
        let reader = try await VideoFrameReader(url: session.videoURL)
        let size = CGSize(width: reader.width, height: reader.height)
        let bitRate = max(2_000_000, Int(Double(reader.width * reader.height) * 30 * 0.16))
        let writer = try VideoFileWriter(
            url: staging.appending(path: SessionLayout.video),
            settings: VideoSettings(width: reader.width, height: reader.height, bitRate: bitRate,
                                    expectsRealTime: false))

        let total = session.frames.count
        var frames = 0, withRegions = 0, faces = 0, plates = 0, heads = 0
        var sheet = ReviewSheet(maxTiles: 12, expectedFrames: total)
        while let frame = try reader.next() {
            let detections = try await anonymizer.detect(frame.pixelBuffer)
            faces += detections.count { $0.kind == .face }
            plates += detections.count { $0.kind == .plate }
            heads += detections.count { $0.kind == .head }
            let regions = anonymizer.regionsToBlur(detections: detections, frameIndex: frame.index, imageSize: size)
            let out = regions.isEmpty ? frame.pixelBuffer : try anonymizer.blur(frame.pixelBuffer, regions: regions)
            if !regions.isEmpty {
                withRegions += 1
                sheet.consider(out, regions: regions, frameIndex: frame.index)
            }
            try writer.append(out, presentationTime: CMTime(seconds: frame.videoTime, preferredTimescale: 90_000))
            frames += 1
            if frames % 30 == 0 { progress?(frames, total) }
        }
        try await writer.finish()
        if frames != total, total > 0 {
            throw AnonymizerError.frameCountMismatch(expected: total, written: frames)
        }

        // Copy sensor logs unchanged.
        for name in SessionLayout.logs {
            let src = input.appending(path: name)
            if fm.fileExists(atPath: src.path) { try fm.copyItem(at: src, to: staging.appending(path: name)) }
        }
        var reviewURL: URL?
        if let image = sheet.render() {
            reviewURL = staging.appending(path: Self.reviewSheetName)
            try ReviewSheet.writeJPEG(image, to: reviewURL!)
        }

        var meta = session.meta
        meta.sessionId = output.lastPathComponent
        meta.anonymization = AnonymizationInfo(
            status: session.meta.synthetic ? .notApplicable : .anonymized, date: Date(),
            faceDetector: FrameAnonymizer.faceDetectorName
                + " (\(options.tiles.count) tiles)" + (anonymizer.personModelName.map { " + person heads (\($0))" } ?? ""),
            plateDetector: anonymizer.plateModelName.map { "\($0) (\(options.tiles.count) tiles)" },
            framesProcessed: frames, regionsBlurred: faces + plates + heads, toolVersion: Self.toolVersion)
        if session.meta.synthetic { meta.anonymization.status = .notApplicable }
        try meta.write(to: staging)

        try fm.moveItem(at: staging, to: output)
        return Summary(output: output, frames: frames, framesWithRegions: withRegions, faces: faces,
                       plates: plates, heads: heads, plateDetector: anonymizer.plateModelName,
                       personDetector: anonymizer.personModelName,
                       reviewSheet: reviewURL.map { output.appending(path: $0.lastPathComponent) })
    }
}

/// Grid of anonymised frames with the blurred regions outlined, for a quick human check.
struct ReviewSheet {
    let maxTiles: Int
    let expectedFrames: Int
    private(set) var tiles: [(frame: Int, image: CGImage)] = []
    private let context = CIContext()
    private let tileWidth = 480.0

    init(maxTiles: Int, expectedFrames: Int) {
        self.maxTiles = maxTiles
        self.expectedFrames = max(expectedFrames, 1)
    }

    /// Keeps frames spread over the video: at most one tile per `expectedFrames / maxTiles` window.
    mutating func consider(_ pixelBuffer: CVPixelBuffer, regions: [BlurRegion], frameIndex: Int) {
        let window = max(1, expectedFrames / maxTiles)
        if let last = tiles.last, frameIndex / window == last.frame / window { return }
        guard tiles.count < maxTiles else { return }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        let scale = tileWidth / image.extent.width
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return }
        // Outline the regions (Core Graphics also uses a lower-left origin here).
        let w = cg.width, h = cg.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setLineWidth(2)
        for r in regions {
            ctx.setStrokeColor(r.kind == .face ? CGColor(red: 1, green: 0.2, blue: 0.2, alpha: 1)
                                               : CGColor(red: 1, green: 0.8, blue: 0, alpha: 1))
            ctx.stroke(r.rect.applying(CGAffineTransform(scaleX: scale, y: scale)))
        }
        if let outlined = ctx.makeImage() { tiles.append((frameIndex, outlined)) }
    }

    func render() -> CGImage? {
        guard let first = tiles.first?.image else { return nil }
        let cols = min(4, tiles.count)
        let rows = (tiles.count + cols - 1) / cols
        let tw = first.width, th = first.height
        guard let ctx = CGContext(data: nil, width: cols * tw, height: rows * th, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: cols * tw, height: rows * th))
        for (i, tile) in tiles.enumerated() {
            let col = i % cols, row = i / cols
            ctx.draw(tile.image, in: CGRect(x: col * tw, y: (rows - 1 - row) * th, width: tw, height: th))
        }
        return ctx.makeImage()
    }

    static func writeJPEG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw AnonymizerError.pixelBuffer }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(dest)
    }
}
