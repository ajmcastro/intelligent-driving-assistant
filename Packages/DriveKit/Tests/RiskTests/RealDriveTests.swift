import DriveCore
import Foundation
import Testing
@testable import Risk
@testable import WorldModel

/// The causes of false alerts found on the first real drives (10 Dec 2026), each with the real
/// danger next to it that must still warn.
@Suite struct RealDriveTests {
    let k = CameraIntrinsics.fromHorizontalFOV(degrees: 73, width: 1920, height: 1080)
    let straight = EgoPath(curvature: 0, halfWidth: 1.2)

    func object(distance: Double = 15, closing: Double = 12, lateral: Double = 0, age: Double = 3, coasting: Bool = false,
                cls: ObjectClass = .car) -> WorldObject {
        WorldObject(id: 1, cls: cls, box: Detection(cls: cls, p: 0.9, x: 0.45, y: 0.4, w: 0.1, h: 0.12),
                    distance: distance, distanceStd: 0.5, source: .fused, lateral: lateral, halfWidth: 0.9,
                    rangeRate: -closing, rangeAccel: 0, rangeAccelStd: 1, ttc: (distance - 1.9) / closing, headway: 1.2,
                    inPath: true, coasting: coasting, age: age)
    }

    func kinds(_ o: WorldObject, speed: Double = 13, yaw: Double = 0, accel: Double? = 0, curvature: Double = 0,
               daylight: Bool? = nil) -> [HazardKind] {
        let w = WorldSnapshot(t: 0, ego: EgoState(t: 0, speed: speed, yawRate: yaw, pitch: 0.03, accel: accel,
                                                  daylight: daylight),
                              path: EgoPath(curvature: curvature, halfWidth: 1.2), objects: [o], leadID: o.id)
        return RiskRules().evaluate(w, car: .cx5).map(\.kind)
    }

    /// 12 Dec: a car "11 m ahead" whose box made it 0.86 m wide was really about 23 m ahead: no
    /// headway alert for a car narrower than any car; a normal-width one at the same gap still gets one.
    @Test func implausiblyNarrowLeadGivesNoHeadwayAlert() {
        var lead = object(distance: 12, closing: 0)
        lead.headway = 0.8
        lead.ttc = nil
        #expect(kinds(lead).contains(.shortHeadway))
        lead.halfWidth = 0.43
        #expect(!kinds(lead).contains(.shortHeadway))
    }

    /// A lead "braking" hard that is narrower than any car, or barely detected, gives no lead-braking alert.
    @Test func implausibleLeadGivesNoLeadBrakingAlert() throws {
        var lead = object(distance: 20, closing: 4)
        lead.headway = 1.2
        lead.rangeAccel = -5
        lead.sizeClosing = 4
        #expect(kinds(lead, speed: 20).contains(.leadBraking))
        var narrow = lead
        narrow.halfWidth = 0.45
        #expect(!kinds(narrow, speed: 20).contains(.leadBraking))
        var faint = lead
        faint.box.p = 0.33
        #expect(!kinds(faint, speed: 20).contains(.leadBraking))
    }

    @Test func standingCarInThePathStillSaysBrake() {
        #expect(kinds(object()).contains(.brakeNow))
        #expect(kinds(object(), accel: nil).contains(.brakeNow))  // no motion data
    }

    @Test func newOrPredictedTracksDoNotAlert() {
        #expect(kinds(object(age: 0.2)).isEmpty)
        #expect(kinds(object(coasting: true)).isEmpty)
    }

    @Test func driverAlreadyBrakingEnoughIsNotTold() {
        // 12 m/s over 23.1 m needs 3.1 m/s².
        let o = object(distance: 25)
        #expect(!kinds(o).isEmpty)
        #expect(!kinds(o, accel: -2).isEmpty)  // braking, but not enough
        #expect(kinds(o, accel: -4).isEmpty)
    }

    @Test func oncomingCarOnlyCountsSquarelyInAStraightPath() {
        #expect(kinds(object(distance: 30, closing: 25, lateral: -1)).isEmpty)
        #expect(kinds(object(distance: 30, closing: 25, lateral: 0.2)).contains(.brakeNow))
    }

    @Test func turningSilencesVehiclesButNotPeople() {
        #expect(kinds(object(distance: 7, closing: 5), speed: 5, yaw: 0.35).isEmpty)
        #expect(!kinds(object(distance: 5, closing: 5, cls: .person), speed: 5, yaw: 0.35).isEmpty)
    }

    @Test func ownBonnetIsRemovedButACarRightInFrontIsNot() {
        func own(_ cls: ObjectClass, y: Double, w: Double) -> Bool {
            DrivePipeline.isOwnCar(Detection(cls: cls, p: 0.5, x: 0, y: y, w: w, h: 0.98 - y), horizon: 0.42)
        }
        #expect(own(.car, y: 0.65, w: 0.99))
        #expect(own(.train, y: 0.6, w: 0.8))
        #expect(own(.car, y: 0.38, w: 1))  // 234 s of the first trip: road and bonnet as one "car"
        #expect(!own(.car, y: 0.3, w: 0.8))
        #expect(!own(.truck, y: 0.05, w: 1))
        #expect(!own(.person, y: 0.65, w: 0.6))
    }

    @Test func parkedCarAtTheKerbIsNotInThePath() {
        func inPath(_ left: Double, _ right: Double, at d: Double = 12) -> Bool {
            WorldModel.overlaps(.car, box: Detection(cls: .car, p: 0.9, x: 0.6, y: 0.4, w: 0.1, h: 0.1), distance: d,
                                left: left, right: right, path: straight)
        }
        #expect(!inPath(1.0, 3.2))  // its inner edge is the far corner: 1.33 m from our middle
        #expect(inPath(0.6, 2.6))
        #expect(inPath(-0.9, 0.9))
    }

    @Test func sidewaysPhoneIsMeasuredFromTheLaneLines() {
        func line(_ x: Double, slope: Double) -> LaneBoundary {
            LaneBoundary(c0: x, c1: slope, c2: 0, zMin: 5, zMax: 25, p: 0.9)
        }
        var m = MountEstimator()
        let lines = [line(-1.5, slope: -0.045), line(1.9, slope: -0.045)]
        for i in 0..<100 { m.update(lines, ego: EgoState(t: Double(i), speed: 3, pitch: 0.03)) }
        #expect(m.heading == 0)  // too slow to learn from
        for i in 0..<100 { m.update(lines, ego: EgoState(t: Double(i), speed: 14, yawRate: 0.1, pitch: 0.03)) }
        #expect(m.heading == 0)  // turning
        for i in 0..<100 { m.update(lines, ego: EgoState(t: Double(i), speed: 14, pitch: 0.03)) }
        #expect(abs(m.heading + 0.045) < 1e-6)
        #expect(abs(m.offset - 0.2) < 1e-6)
        // A point on the car's axis, seen left of the image centre, comes out straight ahead.
        let x = k.cx - 0.045 * k.fx
        #expect(abs(Geometry.lateralOffset(imageColumn: x, distance: 20, intrinsics: k.turned(by: m.heading))) < 1e-6)
    }

    @Test func lanesAreKeptBetweenReadingsButNotForLong() {
        var lanes = LaneTracker()
        // Straight lines 1.7 m either side, drawn with the camera's own geometry.
        func polyline(_ x: Double) -> LanePolyline {
            LanePolyline(pts: stride(from: 5.0, through: 25, by: 2).compactMap { z in
                Geometry.project(x: x, y: 1.3, z: z, pitch: 0.05, intrinsics: k)
                    .map { [$0.x / Double(k.width), $0.y / Double(k.height)] }
            }, p: 0.9)
        }
        func update(_ f: RoadFrame) -> LaneGeometry? {
            lanes.update(f, t: f.t, cameraHeight: 1.3, pitch: 0.05, intrinsics: k)
        }
        func skipped(_ t: Double) -> RoadFrame {
            var f = RoadFrame(t: t)
            f.lanesRead = false
            return f
        }
        let seen = update(RoadFrame(t: 0, lanes: [polyline(-1.7), polyline(1.7)]))
        #expect(abs((seen?.width ?? 0) - 3.4) < 0.1)
        #expect(update(skipped(0.2)) == seen)
        #expect(update(skipped(1)) == nil)
    }

    // MARK: - Red lights

    func light(pd: Double?, y: Double = 0.2) -> LightDetection {
        var l = LightDetection(state: .red, p: 0.95, x: 0.49, y: y, w: 0.012, h: 0.035)
        l.pd = pd
        return l
    }

    func red(_ l: LightDetection, signs: [SignDetection] = [], daylight: Bool? = nil) -> Bool {
        var tracker = RoadTracker()
        var s = RoadState()
        for t in [0.0, 0.1, 0.2] {
            s = tracker.update(RoadFrame(t: t, signs: signs, lights: [l]), t: t, intrinsics: k, speed: 10, horizon: 0.42,
                               daylight: daylight)
        }
        return s.light?.state == .red
    }

    @Test func onlyRealLightsCountAsRed() {
        #expect(red(light(pd: 0.7)))
        #expect(red(light(pd: nil)))  // older recordings
        #expect(!red(light(pd: 0.33)))  // a guess
        #expect(!red(light(pd: 0.7, y: 0.45)))  // tail lights, below the horizon
        let sign = SignDetection(cls: .speedLimit50, p: 0.9, pd: 0.8, x: 0.485, y: 0.2, w: 0.02, h: 0.035)
        #expect(!red(light(pd: 0.6), signs: [sign]))  // the sign model says it is a sign
        #expect(red(light(pd: 0.95), signs: [sign]))
    }

    /// 10 Dec at night: blurred tail lights of the car ahead read as a big red light just above the
    /// horizon line. At night a light must stand 1 m above it; by day the slope allowance stays.
    @Test func atNightLowRedLightsAreTailLights() {
        var low = LightDetection(state: .red, p: 0.9, x: 0.52, y: 0.36, w: 0.03, h: 0.059)
        low.pd = 0.7
        #expect(red(low))
        #expect(red(low, daylight: true))
        #expect(!red(low, daylight: false))
        #expect(red(light(pd: 0.7), daylight: false))  // a real light high up
    }

    // MARK: - 12 Dec drive: parked cars and buses beside the path

    @Test func parkedCarBesideThePathDoesNotSayBrake() {
        // Standing (closing at our speed), its nearer edge 0.7 m from the middle of the path:
        // inside the shown corridor, but a car parked at the kerb.
        #expect(kinds(object(closing: 13, lateral: -1.6)).isEmpty)
        #expect(kinds(object(closing: 13, lateral: 1.6)).isEmpty)
    }

    @Test func stoppedCarOffCentreInOurLaneStillSaysBrake() {
        // We are not exactly behind it: it still covers the middle of our path.
        #expect(kinds(object(closing: 13, lateral: -0.8)).contains(.brakeNow))
        #expect(kinds(object(closing: 13, lateral: 0.8)).contains(.brakeNow))
    }

    @Test func slowBusPullingInBesideUsDoesNotAlert() {
        var bus = object(closing: 10, lateral: 1.5, cls: .bus)
        bus.halfWidth = 1.25
        #expect(kinds(bus).isEmpty)
    }

    @Test func movingCarHalfInOurLaneStillWarns() {
        // Moving at 3 m/s, nearer edge 0.3 m from the middle: a car pulling out in front of us.
        let car = object(distance: 12, closing: 8, lateral: 1.2)
        #expect(!kinds(car).isEmpty)
    }

    @Test func mountAngleCarriesOverToTheNextDrive() {
        var car = CarProfile.cx5
        car.mountHeading = 0.04
        car.mountOffset = 0.25
        let world = WorldModel(config: .init(car: car))
        #expect(world.mount.heading == 0.04)
        #expect(world.mount.offset == 0.25)
        #expect(!world.mount.measured)
        #expect(WorldModel(config: .init(car: .cx5)).mount.heading == 0)
    }

    // Causes of the false collision alerts on the first four drives (reviewed 12–14 Dec).

    @Test func closingSpeedIsCheckedAgainstTheDistanceTrend() {
        // The filter says 8 m/s after a few jumpy distances; the last second's trend says 2.
        var jumpy = object(distance: 12, closing: 8)
        jumpy.trendClosing = 2
        jumpy.shortTrendClosing = 2
        #expect(kinds(jumpy).isEmpty)
        // Both agree: a real standing car.
        var real = object(distance: 12, closing: 8)
        real.trendClosing = 7.8
        #expect(!kinds(real).isEmpty)
    }

    /// 10–12 Dec drives: the ground distance to a car 15 m ahead jumped 5 m/s over a bump while its
    /// box kept its size: no lead-braking alert. When the box grows too, it warns.
    @Test func leadBrakingNeedsTheBoxToGrowToo() {
        func lead(sizeClosing: Double?) -> WorldObject {
            var o = object(distance: 15, closing: 5)
            o.rangeRate = -5
            o.headway = 1.0
            o.trendClosing = 5
            o.shortTrendClosing = 5
            o.sizeClosing = sizeClosing
            return o
        }
        #expect(!kinds(lead(sizeClosing: 0.3), speed: 14).contains(.leadBraking))
        #expect(kinds(lead(sizeClosing: 4.5), speed: 14).contains(.leadBraking))
        #expect(kinds(lead(sizeClosing: nil), speed: 14).contains(.leadBraking))  // box at the edge: not checked
    }

    /// By day, brake lamps read as off overrule a closing gap; at night, or unread, they don't.
    @Test func leadBrakingNeedsItsBrakeLampsByDay() {
        func lead(lamp: Double?) -> WorldObject {
            var o = object(distance: 15, closing: 5)
            o.rangeRate = -5
            o.headway = 1.0
            o.trendClosing = 5
            o.shortTrendClosing = 5
            o.sizeClosing = 4.5
            o.brakeLamp = lamp
            return o
        }
        #expect(!kinds(lead(lamp: 0.05), speed: 14, daylight: true).contains(.leadBraking))
        #expect(kinds(lead(lamp: 0.9), speed: 14, daylight: true).contains(.leadBraking))
        #expect(kinds(lead(lamp: nil), speed: 14, daylight: true).contains(.leadBraking))
        #expect(kinds(lead(lamp: 0.05), speed: 14, daylight: false).contains(.leadBraking))
        #expect(kinds(lead(lamp: 0.05), speed: 14).contains(.leadBraking))
    }

    @Test func aCarAheadCannotCloseMuchFasterThanWeDrive() {
        // 5.5 m/s closing at 4 m/s would be a car reversing towards us (not fast enough to be
        // oncoming): a measuring error. Closing at our own speed, it needs little braking.
        #expect(kinds(object(distance: 12, closing: 5.5), speed: 4).isEmpty)
        #expect(!kinds(object(distance: 12, closing: 5.5), speed: 9).isEmpty)
    }

    @Test func somethingWeDrivePastDoesNotAlert() {
        // Half in the path now, drifting outwards 1 m/s: clear of it by the time we get there.
        var parked = object(distance: 15, closing: 10, lateral: 1.2)
        parked.lateralRate = 1.0
        #expect(kinds(parked).isEmpty)
        // A car crossing ahead that will have cleared our path.
        var crossing = object(distance: 15, closing: 10, lateral: 0.5)
        crossing.lateralRate = -2.5
        #expect(kinds(crossing).isEmpty)
        // Squarely ahead and staying there.
        var ahead = object(distance: 15, closing: 10, lateral: 0.1)
        ahead.lateralRate = 0.1
        #expect(kinds(ahead).contains(.brakeNow))
    }
}
