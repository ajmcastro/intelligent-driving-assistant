import DriveCore
import DriveUI
import Foundation

/// Bonjour service type the iPhone advertises and the iPad looks for. Also listed in the app's
/// Info.plist (`NSBonjourServices`), which iOS requires before it lets an app browse for it.
public let linkServiceType = "_ida-drive._tcp"

/// Bumped when a message changes in a way an older peer can't read.
public let linkProtocolVersion = 1

/// First message each side sends after connecting.
public struct LinkHello: Codable, Sendable, Equatable {
    public enum Role: String, Codable, Sendable { case camera, display }

    public var role: Role
    public var protocolVersion: Int
    /// Device name for the connection status, e.g. "iPhone".
    public var device: String
    /// Build stamp (`DeviceInfo.appVersion`), so a mismatch between the two apps is visible.
    public var appVersion: String

    public init(role: Role, device: String, appVersion: String, protocolVersion: Int = linkProtocolVersion) {
        self.role = role
        self.device = device
        self.appVersion = appVersion
        self.protocolVersion = protocolVersion
    }
}

/// Phone and drive status shown on the display's HUD.
public struct LinkStatus: Codable, Sendable, Equatable {
    public var carId: String
    public var carName: String
    public var recording: Bool
    /// The live camera pipeline is running (false while parked or replaying).
    public var live: Bool
    /// GPS speed (m/s) and course (degrees from north), when known.
    public var speed: Double?
    public var course: Double?
    public var latitude: Double?
    public var longitude: Double?
    public var thermal: ThermalLevel?
    public var battery: Double?
    public var charging: Bool?
    /// The camera's intrinsics (full-resolution pixels), so the display can draw the AR overlay
    /// on the video: the overlay only needs the scaling between the two sizes.
    public var intrinsics: CameraIntrinsics?
    /// Daylight by the camera's exposure: the display switches to day colours with the phone.
    public var daylight: Bool?

    public init(carId: String, carName: String, recording: Bool = false, live: Bool = false,
                speed: Double? = nil, course: Double? = nil, latitude: Double? = nil, longitude: Double? = nil,
                thermal: ThermalLevel? = nil, battery: Double? = nil, charging: Bool? = nil,
                intrinsics: CameraIntrinsics? = nil, daylight: Bool? = nil) {
        self.intrinsics = intrinsics
        self.daylight = daylight
        self.carId = carId
        self.carName = carName
        self.recording = recording
        self.live = live
        self.speed = speed
        self.course = course
        self.latitude = latitude
        self.longitude = longitude
        self.thermal = thermal
        self.battery = battery
        self.charging = charging
    }
}

/// One update of what the display draws: sent by the phone after each pipeline step (~20 a second).
public struct LinkState: Codable, Sendable, Equatable {
    /// Sender's host time of the camera frame this state comes from (s).
    public var t: Double
    public var seq: Int
    public var scene: RoadScene?
    public var alert: AlertPresentation?
    public var status: LinkStatus

    public init(t: Double, seq: Int, scene: RoadScene?, alert: AlertPresentation?, status: LinkStatus) {
        self.t = t
        self.seq = seq
        self.scene = scene
        self.alert = alert
        self.status = status
    }
}

/// Everything sent over the link.
public enum LinkMessage: Sendable, Equatable {
    case hello(LinkHello)
    case state(LinkState)
    /// Clock probe: `sent` is the sender's host time.
    case ping(sent: Double)
    /// Answer to a ping: the ping's time and the answerer's host time when it answered.
    case pong(sent: Double, answered: Double)
    /// A compressed camera frame (phone → display).
    case video(LinkVideoFrame)
}
