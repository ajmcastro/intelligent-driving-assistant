import DriveCore
import DriveUI
import Link
import Observation
import UIKit

/// The iPhone's end of the iPad link (M5): advertises the phone on the local network from launch
/// and sends every pipeline result, live or replayed, to the connected iPads. With no iPad it
/// costs nothing: states are only built when a display is connected.
///
/// Swift note: `static let shared` makes this one object for the whole app (both the recorder and
/// the replay screen publish through it). `@MainActor` keeps it on the main thread with the UI.
@Observable
@MainActor
final class PhoneLink {
    static let shared = PhoneLink()

    /// iPads showing this phone right now.
    private(set) var displays: [LinkHello] = []
    private(set) var problem: String?

    private var server: LinkServer?
    private var seq = 0
    /// Camera frames → HEVC → iPads. Fed from the camera queue (or the replay), so it isn't on the
    /// main actor; `nonisolated` lets those threads reach it.
    nonisolated let video = LinkVideoSender()

    /// Starts advertising. Only iPhones send; an iPad is a display (see `DisplayModel`).
    func start() {
        guard server == nil, UIDevice.current.userInterfaceIdiom == .phone else { return }
        let hello = LinkHello(role: .camera, device: UIDevice.current.name, appVersion: DeviceInfo.appVersion)
        let s = LinkServer(hello: hello, serviceName: "IDA \(UIDevice.current.name)")
        server = s
        s.start()
        Task { [weak self] in
            for await e in s.events {
                guard let self else { return }
                switch e {
                case .displays(let d):
                    self.displays = d
                    self.problem = nil
                    self.video.configure(server: s, active: !d.isEmpty)
                case .failed(let why):
                    self.problem = why
                case .listening:
                    self.problem = nil
                }
            }
        }
    }

    /// Sends the drive model's latest scene and alert. `t` is the camera frame's host time when live
    /// (so the iPad can show the true end-to-end delay); replay passes the time it showed the frame.
    func publish(t: Double, drive: DriveModel, status: LinkStatus) {
        guard let server, !displays.isEmpty else { return }
        seq += 1
        server.broadcast(LinkState(t: t, seq: seq, scene: drive.scene, alert: drive.alert, status: status))
    }
}
