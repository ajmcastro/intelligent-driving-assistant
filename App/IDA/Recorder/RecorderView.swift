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
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = RecorderModel()
    @State private var showGuides = true
    @State private var muted = false
    /// The 3D road scene fills the screen and the camera goes to the small panel.
    @State private var main3D = false
    /// What the small panel shows on a phone (an iPad has room for both).
    @State private var panel = SmallPanel.scene
    @State private var confirmLeave = false
    /// Automatic start and stop, kept between launches. `autoArmed` (from the "Start IDA drive"
    /// shortcut) turns it on for this visit whatever the setting.
    @AppStorage("autoRecord") private var autoStored = false
    var autoArmed: Bool? = nil
    @State private var autoOn = false
    /// The drive just recorded, shown as a trip summary once it is saved.
    @State private var finished: SessionSummary?

    enum SmallPanel: String, CaseIterable {
        case scene = "3D view", map = "Map", none = "No panel"
    }

    /// Day or night, from the camera's exposure; passed down so every HUD component follows it.
    private var theme: DriveTheme { model.isDay ? .day : .night }

    var body: some View {
        ZStack {
            alertGlow
            hud
        }
        // The camera and 3D views sit behind the HUD and find the small panel's place from it.
        .backgroundPreferenceValue(PanelSlot.self) { slot in videoLayers(slot: slot) }
        .background(theme.background.ignoresSafeArea())
        .environment(\.driveTheme, theme)
        .animation(.easeInOut(duration: 0.8), value: model.isDay)
        .animation(.snappy(duration: 0.25), value: currentAlert)
        .animation(.snappy, value: model.isRecording)
        .onChange(of: model.isRecording) { _, recording in
            showGuides = !recording  // the guides are for aiming the phone; keep the road clear after that
            if !recording { rememberMount() }
            if recording { finished = nil }  // auto start while the last trip's summary is up
        }
        .onChange(of: model.lastSession) { _, url in
            guard let url, scenePhase == .active else { return }
            app.autoCleanUpIfOn()
            app.refreshSessions()
            finished = app.sessionSummary(at: url)
        }
        .fullScreenCover(item: $finished) { session in
            NavigationStack {
                TripSummaryView(session: session) { finished = nil }
            }
        }
        .alert("Stop recording?", isPresented: $confirmLeave) {
            Button("Stop, save and leave") { dismiss() }  // onDisappear finishes the recording
            Button("Keep recording", role: .cancel) {}
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .task {
            await model.prepare(car: app.selectedCar)
            autoOn = autoArmed ?? autoStored
            model.setAuto(autoOn, root: app.sessionsRoot, car: app.selectedCar)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { Task { await model.saveBeforeBackground() } }
        }
        .onDisappear {
            rememberMount()
            let model = self.model
            Task { await model.shutdown(); app.refreshSessions() }
        }
    }

    /// Keeps the phone's measured sideways angle with the car, so the next drive starts with it
    /// (measuring it needs straight roads with lane lines: 23 minutes into the 12 Dec drive).
    private func rememberMount() {
        guard let m = model.drive.measuredMount else { return }
        var car = app.selectedCar
        guard car.mountHeading != m.heading || car.mountOffset != m.offset else { return }
        car.mountHeading = m.heading
        car.mountOffset = m.offset
        app.save(car)
    }

    // MARK: - Layers

    /// The camera picture and the 3D scene, one of them full screen and the other in the small panel.
    ///
    /// Each is created once and only moved and resized when the user swaps them. Rebuilding the camera
    /// preview attaches a new preview layer to the running capture session, which makes the session
    /// reconfigure: on the phone that stopped the camera and the main thread for about 10 s per swap
    /// (four 9 s gaps in the video of the 12 Dec drive).
    ///
    /// SwiftUI note: a view keeps its identity (and its UIKit/RealityKit object) as long as it stays
    /// at the same place in the view tree; changing only its frame, position or z-order keeps it.
    private func videoLayers(slot: Anchor<CGRect>?) -> some View {
        GeometryReader { geo in
            let full = CGRect(origin: .zero, size: geo.size)
            let small = slot.map { geo[$0] }
            ZStack(alignment: .topLeading) {
                if model.cameraAvailable {
                    CameraPreview(session: model.camera.session)
                        .placed(in: show3D ? small ?? .zero : full, small: show3D)
                        .opacity(show3D && small == nil ? 0 : 1)
                        .zIndex(show3D ? 1 : 0)
                    if !show3D, let k = model.intrinsics ?? model.camera.cameraInfo.map(Self.fallbackIntrinsics) {
                        Group {
                            if showGuides {
                                HorizonOverlay(pitch: model.pitch, roll: model.roll, intrinsics: k, fill: true,
                                               showDistanceMarks: true, cameraHeight: app.selectedCar.cameraHeight)
                            }
                            detectionLayer(k)
                        }
                        .frame(width: full.width, height: full.height)
                    }
                    if show3D || (small != nil && !model.savesPower) {
                        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                            RoadSceneView(scene: liveScene, profile: app.selectedCar, compact: !show3D,
                                          quality: .forThermal(model.thermal))
                                .background(theme.background)
                        }
                        .placed(in: show3D ? full : small ?? .zero, small: !show3D)
                        .zIndex(show3D ? 0 : 1)
                    }
                } else {
                    unavailableView.frame(width: full.width, height: full.height)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    /// AR overlay v2: ego path and tracked road users as 3D boxes at their estimated distance.
    /// Hidden when results stop arriving for 1.5 s, so nothing stale is shown as if it were current.
    private func detectionLayer(_ k: CameraIntrinsics) -> some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            if model.perception.enabled, isFresh, let scene = model.drive.scene {
                WorldOverlay(scene: scene, intrinsics: k, fill: true)
                    .opacity(HostClock.now() - model.drive.lastTime > 0.5 ? 0.4 : 1)
            }
        }
    }

    private var show3D: Bool { main3D && !model.savesPower }

    private var liveScene: RoadScene? {
        #if targetEnvironment(simulator)
        // No camera in the Simulator: a sample scene to check the 3D view (car ahead braking).
        if RecorderModel.fakeCamera, model.isRecording {
            return RoadScene(objects: [
                RoadScene.Object(id: 1, cls: .car, distance: 14, lateral: 0.1, halfWidth: 0.9, rangeRate: -2,
                                 inPath: true, isLead: true, braking: true),
                RoadScene.Object(id: 2, cls: .car, distance: 22, lateral: -3.4, halfWidth: 0.9, signal: .right),
                RoadScene.Object(id: 3, cls: .bus, distance: 35, lateral: 3.5, halfWidth: 1.25, braking: true),
            ], egoSpeed: 12, cameraHeight: app.selectedCar.cameraHeight, pitch: app.selectedCar.pitch)
        }
        #endif
        return model.perception.enabled && isFresh ? model.drive.scene : nil
    }

    /// Picture-in-picture: the 3D scene over the camera, or the camera over the 3D scene. Tap to swap.
    /// This is only the panel's frame, label and tap area; `videoLayers` draws the picture in it.
    private var miniPanel: some View {
        Color.clear
        .frame(width: panelSize.width, height: panelSize.height)
        .anchorPreference(key: PanelSlot.self, value: .bounds) { $0 }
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

    /// In the small panel's place while the phone is hot, so it is clear where the 3D view went.
    private var pausedPanel: some View {
        VStack(spacing: 8) {
            Image(systemName: "thermometer.high")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(theme.caution)
            Text("3D and map paused")
                .font(DriveFont.value(15)).foregroundStyle(theme.textPrimary)
            Text("Phone is hot. Back when it cools down.")
                .font(DriveFont.label(11)).foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 12)
        .frame(width: panelSize.width, height: panelSize.height)
        .drivePanel(cornerRadius: 20)
        .accessibilityElement(children: .combine)
    }

    /// Heading-up 3D map with the drive's trail.
    private var mapPanel: some View {
        DriveMapView(position: model.location.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) },
                     heading: model.location.flatMap { $0.course >= 0 && $0.speed > 2 ? $0.course : nil },
                     trail: model.trail, distance: 450)
            .frame(width: panelSize.width, height: panelSize.height)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(theme.hairline))
            .transition(.scale(scale: 0.9, anchor: .topTrailing).combined(with: .opacity))
    }

    private var isFresh: Bool { HostClock.now() - model.drive.lastTime < 1.5 }

    /// The current alert, if any, while results are fresh.
    private var currentAlert: AlertPresentation? {
        #if targetEnvironment(simulator)
        if RecorderModel.fakeCamera, model.isRecording {
            // Cycles through the four levels every 2 s, to check how each one reads.
            let samples = [
                AlertPresentation(id: 1, title: "Passadeira", detail: "40 m", severity: .info,
                                  systemImage: "figure.walk", side: .centre),
                AlertPresentation(id: 2, title: "Distância curta", detail: "14 m", severity: .caution,
                                  systemImage: "arrow.down.and.line.horizontal.and.arrow.up", side: .centre),
                AlertPresentation(id: 3, title: "Criança a atravessar", detail: "18 m", severity: .warning,
                                  systemImage: "figure.and.child.holdinghands", side: .right),
                AlertPresentation(id: 4, title: "Trave!", detail: "9 m", severity: .critical,
                                  systemImage: "exclamationmark.octagon.fill", side: .centre),
            ]
            let elapsed = model.recordingStart.map { Date().timeIntervalSince($0) } ?? 0
            return samples[Int(elapsed / 2) % samples.count]
        }
        #endif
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

    // MARK: - HUD

    private let panelSize = CGSize(width: 240, height: 135)

    /// The HUD is built from independent layers pinned to the screen's edges, so no panel can push
    /// another one (or the controls) off the screen. A phone in landscape is only ~440 pt high.
    ///
    /// SwiftUI note: in a `ZStack`, each child gets the whole area and is placed by its own frame
    /// alignment; in one `VStack`, children share the height and overflow when they don't fit.
    private var hud: some View {
        GeometryReader { geo in
            let roomy = geo.size.height > 600  // iPad
            HStack(spacing: DriveMetrics.spacing) {
                ZStack {
                    topLeft.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    sidePanels(both: roomy).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    status.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    alertPill.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
                controls(choosePanel: !roomy)
            }
            .padding(.vertical, DriveMetrics.spacing)
            .padding(.horizontal, 4)
        }
    }

    private var topLeft: some View {
        HStack(alignment: .top, spacing: DriveMetrics.spacing) {
            roundButton("chevron.left", label: "Back") {
                if model.isRecording { confirmLeave = true } else { dismiss() }
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    SpeedReadout(metersPerSecond: model.location?.speed, limitKmh: model.drive.road.speedLimit, size: 40)
                    SpeedLimitBadge(limit: model.drive.road.speedLimit, speeding: liveScene?.speeding,
                                    assumed: model.drive.road.limitAssumed, size: 44)
                    Divider().frame(height: 34).overlay(theme.hairline)
                    HeadingReadout(degrees: model.headingDegrees
                                   ?? model.location.flatMap { $0.course >= 0 ? $0.course : nil })
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .drivePanel(cornerRadius: 24)
                RoadStrip(scene: liveScene)
            }
            .fixedSize()
        }
    }

    @ViewBuilder private func sidePanels(both: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 10) {
            if model.savesPower {
                if both || panel != .none { pausedPanel }
            } else if both {
                if model.cameraAvailable { miniPanel }
                if model.location != nil { mapPanel }
            } else if panel == .map {
                Group {
                    if model.location != nil {
                        mapPanel
                    } else {
                        Text("Waiting for GPS").font(DriveFont.label(13)).foregroundStyle(theme.textSecondary)
                            .frame(width: panelSize.width, height: panelSize.height)
                            .drivePanel()
                    }
                }
                .overlay(alignment: .bottomTrailing) { panelSwitch("cube", to: .scene) }
            } else if panel == .scene, model.cameraAvailable {
                miniPanel.overlay(alignment: .bottomTrailing) { panelSwitch("map", to: .map) }
            }
        }
    }

    /// Small button in the panel's corner that flips it between the 3D view and the map.
    private func panelSwitch(_ symbol: String, to other: SmallPanel) -> some View {
        Button {
            withAnimation(.snappy) { panel = other }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.black.opacity(0.55), in: Circle())
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(other == .map ? "Show map" : "Show 3D view")
    }

    /// Bottom left. Before recording: everything needed to check the setup. While recording: the
    /// elapsed time and only what needs attention.
    private var status: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let start = model.recordingStart {
                HStack(spacing: 8) {
                    TimelineView(.periodic(from: start, by: 1)) { ctx in
                        RecordingBadge(elapsed: ctx.date.timeIntervalSince(start))
                    }
                    chips(checks.filter { $0.severity >= .caution })
                    if let a = autoCheck, a.severity >= .caution { chips([a]) }
                }
            } else {
                if case .failed(let why) = model.phase, model.cameraAvailable {
                    StatusChip(why, systemImage: "exclamationmark.triangle", severity: .critical)
                }
                VStack(alignment: .leading, spacing: 8) {
                    if let a = autoCheck { chips([a]) }
                    HStack(spacing: 8) { chips(Array(checks.prefix(3))) }
                    HStack(spacing: 8) { chips(Array(checks.dropFirst(3))) }
                }
                .padding(10)
                .drivePanel(cornerRadius: 22)
            }
        }
        .fixedSize()
    }

    private struct Check: Identifiable {
        var text: String
        var symbol: String
        var severity: Severity
        var id: String { symbol }
    }

    /// Automatic start's state, first in the list while it's on.
    private var autoCheck: Check? {
        guard let s = model.autoStatus else { return nil }
        let symbol = "autostartstop"
        switch s {
        case .needsMount: return Check(text: "Auto · put the phone on the mount", symbol: symbol, severity: .caution)
        case .needsCharger: return Check(text: "Auto · plug in the charger", symbol: symbol, severity: .caution)
        case .waitingToMove: return Check(text: "Auto · starts when you drive off", symbol: symbol, severity: .ok)
        case .pausedByDriver: return Check(text: "Auto · paused until the car stops", symbol: symbol, severity: .info)
        case .recording: return Check(text: "Auto", symbol: symbol, severity: .ok)
        case .stoppingIn(let s):
            return Check(text: "Auto · stops in \(s / 60):\(String(format: "%02d", s % 60)) if parked", symbol: symbol,
                         severity: .caution)
        }
    }

    private var checks: [Check] {
        var list = [
            Check(text: gpsText, symbol: "location.fill", severity: gpsSeverity),
            Check(text: model.thermal.rawValue.capitalized, symbol: "thermometer.medium", severity: thermalSeverity),
            Check(text: model.hasMotion ? "Tilt \(DriveFormat.degrees(model.pitch)) · Roll \(DriveFormat.degrees(model.roll))"
                  : "No motion", symbol: "level", severity: model.hasMotion ? .neutral : .caution),
            Check(text: DriveFormat.bytes(model.freeBytes), symbol: "internaldrive",
                  severity: model.freeBytes >= 0 && model.freeBytes < 5_000_000_000 ? .warning : .neutral),
            Check(text: String(format: "%.0f fps", model.fps), symbol: "camera.aperture",
                  severity: model.cameraAvailable && model.fps < 25 ? .caution : .neutral),
            Check(text: detectText, symbol: "viewfinder", severity: detectSeverity),
        ]
        if model.volume < 0.3 {
            list.append(Check(text: "Volume \(Int((model.volume * 100).rounded())) %", symbol: "speaker.wave.1",
                              severity: model.volume < 0.1 ? .warning : .caution))
        }
        if model.framesDropped > 0 {
            list.append(Check(text: "\(model.framesDropped) dropped", symbol: "exclamationmark.triangle", severity: .caution))
        }
        return list
    }

    private func chips(_ list: [Check]) -> some View {
        ForEach(list) { StatusChip($0.text, systemImage: $0.symbol, severity: $0.severity) }
    }

    /// Above the status row, so the two never overlap.
    @ViewBuilder private var alertPill: some View {
        if let a = currentAlert {
            AlertPill(a)
                .id(a.id)
                .transition(.scale(scale: 0.85).combined(with: .opacity))
                .padding(.bottom, model.isRecording ? 48 : 100)
                .allowsHitTesting(false)
        }
    }

    // MARK: - Controls

    /// Right edge, always fully on screen: record in the middle, sound and options below it.
    private func controls(choosePanel: Bool) -> some View {
        let canRecord = model.phase == .ready || model.phase == .recording
        return RecordButton(isRecording: model.isRecording, size: 76) {
            Task { await model.toggleRecording(root: app.sessionsRoot, car: app.selectedCar) }
        }
        .disabled(!canRecord)
        .opacity(canRecord ? 1 : 0.35)
        .frame(maxHeight: .infinity)
        .overlay(alignment: .top) {
            VStack(spacing: 12) {
                roundButton(muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                            label: muted ? "Turn alert sounds on" : "Mute alert sounds (Critical alerts still sound)") {
                    muted.toggle()
                    model.drive.sounder.muted = muted
                }
                Button {
                    autoOn.toggle()
                    autoStored = autoOn
                    model.setAuto(autoOn, root: app.sessionsRoot, car: app.selectedCar)
                } label: {
                    RoundIcon(symbol: "autostartstop")
                        .overlay(alignment: .bottomTrailing) {
                            Circle().fill(autoOn ? theme.ok : theme.textSecondary.opacity(0.5))
                                .frame(width: 11, height: 11)
                                .overlay(Circle().stroke(.black.opacity(0.5), lineWidth: 1))
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(autoOn ? "Automatic start is on" : "Automatic start is off")
            }
        }
        .overlay(alignment: .bottom) {
            RecorderOptions(perception: model.perception, drive: model.drive, choosePanel: choosePanel,
                            panel: $panel, showGuides: $showGuides)
        }
        .frame(width: 84)
    }

    private func roundButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { RoundIcon(symbol: symbol) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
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

    /// Analysed frames close to the wanted rate (20 a second, fewer when hot or standing still) and under 150 ms from capture to result.
    private var detectSeverity: Severity {
        let p = model.perception
        switch p.status {
        case .loading: return .neutral
        case .noModel: return .caution
        case .failed: return .critical
        case .ready:
            guard p.enabled, model.cameraAvailable, p.perf.detectFps > 0 else { return .neutral }
            if p.perf.latencyMsP95 > 250 || p.perf.detectFps < 8 { return .warning }
            if p.perf.latencyMsP50 > 150 || p.perf.detectFps < 0.8 * min(p.rates.detect, 20) { return .caution }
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

/// 56 pt round glass button face: easy to hit at arm's length on the mount.
private struct RoundIcon: View {
    @Environment(\.driveTheme) private var theme
    var symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(theme.textPrimary)
            .frame(width: 56, height: 56)
            .drivePanel(cornerRadius: 28, interactive: true)
            .contentShape(Circle())
    }
}

/// The options menu is its own view so that it isn't rebuilt with the HUD (the tilt alone changes 10
/// times a second): an open menu that is rebuilt loses taps.
private struct RecorderOptions: View {
    var perception: PerceptionModel
    var drive: DriveModel
    var choosePanel: Bool
    @Binding var panel: RecorderView.SmallPanel
    @Binding var showGuides: Bool

    var body: some View {
        Menu {
            if choosePanel {
                Picker("Small panel", selection: $panel.animation(.snappy)) {
                    ForEach(RecorderView.SmallPanel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
            Toggle("Aiming guides", systemImage: "ruler", isOn: $showGuides.animation(.snappy))
            Toggle("Detection and alerts", systemImage: "eye", isOn: Binding(
                get: { perception.enabled },
                set: { on in
                    perception.enabled = on
                    if !on { drive.reset() }  // nothing stale when it comes back
                }))
        } label: {
            RoundIcon(symbol: "ellipsis")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Options")
    }
}

/// Where the small picture-in-picture panel is, reported by the HUD to `videoLayers`.
private struct PanelSlot: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

private extension View {
    /// Sized and placed at `rect` (in the parent's coordinates), with round corners when small.
    func placed(in rect: CGRect, small: Bool) -> some View {
        frame(width: rect.width, height: rect.height)
            .clipShape(RoundedRectangle(cornerRadius: small ? 20 : 0, style: .continuous))
            .position(x: rect.midX, y: rect.midY)
    }
}
