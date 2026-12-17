import Foundation

/// Road-relevant object classes. The detector (YOLO11, COCO) knows 80 classes; everything not
/// listed here is dropped.
public enum ObjectClass: String, Codable, Sendable, CaseIterable {
    case person, bicycle, car, motorcycle, bus, truck, train
    case trafficLight = "traffic_light"
    case stopSign = "stop_sign"
    case animal

    /// Maps a COCO label (as written in the model's metadata) to a class, or nil if not used.
    public init?(cocoLabel: String) {
        switch cocoLabel.lowercased() {
        case "person": self = .person
        case "bicycle": self = .bicycle
        case "car": self = .car
        case "motorcycle", "motorbike": self = .motorcycle
        case "bus": self = .bus
        case "truck": self = .truck
        case "train": self = .train  // trams look like trains to a COCO model
        case "traffic light": self = .trafficLight
        case "stop sign": self = .stopSign
        // Elephant, zebra and giraffe: never on our roads, but deer, goats and cattle are sometimes read
        // as them (Open Images sample, 15 Dec: deer found 70 % → 77 %).
        case "bird", "cat", "dog", "horse", "sheep", "cow", "bear", "elephant", "zebra", "giraffe": self = .animal
        default: return nil
        }
    }

    /// Short English label for overlays.
    public var label: String {
        switch self {
        case .person: "Person"
        case .bicycle: "Bicycle"
        case .car: "Car"
        case .motorcycle: "Motorbike"
        case .bus: "Bus"
        case .truck: "Truck"
        case .train: "Tram/train"
        case .trafficLight: "Light"
        case .stopSign: "Stop"
        case .animal: "Animal"
        }
    }

    /// Road users stand on the road, so their distance can be estimated from where they touch it.
    /// Traffic lights and signs are mounted above the road.
    public var isGrounded: Bool { self != .trafficLight && self != .stopSign }

    /// Typical size in metres (width, height, length), for drawing 3D boxes and models.
    public var typicalSize: (width: Double, height: Double, length: Double) {
        switch self {
        case .person: (0.55, 1.75, 0.45)
        case .bicycle: (0.6, 1.7, 1.8)
        case .car: (1.8, 1.5, 4.4)
        case .motorcycle: (0.8, 1.4, 2.1)
        case .bus: (2.55, 3.1, 12)
        case .truck: (2.4, 3.2, 8)
        case .train: (2.6, 3.4, 20)
        case .animal: (0.5, 0.9, 1.0)
        case .trafficLight: (0.35, 1.0, 0.3)
        case .stopSign: (0.75, 0.75, 0.05)
        }
    }

    /// People and animals: the most vulnerable road users.
    public var isVulnerable: Bool { self == .person || self == .bicycle || self == .motorcycle || self == .animal }
}

/// One detected object. The box is normalised to the image (0…1), origin at the top-left, y down.
public struct Detection: Codable, Sendable, Equatable {
    /// Class (`c` in JSON).
    public var cls: ObjectClass
    /// Confidence 0…1 (`p`).
    public var p: Double
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    enum CodingKeys: String, CodingKey {
        case cls = "c", p, x, y, w, h
    }

    public init(cls: ObjectClass, p: Double, x: Double, y: Double, w: Double, h: Double) {
        self.cls = cls
        self.p = p
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    /// Bottom-centre of the box (where a road user touches the road), normalised.
    public var footPoint: (x: Double, y: Double) { (x + w / 2, y + h) }

    /// Forward distance (m) on a flat road from the box's bottom edge, or nil above the horizon.
    public func groundDistance(cameraHeight: Double, pitch: Double, intrinsics k: CameraIntrinsics) -> Double? {
        guard cls.isGrounded else { return nil }
        return Geometry.groundDistance(imageRow: footPoint.y * Double(k.height), cameraHeight: cameraHeight,
                                       pitch: pitch, intrinsics: k)
    }

    /// Area shared with another box (normalised units).
    public func intersection(_ o: Detection) -> Double {
        let ix = max(0, min(x + w, o.x + o.w) - max(x, o.x))
        let iy = max(0, min(y + h, o.y + o.h) - max(y, o.y))
        return ix * iy
    }

    /// Intersection over union with another box (0…1).
    public func iou(_ o: Detection) -> Double {
        let inter = intersection(o)
        let union = w * h + o.w * o.h - inter
        return union > 0 ? inter / union : 0
    }
}

/// Detections for one camera frame (a line of `detections.jsonl`).
public struct DetectionFrame: Codable, Sendable, Equatable {
    /// Host time of the frame that was analysed (equals `FrameRecord.t`).
    public var t: Double
    /// Frame index in `video.mov` when known (replay); live runs may leave it out.
    public var i: Int?
    /// Model run time in milliseconds.
    public var ms: Double?
    public var det: [Detection]

    public init(t: Double, i: Int? = nil, ms: Double? = nil, det: [Detection]) {
        self.t = t
        self.i = i
        self.ms = ms
        self.det = det
    }
}

/// Once-a-second performance snapshot (a line of `perf.jsonl`).
public struct PerfSample: Codable, Sendable, Equatable {
    public var t: Double
    /// Camera frames per second.
    public var cameraFps: Double
    /// Frames analysed per second.
    public var detectFps: Double
    /// Model run time, median and 95th percentile (ms).
    public var inferMsP50: Double
    public var inferMsP95: Double
    /// Capture → result time, median and 95th percentile (ms).
    public var latencyMsP50: Double
    public var latencyMsP95: Double
    /// Frames skipped because the detector was busy (latest-frame-only), since the start.
    public var skipped: Int
    public var thermal: ThermalLevel
    /// Analysed frames per second aimed for (`AnalysisRates`), nil in older recordings.
    public var targetFps: Double?
    /// App memory footprint in MB (`MemoryUsage`), nil in recordings before 17 Dec 2026.
    public var memoryMb: Double?
    /// MB left before iOS ends the app, nil in older recordings and off the phone.
    public var memoryAvailableMb: Double?

    public init(t: Double, cameraFps: Double, detectFps: Double, inferMsP50: Double, inferMsP95: Double,
                latencyMsP50: Double, latencyMsP95: Double, skipped: Int, thermal: ThermalLevel,
                targetFps: Double? = nil, memoryMb: Double? = nil, memoryAvailableMb: Double? = nil) {
        self.targetFps = targetFps
        self.memoryMb = memoryMb
        self.memoryAvailableMb = memoryAvailableMb
        self.t = t
        self.cameraFps = cameraFps
        self.detectFps = detectFps
        self.inferMsP50 = inferMsP50
        self.inferMsP95 = inferMsP95
        self.latencyMsP50 = latencyMsP50
        self.latencyMsP95 = latencyMsP95
        self.skipped = skipped
        self.thermal = thermal
    }
}
