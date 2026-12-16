import DriveCore
import DriveUI
import Foundation
@testable import Link
import Testing

private func sampleState(seq: Int = 1, t: Double = 100) -> LinkState {
    var scene = RoadScene(objects: [
        .init(id: 3, cls: .car, distance: 18.5, lateral: 0.2, halfWidth: 0.9, rangeRate: -4, ttc: 4.6,
              inPath: true, isLead: true, severity: .warning, braking: true, signal: .left, lateralRate: 0.3),
        .init(id: 7, cls: .person, distance: 9, lateral: 3.1, halfWidth: 0.3, child: true),
    ], pathCurvature: 0.002, pathSeverity: .caution, egoSpeed: 13.9, cameraHeight: 1.3, pitch: 0.02)
    scene.lanes = [.init(c0: -1.7, c1: 0, c2: 0.001, zMin: 4, zMax: 40, kind: .left)]
    scene.signs = [.init(id: 1, cls: .stop, distance: 30, box: CGRect(x: 0.6, y: 0.3, width: 0.04, height: 0.05))]
    scene.markings = [.init(id: 2, kind: .crossing, near: 22, far: 26, left: -4, right: 4, severity: .info)]
    scene.speedLimit = 50
    scene.light = .red
    scene.lightArrow = .left
    let alert = AlertPresentation(id: 9, title: "Carro à frente a travar", detail: "18 m", severity: .warning,
                                  systemImage: "car.rear.fill", side: .centre)
    let status = LinkStatus(carId: "cx5", carName: "Mazda CX-5", recording: true, live: true, speed: 13.9,
                            course: 87, latitude: 38.7, longitude: -9.1, thermal: .fair, battery: 0.8, charging: true)
    return LinkState(t: t, seq: seq, scene: scene, alert: alert, status: status)
}

private let phoneHello = LinkHello(role: .camera, device: "iPhone", appVersion: "test")
private let padHello = LinkHello(role: .display, device: "iPad", appVersion: "test")

@Suite struct LinkFramingTests {
    @Test func everyMessageSurvivesTheTrip() throws {
        let messages: [LinkMessage] = [.hello(phoneHello), .state(sampleState()), .ping(sent: 12.5),
                                       .pong(sent: 12.5, answered: 9_876.25)]
        var decoder = LinkFrameDecoder()
        for m in messages {
            #expect(try decoder.append(LinkFraming.encode(m)) == [m])
        }
        #expect(decoder.buffered == 0)
    }

    @Test func messagesSplitAndJoinedByTCPComeOutWhole() throws {
        let messages: [LinkMessage] = [.state(sampleState(seq: 1)), .ping(sent: 1), .state(sampleState(seq: 2))]
        let bytes = try messages.reduce(into: Data()) { $0.append(try LinkFraming.encode($1)) }
        // One byte at a time.
        var decoder = LinkFrameDecoder()
        var out: [LinkMessage] = []
        for b in bytes { out += try decoder.append(Data([b])) }
        #expect(out == messages)
        // All at once.
        var whole = LinkFrameDecoder()
        #expect(try whole.append(bytes) == messages)
    }

    @Test func corruptStreamsAreRejected() throws {
        var d = LinkFrameDecoder()
        #expect(throws: LinkFraming.Failure.unknownKind(99)) { try d.append(Data([99, 0, 0, 0, 0])) }
        var big = LinkFrameDecoder()
        #expect(throws: LinkFraming.Failure.tooLarge(0x7F00_0000)) { try big.append(Data([2, 0x7F, 0, 0, 0])) }
    }

    @Test func aStateUpdateIsSmall() throws {
        // ~20 a second must stay far below what peer-to-peer Wi-Fi carries.
        let n = try LinkFraming.encode(.state(sampleState())).count
        #expect(n < 4_000)
    }
}

@Suite struct LinkClockTests {
    @Test func shortestRoundTripGivesTheOffset() {
        var c = LinkClockEstimator()
        let offset = 500.0  // their clock is 500 s ahead
        // (send delay, return delay): queueing makes some probes lopsided.
        for (out, back) in [(0.004, 0.030), (0.002, 0.002), (0.020, 0.003), (0.010, 0.010)] {
            let sent = 10.0
            c.add(sent: sent, answered: sent + out + offset, received: sent + out + back)
        }
        #expect(abs(c.offset! - offset) < 0.0005)
        #expect(abs(c.roundTrip! - 0.004) < 1e-9)
    }
}

/// Waits for the first event matching `match`, failing after `timeout` seconds.
private func first<E: Sendable>(_ stream: AsyncStream<E>, timeout: Double = 5,
                                where match: @escaping @Sendable (E) -> Bool) async throws -> E {
    try await withThrowingTaskGroup(of: E?.self) { group in
        group.addTask {
            for await e in stream where match(e) { return e }
            return nil
        }
        group.addTask {
            try await Task.sleep(for: .seconds(timeout))
            return nil
        }
        let result = try await group.next() ?? nil
        group.cancelAll()
        guard let result else { throw LinkTestTimeout() }
        return result
    }
}

private struct LinkTestTimeout: Error {}

@Suite(.serialized) struct LinkLoopbackTests {
    private func listen(_ server: LinkServer) async throws -> UInt16 {
        let e = try await first(server.events) { if case .listening = $0 { true } else { false } }
        guard case .listening(let port) = e else { throw LinkTestTimeout() }
        return port
    }

    @Test func displayReceivesStatesWithTheirAge() async throws {
        let server = LinkServer(hello: phoneHello, serviceName: nil, loopbackOnly: true)
        server.start()
        defer { server.stop() }
        let port = try await listen(server)

        let client = LinkClient(hello: padHello, target: .host("127.0.0.1", port: port))
        client.start()
        defer { client.stop() }
        let hi = try await first(client.events) { if case .connected = $0 { true } else { false } }
        #expect(hi == .connected(phoneHello))
        let displays = try await first(server.events) { if case .displays(let d) = $0 { !d.isEmpty } else { false } }
        #expect(displays == .displays([padHello]))

        // Wait for a clock estimate so ages are known.
        _ = try await first(client.events) { if case .roundTrip = $0 { true } else { false } }
        for seq in 1...20 { server.broadcast(sampleState(seq: seq, t: HostClock.now())) }
        var seen: [Int] = []
        var ages: [Double] = []
        for await e in client.events {
            if case .state(let s, let age) = e {
                seen.append(s.seq)
                if let age { ages.append(age) }
                if s.seq == 20 { break }
            }
        }
        #expect(seen == Array(1...20))
        // Same machine, same clock: the estimated age is the real transit time, well under 50 ms.
        #expect(!ages.isEmpty)
        #expect(ages.allSatisfy { $0 > -0.005 && $0 < 0.05 })
    }

    @Test func displayReconnectsAfterThePhoneComesBack() async throws {
        let first1 = LinkServer(hello: phoneHello, serviceName: nil, loopbackOnly: true)
        first1.start()
        let port = try await listen(first1)
        let client = LinkClient(hello: padHello, target: .host("127.0.0.1", port: port))
        client.start()
        defer { client.stop() }
        _ = try await first(client.events) { if case .connected = $0 { true } else { false } }

        // Phone app restarts: link drops, then the same port listens again.
        first1.stop()
        _ = try await first(client.events) { if case .disconnected = $0 { true } else { false } }
        let dropped = HostClock.now()
        let second = LinkServer(hello: phoneHello, serviceName: nil, loopbackOnly: true, port: port)
        second.start()
        defer { second.stop() }
        _ = try await first(client.events, timeout: 6) { if case .connected = $0 { true } else { false } }
        #expect(HostClock.now() - dropped < 5)
        second.broadcast(sampleState(seq: 42))
        let got = try await first(client.events) { if case .state = $0 { true } else { false } }
        if case .state(let s, _) = got { #expect(s.seq == 42) }
    }

    @Test func phoneKeepsBroadcastingWithNoDisplay() async throws {
        let server = LinkServer(hello: phoneHello, serviceName: nil, loopbackOnly: true)
        server.start()
        defer { server.stop() }
        _ = try await listen(server)
        for seq in 1...100 { server.broadcast(sampleState(seq: seq)) }
        #expect(server.displayCount == 0)
    }
}
