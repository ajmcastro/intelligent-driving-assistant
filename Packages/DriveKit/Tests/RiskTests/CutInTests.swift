import DriveCore
import Testing
import WorldModel

@testable import Risk

/// Cut-ins (M4): a car beside us, close ahead, moving into our path.
struct CutInTests {
    /// A car in the left lane: centre `lateral` m from ours, moving right at `rate` m/s, at the
    /// same speed as us.
    func car(lateral: Double = -2.4, rate: Double = 1.4, distance: Double = 10, age: Double = 3,
             signal: TurnSignal? = nil) -> WorldObject {
        WorldObject(id: 7, cls: .car, box: Detection(cls: .car, p: 0.9, x: 0.2, y: 0.45, w: 0.2, h: 0.15),
                    distance: distance, distanceStd: 0.5, source: .fused, lateral: lateral, halfWidth: 0.9,
                    rangeRate: 0, rangeAccel: 0, rangeAccelStd: 0.5, ttc: nil, headway: nil, inPath: false,
                    coasting: false, age: age, lateralRate: rate, turnSignal: signal)
    }

    func hazards(_ o: WorldObject, speed: Double = 14, yaw: Double = 0) -> [Hazard] {
        let w = WorldSnapshot(t: 0, ego: EgoState(t: 0, speed: speed, yawRate: yaw, pitch: 0.03, accel: 0),
                              path: EgoPath(curvature: 0, halfWidth: 1.2), objects: [o], leadID: nil)
        return RiskRules().evaluate(w, car: .cx5).filter { $0.kind == .cutIn }
    }

    // `WorldModel.pathGap` for a car beside us takes its near side at its front (4 m further),
    // where it is wider of our path: near side 0.7 m from the middle at 10 m reads as ~1 m.

    @Test func aCarMovingInCloseAheadIsACutIn() {
        #expect(!hazards(car(lateral: -1.6)).isEmpty)
        #expect(!hazards(car(lateral: 1.6, rate: -1.4)).isEmpty)  // from the right, moving left
        // Further out it would take longer than the horizon (0.8 s) or be beyond `cutInMaxGap`.
        #expect(hazards(car(lateral: -2.4)).isEmpty)
    }

    /// A "train" (a tram on its rails, or a wall misread as one) never cuts in.
    @Test func aTrainIsNotACutIn() {
        var o = car(lateral: -1.6)
        o.cls = .train
        #expect(hazards(o).isEmpty)
    }

    @Test func closeIsAWarningFurtherACaution() throws {
        let near = try #require(hazards(car(lateral: -1.6, distance: 9)).first)  // 7.1 m: 0.5 s
        #expect(near.level == .warning)
        let far = try #require(hazards(car(lateral: -1.6, distance: 18)).first)  // 16.1 m: 1.15 s
        #expect(far.level == .caution)
    }

    @Test func slowOrOutwardDriftIsNot() {
        #expect(hazards(car(lateral: -1.6, rate: 0.3)).isEmpty)
        #expect(hazards(car(lateral: -1.6, rate: 0.6)).isEmpty)  // under 0.75 m/s: drifting, not cutting in
        #expect(hazards(car(lateral: -1.6, rate: -1.0)).isEmpty)  // moving away
        #expect(hazards(car(lateral: -1.6, rate: 3.0)).isEmpty)  // the box jumped to another car
    }

    @Test func aSignalLowersTheSpeedNeeded() {
        // 0.3 m/s towards us with the right indicator on; near side 0.1 m from the middle.
        #expect(hazards(car(lateral: -1.0, rate: 0.3)).isEmpty)
        #expect(!hazards(car(lateral: -1.0, rate: 0.3, signal: .right)).isEmpty)
        #expect(hazards(car(lateral: -1.0, rate: 0.3, signal: .left)).isEmpty)  // signalling away
    }

    @Test func notWhileTurningCrawlingFarOrNew() {
        let o = car(lateral: -1.6)
        #expect(hazards(o, yaw: 0.1).isEmpty)
        #expect(hazards(o, speed: 4).isEmpty)
        #expect(hazards(car(lateral: -1.6, distance: 25)).isEmpty)
        #expect(hazards(car(lateral: -1.6, age: 0.5)).isEmpty)
        // Already in our lane (on a bend, cars ahead drift sideways in the image).
        #expect(hazards(car(lateral: -0.5)).isEmpty)
    }
}
