import DriveCore
import Testing

@testable import WorldModel

/// Facing angle from body pose (M4).
struct FacingTests {
    /// A person 0.1 × 0.3 of a 16:9 frame (box 192 × 324 px). Shoulders at y 0.25, hips at 0.55
    /// (torso 97 px); `ls`/`rs` = x of the left/right shoulder; `left`/`right` = confidence of that
    /// side's other joints; `nose` = x of the nose.
    func pose(ls: Double, rs: Double, nose: Double? = nil, left: Double = 0.5, right: Double = 0.5) -> PoseReading {
        var j: [String: [Double]] = ["leftShoulder": [ls, 0.25, 0.9], "rightShoulder": [rs, 0.25, 0.9],
                                     "leftHip": [ls, 0.55, 0.9], "rightHip": [rs, 0.55, 0.9]]
        for part in ["Ear", "Elbow", "Knee", "Ankle"] {
            j["left" + part] = [ls, 0.5, left]
            j["right" + part] = [rs, 0.5, right]
        }
        if let nose { j["nose"] = [nose, 0.12, 0.8] }
        return PoseReading(p: 0.8, x: 0.4, y: 0.3, w: 0.1, h: 0.3, j: j)
    }

    func angle(_ r: PoseReading) -> Double? { FacingEstimator.angle(r, imageAspect: 16.0 / 9) }

    @Test func squareOnFromWhichShoulderIsWhere() {
        // Shoulders 0.4 of the box wide = 77 px over a 97 px torso: square-on.
        #expect(angle(pose(ls: 0.7, rs: 0.3, nose: 0.5)) == 0)  // their left on the image's right
        #expect(angle(pose(ls: 0.3, rs: 0.7)) == 180)
    }

    @Test func turnedFromTheSideTheyShow() throws {
        // Shoulders 0.1 wide (19 px): nearly side-on, |cos| 0.26.
        let right = try #require(angle(pose(ls: 0.55, rs: 0.45, left: 0.8, right: 0.2)))  // left side seen
        #expect(right > 60 && right < 90)
        let left = try #require(angle(pose(ls: 0.55, rs: 0.45, left: 0.2, right: 0.8)))
        #expect(left < -60 && left > -90)
        // Turned away and to the left: shoulders reversed, right side seen.
        let awayLeft = try #require(angle(pose(ls: 0.45, rs: 0.55, left: 0.2, right: 0.8)))
        #expect(awayLeft < -90 && awayLeft > -120)
        // The nose to the left of the shoulders, both sides seen alike.
        #expect(try #require(angle(pose(ls: 0.55, rs: 0.45, nose: 0.3))) < -60)
        #expect(angle(pose(ls: 0.55, rs: 0.45)) == nil)  // no evidence either way
    }

    @Test func needsShouldersAndHips() {
        var r = pose(ls: 0.7, rs: 0.3)
        r.j["leftHip"] = nil
        r.j["rightHip"] = nil
        #expect(angle(r) == nil)
        r.j["root"] = [0.5, 0.55, 0.9]
        #expect(angle(r) == 0)
    }

    @Test func averagedOverASecond() {
        var e = FacingEstimator()
        #expect(e.add(t: 0, 80) == nil)  // too few
        _ = e.add(t: 0.1, 90)
        #expect(e.add(t: 0.2, 100) == 90)
        // Across ±180 the mean is away, not 0.
        var f = FacingEstimator()
        for (i, a) in [170.0, -170, 175, -175].enumerated() { _ = f.add(t: Double(i) * 0.1, a) }
        #expect(abs(f.state(at: 0.3) ?? 0) == 180)
        // Disagreeing: towards and away.
        var g = FacingEstimator()
        for (i, a) in [0.0, 180, 0, 180].enumerated() { _ = g.add(t: Double(i) * 0.1, a) }
        #expect(g.state(at: 0.3) == nil)
        #expect(e.state(at: 3) == nil)  // all old
    }
}
