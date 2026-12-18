@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import DriveCore

/// Settings for the recorded video.
public struct VideoSettings: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var codec: AVVideoCodecType
    /// Average bit rate in bits per second.
    public var bitRate: Int
    public var expectsRealTime: Bool
    /// The file's index is saved this often (s), so after a crash only the last few seconds are lost.
    /// Without it, a `.mov` that was never finished can't be opened at all.
    public var fragmentInterval = 5.0

    public init(width: Int, height: Int, codec: AVVideoCodecType = .hevc, bitRate: Int = 10_000_000,
                expectsRealTime: Bool = true) {
        self.width = width
        self.height = height
        self.codec = codec
        self.bitRate = bitRate
        self.expectsRealTime = expectsRealTime
    }

    public static let hd1080 = VideoSettings(width: 1920, height: 1080)
}

/// Writes pixel buffers to a `.mov` file with `AVAssetWriter`.
///
/// Thread confinement: call `prepare`, `append` and `finish` from one serial queue (`SessionRecorder`'s
/// video queue for live recording). The class is marked `@unchecked Sendable` because of that external guarantee.
public final class VideoFileWriter: @unchecked Sendable {
    public enum WriterError: Error {
        case cannotAddInput
        case writerFailed(String)
    }

    public let url: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let expectsRealTime: Bool
    private var opened = false
    private var started = false
    private var lastPTS: CMTime = .invalid

    /// Frames successfully appended.
    public private(set) var framesWritten = 0
    /// Frames rejected because the encoder was busy.
    public private(set) var framesSkipped = 0

    public init(url: URL, settings: VideoSettings) throws {
        self.url = url
        expectsRealTime = settings.expectsRealTime
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: settings.fragmentInterval, preferredTimescale: 600)
        let output: [String: Any] = [
            AVVideoCodecKey: settings.codec,
            AVVideoWidthKey: settings.width,
            AVVideoHeightKey: settings.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: settings.bitRate,
                AVVideoExpectedSourceFrameRateKey: 30,
            ],
        ]
        input = AVAssetWriterInput(mediaType: .video, outputSettings: output)
        input.expectsMediaDataInRealTime = settings.expectsRealTime
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(input) else { throw WriterError.cannotAddInput }
        writer.add(input)
    }

    /// Opens the file and starts the encoder, which can take seconds the first time. Optional: the first
    /// `append` does it otherwise.
    public func prepare() throws {
        guard !opened else { return }
        guard writer.startWriting() else {
            throw WriterError.writerFailed(writer.error?.localizedDescription ?? "startWriting failed")
        }
        opened = true
    }

    /// Appends one frame. Returns false if the frame was skipped (encoder busy or out of order).
    @discardableResult
    public func append(_ pixelBuffer: CVPixelBuffer, presentationTime pts: CMTime) throws -> Bool {
        if !started {
            try prepare()
            writer.startSession(atSourceTime: pts)
            started = true
        }
        if writer.status == .failed {
            throw WriterError.writerFailed(writer.error?.localizedDescription ?? "unknown")
        }
        if lastPTS.isValid, pts <= lastPTS {
            framesSkipped += 1
            return false
        }
        if !expectsRealTime {
            // Offline writing (demo sessions, anonymizer): wait for the encoder instead of dropping.
            while !input.isReadyForMoreMediaData, writer.status == .writing {
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
        guard input.isReadyForMoreMediaData else {
            framesSkipped += 1
            return false
        }
        guard adaptor.append(pixelBuffer, withPresentationTime: pts) else {
            throw WriterError.writerFailed(writer.error?.localizedDescription ?? "append failed")
        }
        lastPTS = pts
        framesWritten += 1
        return true
    }

    /// Finishes the file. Safe to call when nothing was written (the empty file is removed).
    public func finish() async throws {
        guard started else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            return
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status == .failed {
            throw WriterError.writerFailed(writer.error?.localizedDescription ?? "finish failed")
        }
    }
}
