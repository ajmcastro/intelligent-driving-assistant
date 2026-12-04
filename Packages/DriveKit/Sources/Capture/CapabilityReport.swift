#if os(iOS)
@preconcurrency import AVFoundation
import CoreMotion
import DriveCore
import Foundation
import UIKit

/// What this iPhone's cameras and sensors can do. Written to `capabilities.json` on first launch so
/// model and format choices can be based on the real iPhone 18 Pro Max.
public struct CapabilityReport: Codable, Sendable {
    public struct Format: Codable, Sendable {
        public var width: Int
        public var height: Int
        public var minFPS: Double
        public var maxFPS: Double
        public var pixelFormat: String
        public var fieldOfView: Double
        public var isBinned: Bool
        public var supportsStabilizationOff: Bool
        public var hdr: Bool
    }

    public struct Camera: Codable, Sendable {
        public var deviceType: String
        public var name: String
        public var position: String
        public var minZoom: Double
        public var maxZoom: Double
        public var formats: [Format]
    }

    public var generated: Date
    public var deviceModel: String
    public var systemVersion: String
    public var cameras: [Camera]
    public var hasLiDAR: Bool
    public var multiCamSupported: Bool
    public var deviceMotionAvailable: Bool
    public var magnetometerAvailable: Bool

    @MainActor
    public static func make() -> CapabilityReport {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera,
            .builtInDualCamera, .builtInDualWideCamera, .builtInTripleCamera, .builtInLiDARDepthCamera,
        ]
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video,
                                                         position: .unspecified)
        let cameras = discovery.devices.map { device in
            Camera(
                deviceType: device.deviceType.rawValue,
                name: device.localizedName,
                position: device.position == .back ? "back" : device.position == .front ? "front" : "other",
                minZoom: Double(device.minAvailableVideoZoomFactor),
                maxZoom: Double(device.maxAvailableVideoZoomFactor),
                formats: device.formats.map { f in
                    let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
                    let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
                    return Format(
                        width: Int(d.width), height: Int(d.height),
                        minFPS: f.videoSupportedFrameRateRanges.map(\.minFrameRate).min() ?? 0,
                        maxFPS: f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0,
                        pixelFormat: fourCC(sub),
                        fieldOfView: Double(f.videoFieldOfView),
                        isBinned: f.isVideoBinned,
                        supportsStabilizationOff: f.isVideoStabilizationModeSupported(.off),
                        hdr: f.isVideoHDRSupported)
                })
        }
        let motion = CMMotionManager()
        return CapabilityReport(
            generated: Date(),
            deviceModel: DeviceInfo.modelIdentifier,
            systemVersion: UIDevice.current.systemVersion,
            cameras: cameras,
            hasLiDAR: discovery.devices.contains { $0.deviceType == .builtInLiDARDepthCamera },
            multiCamSupported: AVCaptureMultiCamSession.isMultiCamSupported,
            deviceMotionAvailable: motion.isDeviceMotionAvailable,
            magnetometerAvailable: motion.isMagnetometerAvailable)
    }

    public func write(to url: URL) throws {
        try SessionMeta.makeEncoder().encode(self).write(to: url, options: .atomic)
    }

    private static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        return String(bytes: bytes, encoding: .ascii) ?? "\(code)"
    }
}
#endif
