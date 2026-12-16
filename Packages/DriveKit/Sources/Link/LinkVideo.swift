import CoreMedia
import CoreVideo
import Foundation
import os
import VideoToolbox

/// One compressed camera frame on the link.
///
/// `data` holds the frame's NAL units as VideoToolbox writes them (each prefixed by a 4-byte length).
/// A keyframe can be decoded alone and carries the codec's parameter sets (VPS/SPS/PPS for HEVC,
/// SPS/PPS for H.264); the frames after it depend on it, so a display starts at a keyframe and
/// after any gap waits for the next one.
public struct LinkVideoFrame: Sendable, Equatable {
    public enum Codec: UInt8, Sendable { case hevc = 1, h264 = 2 }

    /// Camera frame's host time on the phone (s).
    public var t: Double
    /// Counts every frame the encoder produced, so a receiver can spot a gap.
    public var seq: UInt32
    public var codec: Codec
    public var keyframe: Bool
    public var width: Int
    public var height: Int
    public var parameterSets: [Data]
    public var data: Data

    public init(t: Double, seq: UInt32, codec: Codec, keyframe: Bool, width: Int, height: Int,
                parameterSets: [Data], data: Data) {
        self.t = t
        self.seq = seq
        self.codec = codec
        self.keyframe = keyframe
        self.width = width
        self.height = height
        self.parameterSets = parameterSets
        self.data = data
    }

    // Binary layout: t (8) · seq (4) · codec (1) · flags (1) · width (2) · height (2) ·
    // set count (1) · [length (2) · bytes] per set · frame data.
    func encoded() -> Data {
        var d = Data(capacity: 19 + parameterSets.reduce(0) { $0 + 2 + $1.count } + data.count)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
        put(t.bitPattern)
        put(seq)
        put(codec.rawValue)
        put(UInt8(keyframe ? 1 : 0))
        put(UInt16(width))
        put(UInt16(height))
        put(UInt8(parameterSets.count))
        for p in parameterSets {
            put(UInt16(p.count))
            d.append(p)
        }
        d.append(data)
        return d
    }

    init(decoding d: Data) throws {
        var i = d.startIndex
        func take(_ n: Int) throws -> Data {
            guard d.endIndex - i >= n else { throw LinkFraming.Failure.badPayload("video frame too short") }
            defer { i += n }
            return d.subdata(in: i..<(i + n))
        }
        func get<T: FixedWidthInteger>(_: T.Type) throws -> T {
            try take(MemoryLayout<T>.size).reduce(T(0)) { $0 << 8 | T($1) }
        }
        t = Double(bitPattern: try get(UInt64.self))
        seq = try get(UInt32.self)
        guard let c = Codec(rawValue: try get(UInt8.self)) else { throw LinkFraming.Failure.badPayload("codec") }
        codec = c
        keyframe = try get(UInt8.self) & 1 == 1
        width = Int(try get(UInt16.self))
        height = Int(try get(UInt16.self))
        let n = Int(try get(UInt8.self))
        var sets: [Data] = []
        for _ in 0..<n { sets.append(try take(Int(try get(UInt16.self)))) }
        parameterSets = sets
        data = d.subdata(in: i..<d.endIndex)
    }
}

/// Compresses camera frames for the iPad with the hardware encoder: HEVC (H.264 where HEVC isn't
/// available), 1280×720 by default, real-time, no B-frames (they would add a frame of delay), a
/// keyframe every second. The encoder scales the 1080p camera buffer itself.
///
/// Frames are handed in from the camera queue; the encoded result comes back on a VideoToolbox
/// thread through `output`. If the encoder falls behind, new frames are dropped, never queued.
public final class LinkVideoEncoder: @unchecked Sendable {
    public let width: Int
    public let height: Int
    public private(set) var codec: LinkVideoFrame.Codec = .hevc

    private let output: @Sendable (LinkVideoFrame) -> Void
    private var session: VTCompressionSession?
    private struct Counters { var inFlight = 0; var seq: UInt32 = 0 }
    private let counters = OSAllocatedUnfairLock(initialState: Counters())
    /// Frames allowed inside the encoder at once.
    static let maxInFlight = 2

    public init(width: Int = 1280, height: Int = 720, fps: Int = 30, bitrate: Int = 2_500_000,
                output: @escaping @Sendable (LinkVideoFrame) -> Void) throws {
        self.width = width
        self.height = height
        self.output = output
        var made: VTCompressionSession?
        for (codec, type) in [(LinkVideoFrame.Codec.hevc, kCMVideoCodecType_HEVC), (.h264, kCMVideoCodecType_H264)] {
            // Low-latency rate control where the encoder offers it; plain real-time otherwise.
            for lowLatency in [true, false] {
                let spec: CFDictionary? = lowLatency
                    ? [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary : nil
                if VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
                                              codecType: type, encoderSpecification: spec,
                                              imageBufferAttributes: nil, compressedDataAllocator: nil,
                                              outputCallback: nil, refcon: nil, compressionSessionOut: &made) == noErr,
                   made != nil {
                    self.codec = codec
                    break
                }
            }
            if made != nil { break }
        }
        guard let s = made else { throw EncoderError.unavailable }
        session = s
        func set(_ key: CFString, _ value: CFTypeRef) { VTSessionSetProperty(s, key: key, value: value) }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        set(kVTCompressionPropertyKey_ProfileLevel,
            codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
        set(kVTCompressionPropertyKey_AverageBitRate, bitrate as CFNumber)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, fps as CFNumber)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, fps as CFNumber)
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 1.0 as CFNumber)
        VTCompressionSessionPrepareToEncodeFrames(s)
    }

    public enum EncoderError: Error { case unavailable }

    deinit { invalidate() }

    public func invalidate() {
        if let s = session {
            VTCompressionSessionInvalidate(s)
            session = nil
        }
    }

    /// Encodes one frame. Returns false if it was dropped because the encoder is busy.
    @discardableResult
    public func encode(_ pixelBuffer: CVPixelBuffer, t: Double, forceKeyframe: Bool = false) -> Bool {
        guard let session else { return false }
        let admitted = counters.withLock { c -> Bool in
            guard c.inFlight < Self.maxInFlight else { return false }
            c.inFlight += 1
            return true
        }
        guard admitted else { return false }
        let props: CFDictionary? = forceKeyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let pts = CMTime(seconds: t, preferredTimescale: 90_000)
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: pixelBuffer, presentationTimeStamp: pts,
                                                     duration: .invalid, frameProperties: props,
                                                     infoFlagsOut: nil) { [weak self] status, _, sample in
            guard let self else { return }
            self.counters.withLock { $0.inFlight -= 1 }
            guard status == noErr, let sample, let frame = self.frame(from: sample, t: t) else { return }
            self.output(frame)
        }
        if status != noErr { counters.withLock { $0.inFlight -= 1 } }
        return status == noErr
    }

    /// Waits until every handed-in frame has come out (tests, shutdown).
    public func flush() {
        if let session { VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) }
    }

    private func frame(from sample: CMSampleBuffer, t: Double) -> LinkVideoFrame? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        var length = 0
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                          dataPointerOut: &pointer) == noErr, let pointer else { return nil }
        let data = Data(bytes: pointer, count: length)
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let keyframe = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        var sets: [Data] = []
        if keyframe, let format = CMSampleBufferGetFormatDescription(sample) {
            sets = Self.parameterSets(format, codec: codec)
        }
        let seq = counters.withLock { c -> UInt32 in
            c.seq &+= 1
            return c.seq
        }
        let dims = CMSampleBufferGetFormatDescription(sample).map(CMVideoFormatDescriptionGetDimensions)
        return LinkVideoFrame(t: t, seq: seq, codec: codec, keyframe: keyframe,
                              width: Int(dims?.width ?? Int32(width)), height: Int(dims?.height ?? Int32(height)),
                              parameterSets: sets, data: data)
    }

    static func parameterSets(_ format: CMFormatDescription, codec: LinkVideoFrame.Codec) -> [Data] {
        var count = 0
        let get: (Int, UnsafeMutablePointer<UnsafePointer<UInt8>?>?, UnsafeMutablePointer<Int>?,
                  UnsafeMutablePointer<Int>?) -> OSStatus = { i, p, size, n in
            codec == .hevc
                ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: p,
                                                                     parameterSetSizeOut: size, parameterSetCountOut: n,
                                                                     nalUnitHeaderLengthOut: nil)
                : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: p,
                                                                     parameterSetSizeOut: size, parameterSetCountOut: n,
                                                                     nalUnitHeaderLengthOut: nil)
        }
        guard get(0, nil, nil, &count) == noErr else { return [] }
        return (0..<count).compactMap { i in
            var p: UnsafePointer<UInt8>?
            var size = 0
            guard get(i, &p, &size, nil) == noErr, let p else { return nil }
            return Data(bytes: p, count: size)
        }
    }
}

/// Turns received frames back into `CMSampleBuffer`s that `AVSampleBufferDisplayLayer` (or a
/// decoder) can take. Starts at a keyframe and, after a missing frame, waits for the next one, so a
/// gap shows as a short freeze instead of a smeared picture.
public struct LinkVideoAssembler: @unchecked Sendable {
    private var format: CMVideoFormatDescription?
    private var lastSeq: UInt32?
    /// Frames skipped while waiting for a keyframe.
    public private(set) var skipped = 0

    public init() {}

    public mutating func reset() {
        format = nil
        lastSeq = nil
    }

    public mutating func sampleBuffer(for frame: LinkVideoFrame) -> CMSampleBuffer? {
        if let last = lastSeq, frame.seq != last &+ 1, !frame.keyframe { format = nil }  // gap
        lastSeq = frame.seq
        if frame.keyframe, !frame.parameterSets.isEmpty { format = Self.format(frame) ?? format }
        guard let format else {
            skipped += 1
            return nil
        }
        var block: CMBlockBuffer?
        let n = frame.data.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: n,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: n, flags: 0,
                                                 blockBufferOut: &block) == noErr, let block else { return nil }
        let copied = frame.data.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: n)
        }
        guard copied == noErr else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMTime(seconds: frame.t, preferredTimescale: 90_000),
                                        decodeTimeStamp: .invalid)
        var size = n
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                        sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size,
                                        sampleBufferOut: &sample) == noErr, let sample else { return nil }
        // Show on arrival: the display has no clock of its own to schedule against.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            if !frame.keyframe {
                CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                     Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
        }
        return sample
    }

    static func format(_ frame: LinkVideoFrame) -> CMVideoFormatDescription? {
        let sets = frame.parameterSets
        var format: CMVideoFormatDescription?
        let status: OSStatus = withPointers(sets) { pointers, sizes in
            frame.codec == .hevc
                ? CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: kCFAllocatorDefault,
                                                                      parameterSetCount: sets.count,
                                                                      parameterSetPointers: pointers,
                                                                      parameterSetSizes: sizes, nalUnitHeaderLength: 4,
                                                                      extensions: nil, formatDescriptionOut: &format)
                : CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault,
                                                                      parameterSetCount: sets.count,
                                                                      parameterSetPointers: pointers,
                                                                      parameterSetSizes: sizes, nalUnitHeaderLength: 4,
                                                                      formatDescriptionOut: &format)
        }
        return status == noErr ? format : nil
    }

    /// Calls `body` with C arrays of pointers to and sizes of each `Data`, valid during the call.
    private static func withPointers<R>(_ sets: [Data], _ body: (UnsafePointer<UnsafePointer<UInt8>>, UnsafePointer<Int>) -> R) -> R {
        let buffers = sets.map { d -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, d.count))
            d.copyBytes(to: p, count: d.count)
            return p
        }
        defer { buffers.forEach { $0.deallocate() } }
        let pointers = buffers.map { UnsafePointer($0) }
        let sizes = sets.map(\.count)
        return pointers.withUnsafeBufferPointer { p in sizes.withUnsafeBufferPointer { s in body(p.baseAddress!, s.baseAddress!) } }
    }
}
