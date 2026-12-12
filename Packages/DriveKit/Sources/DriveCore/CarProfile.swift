import Foundation

/// A car and how the phone is mounted in it. Stored per car; copied into each session's meta.
public struct CarProfile: Codable, Sendable, Equatable, Identifiable, Hashable {
    /// Short id used in folder names, e.g. "cx5".
    public var id: String
    public var name: String
    /// Camera height above the road in metres (measured with a tape).
    public var cameraHeight: Double
    /// Camera pitch in radians (positive = looking down), from calibration.
    public var pitch: Double
    /// Camera roll in radians, from calibration.
    public var roll: Double
    /// Approximate car dimensions for the 3D model (metres).
    public var length: Double
    public var width: Double
    public var height: Double
    /// Distance from the front bumper to the camera, along the car (metres).
    public var cameraBehindBumper: Double
    public var calibratedAt: Date?
    /// Where the phone points sideways (slope, see `MountEstimator.heading`) and how far it sits from
    /// the car's middle (m), as last measured from lane lines while driving. Gravity can't give
    /// these, and measuring them takes straight roads with lines: the next drive starts from here.
    public var mountHeading: Double?
    public var mountOffset: Double?

    public init(id: String, name: String, cameraHeight: Double, pitch: Double = 0, roll: Double = 0,
                length: Double, width: Double, height: Double, cameraBehindBumper: Double,
                calibratedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.cameraHeight = cameraHeight
        self.pitch = pitch
        self.roll = roll
        self.length = length
        self.width = width
        self.height = height
        self.cameraBehindBumper = cameraBehindBumper
        self.calibratedAt = calibratedAt
    }

    public var isCalibrated: Bool { calibratedAt != nil }

    // Starting values only: dimensions are approximate and camera heights are guesses until the
    // owner measures them in the calibration screen.
    public static let cx5 = CarProfile(id: "cx5", name: "Mazda CX-5 (2026)", cameraHeight: 1.35,
                                       length: 4.69, width: 1.86, height: 1.69, cameraBehindBumper: 1.9)
    public static let cx60 = CarProfile(id: "cx60", name: "Mazda CX-60 (2025)", cameraHeight: 1.38,
                                        length: 4.75, width: 1.89, height: 1.68, cameraBehindBumper: 2.0)
    public static let mx5 = CarProfile(id: "mx5", name: "Mazda MX-5 ND (2016)", cameraHeight: 1.05,
                                       length: 3.92, width: 1.73, height: 1.23, cameraBehindBumper: 1.9)

    public static let kodiaq = CarProfile(id: "kodiaq", name: "Škoda Kodiaq (2025)", cameraHeight: 1.38,
                                          length: 4.76, width: 1.86, height: 1.66, cameraBehindBumper: 2.0)

    /// Long-wheelbase 5-door (V20), body without the spare wheel; camera height is a first guess.
    public static let pajero = CarProfile(id: "pajero", name: "Mitsubishi Pajero (1998)", cameraHeight: 1.62,
                                          length: 4.60, width: 1.70, height: 1.85, cameraBehindBumper: 1.75)

    public static let defaults: [CarProfile] = [.cx5, .cx60, .mx5, .kodiaq, .pajero]
}

/// Loads and saves car profiles as a JSON file.
public struct CarProfileStore: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() -> [CarProfile] {
        guard let data = try? Data(contentsOf: url),
              let profiles = try? SessionMeta.makeDecoder().decode([CarProfile].self, from: data),
              !profiles.isEmpty
        else { return CarProfile.defaults }
        return Self.merged(profiles)
    }

    /// The saved profiles (with their calibration) plus any car added to the app since they were
    /// saved, in the order of `CarProfile.defaults`.
    static func merged(_ saved: [CarProfile]) -> [CarProfile] {
        let known = Set(saved.map(\.id))
        return saved + CarProfile.defaults.filter { !known.contains($0.id) }
    }

    public func save(_ profiles: [CarProfile]) throws {
        let data = try SessionMeta.makeEncoder().encode(profiles)
        try data.write(to: url, options: .atomic)
    }
}
