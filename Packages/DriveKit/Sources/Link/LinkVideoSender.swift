import CoreVideo
import Foundation
import os

/// Glue between the camera and the link: called on the camera queue with every frame, it encodes
/// only while a display is connected (no display, no encoder, no cost) and at half rate when the
/// phone is hot. Thread-safe: the main thread switches it on and off, the camera queue feeds it.
public final class LinkVideoSender: @unchecked Sendable {
    private struct State {
        var encoder: LinkVideoEncoder?
        var server: LinkServer?
        var every = 1
        var count = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Starts the encoder when `active` (a display is connected), stops it otherwise.
    public func configure(server: LinkServer?, active: Bool) {
        let old = state.withLock { s -> LinkVideoEncoder? in
            s.server = server
            guard active, let server else {
                defer { s.encoder = nil }
                return s.encoder
            }
            if s.encoder == nil {
                s.encoder = try? LinkVideoEncoder { [weak server] frame in server?.broadcast(frame) }
            }
            return nil
        }
        old?.invalidate()
    }

    /// Send every `n`th frame (1 = 30 fps, 2 = 15 fps).
    public func setEvery(_ n: Int) { state.withLock { $0.every = max(1, n) } }

    public var isActive: Bool { state.withLock { $0.encoder != nil } }

    /// Codec in use, once running (for the status screen).
    public var codec: LinkVideoFrame.Codec? { state.withLock { $0.encoder?.codec } }

    public func submit(_ pixelBuffer: CVPixelBuffer, t: Double) {
        let job = state.withLock { s -> (LinkVideoEncoder, LinkServer)? in
            guard let e = s.encoder, let srv = s.server else { return nil }
            s.count += 1
            return s.count % s.every == 0 ? (e, srv) : nil
        }
        guard let (encoder, server) = job else { return }
        encoder.encode(pixelBuffer, t: t, forceKeyframe: server.takeKeyframeRequest())
    }
}
