import Testing
@testable import DriveCore

/// A drive simulated second by second: speed (km/h), on the mount or not, charging or not.
private struct Drive {
    var auto = AutoRecorder()
    var recording = false
    var t = 0.0
    var log: [(t: Double, action: AutoRecorder.Action)] = []

    mutating func run(_ seconds: Int, kmh: Double?, mounted: Bool = true, charging: Bool? = true) {
        for _ in 0..<seconds {
            let i = AutoRecorder.Input(t: t, speed: kmh.map { $0 / 3.6 }, fixTime: kmh == nil ? nil : t,
                                       pitch: mounted ? 0.05 : 1.4, roll: mounted ? 0.02 : 0.1, charging: charging)
            let a = auto.update(i, recording: recording)
            switch a {
            case .start: recording = true
            case .stop: recording = false
            case .none: break
            }
            if a != .none { log.append((t, a)) }
            t += 1
        }
    }
}

struct AutoRecorderTests {
    @Test func startsWhenMovingOnTheMountAndStopsWhenParked() {
        var d = Drive()
        d.run(20, kmh: 0)                  // engine running, phone on the mount
        #expect(!d.recording && d.auto.status == .waitingToMove)
        d.run(2, kmh: 15)
        #expect(!d.recording)              // not yet 3 s
        d.run(3, kmh: 15)
        #expect(d.recording)
        d.run(600, kmh: 50)
        d.run(90, kmh: 0)                  // a long red light: keeps recording
        #expect(d.recording)
        // Stood 89 s so far: stops in 180 − 89 s.
        if case .stoppingIn(let s) = d.auto.status { #expect(s == 91) } else { Issue.record("\(d.auto.status)") }
        d.run(60, kmh: 30)
        d.run(181, kmh: 0)                 // parked, charger still on
        #expect(!d.recording)
        #expect(d.log.last?.action == .stop(.parked))
        #expect(d.log.count == 2)
    }

    @Test func ignitionOffStopsQuickly() {
        var d = Drive()
        d.run(5, kmh: 20)
        #expect(d.recording)
        d.run(30, kmh: 0)
        d.run(16, kmh: 0, charging: false) // ignition off cuts the USB power
        #expect(!d.recording && d.log.last?.action == .stop(.unplugged))
        #expect(d.auto.status == .needsCharger)
    }

    @Test func losingPowerWhileMovingDoesNotStop() {
        var d = Drive()
        d.run(5, kmh: 20)
        d.run(120, kmh: 60, charging: false)  // loose cable
        #expect(d.recording)
    }

    @Test func notOnTheMountNeverStarts() {
        var d = Drive()
        d.run(60, kmh: 50, mounted: false)     // in a pocket, as a passenger
        #expect(!d.recording && d.auto.status == .needsMount)
        d.run(60, kmh: 50, charging: false)    // on the mount, not charging
        #expect(!d.recording && d.auto.status == .needsCharger)
        d.run(60, kmh: 50, charging: nil)      // charging unknown (Simulator): allowed
        #expect(d.recording)
    }

    @Test func takenOffTheMountWhileStoppedStops() {
        var d = Drive()
        d.run(5, kmh: 20)
        d.run(30, kmh: 0)
        d.run(11, kmh: 0, mounted: false)
        #expect(!d.recording && d.log.last?.action == .stop(.offMount))
    }

    @Test func noGPSInATunnelKeepsRecording() {
        var d = Drive()
        d.run(5, kmh: 20)
        d.run(400, kmh: nil)
        #expect(d.recording)
    }

    @Test func manualStopIsRespectedUntilTheCarStops() {
        var d = Drive()
        d.run(5, kmh: 30)
        #expect(d.recording)
        d.recording = false
        d.auto.driverStopped()
        d.run(120, kmh: 40)
        #expect(!d.recording && d.auto.status == .pausedByDriver)
        d.run(5, kmh: 0)                       // stops at a light
        d.run(4, kmh: 20)
        #expect(d.recording)
    }
}
