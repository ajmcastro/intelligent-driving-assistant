import Foundation
import Testing
@testable import DriveCore

@Suite struct AnalysisRatesTests {
    /// Frames picked per second from a 30 fps camera with a little jitter.
    func picked(_ rate: Double, pacer: inout Pacer, from: Double = 0, seconds: Double = 10) -> Double {
        var n = 0
        for i in 0..<Int(seconds * 30) where pacer.due(from + Double(i) / 30 + (i % 2 == 0 ? 0.001 : -0.001), rate: rate) { n += 1 }
        return Double(n) / seconds
    }

    @Test(arguments: [2, 5, 7.5, 10, 15, 20] as [Double])
    func pacerKeepsTheRate(_ rate: Double) {
        var p = Pacer()
        let got = picked(rate, pacer: &p)
        #expect(abs(got - rate) <= 0.2)
    }

    @Test func pacerFollowsChangesAndSeeks() {
        var p = Pacer()
        let all = picked(.infinity, pacer: &p)
        #expect(all == 30)
        _ = picked(1, pacer: &p, from: 10)
        let faster = picked(20, pacer: &p, from: 20)  // at once
        #expect(abs(faster - 20) <= 0.2)
        let afterSeek = p.due(5, rate: 1)  // a seek back doesn't wait
        #expect(afterSeek)
    }

    @Test func hotterMeansLessWork() {
        let levels = ThermalLevel.allCases.sorted().map { AnalysisRates.live(thermal: $0, standing: false) }
        for (a, b) in zip(levels, levels.dropFirst()) {
            #expect(b.detect <= a.detect && b.lanes < a.lanes && b.signs < a.signs)
        }
        let hot = AnalysisRates.live(thermal: .serious, standing: false)
        #expect(hot.detect >= 15)  // the M1 limit
        #expect(AnalysisRates.live(thermal: .nominal, standing: true).detect < hot.detect)
    }

    @Test func standingNeedsAFreshZeroSpeedForTwoSeconds() {
        func fix(_ t: Double, speed: Double) -> LocationSample {
            LocationSample(t: t, wall: 0, lat: 41, lon: -8, alt: 0, hAcc: 5, vAcc: 5, speed: speed, speedAcc: 1, course: 0,
                           courseAcc: 1)
        }
        var detector = StandstillDetector()
        func standing(_ l: LocationSample?, at t: Double) -> Bool { detector.update(l, at: t) }
        #expect(!standing(fix(0, speed: 0), at: 0))
        #expect(standing(fix(2, speed: 0.1), at: 2.1))
        #expect(!standing(fix(3, speed: 3), at: 3))  // moving again: at once
        #expect(!standing(fix(4, speed: 0), at: 4))
        #expect(!standing(fix(4, speed: 0), at: 8))  // GPS lost (a tunnel): not standing
        #expect(!standing(fix(9, speed: -1), at: 9))  // speed unknown
        #expect(!standing(nil, at: 20))
    }

    @Test func skippedLaneReadingIsWrittenOnlyWhenSkipped() throws {
        var f = RoadFrame(t: 1)
        #expect(!String(decoding: try JSONEncoder().encode(f), as: UTF8.self).contains("lanesRead"))
        f.lanesRead = false
        #expect(try JSONDecoder().decode(RoadFrame.self, from: JSONEncoder().encode(f)).lanesRead == false)
    }
}
