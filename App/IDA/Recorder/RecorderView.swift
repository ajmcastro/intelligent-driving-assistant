import DriveCore
import DriveUI
import Perception
import SwiftUI

/// Full-screen recorder for the windshield mount.
struct RecorderView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model = RecorderModel()
    @State private var showGuides = true

    /// Day or night, from the camera's exposure; passed down so every HUD component follows it.
    private var theme: DriveTheme { model.isDay ? .day : .night }

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()
            cameraLayer
            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomBar
            }
            .padding(DriveMetrics.gutter)
        }
        .environment(\.driveTheme, theme)
        .animation(.easeInOut(duration: 0.8), value: model.isDay)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .task { await model.prepare() }
        .onDisappear {
            let model = self.model
            Task { await model.shutdown(); app.refreshSessions() }
        }
    }

    // MARK: - Layers

    @ViewBuilder private var cameraLayer: some View {
        if model.cameraAvailable {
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

    /// AR overlay of the latest detections. Results older than 0.5 s are drawn faintly and after
    /// 1.5 s hidden, so nothing stale is shown as if it were current.
    private func detectionLayer(_ k: CameraIntrinsics) -> some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let perception = model.perception
            let age = HostClock.now() - perception.latestArrival
            if perception.enabled, age < 1.5 {
                DetectionOverlay(frame: perception.latest, intrinsics: k, cameraHeight: app.selectedCar.cameraHeight,
                                 pitch: model.pitch, fill: true, dimmed: age > 0.5)
                    .ignoresSafeArea()
            }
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

            HStack(spacing: 18) {
                SpeedReadout(metersPerSecond: model.location?.speed, size: 40)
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

            Spacer()

            if let start = model.recordingStart {
                TimelineView(.periodic(from: start, by: 1)) { ctx in
                    RecordingBadge(elapsed: ctx.date.timeIntervalSince(start))
                }
            }
        }
    }

    private var bottomBar: some View {
        HStack(alignment: .bottom) {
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

            Spacer()

            VStack(spacing: 10) {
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
                            withAnimation(.snappy) { model.perception.enabled.toggle() }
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
