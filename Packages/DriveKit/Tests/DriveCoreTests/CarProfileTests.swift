import Foundation
import Testing
@testable import DriveCore

@Suite struct CarProfileTests {
    @Test func carsAddedLaterAppearNextToSavedOnes() throws {
        var cx5 = CarProfile.cx5
        cx5.cameraHeight = 1.3
        cx5.calibratedAt = Date(timeIntervalSince1970: 0)
        let url = FileManager.default.temporaryDirectory.appending(path: "profiles-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = CarProfileStore(url: url)
        try store.save([cx5, .cx60, .mx5])  // saved before the Kodiaq was added

        let loaded = store.load()
        #expect(loaded.map(\.id) == ["cx5", "cx60", "mx5", "kodiaq", "pajero"])
        #expect(loaded[0].cameraHeight == 1.3)  // the calibration is kept
        #expect(loaded[0].isCalibrated)
    }

    @Test func savedProfilesFromOlderBuildsStillLoad() throws {
        // No mount fields: profiles saved before they existed.
        let json = #"[{"id":"cx5","name":"Mazda CX-5 (2026)","camera_height":1.3,"pitch":0.1,"roll":0,"#
            + #""length":4.69,"width":1.86,"height":1.69,"camera_behind_bumper":1.9}]"#
        let profiles = try SessionMeta.makeDecoder().decode([CarProfile].self, from: Data(json.utf8))
        #expect(profiles.first?.mountHeading == nil)
        #expect(CarProfileStore.merged(profiles).count == CarProfile.defaults.count)
    }
}
