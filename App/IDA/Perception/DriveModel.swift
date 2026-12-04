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
    /// Plays tones and speech for new Warning/Critical alerts.
    let sounder = AlertSounder()

    private var pipeline: DrivePipeline
    private(set) var car: CarProfile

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
    func reset() {
        pipeline.reset()
        clear()
    }

    private func clear() {
        scene = nil
        alert = nil
        lastTime = 0
    }

    /// Processes one detection result. Returns the pipeline output so the caller can log it.
    @discardableResult
    func process(_ frame: DetectionFrame, ego: EgoState, roll: Double, intrinsics k: CameraIntrinsics,
                 sound: Bool = true) -> DrivePipeline.Output {
        let out = pipeline.process(frame, ego: ego, intrinsics: k)
        lastTime = frame.t
        scene = Self.scene(out, roll: roll, car: car)
        let primary = out.alerts.primary
        alert = primary.map(Self.presentation)
        if let p = primary { alertSide = Self.side(p.side) }
        if sound {
            for e in out.events where e.event != .end {
                sounder.play(level: e.level, text: e.kind.text)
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
                             coasting: o.coasting, severity: severityByObject[o.id])
        }
        // The path takes the colour of an alert on something in it.
        let pathSeverity = out.alerts.active
            .filter { a in a.objectID.map { id in s.objects.first { $0.id == id }?.inPath ?? false } ?? false }
            .map { severity($0.level) }.max()
        return RoadScene(objects: objects, pathCurvature: s.path.curvature, pathHalfWidth: s.path.halfWidth,
                         pathSeverity: pathSeverity, egoSpeed: s.ego.speed, cameraHeight: car.cameraHeight,
                         pitch: s.ego.pitch, roll: roll)
    }

    static func presentation(_ a: ActiveAlert) -> AlertPresentation {
        var parts: [String] = []
        if let d = a.distance { parts.append("\(Int(d.rounded())) m") }
        if let ttc = a.ttc, ttc < 10, a.kind != .shortHeadway { parts.append(String(format: "%.1f s", ttc)) }
        return AlertPresentation(id: a.id, title: a.kind.text, detail: parts.isEmpty ? nil : parts.joined(separator: " · "),
                                 severity: severity(a.level), systemImage: symbol(a), side: side(a.side))
    }

    static func symbol(_ a: ActiveAlert) -> String {
        switch a.cls {
        case .person: return "figure.walk"
        case .bicycle: return "bicycle"
        case .motorcycle: return "motorcycle"
        default: break
        }
        switch a.kind {
        case .brakeNow: return "exclamationmark.octagon.fill"
        case .forwardCollision: return "car.rear.fill"
        case .leadBraking: return "car.rear.and.tire.marks"
        case .shortHeadway: return "arrow.down.and.line.horizontal.and.arrow.up"
        }
    }
}
