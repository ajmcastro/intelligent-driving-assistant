import AVFoundation
import DriveCore
import DriveUI
import MapKit
import Perception
import Replay
import SwiftUI

/// Loads a session and keeps the HUD in sync with video playback.
@Observable
@MainActor
final class ReplayModel {
    /// Where the replay's detections come from.
    enum DetectionSource: String, CaseIterable {
        /// Run the detector again on the video frames as they play (the same pipeline as live).
        case rerun = "Run detector"
        /// Show the detections saved while recording.
        case recorded = "Recorded"
        case off = "Off"
    }

    private(set) var session: RecordedSession?
    private(set) var brakeMarks: [Double] = []
    private(set) var route: [CLLocationCoordinate2D] = []
    private(set) var loadError: String?
    private(set) var videoTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    var detectionSource: DetectionSource = .rerun {
        didSet { perception.reset() }
    }
    let player = AVPlayer()
    let perception = PerceptionModel()
    private var observer: Any?
    /// Hands decoded video frames (BGRA, as from the camera) to perception while playing.
    private var videoOutput: AVPlayerItemVideoOutput?
    private var frameTimer: Timer?
    private var ticks = 0

    func load(_ url: URL) async {
        do {
            let s = try await Task.detached(priority: .userInitiated) { try RecordedSession(folder: url) }.value
            session = s
            route = s.locations.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            brakeMarks = BrakeEventFinder.find(in: s).compactMap(\.videoTime)
            duration = s.meta.duration ?? 0
            let item = AVPlayerItem(url: s.videoURL)
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ])
            item.add(output)
            videoOutput = output
            player.replaceCurrentItem(with: item)
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15), queue: .main) {
                [weak self] time in
                MainActor.assumeIsolated { self?.videoTime = time.seconds }
            }
            play()
            await perception.start()
            if !perception.isReady, !s.detections.isEmpty { detectionSource = .recorded }
            startFrameTimer()
        } catch {
            loadError = error.localizedDescription
        }
    }

    func play() { player.play(); isPlaying = true }
    func pause() { player.pause(); isPlaying = false }
    func toggle() { isPlaying ? pause() : play() }

    func seek(to t: Double) {
        videoTime = t
        perception.reset()
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        frameTimer?.invalidate()
        frameTimer = nil
        perception.stop()
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
    }

    /// Polls the video output 30 times a second and submits each new frame. The perception engine
    /// keeps only the latest, so a slow detector skips frames rather than falling behind.
    private func startFrameTimer() {
        frameTimer?.invalidate()
        frameTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pullFrame() }
        }
    }

    private func pullFrame() {
        ticks += 1
        if ticks % 30 == 0 { perception.refreshPerf() }
        guard detectionSource == .rerun, perception.isReady, let output = videoOutput, let session else { return }
        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: itemTime),
              let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil),
              let t = session.hostTime(videoTime: itemTime.seconds) else { return }
        // Latency in replay is measured from hand-in, not from the (long past) recording time.
        perception.inlet.submit(FrameInput(pixelBuffer: buffer, t: t, arrival: HostClock.now()))
    }

    /// Detections to draw now, and whether they are too far from the shown frame (dimmed).
    var shownDetections: (frame: DetectionFrame, stale: Bool)? {
        guard let t = hostTime else { return nil }
        let frame: DetectionFrame? = switch detectionSource {
        case .rerun: perception.latest
        case .recorded: session?.detections(at: t)
        case .off: nil
        }
        guard let frame else { return nil }
        let gap = abs(frame.t - t)
        if gap > 1.5 { return nil }
        return (frame, gap > 0.3)
    }

    var hasRecordedDetections: Bool { !(session?.detections.isEmpty ?? true) }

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
            if let k = summary.meta.camera?.intrinsics, let shown = model.shownDetections {
                DetectionOverlay(frame: shown.frame, intrinsics: k, cameraHeight: summary.meta.car?.cameraHeight ?? 1.3,
                                 pitch: model.motion.map { Geometry.pitch(deviceGravity: $0.gravity) } ?? 0,
                                 fill: false, dimmed: shown.stale)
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
                Menu {
                    Picker("Detections", selection: $model.detectionSource) {
                        ForEach(ReplayModel.DetectionSource.allCases, id: \.self) { source in
                            Text(source.rawValue).tag(source)
                        }
                    }
                } label: {
                    Image(systemName: model.detectionSource == .off ? "eye.slash" : "viewfinder")
                }
                .accessibilityLabel("Detections")
            }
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
            if model.detectionSource != .off {
                Divider().frame(height: 32).overlay(theme.hairline)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Detections").font(DriveFont.label(11)).foregroundStyle(theme.textSecondary)
                    Text(detectionSummary).font(DriveFont.value(16)).monospacedDigit().foregroundStyle(theme.textPrimary)
                }
            }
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

    private var detectionSummary: String {
        switch model.detectionSource {
        case .off: return ""
        case .recorded:
            return model.hasRecordedDetections ? "\(model.shownDetections?.frame.det.count ?? 0) · rec" : "none saved"
        case .rerun:
            switch model.perception.status {
            case .loading: return "loading"
            case .noModel: return "no model"
            case .failed: return "failed"
            case .ready:
                let n = model.shownDetections?.frame.det.count ?? 0
                let p = model.perception.perf
                return p.detectFps > 0 ? String(format: "%d · %.0f ms", n, p.inferMsP50) : "\(n)"
            }
        }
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
