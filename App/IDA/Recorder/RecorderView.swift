import DriveCore
import DriveUI
import Perception
import Scene3D
import MapKit
import SwiftUI

/// Full-screen recorder for the windshield mount.
struct RecorderView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model = RecorderModel()
    @State private var showGuides = true
    @State private var muted = false
    /// The 3D road scene fills the screen and the camera goes to the small panel.
    @State private var main3D = false
    /// The 3D map panel under the picture-in-picture.
    @State private var showMap = true

    /// Day or night, from the camera's exposure; passed down so every HUD component follows it.
    private var theme: DriveTheme { model.isDay ? .day : .night }

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()
            cameraLayer
            alertGlow
            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomBar
            }
            .padding(DriveMetrics.gutter)
        }
        .environment(\.driveTheme, theme)
        .animation(.easeInOut(duration: 0.8), value: model.isDay)
        .animation(.snappy(duration: 0.25), value: currentAlert)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .task { await model.prepare(car: app.selectedCar) }
        .onDisappear {
            let model = self.model
            Task { await model.shutdown(); app.refreshSessions() }
        }
    }

    // MARK: - Layers

    @ViewBuilder private var cameraLayer: some View {
        if model.cameraAvailable && main3D {
            RoadSceneView(scene: liveScene, profile: app.selectedCar)
                .ignoresSafeArea()
        } else if model.cameraAvailable {
            CameraPreview(session: model.camera.session)
                .ignoresSafeArea()
            if showGuides, let k = model.intrinsics ?? model.camera.cameraInfo.map(Self.fallbackIntrinsics) {
                HorizonOverlay(pitch: model.pitch, roll: model.roll, intrinsics: k, fill: true,
                               showDistanceMarks: true, cameraHeight: app.selectedCar.cameraHeight)
                    .ignoresSafeArea()
            }
            if let k = model.intrinsics ?? model.camera.cameraInfo.map(Self.fallbackIntrinsics) {
                detectionLayer(k)
            }
        } else {
            unavailableView
        }
    }

    /// AR overlay v2: ego path and tracked road users as 3D boxes at their estimated distance.
    /// Hidden when results stop arriving for 1.5 s, so nothing stale is shown as if it were current.
    private func detectionLayer(_ k: CameraIntrinsics) -> some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            if model.perception.enabled, isFresh, let scene = model.drive.scene {
                WorldOverlay(scene: scene, intrinsics: k, fill: true)
                    .ignoresSafeArea()
                    .opacity(HostClock.now() - model.drive.lastTime > 0.5 ? 0.4 : 1)
            }
        }
    }

    private var liveScene: RoadScene? { model.perception.enabled && isFresh ? model.drive.scene : nil }

    /// Picture-in-picture: the 3D scene over the camera, or the camera over the 3D scene. Tap to swap.
    private var miniPanel: some View {
        Group {
            if main3D {
                CameraPreview(session: model.camera.session)
            } else {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    RoadSceneView(scene: liveScene, profile: app.selectedCar, compact: true)
                }
            }
        }
        .frame(width: 280, height: 158)
        .background(theme.background)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(theme.hairline))
        .overlay(alignment: .topLeading) {
            Text(main3D ? "Camera" : "3D")
                .font(DriveFont.label(11)).foregroundStyle(theme.textSecondary)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.black.opacity(0.4), in: Capsule())
                .padding(8)
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.snappy) { main3D.toggle() } }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(main3D ? "Show camera full screen" : "Show 3D view full screen")
    }

    /// Heading-up 3D map with the drive's trail.
    private var mapPanel: some View {
        DriveMapView(position: model.location.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) },
                     heading: model.location.flatMap { $0.course >= 0 && $0.speed > 2 ? $0.course : nil },
                     trail: model.trail, distance: 450)
            .frame(width: 280, height: 158)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(theme.hairline))
            .transition(.scale(scale: 0.9, anchor: .topTrailing).combined(with: .opacity))
    }

    private var isFresh: Bool { HostClock.now() - model.drive.lastTime < 1.5 }

    /// The current alert, if any, while results are fresh.
    private var currentAlert: AlertPresentation? {
        guard model.perception.enabled, isFresh else { return nil }
        return model.drive.alert
    }

    /// Glow along the screen edge on the hazard's side (Warning and above).
    @ViewBuilder private var alertGlow: some View {
        if let a = currentAlert, a.severity >= .warning {
            EdgeGlow(side: a.side.edge, severity: a.severity)
                .ignoresSafeArea()
                .transition(.opacity)
                .allowsHitTesting(false)
        }
    }

    private var unavailableView: some View {
        ZStack {
            DriveBackdrop()
            VStack(spacing: 14) {
                Image(systemName: "video.slash")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(theme.textSecondary)
                Text(statusText)
                    .font(DriveFont.body(16))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(theme.textSecondary)
                    .frame(maxWidth: 420)
                if case .unavailable = model.phase {
                    Text("GPS, compass and motion still run so the HUD can be checked.")
                        .font(DriveFont.label(12))
                        .foregroundStyle(theme.textSecondary.opacity(0.7))
                }
            }
        }
    }

    private var statusText: String {
        switch model.phase {
        case .preparing, .idle: "Starting camera…"
        case .unavailable(let why), .failed(let why): why
        default: ""
        }
    }

    // MARK: - Bars

    private var topBar: some View {
        HStack(alignment: .top, spacing: 12) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.glass)
            .disabled(model.isRecording)
            .opacity(model.isRecording ? 0.4 : 1)
            .accessibilityLabel("Back")

            VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 18) {
                SpeedReadout(metersPerSecond: model.location?.speed, limitKmh: model.drive.road.speedLimit, size: 40)
                SpeedLimitBadge(limit: model.drive.road.speedLimit, speeding: liveScene?.speeding,
                                assumed: model.drive.road.limitAssumed, size: 44)
                Divider().frame(height: 34).overlay(theme.hairline)
                HeadingReadout(degrees: model.headingDegrees ?? model.location.flatMap { $0.course >= 0 ? $0.course : nil })
                Divider().frame(height: 34).overlay(theme.hairline)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(app.selectedCar.name)
                        TimelineView(.everyMinute) { ctx in
                            Text(ctx.date, format: .dateTime.hour().minute())
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .font(DriveFont.label(12)).monospacedDigit().foregroundStyle(theme.textPrimary)
                    Text(model.hasMotion
                         ? "Pitch \(DriveFormat.degrees(model.pitch)) · Roll \(DriveFormat.degrees(model.roll))"
                         : "No motion data")
                        .font(DriveFont.label(11)).monospacedDigit().foregroundStyle(theme.textSecondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .drivePanel(cornerRadius: 24)
                RoadStrip(scene: liveScene)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 10) {
                if let start = model.recordingStart {
                    TimelineView(.periodic(from: start, by: 1)) { ctx in
                        RecordingBadge(elapsed: ctx.date.timeIntervalSince(start))
                    }
                }
                if model.cameraAvailable { miniPanel }
                if showMap, model.location != nil { mapPanel }
            }
        }
    }

    private var bottomBar: some View {
        HStack(alignment: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    StatusChip(gpsText, systemImage: "location.fill", severity: gpsSeverity)
                    StatusChip(model.thermal.rawValue.capitalized, systemImage: "thermometer.medium",
                               severity: thermalSeverity)
                }
                HStack(spacing: 8) {
                    StatusChip(DriveFormat.bytes(model.freeBytes), systemImage: "internaldrive",
                               severity: model.freeBytes >= 0 && model.freeBytes < 5_000_000_000 ? .warning : .neutral)
                    StatusChip(String(format: "%.0f fps", model.fps), systemImage: "camera.aperture",
                               severity: model.cameraAvailable && model.fps < 25 ? .caution : .neutral)
                    StatusChip(detectText, systemImage: "viewfinder", severity: detectSeverity)
                    if model.framesDropped > 0 {
                        StatusChip("\(model.framesDropped) dropped", systemImage: "exclamationmark.triangle",
                                   severity: .caution)
                    }
                }
            }
            .padding(10)
            .drivePanel(cornerRadius: 22)

            Spacer(minLength: 16)
            if let a = currentAlert {
                AlertPill(a)
                    .id(a.id)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
            Spacer(minLength: 16)

            VStack(spacing: 10) {
                Button {
                    withAnimation(.snappy) { showMap.toggle() }
                } label: {
                    Image(systemName: showMap ? "map.fill" : "map")
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.glass)
                .accessibilityLabel(showMap ? "Hide map" : "Show map")

                if model.cameraAvailable {
                    Button {
                        withAnimation(.snappy) { showGuides.toggle() }
                    } label: {
                        Image(systemName: showGuides ? "ruler.fill" : "ruler")
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel(showGuides ? "Hide guides" : "Show guides")

                    if model.perception.isReady {
                        Button {
                            muted.toggle()
                            model.drive.sounder.muted = muted
                        } label: {
                            Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.glass)
                        .accessibilityLabel(muted ? "Turn alert sounds on" : "Mute alert sounds")

                        Button {
                            withAnimation(.snappy) { model.setDetection(enabled: !model.perception.enabled) }
                        } label: {
                            Image(systemName: model.perception.enabled ? "eye.fill" : "eye.slash")
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.glass)
                        .accessibilityLabel(model.perception.enabled ? "Turn detection off" : "Turn detection on")
                    }
                }
                RecordButton(isRecording: model.isRecording) {
                    Task { await model.toggleRecording(root: app.sessionsRoot, car: app.selectedCar) }
                }
                .disabled(!(model.phase == .ready || model.phase == .recording))
                .opacity(model.phase == .ready || model.phase == .recording ? 1 : 0.35)
            }
        }
    }

    // MARK: - Status helpers

    private var gpsText: String {
        guard let loc = model.location, loc.hAcc >= 0 else { return "No GPS" }
        return "GPS ±\(Int(loc.hAcc.rounded())) m"
    }

    private var gpsSeverity: Severity {
        guard let loc = model.location, loc.hAcc >= 0 else { return .caution }
        return loc.hAcc <= 10 ? .ok : .caution
    }

    private var detectText: String {
        let p = model.perception
        switch p.status {
        case .loading: return "Loading model"
        case .noModel: return "No detector"
        case .failed: return "Detector failed"
        case .ready:
            guard p.enabled else { return "Detection off" }
            guard p.perf.detectFps > 0 else { return "Detect –" }
            return String(format: "%.0f fps · %.0f ms", p.perf.detectFps, p.perf.latencyMsP50)
        }
    }

    /// M1 targets: at least 20 analysed frames a second and under 150 ms from capture to result.
    private var detectSeverity: Severity {
        let p = model.perception
        switch p.status {
        case .loading: return .neutral
        case .noModel: return .caution
        case .failed: return .critical
        case .ready:
            guard p.enabled, model.cameraAvailable, p.perf.detectFps > 0 else { return .neutral }
            if p.perf.latencyMsP95 > 250 || p.perf.detectFps < 10 { return .warning }
            if p.perf.latencyMsP50 > 150 || p.perf.detectFps < 20 { return .caution }
            return .ok
        }
    }

    private var thermalSeverity: Severity {
        switch model.thermal {
        case .nominal: .ok
        case .fair: .caution
        case .serious: .warning
        case .critical: .critical
        }
    }

    /// Until intrinsics arrive with the first frame, estimate them from the field of view.
    static func fallbackIntrinsics(_ info: CameraInfo) -> CameraIntrinsics {
        CameraIntrinsics.fromHorizontalFOV(degrees: info.fieldOfView ?? 70, width: info.width, height: info.height)
    }
}
