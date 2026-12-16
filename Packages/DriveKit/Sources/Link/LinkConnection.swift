import DriveCore
import Foundation
import Network

/// TCP parameters for the link: no Nagle delay (small state messages go out at once), keep-alive,
/// and peer-to-peer Wi-Fi allowed so iPhone and iPad find each other with no router.
func linkParameters(loopbackOnly: Bool = false) -> NWParameters {
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    tcp.enableKeepalive = true
    tcp.keepaliveIdle = 2
    tcp.keepaliveInterval = 1
    tcp.keepaliveCount = 2
    tcp.connectionTimeout = 3
    let p = NWParameters(tls: nil, tcp: tcp)
    p.includePeerToPeer = true
    if loopbackOnly { p.requiredInterfaceType = .loopback }
    return p
}

/// One open link to the other device: reads whole messages off the stream and sends messages,
/// dropping state updates when the network can't keep up (a fresh one follows in 50 ms).
///
/// Swift note: Network.framework calls back on a dispatch queue. All mutable state here is touched
/// only on that queue, which is why the class can be marked `@unchecked Sendable` (the compiler
/// can't check queue confinement itself).
public final class LinkConnection: @unchecked Sendable {
    public enum Event: Sendable {
        case ready
        case message(LinkMessage)
        case closed(String?)
    }

    /// Unsent bytes above which state updates are skipped.
    public static let stateBacklogLimit = 256 << 10
    /// Unsent bytes above which video frames are skipped: ~0.4 s of 2.5 Mbit/s video. More would
    /// mean showing old pictures; less, dropping frames on a normal Wi-Fi hiccup.
    public static let videoBacklogLimit = 128 << 10

    let connection: NWConnection
    let queue: DispatchQueue
    private var decoder = LinkFrameDecoder()
    private var unsent = 0
    private var closed = false
    private let handler: @Sendable (LinkConnection, Event) -> Void
    /// Last time anything arrived (host time), for the heartbeat.
    private(set) var lastReceived = HostClock.now()
    /// State updates skipped because of backlog (for the status screen).
    public private(set) var droppedStates = 0

    public var endpoint: NWEndpoint { connection.endpoint }

    init(_ connection: NWConnection, queue: DispatchQueue, handler: @escaping @Sendable (LinkConnection, Event) -> Void) {
        self.connection = connection
        self.queue = queue
        self.handler = handler
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.lastReceived = HostClock.now()
                self.handler(self, .ready)
                self.receive()
            case .failed(let e):
                self.close("failed: \(e)")
            case .waiting(let e):
                // No route yet (e.g. peer gone). Give up so the owner can look again.
                self.close("waiting: \(e)")
            case .cancelled:
                self.close(nil)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty {
                self.lastReceived = HostClock.now()
                do {
                    for m in try self.decoder.append(data) { self.handler(self, .message(m)) }
                } catch {
                    self.cancel(reason: "bad data: \(error)")
                    return
                }
            }
            if isComplete {
                self.cancel(reason: "closed by peer")
            } else if let error {
                self.cancel(reason: "receive: \(error)")
            } else {
                self.receive()
            }
        }
    }

    /// Send on the link queue. State updates are skipped while too much is still unsent.
    public func send(_ message: LinkMessage) {
        queue.async { self.sendOnQueue(message) }
    }

    /// Whether a video frame would be sent now rather than skipped for backlog.
    var videoHasRoom: Bool { !closed && unsent <= Self.videoBacklogLimit }

    func sendOnQueue(_ message: LinkMessage) {
        guard !closed else { return }
        if case .state = message, unsent > Self.stateBacklogLimit {
            droppedStates += 1
            return
        }
        guard let data = try? LinkFraming.encode(message) else { return }
        unsent += data.count
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.unsent -= data.count
            if let error { self.cancel(reason: "send: \(error)") }
        })
    }

    public func cancel(reason: String? = nil) {
        queue.async {
            guard !self.closed else { return }
            self.connection.cancel()
            self.close(reason)
        }
    }

    private func close(_ reason: String?) {
        guard !closed else { return }
        closed = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        handler(self, .closed(reason))
    }
}
