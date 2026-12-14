import Foundation

/// Traffic sign types the app understands (M3). Raw values are the class keys of the sign
/// classifier (`ml/src/ida_ml/signs.py` `SIGN_CLASSES`): change both together.
/// Portuguese codes from the Regulamento de Sinalização do Trânsito.
public enum SignClass: String, Codable, Sendable, CaseIterable {
    case speedLimit20 = "speed_limit_20", speedLimit30 = "speed_limit_30", speedLimit40 = "speed_limit_40"
    case speedLimit50 = "speed_limit_50", speedLimit60 = "speed_limit_60", speedLimit70 = "speed_limit_70"
    case speedLimit80 = "speed_limit_80", speedLimit90 = "speed_limit_90", speedLimit100 = "speed_limit_100"
    case speedLimit120 = "speed_limit_120"
    /// C20a.
    case endSpeedLimit = "end_speed_limit"
    /// C20d: end of all local restrictions.
    case endAllRestrictions = "end_all_restrictions"
    case stop, yield
    case noEntry = "no_entry"
    case noOvertaking = "no_overtaking"
    case endNoOvertaking = "end_no_overtaking"
    case priorityRoad = "priority_road"
    case endPriorityRoad = "end_priority_road"
    case roundabout
    case pedestrianCrossing = "pedestrian_crossing"
    case children
    case trafficSignalsAhead = "traffic_signals_ahead"
    case roadWorks = "road_works"
    /// N1a / N2a: town name panel at the start and end of a built-up area (default limit 50 inside).
    case townEntry = "town_entry", townExit = "town_exit"
    /// H24 / H25: motorway (auto-estrada, 120) and its end.
    case motorway, endMotorway = "end_motorway"
    /// H26 / H27: road reserved for cars and motorcycles (100) and its end.
    case expressway, endExpressway = "end_expressway"
    case other

    /// km/h for speed-limit signs.
    public var speedLimit: Int? {
        guard rawValue.hasPrefix("speed_limit_") else { return nil }
        return Int(rawValue.dropFirst("speed_limit_".count))
    }

    /// Short pt-PT name, for tags and lists.
    public var text: String {
        if let v = speedLimit { return "Limite \(v)" }
        switch self {
        case .endSpeedLimit: return "Fim de limite"
        case .endAllRestrictions: return "Fim de proibições"
        case .stop: return "STOP"
        case .yield: return "Cedência de passagem"
        case .noEntry: return "Sentido proibido"
        case .noOvertaking: return "Proibido ultrapassar"
        case .endNoOvertaking: return "Fim de proibição de ultrapassar"
        case .priorityRoad: return "Via com prioridade"
        case .endPriorityRoad: return "Fim de prioridade"
        case .roundabout: return "Rotunda"
        case .pedestrianCrossing: return "Passadeira"
        case .children: return "Crianças"
        case .trafficSignalsAhead: return "Semáforos"
        case .roadWorks: return "Obras"
        case .townEntry: return "Localidade"
        case .townExit: return "Fim de localidade"
        case .motorway: return "Auto-estrada"
        case .endMotorway: return "Fim de auto-estrada"
        case .expressway: return "Via reservada"
        case .endExpressway: return "Fim de via reservada"
        default: return "Sinal"
        }
    }

    /// Signs worth showing in the HUD (the rest are read but not displayed).
    public var isShown: Bool { self != .other }

    /// Typical plate size (m) across, for distance from the box size. Portuguese signs are 60–90 cm
    /// on ordinary roads; 70 cm is the common middle.
    public var plateSize: Double {
        switch self {
        case .priorityRoad, .endPriorityRoad: 0.85  // a diamond's box is its diagonal
        case .yield, .roadWorks, .children, .trafficSignalsAhead: 0.9  // triangles
        case .townEntry, .townExit: 1.6  // wide panels: the box width is the panel's
        case .motorway, .endMotorway, .expressway, .endExpressway: 1.0
        default: 0.7
        }
    }
}

/// One detected and classified traffic sign. Box normalised, top-left origin (like `Detection`).
public struct SignDetection: Codable, Sendable, Equatable {
    /// Sign type (`c`).
    public var cls: SignClass
    /// Classifier confidence (`p`).
    public var p: Double
    /// Detector confidence (`pd`).
    public var pd: Double
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    enum CodingKeys: String, CodingKey { case cls = "c", p, pd, x, y, w, h }

    public init(cls: SignClass, p: Double, pd: Double = 1, x: Double, y: Double, w: Double, h: Double) {
        self.cls = cls
        self.p = p
        self.pd = pd
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    /// Distance (m) from the plate's apparent size (pinhole), for signs facing the camera.
    public func distance(intrinsics k: CameraIntrinsics) -> Double? {
        Geometry.distanceFromWidth(realWidth: cls.plateSize, pixelWidth: max(w * Double(k.width), h * Double(k.height)),
                                   intrinsics: k)
    }
}

public enum LightState: String, Codable, Sendable, CaseIterable {
    case red, yellow, green, off

    public var text: String {
        switch self {
        case .red: "Vermelho"
        case .yellow: "Amarelo"
        case .green: "Verde"
        case .off: "—"
        }
    }
}

/// Which way a traffic light's arrow points; `circle` is a plain light, which applies to every
/// direction that has no arrow light of its own.
public enum LightArrow: String, Codable, Sendable, CaseIterable {
    case circle, left, right, straight
    case straightLeft = "straight_left"
    case straightRight = "straight_right"

    /// Only for cars turning off: says nothing about going straight on.
    public var isTurnOnly: Bool { self == .left || self == .right }
    /// Straight on is among the directions it shows.
    public var allowsStraight: Bool { self == .straight || self == .straightLeft || self == .straightRight }

    public var text: String {
        switch self {
        case .circle: ""
        case .left: "esquerda"
        case .right: "direita"
        case .straight: "em frente"
        case .straightLeft: "em frente e esquerda"
        case .straightRight: "em frente e direita"
        }
    }
}

/// A traffic light from the object detector, with the state the light classifier read.
public struct LightDetection: Codable, Sendable, Equatable {
    /// State (`s`).
    public var state: LightState
    /// Classifier confidence.
    public var p: Double
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    /// Arrow (`a`) and its confidence (`pa`); nil when the light is too small to read, or there
    /// is no arrow model.
    public var arrow: LightArrow?
    public var arrowP: Double?
    /// Detector confidence that this is a traffic light at all; nil in older recordings.
    public var pd: Double?

    enum CodingKeys: String, CodingKey { case state = "s", p, x, y, w, h, arrow = "a", arrowP = "pa", pd }

    public init(state: LightState, p: Double, x: Double, y: Double, w: Double, h: Double,
                arrow: LightArrow? = nil, arrowP: Double? = nil, pd: Double? = nil) {
        self.pd = pd
        self.arrow = arrow
        self.arrowP = arrowP
        self.state = state
        self.p = p
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    /// Distance (m) from the housing's height (~1 m for a 3-lamp head, 30 cm lamps).
    public func distance(intrinsics k: CameraIntrinsics) -> Double? {
        let tall = h * Double(k.height) >= w * Double(k.width)
        return Geometry.distanceFromWidth(realWidth: tall ? 0.95 : 0.35,
                                          pixelWidth: tall ? h * Double(k.height) : w * Double(k.width), intrinsics: k)
    }
}

/// A painted lane line found by the lane segmenter, as a polyline in the image (normalised x, y,
/// top-left origin), ordered from the bottom of the image upwards (near to far).
public struct LanePolyline: Codable, Sendable, Equatable {
    /// Points as [x, y] pairs (`pts`).
    public var pts: [[Double]]
    /// Mean lane probability along the line.
    public var p: Double

    public init(pts: [[Double]], p: Double) {
        self.pts = pts
        self.p = p
    }
}

/// A marking painted across the road, found in the image (M3).
public enum MarkingKind: String, Codable, Sendable, CaseIterable {
    /// Passadeira (zebra crossing): its near and far edges, usually with white bars between.
    case crossing
    /// Linha de paragem: one thick line across the lane (at STOP signs and lights).
    case stopLine = "stop_line"
}

/// A pedestrian crossing or stop line in image space. Edges are [[x, y], [x, y]] (normalised, top-left
/// origin), left end first.
public struct RoadMarking: Codable, Sendable, Equatable {
    /// Kind (`c`).
    public var kind: MarkingKind
    public var p: Double
    /// The edge nearer the car (lower in the image).
    public var near: [[Double]]
    /// The far edge, for crossings (a stop line is one thin line).
    public var far: [[Double]]?

    enum CodingKeys: String, CodingKey { case kind = "c", p, near, far }

    public init(kind: MarkingKind, p: Double, near: [[Double]], far: [[Double]]? = nil) {
        self.kind = kind
        self.p = p
        self.near = near
        self.far = far
    }
}

/// Road features seen in one analysed frame (a line of `road.jsonl`), in image space. The world
/// model turns them into metres. Written live and read back in replay, like `detections.jsonl`.
/// Brake lamps of a vehicle ahead (M4): the classifier's probability that they are lit, and the
/// vehicle's box (normalised, top-left origin) it was read from.
public struct LampReading: Codable, Sendable, Equatable {
    public var p: Double
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(p: Double, x: Double, y: Double, w: Double, h: Double) {
        (self.p, self.x, self.y, self.w, self.h) = (p, x, y, w, h)
    }

    public var box: Detection { Detection(cls: .car, p: p, x: x, y: y, w: w, h: h) }
}

/// Amber shares on the left and right of a vehicle's box (M4, turn signals; `AmberMeter`).
public struct SignalReading: Codable, Sendable, Equatable {
    public var l: Double
    public var r: Double
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(l: Double, r: Double, x: Double, y: Double, w: Double, h: Double) {
        (self.l, self.r, self.x, self.y, self.w, self.h) = (l, r, x, y, w, h)
    }

    public var box: Detection { Detection(cls: .car, p: 1, x: x, y: y, w: w, h: h) }
}

/// A person's body pose (M4, Vision's body-pose request on their box). Joints are keyed by name
/// ("nose", "leftShoulder", … as Vision names them, left = the person's own left) and hold
/// `[x, y, confidence]`, x and y relative to the box (0…1, top-left origin).
public struct PoseReading: Codable, Sendable, Equatable {
    public var p: Double
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public var j: [String: [Double]]

    public init(p: Double, x: Double, y: Double, w: Double, h: Double, j: [String: [Double]]) {
        (self.p, self.x, self.y, self.w, self.h, self.j) = (p, x, y, w, h, j)
    }

    public var box: Detection { Detection(cls: .person, p: p, x: x, y: y, w: w, h: h) }

    /// A joint seen with at least `minConfidence`, in box coordinates.
    public func joint(_ name: String, minConfidence: Double = 0.2) -> (x: Double, y: Double)? {
        guard let v = j[name], v.count == 3, v[2] >= minConfidence else { return nil }
        return (v[0], v[1])
    }
}

public struct RoadFrame: Codable, Sendable, Equatable {
    public var t: Double
    public var i: Int?
    /// Time spent on lanes, signs and lights (ms).
    public var ms: Double?
    public var signs: [SignDetection]
    public var lights: [LightDetection]
    public var lanes: [LanePolyline]
    /// Share of the image's bottom-centre strip that is drivable road (0…1), when the segmenter ran.
    public var drivable: Double?
    /// Zebra crossings and stop lines; nil when there are none (older sessions have no key).
    public var markings: [RoadMarking]?
    /// False when the lane model was skipped for this frame (it runs less often than the detector):
    /// no lanes then means "not looked", not "none there". Nil when it ran.
    public var lanesRead: Bool?
    /// Brake lamps of the vehicles ahead (M4); nil without the lamp model.
    public var lamps: [LampReading]?
    /// Amber readings of the vehicles in view, for turn signals (M4).
    public var signals: [SignalReading]?
    /// Body poses of the larger people in view (M4); nil when not read.
    public var poses: [PoseReading]?

    public init(t: Double, i: Int? = nil, ms: Double? = nil, signs: [SignDetection] = [], lights: [LightDetection] = [],
                lanes: [LanePolyline] = [], drivable: Double? = nil, markings: [RoadMarking]? = nil) {
        self.t = t
        self.i = i
        self.ms = ms
        self.signs = signs
        self.lights = lights
        self.lanes = lanes
        self.drivable = drivable
        self.markings = markings
    }

    public var isEmpty: Bool { signs.isEmpty && lights.isEmpty && lanes.isEmpty && (markings ?? []).isEmpty }
}
