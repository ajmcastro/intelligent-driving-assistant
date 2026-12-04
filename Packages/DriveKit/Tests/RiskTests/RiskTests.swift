import DriveCore
import Foundation
import Testing
@testable import Replay
@testable import Risk
@testable import Tracking
@testable import WorldModel

/// Runs a demo scenario's ground-truth boxes (20 fps, 1 px noise, a few misses) through the full
/// pipeline without rendering video. GPS speed updates once a second, as on the phone.
struct ScenarioRun {
    var builder: DemoSessionBuilder
    var outputs: [(t: Double, out: DrivePipeline.Output)] = []
    var events: [AlertEvent] { outputs.flatMap(\.out.events) }

    init(_ b: DemoSessionBuilder, noise: Double = 1.0, seed: UInt64 = 3) {
        builder = b
        let k = b.intrinsics
        var pipeline = DrivePipeline(car: b.car)
        var rng = DemoRandom(seed: seed)
        var t = 0.0
        while t < b.duration {
            var det: [Detection] = []
            if var box = b.leadBox(t, intrinsics: k), rng.uniform() > 0.04 {
                let px = noise / Double(b.width), py = noise / Double(b.height)
                box.x += rng.normal(px); box.y += rng.normal(py)
                box.w += rng.normal(px); box.h += rng.normal(py)
                box.p = 0.85
                det.append(box)
            }
            let ego = EgoState(t: t, speed: b.egoVelocity(floor(t)), yawRate: 0, pitch: b.pitch)
            outputs.append((t, pipeline.process(DetectionFrame(t: t, det: det), ego: ego, intrinsics: k)))
            t += 0.05
        }
    }

    func lead(at t: Double) -> WorldObject? {
        outputs.last { $0.t <= t + 1e-9 }?.out.snapshot.lead
    }
}

@Suite struct WorldModelTests {
    @Test func distanceWithinFivePercentFrom10To40m() throws {
        var b = DemoSessionBuilder.scenario(.stoppedTraffic)
        b.brakeStart = 100  // no braking: approach from 90 m to contact
        b.duration = 6
        let run = ScenarioRun(b)
        var checked = 0
        for (t, out) in run.outputs {
            let truth = b.leadDistance(t)
            guard truth >= 10, truth <= 40, let lead = out.snapshot.lead else { continue }
            let err = abs(lead.distance - truth) / truth
            #expect(err < 0.05, "t \(t): \(lead.distance) vs \(truth)")
            checked += 1
        }
        #expect(checked > 20)
    }

    @Test func closingSpeedAndTTC() throws {
        var b = DemoSessionBuilder.scenario(.stoppedTraffic)
        b.brakeStart = 100
        let run = ScenarioRun(b)
        // Closing speed averaged over 3.5–4.5 s (single frames are noisy by design: the filter
        // follows real changes quickly).
        let rates = run.outputs.filter { $0.t >= 3.5 && $0.t <= 4.5 }.compactMap { $0.out.snapshot.lead?.rangeRate }
        let mean = rates.reduce(0, +) / Double(rates.count)
        #expect(abs(mean + b.egoSpeed) < 0.7, "mean v \(mean)")
        // At t = 4 s: 34.4 m to the stopped car, closing at 13.9 m/s → TTC to bumper ≈ 2.34 s.
        let lead = try #require(run.lead(at: 4))
        let truthTTC = (b.leadDistance(4) - b.car.cameraBehindBumper) / b.egoSpeed
        let ttc = try #require(lead.ttc)
        #expect(abs(ttc - truthTTC) / truthTTC < 0.12, "ttc \(ttc) vs \(truthTTC)")
        #expect(lead.inPath)
    }

    @Test func objectOutsideCurvedPathIsNotInPath() {
        var world = WorldModel(config: .init(car: .cx5))
        let k = CameraIntrinsics.fromHorizontalFOV(degrees: 68, width: 1280, height: 720)
        // A car straight ahead at ~30 m while turning right on a 100 m radius: the path bends
        // 4.5 m right at 30 m, so the car is outside it.
        var tracker = ByteTracker()
        let box = Detection(cls: .car, p: 0.9, x: 0.5 - 0.0325, y: 0.45, w: 0.065, h: 0.06)
        var snap: WorldSnapshot?
        for i in 0..<5 {
            let t = Double(i) * 0.05
            let tracks = tracker.update(DetectionFrame(t: t, det: [box]))
            snap = world.update(tracks: tracks, ego: EgoState(t: t, speed: 14, yawRate: 0.14, pitch: 0.03), intrinsics: k)
        }
        #expect(snap?.objects.count == 1)
        #expect(snap?.objects.first?.inPath == false)
        #expect(snap?.leadID == nil)
        #expect(abs((snap?.path.centre(at: 30) ?? 0) - 4.5) < 0.01)
    }
}

@Suite struct ScenarioTests {
    @Test(arguments: [1, 2, 3] as [UInt64])
    func stoppedTrafficWarnsEarlyEnough(seed: UInt64) throws {
        let b = DemoSessionBuilder.scenario(.stoppedTraffic)
        let run = ScenarioRun(b, seed: seed)
        let outcome = try #require(LabelEvaluator.evaluate(b.labels, events: run.events, videoStart: 0).first)
        print("stopped-traffic seed \(seed): \(outcome)")
        #expect(outcome.passed, "\(outcome)  events: \(run.events.map { "\($0.event) \($0.kind) \($0.t)" })")
    }

    @Test(arguments: [1, 2, 3, 4, 5] as [UInt64])
    func leadBrakingWarns(seed: UInt64) throws {
        let b = DemoSessionBuilder.scenario(.leadBraking)
        let run = ScenarioRun(b, seed: seed)
        let outcome = try #require(LabelEvaluator.evaluate(b.labels, events: run.events, videoStart: 0).first)
        #expect(outcome.passed, "\(outcome)  events: \(run.events.map { "\($0.event) \($0.kind) \($0.t)" })")
        print("lead-braking seed \(seed): \(outcome)")
        // Nothing before the lead car starts braking at 6 s.
        #expect(!run.events.contains { $0.event == .start && $0.t < 6 })
    }

    @Test(arguments: [DemoSessionBuilder.Scenario.following, .steady])
    func normalDrivingDoesNotWarn(_ s: DemoSessionBuilder.Scenario) throws {
        let b = DemoSessionBuilder.scenario(s)
        for seed in [1, 2, 3, 4, 5, 6] as [UInt64] {  // different noise each time
            let run = ScenarioRun(b, noise: 1.5, seed: seed)
            let outcome = try #require(LabelEvaluator.evaluate(b.labels, events: run.events, videoStart: 0).first)
            #expect(outcome.passed, "\(s) seed \(seed): \(run.events.map { "\($0.event) \($0.kind) \($0.t)" })")
        }
    }

    @Test func labelsMatchKinematics() throws {
        let b = DemoSessionBuilder.scenario(.stoppedTraffic)
        let collision = try #require(b.noReactionCollisionTime())
        // 90 m − 1.9 m bumper at 13.9 m/s.
        #expect(abs(collision - (90 - b.car.cameraBehindBumper) / b.egoSpeed) < 0.02)
        #expect(DemoSessionBuilder.scenario(.steady).noReactionCollisionTime() == nil)
    }
}

@Suite struct AlertEngineTests {
    func hazard(_ kind: HazardKind = .forwardCollision, level: AlertLevel = .warning, obj: Int = 1) -> Hazard {
        Hazard(kind: kind, level: level, objectID: obj, cls: .car, distance: 20, ttc: 2, side: .centre, value: 2)
    }

    @Test func singleFrameHazardDoesNotAlert() {
        var e = AlertEngine()
        #expect(e.update([hazard()], at: 0).state.active.isEmpty)
        #expect(e.update([], at: 0.05).state.active.isEmpty)
        #expect(e.update([], at: 1).events.isEmpty)
    }

    @Test func persistsThenStaysForMinimumTime() {
        var e = AlertEngine()
        var t = 0.0
        var started: Double?
        while t < 0.4 {
            let r = e.update([hazard()], at: t)
            if started == nil, r.events.contains(where: { $0.event == .start }) { started = t }
            t += 0.05
        }
        #expect(started != nil && started! >= 0.2 - 1e-9)
        // Hazard gone; alert stays until min display (1.5 s from start) and release (0.7 s).
        var ended: Double?
        while t < 3 {
            if e.update([], at: t).events.contains(where: { $0.event == .end }) { ended = ended ?? t }
            t += 0.05
        }
        #expect(ended != nil && ended! >= started! + 1.5 - 1e-9)
    }

    @Test func cooldownSilencesRepeatButCriticalBreaksThrough() {
        var e = AlertEngine()
        var t = 0.0
        func run(_ h: [Hazard], for d: Double) -> [AlertEvent] {
            var ev: [AlertEvent] = []
            let end = t + d
            while t < end { ev += e.update(h, at: t).events; t += 0.05 }
            return ev
        }
        _ = run([hazard()], for: 0.5)
        _ = run([], for: 2.5)  // ended
        #expect(run([hazard()], for: 0.5).filter { $0.event == .start }.isEmpty)  // cooling down
        #expect(run([hazard(.brakeNow, level: .critical)], for: 0.3).contains { $0.event == .start && $0.kind == .brakeNow })
    }

    @Test func brakeNowReplacesForwardWarningOnSameObject() {
        var e = AlertEngine()
        var t = 0.0
        while t < 0.5 { _ = e.update([hazard()], at: t); t += 0.05 }
        var state = AlertState()
        while t < 0.8 {
            state = e.update([hazard(), hazard(.brakeNow, level: .critical)], at: t).state
            t += 0.05
        }
        #expect(state.primary?.kind == .brakeNow)
        #expect(state.active.count == 1)
    }
}

@Suite(.serialized) struct SessionRiskRunnerTests {
    @Test func stoppedTrafficSessionPassesItsLabels() async throws {
        var b = DemoSessionBuilder.scenario(.stoppedTraffic)
        b.width = 640
        b.height = 360
        b.duration = 7
        let root = FileManager.default.temporaryDirectory.appending(path: "ida-risk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try await b.build(in: root)
        let session = try RecordedSession(folder: folder)
        #expect(!session.detections.isEmpty)
        let labels = try #require(try SessionLabels.read(from: folder))
        let result = SessionRiskRunner.run(session)
        #expect(!result.tracks.isEmpty)
        let outcomes = LabelEvaluator.evaluate(labels, events: result.events, videoStart: result.videoStart)
        let allPassed = outcomes.allSatisfy(\.passed)
        #expect(allPassed, "\(outcomes)")
    }
}


