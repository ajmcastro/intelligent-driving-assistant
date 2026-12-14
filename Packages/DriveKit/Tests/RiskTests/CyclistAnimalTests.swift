import DriveCore
import Testing

@testable import Risk
@testable import WorldModel

/// Cyclists we would pass too close, and animals on the road (M4).
struct CyclistAnimalTests {
    let bikeBox = Detection(cls: .bicycle, p: 0.8, x: 0.6, y: 0.5, w: 0.03, h: 0.06)

    /// A bicycle `distance` m ahead, its middle `lateral` m to the side, closing at `closing` m/s.
    func bicycle(lateral: Double = 1.6, distance: Double = 25, closing: Double = 10, age: Double = 2) -> WorldObject {
        WorldObject(id: 5, cls: .bicycle, box: bikeBox, distance: distance, distanceStd: 1, source: .fused,
                    lateral: lateral, halfWidth: 0.3, rangeRate: -closing, rangeAccel: 0, rangeAccelStd: 0.5,
                    ttc: nil, headway: nil, inPath: false, coasting: false, age: age)
    }

    /// Its rider: a person whose box's lower half overlaps the bicycle's.
    var rider: WorldObject {
        WorldObject(id: 6, cls: .person, box: Detection(cls: .person, p: 0.8, x: 0.605, y: 0.46, w: 0.02, h: 0.07),
                    distance: 25, distanceStd: 1, source: .fused, lateral: 1.6, halfWidth: 0.25, rangeRate: -10,
                    rangeAccel: 0, rangeAccelStd: 0.5, ttc: nil, headway: nil, inPath: false, coasting: false,
                    age: 2, riding: true)
    }

    func snapshot(_ objects: [WorldObject], speed: Double, yaw: Double = 0, accel: Double = 0) -> WorldSnapshot {
        WorldSnapshot(t: 0, ego: EgoState(t: 0, speed: speed, yawRate: yaw, pitch: 0.03, accel: accel),
                      path: EgoPath(curvature: 0, halfWidth: 1.2), objects: objects, leadID: nil, markings: [])
    }

    func cyclist(_ bike: WorldObject, ridden: Bool = true, speed: Double = 16.7, yaw: Double = 0,
                 accel: Double = 0) -> [Hazard] {
        RiskRules().evaluate(snapshot(ridden ? [bike, rider] : [bike], speed: speed, yaw: yaw, accel: accel), car: .cx5)
            .filter { $0.kind == .cyclistAhead }
    }

    @Test func cyclistWeWouldPassTooClose() throws {
        // Near side 1.3 m from our middle: under half a metre from the car's side; reached in 2.3 s.
        let h = try #require(cyclist(bicycle()).first)
        #expect(h.level == .caution)
        #expect(abs(h.value - (1.3 - CarProfile.cx5.width / 2)) < 0.01)
        // In our lane, 1.5 s away: a warning.
        #expect(try #require(cyclist(bicycle(lateral: 0.5, distance: 17)).first).level == .warning)
        // On the left too.
        #expect(!cyclist(bicycle(lateral: -1.6)).isEmpty)
    }

    @Test func notWithRoomToSpareOrFarAway() {
        // Near side 2.7 m out: 1.78 m to spare.
        #expect(cyclist(bicycle(lateral: 3.0)).isEmpty)
        // 6.5 s away.
        #expect(cyclist(bicycle(distance: 67)).isEmpty)
        // Hardly closing: riding along behind it.
        #expect(cyclist(bicycle(closing: 0.5)).isEmpty)
    }

    @Test func notParkedOncomingTurningOrBrakingForIt() {
        // No one on it: a parked bike.
        #expect(cyclist(bicycle(), ridden: false).isEmpty)
        // Closing much faster than we drive: coming towards us in its own lane.
        #expect(cyclist(bicycle(closing: 20)).isEmpty)
        #expect(cyclist(bicycle(), yaw: 0.15).isEmpty)
        #expect(cyclist(bicycle(), speed: 3).isEmpty)
        #expect(cyclist(bicycle(age: 0.5)).isEmpty)
        // Braking at 3 m/s² matches its speed in 16.7 m, before reaching it (23.1 m).
        #expect(cyclist(bicycle(), accel: -3).isEmpty)
    }

    /// An animal `distance` m ahead, its middle `lateral` m to the side.
    func animal(lateral: Double = 1.2, distance: Double = 40, rate: Double? = nil, source: WorldObject.DistanceSource = .ground,
                age: Double = 1) -> WorldObject {
        WorldObject(id: 7, cls: .animal, box: Detection(cls: .animal, p: 0.8, x: 0.55, y: 0.52, w: 0.02, h: 0.01),
                    distance: distance, distanceStd: 2, source: source, lateral: lateral, halfWidth: 0.4,
                    rangeRate: -19.4, rangeAccel: 0, rangeAccelStd: 0.5, ttc: nil, headway: nil, inPath: false,
                    coasting: false, age: age, lateralRate: rate)
    }

    func animals(_ o: WorldObject, speed: Double = 19.4, accel: Double = 0) -> [Hazard] {
        RiskRules().evaluate(snapshot([o], speed: speed, accel: accel), car: .cx5).filter { $0.kind == .animalOnRoad }
    }

    @Test func animalAtTheEdgeOfOurLane() throws {
        // Near side 0.8 m from our middle, 2 s away at 70 km/h.
        #expect(try #require(animals(animal()).first).level == .warning)
        // 70 m: 3.5 s away, a caution.
        #expect(try #require(animals(animal(distance: 70)).first).level == .caution)
        // On the verge, walking into our path at 1.5 m/s: in it in 1.7 s, before we arrive.
        #expect(!animals(animal(lateral: -3, rate: 1.5)).isEmpty)
    }

    @Test func notBesideTheRoadInTheAirOrBrakedFor() {
        #expect(animals(animal(lateral: 3)).isEmpty)  // standing on the verge
        #expect(animals(animal(lateral: 3, rate: 1)).isEmpty)  // walking away
        #expect(animals(animal(distance: 100)).isEmpty)
        // Distance from its size only: nothing under it on the road (a bird flying).
        #expect(animals(animal(source: .size)).isEmpty)
        #expect(animals(animal(age: 0.2)).isEmpty)
        #expect(animals(animal(), speed: 3).isEmpty)
        // Braking at 6 m/s² stops in 31 m, short of it (38 m).
        #expect(animals(animal(), accel: -6).isEmpty)
    }
}
