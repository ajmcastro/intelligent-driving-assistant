import Foundation

// Every sample has `t`: host time in seconds (see `HostClock`).
// Field names are flat and short so the JSON Lines files load directly into pandas.
// They are written in snake_case (see `JSONLines`).

/// Pinhole camera intrinsics, in pixels, for an image of `width` × `height`.
public struct CameraIntrinsics: Codable, Sendable, Equatable {
    public var fx: Double
    public var fy: Double
    public var cx: Double
    public var cy: Double
    public var width: Int
    public var height: Int

    public init(fx: Double, fy: Double, cx: Double, cy: Double, width: Int, height: Int) {
        self.fx = fx
        self.fy = fy
        self.cx = cx
        self.cy = cy
        self.width = width
        self.height = height
    }

    /// Estimate from a horizontal field of view when the camera does not deliver intrinsics.
    public static func fromHorizontalFOV(degrees: Double, width: Int, height: Int) -> CameraIntrinsics {
        let f = Double(width) / 2 / tan(degrees * .pi / 360)
        return CameraIntrinsics(fx: f, fy: f, cx: Double(width) / 2, cy: Double(height) / 2,
                                width: width, height: height)
    }

    /// Intrinsics for the same camera at a different resolution (same aspect ratio assumed).
    public func scaled(toWidth newWidth: Int, height newHeight: Int) -> CameraIntrinsics {
        let sx = Double(newWidth) / Double(width)
        let sy = Double(newHeight) / Double(height)
        return CameraIntrinsics(fx: fx * sx, fy: fy * sy, cx: cx * sx, cy: cy * sy,
                                width: newWidth, height: newHeight)
    }
}

/// One video frame (`frames.jsonl`).
public struct FrameRecord: Codable, Sendable, Equatable {
    /// Frame index in `video.mov`, from 0.
    public var i: Int
    /// Host time of the frame (capture time).
    public var t: Double
    /// Exposure duration in seconds, if known.
    public var exposureS: Double?
    public var iso: Double?
    /// Lens position, 0 (near) to 1 (far); nil in older recordings.
    public var lens: Double?
    /// Only present when the intrinsics changed since the previous frame (e.g. refocus).
    public var intrinsics: CameraIntrinsics?

    public init(i: Int, t: Double, exposureS: Double? = nil, iso: Double? = nil, lens: Double? = nil,
                intrinsics: CameraIntrinsics? = nil) {
        self.lens = lens
        self.i = i
        self.t = t
        self.exposureS = exposureS
        self.iso = iso
        self.intrinsics = intrinsics
    }
}

/// GPS fix (`location.jsonl`). Negative accuracy/speed/course means "invalid", as in Core Location.
public struct LocationSample: Codable, Sendable, Equatable {
    public var t: Double
    /// Unix time of the fix as reported by Core Location.
    public var wall: Double
    public var lat: Double
    public var lon: Double
    public var alt: Double
    public var hAcc: Double
    public var vAcc: Double
    /// m/s
    public var speed: Double
    public var speedAcc: Double
    /// Degrees clockwise from true north.
    public var course: Double
    public var courseAcc: Double

    public init(t: Double, wall: Double, lat: Double, lon: Double, alt: Double, hAcc: Double,
                vAcc: Double, speed: Double, speedAcc: Double, course: Double, courseAcc: Double) {
        self.t = t
        self.wall = wall
        self.lat = lat
        self.lon = lon
        self.alt = alt
        self.hAcc = hAcc
        self.vAcc = vAcc
        self.speed = speed
        self.speedAcc = speedAcc
        self.course = course
        self.courseAcc = courseAcc
    }

    public var speedKmh: Double? { speed >= 0 ? speed * 3.6 : nil }
}

/// Device motion at ~100 Hz (`motion.jsonl`). Device coordinates (see Apple's Core Motion docs):
/// +x right edge, +y top edge, +z out of the screen, in portrait.
public struct MotionSample: Codable, Sendable, Equatable {
    public var t: Double
    /// Attitude quaternion.
    public var qx: Double, qy: Double, qz: Double, qw: Double
    /// Gravity in g.
    public var gx: Double, gy: Double, gz: Double
    /// User acceleration (gravity removed) in g.
    public var ax: Double, ay: Double, az: Double
    /// Rotation rate in rad/s.
    public var rx: Double, ry: Double, rz: Double

    public init(t: Double, qx: Double, qy: Double, qz: Double, qw: Double,
                gx: Double, gy: Double, gz: Double,
                ax: Double, ay: Double, az: Double,
                rx: Double, ry: Double, rz: Double) {
        self.t = t
        self.qx = qx; self.qy = qy; self.qz = qz; self.qw = qw
        self.gx = gx; self.gy = gy; self.gz = gz
        self.ax = ax; self.ay = ay; self.az = az
        self.rx = rx; self.ry = ry; self.rz = rz
    }

    public var gravity: Vector3 { Vector3(gx, gy, gz) }
    public var rotationRate: Vector3 { Vector3(rx, ry, rz) }
}

/// Compass heading (`heading.jsonl`).
public struct HeadingSample: Codable, Sendable, Equatable {
    public var t: Double
    public var magnetic: Double
    /// Negative when invalid.
    public var trueHeading: Double
    public var accuracy: Double

    public init(t: Double, magnetic: Double, trueHeading: Double, accuracy: Double) {
        self.t = t
        self.magnetic = magnetic
        self.trueHeading = trueHeading
        self.accuracy = accuracy
    }
}

/// Thermal state, mirroring `ProcessInfo.ThermalState`.
public enum ThermalLevel: String, Codable, Sendable, CaseIterable, Comparable {
    case nominal, fair, serious, critical

    private var rank: Int {
        switch self {
        case .nominal: 0
        case .fair: 1
        case .serious: 2
        case .critical: 3
        }
    }

    public static func < (lhs: ThermalLevel, rhs: ThermalLevel) -> Bool { lhs.rank < rhs.rank }
}

/// Device health at 1 Hz (`device.jsonl`).
public struct DeviceSample: Codable, Sendable, Equatable {
    public var t: Double
    public var thermal: ThermalLevel
    /// 0...1, or -1 when unknown.
    public var battery: Double
    public var charging: Bool
    /// Frames delivered by the camera in the last second.
    public var fps: Double
    /// Total frames written so far.
    public var framesWritten: Int
    /// Total frames dropped by the camera so far.
    public var framesDropped: Int
    /// Free disk space in bytes.
    public var freeBytes: Int64

    public init(t: Double, thermal: ThermalLevel, battery: Double, charging: Bool, fps: Double,
                framesWritten: Int, framesDropped: Int, freeBytes: Int64) {
        self.t = t
        self.thermal = thermal
        self.battery = battery
        self.charging = charging
        self.fps = fps
        self.framesWritten = framesWritten
        self.framesDropped = framesDropped
        self.freeBytes = freeBytes
    }
}

/// Small 3-vector used for geometry.
public struct Vector3: Sendable, Equatable {
    public var x: Double, y: Double, z: Double
    public init(_ x: Double, _ y: Double, _ z: Double) {
        self.x = x; self.y = y; self.z = z
    }

    public var length: Double { (x * x + y * y + z * z).squareRoot() }
    public var normalized: Vector3 {
        let l = length
        return l > 0 ? Vector3(x / l, y / l, z / l) : self
    }
}
