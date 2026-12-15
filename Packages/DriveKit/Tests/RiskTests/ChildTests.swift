import DriveCore
import Testing

@testable import Replay
@testable import Risk
@testable import WorldModel

/// Children (M4): told from body proportions, a taller person beside them and the heights around;
/// the pedestrian alert comes earlier and further from the kerb for them.
struct ChildTests {
    func box(h: Double) -> Detection { Detection(cls: .person, p: 0.9, x: 0.5, y: 0.4, w: h * 0.17, h: h) }

    @Test func proportionsFromThePose() throws {
        let adult = DemoSessionBuilder.pose(.init(.adult, s: 0, x: 0), box: box(h: 0.15))
        let child = DemoSessionBuilder.pose(.init(.child, s: 0, x: 0), box: box(h: 0.15))
        #expect(abs(try #require(ChildEstimator.proportion(adult, imageHeight: 1080)) - 7) < 0.01)
        #expect(abs(try #require(ChildEstimator.proportion(child, imageHeight: 1080)) - 5) < 0.01)
        // 54 px tall: too coarse to read.
        let small = DemoSessionBuilder.pose(.init(.child, s: 0, x: 0), box: box(h: 0.05))
        #expect(ChildEstimator.proportion(small, imageHeight: 1080) == nil)
    }

    @Test func twoCuesMakeAChildAndItStays() {
        var e = ChildEstimator()
        for _ in 0..<6 { e.add(proportion: 5.2) }
        let alone = e.decide(); #expect(!alone)  // proportions alone: could be someone sitting
        for _ in 0..<3 { e.add(besideRatio: 0.68) }
        let both = e.decide(); #expect(both)
        // Later readings like an adult's don't undo it.
        for _ in 0..<40 { e.add(proportion: 7); e.add(besideRatio: 1) }
        let kept = e.decide(); #expect(kept)

        var short = ChildEstimator()
        short.set(heightRatio: 0.7)
        for _ in 0..<3 { short.add(besideRatio: 0.75) }
        let isChild = short.decide(); #expect(isChild)
        var adult = ChildEstimator()
        adult.set(heightRatio: 0.95)
        for _ in 0..<6 { adult.add(proportion: 7.1); adult.add(besideRatio: 0.9) }
        let isAdult = !adult.decide(); #expect(isAdult)
    }

    func person(child: Bool) -> WorldObject {
        WorldObject(id: 5, cls: .person, box: box(h: 0.12), distance: 14, distanceStd: 0.6, source: .fused,
                    lateral: -3.2, halfWidth: 0.2, rangeRate: -8, rangeAccel: 0, rangeAccelStd: 0.5, ttc: nil,
                    headway: nil, inPath: false, coasting: false, age: 2, lateralRate: 1.0, child: child ? true : nil)
    }

    func hazards(_ o: WorldObject) -> [Hazard] {
        let w = WorldSnapshot(t: 0, ego: EgoState(t: 0, speed: 8, yawRate: 0, pitch: 0.03, accel: 0),
                              path: EgoPath(curvature: 0, halfWidth: 1.2), objects: [o], leadID: nil, markings: [])
        return RiskRules().evaluate(w, car: .cx5).filter { $0.kind == .pedestrianEntering }
    }

    @Test func aChildWalkingOutAwayFromACrossing() throws {
        // 3 m from the middle of our path at 1 m/s, no crossing: an adult is walking along the
        // pavement until at the kerb; a child gets the alert now.
        #expect(hazards(person(child: false)).isEmpty)
        let h = try #require(hazards(person(child: true)).first)
        #expect(h.child == true)
        #expect(h.kind.text(child: h.child) == "Criança a atravessar")
        #expect(HazardKind.pedestrianEntering.text(child: nil) == "Peão a atravessar")
    }
}

