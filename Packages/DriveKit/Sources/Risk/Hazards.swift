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

    /// Short pt-PT text for the alert pill and voice.
    public var text: String {
        switch self {
        case .forwardCollision: "Atenção à frente"
        case .brakeNow: "Trave!"
        case .shortHeadway: "Distância curta"
        case .leadBraking: "Carro à frente a travar"
        case .speeding: "Acima do limite"
        case .redLight: "Sinal vermelho"
        case .stopAhead: "STOP à frente"
        case .crossingAhead: "Passadeira"
        case .laneDeparture: "Saída de faixa"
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

    public init(kind: HazardKind, level: AlertLevel, objectID: Int?, cls: ObjectClass?, distance: Double?,
                ttc: Double?, side: WorldObject.Side, value: Double) {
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
        /// Closing acceleration (m/s², negative) that means the lead car brakes hard.
        public var leadBrakeAccel = -3.0
        public var leadBrakeMaxDistance = 50.0
        /// Closing faster than this (m/s) at a headway under `leadClosingHeadway` (s) also counts.
        public var leadClosingSpeed = 2.5
        public var leadClosingHeadway = 1.5
        /// Distance uncertainty above this share of the distance makes the object too uncertain.
        public var maxRelStd = 0.35

        public init() {}
    }

    public var config: Config

    public init(config: Config = Config()) {
        self.config = config
    }

    public func evaluate(_ w: WorldSnapshot, car: CarProfile) -> [Hazard] {
        let c = config
        var out: [Hazard] = []
        let speed = w.ego.speed ?? 0
        guard speed >= c.minSpeed else { return out }

        for o in w.objects where o.inPath && o.distanceStd / o.distance < c.maxRelStd {
            let closing = -o.rangeRate
            let gap = max(0.1, o.distance - car.cameraBehindBumper)
            func hazard(_ kind: HazardKind, _ level: AlertLevel, _ value: Double) -> Hazard {
                Hazard(kind: kind, level: level, objectID: o.id, cls: o.cls, distance: gap, ttc: o.ttc,
                       side: o.side, value: value)
            }
            guard closing > c.minClosing, let ttc = o.ttc else { continue }
            // Deceleration needed to match the object's speed before reaching it: v² / 2s.
            let needed = closing * closing / (2 * gap)
            if ttc < c.brakeTTC || needed > c.brakeDecel {
                out.append(hazard(.brakeNow, .critical, ttc))
            } else if ttc < c.fcwTTC {
                out.append(hazard(.forwardCollision, .warning, ttc))
            }
        }

        if let lead = w.lead {
            let gap = max(0.1, lead.distance - car.cameraBehindBumper)
            if let hw = lead.headway, speed >= c.headwayMinSpeed, hw < c.headway, lead.rangeRate > -c.minClosing {
                out.append(Hazard(kind: .shortHeadway, level: .caution, objectID: lead.id, cls: lead.cls,
                                  distance: gap, ttc: lead.ttc, side: lead.side, value: hw))
            }
            // A braking lead car shows first as fast closing while following closely: range noise
            // hides acceleration for about a second, closing speed much less (brake lights, M4, will
            // add an earlier cue). Clearly significant deceleration also counts.
            let closingFast = -lead.rangeRate > c.leadClosingSpeed && (lead.headway ?? 99) < c.leadClosingHeadway
            let decelerating = lead.significantClosingAccel < c.leadBrakeAccel && lead.rangeRate < -1.5
            if closingFast || decelerating, lead.distance < c.leadBrakeMaxDistance, !lead.coasting {
                // Close behind a braking car there is little time: Warning (with tone), else Caution.
                let close = (lead.headway ?? 99) < 2 || (lead.ttc ?? 99) < 4
                out.append(Hazard(kind: .leadBraking, level: close ? .warning : .caution, objectID: lead.id, cls: lead.cls,
                                  distance: gap, ttc: lead.ttc, side: lead.side, value: lead.rangeAccel))
            }
        }
        return out
    }
}
