import CoreGraphics
import DriveCore
import DriveUI
import Foundation
import Observation
import os
import Risk
import WorldModel

/// Keeps the last couple of seconds of motion samples so the pipeline can average the yaw rate.
///
/// Swift note: Core Motion delivers ~100 samples a second on its own queue; the pipeline runs on
/// the main actor. A lock-protected ring buffer (`OSAllocatedUnfairLock`) lets both sides use it.
final class MotionHistory: Sendable {
    private let buffer = OSAllocatedUnfairLock<[MotionSample]>(initialState: [])
    private let keep: Double = 2

    func append(_ s: MotionSample) {
        buffer.withLock { b in
            b.append(s)
            if let first = b.first, s.t - first.t > keep + 0.5 {
                b.removeAll { s.t - $0.t > keep }
            }
        }
    }

    /// Samples in (t − window, t].
    func recent(until t: Double, window: Double = 0.3) -> [MotionSample] {
        buffer.withLock { b in b.filter { $0.t > t - window && $0.t <= t } }
    }

    func clear() { buffer.withLock { $0.removeAll() } }
}

/// Runs tracking → world model → risk → alerts on each detection result (live or replay) and
/// turns the result into what the screen draws (`RoadScene`, `AlertPresentation`).
@Observable
@MainActor
final class DriveModel {
    private(set) var scene: RoadScene?
    private(set) var alert: AlertPresentation?
    private(set) var alertSide: AlertPresentation.Side = .centre
    /// Host time of the last processed frame.
    private(set) var lastTime: Double = 0
    /// Speed limit, signs and light ahead (M3).
    private(set) var road = RoadState()
    /// Plays tones and speech for new Warning/Critical alerts.
    let sounder = AlertSounder()

    private var pipeline: DrivePipeline
    private(set) var car: CarProfile

    /// The phone's sideways angle and offset, once this drive has measured them from lane lines.
    var measuredMount: (heading: Double, offset: Double)? {
        let m = pipeline.world.mount
        return m.measured ? (m.heading, m.offset) : nil
    }

    init(car: CarProfile = .cx5) {
        self.car = car
        pipeline = DrivePipeline(car: car)
    }

    func configure(car: CarProfile) {
        guard car != self.car else { return }
        self.car = car
        pipeline = DrivePipeline(car: car)
        clear()
    }

    /// Forgets all tracks and alerts (after a seek, or when detection is turned off).
    /// - Parameter keepLimit: keep the speed limit (detector restart while driving); replay seeks
    ///   pass false, since the signs that set it may lie elsewhere in the drive.
    func reset(keepLimit: Bool = true) {
        if keepLimit { pipeline.reset() } else { pipeline.clear() }
        clear()
    }

    private func clear() {
        scene = nil
        alert = nil
        lastTime = 0
        road = RoadState()
    }

    /// Processes one detection result. Returns the pipeline output so the caller can log it.
    @discardableResult
    func process(_ frame: DetectionFrame, road roadFrame: RoadFrame? = nil, ego: EgoState, roll: Double,
                 intrinsics k: CameraIntrinsics, sound: Bool = true) -> DrivePipeline.Output {
        let out = pipeline.process(frame, road: roadFrame, ego: ego, intrinsics: k)
        lastTime = frame.t
        road = out.road
        scene = Self.scene(out, roll: roll, car: car)
        let primary = out.alerts.primary
        alert = primary.map(Self.presentation)
        if let p = primary { alertSide = Self.side(p.side) }
        if sound {
            for e in out.events where e.event != .end {
                sounder.play(level: e.level, speech: e.speech)
            }
        }
        return out
    }

    // MARK: - Mapping to the UI types

    static func severity(_ level: AlertLevel) -> Severity {
        switch level {
        case .info: .info
        case .caution: .caution
        case .warning: .warning
        case .critical: .critical
        }
    }

    static func side(_ s: WorldObject.Side) -> AlertPresentation.Side {
        switch s {
        case .left: .left
        case .centre: .centre
        case .right: .right
        }
    }

    static func scene(_ out: DrivePipeline.Output, roll: Double, car: CarProfile) -> RoadScene {
        let s = out.snapshot
        var severityByObject: [Int: Severity] = [:]
        for a in out.alerts.active {
            guard let id = a.objectID else { continue }
            severityByObject[id] = max(severityByObject[id] ?? .neutral, severity(a.level))
        }
        let objects = s.objects.map { o in
            RoadScene.Object(id: o.id, cls: o.cls, distance: o.distance, lateral: o.lateral, halfWidth: o.halfWidth,
                             rangeRate: o.rangeRate, ttc: o.ttc, inPath: o.inPath, isLead: o.id == s.leadID,
                             coasting: o.coasting, severity: severityByObject[o.id],
                             braking: (o.brakeLamp ?? 0) > 0.6,
                             signal: o.turnSignal.map { s in
                                 switch s {
                                 case .left: .left
                                 case .right: .right
                                 case .hazard: .hazard
                                 }
                             },
                             // Over the ground: turning sweeps everything sideways by yaw rate × distance.
                             lateralRate: o.lateralRate.map { $0 + s.ego.yawRate * o.distance },
                             child: o.child == true)
        }
        // The path takes the colour of an alert on something in it.
        let pathSeverity = out.alerts.active
            .filter { a in a.objectID.map { id in s.objects.first { $0.id == id }?.inPath ?? false } ?? false }
            .map { severity($0.level) }.max()
        var scene = RoadScene(objects: objects, pathCurvature: max(-0.05, min(0.05, s.path.curvature)), pathHalfWidth: s.path.halfWidth,
                              pathSeverity: pathSeverity, egoSpeed: s.ego.speed, cameraHeight: car.cameraHeight,
                              pitch: s.ego.pitch, roll: roll)
        scene.pathOffset = s.path.offset
        scene.heading = s.heading

        // M3: lanes (the one being crossed in the alert colour), signs, limit, light.
        let departure = out.alerts.active.first { $0.kind == .laneDeparture }
        func lane(_ b: LaneBoundary, _ kind: RoadScene.Lane.Kind) -> RoadScene.Lane {
            let crossing = departure.map { ($0.side == .left && kind == .left) || ($0.side == .right && kind == .right) } ?? false
            return RoadScene.Lane(c0: b.c0, c1: b.c1, c2: b.c2, zMin: b.zMin, zMax: b.zMax, kind: kind,
                                  severity: crossing ? departure.map { severity($0.level) } : nil)
        }
        if let l = s.lanes {
            scene.lanes = [l.left.map { lane($0, .left) }, l.right.map { lane($0, .right) }].compactMap { $0 }
                + l.others.map { lane($0, .other) }
        }
        scene.signs = out.road.signs.map { sign in
            RoadScene.Sign(id: sign.id, cls: sign.cls, distance: sign.distance,
                           box: sign.lastSeen == s.t ? CGRect(x: sign.x, y: sign.y, width: sign.w, height: sign.h) : nil)
        }
        // Crossings and stop lines, in the alert colour when an alert is about them.
        let stopAlert = out.alerts.active.first { $0.kind == .stopAhead }.map { severity($0.level) }
        let crossingAlert = out.alerts.active.first { $0.kind == .crossingAhead }.map { severity($0.level) }
        let firstLine = s.markings.first { $0.kind == .stopLine && $0.inPath }?.id
        let firstCrossing = s.markings.first { $0.kind == .crossing && $0.inPath }?.id
        scene.markings = s.markings.map { m in
            RoadScene.Marking(id: m.id, kind: m.kind, near: m.near, far: m.far, left: m.left, right: m.right,
                              severity: m.id == firstLine ? stopAlert : m.id == firstCrossing ? crossingAlert : nil)
        }
        scene.speedLimit = out.road.speedLimit
        scene.speedLimitAssumed = out.road.limitAssumed
        scene.speeding = out.alerts.active.first { $0.kind == .speeding }.map { severity($0.level) }
        scene.light = out.road.light?.state
        scene.lightDistance = out.road.light?.distance
        scene.lightArrow = out.road.light?.arrow
        return scene
    }

    static func presentation(_ a: ActiveAlert) -> AlertPresentation {
        var parts: [String] = []
        switch a.kind {
        case .speeding:
            if let over = a.value { parts.append("+\(Int(over.rounded())) km/h") }
        case .laneDeparture:
            break
        default:
            // Distance only: a glance takes in one number, and metres mean more than seconds to collision.
            if let d = a.distance { parts.append("\(Int(d.rounded())) m") }
        }
        return AlertPresentation(id: a.id, title: a.text, detail: parts.isEmpty ? nil : parts.joined(separator: " · "),
                                 severity: severity(a.level), systemImage: symbol(a), side: side(a.side))
    }

    static func symbol(_ a: ActiveAlert) -> String {
        switch a.cls {
        case .person: return a.child == true ? "figure.and.child.holdinghands" : "figure.walk"
        case .bicycle: return "bicycle"
        case .motorcycle: return "motorcycle"
        default: break
        }
        return symbol(kind: a.kind, child: a.child)
    }

    /// The alert's icon from its kind alone (trip summary, where the object class isn't kept).
    static func symbol(kind: HazardKind, child: Bool?) -> String {
        if kind == .pedestrianEntering, child == true { return "figure.and.child.holdinghands" }
        switch kind {
        case .brakeNow: return "exclamationmark.octagon.fill"
        case .forwardCollision: return "car.rear.fill"
        case .leadBraking: return "car.rear.and.tire.marks"
        case .shortHeadway: return "arrow.down.and.line.horizontal.and.arrow.up"
        case .speeding: return "gauge.with.dots.needle.67percent"
        case .redLight: return "hand.raised.fill"
        case .stopAhead: return "octagon.fill"
        case .crossingAhead: return "figure.walk"
        case .laneDeparture: return "road.lanes"
        case .cutIn: return "arrow.triangle.merge"
        case .pedestrianEntering: return "figure.walk.motion"
        case .pedestrianWaiting: return "figure.stand"
        case .cyclistAhead: return "bicycle"
        case .animalOnRoad: return "pawprint.fill"
        }
    }
}
