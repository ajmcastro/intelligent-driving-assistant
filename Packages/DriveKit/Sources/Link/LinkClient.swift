import DriveCore
import Foundation
import Network

/// The iPad's side of the link: finds the iPhone over Bonjour, connects, and keeps reconnecting
/// whenever the link drops. Pings twice a second, which both measures the phone's clock (to know
/// how old each state is) and notices a silent link within ~2.5 s.
public final class LinkClient: @unchecked Sendable {
    public enum Target: Sendable, Equatable {
        /// First iPhone advertising `linkServiceType`.
        case bonjour
        /// A fixed address (tests).
        case host(String, port: UInt16)
    }

    public enum Event: Sendable, Equatable {
        case searching
        case connecting(String)
        case connected(LinkHello)
        /// `age`: seconds from the phone's camera frame to its arrival here, once the clock is known.
        case state(LinkState, age: Double?)
        /// A camera frame; `age` as for states.
        case video(LinkVideoFrame, age: Double?)
        /// Shortest recent ping round trip (s).
        case roundTrip(Double)
        case disconnected(String?)
    }

    public let events: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation

    private let hello: LinkHello
    private let target: Target
    private let queue = DispatchQueue(label: "ida.link.client")
    private var browser: NWBrowser?
    private var results: [NWEndpoint] = []
    private var connection: LinkConnection?
    private var connected = false
    private var clock = LinkClockEstimator()
    private var heartbeat: DispatchSourceTimer?
    private var running = false
    private var retryPending = false
    /// Nothing received for this long → treat the link as lost.
    static let silenceLimit = 2.5
    static let pingInterval = 0.5
    static let retryDelay = 0.5

    public init(hello: LinkHello, target: Target = .bonjour) {
        self.hello = hello
        self.target = target
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(128))
    }

    deinit { continuation.finish() }

    public func start() {
        queue.async {
            guard !self.running else { return }
            self.running = true
            self.continuation.yield(.searching)
            if case .bonjour = self.target { self.startBrowser() }
            self.startHeartbeat()
            self.connectIfIdle()
        }
    }

    public func stop() {
        queue.sync {
            running = false
            browser?.cancel()
            browser = nil
            heartbeat?.cancel()
            heartbeat = nil
            connection?.cancel(reason: "stopped")
            connection = nil
        }
    }

    /// Their clock minus ours (s), once measured.
    public var clockOffset: Double? { queue.sync { clock.offset } }

    private func startBrowser() {
        let b = NWBrowser(for: .bonjour(type: linkServiceType, domain: nil), using: linkParameters())
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            self.results = results.map(\.endpoint).sorted { "\($0)" < "\($1)" }
            self.connectIfIdle()
        }
        b.stateUpdateHandler = { [weak self, weak b] state in
            guard let self else { return }
            if case .failed = state {
                b?.cancel()
                self.browser = nil
                self.queue.asyncAfter(deadline: .now() + 1) {
                    if self.running, self.browser == nil { self.startBrowser() }
                }
            }
        }
        b.start(queue: queue)
        browser = b
    }

    private func connectIfIdle() {
        guard running, connection == nil else { return }
        let endpoint: NWEndpoint
        switch target {
        case .bonjour:
            guard let first = results.first else { return }
            endpoint = first
        case .host(let host, let port):
            guard let p = NWEndpoint.Port(rawValue: port) else { return }
            endpoint = .hostPort(host: NWEndpoint.Host(host), port: p)
        }
        continuation.yield(.connecting(Self.name(endpoint)))
        let c = LinkConnection(NWConnection(to: endpoint, using: linkParameters()), queue: queue) { [weak self] c, e in
            self?.handle(c, e)
        }
        connection = c
        c.start()
    }

    private func handle(_ c: LinkConnection, _ event: LinkConnection.Event) {
        guard c === connection else { return }
        switch event {
        case .ready:
            c.sendOnQueue(.hello(hello))
            c.sendOnQueue(.ping(sent: HostClock.now()))
        case .message(.hello(let h)):
            connected = true
            continuation.yield(.connected(h))
        case .message(.state(let s)):
            let age = clock.offset.map { HostClock.now() + $0 - s.t }
            continuation.yield(.state(s, age: age))
        case .message(.video(let f)):
            continuation.yield(.video(f, age: clock.offset.map { HostClock.now() + $0 - f.t }))
        case .message(.pong(let sent, let answered)):
            clock.add(sent: sent, answered: answered, received: HostClock.now())
            if let rtt = clock.roundTrip { continuation.yield(.roundTrip(rtt)) }
        case .message(.ping(let sent)):
            c.sendOnQueue(.pong(sent: sent, answered: HostClock.now()))
        case .closed(let reason):
            connection = nil
            connected = false
            clock.reset()
            continuation.yield(.disconnected(reason))
            scheduleRetry()
        }
    }

    private func scheduleRetry() {
        guard running, !retryPending else { return }
        retryPending = true
        queue.asyncAfter(deadline: .now() + Self.retryDelay) {
            self.retryPending = false
            guard self.running else { return }
            if self.connection == nil { self.continuation.yield(.searching) }
            self.connectIfIdle()
        }
    }

    private func startHeartbeat() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + Self.pingInterval, repeating: Self.pingInterval)
        t.setEventHandler { [weak self] in
            guard let self, let c = self.connection else { return }
            // Before the hello, allow the TCP connect (3 s timeout) to finish first.
            let limit = self.connected ? Self.silenceLimit : 5
            if HostClock.now() - c.lastReceived > limit {
                c.cancel(reason: "no data for \(limit) s")
            } else if self.connected {
                c.sendOnQueue(.ping(sent: HostClock.now()))
            }
        }
        t.resume()
        heartbeat = t
    }

    static func name(_ e: NWEndpoint) -> String {
        if case .service(let name, _, _, _) = e { return name }
        return "\(e)"
    }
}
