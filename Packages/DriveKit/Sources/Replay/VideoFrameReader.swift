@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

/// A decoded video frame.
public struct VideoFrame: @unchecked Sendable {
    /// Index in the file, from 0.
    public let index: Int
    /// Presentation time inside the file (seconds from the start of the video).
    public let videoTime: Double
    public let pixelBuffer: CVPixelBuffer
}

/// Decodes a video file frame by frame, in order.
///
/// Not thread-safe: use from one task. `@unchecked Sendable` so it can be moved into a task.
public final class VideoFrameReader: @unchecked Sendable {
    public enum ReaderError: Error {
        case noVideoTrack
        case cannotStart(String)
    }

    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private var index = 0
    private var startTime: CMTime?

    public let width: Int
    public let height: Int
    public let nominalFrameRate: Double
    public let duration: Double

    /// - Parameter pixelFormat: decoded format; BGRA is easiest for Core Image and Core Graphics.
    public init(url: URL, pixelFormat: OSType = kCVPixelFormatType_32BGRA) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ReaderError.noVideoTrack
        }
        let (size, fps, timeRange) = try await track.load(.naturalSize, .nominalFrameRate, .timeRange)
        width = Int(size.width)
        height = Int(size.height)
        nominalFrameRate = Double(fps)
        duration = timeRange.duration.seconds
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else {
            throw ReaderError.cannotStart(reader.error?.localizedDescription ?? "unknown")
        }
    }

    /// Next frame, or nil at the end of the file.
    public func next() throws -> VideoFrame? {
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            if startTime == nil { startTime = pts }
            let frame = VideoFrame(index: index, videoTime: (pts - (startTime ?? pts)).seconds,
                                   pixelBuffer: buffer)
            index += 1
            return frame
        }
        if reader.status == .failed {
            throw ReaderError.cannotStart(reader.error?.localizedDescription ?? "read failed")
        }
        return nil
    }

    public func cancel() { reader.cancelReading() }
}
