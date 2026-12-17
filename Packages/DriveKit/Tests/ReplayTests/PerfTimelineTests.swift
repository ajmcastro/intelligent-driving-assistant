import DriveCore
import Testing
@testable import Replay

struct PerfTimelineTests {
    func sample(_ t: Double, fps: Double = 20, target: Double = 20, memory: Double? = 500,
                left: Double? = 1500, thermal: ThermalLevel = .nominal) -> PerfSample {
        PerfSample(t: t, cameraFps: 30, detectFps: fps, inferMsP50: 30, inferMsP95: 40, latencyMsP50: 60,
                   latencyMsP95: 90, skipped: 0, thermal: thermal, targetFps: target,
                   memoryMb: memory, memoryAvailableMb: left)
    }

    @Test func steadyDriveHasNoWarnings() {
        let samples = (0..<3600).map { sample(Double($0)) }
        let p = PerfTimeline(samples)
        #expect(p.warnings.isEmpty)
        #expect(p.windows.count == 6)
        #expect(p.windows[0].detectFps == 20)
        #expect(p.windows[0].memoryMb == 500)
    }

    @Test func findsStallSlowRateGrowthAndLowRoom() {
        var samples: [PerfSample] = []
        for t in 0..<3600 where !(1000..<1020).contains(t) {
            let slow = (2000..<2100).contains(t)
            samples.append(sample(Double(t), fps: slow ? 10 : 20, memory: 500 + Double(t) / 10,
                                  left: t == 3000 ? 150 : 1500))
        }
        let w = PerfTimeline(samples).warnings
        #expect(w.contains { $0.hasPrefix("perf log stops for 21 s at 16:39") })
        #expect(w.contains { $0.hasPrefix("Detection below 75 %") && $0.hasSuffix("33:20.") })
        #expect(w.contains { $0.hasPrefix("Memory grew") })
        #expect(w.contains { $0.hasPrefix("Only 150 MB") })
    }

    @Test func warmUpGrowthIsNotALeak() {
        // +200 MB in the first 20 min, then flat: what the soak showed.
        let samples = (0..<3600).map { sample(Double($0), memory: 450 + min(Double($0), 1200) / 6) }
        #expect(PerfTimeline(samples).warnings.isEmpty)
    }

    @Test func slowerTargetWhenHotIsNotAWarning() {
        let samples = (0..<600).map { sample(Double($0), fps: 15, target: 15, thermal: .serious) }
        #expect(PerfTimeline(samples).warnings.isEmpty)
    }

    @Test func olderRecordingsWithoutMemory() {
        let p = PerfTimeline((0..<600).map { sample(Double($0), memory: nil, left: nil) })
        #expect(p.warnings.isEmpty)
        #expect(p.windows.allSatisfy { $0.memoryMb == nil })
    }

    @Test func memoryFieldsRoundTripAsSnakeCase() throws {
        let line = try JSONLines.makeEncoder().encode(sample(1))
        let text = String(decoding: line, as: UTF8.self)
        #expect(text.contains("\"memory_mb\":500"))
        #expect(text.contains("\"memory_available_mb\":1500"))
    }
}
