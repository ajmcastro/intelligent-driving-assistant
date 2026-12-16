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
            let road = b.writesRoad ? b.roadFrame(t, host: t, index: nil, intrinsics: k) : nil
            outputs.append((t, pipeline.process(DetectionFrame(t: t, det: det), road: road, ego: ego, intrinsics: k)))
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

    @Test(arguments: Array(1...30) as [UInt64])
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


@Test func slowFramesStillAlertButAMissedFrameRestarts() {
    let red = Hazard(kind: .redLight, level: .warning, objectID: nil, cls: nil, distance: 30, ttc: nil,
                     side: .centre, value: 4)
    func starts(_ frames: [(Double, Bool)]) -> Int {
        var engine = AlertEngine()
        return frames.flatMap { t, seen in engine.update(seen ? [red] : [], at: t).events }.filter { $0.event == .start }.count
    }
    #expect(starts([(0, true), (0.3, true)]) == 1)  // 3 frames per second
    #expect(starts([(0, true), (0.3, false), (0.6, true)]) == 0)
    #expect(starts([(0, true), (2, true)]) == 0)
}

@Test func anEarlierFalseAlertIsNotCountedAsTheWarning() throws {
    func start(_ t: Double) -> AlertEvent { AlertEvent(t: t, event: .start, id: 1, kind: .redLight, level: .warning) }
    let labels = SessionLabels(expectations: [
        .init(shouldWarn: true, kinds: ["red_light"], eventTime: 20, lead: 2.5, from: 10),
    ])
    let early = try #require(LabelEvaluator.evaluate(labels, events: [start(5)], videoStart: 0).first)
    #expect(!early.passed)
    let both = try #require(LabelEvaluator.evaluate(labels, events: [start(5), start(17)], videoStart: 0).first)
    #expect(both.passed && both.warnedAt == 17)
}

@Test func aMissedPedestrianWarningDoesNotCountWhileTheDriverSlows() throws {
    // Speed over time (video starts at host time 0); the person steps in at 10 s, no alert.
    func tracks(_ speed: @escaping (Double) -> Double) -> [TracksFrame] {
        stride(from: 0.0, through: 12, by: 0.5).map { t in
            TracksFrame(WorldSnapshot(t: t, ego: EgoState(t: t, speed: speed(t), yawRate: 0, pitch: 0.03, accel: 0),
                                      path: EgoPath(curvature: 0, halfWidth: 1.2), objects: [], leadID: nil))
        }
    }
    let labels = SessionLabels(expectations: [
        .init(shouldWarn: true, kinds: ["pedestrian"], eventTime: 10, lead: 1, from: 2),
        .init(shouldWarn: true, kinds: ["cut_in"], eventTime: 10, lead: 0, from: 2),
    ])
    let slowing = LabelEvaluator.evaluate(labels, events: [], videoStart: 0, tracks: tracks { $0 < 7 ? 8 : 8 - ($0 - 7) * 1.2 })
    #expect(slowing.map(\.discounted) == [true, false])  // only pedestrians are left out
    let steady = LabelEvaluator.evaluate(labels, events: [], videoStart: 0, tracks: tracks { _ in 8 })
    #expect(steady.map(\.discounted) == [false, false] && steady.allSatisfy { !$0.passed })
}

@Test func turnSignalLabelsAreScoredOnTheTrackUnderTheBox() {
    // Two cars side by side; the right one blinks right from 1 s. Video starts at host time 100.
    func frame(_ t: Double) -> TracksFrame {
        func car(_ id: Int, x: Double, signal: TurnSignal?) -> WorldObject {
            WorldObject(id: id, cls: .car, box: Detection(cls: .car, p: 0.9, x: x, y: 0.5, w: 0.1, h: 0.08),
                        distance: 20, distanceStd: 1, source: .ground, lateral: x < 0.5 ? -1.8 : 1.8, halfWidth: 0.9,
                        rangeRate: 0, rangeAccel: 0, rangeAccelStd: 0.1, ttc: nil, headway: nil, inPath: false,
                        coasting: false, turnSignal: signal)
        }
        let w = WorldSnapshot(t: 100 + t, ego: EgoState(t: 100 + t, speed: 10, yawRate: 0, pitch: 0.03, accel: 0),
                              path: EgoPath(curvature: 0, halfWidth: 1.2),
                              objects: [car(1, x: 0.3, signal: nil), car(2, x: 0.6, signal: t >= 1 ? .right : nil)], leadID: nil)
        return TracksFrame(w)
    }
    let tracks = stride(from: 0.0, through: 3, by: 0.1).map(frame)
    func label(_ x: Double, _ side: String) -> SessionLabels.Signal {
        .init(t: 1.5, box: .init(x: x + 0.005, y: 0.5, w: 0.1, h: 0.08), side: side, from: 0.5, to: 2.5)
    }
    let labels = SessionLabels(expectations: [], signals: [
        label(0.6, "right"), label(0.6, "left"), label(0.3, "none"), label(0.3, "right"), label(0.9, "right"),
    ])
    let out = LabelEvaluator.signals(labels, tracks: tracks, videoStart: 100)
    #expect(out.map(\.passed) == [true, false, true, false, false])
    #expect(out.map(\.track) == [2, 2, 1, 1, nil])
    #expect(out[1].read == .right)
}

@Suite struct RoadTests {
    func sign(_ cls: SignClass, x: Double = 0.7, p: Double = 0.9) -> SignDetection {
        SignDetection(cls: cls, p: p, pd: 0.8, x: x, y: 0.3, w: 0.03, h: 0.05)
    }

    let k = CameraIntrinsics.fromHorizontalFOV(degrees: 68, width: 1280, height: 720)

    @Test func speedLimitNeedsTwoSightingsAndEndsOnEndSign() {
        var tracker = RoadTracker()
        var s = tracker.update(RoadFrame(t: 0, signs: [sign(.speedLimit50)]), t: 0, intrinsics: k)
        #expect(s.speedLimit == nil)
        s = tracker.update(RoadFrame(t: 0.2, signs: [sign(.speedLimit50, x: 0.71)]), t: 0.2, intrinsics: k)
        #expect(s.speedLimit == 50)
        #expect(s.signs.first?.cls == .speedLimit50)
        // Seen again: still one sign.
        s = tracker.update(RoadFrame(t: 0.4, signs: [sign(.speedLimit50, x: 0.72)]), t: 0.4, intrinsics: k)
        #expect(s.signs.count == 1)
        for t in [3.0, 3.2] {
            s = tracker.update(RoadFrame(t: t, signs: [sign(.endSpeedLimit)]), t: t, intrinsics: k)
        }
        #expect(s.speedLimit == nil)
        // A reset (seek) keeps the limit; signs are forgotten.
        for t in [4.0, 4.2] { s = tracker.update(RoadFrame(t: t, signs: [sign(.speedLimit90)]), t: t, intrinsics: k) }
        tracker.reset()
        s = tracker.update(nil, t: 5, intrinsics: k)
        #expect(s.speedLimit == 90)
        #expect(s.signs.isEmpty)
    }

    /// A lower limit far right of the road (an exit's or slip road's) is not applied; the same sign
    /// beside our road is.
    @Test func lowerLimitFarOffTheRoadIsNotOurs() {
        var tracker = RoadTracker()
        var s = RoadState()
        var t = 0.0
        func pass(_ cls: SignClass, x: Double) {
            for _ in 0..<2 { s = tracker.update(RoadFrame(t: t, signs: [sign(cls, x: x)]), t: t, intrinsics: k, speed: 20); t += 0.2 }
            for _ in 0..<10 { s = tracker.update(nil, t: t, intrinsics: k, speed: 20); t += 0.2 }
            _ = tracker.update(nil, t: t + 7, intrinsics: k, speed: 20)  // sign off the display
            t += 7.2
        }
        pass(.speedLimit90, x: 0.7)
        #expect(s.speedLimit == 90)
        pass(.speedLimit50, x: 0.95)  // about 9 m right
        #expect(s.speedLimit == 90)
        pass(.speedLimit50, x: 0.7)  // about 4 m right
        #expect(s.speedLimit == 50)
    }

    @Test func signSeenAgainAfterAGapIsNotListedTwice() {
        var tracker = RoadTracker()
        var s = RoadState()
        for t in [0.0, 0.2] { s = tracker.update(RoadFrame(t: t, signs: [sign(.townExit, x: 0.55)]), t: t, intrinsics: k) }
        #expect(s.signs.count == 1)
        // 1.5 s without a reading (slow road models), then the same panel, moved on in the image.
        for t in [1.7, 1.9] { s = tracker.update(RoadFrame(t: t, signs: [sign(.townExit, x: 0.75)]), t: t, intrinsics: k) }
        #expect(s.signs.count == 1)
        #expect(s.signs.first?.lastSeen == 1.9)
        // Once it has left the display, a later sign of the same class is a new one.
        _ = tracker.update(nil, t: 9, intrinsics: k)
        for t in [9.0, 9.2] { s = tracker.update(RoadFrame(t: t, signs: [sign(.townExit)]), t: t, intrinsics: k) }
        #expect(s.signs.count == 1 && s.signs.first?.confirmed == 9.2)
    }

    @Test func lowConfidenceAndFarApartSightingsDoNotConfirm() {
        var tracker = RoadTracker()
        _ = tracker.update(RoadFrame(t: 0, signs: [sign(.speedLimit30, p: 0.4)]), t: 0, intrinsics: k)
        var s = tracker.update(RoadFrame(t: 0.2, signs: [sign(.speedLimit30, p: 0.4)]), t: 0.2, intrinsics: k)
        #expect(s.speedLimit == nil)
        _ = tracker.update(RoadFrame(t: 1, signs: [sign(.speedLimit30)]), t: 1, intrinsics: k)
        s = tracker.update(RoadFrame(t: 2.5, signs: [sign(.speedLimit30)]), t: 2.5, intrinsics: k)
        #expect(s.speedLimit == nil)
    }

    @Test func speedingToleranceAndLevels() {
        let rules = RoadRules()
        func hazards(kmh: Double, limit: Int) -> [Hazard] {
            let w = WorldSnapshot(t: 0, ego: EgoState(t: 0, speed: kmh / 3.6, pitch: 0.03),
                                  path: EgoPath(curvature: 0, halfWidth: 1.2), objects: [], leadID: nil)
            return rules.evaluate(RoadState(speedLimit: limit), world: w, car: .cx5).filter { $0.kind == .speeding }
        }
        #expect(hazards(kmh: 56, limit: 50).isEmpty)  // radar margin: 7 km/h up to 100
        #expect(hazards(kmh: 58, limit: 50).first?.level == .caution)
        #expect(hazards(kmh: 75, limit: 50).first?.level == .warning)
        #expect(hazards(kmh: 128, limit: 120).isEmpty)  // 7 % on fast roads
        #expect(!hazards(kmh: 130, limit: 120).isEmpty)
    }

    @Test func laneFitRecoversQuadratic() throws {
        let pts = stride(from: 4.0, through: 50, by: 2).map { z in (x: -1.8 + 0.01 * z + 0.0004 * z * z, z: z) }
        let line = try #require(LaneBoundary.fit(pts, p: 0.9))
        #expect(abs(line.c0 + 1.8) < 0.05)
        #expect(abs(line.x(at: 40) - pts.first { $0.z == 40 }!.x) < 0.05)
    }

    @Test func lanesFromDemoMatchTheDrawnRoad() throws {
        let run = ScenarioRun(DemoSessionBuilder.scenario(.following))
        let lanes = try #require(run.outputs.last?.out.snapshot.lanes)
        let l = try #require(lanes.left), r = try #require(lanes.right)
        #expect(abs(l.x(at: 10) + 1.75) < 0.15)
        #expect(abs(r.x(at: 10) - 1.725) < 0.15)
        #expect(abs(lanes.width! - 3.475) < 0.25)
        #expect(abs(lanes.lateralSpeed) < 0.1)
    }

    @Test func roadRulesScenarioWarnsSpeedingThenRedLight() throws {
        let b = DemoSessionBuilder.scenario(.roadRules)
        let starts = ScenarioRun(b).events.filter { $0.event == .start }
        let speeding = try #require(starts.first { $0.kind == .speeding })
        #expect(speeding.t < 11.5)
        let red = try #require(starts.first { $0.kind == .redLight })
        let pass = (b.lights[0].s - b.car.cameraBehindBumper) / b.egoSpeed
        #expect(pass - red.t >= 3)
        #expect(!starts.contains { $0.kind == .forwardCollision || $0.kind == .brakeNow })
    }

    /// The light chosen after two frames with these lights. `h` is the height in pixels (720p).
    private func chosen(_ lights: [(LightState, LightArrow?, h: Double)], speed: Double = 13.9,
                        tracker: inout RoadTracker, from t0: Double = 0) -> RelevantLight? {
        let det = lights.enumerated().map { i, l in
            LightDetection(state: l.0, p: 0.9, x: 0.4 + 0.08 * Double(i), y: 0.2, w: l.h * 0.35 / 1280, h: l.h / 720,
                           arrow: l.1, arrowP: l.1 == nil ? nil : 0.9)
        }
        var s = RoadState()
        for t in [t0, t0 + 0.1] { s = tracker.update(RoadFrame(t: t, lights: det), t: t, intrinsics: k, speed: speed) }
        return s.light
    }

    @Test func turnArrowsGiveWayToTheLightForGoingStraight() {
        var a = RoadTracker(), b = RoadTracker(), c = RoadTracker()
        // A bigger red left arrow beside a green straight arrow: green.
        #expect(chosen([(.red, .left, 40), (.green, .straight, 36)], tracker: &a)?.state == .green)
        // A bigger green right arrow beside a plain red: red.
        #expect(chosen([(.green, .right, 40), (.red, .circle, 36)], tracker: &b)?.state == .red)
        // A red arrow on its own counts too, once no other light has shown up for a second.
        #expect(chosen([(.red, .left, 40)], tracker: &c) == nil)
        _ = chosen([(.red, .left, 40)], tracker: &c, from: 0.6)
        let only = chosen([(.red, .left, 40)], tracker: &c, from: 1.1)
        #expect(only?.state == .red && only?.arrow == .left)
    }

    /// A green straight-on arrow beside a red disc: the red is for turning traffic.
    @Test func greenStraightArrowBeatsARedDiscBesideIt() {
        var t = RoadTracker()
        #expect(chosen([(.red, .circle, 40), (.green, .straight, 36)], tracker: &t)?.state == .green)
    }

    /// While turning (in the junction already) a red ahead is the other road's; and a red seen
    /// among many more greens is another lane's.
    @Test func redIsIgnoredWhileTurningOrOutvotedByGreens() {
        let red = LightDetection(state: .red, p: 0.9, x: 0.45, y: 0.2, w: 14 / 1280, h: 40 / 720)
        let green = LightDetection(state: .green, p: 0.9, x: 0.6, y: 0.2, w: 10 / 1280, h: 28 / 720)
        func last(_ lights: [LightDetection], yawRate: Double) -> RelevantLight? {
            var tracker = RoadTracker()
            var out: RelevantLight?
            for i in 0..<30 {
                let t = Double(i) * 0.1
                out = tracker.update(RoadFrame(t: t, lights: lights), t: t, intrinsics: k, speed: 8, yawRate: yawRate).light
            }
            return out
        }
        #expect(last([red], yawRate: 0)?.state == .red)
        #expect(last([red], yawRate: 0.3)?.state != .red)  // 0.3 rad/s: 50° in 3 s
        #expect(last([red, green, green.moved(by: 0.05), green.moved(by: 0.1)], yawRate: 0)?.state != .red)
    }

    /// Mostly green ahead counts as a green junction (no STOP reminder) even when the light picked
    /// is a red beside the greens.
    @Test func greensOutnumberingARedMakeAGreenJunction() {
        let red = LightDetection(state: .red, p: 0.9, x: 0.45, y: 0.2, w: 14 / 1280, h: 40 / 720)
        let green = LightDetection(state: .green, p: 0.9, x: 0.6, y: 0.2, w: 10 / 1280, h: 28 / 720)
        var tracker = RoadTracker()
        var state = RoadState()
        for i in 0..<15 {
            let t = Double(i) * 0.1
            state = tracker.update(RoadFrame(t: t, lights: [red, green, green.moved(by: 0.05), green.moved(by: 0.1)]),
                                   t: t, intrinsics: k, speed: 8)
        }
        #expect(state.greenLightSeen != nil)
    }

    /// Weak greens (detector 0.25–0.5) among reds still mark a junction run by lights (no STOP
    /// reminder); the same light turning amber forgets it.
    @Test func weakGreensAmongRedsMakeALitJunctionUntilAmber() {
        func light(_ s: LightState, x: Double, pd: Double) -> LightDetection {
            var l = LightDetection(state: s, p: 0.9, x: x, y: 0.2, w: 14 / 1280, h: 40 / 720)
            l.pd = pd
            return l
        }
        let reds = [light(.red, x: 0.45, pd: 0.9), light(.red, x: 0.5, pd: 0.9)]
        func run(_ frames: [[LightDetection]]) -> RoadState {
            var tracker = RoadTracker()
            var state = RoadState()
            for (i, lights) in frames.enumerated() {
                let t = Double(i) * 0.1
                state = tracker.update(RoadFrame(t: t, lights: lights), t: t, intrinsics: k, speed: 8)
            }
            return state
        }
        let green = light(.green, x: 0.6, pd: 0.3), amber = light(.yellow, x: 0.6, pd: 0.3)
        let lit = run(Array(repeating: reds + [green], count: 5))
        #expect(lit.greenLightSeen == nil && lit.junctionLightSeen != nil)
        let w = world(speed: 50, markings: [marking(.stopLine, near: 25)])  // t = 10
        #expect(!RoadRules().evaluate(RoadState(stopSignSeen: 6, junctionLightSeen: 9), world: w, car: .cx5)
            .contains { $0.kind == .stopAhead })
        #expect(run(Array(repeating: reds + [green], count: 5) + Array(repeating: [amber], count: 5))
            .junctionLightSeen == nil)
        #expect(run(Array(repeating: reds + [light(.green, x: 0.6, pd: 0.2)], count: 5)).junctionLightSeen == nil)
    }

    /// A small left arrow far off is often read as an unsure disc. Read as a turn arrow far more
    /// often than as a sure disc, it is taken as a turn arrow, and on its own it gives no red.
    @Test func lightOftenReadAsATurnArrowIsOne() {
        func frame(_ arrow: LightArrow, _ p: Double, _ t: Double, _ tracker: inout RoadTracker) -> RelevantLight? {
            let l = LightDetection(state: .red, p: 0.9, x: 0.45, y: 0.2, w: 14 / 1280, h: 40 / 720, arrow: arrow, arrowP: p)
            return tracker.update(RoadFrame(t: t, lights: [l]), t: t, intrinsics: k, speed: 12).light
        }
        var turn = RoadTracker(), disc = RoadTracker()
        var last: RelevantLight?, lastDisc: RelevantLight?
        for i in 0..<20 {
            let t = Double(i) * 0.1
            last = frame(i % 2 == 0 ? .left : .circle, i % 2 == 0 ? 0.4 : 0.5, t, &turn)
            // The same, but surely a disc every other frame: a red disc.
            lastDisc = frame(i % 2 == 0 ? .left : .circle, i % 2 == 0 ? 0.4 : 0.9, t, &disc)
        }
        #expect(last == nil)
        #expect(lastDisc?.state == .red)
    }

    @Test func missedMainLightDoesNotHandOverToTheTurnArrowAtOnce() {
        var t = RoadTracker()
        #expect(chosen([(.red, .left, 40), (.green, .straight, 36)], tracker: &t)?.state == .green)
        #expect(chosen([(.red, .left, 42)], tracker: &t, from: 0.3)?.state == .green)
        #expect(chosen([(.red, .left, 60)], tracker: &t, from: 1)?.state == .green)
        _ = chosen([(.red, .left, 60)], tracker: &t, from: 1.5)
        #expect(chosen([(.red, .left, 60)], tracker: &t, from: 2.1)?.state == .red)
    }

    @Test func anArrowReadTwiceSurvivesUnsureFrames() {
        // The red left arrow is found first and its arrow is unsure now and then: not our red.
        var known = RoadTracker(), unread = RoadTracker()
        _ = chosen([(.red, .left, 40)], tracker: &known)
        #expect(chosen([(.red, nil, 41)], tracker: &known, from: 0.2) == nil)
        // Never read as an arrow: it may be ours.
        #expect(chosen([(.red, nil, 41)], tracker: &unread, from: 0.2)?.state == .red)
    }

    @Test func unreadableRedAndGreenWaitsThenTakesTheRed() {
        var far = RoadTracker(), near = RoadTracker(), fast = RoadTracker(), both = RoadTracker()
        #expect(chosen([(.red, nil, 14), (.green, nil, 14)], tracker: &far) == nil)  // ~64 m at 50 km/h
        #expect(chosen([(.red, nil, 26), (.green, nil, 27)], tracker: &near)?.state == .red)  // ~35 m
        #expect(chosen([(.red, nil, 14), (.green, nil, 14)], speed: 25, tracker: &fast)?.state == .red)
        // Lights that agree need no arrow.
        #expect(chosen([(.red, nil, 14), (.red, nil, 13)], tracker: &both)?.state == .red)
    }

    @Test func arrowLightsScenarioWarnsOnlyAtTheSecondJunction() throws {
        let b = DemoSessionBuilder.scenario(.arrowLights)
        let reds = ScenarioRun(b).events.filter { $0.event == .start && $0.kind == .redLight }
        let pass = (290 - b.car.cameraBehindBumper) / b.egoSpeed
        #expect(reds.count == 1)
        let red = try #require(reds.first)
        #expect(pass - red.t >= 2.5 && pass - red.t < 6)
    }

    @Test func laneDriftWarnsOnTheRightSide() throws {
        let run = ScenarioRun(DemoSessionBuilder.scenario(.laneDrift))
        let start = try #require(run.events.first { $0.event == .start && $0.kind == .laneDeparture })
        #expect(start.t > 6 && start.t < 9)
        let active = run.outputs.flatMap(\.out.alerts.active).first { $0.kind == .laneDeparture }
        #expect(active?.side == .right)
    }

    /// Drifting onto the right line warns, but not while steering (curve, lane change) or when the
    /// lane read is too narrow to be a lane.
    @Test func laneDepartureNotWhileTurningOrOnAMisreadLane() {
        func departs(yaw: Double = 0, width: Double = 3.5) -> Bool {
            var w = WorldSnapshot(t: 10, ego: EgoState(t: 10, speed: 80 / 3.6, yawRate: yaw, pitch: 0.03),
                                  path: EgoPath(curvature: 0, halfWidth: 1.2), objects: [], leadID: nil)
            let right = 0.95, left = right - width
            w.lanes = LaneGeometry(left: LaneBoundary(c0: left, c1: 0, c2: 0, zMin: 3, zMax: 30, p: 0.9),
                                   right: LaneBoundary(c0: right, c1: 0, c2: 0, zMin: 3, zMax: 30, p: 0.9),
                                   lateralSpeed: 0.5)
            return RoadRules().evaluate(RoadState(), world: w, car: .cx5).contains { $0.kind == .laneDeparture }
        }
        #expect(departs())
        #expect(!departs(yaw: 0.06))
        #expect(!departs(width: 1.0))
    }

    @Test func townEntryAssumes50AndExitRaisesTo90OnlyAtThePanel() {
        var tracker = RoadTracker()
        var s = RoadState()
        // The entry panel ~30 m ahead, read twice: 50 once the car reaches it (time to slow down).
        let entry = SignDetection(cls: .townEntry, p: 0.9, pd: 0.8, x: 0.7, y: 0.3, w: 0.05, h: 0.02)
        for t in [0.0, 0.2] { s = tracker.update(RoadFrame(t: t, signs: [entry]), t: t, intrinsics: k, speed: 15) }
        #expect(s.speedLimit == nil)
        var t0 = 0.2
        while t0 < 0.2 + entry.distance(intrinsics: k)! / 15 + 0.5 {
            t0 += 0.1
            s = tracker.update(nil, t: t0, intrinsics: k, speed: 15)
        }
        #expect(s.speedLimit == 50 && s.limitAssumed && s.roadType == .town)
        // The exit panel read ~30 m ahead at 15 m/s: still 50 until the car gets there.
        let exit = SignDetection(cls: .townExit, p: 0.9, pd: 0.8, x: 0.7, y: 0.3, w: 0.05, h: 0.02)
        let d = exit.distance(intrinsics: k)!
        for t in [5.0, 5.2] { s = tracker.update(RoadFrame(t: t, signs: [exit]), t: t, intrinsics: k, speed: 15) }
        #expect(s.speedLimit == 50)
        var t = 5.2
        while t < 5.2 + d / 15 + 0.5 {
            t += 0.1
            s = tracker.update(nil, t: t, intrinsics: k, speed: 15)
        }
        #expect(s.speedLimit == 90 && s.roadType == .rural)
        // A posted sign replaces the assumed default.
        for t in [20.0, 20.2] { s = tracker.update(RoadFrame(t: t, signs: [sign(.speedLimit70)]), t: t, intrinsics: k) }
        #expect(s.speedLimit == 70 && !s.limitAssumed)
    }

    /// A posted limit ends at the next junction: turning 90° there drops it (to the road type's
    /// default when known). A gentle bend doesn't.
    @Test func postedLimitEndsWhenTurningAtAJunction() {
        var tracker = RoadTracker()
        var s = RoadState()
        for t in [0.0, 0.2] { s = tracker.update(RoadFrame(t: t, signs: [sign(.speedLimit30)]), t: t, intrinsics: k, yawRate: 0) }
        #expect(s.speedLimit == 30 && !s.limitAssumed)
        // A bend: 0.03 rad/s for 20 s (34° in all, 34° at most in any 20 s).
        var t = 0.2
        while t < 20.2 { t += 0.1; s = tracker.update(nil, t: t, intrinsics: k, yawRate: 0.03) }
        #expect(s.speedLimit == 30)
        // A right turn: 0.4 rad/s for 4 s (92°).
        while t < 24.2 { t += 0.1; s = tracker.update(nil, t: t, intrinsics: k, yawRate: -0.4) }
        #expect(s.speedLimit == nil)
    }

    /// A 40 passed at 90 km/h is usually for an exit: it applies only if the car slows towards it.
    @Test func muchLowerLimitAtSpeedWaitsForTheCarToSlow() {
        func pass(_ cls: SignClass, kmh: Double, after: Double) -> Int? {
            var tracker = RoadTracker()
            let v = kmh / 3.6
            let s = sign(cls)
            for t in [0.0, 0.2] { _ = tracker.update(RoadFrame(t: t, signs: [s]), t: t, intrinsics: k, speed: v) }
            var state = RoadState(), t = 0.2
            // Reach the sign at this speed, then go on at `after` km/h for 10 s.
            while t < 0.2 + s.distance(intrinsics: k)! / v + 10 {
                t += 0.1
                let reached = t > 0.2 + s.distance(intrinsics: k)! / v + 1
                state = tracker.update(nil, t: t, intrinsics: k, speed: reached ? after / 3.6 : v)
            }
            return state.speedLimit
        }
        #expect(pass(.speedLimit40, kmh: 90, after: 90) == nil)  // kept going: an exit's sign
        #expect(pass(.speedLimit40, kmh: 90, after: 55) == 40)  // slowed: ours
        #expect(pass(.speedLimit70, kmh: 90, after: 90) == 70)  // a small drop applies at once
    }

    @Test func speedingOverAnAssumedLimitIsOnlyACaution() {
        let w = WorldSnapshot(t: 0, ego: EgoState(t: 0, speed: 80 / 3.6, pitch: 0.03),
                              path: EgoPath(curvature: 0, halfWidth: 1.2), objects: [], leadID: nil)
        let h = RoadRules().evaluate(RoadState(speedLimit: 50, limitAssumed: true), world: w, car: .cx5)
        #expect(h.first { $0.kind == .speeding }?.level == .caution)
    }

    /// Assumed limits need 10 km/h over; posted ones the usual few.
    @Test func assumedLimitNeedsALargerOvershoot() {
        func speeding(_ kmh: Double, assumed: Bool) -> Bool {
            let w = WorldSnapshot(t: 0, ego: EgoState(t: 0, speed: kmh / 3.6, pitch: 0.03),
                                  path: EgoPath(curvature: 0, halfWidth: 1.2), objects: [], leadID: nil)
            return RoadRules().evaluate(RoadState(speedLimit: 50, limitAssumed: assumed), world: w, car: .cx5)
                .contains { $0.kind == .speeding }
        }
        #expect(speeding(58, assumed: false))
        #expect(!speeding(58, assumed: true))
        #expect(speeding(62, assumed: true))
    }

    /// Drives past a limit sign (and anything with it) at 15 m/s, then 6 s more.
    func passing(_ signs: [SignDetection], speed v: Double = 15) -> RoadState {
        var tracker = RoadTracker()
        var state = RoadState(), t = 0.0
        for _ in 0..<3 {
            state = tracker.update(RoadFrame(t: t, signs: signs), t: t, intrinsics: k, speed: v)
            t += 0.2
        }
        while t < 10 {
            state = tracker.update(nil, t: t, intrinsics: k, speed: v)
            t += 0.1
        }
        return state
    }

    /// A wide plate under a limit sign (an exit's arrow) makes it someone else's; a square one (a
    /// blue minimum-speed disc) doesn't.
    @Test func limitWithAWidePlateUnderItIsNotApplied() {
        let limit = sign(.speedLimit60)
        func plate(aspect: Double) -> SignDetection {
            let h = 0.03
            return SignDetection(cls: .other, p: 0.8, pd: 0.7, x: limit.x, y: limit.y + limit.h + 0.003,
                                 w: h * aspect * Double(k.height) / Double(k.width), h: h)
        }
        #expect(passing([limit]).speedLimit == 60)
        #expect(passing([limit, plate(aspect: 1.9)]).speedLimit == nil)
        #expect(passing([limit, plate(aspect: 1.0)]).speedLimit == 60)
    }

    /// A posted limit ends past the next junction's yield sign, as after a turn.
    @Test func postedLimitEndsPastAYieldSign() {
        let state = passing([sign(.speedLimit30), sign(.yield, x: 0.6)])
        #expect(state.speedLimit == nil || state.limitAssumed)
    }

    func world(speed kmh: Double, markings: [GroundMarking]) -> WorldSnapshot {
        WorldSnapshot(t: 10, ego: EgoState(t: 10, speed: kmh / 3.6, pitch: 0.03),
                      path: EgoPath(curvature: 0, halfWidth: 1.2), objects: [], leadID: nil, markings: markings)
    }

    func marking(_ kind: MarkingKind, near: Double, far: Double? = nil, left: Double = -1.7, right: Double = 1.7)
        -> GroundMarking {
        GroundMarking(id: 1, kind: kind, near: near, far: far, left: left, right: right, p: 0.8, lastSeen: 10, sightings: 3)
    }

    @Test func stopLineAfterAStopSignWarnsWhenStoppingNeedsHardBraking() throws {
        let rules = RoadRules()
        let road = RoadState(stopSignSeen: 6)
        let fast = rules.evaluate(road, world: world(speed: 50, markings: [marking(.stopLine, near: 25)]), car: .cx5)
        let h = try #require(fast.first { $0.kind == .stopAhead })
        #expect(abs((h.distance ?? 0) - (25 - CarProfile.cx5.cameraBehindBumper)) < 0.01)
        // Slow enough to stop gently, or no STOP sign: nothing.
        #expect(!rules.evaluate(road, world: world(speed: 15, markings: [marking(.stopLine, near: 25)]), car: .cx5)
            .contains { $0.kind == .stopAhead })
        #expect(!rules.evaluate(RoadState(), world: world(speed: 50, markings: [marking(.stopLine, near: 25)]), car: .cx5)
            .contains { $0.kind == .stopAhead })
    }

    /// A STOP sign far to the right (a side street's) or on the left (the far side of a junction)
    /// is not ours: no reminder, and its stop line doesn't count either.
    @Test func stopSignOnlyCountsBesideOurRoad() {
        func seen(x: Double) -> RoadState {
            var tracker = RoadTracker()
            var s = RoadState()
            for t in [9.8, 10.0] { s = tracker.update(RoadFrame(t: t, signs: [sign(.stop, x: x)]), t: t, intrinsics: k) }
            return s
        }
        let ours = seen(x: 0.6), side = seen(x: 0.93), left = seen(x: 0.1)
        #expect(ours.stopSignSeen != nil && side.stopSignSeen == nil && left.stopSignSeen == nil)
        let w = world(speed: 50, markings: [])
        #expect(RoadRules().evaluate(ours, world: w, car: .cx5).contains { $0.kind == .stopAhead })
        #expect(!RoadRules().evaluate(side, world: w, car: .cx5).contains { $0.kind == .stopAhead })
    }

    /// At a junction run by a green light (seen in the last few seconds), the STOP sign under it
    /// and the crossing need no reminder; once the light hasn't been seen for a while they do again.
    @Test func noStopOrCrossingReminderUnderAGreenLight() {
        let rules = RoadRules()
        let w = world(speed: 50, markings: [marking(.stopLine, near: 25)])  // t = 10
        #expect(!rules.evaluate(RoadState(stopSignSeen: 6, greenLightSeen: 9), world: w, car: .cx5)
            .contains { $0.kind == .stopAhead })
        #expect(rules.evaluate(RoadState(stopSignSeen: 6, greenLightSeen: 1), world: w, car: .cx5)
            .contains { $0.kind == .stopAhead })
        let crossing = world(speed: 50, markings: [marking(.crossing, near: 30)])
        #expect(!rules.evaluate(RoadState(greenLightSeen: 9), world: crossing, car: .cx5).contains { $0.kind == .crossingAhead })
        #expect(rules.evaluate(RoadState(), world: crossing, car: .cx5).contains { $0.kind == .crossingAhead })
    }

    @Test func crossingAheadInThePathWithinFourSeconds() {
        let rules = RoadRules()
        func kinds(_ m: GroundMarking, kmh: Double = 50) -> [HazardKind] {
            rules.evaluate(RoadState(), world: world(speed: kmh, markings: [m]), car: .cx5).map(\.kind)
        }
        #expect(kinds(marking(.crossing, near: 30, far: 34)).contains(.crossingAhead))
        #expect(!kinds(marking(.crossing, near: 80, far: 84)).contains(.crossingAhead))  // > 4 s away
        #expect(!kinds(marking(.crossing, near: 30, far: 34, left: 3, right: 9)).contains(.crossingAhead))  // side road
        #expect(!kinds(marking(.crossing, near: 30, far: 34), kmh: 20).contains(.crossingAhead))
        #expect(!kinds(marking(.crossing, near: 6, far: 10)).contains(.crossingAhead))  // 0.3 s away: too late
    }

    /// Paint 10 m across with no crossing sign is lane arrows on a wide road, not a crossing; with
    /// a crossing sign it counts.
    @Test func wideCrossingNeedsASign() {
        let wide = marking(.crossing, near: 20, far: 24, left: -5, right: 5)
        let rules = RoadRules()
        #expect(!rules.evaluate(RoadState(), world: world(speed: 50, markings: [wide]), car: .cx5)
            .contains { $0.kind == .crossingAhead })
        let signed = RoadState(signs: [SeenSign(id: 1, cls: .pedestrianCrossing, confirmed: 9, lastSeen: 9.5, distance: 25,
                                                x: 0.7, y: 0.3, w: 0.03, h: 0.05)])
        #expect(rules.evaluate(signed, world: world(speed: 50, markings: [wide]), car: .cx5)
            .contains { $0.kind == .crossingAhead })
        #expect(rules.evaluate(RoadState(), world: world(speed: 50, markings: [marking(.crossing, near: 20, far: 24)]), car: .cx5)
            .contains { $0.kind == .crossingAhead })
    }

    /// A zebra found only by the stripe finder (p 0.6), with no crossing sign, gives no reminder;
    /// with a crossing sign it does.
    /// A STOP sign turned towards a side road (narrow box) is not ours.
    @Test func stopSignTurnedAwayIsForTheSideRoad() {
        let w = WorldSnapshot(t: 10, ego: EgoState(t: 10, speed: 40 / 3.6, pitch: 0.03),
                              path: EgoPath(curvature: 0, halfWidth: 1.2), objects: [], leadID: nil)
        func reminds(_ aspect: Double) -> Bool {
            let sign = SeenSign(id: 1, cls: .stop, confirmed: 9, lastSeen: 9.8, distance: 25, x: 0.7, y: 0.4,
                                w: 0.02, h: 0.035, lateral: 3, aspect: aspect)
            return RoadRules().evaluate(RoadState(signs: [sign]), world: w, car: .cx5).contains { $0.kind == .stopAhead }
        }
        #expect(reminds(1.0))
        #expect(!reminds(0.7))
    }

    @Test func stripeOnlyCrossingNeedsASign() {
        var stripes = marking(.crossing, near: 20, far: 24)
        stripes.p = 0.6
        let rules = RoadRules()
        #expect(!rules.evaluate(RoadState(), world: world(speed: 50, markings: [stripes]), car: .cx5)
            .contains { $0.kind == .crossingAhead })
        let signed = RoadState(signs: [SeenSign(id: 1, cls: .pedestrianCrossing, confirmed: 9, lastSeen: 9.5, distance: 25,
                                                x: 0.7, y: 0.3, w: 0.03, h: 0.05)])
        #expect(rules.evaluate(signed, world: world(speed: 50, markings: [stripes]), car: .cx5)
            .contains { $0.kind == .crossingAhead })
    }

    @Test func markingTrackerPlacesCrossingAndCarriesItUnderTheBonnet() throws {
        var tracker = MarkingTracker()
        let k = CameraIntrinsics.fromHorizontalFOV(degrees: 68, width: 1280, height: 720)
        let h = 1.3, pitch = 0.0
        func row(_ z: Double) -> Double {
            Geometry.project(x: 0, y: h, z: z, pitch: pitch, intrinsics: k)!.y / Double(k.height)
        }
        func frame(_ t: Double, near: Double) -> RoadFrame {
            RoadFrame(t: t, markings: [RoadMarking(kind: .crossing, p: 0.8, near: [[0.2, row(near)], [0.8, row(near)]],
                                                   far: [[0.3, row(near + 4)], [0.7, row(near + 4)]])])
        }
        var out = tracker.update(frame(0, near: 20), t: 0, speed: 10, cameraHeight: h, pitch: pitch, intrinsics: k)
        #expect(out.isEmpty)  // needs two sightings
        out = tracker.update(frame(0.1, near: 19), t: 0.1, speed: 10, cameraHeight: h, pitch: pitch, intrinsics: k)
        let m = try #require(out.first)
        #expect(m.kind == .crossing && abs(m.near - 19) < 0.5 && abs((m.far ?? 0) - 23) < 0.7 && m.inPath)
        // Out of view: moved by the speed until passed.
        out = tracker.update(nil, t: 1.1, speed: 10, cameraHeight: h, pitch: pitch, intrinsics: k)
        #expect(abs((out.first?.near ?? 0) - 9) < 0.6)
        out = tracker.update(nil, t: 3.6, speed: 10, cameraHeight: h, pitch: pitch, intrinsics: k)
        #expect(out.isEmpty)
        // Edges 15 m apart are not a crossing: the near one is taken as a stop line.
        let g = tracker.ground(RoadMarking(kind: .crossing, p: 0.8, near: [[0.3, row(10)], [0.7, row(10)]],
                                           far: [[0.3, row(25)], [0.7, row(25)]]), cameraHeight: h, pitch: pitch, intrinsics: k)
        #expect(g?.kind == .stopLine)
    }

    /// A crossing whose far edge is missed on alternate reads is seen as a stop line then: the two
    /// readings together confirm it.
    @Test func crossingReadAlsoAsAStopLineIsConfirmed() {
        var tracker = MarkingTracker()
        let k = CameraIntrinsics.fromHorizontalFOV(degrees: 68, width: 1280, height: 720)
        let h = 1.3, pitch = 0.0
        func row(_ z: Double) -> Double {
            Geometry.project(x: 0, y: h, z: z, pitch: pitch, intrinsics: k)!.y / Double(k.height)
        }
        func frame(_ near: Double, far: Bool) -> RoadFrame {
            RoadFrame(t: 0, markings: [RoadMarking(kind: far ? .crossing : .stopLine, p: 0.8,
                                                   near: [[0.2, row(near)], [0.8, row(near)]],
                                                   far: far ? [[0.3, row(near + 4)], [0.7, row(near + 4)]] : nil)])
        }
        // Stop line, crossing: confirmed as a crossing on its first crossing reading.
        _ = tracker.update(frame(20, far: false), t: 0, speed: 10, cameraHeight: h, pitch: pitch, intrinsics: k)
        var out = tracker.update(frame(19, far: true), t: 0.1, speed: 10, cameraHeight: h, pitch: pitch, intrinsics: k)
        #expect(out.contains { $0.kind == .crossing })
        // Crossing, stop line: the stop-line reading confirms the crossing.
        tracker.reset()
        _ = tracker.update(frame(20, far: true), t: 0, speed: 10, cameraHeight: h, pitch: pitch, intrinsics: k)
        out = tracker.update(frame(19, far: false), t: 0.1, speed: 10, cameraHeight: h, pitch: pitch, intrinsics: k)
        #expect(out.contains { $0.kind == .crossing })
    }

    @Test func townScenarioWarnsSpeedingAndCrossingThenRaisesLimit() throws {
        let b = DemoSessionBuilder.scenario(.town)
        let run = ScenarioRun(b)
        let starts = run.events.filter { $0.event == .start }
        #expect(starts.contains { $0.kind == .speeding && $0.t < b.brakeStart })
        #expect(starts.contains { $0.kind == .crossingAhead })
        #expect(!starts.contains { $0.kind == .speeding && $0.t > b.brakeStart + b.brakeDuration })
        let last = try #require(run.outputs.last?.out.road)
        #expect(last.speedLimit == 90 && last.roadType == .rural)
    }

    @Test func noLaneAlertWhenDrivingStraight() {
        let run = ScenarioRun(DemoSessionBuilder.scenario(.steady))
        #expect(!run.events.contains { $0.kind == .laneDeparture })
    }
}

@Suite struct SignsOnVehiclesTests {
    /// The "80" disc on the back of a lorry is not a road sign; a sign beside it still counts.
    @Test func speedDiscOnALorryIsIgnored() {
        let lorry = Detection(cls: .truck, p: 0.9, x: 0.40, y: 0.40, w: 0.20, h: 0.25)
        let disc = SignDetection(cls: .speedLimit80, p: 0.97, pd: 0.8, x: 0.47, y: 0.55, w: 0.02, h: 0.035)
        let roadside = SignDetection(cls: .speedLimit50, p: 0.97, pd: 0.8, x: 0.80, y: 0.35, w: 0.02, h: 0.035)
        #expect(DrivePipeline.isOnVehicle(disc, [lorry]))
        #expect(!DrivePipeline.isOnVehicle(roadside, [lorry]))
        // A sign as big as a distant car's box is not painted on it.
        let farCar = Detection(cls: .car, p: 0.9, x: 0.79, y: 0.34, w: 0.03, h: 0.04)
        #expect(!DrivePipeline.isOnVehicle(roadside, [farCar]))
    }
}

extension LightDetection {
    func moved(by dx: Double) -> LightDetection {
        var l = self
        l.x += dx
        return l
    }
}

/// Day and night along a recording from its exposure.
@Suite struct DaylightTimelineTests {
    @Test func switchesWithTheExposureAndStartsFromTheFirstReading() {
        // f/1.78 at 1/1000 s, ISO 50 ≈ EV 12.6 (day); 1/30 s at ISO 2000 ≈ EV 2.2 (night).
        var frames = (0..<300).map { FrameRecord(i: $0, t: Double($0) / 30, exposureS: 1 / 30, iso: 2000) }
        frames += (300..<900).map { FrameRecord(i: $0, t: Double($0) / 30, exposureS: 0.001, iso: 50) }
        let line = DaylightEstimator.timeline(frames)
        #expect(line.first?.isDay == false)
        #expect(line.count == 2)
        #expect(line.last?.isDay == true)
        #expect((10.0...14.0).contains(line.last!.t))  // smoothed over a few seconds
    }
}
