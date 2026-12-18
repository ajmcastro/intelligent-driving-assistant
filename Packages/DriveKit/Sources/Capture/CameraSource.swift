#if os(iOS)
@preconcurrency import AVFoundation
import CoreMedia
import DriveCore
import ImageIO
import os
import simd

/// One frame from the camera, delivered on the camera queue.
public struct CameraFrame: @unchecked Sendable {
    public let sampleBuffer: CMSampleBuffer
    public let pixelBuffer: CVPixelBuffer
    public let presentationTime: CMTime
    /// Capture time in host seconds (see `HostClock`).
    public let hostTime: Double
    public let exposure: Double?
    public let iso: Double?
    /// Lens position, 0 (near) to 1 (far).
    public let lens: Double?
    public let intrinsics: CameraIntrinsics?
}

/// Configuration for the driving camera.
public struct CameraConfiguration: Sendable {
    public var width: Int = 1920
    public var height: Int = 1080
    public var fps: Double = 30
    public init() {}
}

/// Back wide camera configured for recording road geometry:
/// 1080p at 30 fps, video stabilisation off (it warps geometry), focus locked far (`FarFocus`), intrinsics on.
public final class CameraSource: NSObject, @unchecked Sendable {
    public enum CameraError: Error, LocalizedError {
        case noCamera
        case noMatchingFormat
        case cannotAddInputOrOutput
        case notAuthorized

        public var errorDescription: String? {
            switch self {
            case .noCamera: "No back camera found."
            case .noMatchingFormat: "The camera has no 1080p / 30 fps format."
            case .cannotAddInputOrOutput: "The camera session could not be configured."
            case .notAuthorized: "Camera access was not allowed. Enable it in Settings → Privacy."
            }
        }
    }

    public let session = AVCaptureSession()
    /// Serial queue on which frames are delivered.
    public let queue = DispatchQueue(label: "ida.camera", qos: .userInteractive)
    private let output = AVCaptureVideoDataOutput()
    private var device: AVCaptureDevice?

    /// Called on `queue` for every frame.
    public var onFrame: (@Sendable (CameraFrame) -> Void)?

    /// Behind a lock rather than on `queue`, so the screen can read them without waiting for the camera.
    private struct Stats { var fps = 0.0; var delivered = 0; var dropped = 0; var lastFrame = 0.0 }
    private let statistics = OSAllocatedUnfairLock(initialState: Stats())
    // Touched only on `queue`.
    private var windowStart = 0.0
    private var windowCount = 0
    /// The running focus sweep, if any; touched only on `queue`.
    private var focus: FarFocus?

    public private(set) var cameraInfo: CameraInfo?

    public override init() { super.init() }

    public static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .video)
        default: false
        }
    }

    /// Configures the session. Call once, off the main thread.
    public func configure(_ config: CameraConfiguration = CameraConfiguration()) throws {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            throw CameraError.notAuthorized
        }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw CameraError.noCamera
        }
        self.device = device

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .inputPriority

        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw CameraError.cannotAddInputOrOutput }
        session.addInput(input)

        guard let format = Self.bestFormat(for: device, config: config) else {
            throw CameraError.noMatchingFormat
        }
        try device.lockForConfiguration()
        device.activeFormat = format
        let duration = CMTime(value: 1, timescale: CMTimeScale(config.fps))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.isAutoFocusRangeRestrictionSupported { device.autoFocusRangeRestriction = .far }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        device.unlockForConfiguration()

        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { throw CameraError.cannotAddInputOrOutput }
        session.addOutput(output)

        var stabilization = "unsupported"
        if let connection = output.connection(with: .video) {
            if connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = .off
                stabilization = "off"
            }
            // Keep the sensor's native landscape orientation (no rotation, no mirroring).
            if connection.isVideoRotationAngleSupported(0) { connection.videoRotationAngle = 0 }
            if connection.isCameraIntrinsicMatrixDeliverySupported {
                connection.isCameraIntrinsicMatrixDeliveryEnabled = true
            }
        }

        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        cameraInfo = CameraInfo(
            deviceType: device.deviceType.rawValue, width: Int(dims.width), height: Int(dims.height),
            fps: config.fps, codec: "hevc", stabilization: stabilization,
            fieldOfView: Double(format.videoFieldOfView), intrinsics: nil)
    }

    /// Picks a format with the requested size and frame rate, preferring full-range 4:2:0.
    static func bestFormat(for device: AVCaptureDevice, config: CameraConfiguration) -> AVCaptureDevice.Format? {
        let candidates = device.formats.filter { format in
            let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let fpsOK = format.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= config.fps && config.fps <= $0.maxFrameRate
            }
            return Int(d.width) == config.width && Int(d.height) == config.height && fpsOK
        }
        let fullRange = candidates.filter {
            CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        }
        // Prefer formats that are not binned (sharper) when the system reports it.
        return (fullRange.isEmpty ? candidates : fullRange).first
    }

    public func start() {
        queue.async { [session] in if !session.isRunning { session.startRunning() } }
    }

    public func stop() {
        queue.async { [session] in if session.isRunning { session.stopRunning() } }
    }

    /// Finds and locks the sharpest far focus (about 2 s). Autofocus stays on if the lens can't be
    /// set by hand.
    public func focusFar() {
        queue.async { [weak self] in
            guard let self, self.device?.isLockingFocusWithCustomLensPositionSupported == true else { return }
            self.focus = FarFocus()
        }
    }

    private func stepFocus(_ pixelBuffer: CVPixelBuffer) {
        guard focus != nil, let device else { return }
        let position: Double
        switch focus!.next(sharpness: FarFocus.sharpness(pixelBuffer) ?? 0) {
        case .wait: return
        case .move(let p): position = p
        case .done(let p):
            position = p
            focus = nil
        }
        // iOS lets one client at a time change the camera, hence the lock.
        guard (try? device.lockForConfiguration()) != nil else {
            focus = nil
            return
        }
        device.setFocusModeLocked(lensPosition: Float(position))
        device.unlockForConfiguration()
    }

    /// Statistics snapshot; never waits for the camera. The rate is 0 when no frame came for 1.5 s.
    public func stats() -> (fps: Double, delivered: Int, dropped: Int) {
        let s = statistics.withLock { $0 }
        return (HostClock.now() - s.lastFrame > 1.5 ? 0 : s.fps, s.delivered, s.dropped)
    }

    fileprivate func handle(_ sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        // Express the timestamp on the host clock, so it matches motion and HostClock.now().
        if let clock = session.synchronizationClock {
            pts = CMSyncConvertTime(pts, from: clock, to: CMClockGetHostTimeClock())
        }
        let host = pts.seconds
        windowCount += 1
        var fps: Double?
        if host - windowStart >= 1 {
            fps = Double(windowCount) / (host - windowStart)
            windowStart = host
            windowCount = 0
        }
        statistics.withLock { [fps] s in
            s.delivered += 1
            s.lastFrame = host
            if let fps { s.fps = fps }
        }
        let (exposure, iso) = Self.exif(sampleBuffer)
        let intrinsics = Self.intrinsics(sampleBuffer, pixelBuffer: pixelBuffer)
        stepFocus(pixelBuffer)
        onFrame?(CameraFrame(sampleBuffer: sampleBuffer, pixelBuffer: pixelBuffer, presentationTime: pts,
                             hostTime: host, exposure: exposure, iso: iso,
                             lens: (device?.lensPosition).map(Double.init), intrinsics: intrinsics))
    }

    fileprivate func handleDrop() { statistics.withLock { $0.dropped += 1 } }

    private static func exif(_ sampleBuffer: CMSampleBuffer) -> (Double?, Double?) {
        guard let attachments = CMCopyDictionaryOfAttachments(allocator: nil, target: sampleBuffer,
                                                              attachmentMode: kCMAttachmentMode_ShouldPropagate)
                as? [String: Any],
              let exif = attachments[kCGImagePropertyExifDictionary as String] as? [String: Any]
        else { return (nil, nil) }
        let exposure = exif[kCGImagePropertyExifExposureTime as String] as? Double
        let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Double])?.first
        return (exposure, iso)
    }

    private static func intrinsics(_ sampleBuffer: CMSampleBuffer, pixelBuffer: CVPixelBuffer) -> CameraIntrinsics? {
        guard let data = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix,
                                         attachmentModeOut: nil) as? Data,
              data.count >= MemoryLayout<matrix_float3x3>.size
        else { return nil }
        let m = data.withUnsafeBytes { $0.loadUnaligned(as: matrix_float3x3.self) }
        return CameraIntrinsics(fx: Double(m.columns.0.x), fy: Double(m.columns.1.y),
                                cx: Double(m.columns.2.x), cy: Double(m.columns.2.y),
                                width: CVPixelBufferGetWidth(pixelBuffer),
                                height: CVPixelBufferGetHeight(pixelBuffer))
    }
}

extension CameraSource: AVCaptureVideoDataOutputSampleBufferDelegate {
    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                              from connection: AVCaptureConnection) {
        handle(sampleBuffer)
    }

    public func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer,
                              from connection: AVCaptureConnection) {
        handleDrop()
    }
}
#endif
