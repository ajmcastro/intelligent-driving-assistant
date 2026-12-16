import DriveCore
import DriveUI
import Testing

@Suite struct SceneQualityTests {
    func obj(_ id: Int, _ d: Double, severity: Severity? = nil, lead: Bool = false) -> RoadScene.Object {
        RoadScene.Object(id: id, cls: .car, distance: d, lateral: 0, halfWidth: 0.9, isLead: lead, severity: severity)
    }

    @Test func reducedKeepsAlertedAndNearest() {
        var objects = (0..<20).map { obj($0, 5 + Double($0) * 4) }
        objects.append(obj(99, 120, severity: .warning))
        objects.append(obj(98, 90, lead: true))
        let shown = SceneQuality.reduced.visible(objects)
        #expect(shown.count == SceneQuality.reducedObjects)
        #expect(shown.contains { $0.id == 99 } && shown.contains { $0.id == 98 })
        #expect(shown.contains { $0.id == 0 })
        #expect(SceneQuality.full.visible(objects).count == objects.count)
        #expect(SceneQuality.forThermal(.nominal) == .full && SceneQuality.forThermal(.fair) == .reduced)
    }
}
