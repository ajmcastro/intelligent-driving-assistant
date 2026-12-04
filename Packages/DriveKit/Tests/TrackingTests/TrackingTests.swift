import DriveCore
import Foundation
import Testing
@testable import Tracking

@Suite struct KalmanTests {
    @Test func constantVelocityConverges() {
        var f = KalmanCV(x: 0, posStd: 1, velStd: 5)
        var rng = SeededRandom(seed: 1)
        for i in 1...60 {
            let t = Double(i) * 0.05
            f.predict(dt: 0.05, accelStd: 0.5)
            f.update(3 * t + rng.normal(0.05), measStd: 0.05)
        }
        #expect(abs(f.v - 3) < 0.2)
        #expect(abs(f.x - 9) < 0.1)
    }

    @Test func constantAccelerationRecoversDeceleration() {
        // Range to a lead car closing at 5 m/s and braking relative at −4 m/s².
        var f = KalmanCA(x: 40, posStd: 2, velStd: 5, accStd: 5)
        var rng = SeededRandom(seed: 2)
        for i in 1...40 {
            let t = Double(i) * 0.05
            let truth = 40 - 5 * t - 2 * t * t
            f.predict(dt: 0.05, jerkStd: 3)
            f.update(truth + rng.normal(0.3), measStd: 0.3)
        }
        let t = 2.0
        #expect(abs(f.v - (-5 - 4 * t)) < 1.5)
        #expect(abs(f.a - (-4)) < 2)
    }
}

@Suite struct ByteTrackerTests {
    /// Two cars moving across the image in opposite directions, with box noise.
    func scene(frames: Int, fps: Double = 20, noise: Double = 0.003,
               score: (Int, Int) -> Double = { _, _ in 0.9 }) -> [DetectionFrame] {
        var rng = SeededRandom(seed: 7)
        return (0..<frames).map { i in
            let t = Double(i) / fps
            let a = Detection(cls: .car, p: score(0, i), x: 0.1 + 0.15 * t + rng.normal(noise), y: 0.5,
                              w: 0.1, h: 0.08)
            let b = Detection(cls: .car, p: score(1, i), x: 0.7 - 0.15 * t + rng.normal(noise), y: 0.52,
                              w: 0.1, h: 0.08)
            return DetectionFrame(t: 100 + t, det: [a, b])
        }
    }

    @Test func keepsIDsThroughCrossing() {
        var tracker = ByteTracker()
        var idsByFrame: [[Int: Double]] = []
        for f in scene(frames: 80) {
            let tracks = tracker.update(f)
            idsByFrame.append(Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0.box.x) }))
        }
        let allIDs = Set(idsByFrame.flatMap { $0.keys })
        #expect(allIDs.count == 2, "IDs: \(allIDs)")
        // Track 1 (first created, the left car) keeps moving right.
        let first = idsByFrame[5][1]!, last = idsByFrame[79][1]!
        #expect(last > first + 0.4)
    }

    @Test func lowScoreDetectionsKeepTheTrack() {
        // Car A's score drops to 0.3 (partly hidden) for frames 20–40: still the same track.
        var tracker = ByteTracker()
        var ids = Set<Int>()
        for f in scene(frames: 60, score: { obj, i in obj == 0 && (20...40).contains(i) ? 0.3 : 0.9 }) {
            for tr in tracker.update(f) where tr.box.x < 0.5 && f.t < 101 { ids.insert(tr.id) }
        }
        #expect(ids.count == 1)
        #expect(tracker.reported.count == 2)
    }

    @Test func shortGapIsBridgedByPrediction() {
        var tracker = ByteTracker()
        var frames = scene(frames: 60)
        for i in 25..<35 { frames[i].det.removeFirst() }  // car A missing for 0.5 s
        var ids = Set<Int>()
        for f in frames {
            for tr in tracker.update(f) where tr.box.y + tr.box.h / 2 < 0.55 { ids.insert(tr.id) }
        }
        #expect(ids == [1], "\(ids) \(tracker.tracks.map { ($0.id, $0.box.x, $0.box.y, $0.hits) })")
    }

    @Test func classFlickerKeepsTrackAndMajorityClass() {
        var tracker = ByteTracker()
        for i in 0..<30 {
            let cls: ObjectClass = i % 5 == 0 ? .truck : .car
            tracker.update(DetectionFrame(t: Double(i) / 20, det: [Detection(cls: cls, p: 0.8, x: 0.4, y: 0.5,
                                                                              w: 0.1, h: 0.08)]))
        }
        #expect(tracker.reported.count == 1)
        #expect(tracker.reported.first?.cls == .car)
    }

    @Test func singleFalseDetectionIsNotReported() {
        var tracker = ByteTracker()
        tracker.update(DetectionFrame(t: 0, det: [Detection(cls: .person, p: 0.9, x: 0.2, y: 0.2, w: 0.05, h: 0.1)]))
        #expect(tracker.reported.isEmpty)
        for i in 1...10 { tracker.update(DetectionFrame(t: Double(i) / 20, det: [])) }
        #expect(tracker.tracks.isEmpty)
    }

    @Test func seekResetsTracker() {
        var tracker = ByteTracker()
        for f in scene(frames: 10) { tracker.update(f) }
        #expect(!tracker.tracks.isEmpty)
        tracker.update(DetectionFrame(t: 50, det: []))
        #expect(tracker.tracks.isEmpty)
    }
}

/// Deterministic normal noise for tests (Box–Muller on a 64-bit LCG).
struct SeededRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func uniform() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
    mutating func normal(_ std: Double) -> Double {
        let u1 = max(uniform(), 1e-12), u2 = uniform()
        return std * sqrt(-2 * log(u1)) * cos(2 * .pi * u2)
    }
}
