import DriveCore
import Foundation
import Tracking

/// Turns image tracks into objects in metres, one update per analysed frame.
///
/// **Distance** has two cues, fused by their uncertainty (inverse-variance weighting):
/// - *Ground*: where the box's bottom edge touches the road (flat-road geometry). Accurate near,
///   poor far away (the error grows with distance²) and on hills.
/// - *Size*: the box width (height for people) and a typical real size per class. Its error is
///   proportional to distance, so it wins far away. While an object is near and the ground cue is
///   good, its real width is *learned* (a CX-5 is not an average car), which makes the size cue
///   accurate when the object moves away.
///
/// Each cue has two kinds of error: *jitter* that changes every frame (box edges wobbling by a
/// pixel or two) and *bias* that stays for seconds (pitch error, a wider-than-typical car). The
/// cues are weighted by their total error, but the Kalman filter is only told about the jitter:
/// bias doesn't create false motion, and telling the filter about it would only make it slow.
/// The filter (constant acceleration, per track) gives the closing speed and acceleration.
///
/// **Time to collision** comes from the box's growth rate (TTC = w / (dw/dt), independent of any
/// distance error), checked against the filtered range; it is converted to the front bumper.
public struct WorldModel: Sendable {
    public struct Config: Sendable {
        public var car: CarProfile
        /// Pitch uncertainty (rad): mount flex, road slope, braking dive not fully captured.
        public var pitchStd = 0.004
        /// Filter process noise (m/s³).
        public var jerkStd = 6.0
        /// A fused measurement this far (in sigmas) from the filter restarts it (track mix-up, seek).
        public var gateSigma = 5.0
        /// Box growth is fitted over this window (s).
        public var scaleWindow = 0.8
        /// Window (s) for the plain distance trend and sideways drift (`WorldObject.trendClosing`).
        public var trendWindow = 1.0
        /// Shorter window for a braking car ahead, where the longer one lags too much.
        public var shortTrendWindow = 0.4
        /// Sideways speed of people also over this window (s), used when faster in the same direction:
        /// they start walking at once, and over the full second a person stepping off the kerb read
        /// 0.6 m/s too late (M4). Alone, it was too noisy on the drives.
        public var personLateralWindow = 0.5
        /// Brake-lamp readings (M4): the box they were read from must overlap the track's this much;
        /// each new reading moves the average this far; older than `lampMemory` (s) is forgotten.
        public var lampMatchIoU = 0.5
        public var lampSmoothing = 0.5
        public var lampMemory = 1.0
        /// Turn signals are not reported on vehicles moving towards us faster than this (m/s, negative).
        public var oncomingSpeed = -2.0
        /// Children (M4, `ChildEstimator`): someone beside a taller person has feet within
        /// `besideFeetRows` of the image height of theirs, `besideLateral` m sideways and
        /// `besideDistance` m in range; both boxes at least `besideMinPixels` tall. Heights are
        /// compared with those of at least `sceneMinPeople` others seen in the last `sceneWindow` s.
        public var besideFeetRows = 0.015
        public var besideLateral = 2.5
        public var besideDistance = 2.0
        public var besideMinPixels = 60.0
        public var sceneWindow = 10.0
        public var sceneMinPeople = 3
        /// Objects farther than this are ignored.
        public var maxDistance = 150.0

        public init(car: CarProfile) {
            self.car = car
        }
    }

    /// Typical size used by the size cue: width for vehicles, height for people.
    public struct SizePrior: Sendable {
        public var size: Double
        public var relStd: Double
        public var useHeight: Bool
    }

    public static func prior(_ cls: ObjectClass) -> SizePrior? {
        switch cls {
        case .car: SizePrior(size: 1.80, relStd: 0.10, useHeight: false)
        case .truck: SizePrior(size: 2.40, relStd: 0.15, useHeight: false)
        case .bus: SizePrior(size: 2.55, relStd: 0.05, useHeight: false)
        case .train: SizePrior(size: 2.60, relStd: 0.10, useHeight: false)
        case .motorcycle: SizePrior(size: 0.80, relStd: 0.25, useHeight: false)
        // The bicycle alone (COCO boxes don't include the rider): 1.1 m median on the first drives.
        case .bicycle: SizePrior(size: 1.10, relStd: 0.2, useHeight: true)
        case .person: SizePrior(size: 1.70, relStd: 0.12, useHeight: true)
        case .animal: SizePrior(size: 0.8, relStd: 0.6, useHeight: true)
        case .trafficLight, .stopSign: nil
        }
    }

    struct TrackState: Sendable {
        var range: KalmanCA
        var t: Double
        /// Real size learned from the ground cue (m) and its relative uncertainty.
        var learnedSize: Double?
        var learnedRelStd = 1.0
        /// Slowly varying error of the latest measurement (m).
        var bias = 0.0
        /// Measured distance and lateral position over the last `trendWindow` seconds.
        var history: [(t: Double, d: Double, x: Double, logW: Double?)] = []
        /// Smoothed brake-lamp probability and when it was last read.
        var lamp: (t: Double, p: Double)?
        /// Blinking amber lamps (turn signals).
        var signals = TurnSignalDetector()
        /// A person's facing, from body poses.
        var facing = FacingEstimator()
        /// Child or adult (people only).
        var child = ChildEstimator()
    }

    /// One distance measurement: value, total error (for weighting) and frame-to-frame jitter.
    struct Cue: Sendable {
        var d: Double
        var std: Double
        var jitter: Double
    }

    public var config: Config
    /// Lane lines in metres (M3).
    public var lanes = LaneTracker()
    /// Crossings and stop lines in metres (M3).
    public var markings = MarkingTracker()
    /// Where the phone points sideways; kept by `reset` (the mount doesn't move).
    public private(set) var mount = MountEstimator()
    private var states: [Int: TrackState] = [:]
    /// Heights learned for people seen in the last `sceneWindow` seconds, by track: what "tall"
    /// means here (slopes and kerbs bias them all alike).
    private var sceneHeights: [Int: (t: Double, h: Double)] = [:]

    public init(config: Config) {
        self.config = config
        if let h = config.car.mountHeading, let o = config.car.mountOffset {
            mount = MountEstimator(heading: h, offset: o)
        }
    }

    public mutating func reset() {
        states = [:]
        sceneHeights = [:]
        lanes.reset()
        markings.reset()
    }

    /// Places `tracks` (all at time `ego.t`) in the car's frame. `road` (lane lines, M3) bends the
    /// ego path along the lane when the lines are seen far enough.
    public mutating func update(tracks: [Track], ego: EgoState, intrinsics k: CameraIntrinsics,
                                road: RoadFrame? = nil) -> WorldSnapshot {
        if let lines = road?.lanes, !lines.isEmpty {
            mount.update(lines.compactMap {
                LaneBoundary.fit(lanes.groundPoints($0, cameraHeight: config.car.cameraHeight, pitch: ego.pitch, intrinsics: k),
                                 p: $0.p)
            }, ego: ego)
        }
        // Measure sideways from the car's forward direction instead of the image centre.
        let k = k.turned(by: mount.heading)
        let laneGeometry = lanes.update(road, t: ego.t, cameraHeight: config.car.cameraHeight, pitch: ego.pitch,
                                        intrinsics: k)
        var path = EgoPath.from(ego: ego, car: config.car)
        path.offset = mount.offset
        if let k = laneGeometry?.curvature, (ego.speed ?? 0) > 5 {
            // Lanes show the bend ahead; the yaw rate only the current turn. Trust lanes more.
            path.curvature = 0.7 * max(-0.05, min(0.05, k)) + 0.3 * path.curvature
        }
        var objects: [WorldObject] = []
        let alive = Set(tracks.map(\.id))
        states = states.filter { alive.contains($0.key) }

        for track in tracks where track.cls.isGrounded {
            guard let obj = place(track, ego: ego, path: path, k: k, lamps: road?.lamps ?? [],
                                  signals: road?.signals, poses: road?.poses) else { continue }
            objects.append(obj)
        }
        Self.markRiders(&objects)
        markChildren(&objects, t: ego.t, imageHeight: Double(k.height))
        for i in objects.indices where objects[i].isPedestrian && !objects[i].coasting {
            objects[i].intent = (CrossingIntent.probability(objects[i], speed: ego.speed ?? 0) * 1000).rounded() / 1000
        }
        objects.sort { $0.distance < $1.distance }
        let lead = objects.first { $0.inPath && $0.isVehicle && $0.distance > 0 }
        let ground = markings.update(road, t: ego.t, speed: ego.speed, cameraHeight: config.car.cameraHeight,
                                     pitch: ego.pitch, intrinsics: k)
        return WorldSnapshot(t: ego.t, ego: ego, path: path, objects: objects, leadID: lead?.id, lanes: laneGeometry,
                             markings: ground, heading: mount.heading)
    }

    /// A person whose box's lower half sits on a bicycle or motorbike box is riding it.
    static func markRiders(_ objects: inout [WorldObject]) {
        let rides = objects.filter { $0.cls == .bicycle || $0.cls == .motorcycle }.map(\.box)
        guard !rides.isEmpty else { return }
        for i in objects.indices where objects[i].cls == .person {
            let p = objects[i].box
            let lower = Detection(cls: .person, p: p.p, x: p.x, y: p.y + p.h / 2, w: p.w, h: p.h / 2)
            if rides.contains(where: { lower.intersection($0) > 0.3 * lower.w * lower.h }) {
                objects[i].riding = true
            }
        }
    }

    /// Children among the people on foot (see `ChildEstimator`): adds this frame's readings
    /// beside taller people and against the people around, then decides.
    mutating func markChildren(_ objects: inout [WorldObject], t: Double, imageHeight H: Double) {
        let c = config
        sceneHeights = sceneHeights.filter { t - $0.value.t <= c.sceneWindow }
        for o in objects where o.isPedestrian && !o.coasting {
            if let h = o.height { sceneHeights[o.id] = (t, h) }
        }
        let people = objects.indices.filter { objects[$0].isPedestrian && !objects[$0].coasting }
        // Whole boxes, big enough to compare: not cut by the image edge.
        let whole = Set(people.filter {
            let b = objects[$0].box
            return b.h * H >= c.besideMinPixels && b.y > 0.01 && b.y + b.h < 0.99
        })
        for i in people {
            let o = objects[i]
            guard var st = states[o.id] else { continue }
            if whole.contains(i) {
                let feet = o.box.y + o.box.h
                let taller = whole.filter { j in
                    let q = objects[j]
                    return j != i && q.box.h > o.box.h && abs(q.box.y + q.box.h - feet) < c.besideFeetRows
                        && abs(q.lateral - o.lateral) < c.besideLateral && abs(q.distance - o.distance) < c.besideDistance
                }.max { objects[$0].box.h < objects[$1].box.h }
                if let j = taller { st.child.add(besideRatio: o.box.h / objects[j].box.h) }
            }
            if let h = o.height {
                let others = sceneHeights.filter { $0.key != o.id }.map(\.value.h)
                if others.count >= c.sceneMinPeople { st.child.set(heightRatio: h / ChildEstimator.median(others)) }
            }
            if st.child.decide() { objects[i].child = true }
            states[o.id] = st
        }
    }

    // MARK: - One object

    private mutating func place(_ track: Track, ego: EgoState, path: EgoPath, k: CameraIntrinsics,
                                lamps: [LampReading] = [], signals: [SignalReading]? = nil,
                                poses: [PoseReading]? = nil) -> WorldObject? {
        let W = Double(k.width), H = Double(k.height)
        let box = track.box
        let car = config.car
        var state = states[track.id]

        // Cues from the latest measured box when the track was matched this frame.
        var cues: [Cue] = []
        var groundCue: Cue?
        if track.isUpdated, let raw = track.lastObservation?.box {
            groundCue = Self.groundCue(raw, cameraHeight: car.cameraHeight, pitch: ego.pitch,
                                       pitchStd: config.pitchStd, k: k)
            if let g = groundCue { cues.append(g) }
            if let s = sizeCue(raw, track: track.cls, learned: state, k: k) { cues.append(s) }
        }

        // Weights from total error; jitter of the weighted mean for the filter; bias for reporting.
        var fused: (d: Double, std: Double)?
        var bias = 0.0
        if !cues.isEmpty {
            let weights = cues.map { 1 / ($0.std * $0.std) }
            let wsum = weights.reduce(0, +)
            let d = zip(cues, weights).reduce(0) { $0 + $1.0.d * $1.1 } / wsum
            let jitter = sqrt(zip(cues, weights).reduce(0) { $0 + $1.1 * $1.1 * $1.0.jitter * $1.0.jitter }) / wsum
            fused = (d, max(jitter, 0.02))
            bias = sqrt(1 / wsum)
        }

        // Range filter.
        if var s = state {
            s.range.predict(dt: max(0, ego.t - s.t), jerkStd: config.jerkStd)
            s.t = ego.t
            if let f = fused {
                if s.range.mahalanobis2(f.d, measStd: f.std) > config.gateSigma * config.gateSigma {
                    s.range = Self.newFilter(f)
                } else {
                    s.range.update(f.d, measStd: f.std)
                }
            }
            state = s
        } else if let f = fused {
            state = TrackState(range: Self.newFilter(f), t: ego.t)
        }
        guard var st = state else { return nil }

        // Learn the object's real size while the ground cue is precise (< 4 %).
        if let g = groundCue, g.std / g.d < 0.06, let prior = Self.prior(track.cls), let raw = track.lastObservation?.box,
           !Self.truncated(raw), !Self.showsSide(raw, track.cls, k: k) {
            let px = prior.useHeight ? raw.h * H : raw.w * W
            let measured = g.d * px / (prior.useHeight ? k.fy : k.fx)
            let rel = max(0.03, g.std / g.d)
            if let old = st.learnedSize {
                // Running inverse-variance average.
                let w0 = 1 / (st.learnedRelStd * st.learnedRelStd), w1 = 1 / (rel * rel)
                st.learnedSize = (old * w0 + measured * w1) / (w0 + w1)
                st.learnedRelStd = max(0.03, sqrt(1 / (w0 + w1)))
            } else if track.cls == .person ? (0.6...2.3).contains(measured)  // children too
                        : abs(measured / prior.size - 1) < 3 * prior.relStd + 0.1 {
                st.learnedSize = measured
                st.learnedRelStd = rel
            }
        }
        if fused != nil { st.bias = bias }
        // Brake lamps read from this frame's box: a short running average (one reading can be a
        // reflection or a blink).
        let raw = track.lastObservation?.box ?? track.box
        if track.isUpdated, let reading = lamps.max(by: { $0.box.iou(raw) < $1.box.iou(raw) }),
           reading.box.iou(raw) > config.lampMatchIoU {
            if let old = st.lamp, ego.t - old.t < config.lampMemory {
                st.lamp = (ego.t, old.p + config.lampSmoothing * (reading.p - old.p))
            } else {
                st.lamp = (ego.t, reading.p)
            }
        }
        // Turn signals: this frame's amber reading for the box, when the frame was read.
        var turnSignal = st.signals.state(at: ego.t)
        if track.isUpdated, let signals, let reading = signals.max(by: { $0.box.iou(raw) < $1.box.iou(raw) }),
           reading.box.iou(raw) > config.lampMatchIoU {
            turnSignal = st.signals.add(t: ego.t, left: reading.l, right: reading.r)
        }
        // Facing: this frame's pose for the box, when poses were read.
        var facing = st.facing.state(at: ego.t)
        if track.cls == .person, track.isUpdated, let poses,
           let reading = poses.max(by: { $0.box.iou(raw) < $1.box.iou(raw) }), reading.box.iou(raw) > config.lampMatchIoU {
            facing = st.facing.add(t: ego.t, FacingEstimator.angle(reading, imageAspect: W / H))
            if let r = ChildEstimator.proportion(reading, imageHeight: H) { st.child.add(proportion: r) }
        }
        states[track.id] = st

        let d = st.range.x
        guard d > 0.5, d < config.maxDistance else { return nil }

        let lateral = (box.x + box.w / 2 - k.cx / W) * W * d / k.fx
        var trendClosing: Double?, shortTrendClosing: Double?, lateralRate: Double?, sizeClosing: Double?
        if let f = fused, track.isUpdated {
            let x = (box.x + box.w / 2 - k.cx / W) * W * f.d / k.fx
            st.history.removeAll { ego.t - $0.t > config.trendWindow || $0.t > ego.t }
            // A box cut by the image edge doesn't grow with closeness.
            let inside = box.x > 0.01 && box.x + box.w < 0.99 && box.w > 0
            st.history.append((ego.t, f.d, x, inside ? log(box.w) : nil))
            states[track.id] = st
        }
        if st.history.count >= 5, let first = st.history.first, let last = st.history.last,
           last.t - first.t >= 0.5 * config.trendWindow {
            trendClosing = -Self.slope(st.history.map { ($0.t, $0.d) })
            lateralRate = Self.slope(st.history.map { ($0.t, $0.x) })
        }
        if track.cls == .person {
            let recent = st.history.filter { ego.t - $0.t <= config.personLateralWindow }
            if recent.count >= 4, let first = recent.first, let last = recent.last,
               last.t - first.t >= 0.6 * config.personLateralWindow {
                // Only to see a start sooner: the faster of the two when they agree on the direction.
                let short = Self.slope(recent.map { ($0.t, $0.x) })
                if let long = lateralRate, long * short > 0, abs(short) > abs(long) { lateralRate = short }
            }
        }
        let recent = st.history.filter { ego.t - $0.t <= config.shortTrendWindow }
        if recent.count >= 4, let first = recent.first, let last = recent.last,
           last.t - first.t >= 0.5 * config.shortTrendWindow {
            shortTrendClosing = -Self.slope(recent.map { ($0.t, $0.d) })
            let sized = recent.compactMap { r in r.logW.map { (r.t, $0) } }
            if sized.count == recent.count { sizeClosing = d * Self.slope(sized) }
        }
        let halfWidth = box.w * W * d / k.fx / 2
        let bumper = max(0.1, d - car.cameraBehindBumper)
        let growth = Self.growthRate(track, window: config.scaleWindow, k: k)
        let scaleTTC = growth.flatMap { $0 > 0.02 ? 1 / $0 : nil }
        let age = track.lastSeen - track.firstSeen
        let rangeTTC: Double? = st.range.v < -0.3 ? bumper / -st.range.v : nil
        var ttc: Double? = {
            switch (scaleTTC, rangeTTC) {
            case let (s?, r?):
                // Two independent measurements: when they disagree a lot, one is wrong. Believe
                // the calmer one.
                let s = s * bumper / d
                return max(s, r) > 2 * min(s, r) ? max(s, r) : 0.6 * s + 0.4 * r
            case let (s?, nil): return st.range.v < 0.5 ? s * bumper / d : nil  // range says not closing
            case let (nil, r?): return growth == nil ? r : nil  // measured, and not growing
            default: return nil
            }
        }()
        // When the gap is closing faster and faster (lead car braking), constant-speed TTC is too
        // optimistic: solve gap + v·t + a·t²/2 = 0 instead.
        if age >= 1, ttc != nil, st.range.a < -1.5, st.range.a + 2 * st.range.accStd < 0, st.range.v < 0 {
            // No car brakes harder than about 9 m/s²; more is box jitter.
            let a = max(st.range.a, -9), v = st.range.v
            let disc = v * v - 2 * a * bumper
            if disc >= 0 {
                let tA = (-v - sqrt(disc)) / a
                if tA > 0 { ttc = min(ttc ?? tA, tA) }
            }
        }
        let speed = ego.speed ?? 0
        let headway: Double? = speed > 1 ? bumper / speed : nil

        let inPath = d < path.length && Self.overlaps(track.cls, box: box, distance: d, left: lateral - halfWidth,
                                                      right: lateral + halfWidth, path: path)

        let source: WorldObject.DistanceSource =
            !track.isUpdated ? .predicted : cues.count == 2 ? .fused : (groundCue != nil ? .ground : .size)
        return WorldObject(id: track.id, cls: track.cls, box: box, distance: d,
                           distanceStd: sqrt(st.range.posStd * st.range.posStd + st.bias * st.bias),
                           source: source, lateral: lateral, halfWidth: halfWidth, rangeRate: st.range.v,
                           rangeAccel: st.range.a, rangeAccelStd: st.range.accStd, ttc: ttc.map { min($0, 99) }, headway: headway, inPath: inPath,
                           coasting: !track.isUpdated, age: age, trendClosing: trendClosing,
                           shortTrendClosing: shortTrendClosing, lateralRate: lateralRate, sizeClosing: sizeClosing,
                           brakeLamp: st.lamp.flatMap { ego.t - $0.t < config.lampMemory ? ($0.p * 1000).rounded() / 1000 : nil },
                           // A vehicle coming towards us shows its front: amber there is day lights or
                           // a front indicator, not what the car ahead will do.
                           // At night lamps blur into glare: only read by day, like the brake lamps.
                           turnSignal: speed + st.range.v < config.oncomingSpeed || ego.daylight == false ? nil : turnSignal,
                           facing: facing,
                           // Height once learned to within 10 %; from the ground cue, not the size prior.
                           height: track.cls == .person && st.learnedRelStd <= 0.1
                               ? st.learnedSize.map { ($0 * 100).rounded() / 100 } : nil)
    }

    /// Least-squares slope of y over t.
    static func slope(_ p: [(t: Double, y: Double)]) -> Double {
        let n = Double(p.count)
        let mt = p.reduce(0) { $0 + $1.t } / n, my = p.reduce(0) { $0 + $1.y } / n
        let num = p.reduce(0) { $0 + ($1.t - mt) * ($1.y - my) }
        let den = p.reduce(0) { $0 + ($1.t - mt) * ($1.t - mt) }
        return den > 1e-9 ? num / den : 0
    }

    /// Is the object in the corridor? A box beside the path also shows the vehicle's side: its
    /// inner edge is then the *far* corner, which looks closer to the middle than the car is. So
    /// that edge is placed a vehicle length further away (a car parked at the kerb is not ahead).
    static func overlaps(_ cls: ObjectClass, box: Detection, distance d: Double, left: Double, right: Double,
                         path: EgoPath) -> Bool {
        pathGap(cls, box: box, distance: d, left: left, right: right, path: path) < path.halfWidth
    }

    /// How far the object's nearer edge is from the middle of our path (m); negative when it spans
    /// the middle (by how much its nearer side reaches past it). Infinite when it can't be in the path.
    public static func pathGap(_ o: WorldObject, path: EgoPath) -> Double {
        pathGap(o.cls, box: o.box, distance: o.distance, left: o.lateral - o.halfWidth,
                right: o.lateral + o.halfWidth, path: path)
    }

    static func pathGap(_ cls: ObjectClass, box: Detection, distance d: Double, left: Double, right: Double,
                        path: EgoPath) -> Double {
        let centre = path.centre(at: d)
        // In a tight turn the path never gets this far ahead.
        if abs(path.curvature) * d > 0.8 { return .infinity }
        if left <= centre, right >= centre { return -min(centre - left, right - centre) }
        // Cut off by the image's side and not across our path: we are passing it.
        if box.x < 0.005 || box.x + box.w > 0.995 { return .infinity }
        let length: Double = switch cls {
        case .car: 4
        case .truck, .bus, .train: 8
        default: 0
        }
        let edge = left > centre ? left : right
        // Only a vehicle entirely to one side of the camera shows us the side facing the path.
        guard (left > centre && left > 0) || (right < centre && right < 0) else {
            return abs(edge - centre)
        }
        return abs(edge * (d + length) / d - path.centre(at: d + length))
    }

    static func newFilter(_ f: (d: Double, std: Double)) -> KalmanCA {
        KalmanCA(x: f.d, posStd: max(f.std, 0.5), velStd: 8, accStd: 4)
    }

    // MARK: - Cues

    /// Box touching an image edge: its size is cut off and its bottom may not be on the road.
    static func truncated(_ b: Detection) -> Bool {
        b.x < 0.005 || b.x + b.w > 0.995 || b.y < 0.005 || b.y + b.h > 0.995
    }

    /// A car seen from the side or at an angle: its box is much wider than a car's rear (about 1.2
    /// times its height), so the width must not be read as 1.8 m.
    static func showsSide(_ b: Detection, _ cls: ObjectClass, k: CameraIntrinsics) -> Bool {
        cls == .car && b.w * Double(k.width) > 1.5 * b.h * Double(k.height)
    }

    static func groundCue(_ b: Detection, cameraHeight h: Double, pitch: Double, pitchStd: Double,
                          k: CameraIntrinsics) -> Cue? {
        guard b.y + b.h < 0.985 else { return nil }  // bottom cut off by the image edge
        let boxPx = b.h * Double(k.height)
        let rowPx = (b.y + b.h) * Double(k.height)
        guard let d = Geometry.groundDistance(imageRow: rowPx, cameraHeight: h, pitch: pitch, intrinsics: k) else {
            return nil
        }
        // d = h / tan θ → |∂d/∂θ| = h / sin² θ = (d² + h²) / h
        let dDtheta = (d * d + h * h) / h
        // Jitter: the bottom edge wobbles by a pixel or so. Bias: where "the bottom" is (shadow,
        // wheels) and the pitch error.
        let jitter = dDtheta * (1.0 + 0.01 * boxPx) / k.fy
        let biasTheta = sqrt(pow((1.0 + 0.03 * boxPx) / k.fy, 2) + pitchStd * pitchStd)
        let bias = dDtheta * biasTheta
        return Cue(d: d, std: sqrt(bias * bias + jitter * jitter), jitter: jitter)
    }

    func sizeCue(_ b: Detection, track cls: ObjectClass, learned: TrackState?, k: CameraIntrinsics) -> Cue? {
        guard let prior = Self.prior(cls), !Self.truncated(b) else { return nil }
        if Self.showsSide(b, cls, k: k) {
            // Width says nothing here; a car's height is the same from every side.
            let px = b.h * Double(k.height)
            guard px > 4 else { return nil }
            let d = k.fy * 1.5 / px, jitter = d * (1.0 + 0.01 * px) / px, bias = d * 0.12
            return Cue(d: d, std: sqrt(bias * bias + jitter * jitter), jitter: jitter)
        }
        let px = prior.useHeight ? b.h * Double(k.height) : b.w * Double(k.width)
        guard px > 4 else { return nil }
        let size = learned?.learnedSize ?? prior.size
        let rel = learned?.learnedSize != nil ? learned!.learnedRelStd : prior.relStd
        let f = prior.useHeight ? k.fy : k.fx
        let d = f * size / px
        let jitter = d * (1.0 + 0.01 * px) / px
        let bias = d * rel
        return Cue(d: d, std: sqrt(bias * bias + jitter * jitter), jitter: jitter)
    }

    /// Relative growth of the box per second: the slope of ln(width) over time. TTC = 1 / growth.
    /// Nil when there are too few good boxes to tell.
    static func growthRate(_ track: Track, window: Double, k: CameraIntrinsics) -> Double? {
        guard let last = track.observations.last else { return nil }
        let obs = track.observations.filter { last.t - $0.t <= window && !truncated($0.box) }
        guard obs.count >= 5, let first = obs.first, last.t - first.t >= 0.3, last.box.w * Double(k.width) >= 20 else { return nil }
        // A turning car gets wider without getting closer: use its height then.
        let side = obs.contains { showsSide($0.box, track.cls, k: k) }
        let ts = obs.map { $0.t - first.t }
        let ys = obs.map { log(max(side ? $0.box.h : $0.box.w, 1e-6)) }
        let n = Double(obs.count)
        let mt = ts.reduce(0, +) / n, my = ys.reduce(0, +) / n
        var sxy = 0.0, sxx = 0.0
        for (t, y) in zip(ts, ys) {
            sxy += (t - mt) * (y - my)
            sxx += (t - mt) * (t - mt)
        }
        guard sxx > 0 else { return nil }
        return sxy / sxx
    }
}
