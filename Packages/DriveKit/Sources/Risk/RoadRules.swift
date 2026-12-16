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
    /// Of all its sightings, the sideways position (m, positive right of the camera) closest to
    /// where signs for our road stand (`RoadTracker.Config.ourSide`).
    public var lateral: Double?
    /// Mean box width over height (pixels) of its sightings: about 1 for a STOP sign facing us,
    /// less for one turned towards a side road.
    public var aspect: Double? = nil
}

/// The traffic light that applies to the car: roughly ahead, state confirmed over two frames.
public struct RelevantLight: Sendable, Codable, Equatable {
    public var state: LightState
    public var distance: Double?
    public var since: Double
    public var x: Double, y: Double, w: Double, h: Double
    /// Its arrow, when it could be read.
    public var arrow: LightArrow?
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
    /// When a green traffic light ahead was last confirmed. At a junction or crossing run by a light
    /// showing green, the STOP sign or crossing there needs no reminder (the sign is for when the light
    /// is off or flashing amber; on red the red-light rule warns).
    public var greenLightSeen: Double?
    /// When a green light ahead was last seen, more loosely than `greenLightSeen` (weaker detections,
    /// no vote against reds). A STOP sign at a junction run by lights applies only when they are off
    /// or flashing amber, so a green there means no STOP reminder.
    public var junctionLightSeen: Double?

    public init(speedLimit: Int? = nil, limitAssumed: Bool = false, limitSince: Double? = nil,
                roadType: RoadType? = nil, signs: [SeenSign] = [], light: RelevantLight? = nil,
                stopSignSeen: Double? = nil, greenLightSeen: Double? = nil, junctionLightSeen: Double? = nil) {
        self.speedLimit = speedLimit
        self.limitAssumed = limitAssumed
        self.limitSince = limitSince
        self.roadType = roadType
        self.signs = signs
        self.light = light
        self.stopSignSeen = stopSignSeen
        self.greenLightSeen = greenLightSeen
        self.junctionLightSeen = junctionLightSeen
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
        /// A speed limit read from a sign ends at the next junction (Código da Estrada): turning
        /// this much (rad) within `junctionWindow` seconds after the sign counts as one. On the
        /// 12 Dec drive a 30 read in town was still applied 18 minutes later.
        public var junctionTurn = 60 * Double.pi / 180
        public var junctionWindow = 20.0
        /// On a fast road, a limit this far (km/h) below our speed, read above `exitMinSpeed`, is
        /// usually for an exit slip road (on the 13 Dec motorway stretch, 60/40 and 70/50 pairs
        /// for every exit). It applies only if the car slows to within `exitSlowTo` of it in
        /// `exitWatch` seconds after the sign; otherwise it is dropped.
        /// Signs for our road stand this far (m) right of the camera, or just left of it. STOP
        /// signs further out are for a side street or the far side of a junction: 12 of the 18
        /// false STOP alerts on the first four drives; the 6 real ones came within 1.2–5.1 m.
        public var ourSide = -2.0...6.0
        /// A STOP sign whose mean box aspect (width / height, pixels) is below this is turned away
        /// towards a side road, and is not ours (see `RoadRules.Config.stopMinAspect`).
        public var stopMinAspect = 0.85
        /// A limit sign with a wide plate under it in at least `plateShare` of its readings (and
        /// `plateMin` of them) is not applied: the plate makes it someone else's (an exit's arrow, a
        /// lorry symbol) or for later (a distance). On the first drives 6 of 12 false speeding alerts
        /// came from such signs; the real ones had none. A square plate the sign's width is a blue
        /// minimum-speed disc and doesn't count.
        /// A posted limit ends at the next junction: this far (m) past a yield or STOP sign on our
        /// side, as after a turn (13 Dec: a 30 before a yield was kept for 20 s after it).
        public var junctionPast = 30.0
        /// Junction signs count this far (m) right of the camera: wider than `ourSide`, as ending a
        /// limit by mistake only falls back to the road type's default.
        public var junctionSide = -2.0...10.0
        public var plateAspect = 1.4
        public var plateWidth = 0.6...1.3
        public var plateShare = 0.5
        public var plateMin = 2
        /// A limit sign that lowers the limit counts only this far (m) right of the camera (or just left
        /// of it); further out it is for an exit, a slip road or a side road. On the drives to 15 Dec
        /// the false speeding alerts left came from lower limits at 7–13 m; the real ones 2–5 m.
        /// Raises apply from anywhere (missing one would itself give false speeding alerts).
        public var lowerLimitSide = -2.0...6.0
        public var exitDrop = 30.0
        public var exitMinSpeed = 70.0
        public var exitSlowTo = 20.0
        public var exitWatch = 8.0
        public var minLightP = 0.6
        /// Detector confidence that it is a traffic light at all (signs and tail lights score low).
        public var minLightDetector = 0.5
        /// Lights must be in this horizontal band of the image to apply to us.
        public var lightBand = 0.22...0.78
        /// At night a light's bottom edge must be at least this far (m) above the horizon line, with no
        /// allowance for slopes. Blurred tail lights of cars ahead read as red lights with boxes so big
        /// that they seem near and a little above it: 0.1–0.2 m on the 10 Dec drive (2 false alerts);
        /// the real red lights by day were 3–4 m up (once 0.2 m, on a slope).
        public var nightLightAbove = 1.0
        public var lightHold = 1.0
        /// Turning this much (degrees) in `lightTurnWindow` s means we are already in the junction:
        /// the red lights then in view are for the road we turn into (2 of the false red-light
        /// alerts on the first drives; the real ones turned at most 5°).
        public var lightTurn = 10.0
        public var lightTurnWindow = 3.0
        /// Green readings ahead outnumbering red ones this much over `lightVoteWindow` (and at
        /// least `greenVotes` of them): the red is another lane's (12 Dec: 58 green, 13 red).
        public var greenOverRed = 2.0
        public var greenVotes = 5
        public var lightVoteWindow = 1.5
        /// Green lights ahead seen this often (`junctionLightReadings` readings within
        /// `lightVoteWindow` s, at least `minLightP` sure, in `lightBand`) with a detector score of at
        /// least `junctionLightDetector` mark a junction run by lights (`RoadState.junctionLightSeen`),
        /// whatever reds are also seen (10 Dec, 990 s: another lane's red always in view). Looser than
        /// `minLightDetector`: lights far ahead score 0.25–0.35 (10 Dec, 263 s). Green only: at real
        /// STOPs the detector reads red at the sign (12 Dec 2123 s) or green turning amber (2277 s): as
        /// many amber readings forget the green.
        public var junctionLightDetector = 0.25
        public var junctionLightReadings = 3
        /// Arrow confidence below which the arrow counts as unknown.
        public var minArrowP = 0.7
        /// Confident readings of the same arrow after which the light keeps it through unsure frames.
        public var arrowConfirmations = 2
        /// A light read as a turn arrow this many times, at least `minTurnHintP` sure, and more than
        /// `turnOverDisc` times as often as surely as a full disc, is a turn arrow. Small turn arrows far off often read as an unsure
        /// disc (3 false red-light alerts on 13 Dec); real red discs read surely as discs.
        public var turnHints = 3
        public var minTurnHintP = 0.3
        public var turnOverDisc = 3
        /// A light with at least this share of the biggest one's area stands at the same junction.
        public var sameJunctionArea = 0.4
        /// Red and green side by side with arrows still unreadable: wait while stopping needs less
        /// than this (m/s²) and the light is beyond this distance (m), then assume the red is ours.
        public var undecidedDecel = 2.5
        public var undecidedDistance = 35.0
        public init() {}
    }

    struct Candidate: Sendable {
        var cls: SignClass
        var count: Int
        var last: Double
        var cx: Double, cy: Double
        var confirmedID: Int?
        /// Readings with a wide plate under the sign (see `Config.plateAspect`).
        var plated = 0
        var aspectSum = 0.0
        var aspect: Double { aspectSum / Double(max(count, 1)) }
    }

    public var config: Config
    private var candidates: [Candidate] = []
    private var state = RoadState()
    private var nextID = 1
    private var lastLight: (state: LightState, t: Double)?
    /// When a light for going straight on was last seen; until it expires, turn arrows don't count.
    private var lastMainLight: Double?
    /// Since when, and last when, only turn arrows were seen.
    private var turnOnly: (since: Double, last: Double)?
    /// Confident arrow readings of the lights in view, to carry them over unsure frames.
    private var arrowReadings: [ArrowReading] = []
    /// Unsure turn-arrow readings of the lights in view (see `Config.turnHints`).
    private var turnHints: [TurnHint] = []
    /// This frame's lights whose turn arrow comes only from those hints.
    private var hintedNow: [LightDetection] = []

    private struct TurnHint {
        var arrow: LightArrow
        var hits: Int
        var sureDiscs: Int
        var t: Double
        var cx: Double, cy: Double
    }

    private struct ArrowReading {
        var arrow: LightArrow
        var state: LightState
        var count: Int
        var t: Double
        var cx: Double, cy: Double
    }

    /// A sign that changes the limit applies where it stands: kept here until the car has driven
    /// the sign's distance.
    private var pending: (cls: SignClass, remaining: Double, id: Int?)?
    /// Plated and total readings of each confirmed limit sign, by `SeenSign.id`.
    private var plates: [Int: (plated: Int, seen: Int)] = [:]
    /// Distance (m) left to a junction whose yield or STOP sign we saw on our side.
    private var junctionAhead: Double?
    private var lastUpdate: Double?
    /// Heading turned since the start (rad, from the yaw rate) over the last `junctionWindow`.
    private var headings: [(t: Double, h: Double)] = []
    /// Red and green readings ahead, for `Config.greenOverRed`.
    private var lightVotes: [(t: Double, state: LightState)] = []
    private var junctionLights: [(t: Double, state: LightState)] = []
    private var night = false
    /// A much lower limit passed at speed, waiting for the car to slow (see `Config.exitDrop`).
    private var provisional: (limit: Int, t: Double)?
    /// Signs from the latest run of the sign models (a few times a second).
    private var recentSigns: (t: Double, signs: [SignDetection]) = (-.infinity, [])

    public init(config: Config = Config()) {
        self.config = config
    }

    /// Forgets signs and lights but keeps the speed limit (a seek or detector restart doesn't
    /// change the road's limit).
    public mutating func reset() {
        candidates = []
        state.signs = []
        state.light = nil
        state.greenLightSeen = nil
        state.junctionLightSeen = nil
        lastLight = nil
        lastMainLight = nil
        turnOnly = nil
        arrowReadings = []
        turnHints = []
        pending = nil
        plates = [:]
        junctionAhead = nil
        lastUpdate = nil
        headings = []
        lightVotes = []
        junctionLights = []
        provisional = nil
        recentSigns = (-.infinity, [])
    }

    /// Full reset, including the limit (new drive).
    public mutating func clear() {
        reset()
        state = RoadState()
    }

    /// - Parameters:
    ///   - speed: ego speed (m/s), to apply limit raises where the sign stands; without it they
    ///     apply when read.
    ///   - horizon: image row of the horizon (normalised), to tell lights from tail lights.
    ///   - yawRate: ego yaw rate (rad/s), to end a read speed limit at the next junction.
    ///   - daylight: false at night, when lights must stand higher (see `Config.nightLightAbove`).
    public mutating func update(_ road: RoadFrame?, t: Double, intrinsics k: CameraIntrinsics,
                                speed: Double? = nil, horizon: Double? = nil, yawRate: Double? = nil,
                                daylight: Bool? = nil) -> RoadState {
        let c = config
        night = daylight == false
        if let yawRate { trackTurns(yawRate, t: t) }
        if let j = junctionAhead, let last = lastUpdate, t > last {
            let left = j - max(0, speed ?? 0) * (t - last)
            if left <= 0 || speed == nil {
                junctionAhead = nil
                if state.speedLimit != nil, !state.limitAssumed {
                    setLimit(state.roadType?.defaultLimit, assumed: true, t: t)
                }
            } else {
                junctionAhead = left
            }
        }
        if let p = pending, let last = lastUpdate, t > last {
            let left = p.remaining - max(0, speed ?? 0) * (t - last)
            if left <= 0 || speed == nil {
                pending = nil
                let kmh = (speed ?? 0) * 3.6
                let lateral = p.id.flatMap { id in state.signs.first { $0.id == id } }?.lateral
                let lowers = p.cls.speedLimit.map { v in state.speedLimit.map { v < $0 } ?? true } ?? false
                if let id = p.id, let pl = plates[id], pl.plated >= c.plateMin,
                   Double(pl.plated) >= c.plateShare * Double(pl.seen) {
                    // Someone else's limit: not applied.
                } else if lowers, let lateral, !c.lowerLimitSide.contains(lateral) {
                    // A lower limit standing off our road: an exit's or a side road's.
                } else if let v = p.cls.speedLimit, speed != nil, kmh >= c.exitMinSpeed, kmh - Double(v) >= c.exitDrop {
                    provisional = (v, t)
                } else {
                    apply(p.cls, t: t)
                }
            } else {
                pending = (p.cls, left, p.id)
            }
        }
        if let p = provisional {
            if let speed, speed * 3.6 <= Double(p.limit) + c.exitSlowTo {
                provisional = nil
                setLimit(p.limit, assumed: false, t: t)
            } else if t - p.t > c.exitWatch || t < p.t {
                provisional = nil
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
            cand.aspectSum += s.w * Double(k.width) / max(s.h * Double(k.height), 1e-6)
            if s.cls.speedLimit != nil, hasPlate(s, among: road?.signs ?? [], intrinsics: k) { cand.plated += 1 }
            cand.last = t
            cand.cx = cx
            cand.cy = cy
            let distance = s.distance(intrinsics: k)
            let lateral = distance.map { (cx - k.cx / Double(k.width)) * Double(k.width) * $0 / k.fx }
            if let id = cand.confirmedID { plates[id] = plates[id].map { _ in (cand.plated, cand.count) } }
            if let id = cand.confirmedID, let i = state.signs.firstIndex(where: { $0.id == id }) {
                state.signs[i].lastSeen = t
                state.signs[i].distance = distance
                state.signs[i].lateral = closerToOurSide(state.signs[i].lateral, lateral)
                state.signs[i].aspect = cand.aspect
                if s.cls == .stop, onOurSide(state.signs[i].lateral), cand.aspect >= c.stopMinAspect { state.stopSignSeen = t }
                (state.signs[i].x, state.signs[i].y, state.signs[i].w, state.signs[i].h) = (s.x, s.y, s.w, s.h)
            } else if cand.confirmedID == nil, cand.count >= c.confirmations,
                      let i = state.signs.firstIndex(where: { $0.cls == s.cls }) {
                // Same class still on display: the same sign whose candidate was dropped (a gap
                // over `maxGap` with slow road models, or a jump near the image edge). Keep one
                // entry and don't apply it twice.
                cand.confirmedID = state.signs[i].id
                state.signs[i].lastSeen = t
                state.signs[i].distance = distance
                state.signs[i].lateral = closerToOurSide(state.signs[i].lateral, lateral)
                state.signs[i].aspect = cand.aspect
                (state.signs[i].x, state.signs[i].y, state.signs[i].w, state.signs[i].h) = (s.x, s.y, s.w, s.h)
            } else if cand.confirmedID == nil, cand.count >= c.confirmations {
                let seen = SeenSign(id: nextID, cls: s.cls, confirmed: t, lastSeen: t, distance: distance,
                                    x: s.x, y: s.y, w: s.w, h: s.h, lateral: lateral, aspect: cand.aspect)
                if s.cls == .stop, onOurSide(lateral), cand.aspect >= c.stopMinAspect { state.stopSignSeen = t }
                if s.cls == .stop || s.cls == .yield, c.junctionSide.contains(lateral ?? 0), speed != nil,
                   let d = distance {
                    junctionAhead = min(junctionAhead ?? .infinity, d + c.junctionPast)
                }
                nextID += 1
                cand.confirmedID = seen.id
                state.signs.insert(seen, at: 0)
                if s.cls.speedLimit != nil { plates[seen.id] = (cand.plated, cand.count) }
                if changesLimit(s.cls), speed != nil, let d = distance {
                    pending = (s.cls, max(0, d - 2), seen.id)
                } else {
                    apply(s.cls, t: t)
                }
            }
            if let m = match { candidates[m] = cand } else { candidates.append(cand) }
        }

        if let signs = road?.signs, !signs.isEmpty { recentSigns = (t, signs) }
        if t - recentSigns.t > 0.5 || t < recentSigns.t { recentSigns.signs = [] }
        recordTurnHints(road?.lights ?? [], t: t, intrinsics: k)
        junctionLights.removeAll { t - $0.t > c.lightVoteWindow || $0.t > t }
        for l in road?.lights ?? [] where (l.state == .green || l.state == .yellow) && l.p >= c.minLightP
            && c.lightBand.contains(l.x + l.w / 2)
            && isTrafficLight(l, horizon: horizon, intrinsics: k, minDetector: c.junctionLightDetector) {
            junctionLights.append((t, l.state))
        }
        // Amber after the green: the lights turn (or flash), so the STOP may apply again.
        if junctionLights.filter({ $0.state == .yellow }).count >= c.junctionLightReadings {
            state.junctionLightSeen = nil
        } else if junctionLights.filter({ $0.state == .green }).count >= c.junctionLightReadings {
            state.junctionLightSeen = t
        }
        let lights = (road?.lights ?? []).filter { isTrafficLight($0, horizon: horizon, intrinsics: k) }
        lightVotes.removeAll { t - $0.t > c.lightVoteWindow || $0.t > t }
        for l in lights where l.p >= c.minLightP && c.lightBand.contains(l.x + l.w / 2)
            && (l.state == .red || l.state == .green) {
            lightVotes.append((t, l.state))
        }
        var pick = relevantLight(lights, t: t, intrinsics: k, speed: speed)
        if pick?.state == .red {
            let greens = lightVotes.filter { $0.state == .green }.count
            let reds = lightVotes.count - greens
            let outvoted = greens >= c.greenVotes && Double(greens) > c.greenOverRed * Double(reds)
            if outvoted || turned(within: c.lightTurnWindow, t: t) >= c.lightTurn { pick = nil }
        }
        // Mostly green ahead: a green light runs the junction (no STOP or crossing reminders),
        // even when the nearest light picked is another lane's red.
        let greens = lightVotes.filter { $0.state == .green }.count
        if greens >= c.greenVotes, Double(greens) > c.greenOverRed * Double(lightVotes.count - greens) {
            state.greenLightSeen = t
        }
        if let l = pick {
            if let last = lastLight, last.state == l.state, t - last.t <= 0.5 {
                let since = state.light?.state == l.state ? state.light!.since : t
                state.light = RelevantLight(state: l.state, distance: l.distance(intrinsics: k), since: since,
                                            x: l.x, y: l.y, w: l.w, h: l.h, arrow: arrow(l))
            }
            lastLight = (l.state, t)
        } else if let last = lastLight, t - last.t > c.lightHold {
            state.light = nil
            lastLight = nil
        }
        if state.light?.state == .green { state.greenLightSeen = t }
        return state
    }

    /// Rejects what the detector takes for a light: weak detections, road signs, and lamps too low
    /// to be a traffic light (tail lights, reflections).
    func isTrafficLight(_ l: LightDetection, horizon: Double?, intrinsics k: CameraIntrinsics,
                        minDetector: Double? = nil) -> Bool {
        if let pd = l.pd, pd < (minDetector ?? config.minLightDetector) { return false }
        let cx = l.x + l.w / 2, cy = l.y + l.h / 2
        // The sign model knows signs better: it wins unless the detector is clearly surer.
        if recentSigns.signs.contains(where: { s in
            s.pd + 0.1 > (l.pd ?? 0) && abs(s.x + s.w / 2 - cx) < (s.w + l.w) / 2 && abs(s.y + s.h / 2 - cy) < (s.h + l.h) / 2
        }) { return false }
        guard let horizon, let d = l.distance(intrinsics: k) else { return true }
        // Lights hang at least 2 m above the road, so their bottom edge is well above the camera
        // (and the horizon). The allowance for slopes grows with distance.
        let above = (horizon - (l.y + l.h)) * Double(k.height) * d / k.fy
        return above > (night ? config.nightLightAbove : 0.4 - 0.02 * d)
    }

    /// The light's arrow, if it was read with enough confidence.
    private func arrow(_ l: LightDetection) -> LightArrow? {
        (l.arrowP ?? 0) >= config.minArrowP ? l.arrow : nil
    }

    /// Gives lights whose arrow is unsure in this frame the one read confidently just before.
    private mutating func withRememberedArrows(_ lights: [LightDetection], t: Double,
                                               intrinsics k: CameraIntrinsics) -> [LightDetection] {
        arrowReadings.removeAll { t - $0.t > config.lightHold || t < $0.t }
        hintedNow = []
        return lights.map { l in
            let cx = (l.x + l.w / 2) * Double(k.width), cy = (l.y + l.h / 2) * Double(k.height)
            // Lights in a pair stand about half a housing apart, so "the same light" must be closer.
            let reach = 0.35 * l.h * Double(k.height)
            func shift(_ r: ArrowReading) -> Double { hypot(r.cx - cx, r.cy - cy) }
            let match = arrowReadings.indices
                .filter { arrowReadings[$0].state == l.state && shift(arrowReadings[$0]) <= reach }
                .min { shift(arrowReadings[$0]) < shift(arrowReadings[$1]) }
            let hinted = turnHint(for: l, cx: cx, cy: cy, imageHeight: Double(k.height))
            if let sure = arrow(l) {
                let count = match.map { arrowReadings[$0].arrow == sure ? arrowReadings[$0].count : 0 } ?? 0
                let reading = ArrowReading(arrow: sure, state: l.state, count: count + 1, t: t, cx: cx, cy: cy)
                if let m = match { arrowReadings[m] = reading } else { arrowReadings.append(reading) }
                return l
            }
            guard let m = match, arrowReadings[m].count >= config.arrowConfirmations else {
                guard let hinted else { return l }
                var known = l
                (known.arrow, known.arrowP) = (hinted, config.minArrowP)
                hintedNow.append(known)
                return known
            }
            // Follow the light as it moves, but let the reading expire.
            (arrowReadings[m].cx, arrowReadings[m].cy) = (cx, cy)
            var known = l
            (known.arrow, known.arrowP) = (arrowReadings[m].arrow, config.minArrowP)
            return known
        }
    }

    /// Records every light's arrow reading this frame, including lights the filter drops (the
    /// detector is often unsure of the same housing a few frames earlier).
    private mutating func recordTurnHints(_ lights: [LightDetection], t: Double, intrinsics k: CameraIntrinsics) {
        let c = config
        turnHints.removeAll { t - $0.t > c.lightHold || t < $0.t }
        for l in lights where l.state != .off {
            let cx = (l.x + l.w / 2) * Double(k.width), cy = (l.y + l.h / 2) * Double(k.height)
            let p = l.arrowP ?? 0
            let turn = l.arrow?.isTurnOnly == true && p >= c.minTurnHintP ? l.arrow : nil
            let sureDisc = l.arrow == .circle && p >= c.minArrowP
            let m = hintIndex(cx: cx, cy: cy, h: l.h * Double(k.height))
            guard turn != nil || m != nil else { continue }
            var h = m.map { turnHints[$0] } ?? TurnHint(arrow: turn!, hits: 0, sureDiscs: 0, t: t, cx: cx, cy: cy)
            if let turn {
                h.hits = turn == h.arrow ? h.hits + 1 : 1
                (h.arrow, h.t) = (turn, t)
            }
            if sureDisc { h.sureDiscs += 1 }
            (h.cx, h.cy) = (cx, cy)
            if let m { turnHints[m] = h } else { turnHints.append(h) }
        }
    }

    /// The nearest hint within reach, matched by place only (the same housing may change colour).
    private func hintIndex(cx: Double, cy: Double, h: Double) -> Int? {
        func shift(_ x: TurnHint) -> Double { hypot(x.cx - cx, x.cy - cy) }
        return turnHints.indices.filter { shift(turnHints[$0]) <= 0.6 * h }.min { shift(turnHints[$0]) < shift(turnHints[$1]) }
    }

    /// The turn arrow this light has shown often enough (unsure each time), far more often than it
    /// surely showed a disc.
    private func turnHint(for l: LightDetection, cx: Double, cy: Double, imageHeight: Double) -> LightArrow? {
        guard let m = hintIndex(cx: cx, cy: cy, h: l.h * imageHeight) else { return nil }
        let h = turnHints[m]
        return h.hits >= config.turnHints && h.hits > config.turnOverDisc * h.sureDiscs ? h.arrow : nil
    }

    /// The light that applies to a car going straight on: in the central band, the biggest
    /// (nearest) one that isn't a turn arrow. We don't know the driver's route, so turn arrows
    /// only count when no other light shows up for `lightHold`.
    private mutating func relevantLight(_ all: [LightDetection], t: Double, intrinsics k: CameraIntrinsics,
                                        speed: Double?) -> LightDetection? {
        let c = config
        if let m = lastMainLight, t - m > c.lightHold || t < m { lastMainLight = nil }
        if let o = turnOnly, t - o.last > c.lightHold || t < o.last { turnOnly = nil }
        let lights = withRememberedArrows(all, t: t, intrinsics: k).filter { $0.p >= c.minLightP && $0.state != .off && c.lightBand.contains($0.x + $0.w / 2) }
        let main = lights.filter { !(arrow($0)?.isTurnOnly ?? false) }
        if main.isEmpty {
            // A turn arrow on its own counts (we may be turning), unless it was never read surely.
            guard !lights.isEmpty, !lights.allSatisfy({ hintedNow.contains($0) }) else { return nil }
            turnOnly = (turnOnly?.since ?? t, t)
            // The main light may be missed for a few frames, or be found a little after the arrow.
            guard lastMainLight == nil, let o = turnOnly, t - o.since >= c.lightHold else { return nil }
        } else {
            lastMainLight = t
            turnOnly = nil
        }
        let pool = main.isEmpty ? lights : main
        func area(_ l: LightDetection) -> Double { l.w * l.h }
        guard let best = pool.max(by: { area($0) < area($1) }) else { return nil }
        let junction = pool.filter { area($0) >= c.sameJunctionArea * area(best) }
        guard let red = junction.filter({ $0.state == .red }).max(by: { area($0) < area($1) }),
              junction.contains(where: { $0.state == .green }) else { return best }
        // A green straight-on arrow is for us whatever the red disc beside it says (that one is
        // for turning traffic).
        if let go = junction.first(where: { $0.state == .green && arrow($0).map(\.allowsStraight) == true }) {
            return go
        }
        // Red and green together: one of them is probably for another direction. While its arrow
        // can't be read and there is still room for a gentle stop, wait; after that, take the red.
        if junction.contains(where: { arrow($0) == nil }), let d = red.distance(intrinsics: k) {
            let v = speed ?? 0
            if d > max(c.undecidedDistance, v * v / (2 * c.undecidedDecel) + 5) { return nil }
        }
        return red
    }

    /// Does this sign set or end a limit? Those apply at the sign, not when read: a raise isn't
    /// yet allowed, and a lower limit leaves time to slow down until the sign (12 of the false
    /// speeding alerts on the first drives came ~3 s after reading a lower limit).
    private func changesLimit(_ cls: SignClass) -> Bool {
        cls.speedLimit != nil || cls == .endSpeedLimit || cls == .endAllRestrictions || RoadType(sign: cls) != nil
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
        }
    }

    /// Is there a wide plate (an arrow, distance or vehicle plate) right under this sign?
    func hasPlate(_ s: SignDetection, among signs: [SignDetection], intrinsics k: CameraIntrinsics) -> Bool {
        let c = config
        return signs.contains { o in
            guard o.cls == .other, o.h > 0, s.w > 0 else { return false }
            let overlap = min(s.x + s.w, o.x + o.w) - max(s.x, o.x)
            let gap = o.y - (s.y + s.h)
            let aspect = o.w * Double(k.width) / (o.h * Double(k.height))
            return overlap > 0.5 * min(s.w, o.w) && gap >= -0.3 * s.h && gap <= 1.2 * s.h
                && aspect >= c.plateAspect && c.plateWidth.contains(o.w / s.w)
        }
    }

    /// Is a sign at this sideways position (m) one for our road? Unknown counts as yes.
    func onOurSide(_ lateral: Double?) -> Bool {
        lateral.map { config.ourSide.contains($0) } ?? true
    }

    /// Of two sideways positions, the one closer to where our road's signs stand.
    private func closerToOurSide(_ a: Double?, _ b: Double?) -> Double? {
        guard let a, let b else { return a ?? b }
        func off(_ x: Double) -> Double { max(0, config.ourSide.lowerBound - x, x - config.ourSide.upperBound) }
        return off(b) < off(a) ? b : a
    }

    /// Integrates the heading and ends a sign's limit once the car has turned at a junction after it.
    private mutating func trackTurns(_ yawRate: Double, t: Double) {
        let c = config
        if let last = headings.last, t > last.t {
            headings.append((t, last.h + yawRate * min(t - last.t, 0.5)))
        } else if headings.isEmpty || t < headings[headings.count - 1].t {
            headings = [(t, 0)]
        }
        headings.removeAll { t - $0.t > c.junctionWindow }
        guard let since = state.limitSince, state.speedLimit != nil, !state.limitAssumed,
              let now = headings.last else { return }
        let turned = headings.filter { $0.t >= since }.map { abs(now.h - $0.h) }.max() ?? 0
        if turned >= c.junctionTurn {
            setLimit(state.roadType?.defaultLimit, assumed: true, t: t)
        }
    }

    /// Heading change (degrees) over the last `window` seconds, from the yaw rate.
    private func turned(within window: Double, t: Double) -> Double {
        guard let now = headings.last else { return 0 }
        let recent = headings.filter { t - $0.t <= window }
        return (recent.map { abs(now.h - $0.h) }.max() ?? 0) * 180 / .pi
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
        /// Tolerance over the limit before it counts: max(absolute, relative × limit), km/h. The
        /// Portuguese radar margin (7 km/h up to 100, 7 % above): with 3 km/h / 5 %, 13 of the 32 labelled
        /// speeding alerts on the five drives to 15 Dec were false still, most 3–8 km/h over, and the
        /// real ones 11+; with this, 8 (no real one lost).
        public var speedingAbsolute = 7.0
        public var speedingRelative = 0.07
        /// Over by this much (km/h) is a Warning, not a Caution.
        public var speedingWarning = 20.0
        /// Over an assumed limit (from the road type, no sign seen) this much (km/h) is needed: the
        /// real limit may well be higher (13 Dec: 54 in an assumed 50 marked false).
        public var speedingAssumed = 10.0
        /// Red light: deceleration needed to stop before it that counts (m/s²), speeds and range.
        public var redLightDecel = 1.5
        public var redLightMinSpeed = 20 / 3.6
        public var redLightMaxDistance = 80.0
        /// Needing more than this (m/s²) means the line is already under the car: too late to warn.
        public var redLightTooLate = 9.0
        /// STOP and crossing signs: approach speed that warrants a reminder (m/s).
        public var stopSpeed = 30 / 3.6
        /// STOP signs farther than this (m) don't remind yet: the junction's traffic light usually
        /// comes into view later, and a green one cancels the reminder (3 of the false STOP
        /// reminders on the first drives came from signs 52–58 m away, the light then green).
        public var stopMaxDistance = 45.0
        /// Paint wider than this (m) taken for a crossing, with no crossing sign, isn't one: lane
        /// arrows and dashes lined up across a multi-lane road (all 7 false painted-crossing
        /// reminders on the first drives were 8.3–11.7 m wide; real ones without a sign ≤ 7.2 m).
        public var crossingMaxWidth = 8.0
        /// Crossings found only by the zebra-stripe finder (`MarkingExtractor` gives them p 0.6; the
        /// tracker averages sightings) remind only with a crossing sign confirmed: on the five drives to
        /// 15 Dec, 18 of the 27 false painted-crossing reminders were these, mostly at 55–85 km/h.
        public var crossingStripesOnly = 0.65
        /// A STOP sign counts only when it stood this far (m) right of the camera, or just left of
        /// it (as `RoadTracker.Config.ourSide`, which gates the STOP-line reminder).
        public var stopSide = -2.0...6.0
        /// STOP signs turned away from us (mean box aspect below this) are for a side road: on the
        /// five drives to 15 Dec, false STOP reminders had median aspects 0.61–0.91, real ones
        /// 0.94–1.10 (one 0.75; tracked over all its sightings it stays above 0.87). 0.85: false STOP
        /// reminders 11 → 5 of 27, real all kept; 0.9 would leave 2 but lose that real one.
        public var stopMinAspect = 0.85
        public var crossingSpeed = 50 / 3.6
        /// Crossings and stop lines seen on the road: reminder when this close in time (s) and
        /// above this speed; a STOP's line counts for this long after the sign (s).
        public var crossingTime = 4.0
        /// No reminder for a painted crossing reached in less than this (s), usually one confirmed late:
        /// too late to help. On the drives to 15 Dec, 12 came 0.01–0.42 s before (4 labelled false); most useful
        /// ones come about 1 s before (7–11 m at 30–35 km/h), so 1 s would lose them.
        public var crossingMinTime = 0.5
        public var crossingMarkingSpeed = 30 / 3.6
        public var stopLineSignWindow = 12.0
        /// No STOP or crossing reminder this long (s) after a green light ahead: the light rules there.
        /// On the first three drives, 8 reminders came where the light was green (reviewed 12 Dec).
        public var greenLightWindow = 8.0
        /// Stopping at a STOP line needs at least this deceleration (m/s²) to warrant a reminder.
        public var stopLineDecel = 1.2
        /// Lane departure: speed, line distance from the car's side (m), drift speed (m/s).
        public var laneMinSpeed = 60 / 3.6
        public var laneMargin = 0.1
        public var laneDrift = 0.25
        /// No lane-departure alert while the car turns faster than this (rad/s: a curve or a lane change
        /// steered on purpose; a drift barely turns) or when the lane read is implausibly narrow or wide
        /// (lines misread). On the five drives to 15 Dec, 10 of the 11 false alerts were one or the other.
        public var laneMaxYawRate = 0.03
        public var laneWidth = 2.8...4.6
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
            let tolerance = road.limitAssumed ? c.speedingAssumed : max(c.speedingAbsolute, c.speedingRelative * Double(limit))
            if over > tolerance {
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
            // Already braking hard enough to stop: the driver has seen it.
            let stopping = w.ego.accel.map { -$0 > 1 && -$0 > needed } ?? false
            if needed >= c.redLightDecel, needed < c.redLightTooLate, !stopping {
                out.append(hazard(.redLight, needed > 5 ? .critical : .warning, distance: gap, needed))
            }
        }

        // STOP: its stop line when seen (the distance to stop at), else the sign. Neither STOP nor
        // crossing reminders where a green light runs the junction.
        let green = road.greenLightSeen.map { w.t - $0 >= 0 && w.t - $0 < c.greenLightWindow } ?? false
        // A green light seen, even weakly or among reds, runs the junction: no STOP reminder.
        let lit = road.junctionLightSeen.map { w.t - $0 >= 0 && w.t - $0 < c.greenLightWindow } ?? false
        var stopHazard = green || lit
        if !stopHazard, let seen = road.stopSignSeen, w.t - seen < c.stopLineSignWindow, let line = lines.first {
            let gap = max(0.5, line.near - car.cameraBehindBumper)
            let needed = v * v / (2 * gap)
            if needed >= c.stopLineDecel {
                out.append(hazard(.stopAhead, needed > 5 ? .warning : .caution, distance: gap, needed))
            }
            stopHazard = true
        }
        // A crossing painted ahead, reached within a few seconds.
        var crossingHazard = green
        let crossingSign = road.signs.contains { $0.cls == .pedestrianCrossing || $0.cls == .children }
        if !green, let x = crossings.first, v >= c.crossingMarkingSpeed, (x.near - car.cameraBehindBumper) / v < c.crossingTime,
           (x.near - car.cameraBehindBumper) / v >= c.crossingMinTime,
           crossingSign || (x.right - x.left < c.crossingMaxWidth && x.p >= c.crossingStripesOnly) {
            out.append(hazard(.crossingAhead, .info, distance: x.near - car.cameraBehindBumper, v * 3.6))
            crossingHazard = true
        }
        for s in road.signs where w.t - s.lastSeen < 1.5 {
            switch s.cls {
            case .stop where !stopHazard && v >= c.stopSpeed && (s.distance ?? 0) < c.stopMaxDistance
                && c.stopSide.contains(s.lateral ?? 0) && (s.aspect ?? 1) >= c.stopMinAspect:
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

        if let lanes = w.lanes, v >= c.laneMinSpeed, abs(w.ego.yawRate) < c.laneMaxYawRate,
           lanes.width.map({ c.laneWidth.contains($0) }) ?? true {
            let half = car.width / 2, middle = w.path.offset
            // Distance from each side of the car to its line, near the front wheels.
            if let l = lanes.left, middle - half - l.x(at: 2) < c.laneMargin, lanes.lateralSpeed < -c.laneDrift {
                out.append(hazard(.laneDeparture, .caution, side: .left, middle - half - l.x(at: 2)))
            }
            if let r = lanes.right, r.x(at: 2) - middle - half < c.laneMargin, lanes.lateralSpeed > c.laneDrift {
                out.append(hazard(.laneDeparture, .caution, side: .right, r.x(at: 2) - middle - half))
            }
        }
        return out
    }
}
