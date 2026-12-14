import DriveCore
import DriveUI
import RealityKit
import Testing

@testable import Scene3D

/// Predicted-path ribbons (M4): which road users get one, and the mesh drawn for it.
@MainActor
struct PredictedPathTests {
    func object(_ cls: ObjectClass, lateral: Double, rate: Double?, distance: Double = 20, rangeRate: Double = -11,
                severity: Severity? = nil) -> RoadScene.Object {
        RoadScene.Object(id: 1, cls: cls, distance: distance, lateral: lateral, halfWidth: cls == .car ? 0.9 : 0.3,
                         rangeRate: rangeRate, severity: severity, lateralRate: rate)
    }

    let scene = RoadScene(objects: [], egoSpeed: 11.1, cameraHeight: 1.35, pitch: 0.03)

    @Test func personCrossingDrawsALineAcrossTheRoad() throws {
        let path = try #require(scene.predictedPath(object(.person, lateral: 3, rate: -1.4)))
        let end = try #require(path.last)
        #expect(path.count == 9)
        // 2 s: 2.8 m to the left, and hardly forward (standing still on the ground: 11.1 − 11).
        #expect(abs(end.y + 2.8) < 1e-9)
        #expect(abs(end.x - 0.2) < 1e-6)
    }

    @Test func onlyThingsMovingSidewaysThatMatter() {
        #expect(scene.predictedPath(object(.person, lateral: 3, rate: 0.3)) == nil)  // standing, swaying
        #expect(scene.predictedPath(object(.person, lateral: 3, rate: nil)) == nil)
        #expect(scene.predictedPath(object(.person, lateral: 3, rate: -1.4, distance: 60)) == nil)
        // A car beside us moving towards our path: yes; moving away: no, unless an alert is about it.
        #expect(scene.predictedPath(object(.car, lateral: -3.5, rate: 1, rangeRate: 0)) != nil)
        #expect(scene.predictedPath(object(.car, lateral: -3.5, rate: -1, rangeRate: 0)) == nil)
        #expect(scene.predictedPath(object(.car, lateral: -3.5, rate: -1, rangeRate: 0, severity: .caution)) != nil)
        // A car two lanes over drifting our way.
        #expect(scene.predictedPath(object(.car, lateral: -7, rate: 1, rangeRate: 0)) == nil)
    }

    @Test func ribbonPointsWhereTheyAreGoing() throws {
        let o = object(.person, lateral: 3, rate: -1.4)
        let e = Entity()
        RoadSceneBuilder.updateRibbon(e, o, path: scene.predictedPath(o), length: 0.45, theme: .night)
        let ribbon = try #require(e.findEntity(named: RoadSceneBuilder.ribbonName) as? ModelEntity)
        // The unit arrow's tip (0, 0, −1) lands 2.8 m to the left and 0.2 m ahead.
        let tip = ribbon.transform.matrix * SIMD4<Float>(0, 0, -1, 1)
        #expect(abs(tip.x + 2.8) < 0.01 && abs(tip.z + 0.2) < 0.01)
        // Standing still again: the arrow goes.
        RoadSceneBuilder.updateRibbon(e, o, path: nil, length: 0.45, theme: .night)
        #expect(e.findEntity(named: RoadSceneBuilder.ribbonName) == nil)
    }
}
