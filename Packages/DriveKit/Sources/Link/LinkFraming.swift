import Foundation

/// Byte framing for the link. TCP delivers a stream of bytes with no message boundaries, so each
/// message goes out as: type (1 byte) · payload length (4 bytes, big-endian) · payload.
/// Hello and state payloads are JSON (small, easy to inspect); ping/pong are raw doubles.
public enum LinkFraming {
    enum Kind: UInt8 {
        case hello = 1, state = 2, ping = 3, pong = 4, video = 5
    }

    /// Largest payload accepted; anything bigger means the stream is corrupt.
    public static let maxPayload = 8 << 20
    static let headerSize = 5

    public enum Failure: Error, Equatable {
        case unknownKind(UInt8)
        case tooLarge(Int)
        case badPayload(String)
    }

    public static func encode(_ message: LinkMessage) throws -> Data {
        let kind: Kind
        let payload: Data
        switch message {
        case .hello(let h):
            kind = .hello
            payload = try encoder.encode(h)
        case .state(let s):
            kind = .state
            payload = try encoder.encode(s)
        case .ping(let sent):
            kind = .ping
            payload = doubles([sent])
        case .pong(let sent, let answered):
            kind = .pong
            payload = doubles([sent, answered])
        case .video(let f):
            kind = .video
            payload = f.encoded()
        }
        var out = Data(capacity: headerSize + payload.count)
        out.append(kind.rawValue)
        withUnsafeBytes(of: UInt32(payload.count).bigEndian) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }

    static func decode(kind raw: UInt8, payload: Data) throws -> LinkMessage {
        guard let kind = Kind(rawValue: raw) else { throw Failure.unknownKind(raw) }
        do {
            switch kind {
            case .hello: return .hello(try decoder.decode(LinkHello.self, from: payload))
            case .state: return .state(try decoder.decode(LinkState.self, from: payload))
            case .ping:
                let v = try readDoubles(payload, count: 1)
                return .ping(sent: v[0])
            case .pong:
                let v = try readDoubles(payload, count: 2)
                return .pong(sent: v[0], answered: v[1])
            case .video:
                return .video(try LinkVideoFrame(decoding: payload))
            }
        } catch let f as Failure {
            throw f
        } catch {
            throw Failure.badPayload("\(kind): \(error)")
        }
    }

    private static func doubles(_ values: [Double]) -> Data {
        var d = Data(capacity: values.count * 8)
        for v in values {
            withUnsafeBytes(of: v.bitPattern.bigEndian) { d.append(contentsOf: $0) }
        }
        return d
    }

    private static func readDoubles(_ d: Data, count: Int) throws -> [Double] {
        guard d.count == count * 8 else { throw Failure.badPayload("expected \(count * 8) bytes, got \(d.count)") }
        let bytes = [UInt8](d)
        return (0..<count).map { i in
            var bits: UInt64 = 0
            for b in bytes[(i * 8)..<(i * 8 + 8)] { bits = bits << 8 | UInt64(b) }
            return Double(bitPattern: bits)
        }
    }

    // JSONEncoder/Decoder are thread-safe for encode/decode calls.
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()
}

/// Collects bytes as they arrive and hands back whole messages. A message split across several
/// TCP reads waits here until its last byte comes in.
public struct LinkFrameDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    /// Bytes waiting for the rest of their message.
    public var buffered: Int { buffer.count }

    public mutating func append(_ data: Data) throws -> [LinkMessage] {
        buffer.append(data)
        var out: [LinkMessage] = []
        while buffer.count >= LinkFraming.headerSize {
            let start = buffer.startIndex
            let kind = buffer[start]
            var length = 0
            for i in 1...4 { length = length << 8 | Int(buffer[start + i]) }
            guard length <= LinkFraming.maxPayload else { throw LinkFraming.Failure.tooLarge(length) }
            let end = start + LinkFraming.headerSize + length
            guard buffer.count >= LinkFraming.headerSize + length else { break }
            let payload = buffer.subdata(in: (start + LinkFraming.headerSize)..<end)
            buffer.removeSubrange(start..<end)
            out.append(try LinkFraming.decode(kind: kind, payload: payload))
        }
        if buffer.isEmpty { buffer = Data() }  // drop the old storage and reset its indices
        return out
    }
}

/// Estimates the other device's clock from ping/pong, the way NTP does: the answer was made
/// half-way through the round trip, so offset = answered − (sent + received)/2. The sample with
/// the shortest round trip is the least disturbed by queueing, so that one is used.
public struct LinkClockEstimator: Sendable {
    private var samples: [(rtt: Double, offset: Double)] = []
    private let keep: Int

    public init(keep: Int = 16) {
        self.keep = keep
    }

    /// Add a probe: `sent` and `received` on our clock, `answered` on theirs.
    public mutating func add(sent: Double, answered: Double, received: Double) {
        let rtt = received - sent
        guard rtt >= 0 else { return }
        samples.append((rtt, answered - (sent + received) / 2))
        if samples.count > keep { samples.removeFirst(samples.count - keep) }
    }

    /// Their clock minus ours (s).
    public var offset: Double? { samples.min(by: { $0.rtt < $1.rtt })?.offset }

    /// Shortest recent round trip (s).
    public var roundTrip: Double? { samples.map(\.rtt).min() }

    public mutating func reset() { samples.removeAll() }
}
