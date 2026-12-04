import Foundation

/// Contents of `meta.json`, describing one recorded drive.
public struct SessionMeta: Codable, Sendable, Equatable {
    /// Bumped when the on-disk format changes in a way readers must know about.
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    public var sessionId: String
    /// ISO-8601 start time.
    public var created: Date
    /// Seconds between first and last frame; filled when the session is finished.
    public var duration: Double?
    public var appVersion: String
    public var deviceModel: String
    public var osVersion: String
    public var car: CarProfile?
    public var camera: CameraInfo?
    public var clock: ClockReference
    /// Files present in the session folder, e.g. ["video.mov", "frames.jsonl", ...].
    public var streams: [String]
    public var anonymization: AnonymizationInfo
    /// True for sessions generated synthetically (demo / tests).
    public var synthetic: Bool
    public var notes: String?

    public init(formatVersion: Int = SessionMeta.currentFormatVersion, sessionId: String,
                created: Date, duration: Double? = nil, appVersion: String, deviceModel: String,
                osVersion: String, car: CarProfile? = nil, camera: CameraInfo? = nil,
                clock: ClockReference, streams: [String] = [],
                anonymization: AnonymizationInfo = .raw, synthetic: Bool = false,
                notes: String? = nil) {
        self.formatVersion = formatVersion
        self.sessionId = sessionId
        self.created = created
        self.duration = duration
        self.appVersion = appVersion
        self.deviceModel = deviceModel
        self.osVersion = osVersion
        self.car = car
        self.camera = camera
        self.clock = clock
        self.streams = streams
        self.anonymization = anonymization
        self.synthetic = synthetic
        self.notes = notes
    }
}

/// How the video was captured.
public struct CameraInfo: Codable, Sendable, Equatable {
    /// e.g. "builtInWideAngleCamera"
    public var deviceType: String
    public var width: Int
    public var height: Int
    public var fps: Double
    public var codec: String
    public var stabilization: String
    /// Horizontal field of view in degrees, as reported by the camera format.
    public var fieldOfView: Double?
    /// Intrinsics of the first frame (later changes are in `frames.jsonl`).
    public var intrinsics: CameraIntrinsics?
    /// Orientation of the buffers relative to the scene, e.g. "landscapeSensor" (unrotated).
    public var bufferOrientation: String

    public init(deviceType: String, width: Int, height: Int, fps: Double, codec: String,
                stabilization: String, fieldOfView: Double? = nil,
                intrinsics: CameraIntrinsics? = nil, bufferOrientation: String = "landscapeSensor") {
        self.deviceType = deviceType
        self.width = width
        self.height = height
        self.fps = fps
        self.codec = codec
        self.stabilization = stabilization
        self.fieldOfView = fieldOfView
        self.intrinsics = intrinsics
        self.bufferOrientation = bufferOrientation
    }
}

/// Privacy state of the session's video. Only `anonymized` sessions may be used for datasets.
public struct AnonymizationInfo: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable {
        /// Straight from the camera: faces and plates visible. Must not leave the owner's devices.
        case raw
        /// Faces and number plates blurred by `ida-anonymize`.
        case anonymized
        /// Synthetic content, nothing to blur.
        case notApplicable = "not_applicable"
    }

    public var status: Status
    public var date: Date?
    public var faceDetector: String?
    /// `nil` when no plate model was available (then plates were NOT blurred).
    public var plateDetector: String?
    public var framesProcessed: Int?
    public var regionsBlurred: Int?
    public var toolVersion: String?

    public init(status: Status, date: Date? = nil, faceDetector: String? = nil,
                plateDetector: String? = nil, framesProcessed: Int? = nil,
                regionsBlurred: Int? = nil, toolVersion: String? = nil) {
        self.status = status
        self.date = date
        self.faceDetector = faceDetector
        self.plateDetector = plateDetector
        self.framesProcessed = framesProcessed
        self.regionsBlurred = regionsBlurred
        self.toolVersion = toolVersion
    }

    public static let raw = AnonymizationInfo(status: .raw)
}

extension SessionMeta {
    /// JSON encoder used for `meta.json` (snake_case keys, ISO-8601 dates, pretty printed).
    public static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    public static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public func write(to folder: URL) throws {
        let data = try Self.makeEncoder().encode(self)
        try data.write(to: folder.appending(path: SessionLayout.meta), options: .atomic)
    }

    public static func read(from folder: URL) throws -> SessionMeta {
        let data = try Data(contentsOf: folder.appending(path: SessionLayout.meta))
        return try makeDecoder().decode(SessionMeta.self, from: data)
    }
}
