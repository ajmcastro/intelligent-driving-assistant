import DriveCore
import Testing

@testable import Risk
@testable import WorldModel

/// Pedestrians entering the road (M4): someone on foot beside our path, walking into it, who would
/// be in it when we get there.
struct PedestrianTests {
    /// A person `lateral` m to the side (left is negative), walking right at `rate` m/s.
    func person(lateral: Double = -2.5, rate: Double = 1.4, distance: Double = 12, age: Double = 2,
                riding: Bool? = nil) -> WorldObject {
        WorldObject(id: 3, cls: .person, box: Detection(cls: .person, p: 0.8, x: 0.3, y: 0.4, w: 0.03, h: 0.12),
                    distance: distance, distanceStd: 0.6, source: .fused, lateral: lateral, halfWidth: 0.3,
                    rangeRate: -8, rangeAccel: 0, rangeAccelStd: 0.5, ttc: nil, headway: nil, inPath: false,
                    coasting: false, age: age, lateralRate: rate, riding: riding)
    }

    /// A zebra crossing across our lane, `near` m ahead.
    func crossing(near: Double) -> GroundMarking {
        GroundMarking(id: 1, kind: .crossing, near: near, far: near + 4, left: -4, right: 4, p: 0.8, lastSeen: 0,
                      sightings: 3)
    }

    func hazards(_ o: WorldObject, crossingAt near: Double? = 10, speed: Double = 8, yaw: Double = 0,
                 accel: Double = 0) -> [Hazard] {
        let w = WorldSnapshot(t: 0, ego: EgoState(t: 0, speed: speed, yawRate: yaw, pitch: 0.03, accel: accel),
                              path: EgoPath(curvature: 0, halfWidth: 1.2), objects: [o], leadID: nil,
                              markings: near.map { [crossing(near: $0)] } ?? [])
        return RiskRules().evaluate(w, car: .cx5).filter { $0.kind == .pedestrianEntering }
    }

    @Test func walkingIntoOurPathAtACrossing() throws {
        // Near side 2.2 m out, in the path (0.5 m in) after 1.2 s; we reach them after 1.3 s.
        let h = try #require(hazards(person()).first)
        #expect(h.level == .warning)
        #expect(!hazards(person(lateral: 2.5, rate: -1.4)).isEmpty)  // from the right
        // 20 m ahead: 2.3 s away, a caution.
        #expect(try #require(hazards(person(distance: 20), crossingAt: 18).first).level == .caution)
    }

    @Test func notIfWePassBeforeTheyArrive() {
        // 3.9 s to reach our path; we are past them in 1.3 s.
        #expect(hazards(person(lateral: -3.5, rate: 0.7)).isEmpty)
        #expect(hazards(person(rate: -1.4)).isEmpty)  // walking away
        #expect(hazards(person(rate: 0.3)).isEmpty)  // standing, swaying
        #expect(hazards(person(lateral: -0.3)).isEmpty)  // already in the path: forward collision's job
    }

    @Test func awayFromCrossingsOnlyAFastStepAtTheKerb() {
        // Near side 2.2 m out at 1.4 m/s: stepping out; at 0.8 m/s: walking along, drifting.
        #expect(!hazards(person(), crossingAt: nil).isEmpty)
        #expect(hazards(person(rate: 0.8), crossingAt: nil).isEmpty)
        #expect(!hazards(person(rate: 0.8, distance: 12), speed: 5).isEmpty)  // at a crossing it counts
        // 3.2 m out: only at a crossing.
        #expect(hazards(person(lateral: -3.5, distance: 20), crossingAt: nil).isEmpty)
        #expect(!hazards(person(lateral: -3.5, distance: 20), crossingAt: 18).isEmpty)
        // A crossing far from them doesn't count.
        #expect(hazards(person(rate: 0.8, distance: 12), crossingAt: 30, speed: 5).isEmpty)
    }

    @Test func notWhileTurningRidingNewOrBrakingForThem() {
        #expect(hazards(person(), yaw: 0.1).isEmpty)
        #expect(hazards(person(riding: true)).isEmpty)
        #expect(hazards(person(age: 0.3)).isEmpty)
        #expect(hazards(person(), speed: 1).isEmpty)
        // Braking at 4 m/s² stops in 8 m, short of them (10.1 m): the driver has seen them.
        #expect(hazards(person(), accel: -4).isEmpty)
        #expect(!hazards(person(), accel: -2).isEmpty)
    }

    @Test func aPersonOnABikeIsRiding() {
        func obj(_ cls: ObjectClass, _ b: Detection) -> WorldObject {
            WorldObject(id: cls == .person ? 1 : 2, cls: cls, box: b, distance: 10, distanceStd: 0.5, source: .fused,
                        lateral: 0, halfWidth: 0.3, rangeRate: 0, rangeAccel: 0, rangeAccelStd: 0.5, ttc: nil,
                        headway: nil, inPath: true, coasting: false)
        }
        let rider = obj(.person, Detection(cls: .person, p: 0.9, x: 0.5, y: 0.3, w: 0.04, h: 0.16))
        let bike = obj(.bicycle, Detection(cls: .bicycle, p: 0.9, x: 0.49, y: 0.38, w: 0.06, h: 0.1))
        var objects = [rider, bike]
        WorldModel.markRiders(&objects)
        #expect(objects[0].riding == true && !objects[0].isPedestrian)
        // Someone walking beside a parked bike.
        var apart = [obj(.person, Detection(cls: .person, p: 0.9, x: 0.42, y: 0.3, w: 0.04, h: 0.16)), bike]
        WorldModel.markRiders(&apart)
        #expect(apart[0].riding == nil && apart[0].isPedestrian)
    }

    func waiting(_ o: WorldObject, crossingAt near: Double? = 25, speed: Double = 11, accel: Double = 0) -> [Hazard] {
        let w = WorldSnapshot(t: 0, ego: EgoState(t: 0, speed: speed, yawRate: 0, pitch: 0.03, accel: accel),
                              path: EgoPath(curvature: 0, halfWidth: 1.2), objects: [o], leadID: nil,
                              markings: near.map { [crossing(near: $0)] } ?? [])
        return RiskRules().evaluate(w, car: .cx5).filter { $0.kind == .pedestrianWaiting }
    }

    /// Someone standing at the kerb of a zebra crossing we reach within 4 s without slowing: a Caution.
    @Test func waitingAtAZebraWhileWeDontSlow() throws {
        let standing = person(lateral: 3.8, rate: 0, distance: 27)
        let h = try #require(waiting(standing).first)
        #expect(h.level == .caution)
        #expect(HazardKind.pedestrianWaiting.text == "Peão na passadeira")
        #expect(waiting(standing, crossingAt: nil).isEmpty)  // no crossing
        #expect(waiting(person(lateral: 3.8, rate: 0, distance: 54), crossingAt: 52).isEmpty)  // over 4 s away
        #expect(waiting(standing, accel: -1.5).isEmpty)  // already braking for them
        #expect(waiting(standing, speed: 3).isEmpty)  // crawling up to it
        #expect(waiting(person(lateral: 6, rate: 0, distance: 27)).isEmpty)  // back from the kerb
        #expect(waiting(person(lateral: 3.8, rate: 1.2, distance: 27)).isEmpty)  // walking away
        #expect(waiting(person(lateral: 3.8, rate: 0, distance: 40)).isEmpty)  // further down the street
        #expect(waiting(person(lateral: 3.8, rate: 0, distance: 10), crossingAt: 10).isEmpty)  // 0.7 s: too late
    }
}

/// The crossing-intent model's numbers (logged only, see `CrossingIntent`).
struct CrossingIntentTests {
    @Test func walkingInSlowlyScoresHigherThanStandingByAFastRoad() {
        let walking = CrossingIntent.probability(distance: 10, lateral: 2, inward: 1.4, closing: 3, speed: 3)
        let standing = CrossingIntent.probability(distance: 25, lateral: 4, inward: 0, closing: 14, speed: 14)
        #expect(walking > 0.5 && standing < 0.2)
    }
}
