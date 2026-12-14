import Foundation
import Testing
@testable import WorldModel

/// Blinking found from amber readings over time.
@Suite struct TurnSignalTests {
    /// Readings at `rate` per second for `seconds`, the left/right lamps blinking at `hz` (0 = steady).
    func run(left: Double, right: Double, rate: Double = 15, seconds: Double = 3, noise: Double = 0.002)
        -> TurnSignal? {
        var detector = TurnSignalDetector()
        // Seeded: unseeded noise now and then lines up into a blink and fails the test.
        var rng = SplitMix(state: 7)
        var out: TurnSignal?
        for i in 0..<Int(seconds * rate) {
            let t = 100 + Double(i) / rate
            func lamp(_ hz: Double) -> Double {
                let on = hz > 0 && sin(2 * .pi * hz * t) > 0
                return (on ? 0.06 : 0.01) + Double.random(in: -noise...noise, using: &rng)
            }
            out = detector.add(t: t, left: lamp(left), right: lamp(right))
        }
        return out
    }

    @Test func oneSideBlinkingIsATurnSignal() {
        #expect(run(left: 1.5, right: 0) == .left)
        #expect(run(left: 0, right: 1.6) == .right)
        #expect(run(left: 1.5, right: 0, rate: 10) == .left)  // hot phone: 10 readings a second
    }

    @Test func bothSidesBlinkingAreHazardLights() {
        #expect(run(left: 1.5, right: 1.5) == .hazard)
    }

    @Test func steadyLampsOrNoiseAreNot() {
        #expect(run(left: 0, right: 0) == nil)
        #expect(run(left: 0, right: 0, noise: 0.02) == nil)
        #expect(run(left: 0.3, right: 0) == nil)  // a slow change (light, shadow)
        #expect(run(left: 1.5, right: 0, seconds: 1) == nil)  // too short to tell
    }

    @Test func aSignalStaysOnBrieflyWithoutReadings() {
        var detector = TurnSignalDetector()
        for i in 0..<45 {
            let t = Double(i) / 15
            _ = detector.add(t: t, left: sin(2 * .pi * 1.5 * t) > 0 ? 0.06 : 0.01, right: 0.01)
        }
        #expect(detector.state(at: 3.3) == .left)
        #expect(detector.state(at: 5) == nil)
    }
}

/// A small seeded generator (SplitMix64), so the noise is the same on every run.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
