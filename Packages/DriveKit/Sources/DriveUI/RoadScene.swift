import CoreGraphics
import DriveCore
import Foundation

/// What the AR overlay and the 3D scene draw: the road users around the car in metres and the
/// ego path, already coloured by risk. Built by the app from the world model and alert state, so
/// the UI module doesn't depend on the risk code.
public struct RoadScene: Sendable, Equatable, Codable {
    public struct Object: Sendable, Equatable, Identifiable, Codable {
        public var id: Int
        public var cls: ObjectClass
        /// Forward distance from the camera to the object's near face (m).
        public var distance: Double
        /// Lateral position of its centre (m, positive right).
        public var lateral: Double
        public var halfWidth: Double
        /// d(distance)/dt (m/s), negative = getting closer.
        public var rangeRate: Double
        public var ttc: Double?
        public var inPath: Bool
        public var isLead: Bool
        /// Not detected in the latest frame (position predicted).
        public var coasting: Bool
        /// Set when the object is the subject of an alert.
        public var severity: Severity?
        /// Its brake lamps read as lit (M4).
        public var braking: Bool
        /// Turn signal or hazard lights blinking (M4).
        public var signal: Signal?

        /// Sideways speed (m/s, positive right), when tracked long enough to know.
        public var lateralRate: Double?
        /// Likely a child (M4): drawn smaller, with a bigger head.
        public var child: Bool

        public enum Signal: String, Sendable, Equatable, Codable { case left, right, hazard }

        public init(id: Int, cls: ObjectClass, distance: Double, lateral: Double, halfWidth: Double,
                    rangeRate: Double = 0, ttc: Double? = nil, inPath: Bool = false, isLead: Bool = false,
                    coasting: Bool = false, severity: Severity? = nil, braking: Bool = false,
                    signal: Signal? = nil, lateralRate: Double? = nil, child: Bool = false) {
            self.child = child
            self.lateralRate = lateralRate
            self.signal = signal
            self.braking = braking
            self.id = id
            self.cls = cls
            self.distance = distance
            self.lateral = lateral
            self.halfWidth = halfWidth
            self.rangeRate = rangeRate
            self.ttc = ttc
            self.inPath = inPath
            self.isLead = isLead
            self.coasting = coasting
            self.severity = severity
        }
    }

    /// A lane line in metres: x(z) = c0 + c1·z + c2·z² for zMin…zMax.
    public struct Lane: Sendable, Equatable, Codable {
        public enum Kind: String, Sendable, Equatable, Codable { case left, right, other }
        public var c0: Double, c1: Double, c2: Double
        public var zMin: Double, zMax: Double
        public var kind: Kind
        /// Set when the car is drifting over this line.
        public var severity: Severity?

        public init(c0: Double, c1: Double, c2: Double, zMin: Double, zMax: Double, kind: Kind, severity: Severity? = nil) {
            self.c0 = c0
            self.c1 = c1
            self.c2 = c2
            self.zMin = zMin
            self.zMax = zMax
            self.kind = kind
            self.severity = severity
        }

        public func x(at z: Double) -> Double { c0 + c1 * z + c2 * z * z }
    }

    /// A traffic sign read recently.
    public struct Sign: Sendable, Equatable, Identifiable, Codable {
        public var id: Int
        public var cls: SignClass
        public var distance: Double?
        /// Box in the latest image (normalised, top-left origin), nil once out of view.
        public var box: CGRect?

        public init(id: Int, cls: SignClass, distance: Double? = nil, box: CGRect? = nil) {
            self.id = id
            self.cls = cls
            self.distance = distance
            self.box = box
        }
    }

    /// A crossing or stop line on the road ahead (m from the camera).
    public struct Marking: Sendable, Equatable, Identifiable, Codable {
        public var id: Int
        public var kind: MarkingKind
        /// Near edge and, for crossings, far edge (forward distance, m).
        public var near: Double
        public var far: Double?
        /// Lateral extent (m, right positive).
        public var left: Double
        public var right: Double
        /// Set when an alert is about it (STOP line approached fast, crossing ahead).
        public var severity: Severity?

        public init(id: Int, kind: MarkingKind, near: Double, far: Double? = nil, left: Double, right: Double,
                    severity: Severity? = nil) {
            self.id = id
            self.kind = kind
            self.near = near
            self.far = far
            self.left = left
            self.right = right
            self.severity = severity
        }

        /// Depth along the road (m): a crossing's width, a stop line's paint (~40 cm).
        public var depth: Double { far.map { max(0.4, $0 - near) } ?? 0.4 }
    }

    public var objects: [Object]
    /// Crossings and stop lines (M3), nearest first.
    public var markings: [Marking] = []
    /// Lane lines (M3), ego lane first.
    public var lanes: [Lane] = []
    /// Signs read in the last few seconds, newest first.
    public var signs: [Sign] = []
    /// Current speed limit (km/h) and whether the car is over it.
    public var speedLimit: Int?
    /// The limit is the road type's default (town 50, motorway 120…), not a sign that was read.
    public var speedLimitAssumed = false
    public var speeding: Severity?
    /// The traffic light ahead, if one applies.
    public var light: LightState?
    public var lightDistance: Double?
    public var lightArrow: LightArrow?
    /// Ego path: curvature (1/m, positive right) and half width (m).
    public var pathCurvature: Double
    public var pathHalfWidth: Double
    /// Middle of the car relative to the camera (m, positive right).
    public var pathOffset = 0.0
    /// Sideways angle of the phone (slope): the car's forward direction in the image.
    public var heading = 0.0
    /// Highest alert severity, for colouring the path.
    public var pathSeverity: Severity?
    /// Ego speed (m/s), nil when unknown.
    public var egoSpeed: Double?
    public var cameraHeight: Double
    public var pitch: Double
    public var roll: Double

    public init(objects: [Object], pathCurvature: Double = 0, pathHalfWidth: Double = 1.15,
                pathSeverity: Severity? = nil, egoSpeed: Double? = nil, cameraHeight: Double, pitch: Double,
                roll: Double = 0) {
        self.objects = objects
        self.pathCurvature = pathCurvature
        self.pathHalfWidth = pathHalfWidth
        self.pathSeverity = pathSeverity
        self.egoSpeed = egoSpeed
        self.cameraHeight = cameraHeight
        self.pitch = pitch
        self.roll = roll
    }

    public var lead: Object? { objects.first(where: \.isLead) }

    /// Where a road user is heading (M4): points every 0.25 s over the next 2 s (people and
    /// animals) or 1.5 s (riders and vehicles), as offsets in metres from where it is now,
    /// forward along the road and sideways (right positive). The road's frame, not our moving
    /// car's: someone crossing draws a line across the road. Only for things moving sideways
    /// (≥ 0.5 m/s) that matter: people, animals and riders anywhere within 40 m; vehicles moving
    /// towards our path from beside it, or that an alert is about (a cut-in).
    public func predictedPath(_ o: Object) -> [SIMD2<Double>]? {
        guard !o.coasting, o.distance < 40, let rate = o.lateralRate, abs(rate) >= 0.5 else { return nil }
        let walks = o.cls == .person || o.cls == .animal
        let rides = o.cls == .bicycle || o.cls == .motorcycle
        if !walks && !rides {
            guard o.cls.isGrounded else { return nil }
            let offset = o.lateral - pathCentre(at: o.distance)
            let towards = offset * rate < 0 && abs(offset) < 4.5
            guard towards || (o.severity ?? .neutral) >= .caution else { return nil }
        }
        // Over the ground: our speed plus how fast the gap changes. People's range rate is noisy
        // and they mostly cross, so their forward speed is capped at a brisk walk.
        var forward = (egoSpeed ?? 0) + o.rangeRate
        if walks { forward = max(-2.5, min(2.5, forward)) }
        let side = max(-4, min(4, rate))
        let horizon = walks ? 2.0 : 1.5
        return stride(from: 0.0, through: horizon + 0.001, by: 0.25).map { SIMD2(forward * $0, side * $0) }
    }

    /// The ego lane's centre at z when both lines are seen.
    public func laneCentre(at z: Double) -> Double? {
        guard let l = lanes.first(where: { $0.kind == .left }), let r = lanes.first(where: { $0.kind == .right }) else {
            return nil
        }
        return (l.x(at: z) + r.x(at: z)) / 2
    }

    /// Lateral position of the path centre at forward distance z.
    public func pathCentre(at z: Double) -> Double { pathOffset + pathCurvature * z * z / 2 }

    /// A sample scene for previews.
    public static let preview = RoadScene(objects: [
        Object(id: 1, cls: .car, distance: 22, lateral: 0.1, halfWidth: 0.9, rangeRate: -4, ttc: 4.1, inPath: true,
               isLead: true, severity: .caution),
        Object(id: 2, cls: .truck, distance: 38, lateral: -3.6, halfWidth: 1.2, rangeRate: 1),
        Object(id: 3, cls: .person, distance: 14, lateral: 4.2, halfWidth: 0.3),
        Object(id: 4, cls: .car, distance: 55, lateral: 0.3, halfWidth: 0.9),
    ], pathCurvature: 0.002, pathSeverity: .caution, egoSpeed: 13.9, cameraHeight: 1.35, pitch: 0.03)
        .with { s in
            s.lanes = [Lane(c0: -1.75, c1: 0, c2: 0.0008, zMin: 4, zMax: 45, kind: .left),
                       Lane(c0: 1.72, c1: 0, c2: 0.0008, zMin: 4, zMax: 45, kind: .right),
                       Lane(c0: -5.2, c1: 0, c2: 0.0008, zMin: 6, zMax: 35, kind: .other)]
            s.signs = [Sign(id: 1, cls: .speedLimit50, distance: 31, box: CGRect(x: 0.74, y: 0.3, width: 0.025, height: 0.044)),
                       Sign(id: 2, cls: .pedestrianCrossing)]
            s.speedLimit = 50
            s.markings = [Marking(id: 1, kind: .crossing, near: 26, far: 30, left: -5.4, right: 1.9),
                          Marking(id: 2, kind: .stopLine, near: 24.5, left: -1.75, right: 1.7)]
            s.light = .red
            s.lightDistance = 60
            s.lightArrow = .straight
        }

    /// A modified copy.
    public func with(_ change: (inout RoadScene) -> Void) -> RoadScene {
        var copy = self
        change(&copy)
        return copy
    }
}

extension DriveTheme {
    /// Colour of a road user: by alert severity when it has one, else by class (vulnerable road
    /// users amber, cars teal, large vehicles blue).
    public func color(for o: RoadScene.Object) -> Color {
        if let s = o.severity, s >= .caution { return color(s) }
        return color(for: o.cls)
    }

    public func color(for cls: ObjectClass) -> Color {
        switch cls {
        case .person, .bicycle, .motorcycle, .animal: caution
        case .car: accent
        case .bus, .truck, .train: info
        case .trafficLight, .stopSign: .white
        }
    }
}

import SwiftUI

/// How much the 3D road view draws (M6 heat). `reduced` keeps what matters for a glance — the road
/// users nearest and every one being alerted on — and drops the rest: the bought car model (by far
/// the heaviest mesh) for the simple built one, predicted-path arrows except on objects being alerted
/// on, and objects beyond the nearest `reducedObjects`.
public enum SceneQuality: String, Sendable {
    case full, reduced

    public static let reducedObjects = 8

    /// `reduced` from "fair" on: the phone pauses the 3D view at "serious" anyway; the iPad keeps
    /// it (it is the iPad's main screen) at reduced quality.
    public static func forThermal(_ t: ThermalLevel) -> SceneQuality { t >= .fair ? .reduced : .full }

    /// The objects to draw: all at full quality; otherwise every alerted object and the lead, then
    /// the nearest, up to `reducedObjects`.
    public func visible(_ objects: [RoadScene.Object]) -> [RoadScene.Object] {
        guard self == .reduced, objects.count > Self.reducedObjects else { return objects }
        let ranked = objects.sorted { a, b in
            let ka = (a.severity != nil || a.isLead) ? 0 : 1, kb = (b.severity != nil || b.isLead) ? 0 : 1
            return (ka, a.distance) < (kb, b.distance)
        }
        return Array(ranked.prefix(Self.reducedObjects))
    }
}
