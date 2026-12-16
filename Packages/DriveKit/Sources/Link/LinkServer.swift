import DriveCore
import Foundation
import Network
import os

/// The iPhone's side of the link: advertises itself over Bonjour, accepts displays and sends them
/// every state update. It never waits for a display: with none connected, `broadcast` does nothing,
/// so the phone keeps working alone.
public final class LinkServer: @unchecked Sendable {
    public enum Event: Sendable, Equatable {
        case listening(port: UInt16)
        /// Displays currently connected (after their hello).
        case displays([LinkHello])
        case failed(String)
    }

    public let events: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation

    private let hello: LinkHello
    private let serviceName: String?
    private let loopbackOnly: Bool
    private let port: UInt16?
    private let queue = DispatchQueue(label: "ida.link.server")
    private var listener: NWListener?
    private var peers: [ObjectIdentifier: Peer] = [:]
    private struct Peer {
        var connection: LinkConnection
        var hello: LinkHello?
        /// Skip video until a keyframe: just joined, or a frame was skipped for backlog.
        var needsKeyframe = true
    }
    private let keyframeWanted = OSAllocatedUnfairLock(initialState: false)
    private var heartbeat: DispatchSourceTimer?
    private var running = false
    /// A display that sends nothing for this long is dropped (it pings twice a second).
    static let silenceLimit = 5.0

    /// - Parameters:
    ///   - serviceName: Bonjour name to advertise, nil to only listen (tests).
    ///   - loopbackOnly: listen on 127.0.0.1 only (tests on the Mac).
    ///   - port: fixed port (tests); by default the system picks one and Bonjour carries it.
    public init(hello: LinkHello, serviceName: String?, loopbackOnly: Bool = false, port: UInt16? = nil) {
        self.port = port
        self.hello = hello
        self.serviceName = serviceName
        self.loopbackOnly = loopbackOnly
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(16))
    }

    deinit { continuation.finish() }

    public func start() {
        queue.async {
            guard !self.running else { return }
            self.running = true
            self.startListener()
            self.startHeartbeat()
        }
    }

    public func stop() {
        queue.sync {
            running = false
            listener?.cancel()
            listener = nil
            heartbeat?.cancel()
            heartbeat = nil
            for p in peers.values { p.connection.cancel(reason: "stopped") }
            peers.removeAll()
        }
    }

    /// Sends a state update to every connected display.
    public func broadcast(_ state: LinkState) {
        queue.async {
            for p in self.peers.values where p.hello != nil {
                p.connection.sendOnQueue(.state(state))
            }
        }
    }

    /// Sends a camera frame to every display that can use it. A display that joined, or fell
    /// behind and had a frame skipped, gets nothing until the next keyframe (and one is requested).
    public func broadcast(_ frame: LinkVideoFrame) {
        queue.async {
            for (key, p) in self.peers where p.hello != nil {
                if p.needsKeyframe && !frame.keyframe { continue }
                if p.connection.videoHasRoom {
                    p.connection.sendOnQueue(.video(frame))
                    self.peers[key]?.needsKeyframe = false
                } else {
                    self.peers[key]?.needsKeyframe = true
                    self.keyframeWanted.withLock { $0 = true }
                }
            }
        }
    }

    /// True once after a display asked for a fresh start; the encoder then forces a keyframe.
    public func takeKeyframeRequest() -> Bool {
        keyframeWanted.withLock { w in
            defer { w = false }
            return w
        }
    }

    /// Number of displays connected right now.
    public var displayCount: Int { queue.sync { peers.values.filter { $0.hello != nil }.count } }

    private func startListener() {
        let l: NWListener
        do {
            let p = linkParameters(loopbackOnly: loopbackOnly)
            p.allowLocalEndpointReuse = true
            l = try NWListener(using: p, on: port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any)
        } catch {
            continuation.yield(.failed("listener: \(error)"))
            retryListener()
            return
        }
        if let serviceName { l.service = NWListener.Service(name: serviceName, type: linkServiceType) }
        l.stateUpdateHandler = { [weak self, weak l] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let port = l?.port?.rawValue { self.continuation.yield(.listening(port: port)) }
            case .failed(let e):
                // iOS stops listeners when the app goes to the background or the network changes.
                self.continuation.yield(.failed("listener: \(e)"))
                l?.cancel()
                if self.listener === l { self.listener = nil }
                self.retryListener()
            default:
                break
            }
        }
        l.newConnectionHandler = { [weak self] nw in self?.accept(nw) }
        l.start(queue: queue)
        listener = l
    }

    private func retryListener() {
        queue.asyncAfter(deadline: .now() + 1) {
            guard self.running, self.listener == nil else { return }
            self.startListener()
        }
    }

    private func accept(_ nw: NWConnection) {
        let c = LinkConnection(nw, queue: queue) { [weak self] c, event in self?.handle(c, event) }
        peers[ObjectIdentifier(c)] = Peer(connection: c)
        c.start()
    }

    private func handle(_ c: LinkConnection, _ event: LinkConnection.Event) {
        let key = ObjectIdentifier(c)
        switch event {
        case .ready:
            c.sendOnQueue(.hello(hello))
        case .message(.hello(let h)):
            peers[key]?.hello = h
            keyframeWanted.withLock { $0 = true }
            publishDisplays()
        case .message(.ping(let sent)):
            c.sendOnQueue(.pong(sent: sent, answered: HostClock.now()))
        case .message:
            break
        case .closed:
            let hadHello = peers[key]?.hello != nil
            peers[key] = nil
            if hadHello { publishDisplays() }
        }
    }

    private func publishDisplays() {
        continuation.yield(.displays(peers.values.compactMap(\.hello).sorted { $0.device < $1.device }))
    }

    private func startHeartbeat() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let now = HostClock.now()
            for p in self.peers.values where now - p.connection.lastReceived > Self.silenceLimit {
                p.connection.cancel(reason: "silent")
            }
        }
        t.resume()
        heartbeat = t
    }
}
