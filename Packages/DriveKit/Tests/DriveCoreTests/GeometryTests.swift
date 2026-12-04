import Foundation
import Testing
@testable import DriveCore

private let k = CameraIntrinsics(fx: 1400, fy: 1400, cx: 960, cy: 540, width: 1920, height: 1080)

@Suite struct GeometryTests {
    @Test func levelLandscapeMountHasZeroPitchAndRoll() {
        // Phone landscape, top edge to the left, screen facing the driver, camera level:
        // device +x points up, so gravity is along device −x.
        let g = Vector3(-1, 0, 0)
        #expect(abs(Geometry.pitch(deviceGravity: g)) < 1e-9)
        #expect(abs(Geometry.roll(deviceGravity: g)) < 1e-9)
    }

    @Test func tiltingCameraDownGivesPositivePitch() {
        // Camera tipped down by 5°: part of gravity now points along the camera's forward axis
        // (device −z).
        let a = 5.0 * .pi / 180
        let g = Vector3(-cos(a), 0, -sin(a))
        #expect(abs(Geometry.pitch(deviceGravity: g) - a) < 1e-9)
    }

    @Test func horizonIsAtCentreForLevelCamera() {
        #expect(Geometry.horizonRow(pitch: 0, intrinsics: k) == 540)
        // Looking down moves the horizon up the image.
        #expect(Geometry.horizonRow(pitch: 0.05, intrinsics: k) < 540)
    }

    @Test func groundDistanceRoundTrip() throws {
        let h = 1.35
        let pitch = 0.02
        for d in [5.0, 10, 20, 40, 80] {
            // Row at which a road point at distance d appears.
            let angle = atan(h / d) - pitch
            let row = k.cy + k.fy * tan(angle)
            let estimated = try #require(Geometry.groundDistance(imageRow: row, cameraHeight: h,
                                                                 pitch: pitch, intrinsics: k))
            #expect(abs(estimated - d) / d < 1e-9)
        }
    }

    @Test func groundDistanceIsNilAboveHorizon() {
        #expect(Geometry.groundDistance(imageRow: 300, cameraHeight: 1.3, pitch: 0, intrinsics: k) == nil)
    }

    @Test func distanceFromKnownWidth() throws {
        // A 1.8 m wide car 20 m away is fx * 1.8 / 20 = 126 px wide.
        let d = try #require(Geometry.distanceFromWidth(realWidth: 1.8, pixelWidth: 126, intrinsics: k))
        #expect(abs(d - 20) < 1e-9)
    }

    @Test func timeToCollisionFromScale() throws {
        // Object at 20 m closing at 10 m/s: after 0.1 s it is at 19 m, so it is 20/19 larger.
        let ttc = try #require(Geometry.timeToCollision(previousSize: 100, currentSize: 100 * 20 / 19,
                                                        dt: 0.1))
        #expect(abs(ttc - 1.9) < 1e-9)  // 19 m / 10 m/s
        #expect(Geometry.timeToCollision(previousSize: 100, currentSize: 95, dt: 0.1) == nil)
    }

    @Test func intrinsicsFromFOVAndScaling() {
        let a = CameraIntrinsics.fromHorizontalFOV(degrees: 90, width: 1920, height: 1080)
        #expect(abs(a.fx - 960) < 1e-9)
        let b = a.scaled(toWidth: 960, height: 540)
        #expect(abs(b.fx - 480) < 1e-9)
        #expect(b.cx == 480)
    }
}

@Suite struct DaylightTests {
    @Test func exposureValues() throws {
        // Sunny: 1/2000 s at ISO 50, f/1.78 → ≈ 13.6.
        let sun = try #require(DaylightEstimator.ev100(exposure: 1.0 / 2000, iso: 50, aperture: 1.78))
        #expect(abs(sun - 13.6) < 0.1)
        // Night street: 1/30 s at ISO 1000 → ≈ 3.3.
        let night = try #require(DaylightEstimator.ev100(exposure: 1.0 / 30, iso: 1000, aperture: 1.78))
        #expect(abs(night - 3.25) < 0.1)
    }

    @Test func switchesWithHysteresis() {
        var d = DaylightEstimator()
        d.smoothing = 1  // no smoothing, to test the thresholds
        #expect(d.update(exposure: 1.0 / 30, iso: 400) == false)  // EV ≈ 4.6 → night
        #expect(d.update(exposure: 1.0 / 60, iso: 400) == false)  // EV ≈ 5.6: between, stays night
        #expect(d.update(exposure: 1.0 / 250, iso: 200) == true)  // EV ≈ 8.6 → day
        #expect(d.update(exposure: nil, iso: nil) == true)
    }
}
