import DriveCore
import Foundation
import WorldModel

/// An alert being shown.
public struct ActiveAlert: Sendable, Equatable, Identifiable, Codable {
    public var id: Int
    public var kind: HazardKind
    public var level: AlertLevel
    public var objectID: Int?
    public var cls: ObjectClass?
    public var distance: Double?
    public var ttc: Double?
    public var side: WorldObject.Side
    public var started: Double
    /// Last time the hazard was seen.
    public var updated: Double
    /// The rule's figure (TTC, headway, km/h over the limit, ...).
    public var value: Double?
    /// About someone who is likely a child (M4).
    public var child: Bool? = nil

    public var text: String { kind.text(child: child) }
}

/// A line of `alerts.jsonl`: an alert starting, changing level, or ending, with the figures that
/// caused it, so false alerts can be reviewed on the Mac.
public struct AlertEvent: Sendable, Codable, Equatable {
    public enum Event: String, Sendable, Codable { case start, escalate, end }
    public var t: Double
    public var event: Event
    public var id: Int
    public var kind: HazardKind
    public var level: AlertLevel
    public var obj: Int?
    public var d: Double?
    public var ttc: Double?
    public var value: Double?
    public var kid: Bool? = nil

    public var text: String { kind.text(child: kid) }
    public var speech: String? { kind.speech(child: kid) }
}

/// What the screen and speaker should present now.
public struct AlertState: Sendable, Equatable {
    /// All alerts on, most urgent first.
    public var active: [ActiveAlert] = []
    public var primary: ActiveAlert? { active.first }
    public init(active: [ActiveAlert] = []) {
        self.active = active
    }
}

/// Turns per-frame hazards into steady alerts (docs/09-ui-ux.md §9.5: "smooth in, firm out, never
/// flicker"):
/// - a hazard must **persist** briefly before it alerts (Critical almost at once);
/// - an alert stays up for a **minimum time** and ends only after the hazard has been gone for a
///   **release** time;
/// - after it ends, the same hazard on the same object is quiet for a **cooldown**;
/// - a stronger alert on the same object replaces a weaker one (forward warning → brake now).
public struct AlertEngine: Sendable {
    public struct Config: Sendable {
        public var persist: [AlertLevel: Double] = [.info: 1.0, .caution: 0.6, .warning: 0.2, .critical: 0.08]
        /// Short following distance must last longer to be worth a word.
        public var headwayPersist = 3.0
        /// A braking lead car is time-critical: alert quickly.
        public var leadBrakingPersist = 0.2
        /// Overtaking or a short spell over the limit is normal: speeding must last.
        public var speedingPersist = 2.0
        /// Seconds before the same road alert (speeding, stop, crossing, lane) may repeat.
        public var roadCooldown = 15.0
        /// Crossings come close together in town (13 Dec: two 12 s apart); a crossing passed can't
        /// remind again, so the next one may come sooner.
        public var crossingCooldown = 6.0
        /// Red light, STOP and crossing reminders: how long the hazard must last. Their inputs are
        /// already confirmed over several readings (signs, markings and light states each by their tracker).
        public var roadPersist = 0.1
        public var minDisplay = 1.5
        public var release = 0.7
        public var cooldown = 4.0
        public var headwayCooldown = 30.0
        /// Gaps up to this in a hazard's presence still count as continuous (missed frames).
        public var presenceGap = 0.25
        /// A hazard in two analysed frames in a row is continuous even when frames are this far apart,
        /// so a slow (hot) phone still alerts.
        public var maxFrameGap = 1.0

        public init() {}
    }

    struct Key: Hashable, Sendable {
        var kind: HazardKind
        var objectID: Int?
    }

    struct Pending: Sendable {
        var since: Double
        var last: Double
    }

    public var config: Config
    private var pending: [Key: Pending] = [:]
    private var active: [Key: ActiveAlert] = [:]
    private var cooldownUntil: [Key: Double] = [:]
    private var nextID = 1
    private var lastUpdate: Double?

    public init(config: Config = Config()) {
        self.config = config
    }

    public mutating func reset() {
        pending = [:]
        active = [:]
        cooldownUntil = [:]
        lastUpdate = nil
    }

    public mutating func update(_ hazards: [Hazard], at t: Double) -> (state: AlertState, events: [AlertEvent]) {
        var events: [AlertEvent] = []
        let previous = lastUpdate
        lastUpdate = t
        // The strongest hazard per object hides weaker ones on the same object.
        var strongest: [Int: AlertLevel] = [:]
        for h in hazards {
            if let id = h.objectID, h.kind != .shortHeadway { strongest[id] = max(strongest[id] ?? .info, h.level) }
        }
        let seen = Dictionary(hazards.map { (Key(kind: $0.kind, objectID: $0.objectID), $0) }) { a, b in
            a.level >= b.level ? a : b
        }

        for (key, h) in seen {
            // Presence.
            if var p = pending[key],
               t - p.last <= config.presenceGap || (p.last == previous && t - p.last <= config.maxFrameGap) {
                p.last = t
                pending[key] = p
            } else {
                pending[key] = Pending(since: t, last: t)
            }

            if var a = active[key] {
                a.updated = t
                a.distance = h.distance
                a.ttc = h.ttc
                a.side = h.side
                a.value = h.value
                if h.level > a.level {
                    a.level = h.level
                    events.append(event(.escalate, a, h, t))
                }
                active[key] = a
                continue
            }
            let needed = switch h.kind {
            case .shortHeadway: config.headwayPersist
            case .leadBraking: config.leadBrakingPersist
            case .speeding: config.speedingPersist
            case .laneDeparture: 0.3
            case .cutIn: 0.3
            case .pedestrianEntering: 0.3
            case .pedestrianWaiting: 0.5
            case .cyclistAhead, .animalOnRoad: 0.4
            case .redLight, .stopAhead, .crossingAhead: config.roadPersist
            default: config.persist[h.level] ?? 0.2
            }
            let sustained = t - pending[key]!.since >= needed
            let cooling = (cooldownUntil[key] ?? -.infinity) > t
            let outranked = h.objectID.map { (strongest[$0] ?? .info) > h.level } ?? false
            if sustained, !cooling || h.level == .critical, !outranked {
                let a = ActiveAlert(id: nextID, kind: h.kind, level: h.level, objectID: h.objectID, cls: h.cls,
                                    distance: h.distance, ttc: h.ttc, side: h.side, started: t, updated: t,
                                    value: h.value, child: h.child)
                nextID += 1
                active[key] = a
                events.append(event(.start, a, h, t))
            }
        }
        pending = pending.filter { t - $0.value.last <= config.presenceGap }

        // End alerts whose hazard is gone (or replaced by a stronger one on the same object).
        for (key, a) in active {
            let replaced = a.objectID.map { id in
                key.kind != .shortHeadway && (strongest[id] ?? .info) > a.level
                    && active.contains { $0.key.objectID == id && $0.value.level > a.level }
            } ?? false
            let gone = t - a.updated >= config.release && t - a.started >= config.minDisplay
            if replaced || gone {
                active[key] = nil
                let cooldown = switch key.kind {
                case .shortHeadway: config.headwayCooldown
                case .crossingAhead: config.crossingCooldown
                case .speeding, .stopAhead, .laneDeparture: config.roadCooldown
                default: config.cooldown
                }
                cooldownUntil[key] = t + cooldown
                events.append(AlertEvent(t: t, event: .end, id: a.id, kind: a.kind, level: a.level, obj: a.objectID,
                                         d: a.distance, ttc: a.ttc, value: nil, kid: a.child))
            }
        }
        cooldownUntil = cooldownUntil.filter { $0.value > t }

        let list = active.values.sorted { a, b in
            if a.level != b.level { return a.level > b.level }
            return (a.ttc ?? 99) < (b.ttc ?? 99)
        }
        return (AlertState(active: list), events)
    }

    private func event(_ e: AlertEvent.Event, _ a: ActiveAlert, _ h: Hazard, _ t: Double) -> AlertEvent {
        AlertEvent(t: t, event: e, id: a.id, kind: a.kind, level: a.level, obj: a.objectID, d: h.distance,
                   ttc: h.ttc, value: h.value, kid: a.child)
    }
}
