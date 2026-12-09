import CoreGraphics
import CoreVideo
import DriveCore
import Foundation
import ImageIO
import Perception

/// `ida-replay markings <folder>`: runs the lane segmenter and the marking finder on still
/// images (JPEG/PNG) and prints one JSON line per image. Used to tune the zebra / stop-line
/// finder on labelled photos (e.g. BDD100K) without making a session.
func runMarkings(_ args: [String]) async throws {
    guard let folder = args.dropFirst().first(where: { !$0.hasPrefix("--") }) else {
        throw CLIError(description: "usage: ida-replay markings <image folder> [--models <folder>]")
    }
    let models = try option("--models", in: args).map { URL(filePath: $0) } ?? findFolder("App/IDA/Models")
    guard let reader = await RoadReader.load(from: models), let segmenter = reader.lanes else {
        throw CLIError(description: "No IDALaneSegmenter in \(models.path)")
    }
    // Tuning knobs (see MarkingExtractor.Config).
    var c = segmenter.markingExtractor.config
    if let v = option("--min-run", in: args).flatMap(Double.init) { c.minLineRun = v }
    if let v = option("--max-gap", in: args).flatMap(Double.init) { c.maxPairGap = v }
    if let v = option("--contrast", in: args).flatMap(Int.init) { c.contrast = v }
    if let v = option("--band-bars", in: args).flatMap(Int.init) { c.bandBars = v }
    if let v = option("--band-rows", in: args).flatMap(Int.init) { c.bandRows = v }
    segmenter.markingExtractor.config = c
    let files = try FileManager.default.contentsOfDirectory(at: URL(filePath: folder), includingPropertiesForKeys: nil)
        .filter { ["jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    for file in files {
        guard let pb = pixelBuffer(file) else { continue }
        let r = try await segmenter.read(pb)
        struct Line: Encodable {
            var name: String
            var markings: [RoadMarking]
        }
        let line = Line(name: file.deletingPathExtension().lastPathComponent, markings: r.markings)
        print(String(decoding: try encoder.encode(line), as: UTF8.self))
    }
}

/// A BGRA pixel buffer with the image's pixels.
func pixelBuffer(_ url: URL) -> CVPixelBuffer? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    var pb: CVPixelBuffer?
    let attrs = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true]
    CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
    guard let pb else { return nil }
    CVPixelBufferLockBaseAddress(pb, [])
    defer { CVPixelBufferUnlockBaseAddress(pb, []) }
    guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: image.width, height: image.height,
                              bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                  | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return pb
}
