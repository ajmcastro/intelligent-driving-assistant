import DriveCore
import Foundation
import WorldModel

/// A sign the tracker has confirmed (seen in at least two analyses close in time).
public struct SeenSign: Sendable, Codable, Equatable, Identifiable {
    public var id: Int
    public var cls: SignClass
    /// When it was confirmed and last seen (host time).
    public var confirmed: Double
    public var lastSeen: Double
    /// Distance (m) from the plate size when last seen.
    public var distance: Double?
    /// Box when last seen (normalised), for the AR tag before it docks into the HUD.
    public var x: Double, y: Double, w: Double, h: Double
}

/// The traffic light that applies to the car: roughly ahead, state confirmed over two frames.
public struct RelevantLight: Sendable, Codable, Equatable {
    public var state: LightState
    public var distance: Double?
    public var since: Double
    public var x: Double, y: Double, w: Double, h: Double
}

/// The kind of road, from town and motorway signs; it sets the default limit (Portuguese Código
/// da Estrada, art. 27, light vehicles).
public enum RoadType: String, Sendable, Codable, CaseIterable {
    /// Inside a built-up area (after a town entry panel).
    case town
    /// Outside built-up areas, ordinary roads.
    case rural
    /// Via reservada a automóveis e motociclos.
    case expressway
    case motorway

    public var defaultLimit: Int {
        switch self {
        case .town: 50
        case .rural: 90
        case .expressway: 100
        case .motorway: 120
        }
    }

    /// The road type a sign starts, if it is one of the type signs.
    public init?(sign: SignClass) {
        switch sign {
        case .townEntry: self = .town
        case .townExit, .endMotorway, .endExpressway: self = .rural
        case .motorway: self = .motorway
        case .expressway: self = .expressway
        default: return nil
        }
    }
}

/// What the car knows about the road's rules right now (M3).
public struct RoadState: Sendable, Codable, Equatable {
    /// km/h: from the last speed-limit sign, or the default for the road type; nil when unknown.
    public var speedLimit: Int?
    /// True when the limit is the road type's default, not a posted sign (shown dimmer, and
    /// speeding over it is only ever a Caution).
    public var limitAssumed: Bool
    /// When the limit was set (host time).
    public var limitSince: Double?
    public var roadType: RoadType?
    /// Recently confirmed signs, newest first (the HUD shows them for a few seconds).
    public var signs: [SeenSign]
    public var light: RelevantLight?
    /// When a STOP sign was last confirmed (its stop line is often only visible after the sign).
    public var stopSignSeen: Double?

    public init(speedLimit: Int? = nil, limitAssumed: Bool = false, limitSince: Double? = nil,
                roadType: RoadType? = nil, signs: [SeenSign] = [], light: RelevantLight? = nil,
                stopSignSeen: Double? = nil) {
        self.speedLimit = speedLimit
        self.limitAssumed = limitAssumed
        self.limitSince = limitSince
        self.roadType = roadType
        self.signs = signs
        self.light = light
        self.stopSignSeen = stopSignSeen
    }
}

/// Confirms signs and light states over frames and keeps the current speed limit.
public struct RoadTracker: Sendable {
    public struct Config: Sendable {
        /// Classifier and detector confidence needed to count a sighting.
        public var minP = 0.6
        public var minDetector = 0.35
        /// Sightings that confirm a sign, and the longest gap between them (s).
        public var confirmations = 2
        public var maxGap = 1.0
        /// How far a box may move between sightings (normalised) and still be the same sign.
        public var maxShift = 0.12
        /// Confirmed signs stay in `RoadState.signs` this long after last seen (s).
        public var showFor = 6.0
        public var minLightP = 0.6
        /// Lights must be in this horizontal band of the image to apply to us.
        public var lightBand = 0.22...0.78
        public var lightHold = 1.0
        public init() {}
    }

    struct Candidate: Sendable {
        var cls: SignClass
        var count: Int
        var last: Double
        var cx: Double, cy: Double
        var confirmedID: Int?
    }

    public var config: Config
    private var candidates: [Candidate] = []
    private var state = RoadState()
    private var nextID = 1
    private var lastLight: (state: LightState, t: Double)?
    /// A sign that raises the limit (or ends one) applies where it stands: kept here until the car
    /// has driven the sign's distance.
    private var pending: (cls: SignClass, remaining: Double)?
    private var lastUpdate: Double?

    public init(config: Config = Config()) {
        self.config = config
    }

    /// Forgets signs and lights but keeps the speed limit (a seek or detector restart doesn't
    /// change the road's limit).
    public mutating func reset() {
        candidates = []
        state.signs = []
        state.light = nil
        lastLight = nil
        pending = nil
        lastUpdate = nil
    }

    /// Full reset, including the limit (new drive).
    public mutating func clear() {
        reset()
        state = RoadState()
    }

    /// - Parameter speed: ego speed (m/s), to apply limit raises where the sign stands; without
    ///   it they apply when read.
    public mutating func update(_ road: RoadFrame?, t: Double, intrinsics k: CameraIntrinsics,
                                speed: Double? = nil) -> RoadState {
        let c = config
        if let p = pending, let last = lastUpdate, t > last {
            let left = p.remaining - max(0, speed ?? 0) * (t - last)
            if left <= 0 || speed == nil {
                pending = nil
                apply(p.cls, t: t)
            } else {
                pending = (p.cls, left)
            }
        }
        lastUpdate = t
        candidates.removeAll { t - $0.last > c.maxGap || t < $0.last }
        state.signs.removeAll { t - $0.lastSeen > c.showFor || t < $0.lastSeen }

        for s in road?.signs ?? [] where s.p >= c.minP && s.pd >= c.minDetector && s.cls != .other {
            let cx = s.x + s.w / 2, cy = s.y + s.h / 2
            let match = candidates.indices
                .filter { candidates[$0].cls == s.cls && hypot(candidates[$0].cx - cx, candidates[$0].cy - cy) < c.maxShift }
                .min { hypot(candidates[$0].cx - cx, candidates[$0].cy - cy) < hypot(candidates[$1].cx - cx, candidates[$1].cy - cy) }
            var cand = match.map { candidates[$0] } ?? Candidate(cls: s.cls, count: 0, last: t, cx: cx, cy: cy)
            cand.count += 1
            cand.last = t
            cand.cx = cx
            cand.cy = cy
            let distance = s.distance(intrinsics: k)
            if let id = cand.confirmedID, let i = state.signs.firstIndex(where: { $0.id == id }) {
                state.signs[i].lastSeen = t
                state.signs[i].distance = distance
                (state.signs[i].x, state.signs[i].y, state.signs[i].w, state.signs[i].h) = (s.x, s.y, s.w, s.h)
            } else if cand.confirmedID == nil, cand.count >= c.confirmations,
                      let i = state.signs.firstIndex(where: { $0.cls == s.cls }) {
                // Same class still on display: the same sign whose candidate was dropped (a gap
                // over `maxGap` with slow road models, or a jump near the image edge). Keep one
                // entry and don't apply it twice.
                cand.confirmedID = state.signs[i].id
                state.signs[i].lastSeen = t
                state.signs[i].distance = distance
                (state.signs[i].x, state.signs[i].y, state.signs[i].w, state.signs[i].h) = (s.x, s.y, s.w, s.h)
            } else if cand.confirmedID == nil, cand.count >= c.confirmations {
                let seen = SeenSign(id: nextID, cls: s.cls, confirmed: t, lastSeen: t, distance: distance,
                                    x: s.x, y: s.y, w: s.w, h: s.h)
                nextID += 1
                cand.confirmedID = seen.id
                state.signs.insert(seen, at: 0)
                if raisesLimit(s.cls), speed != nil, let d = distance {
                    pending = (s.cls, max(0, d - 2))
                } else {
                    apply(s.cls, t: t)
                }
            }
            if let m = match { candidates[m] = cand } else { candidates.append(cand) }
        }

        // The light that applies: in the central band, the biggest (nearest) one.
        let lights = (road?.lights ?? []).filter { $0.p >= c.minLightP && $0.state != .off
            && c.lightBand.contains($0.x + $0.w / 2) }
        if let l = lights.max(by: { $0.w * $0.h < $1.w * $1.h }) {
            if let last = lastLight, last.state == l.state, t - last.t <= 0.5 {
                let since = state.light?.state == l.state ? state.light!.since : t
                state.light = RelevantLight(state: l.state, distance: l.distance(intrinsics: k), since: since,
                                            x: l.x, y: l.y, w: l.w, h: l.h)
            }
            lastLight = (l.state, t)
        } else if let last = lastLight, t - last.t > c.lightHold {
            state.light = nil
            lastLight = nil
        }
        return state
    }

    /// Would this sign raise the limit (or lift it)? Those apply at the sign, not when read.
    private func raisesLimit(_ cls: SignClass) -> Bool {
        let current = state.speedLimit ?? Int.max
        if let v = cls.speedLimit { return v > current }
        if cls == .endSpeedLimit || cls == .endAllRestrictions { return true }
        if let type = RoadType(sign: cls) { return type.defaultLimit > current }
        return false
    }

    private mutating func apply(_ cls: SignClass, t: Double) {
        if let v = cls.speedLimit {
            setLimit(v, assumed: false, t: t)
        } else if cls == .endSpeedLimit || cls == .endAllRestrictions {
            // Back to the road type's default; unknown if the type is unknown.
            setLimit(state.roadType?.defaultLimit, assumed: true, t: t)
        } else if let type = RoadType(sign: cls) {
            // A new kind of road: its default limit replaces any earlier sign's.
            state.roadType = type
            setLimit(type.defaultLimit, assumed: true, t: t)
        } else if cls == .stop {
            state.stopSignSeen = t
        }
    }

    private mutating func setLimit(_ v: Int?, assumed: Bool, t: Double) {
        state.speedLimit = v
        state.limitAssumed = v != nil && assumed
        state.limitSince = t
    }
}

/// Rules on the road's own state (M3): speed limit, red light, STOP and crossing signs, lanes.
public struct RoadRules: Sendable {
    public struct Config: Sendable {
        /// Tolerance over the limit before it counts: max(absolute, relative × limit), km/h.
        public var speedingAbsolute = 3.0
        public var speedingRelative = 0.05
        /// Over by this much (km/h) is a Warning, not a Caution.
        public var speedingWarning = 20.0
        /// Red light: deceleration needed to stop before it that counts (m/s²), speeds and range.
        public var redLightDecel = 1.5
        public var redLightMinSpeed = 20 / 3.6
        public var redLightMaxDistance = 80.0
        /// STOP and crossing signs: approach speed that warrants a reminder (m/s).
        public var stopSpeed = 30 / 3.6
        public var stopMaxDistance = 60.0
        public var crossingSpeed = 50 / 3.6
        /// Crossings and stop lines seen on the road: reminder when this close in time (s) and
        /// above this speed; a STOP's line counts for this long after the sign (s).
        public var crossingTime = 4.0
        public var crossingMarkingSpeed = 30 / 3.6
        public var stopLineSignWindow = 12.0
        /// Stopping at a STOP line needs at least this deceleration (m/s²) to warrant a reminder.
        public var stopLineDecel = 1.2
        /// Lane departure: speed, line distance from the car's side (m), drift speed (m/s).
        public var laneMinSpeed = 60 / 3.6
        public var laneMargin = 0.1
        public var laneDrift = 0.25
        public init() {}
    }

    public var config: Config

    public init(config: Config = Config()) {
        self.config = config
    }

    public func evaluate(_ road: RoadState, world w: WorldSnapshot, car: CarProfile) -> [Hazard] {
        let c = config
        var out: [Hazard] = []
        let v = w.ego.speed ?? 0
        func hazard(_ kind: HazardKind, _ level: AlertLevel, distance: Double? = nil, side: WorldObject.Side = .centre,
                    _ value: Double) -> Hazard {
            Hazard(kind: kind, level: level, objectID: nil, cls: nil, distance: distance, ttc: nil, side: side, value: value)
        }

        if let limit = road.speedLimit, w.ego.speed != nil {
            let kmh = v * 3.6, over = kmh - Double(limit)
            if over > max(c.speedingAbsolute, c.speedingRelative * Double(limit)) {
                // An assumed (default) limit may be wrong: never more than a Caution.
                let level: AlertLevel = over >= c.speedingWarning && !road.limitAssumed ? .warning : .caution
                out.append(hazard(.speeding, level, over))
            }
        }

        // Lines across our lane, nearest first, from the bumper.
        let lines = w.markings.filter { $0.kind == .stopLine && $0.inPath && $0.near > car.cameraBehindBumper }
        let crossings = w.markings.filter { $0.kind == .crossing && $0.inPath && $0.near > car.cameraBehindBumper }

        if let light = road.light, light.state == .red, v >= c.redLightMinSpeed, let d = light.distance,
           d < c.redLightMaxDistance {
            // Stop at the stop line if one is seen before the light, else a few metres before it.
            let line = (lines + crossings).first { $0.near < d + 5 && $0.near > d - 30 }
            let gap = max(1, (line.map { $0.near - car.cameraBehindBumper }) ?? (d - car.cameraBehindBumper - 3))
            let needed = v * v / (2 * gap)
            if needed >= c.redLightDecel {
                out.append(hazard(.redLight, needed > 5 ? .critical : .warning, distance: gap, needed))
            }
        }

        // STOP: its stop line when seen (the distance to stop at), else the sign.
        var stopHazard = false
        if let seen = road.stopSignSeen, w.t - seen < c.stopLineSignWindow, let line = lines.first {
            let gap = max(0.5, line.near - car.cameraBehindBumper)
            let needed = v * v / (2 * gap)
            if needed >= c.stopLineDecel {
                out.append(hazard(.stopAhead, needed > 5 ? .warning : .caution, distance: gap, needed))
            }
            stopHazard = true
        }
        // A crossing painted ahead, reached within a few seconds.
        var crossingHazard = false
        if let x = crossings.first, v >= c.crossingMarkingSpeed, (x.near - car.cameraBehindBumper) / v < c.crossingTime {
            out.append(hazard(.crossingAhead, .info, distance: x.near - car.cameraBehindBumper, v * 3.6))
            crossingHazard = true
        }
        for s in road.signs where w.t - s.lastSeen < 1.5 {
            switch s.cls {
            case .stop where !stopHazard && v >= c.stopSpeed && (s.distance ?? 0) < c.stopMaxDistance:
                out.append(hazard(.stopAhead, .caution, distance: s.distance, v * 3.6))
                stopHazard = true
            case .pedestrianCrossing where !crossingHazard && v >= c.crossingSpeed,
                 .children where !crossingHazard && v >= c.crossingSpeed:
                out.append(hazard(.crossingAhead, .info, distance: s.distance, v * 3.6))
                crossingHazard = true
            default:
                break
            }
        }

        if let lanes = w.lanes, v >= c.laneMinSpeed {
            let half = car.width / 2
            // Distance from each side of the car to its line, near the front wheels.
            if let l = lanes.left, -l.x(at: 2) - half < c.laneMargin, lanes.lateralSpeed < -c.laneDrift {
                out.append(hazard(.laneDeparture, .caution, side: .left, -l.x(at: 2) - half))
            }
            if let r = lanes.right, r.x(at: 2) - half < c.laneMargin, lanes.lateralSpeed > c.laneDrift {
                out.append(hazard(.laneDeparture, .caution, side: .right, r.x(at: 2) - half))
            }
        }
        return out
    }
}
