import DriveCore
import Foundation
import WorldModel

/// Alert levels (docs/03-architecture.md §3.7): Info is silent, Caution visual, Warning adds a
/// tone, Critical adds voice.
public enum AlertLevel: Int, Sendable, Codable, Comparable, CaseIterable, CustomStringConvertible {
    case info = 1, caution, warning, critical
    public static func < (a: AlertLevel, b: AlertLevel) -> Bool { a.rawValue < b.rawValue }

    public var description: String {
        switch self {
        case .info: "info"
        case .caution: "caution"
        case .warning: "warning"
        case .critical: "critical"
        }
    }

    // Written as text in alerts.jsonl ("warning"), compared by rank in code.
    public init(from decoder: Decoder) throws {
        let name = try decoder.singleValueContainer().decode(String.self)
        guard let level = Self.allCases.first(where: { $0.description == name }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "level \(name)"))
        }
        self = level
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

public enum HazardKind: String, Sendable, Codable, CaseIterable {
    /// Object in the path, time to collision under ~2.5 s.
    case forwardCollision = "fcw"
    /// Object in the path, time to collision under ~1.4 s, or a hard stop needed.
    case brakeNow = "brake"
    /// Following too closely for the speed.
    case shortHeadway = "headway"
    /// The car ahead is slowing sharply.
    case leadBraking = "lead_braking"
    /// Driving over the last speed limit read from a sign (M3).
    case speeding
    /// A red light ahead and the car not slowing enough to stop (M3).
    case redLight = "red_light"
    /// A STOP sign ahead, approached fast (M3).
    case stopAhead = "stop_sign"
    /// Pedestrian crossing or school sign ahead at speed (M3).
    case crossingAhead = "crossing"
    /// Drifting over a lane line without slowing (M3).
    case laneDeparture = "lane_departure"
    /// A vehicle beside us, close ahead, moving into our path (M4).
    case cutIn = "cut_in"
    /// A pedestrian walking towards our path, who would be in it when we get there (M4).
    case pedestrianEntering = "pedestrian"
    /// Someone standing at the kerb of a zebra crossing we are about to reach without slowing (M4):
    /// in Portugal they may step out and we must let them cross.
    case pedestrianWaiting = "pedestrian_waiting"
    /// A cyclist ahead going our way that we are closing on and would pass with less than 1.5 m
    /// to spare (the legal minimum when overtaking a cyclist in Portugal) (M4).
    case cyclistAhead = "cyclist"
    /// An animal on or at the edge of the road ahead (M4).
    case animalOnRoad = "animal"

    /// Short pt-PT text for the alert pill and voice.
    public var text: String {
        switch self {
        case .forwardCollision: "Atenção à frente"
        case .brakeNow: "Trave!"
        case .shortHeadway: "Distância curta"
        case .leadBraking: "Carro a travar"
        case .speeding: "Acima do limite"
        case .redLight: "Sinal vermelho"
        case .stopAhead: "STOP à frente"
        case .crossingAhead: "Passadeira"
        case .laneDeparture: "Saída de faixa"
        case .cutIn: "Carro a entrar"
        case .pedestrianEntering: "Peão a atravessar"
        case .pedestrianWaiting: "Peão na passadeira"
        case .cyclistAhead: "Ciclista · 1,5 m"
        case .animalOnRoad: "Animal na estrada"
        }
    }

    /// English, for logs and the Mac tools.
    public var english: String {
        switch self {
        case .forwardCollision: "Forward collision warning"
        case .brakeNow: "Brake now"
        case .shortHeadway: "Short following distance"
        case .leadBraking: "Lead vehicle braking"
        case .speeding: "Over the speed limit"
        case .redLight: "Red light ahead"
        case .stopAhead: "Stop sign ahead"
        case .crossingAhead: "Pedestrian crossing ahead"
        case .laneDeparture: "Lane departure"
        case .cutIn: "Vehicle cutting in"
        case .pedestrianEntering: "Pedestrian entering the road"
        case .pedestrianWaiting: "Pedestrian waiting at a zebra crossing"
        case .cyclistAhead: "Cyclist ahead: pass with 1.5 m"
        case .animalOnRoad: "Animal on the road"
        }
    }
}

/// A risk found in one snapshot, before the alert engine decides whether to show it.
public struct Hazard: Sendable, Codable, Equatable {
    public var kind: HazardKind
    public var level: AlertLevel
    public var objectID: Int?
    public var cls: ObjectClass?
    public var distance: Double?
    public var ttc: Double?
    public var side: WorldObject.Side
    /// The figure that triggered the rule (TTC, headway, deceleration), for logs.
    public var value: Double
    /// About someone who is likely a child (M4).
    public var child: Bool?

    public init(kind: HazardKind, level: AlertLevel, objectID: Int?, cls: ObjectClass?, distance: Double?,
                ttc: Double?, side: WorldObject.Side, value: Double, child: Bool? = nil) {
        self.child = child
        self.kind = kind
        self.level = level
        self.objectID = objectID
        self.cls = cls
        self.distance = distance
        self.ttc = ttc
        self.side = side
        self.value = value
    }
}

/// The first hazard rules. Thresholds are starting values to be tuned on recordings
/// (docs/03-architecture.md §3.6).
public struct RiskRules: Sendable {
    public struct Config: Sendable {
        public var fcwTTC = 2.5
        public var brakeTTC = 1.4
        /// Deceleration needed to stop short of the object that counts as "brake now" (m/s²).
        public var brakeDecel = 6.0
        /// Ignore closing slower than this (m/s): creeping in queues.
        public var minClosing = 1.0
        /// Ego speed below which forward warnings are off (m/s), e.g. parking.
        public var minSpeed = 2.0
        public var headway = 1.0
        public var headwayMinSpeed = 30 / 3.6
        /// A car, van, truck or bus whose box at the measured distance is narrower than this (m) is
        /// measured too close (no car is under 1.4 m wide): no headway alert. On the drives to 15 Dec,
        /// 5 of the 6 false headway alerts came from leads 0.55–1.09 m "wide"; the real one 1.32 m.
        public var headwayMinWidth = 1.2
        /// Lead-braking alerts need a lead box at least this confident (detector score) and, like
        /// headway, a plausible width (`headwayMinWidth`). On the drives to 15 Dec, 3 of the 5 false
        /// lead-braking alerts were leads 0.74–1.06 m "wide" or scored 0.33.
        public var leadMinP = 0.5
        /// Closing acceleration (m/s², negative) that means the lead car brakes hard.
        public var leadBrakeAccel = -3.0
        public var leadBrakeMaxDistance = 50.0
        /// Closing faster than this (m/s) at a headway under `leadClosingHeadway` (s) also counts.
        public var leadClosingSpeed = 2.5
        /// The box must grow too (`WorldObject.sizeClosing`, m/s): on the first drives 5 of 8
        /// lead-braking alerts were ground-distance jumps over bumps, with the box not growing.
        public var leadSizeClosing = 1.5
        /// Brake lamps (M4) read below this probability by day mean the lead car isn't braking:
        /// a closing gap is then our own speed or box jitter. Unknown or night: no effect.
        public var leadLampOff = 0.2
        public var leadClosingHeadway = 1.5
        /// Distance uncertainty above this share of the distance makes the object too uncertain.
        public var maxRelStd = 0.35
        /// Time an object must have been tracked (s) before its closing speed is believed.
        public var minAge = 0.4
        /// An object closing this much faster (m/s) than we drive is coming towards us.
        public var oncomingMargin = 2.0
        /// Turning faster than this (rad/s) is a junction or a roundabout: where the path goes next
        /// is unknown, so vehicles don't alert (people still do).
        public var maxTurnRate = 0.2
        /// A vehicle's nearer edge must come this close to the middle of our path (m) to alert:
        /// the corridor (half the car plus a margin) is for showing what's ahead; alerts need a
        /// real overlap. Side positions are off by a few tenths of a metre at 10–20 m (phone angle,
        /// boxes that include a car's side), and in town parked cars and buses at stops sit just
        /// beside the path: on the 12 Dec drive most false "brake" alerts were those.
        public var movingGap = 0.5
        /// The same for a vehicle standing or creeping (slower than `standingSpeed`, m/s): a
        /// stopped car in our lane is straight ahead; parked cars and buses pulling in or out of a
        /// stop are beside us.
        public var standingGap = 0.2
        public var standingSpeed = 4.0
        /// Closing acceleration beyond this (m/s²) is box jitter, not a braking car.
        public var maxRealAccel = 12.0
        /// Deceleration we would need, after reacting, for a braking lead car to matter (m/s²).
        public var leadNeeded = 1.5
        /// Deceleration (m/s²) the driver would need, after reacting, for each alert. A low time
        /// to collision at low speed (queues, parking) needs little braking and is normal.
        public var fcwNeeded = 2.5
        public var brakeNeeded = 5.0
        public var fcwReaction = 1.0
        public var brakeReaction = 0.5
        /// A vehicle we are not sure is oncoming can't close much faster than we drive (m/s): more
        /// is a measuring error (it would be reversing towards us).
        public var closingOverSpeed = 0.5
        /// Something whose sideways drift takes it this far clear of our path (m, beyond the
        /// alerting gap) by the time we would reach it is passed, not hit: parked cars, buses at
        /// stops, people on the pavement, a car crossing ahead.
        public var passClearMargin = 0.3
        /// Looking no further ahead than this (s) for that.
        public var passHorizon = 3.0
        /// Cut-ins (M4): a vehicle beside our path, its near edge at most `cutInMaxGap` (m) from
        /// the middle of it (2 m: about 1 m from our car's side), no further than
        /// `cutInMaxDistance` (m), moving towards the path at `cutInRate` (m/s; `cutInSignalRate`
        /// when it signals that way) so that its near edge reaches the middle within
        /// `cutInHorizon` (s), close enough to matter: we'd reach it within `cutInHeadway` (s).
        /// On the first drives real cut-ins were 4–10 m ahead; sideways positions further away are
        /// too rough. Tuned on those drives (6 cut-ins seen on video, 2 false in 2.5 h): it alerts
        /// as the car crosses into our lane, not before; earlier cost ~10 false alerts more.
        public var cutInMaxDistance = 20.0
        public var cutInMaxGap = 2.0
        /// 0.75 since 15 Dec (was 0.5): the real cut-ins labelled on the five drives moved in at
        /// 0.96–1.57 m/s; three false ones (a car alongside as we closed on it, us edging into a lane)
        /// at 0.46–0.72.
        public var cutInRate = 0.75
        public var cutInSignalRate = 0.25
        public var cutInHorizon = 0.8
        public var cutInHeadway = 2.0
        /// At less than this headway (s) the cut-in is a Warning (tone), else a Caution.
        public var cutInWarnHeadway = 0.8
        /// Tracked at least this long (s), so its sideways speed is a trend, not one jump.
        public var cutInMinAge = 1.0
        /// Its centre still at least this far (m) from the middle of our path: on bends cars
        /// already ahead in our lane drift sideways in the image.
        public var cutInMinOffset = 0.8
        /// Only while driving straight (rad/s) and not crawling (m/s): on the first drives every
        /// false cut-in in town came while turning (0.07–0.14 rad/s) or below 15 km/h; the real
        /// ones were at 0.03 rad/s or less.
        public var cutInMaxTurnRate = 0.05
        public var cutInMinSpeed = 20 / 3.6
        /// Faster sideways (m/s) is the box jumping to another car, not a car moving.
        public var cutInMaxRate = 2.5
        /// Pedestrians (M4): someone on foot beside our path (near side within `pedMaxGap` m of
        /// its middle, beyond the alerting gap), walking towards it at `pedRate`–`pedMaxRate` m/s,
        /// who would be squarely in it (`movingGap`) no later than `pedSlack` s after we reach
        /// them, which is within `pedHorizon` s. Not while turning (`pedMaxTurnRate`, rad/s): at
        /// corners and roundabout exits everyone on the pavement sweeps across the image.
        public var pedMaxTurnRate = 0.08
        public var pedMaxGap = 4.0
        public var pedRate = 0.6
        public var pedMaxRate = 4.0  // hurrying across; faster is a box jumping to someone else
        public var pedSlack = 0.5
        public var pedHorizon = 4.0
        public var pedMaxDistance = 35.0
        public var pedMinAge = 0.6
        /// We reach them within this (s): Warning (tone), else Caution.
        public var pedWarnTime = 2.0
        /// Away from a crossing (no zebra crossing or stop line within `pedCrossingReach` m of
        /// them) people walk along the pavement and wander sideways: on the first drives 7 of 13
        /// alerts were those, all real ones were at crossings. There they must be at the kerb
        /// (`pedOffCrossingGap`) and moving fast (`pedOffCrossingRate`): stepping or running out.
        public var pedCrossingReach = 8.0
        public var pedOffCrossingGap = 2.5
        public var pedOffCrossingRate = 1.2
        /// Children (`WorldObject.child`) run out anywhere and change speed: away from crossings
        /// they count from `childOffCrossingGap` m and `childOffCrossingRate` m/s, may reach our
        /// path up to `childSlack` s after us, and warn from `childWarnTime` s.
        public var childOffCrossingGap = 3.5
        public var childOffCrossingRate = 0.9
        public var childSlack = 1.0
        public var childWarnTime = 2.5
        /// Someone waiting at a zebra crossing (M4): on foot, near side `movingGap`–`waitMaxGap` m from
        /// our path's middle, within `waitCrossingReach` m of the crossing's ends (range), not walking
        /// in (slower than `pedRate`) nor clearly away (`waitAway` m/s), while we would reach the
        /// crossing within `waitHorizon` s at `waitMinSpeed` m/s or more and aren't braking
        /// (`waitBraking` m/s²): a Caution. Someone walking in is `pedestrianEntering`'s.
        public var waitMaxGap = 4.5
        public var waitCrossingReach = 3.0
        public var waitAway = 0.5
        public var waitHorizon = 4.0
        /// Under this (s) from the crossing it is too late to be of use: on the five drives to 15 Dec,
        /// 3 of the 5 moments came 0.3–0.8 s before the crossing (one at a light that was green for us).
        public var waitMinTime = 1.0
        public var waitMinSpeed = 4.2
        public var waitBraking = 1.0
        /// Cyclists (M4): a bicycle with someone on it (a riding person's box on it: parked bikes
        /// have none), going our way (taken as at least `cycMinOwnSpeed` m/s), that we close on at
        /// `cycMinClosing` m/s or more and would reach within `cycHorizon` s, no further than
        /// `cycMaxDistance` m, whose near side is less than `cycClearance` m from our car's side
        /// (in our lane counts too): the Código da Estrada asks for 1.5 m when overtaking. Above
        /// `cycMinSpeed` (m/s) and not turning (`cycMaxTurnRate`, rad/s). Warning when we would
        /// reach it within `cycWarnTime` s with less than `cycWarnClearance` m.
        public var cycMaxDistance = 60.0
        public var cycMinAge = 1.0
        public var cycMinOwnSpeed = 1.5
        public var cycMinClosing = 1.0
        public var cycHorizon = 4.0
        public var cycClearance = 1.5
        public var cycMinSpeed = 15 / 3.6
        public var cycMaxTurnRate = 0.1
        public var cycWarnTime = 2.0
        public var cycWarnClearance = 0.5
        /// Animals (M4): an animal standing on the road (its distance from where it touches the
        /// road: a flying bird's box gives none) whose near side is within `animalGap` m of our
        /// path's middle (about half a metre past our car's side), or walking towards it so as to
        /// be in it when we arrive, which is within `animalHorizon` s, no further than
        /// `animalMaxDistance` m, above `animalMinSpeed` (m/s). Warning within `animalWarnTime` s.
        /// On the first drives every "animal" was beside the road (dogs and pigeons on pavements),
        /// a bird in the sky, or a tree at night.
        public var animalGap = 1.5
        public var animalMaxGap = 4.0
        public var animalMinAge = 0.5
        public var animalMaxDistance = 80.0
        public var animalHorizon = 5.0
        public var animalMinSpeed = 15 / 3.6
        public var animalMaxTurnRate = 0.1
        public var animalWarnTime = 2.5

        public init() {}
    }

    public var config: Config

    public init(config: Config = Config()) {
        self.config = config
    }

    /// Can this object's closing speed be believed? Seen in this frame, tracked for a while, and
    /// moving in a way that makes sense. Something closing faster than we drive is either coming
    /// towards us, normally in its own lane, or a measuring error: it only counts when it is
    /// squarely in a straight path.
    func reliable(_ o: WorldObject, _ w: WorldSnapshot) -> Bool {
        guard !o.coasting, (o.age ?? .infinity) >= config.minAge else { return false }
        if o.isVehicle, !ahead(o, w) { return false }
        if o.isVehicle, abs(w.ego.yawRate) > config.maxTurnRate { return false }
        let v = w.ego.speed ?? 0, closing = -o.rangeRate
        // On a bend, what stands or comes towards us is usually beside the road. It counts once
        // it is close enough for the bend not to matter.
        if closing > 0.75 * v, abs(w.path.curvature) * o.distance * o.distance / 2 > 1 { return false }
        guard closing > v + config.oncomingMargin else { return true }
        return oncoming(o, w)
    }

    /// Coming towards us squarely in a straight path (its closing speed may then exceed ours).
    func oncoming(_ o: WorldObject, _ w: WorldSnapshot) -> Bool {
        -o.rangeRate > (w.ego.speed ?? 0) + config.oncomingMargin
            && (o.age ?? .infinity) >= 2 * config.minAge && abs(w.path.curvature) < 0.005
            && abs(o.lateral - w.path.centre(at: o.distance)) < 0.6
    }

    /// Closing speed to believe: the range filter's, but no more than the plain distance trend
    /// (over the last second, or a shorter window for a braking car ahead), and for vehicles not
    /// much more than our own speed. On the first drives the filter's figure overshot after a
    /// few jumpy distances (nose dipping, bumps) and gave most false collision alerts.
    func closing(_ o: WorldObject, _ w: WorldSnapshot, short: Bool = false) -> Double {
        var c = -o.rangeRate
        if let trend = short ? o.shortTrendClosing : o.trendClosing { c = min(c, trend) }
        if o.isVehicle, !oncoming(o, w) { c = min(c, (w.ego.speed ?? 0) + config.closingOverSpeed) }
        return c
    }

    /// Will its sideways drift take it clear of our path before we get there?
    func passesClear(_ o: WorldObject, _ w: WorldSnapshot, in t: Double) -> Bool {
        guard let rate = o.lateralRate else { return false }
        var later = o
        later.lateral += rate * min(t, config.passHorizon)
        let standing = (w.ego.speed ?? 0) + o.rangeRate < config.standingSpeed
        return WorldModel.pathGap(later, path: w.path) > (standing ? config.standingGap : config.movingGap) + config.passClearMargin
    }

    /// Squarely enough in our path to alert for (see `movingGap`).
    func ahead(_ o: WorldObject, _ w: WorldSnapshot) -> Bool {
        let standing = (w.ego.speed ?? 0) + o.rangeRate < config.standingSpeed
        return WorldModel.pathGap(o, path: w.path) < (standing ? config.standingGap : config.movingGap)
    }

    public func evaluate(_ w: WorldSnapshot, car: CarProfile) -> [Hazard] {
        let c = config
        var out: [Hazard] = []
        let speed = w.ego.speed ?? 0
        guard speed >= c.minSpeed else { return out }

        for o in w.objects where o.inPath && o.distanceStd / o.distance < c.maxRelStd && reliable(o, w) {
            let closing = closing(o, w)
            let gap = max(0.1, o.distance - car.cameraBehindBumper)
            func hazard(_ kind: HazardKind, _ level: AlertLevel, _ value: Double) -> Hazard {
                Hazard(kind: kind, level: level, objectID: o.id, cls: o.cls, distance: gap, ttc: o.ttc,
                       side: o.side, value: value)
            }
            // The calmer of the model's time to collision and the one from the believed closing speed.
            guard closing > c.minClosing, let modelTTC = o.ttc else { continue }
            let ttc = max(modelTTC, gap / closing)
            if passesClear(o, w, in: ttc) { continue }
            // Deceleration needed to match the object's speed before reaching it: v² / 2s.
            let needed = closing * closing / (2 * gap)
            // Already braking hard enough to stop short: the driver has seen it.
            if let a = w.ego.accel, -a > 1, -a > needed { continue }
            func after(_ reaction: Double) -> Double {
                let room = gap - closing * reaction
                return room > 0.1 ? closing * closing / (2 * room) : .infinity
            }
            if (ttc < c.brakeTTC && after(c.brakeReaction) > c.brakeNeeded) || (needed > c.brakeDecel && ttc < c.fcwTTC) {
                out.append(hazard(.brakeNow, .critical, ttc))
            } else if ttc < c.fcwTTC, after(c.fcwReaction) > c.fcwNeeded {
                out.append(hazard(.forwardCollision, .warning, ttc))
            }
        }

        out += cutIns(w, car: car)
        let entering = pedestrians(w, car: car)
        out += entering
        out += waiting(w, car: car).filter { h in !entering.contains { $0.objectID == h.objectID } }
        out += cyclists(w, car: car)
        out += animals(w, car: car)

        if let lead = w.lead, reliable(lead, w) {
            let gap = max(0.1, lead.distance - car.cameraBehindBumper)
            // At the measured distance its box would make it narrower than any car: measured too close.
            let tooNarrow = [.car, .truck, .bus].contains(lead.cls) && 2 * lead.halfWidth < c.headwayMinWidth
            if let hw = lead.headway, speed >= c.headwayMinSpeed, hw < c.headway, lead.rangeRate > -c.minClosing,
               !tooNarrow {
                out.append(Hazard(kind: .shortHeadway, level: .caution, objectID: lead.id, cls: lead.cls,
                                  distance: gap, ttc: lead.ttc, side: lead.side, value: hw))
            }
            // A braking lead car shows first as fast closing while following closely: range noise
            // hides acceleration for about a second, closing speed much less. By day its brake
            // lamps (M4) must not read as off. Clearly significant deceleration also counts.
            let closing = closing(lead, w, short: true)
            // Where we will be after one second of reaction time, if it keeps braking as measured
            // (beyond what brakes can do, the figure is box jitter and is left out).
            let braking = lead.rangeAccel > -c.maxRealAccel ? max(0, -lead.rangeAccel) : 0
            let later = closing + braking, room = gap - closing - braking / 2
            let matters = room < 0.1 || later * later / (2 * room) > c.leadNeeded
            // It must still be driving (a standing car is the forward warning's job), and we must
            // not be braking enough already.
            let driving = speed - closing > 2
            let handled = w.ego.accel.map { -$0 > 1 && -$0 > closing * closing / (2 * gap) } ?? false
            let closingFast = closing > c.leadClosingSpeed && (lead.headway ?? 99) < c.leadClosingHeadway
            let decelerating = lead.significantClosingAccel < c.leadBrakeAccel && closing > 1.5
                && lead.rangeAccel > -c.maxRealAccel && (lead.age ?? .infinity) >= 1
            let grows = lead.sizeClosing.map { $0 > c.leadSizeClosing } ?? true
            let lampsOff = w.ego.daylight == true && (lead.brakeLamp.map { $0 < c.leadLampOff } ?? false)
            if closingFast || decelerating, grows, !lampsOff, matters, driving, !handled, lead.ttc != nil,
               !tooNarrow, lead.box.p >= c.leadMinP,
               lead.distance < c.leadBrakeMaxDistance, !passesClear(lead, w, in: gap / max(closing, 0.1)) {
                // Close behind a braking car there is little time: Warning (with tone), else Caution.
                let close = (lead.headway ?? 99) < 2 || (lead.ttc ?? 99) < 4
                out.append(Hazard(kind: .leadBraking, level: close ? .warning : .caution, objectID: lead.id, cls: lead.cls,
                                  distance: gap, ttc: lead.ttc, side: lead.side, value: lead.rangeAccel))
            }
        }
        return out
    }

    /// Vehicles beside our path, close ahead, moving into it (see `cutInMaxDistance`).
    func cutIns(_ w: WorldSnapshot, car: CarProfile) -> [Hazard] {
        let c = config, speed = w.ego.speed ?? 0
        guard abs(w.ego.yawRate) < c.cutInMaxTurnRate, speed >= c.cutInMinSpeed else { return [] }
        var out: [Hazard] = []
        // Trains (trams, or a wall misread as one) keep to their rails.
        for o in w.objects where o.isVehicle && o.cls != .train && !o.coasting && (o.age ?? 0) >= c.cutInMinAge
            && o.distance < c.cutInMaxDistance && o.distanceStd / o.distance < c.maxRelStd {
            // Coming towards us: its own lane, not ours.
            guard speed + o.rangeRate > -c.oncomingMargin, let rate = o.lateralRate else { continue }
            let gap = WorldModel.pathGap(o, path: w.path)
            guard gap > -0.3, gap < c.cutInMaxGap,
                  abs(o.lateral - w.path.centre(at: o.distance)) >= c.cutInMinOffset else { continue }
            // Which side it is on, and its sideways speed towards the path. Turning moves
            // everything across the image by yaw rate × distance: that is taken out.
            let side: Double = o.lateral < w.path.centre(at: o.distance) ? -1 : 1
            let inward = -side * (rate + w.ego.yawRate * o.distance)
            let signals = (side < 0 && o.turnSignal == .right) || (side > 0 && o.turnSignal == .left)
            guard inward >= (signals ? c.cutInSignalRate : c.cutInRate), inward < c.cutInMaxRate,
                  // Time until its near side reaches the middle of our path.
                  max(gap, 0) / inward <= c.cutInHorizon else { continue }
            let bumperGap = max(0.1, o.distance - car.cameraBehindBumper)
            let headway = bumperGap / max(speed, 0.1)
            guard headway < c.cutInHeadway else { continue }
            out.append(Hazard(kind: .cutIn, level: headway < c.cutInWarnHeadway ? .warning : .caution,
                              objectID: o.id, cls: o.cls, distance: bumperGap, ttc: o.ttc, side: o.side, value: inward))
        }
        return out
    }

    /// People walking towards our path who would be in it when we get there (see `pedMaxGap`).
    func pedestrians(_ w: WorldSnapshot, car: CarProfile) -> [Hazard] {
        let c = config, speed = w.ego.speed ?? 0
        guard abs(w.ego.yawRate) < c.pedMaxTurnRate else { return [] }
        var out: [Hazard] = []
        for o in w.objects where o.isPedestrian && !o.coasting && (o.age ?? 0) >= c.pedMinAge
            && o.distance < c.pedMaxDistance && o.distanceStd / o.distance < c.maxRelStd {
            guard let rate = o.lateralRate else { continue }
            let gap = WorldModel.pathGap(o, path: w.path)
            // Already in the path: the forward collision rule's job.
            guard gap >= c.movingGap, gap < c.pedMaxGap else { continue }
            let side: Double = o.lateral < w.path.centre(at: o.distance) ? -1 : 1
            let inward = -side * (rate + w.ego.yawRate * o.distance)
            guard inward >= c.pedRate, inward < c.pedMaxRate else { continue }
            let atCrossing = w.markings.contains {
                o.distance > $0.near - c.pedCrossingReach && o.distance < ($0.far ?? $0.near) + c.pedCrossingReach
            }
            let child = o.child == true
            let offGap = child ? c.childOffCrossingGap : c.pedOffCrossingGap
            let offRate = child ? c.childOffCrossingRate : c.pedOffCrossingRate
            guard atCrossing || (gap < offGap && inward >= offRate) else { continue }
            let bumperGap = max(0.1, o.distance - car.cameraBehindBumper)
            let reach = bumperGap / speed
            let inPathAfter = (gap - c.movingGap) / inward
            guard reach <= c.pedHorizon, inPathAfter <= reach + (child ? c.childSlack : c.pedSlack) else { continue }
            // Already braking enough to stop short of them: the driver has seen them.
            if let a = w.ego.accel, -a > 1, -a > speed * speed / (2 * bumperGap) { continue }
            out.append(Hazard(kind: .pedestrianEntering, level: reach < (child ? c.childWarnTime : c.pedWarnTime) ? .warning : .caution,
                              objectID: o.id, cls: o.cls, distance: bumperGap, ttc: reach, side: o.side, value: inward,
                              child: child ? true : nil))
        }
        return out
    }

    /// People waiting at the kerb of a zebra crossing we are about to reach (see `waitMaxGap`).
    func waiting(_ w: WorldSnapshot, car: CarProfile) -> [Hazard] {
        let c = config, speed = w.ego.speed ?? 0
        guard speed >= c.waitMinSpeed, abs(w.ego.yawRate) < c.pedMaxTurnRate else { return [] }
        if let a = w.ego.accel, -a >= c.waitBraking { return [] }
        let crossings = w.markings.filter { m in
            m.kind == .crossing && m.near > car.cameraBehindBumper
                && (m.near - car.cameraBehindBumper) / speed <= c.waitHorizon
                && (m.near - car.cameraBehindBumper) / speed >= c.waitMinTime
        }
        guard !crossings.isEmpty else { return [] }
        var out: [Hazard] = []
        for o in w.objects where o.isPedestrian && !o.coasting && (o.age ?? 0) >= c.pedMinAge
            && o.distanceStd / o.distance < c.maxRelStd {
            guard let m = crossings.first(where: {
                o.distance > $0.near - c.waitCrossingReach && o.distance < ($0.far ?? $0.near) + c.waitCrossingReach
            }) else { continue }
            let gap = WorldModel.pathGap(o, path: w.path)
            guard gap >= c.movingGap, gap < c.waitMaxGap else { continue }
            let side: Double = o.lateral < w.path.centre(at: o.distance) ? -1 : 1
            let inward = -side * ((o.lateralRate ?? 0) + w.ego.yawRate * o.distance)
            guard inward < c.pedRate, inward > -c.waitAway else { continue }
            let bumperGap = max(0.1, m.near - car.cameraBehindBumper)
            out.append(Hazard(kind: .pedestrianWaiting, level: .caution, objectID: o.id, cls: o.cls,
                              distance: bumperGap, ttc: bumperGap / speed, side: o.side, value: gap,
                              child: o.child == true ? true : nil))
        }
        return out
    }

    /// Cyclists we are catching up with and would pass too close (see `cycMaxDistance`).
    func cyclists(_ w: WorldSnapshot, car: CarProfile) -> [Hazard] {
        let c = config, speed = w.ego.speed ?? 0
        guard speed >= c.cycMinSpeed, abs(w.ego.yawRate) < c.cycMaxTurnRate else { return [] }
        let riders = w.objects.filter { $0.riding == true }.map(\.box)
        var out: [Hazard] = []
        for o in w.objects where o.cls == .bicycle && !o.coasting && (o.age ?? 0) >= c.cycMinAge
            && o.distance < c.cycMaxDistance && o.distanceStd / o.distance < c.maxRelStd {
            // Someone on it: their box's lower half overlaps the bicycle's.
            guard riders.contains(where: { r in
                let lower = Detection(cls: .person, p: r.p, x: r.x, y: r.y + r.h / 2, w: r.w, h: r.h / 2)
                return lower.intersection(o.box) > 0.3 * lower.w * lower.h
            }) else { continue }
            // Its closing speed is noisy (a narrow box); going our way, it can't close faster than
            // we drive. Clearly faster is oncoming, in its own lane.
            var closing = -o.rangeRate
            if let trend = o.trendClosing { closing = min(closing, trend) }
            guard closing < speed + c.oncomingMargin else { continue }
            closing = min(closing, speed - c.cycMinOwnSpeed)
            guard closing >= c.cycMinClosing else { continue }
            let clearance = WorldModel.pathGap(o, path: w.path) - car.width / 2
            guard clearance < c.cycClearance else { continue }
            let bumperGap = max(0.1, o.distance - car.cameraBehindBumper)
            let reach = bumperGap / closing
            guard reach <= c.cycHorizon else { continue }
            // Already slowing to its speed: the driver has seen it.
            if let a = w.ego.accel, -a > 1, -a > closing * closing / (2 * bumperGap) { continue }
            let warn = reach < c.cycWarnTime && clearance < c.cycWarnClearance
            out.append(Hazard(kind: .cyclistAhead, level: warn ? .warning : .caution, objectID: o.id, cls: o.cls,
                              distance: bumperGap, ttc: reach, side: o.side, value: clearance))
        }
        return out
    }

    /// Animals on the road ahead, or walking onto it (see `animalGap`).
    func animals(_ w: WorldSnapshot, car: CarProfile) -> [Hazard] {
        let c = config, speed = w.ego.speed ?? 0
        guard speed >= c.animalMinSpeed, abs(w.ego.yawRate) < c.animalMaxTurnRate else { return [] }
        var out: [Hazard] = []
        for o in w.objects where o.cls == .animal && !o.coasting && (o.age ?? 0) >= c.animalMinAge
            && (o.source == .ground || o.source == .fused)
            && o.distance < c.animalMaxDistance && o.distanceStd / o.distance < c.maxRelStd {
            let bumperGap = max(0.1, o.distance - car.cameraBehindBumper)
            let reach = bumperGap / speed
            guard reach <= c.animalHorizon else { continue }
            let gap = WorldModel.pathGap(o, path: w.path)
            guard gap < c.animalMaxGap else { continue }
            if gap >= c.animalGap {
                // Beside the road: only if walking into our path by the time we get there.
                guard let rate = o.lateralRate else { continue }
                let side: Double = o.lateral < w.path.centre(at: o.distance) ? -1 : 1
                let inward = -side * (rate + w.ego.yawRate * o.distance)
                guard inward >= c.pedRate, inward < c.pedMaxRate,
                      (gap - c.movingGap) / inward <= reach + c.pedSlack else { continue }
            }
            if let a = w.ego.accel, -a > 1, -a > speed * speed / (2 * bumperGap) { continue }
            out.append(Hazard(kind: .animalOnRoad, level: reach < c.animalWarnTime ? .warning : .caution,
                              objectID: o.id, cls: o.cls, distance: bumperGap, ttc: reach, side: o.side, value: gap))
        }
        return out
    }
}

extension HazardKind {
    /// The alert's words, naming a child when it is about one.
    public func text(child: Bool?) -> String {
        child == true && self == .pedestrianEntering ? "Criança a atravessar" : text
    }

    /// What the voice says (pt-PT) when this alert reaches Warning or Critical: one to three words
    /// naming the thing to look at, so the driver knows where to look without reading the screen.
    /// nil = tones only: speeding is on the HUD all the time, and a voice repeating it would nag.
    public func speech(child: Bool?) -> String? {
        switch self {
        case .brakeNow: "Trave!"
        case .forwardCollision: "Atenção à frente"
        case .leadBraking: "Carro a travar"
        case .redLight: "Sinal vermelho"
        case .stopAhead: "Stop"
        case .cutIn: "Carro a entrar"
        case .pedestrianEntering: child == true ? "Criança" : "Peão"
        case .pedestrianWaiting: "Peão"
        case .cyclistAhead: "Ciclista"
        case .animalOnRoad: "Animal"
        case .laneDeparture: "Faixa"
        case .shortHeadway: "Distância"
        case .speeding, .crossingAhead: nil
        }
    }
}
