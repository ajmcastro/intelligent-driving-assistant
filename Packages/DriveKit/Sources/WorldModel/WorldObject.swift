import DriveCore
import Foundation

/// A tracked object placed in the car's frame: x right, z forward, origin at the camera.
/// A line of `tracks.jsonl` holds these per analysed frame (short JSON keys).
public struct WorldObject: Sendable, Codable, Equatable, Identifiable {
    public enum DistanceSource: String, Sendable, Codable {
        /// From where the object touches the road.
        case ground
        /// From its size in the image and a typical (or learned) real size.
        case size
        /// Both, weighted by their uncertainty.
        case fused
        /// Predicted: the object was not detected in this frame.
        case predicted
    }

    /// Track ID.
    public var id: Int
    public var cls: ObjectClass
    /// Filtered image box (normalised, top-left origin).
    public var box: Detection
    /// Forward distance from the camera to the object's near face (m), after filtering.
    public var distance: Double
    /// One-sigma uncertainty of `distance` (m).
    public var distanceStd: Double
    public var source: DistanceSource
    /// Lateral position of the object's centre (m, positive right).
    public var lateral: Double
    /// Half the object's width (m).
    public var halfWidth: Double
    /// d(distance)/dt in m/s: negative = getting closer.
    public var rangeRate: Double
    /// Second derivative of distance (m/s²): negative = closing faster (e.g. lead car braking).
    public var rangeAccel: Double
    /// One-sigma uncertainty of `rangeAccel`: large right after a track starts or with noisy boxes.
    public var rangeAccelStd: Double
    /// Time to collision with the front bumper (s), nil when not closing.
    public var ttc: Double?
    /// Time gap to the object at the current ego speed (s), nil when stopped.
    public var headway: Double?
    /// Inside the ego path corridor.
    public var inPath: Bool
    /// True when the object's box was predicted rather than detected this frame.
    public var coasting: Bool
    /// How long the object has been tracked (s): speeds of brand-new tracks are guesses.
    public var age: Double?
    /// Closing speed (m/s, positive = getting closer) from a straight-line fit of the measured
    /// distances over the last second. The range filter assumes steady acceleration and
    /// overshoots after a few jumpy readings; this doesn't. Nil until there are enough readings.
    public var trendClosing: Double?
    /// The same over a shorter window (`WorldModel.Config.shortTrendWindow`): follows a braking
    /// car sooner, with more noise.
    public var shortTrendClosing: Double?
    /// Sideways speed (m/s, positive = moving right in the image) over the same second: something
    /// we are driving past drifts outwards as we close in.
    public var lateralRate: Double?
    /// Closing speed (m/s) from the growth of the box's width over the short window: unlike the
    /// ground distance it doesn't jump when the car pitches over a bump. Nil near the image edge.
    public var sizeClosing: Double?
    /// Probability that its brake lamps are lit (M4), smoothed over a few readings; nil when not
    /// read in the last second (no lamp model, too small, or off-centre).
    public var brakeLamp: Double?
    /// Turn signal or hazard lights blinking (M4), from amber readings over the last seconds.
    public var turnSignal: TurnSignal?
    /// A person's real height (m, M4), learned while their feet were seen close enough for the
    /// ground distance to be precise; nil until then. Not good enough alone to tell children: on
    /// the first drives many adults read 0.6–1.3 m (slopes, kerbs), see `ChildEstimator`.
    public var height: Double?
    /// Likely a child (M4, `ChildEstimator`); nil when not.
    public var child: Bool?
    /// A person on a bicycle or motorbike (their box sits on one): a rider, not a pedestrian.
    public var riding: Bool?
    /// Which way a person's body faces (M4, degrees, body pose averaged over a second): 0 = towards
    /// the camera, ±180 = away, +90 = towards the image's right; nil if unclear.
    public var facing: Double?
    /// Chance a person starts crossing in front of us within 2 s (M4, `CrossingIntent`); logged only.
    public var intent: Double?

    enum CodingKeys: String, CodingKey {
        case id, cls = "c", box = "b", distance = "d", distanceStd = "ds", source = "src", lateral = "x",
             halfWidth = "hw", rangeRate = "v", rangeAccel = "a", rangeAccelStd = "as", ttc, headway = "hdw", inPath = "path",
             coasting = "pred", age, trendClosing = "tc", shortTrendClosing = "tcs", lateralRate = "xr", sizeClosing = "tcw",
             brakeLamp = "bl", turnSignal = "ts", height = "hm", riding = "ride", facing = "face", child = "kid",
             intent = "int"
    }

    public init(id: Int, cls: ObjectClass, box: Detection, distance: Double, distanceStd: Double,
                source: DistanceSource, lateral: Double, halfWidth: Double, rangeRate: Double, rangeAccel: Double,
                rangeAccelStd: Double, ttc: Double?, headway: Double?, inPath: Bool, coasting: Bool,
                age: Double? = nil, trendClosing: Double? = nil, shortTrendClosing: Double? = nil,
                lateralRate: Double? = nil, sizeClosing: Double? = nil, brakeLamp: Double? = nil,
                turnSignal: TurnSignal? = nil, facing: Double? = nil, height: Double? = nil, riding: Bool? = nil,
                child: Bool? = nil) {
        self.facing = facing
        self.child = child
        self.turnSignal = turnSignal
        self.height = height
        self.riding = riding
        self.brakeLamp = brakeLamp
        self.sizeClosing = sizeClosing
        self.age = age
        self.trendClosing = trendClosing
        self.shortTrendClosing = shortTrendClosing
        self.lateralRate = lateralRate
        self.id = id
        self.cls = cls
        self.box = box
        self.distance = distance
        self.distanceStd = distanceStd
        self.source = source
        self.lateral = lateral
        self.halfWidth = halfWidth
        self.rangeRate = rangeRate
        self.rangeAccel = rangeAccel
        self.rangeAccelStd = rangeAccelStd
        self.ttc = ttc
        self.headway = headway
        self.inPath = inPath
        self.coasting = coasting
    }

    /// A person on foot (not riding).
    public var isPedestrian: Bool { cls == .person && riding != true }

    /// Vehicles that can be followed (a lead vehicle).
    public var isVehicle: Bool {
        switch cls {
        case .car, .truck, .bus, .train, .motorcycle, .bicycle: true
        default: false
        }
    }

    /// Which side of the car the object is on, for the edge glow and sound panning.
    /// Closing acceleration that is clearly real: at least 2 sigma below zero, else 0.
    public var significantClosingAccel: Double {
        rangeAccel + 2 * rangeAccelStd < 0 ? rangeAccel : 0
    }

    public var side: Side { lateral < -1.2 ? .left : lateral > 1.2 ? .right : .centre }

    public enum Side: String, Sendable, Codable { case left, centre, right }
}

/// The world at one moment: the car, its path, and the objects around it.
public struct WorldSnapshot: Sendable, Codable, Equatable {
    public var t: Double
    public var ego: EgoState
    public var path: EgoPath
    public var objects: [WorldObject]
    /// The nearest vehicle in the path (the one being followed), if any.
    public var leadID: Int?
    /// The ego lane's lines (M3), when the lane segmenter sees them.
    public var lanes: LaneGeometry?
    /// Crossings and stop lines ahead (M3), nearest first.
    public var markings: [GroundMarking]
    /// Sideways angle of the phone (slope), already taken out of all lateral positions.
    public var heading: Double

    public init(t: Double, ego: EgoState, path: EgoPath, objects: [WorldObject], leadID: Int?,
                lanes: LaneGeometry? = nil, markings: [GroundMarking] = [], heading: Double = 0) {
        self.heading = heading
        self.t = t
        self.ego = ego
        self.path = path
        self.objects = objects
        self.leadID = leadID
        self.lanes = lanes
        self.markings = markings
    }

    public var lead: WorldObject? { objects.first { $0.id == leadID } }
}

/// A line of `tracks.jsonl`: the world model's output for one analysed frame.
public struct TracksFrame: Sendable, Codable, Equatable {
    public var t: Double
    /// Ego speed (m/s), nil when unknown.
    public var v: Double?
    /// Yaw rate (rad/s, positive = right) and camera pitch (rad).
    public var yaw: Double
    public var pitch: Double
    /// Lead vehicle's track ID.
    public var lead: Int?
    public var obj: [WorldObject]

    public init(_ s: WorldSnapshot) {
        t = s.t
        v = s.ego.speed
        yaw = s.ego.yawRate
        pitch = s.ego.pitch
        lead = s.leadID
        obj = s.objects
    }
}
