import AVFoundation
import DriveCore
import DriveUI
import Link
import MapKit
import Perception
import Replay
import Risk
import Scene3D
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
        didSet {
            perception.reset()
            resetDrive()
        }
    }
    let player = AVPlayer()
    let perception = PerceptionModel()
    /// Tracking, risk and alerts, as live (M2).
    let drive = DriveModel()
    /// Index of the next recorded detection frame to feed (Recorded source).
    private var nextRecorded = 0
    private var observer: Any?
    /// Hands decoded video frames (BGRA, as from the camera) to perception while playing.
    private var videoOutput: AVPlayerItemVideoOutput?
    private var frameTimer: Timer?
    private var ticks = 0
    /// Called when playback reaches the end (the soak test moves to the next drive).
    var onEnd: (() -> Void)?

    /// - Parameter start: seconds into the video to start from (a moment picked in the trip summary).
    func load(_ url: URL, start: Double? = nil) async {
        do {
            let s = try await Task.detached(priority: .userInitiated) { try RecordedSession(folder: url) }.value
            session = s
            drive.configure(car: s.meta.car ?? .cx5)
            perception.onResult = { [weak self] frame, road in
                guard let self, self.detectionSource == .rerun else { return }
                self.feed(frame, road: road)
            }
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
            if let start, start > 0 {
                // A seek before the item is ready is dropped: wait for it (a fraction of a second).
                for _ in 0..<60 where item.status == .unknown { try? await Task.sleep(for: .milliseconds(50)) }
                seek(to: start)
            }
            play()
            await perception.start()
            if !perception.isReady, !s.detections.isEmpty { detectionSource = .recorded }
            startFrameTimer()
        } catch {
            loadError = error.localizedDescription
        }
    }

    func play() {
        if atEnd { seek(to: 0) }
        player.play()
        isPlaying = true
    }
    func pause() { player.pause(); isPlaying = false }
    func toggle() { isPlaying ? pause() : play() }

    func seek(to t: Double) {
        videoTime = t
        perception.reset()
        resetDrive()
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

    /// The video has played to its last frame (the player stops by itself there).
    private var atEnd: Bool {
        guard let item = player.currentItem, item.duration.isNumeric else { return false }
        return item.currentTime().seconds >= item.duration.seconds - 0.05
    }

    private func pullFrame() {
        ticks += 1
        // Playing past the end stops the player without telling us: show the play button again.
        if isPlaying, player.rate == 0, atEnd { isPlaying = false; onEnd?() }
        if ticks % 30 == 0 { perception.refreshPerf() }
        if detectionSource == .recorded { feedRecorded() }
        let rerun = detectionSource == .rerun && perception.isReady
        let video = PhoneLink.shared.video
        guard rerun || video.isActive, let output = videoOutput, let session else { return }
        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: itemTime),
              let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil),
              let t = session.hostTime(videoTime: itemTime.seconds) else { return }
        // The iPad sees replay as if live: stamped now, like the replayed states.
        video.submit(buffer, t: HostClock.now())
        guard rerun else { return }
        // Latency in replay is measured from hand-in, not from the (long past) recording time.
        perception.inlet.submit(FrameInput(pixelBuffer: buffer, t: t, arrival: HostClock.now()))
    }

    // MARK: - Drive pipeline

    private var intrinsics: CameraIntrinsics {
        session?.meta.camera?.intrinsics ?? CameraIntrinsics.fromHorizontalFOV(degrees: 68, width: 1920, height: 1080)
    }

    /// Runs one detection frame through the pipeline, with the ego state rebuilt from the session.
    private func feed(_ frame: DetectionFrame, road: RoadFrame?) {
        guard let session else { return }
        let ego = EgoEstimator.ego(at: frame.t, location: session.location(at: frame.t),
                                   recentMotion: Array(session.motions(from: frame.t - 0.3, to: frame.t)),
                                   fallbackPitch: drive.car.pitch, daylight: session.isDay(at: frame.t))
        let roll = session.motion(at: frame.t).map { Geometry.roll(deviceGravity: $0.gravity) } ?? drive.car.roll
        drive.process(frame, road: road, ego: ego, roll: roll, intrinsics: intrinsics, sound: isPlaying)
        let fix = session.location(at: frame.t)
        PhoneLink.shared.publish(t: HostClock.now(), drive: drive, status: LinkStatus(
            carId: drive.car.id, carName: drive.car.name,
            speed: fix.flatMap { $0.speed >= 0 ? $0.speed : nil },
            course: session.heading(at: frame.t).map { $0.trueHeading >= 0 ? $0.trueHeading : $0.magnetic }
                ?? fix.flatMap { $0.course >= 0 ? $0.course : nil },
            latitude: fix?.lat, longitude: fix?.lon, intrinsics: intrinsics, daylight: session.isDay(at: frame.t)))
    }

    /// Feeds the saved detections up to the current video time, in order. After a seek it starts
    /// 1 s earlier so tracks and speeds have settled when the picture appears.
    private func feedRecorded() {
        guard let session, let t = hostTime else { return }
        let frames = session.detections
        if nextRecorded == 0 || (nextRecorded < frames.count && frames[nextRecorded].t > t + 0.5) {
            nextRecorded = frames.firstIndex { $0.t >= t - 1 } ?? frames.count
        }
        while nextRecorded < frames.count, frames[nextRecorded].t <= t {
            feed(frames[nextRecorded], road: session.road(exactlyAt: frames[nextRecorded].t))
            nextRecorded += 1
        }
    }

    private func resetDrive() {
        drive.reset(keepLimit: false)
        nextRecorded = 0
    }

    /// The world scene to draw, if it is close to the shown frame.
    var shownScene: RoadScene? {
        guard detectionSource != .off, let t = hostTime, let scene = drive.scene,
              abs(drive.lastTime - t) < 1.0 else { return nil }
        return scene
    }

    var shownAlert: AlertPresentation? { shownScene == nil ? nil : drive.alert }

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
    /// The route driven up to the shown frame.
    var travelled: [CLLocationCoordinate2D] {
        guard let t = hostTime, let s = session else { return [] }
        return s.locations.prefix { $0.t <= t }.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
    }
    var heading: Double? {
        guard let t = hostTime, let h = session?.heading(at: t) else { return location?.course }
        return h.trueHeading >= 0 ? h.trueHeading : h.magnetic
    }
    var motion: MotionSample? { hostTime.flatMap { session?.motion(at: $0) } }
    var device: DeviceSample? { hostTime.flatMap { session?.device(at: $0) } }
}

/// Playback of one drive: the toolbar and dialogs around `ReplayStage`.
///
/// SwiftUI note: a view is redrawn when a value its own `body` reads changes. The moving values (time,
/// scene, alerts) are read only in `ReplayStage`; if this body read them, the toolbar would be rebuilt
/// many times a second and an open menu would lose taps.
struct SessionReplayView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var summary: SessionSummary
    /// Seconds into the video to start from.
    var start: Double? = nil
    /// Set by the soak test (`-soak`), which takes over the model.
    var soak: SoakRunner? = nil
    @State private var model = ReplayModel()
    @State private var pendingDelete: SessionSummary?
    @State private var showGuides = true
    @State private var muted = false

    var body: some View {
        ReplayStage(summary: summary, model: model, showGuides: showGuides)
        .navigationTitle(summary.meta.created.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .confirmDelete($pendingDelete) { session in
            model.stop()
            model.player.replaceCurrentItem(with: nil)  // let go of the file so its space is freed
            app.delete(session)
            dismiss()
        }
        .task {
            soak?.attach(model)
            await model.load(summary.url, start: start)
        }
        .onDisappear { model.stop() }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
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
            Button {
                muted.toggle()
                model.drive.sounder.muted = muted
            } label: {
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            }
            .accessibilityLabel(muted ? "Turn alert sounds on" : "Mute alert sounds")
        }
        ToolbarItem(placement: .primaryAction) {
            Button { showGuides.toggle() } label: {
                Image(systemName: showGuides ? "ruler.fill" : "ruler")
            }
            .accessibilityLabel(showGuides ? "Hide guides" : "Show guides")
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                SessionActions(session: summary) { pendingDelete = summary }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("Share or delete")
        }
    }
}

/// The video or 3D scene with everything that moves with it.
private struct ReplayStage: View {
    @Environment(\.driveTheme) private var theme
    var summary: SessionSummary
    var model: ReplayModel
    var showGuides: Bool
    /// The 3D road scene fills the screen and the video goes to the small panel.
    @State private var main3D = false

    private var profile: CarProfile { summary.meta.car ?? .cx5 }

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()
            if main3D {
                RoadSceneView(scene: model.shownScene, profile: profile).ignoresSafeArea()
            } else {
                videoLayers
            }
            if let a = model.shownAlert, a.severity >= .warning {
                EdgeGlow(side: a.side.edge, severity: a.severity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            VStack {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 10) {
                        hud
                        RoadStrip(scene: model.shownScene)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 10) {
                        miniMap
                        miniPanel
                    }
                }
                Spacer()
                timeline
            }
            .padding(DriveMetrics.gutter)
            // Floats above the timeline without moving the other panels.
            .overlay(alignment: .bottom) {
                if let a = model.shownAlert {
                    AlertPill(a)
                        .id(a.id)
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                        .padding(.bottom, 84)
                }
            }
            .animation(.snappy(duration: 0.25), value: model.shownAlert)
            if let error = model.loadError {
                Text(error).padding().drivePanel()
            }
        }
    }

    /// Video with the horizon guide and the AR world overlay.
    @ViewBuilder private var videoLayers: some View {
        PlayerLayerView(player: model.player).ignoresSafeArea()
        if showGuides, let k = summary.meta.camera?.intrinsics, let m = model.motion {
            HorizonOverlay(pitch: Geometry.pitch(deviceGravity: m.gravity),
                           roll: Geometry.roll(deviceGravity: m.gravity), intrinsics: k, fill: false,
                           showDistanceMarks: true, cameraHeight: profile.cameraHeight)
                .ignoresSafeArea()
        }
        if let k = summary.meta.camera?.intrinsics, let scene = model.shownScene {
            WorldOverlay(scene: scene, intrinsics: k, fill: false)
                .ignoresSafeArea()
        }
    }

    /// Picture-in-picture: the 3D scene, or the video when the 3D scene is full screen. Tap to swap.
    private var miniPanel: some View {
        Group {
            if main3D {
                PlayerLayerView(player: model.player)
            } else {
                RoadSceneView(scene: model.shownScene, profile: profile, compact: true)
            }
        }
        .frame(width: 240, height: 135)
        .background(theme.background)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(theme.hairline))
        .overlay(alignment: .topLeading) {
            Text(main3D ? "Video" : "3D")
                .font(DriveFont.label(11)).foregroundStyle(theme.textSecondary)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.black.opacity(0.4), in: Capsule())
                .padding(8)
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.snappy) { main3D.toggle() } }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(main3D ? "Show video full screen" : "Show 3D view full screen")
    }

    private var hud: some View {
        HStack(spacing: 18) {
            SpeedReadout(metersPerSecond: model.location?.speed, limitKmh: model.shownScene?.speedLimit, size: 38)
            if model.detectionSource != .off {
                SpeedLimitBadge(limit: model.shownScene?.speedLimit, speeding: model.shownScene?.speeding,
                                assumed: model.shownScene?.speedLimitAssumed ?? false, size: 40)
            }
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

    /// Heading-up 3D map following the replay, the route ahead faint and the part driven bright.
    private var miniMap: some View {
        DriveMapView(position: model.location.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) },
                     heading: model.location.flatMap { $0.course >= 0 && $0.speed > 2 ? $0.course : nil },
                     trail: model.travelled, route: model.route, distance: 420)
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
