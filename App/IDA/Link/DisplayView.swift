import Capture
import CoreLocation
import DriveCore
import DriveUI
import Link
import Scene3D
import SwiftUI

/// The iPad's driving screen (docs/09-ui-ux.md §9.4): HUD on top, the 3D scene as the main view,
/// video and map at the side, and the alert rail at the bottom. Everything comes from the iPhone.
struct DisplayView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model = DisplayModel()
    /// The iPad's own heat: it draws the 3D scene, so it lightens it when warm (`SceneQuality`).
    @State private var ownThermal = DeviceStatus.thermal

    /// Same rule as the phone's recorder: day colours while the phone's camera sees daylight.
    private var isDay: Bool { model.state?.status.daylight == true }
    private var theme: DriveTheme { isDay ? .day : .night }

    /// No state for this long → the phone is parked or paused; the scene dims.
    static let staleAfter = 1.5

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let stale = model.lastStateAt.map { ctx.date.timeIntervalSince($0) > Self.staleAfter } ?? true
            GeometryReader { geo in
                let wide = geo.size.width > geo.size.height
                VStack(spacing: 12) {
                    hud(now: ctx.date)
                    if wide {
                        HStack(spacing: 12) {
                            scenePanel(stale: stale)
                            VStack(spacing: 12) {
                                videoPanel(now: ctx.date)
                                mapPanel
                            }
                            .frame(width: geo.size.width * 0.32)
                        }
                    } else {
                        scenePanel(stale: stale)
                        HStack(spacing: 12) {
                            videoPanel(now: ctx.date)
                            mapPanel
                        }
                        .frame(height: geo.size.height * 0.28)
                    }
                    alertRail(now: ctx.date)
                }
                .padding(12)
            }
        }
        .background(DriveBackdrop().ignoresSafeArea())
        .overlay {
            if let a = model.state?.alert, a.severity >= .warning {
                EdgeGlow(side: a.side.edge, severity: a.severity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        .environment(\.driveTheme, theme)
        .animation(.easeInOut(duration: 0.8), value: isDay)
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            ownThermal = DeviceStatus.thermal
        }
        .onAppear {
            model.start()
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            model.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }

    private var profile: CarProfile {
        let id = model.state?.status.carId
        return app.profiles.first { $0.id == id } ?? app.selectedCar
    }

    // MARK: - HUD

    private func hud(now: Date) -> some View {
        let status = model.state?.status
        let scene = model.state?.scene
        return HStack(spacing: 18) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark").font(.system(size: 17, weight: .semibold))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.glass)

            SpeedLimitBadge(limit: scene?.speedLimit, speeding: scene?.speeding,
                            assumed: scene?.speedLimitAssumed ?? false, size: 54)
            SpeedReadout(metersPerSecond: status?.speed, limitKmh: scene?.speedLimit, size: 50)
            HeadingReadout(degrees: status?.course)
            if let light = scene?.light {
                LightIndicator(light, distance: scene?.lightDistance, arrow: scene?.lightArrow)
            }
            if let signs = scene?.signs, !signs.isEmpty {
                SignDock(signs: signs, size: 38)
            }
            Spacer(minLength: 0)
            Text(now, format: .dateTime.hour().minute())
                .font(DriveFont.value(24))
                .monospacedDigit()
                .foregroundStyle(theme.textPrimary)
            phoneChips(status)
            linkChip
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .drivePanel(cornerRadius: 24)
    }

    @ViewBuilder
    private func phoneChips(_ status: LinkStatus?) -> some View {
        if let status {
            if status.recording {
                StatusChip("REC", systemImage: "record.circle", severity: .critical)
            }
            if let t = status.thermal, t >= .fair {
                StatusChip(t.rawValue.capitalized, systemImage: "thermometer.medium",
                           severity: t >= .serious ? .warning : .caution)
            }
            if let b = status.battery {
                StatusChip("\(Int((b * 100).rounded())) %",
                           systemImage: status.charging == true ? "battery.100.bolt" : "battery.50",
                           severity: b < 0.2 && status.charging != true ? .caution : .neutral)
            }
        }
    }

    private var linkChip: some View {
        switch model.connection {
        case .searching:
            StatusChip("Looking for iPhone", systemImage: "antenna.radiowaves.left.and.right", severity: .caution)
        case .connecting(let name):
            StatusChip("Connecting \(name)", systemImage: "antenna.radiowaves.left.and.right", severity: .caution)
        case .connected(let hello):
            if let d = model.delay {
                StatusChip("\(hello.device) · \(Int((d.median * 1000).rounded())) ms", systemImage: "iphone.gen3",
                           severity: d.median > 0.25 ? .warning : .ok)
            } else {
                StatusChip(hello.device, systemImage: "iphone.gen3", severity: .ok)
            }
        case .lost:
            StatusChip("iPhone lost · reconnecting", systemImage: "iphone.slash", severity: .warning)
        }
    }

    // MARK: - Panels

    private func scenePanel(stale: Bool) -> some View {
        ZStack {
            RoadSceneView(scene: model.state?.scene, profile: profile, quality: .forThermal(ownThermal))
                .id(profile.id)
                .opacity(stale ? 0.45 : 1)
            if stale {
                VStack(spacing: 8) {
                    Image(systemName: waitingIcon).font(.system(size: 34, weight: .semibold))
                    Text(waitingText).font(DriveFont.value(20))
                    if case .connected = model.connection {} else {
                        Text("Open IDA on the iPhone, on the same Wi-Fi or with Wi-Fi turned on.")
                            .font(DriveFont.body(14))
                            .foregroundStyle(theme.textSecondary)
                    }
                }
                .foregroundStyle(theme.textPrimary)
                .padding(20)
                .drivePanel(cornerRadius: 22)
            }
        }
        .clipShape(.rect(cornerRadius: 24))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var waitingIcon: String {
        if case .connected = model.connection { return "pause.circle" }
        return "antenna.radiowaves.left.and.right"
    }

    private var waitingText: String {
        switch model.connection {
        case .connected: "iPhone connected · not driving"
        case .lost: "Reconnecting to the iPhone…"
        default: "Looking for the iPhone…"
        }
    }

    /// The phone's camera with the AR overlay (§9.4 "AR video").
    private func videoPanel(now: Date) -> some View {
        let live = model.lastVideoAt.map { now.timeIntervalSince($0) < 1 } ?? false
        return ZStack {
            VideoLayerView(sink: model.video)
            if live, let scene = model.state?.scene, let k = model.state?.status.intrinsics {
                WorldOverlay(scene: scene, intrinsics: k, fill: false, maxObjects: 12)
                    .allowsHitTesting(false)
            }
            if !live {
                VStack(spacing: 6) {
                    Image(systemName: "video.slash").font(.system(size: 24))
                    Text("No video").font(DriveFont.label(13))
                }
                .foregroundStyle(theme.textSecondary)
            }
        }
        .overlay(alignment: .topLeading) {
            if live, let d = model.videoDelay {
                Text("\(Int((d * 1000).rounded())) ms")
                    .font(DriveFont.label(11))
                    .monospacedDigit()
                    .foregroundStyle(d > 0.25 ? theme.warning : theme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.45), in: .capsule)
                    .padding(10)
            }
        }
        .background(.black)
        .clipShape(.rect(cornerRadius: 22))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var mapPanel: some View {
        let s = model.state?.status
        return DriveMapView(position: s?.latitude.flatMap { lat in s?.longitude.map { CLLocationCoordinate2D(latitude: lat, longitude: $0) } },
                            heading: (s?.speed ?? 0) > 2 ? s?.course : nil,
                            trail: model.trail, distance: 450)
            .clipShape(.rect(cornerRadius: 22))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Alert rail

    private func alertRail(now: Date) -> some View {
        HStack(spacing: 14) {
            Group {
                if let a = model.state?.alert {
                    AlertPill(a)
                } else {
                    Label("Sem alertas", systemImage: "checkmark.shield")
                        .font(DriveFont.value(18))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.horizontal, 18)
                }
            }
            .frame(minWidth: 280, alignment: .leading)
            .animation(.snappy(duration: 0.1), value: model.state?.alert?.id)

            Rectangle().fill(theme.hairline).frame(width: 1, height: 34)

            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(model.recentAlerts.dropFirst(model.state?.alert == nil ? 0 : 1)) { r in
                        recentChip(r, now: now)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(height: 76)
        .drivePanel(cornerRadius: 24)
    }

    private func recentChip(_ r: DisplayModel.RecentAlert, now: Date) -> some View {
        let ago = max(0, Int(now.timeIntervalSince(r.at)))
        return HStack(spacing: 6) {
            Image(systemName: r.alert.systemImage).foregroundStyle(theme.color(r.alert.severity))
            Text(r.alert.title).font(DriveFont.label(13)).foregroundStyle(theme.textPrimary)
            Text(ago < 60 ? "\(ago) s" : "\(ago / 60) min").font(DriveFont.label(12)).monospacedDigit()
                .foregroundStyle(theme.textSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(theme.surface.opacity(0.6), in: .capsule)
        .opacity(ago > 120 ? 0.5 : 1)
    }
}
