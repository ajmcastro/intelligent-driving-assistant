import AVFoundation
import DriveCore
import DriveUI
import MapKit
import Replay
import SwiftUI

/// Loads a session and keeps the HUD in sync with video playback.
@Observable
@MainActor
final class ReplayModel {
    private(set) var session: RecordedSession?
    private(set) var brakeMarks: [Double] = []
    private(set) var route: [CLLocationCoordinate2D] = []
    private(set) var loadError: String?
    private(set) var videoTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    let player = AVPlayer()
    private var observer: Any?

    func load(_ url: URL) async {
        do {
            let s = try await Task.detached(priority: .userInitiated) { try RecordedSession(folder: url) }.value
            session = s
            route = s.locations.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            brakeMarks = BrakeEventFinder.find(in: s).compactMap(\.videoTime)
            duration = s.meta.duration ?? 0
            player.replaceCurrentItem(with: AVPlayerItem(url: s.videoURL))
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15), queue: .main) {
                [weak self] time in
                MainActor.assumeIsolated { self?.videoTime = time.seconds }
            }
            play()
        } catch {
            loadError = error.localizedDescription
        }
    }

    func play() { player.play(); isPlaying = true }
    func pause() { player.pause(); isPlaying = false }
    func toggle() { isPlaying ? pause() : play() }

    func seek(to t: Double) {
        videoTime = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
    }

    // Values at the current video time.
    private var hostTime: Double? { session?.hostTime(videoTime: videoTime) }
    var location: LocationSample? { hostTime.flatMap { session?.location(at: $0) } }
    var heading: Double? {
        guard let t = hostTime, let h = session?.heading(at: t) else { return location?.course }
        return h.trueHeading >= 0 ? h.trueHeading : h.magnetic
    }
    var motion: MotionSample? { hostTime.flatMap { session?.motion(at: $0) } }
    var device: DeviceSample? { hostTime.flatMap { session?.device(at: $0) } }
}

struct SessionReplayView: View {
    @Environment(\.driveTheme) private var theme
    var summary: SessionSummary
    @State private var model = ReplayModel()
    @State private var showGuides = true

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()
            PlayerLayerView(player: model.player).ignoresSafeArea()
            if showGuides, let k = summary.meta.camera?.intrinsics, let m = model.motion {
                HorizonOverlay(pitch: Geometry.pitch(deviceGravity: m.gravity),
                               roll: Geometry.roll(deviceGravity: m.gravity), intrinsics: k, fill: false,
                               showDistanceMarks: true, cameraHeight: summary.meta.car?.cameraHeight ?? 1.3)
                    .ignoresSafeArea()
            }
            VStack {
                HStack(alignment: .top) {
                    hud
                    Spacer()
                    miniMap
                }
                Spacer()
                timeline
            }
            .padding(DriveMetrics.gutter)
            if let error = model.loadError {
                Text(error).padding().drivePanel()
            }
        }
        .navigationTitle(summary.meta.created.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showGuides.toggle() } label: {
                    Image(systemName: showGuides ? "ruler.fill" : "ruler")
                }
            }
        }
        .task { await model.load(summary.url) }
        .onDisappear { model.stop() }
    }

    private var hud: some View {
        HStack(spacing: 18) {
            SpeedReadout(metersPerSecond: model.location?.speed, size: 38)
            Divider().frame(height: 32).overlay(theme.hairline)
            HeadingReadout(degrees: model.heading)
            if let m = model.motion {
                Divider().frame(height: 32).overlay(theme.hairline)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Long. accel").font(DriveFont.label(11)).foregroundStyle(theme.textSecondary)
                    Text(String(format: "%+.2f g", Self.rounded(-BrakeEventFinder.deceleration(m))))
                        .font(DriveFont.value(16)).foregroundStyle(theme.textPrimary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .drivePanel(cornerRadius: 24)
    }

    /// Avoids showing "-0.00".
    private static func rounded(_ g: Double) -> Double { abs(g) < 0.005 ? 0 : g }

    private var miniMap: some View {
        Map(initialPosition: .automatic, interactionModes: []) {
            if model.route.count > 1 {
                MapPolyline(coordinates: model.route).stroke(theme.accent, lineWidth: 4)
            }
            if let loc = model.location {
                Annotation("", coordinate: CLLocationCoordinate2D(latitude: loc.lat, longitude: loc.lon)) {
                    Circle().fill(theme.accent).frame(width: 14, height: 14)
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .shadow(radius: 3)
                }
            }
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
        .frame(width: 240, height: 150)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(theme.hairline))
        .opacity(model.route.isEmpty ? 0 : 1)
    }

    private var timeline: some View {
        HStack(spacing: 14) {
            Button { model.toggle() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 18, weight: .bold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.glass)
            Text(DriveFormat.duration(model.videoTime)).font(DriveFont.value(14)).foregroundStyle(theme.textPrimary)
            GeometryReader { geo in
                let w = geo.size.width
                let progress = model.duration > 0 ? min(1, model.videoTime / model.duration) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.15)).frame(height: 6)
                    Capsule().fill(theme.accent).frame(width: w * progress, height: 6)
                    ForEach(model.brakeMarks, id: \.self) { t in
                        Capsule().fill(theme.warning).frame(width: 4, height: 16)
                            .offset(x: model.duration > 0 ? w * t / model.duration - 2 : 0)
                    }
                    Circle().fill(.white).frame(width: 16, height: 16).offset(x: w * progress - 8)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    model.seek(to: max(0, min(model.duration, g.location.x / w * model.duration)))
                })
            }
            .frame(height: 44)
            Text(DriveFormat.duration(model.duration)).font(DriveFont.value(14)).foregroundStyle(theme.textSecondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .drivePanel(cornerRadius: 26)
    }
}

/// AVPlayerLayer without system controls (we draw our own glass controls).
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerView {
        let v = PlayerView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        return v
    }

    func updateUIView(_ uiView: PlayerView, context: Context) {}

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
