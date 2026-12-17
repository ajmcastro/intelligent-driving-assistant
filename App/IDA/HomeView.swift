import DriveCore
import DriveUI
import Scene3D
import SwiftUI

/// Start screen: the selected car in 3D, and the main actions.
struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.driveTheme) private var theme
    @State private var showRecorder = false
    @State private var showDisplay = false
    /// The recorder was opened by the "Start drive" shortcut: automatic start on.
    @State private var recorderAuto = false
    /// iPad: open the drive display at launch, so the iPad needs no touch either.
    @AppStorage("autoDisplay") private var autoDisplay = false
    private var router: LaunchRouter { LaunchRouter.shared }
    private var link: PhoneLink { PhoneLink.shared }
    @State private var path = NavigationPath()
    /// `-soak <minutes>`: replay the real drives in a loop (M6 long-run test).
    @State private var soak: SoakRunner?

    enum Route: Hashable {
        case sessions, calibration, device
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                DriveBackdrop()
                GeometryReader { geo in
                    if geo.size.height > geo.size.width {
                        // Portrait (iPad): car on top, actions below.
                        VStack(spacing: 0) {
                            hero
                                .frame(height: geo.size.height * 0.5)
                            controls
                                .frame(maxWidth: 560)
                                .padding(.horizontal, DriveMetrics.gutter)
                                .padding(.bottom, DriveMetrics.gutter)
                                .frame(maxWidth: .infinity)
                        }
                    } else {
                        HStack(spacing: 0) {
                            hero
                                .frame(width: geo.size.width * 0.56)
                            controls
                                .frame(maxWidth: .infinity)
                                .padding(.trailing, DriveMetrics.gutter)
                        }
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .sessions: SessionsView()
                case .calibration: CalibrationView()
                case .device: DeviceReportView()
                }
            }
        }
        .fullScreenCover(isPresented: $showRecorder, onDismiss: { recorderAuto = false }) {
            RecorderView(autoArmed: recorderAuto ? true : nil)
        }
        .onAppear {
            if UIDevice.current.userInterfaceIdiom == .pad, autoDisplay { showDisplay = true }
            openDriveIfAsked()
        }
        .onChange(of: router.openDrive) { openDriveIfAsked() }
        .fullScreenCover(item: $soak) { SoakView(runner: $0) }
        .task {
            if let minutes = SoakRunner.minutes, soak == nil {
                app.refreshSessions()
                soak = SoakRunner(sessions: app.sessions, minutes: minutes)
            }
        }
        .fullScreenCover(isPresented: $showDisplay) {
            DisplayView()
        }
        .alert("Something went wrong", isPresented: .init(
            get: { app.lastError != nil }, set: { if !$0 { app.lastError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.lastError ?? "")
        }
    }

    /// The "Start drive" shortcut ran: the drive screen for this device.
    private func openDriveIfAsked() {
        guard router.openDrive else { return }
        router.openDrive = false
        if UIDevice.current.userInterfaceIdiom == .pad {
            showDisplay = true
        } else if !showRecorder {
            recorderAuto = true
            showRecorder = true
        }
    }

    /// "v0.1.0 (1) · d395853 · built 14 Dec 2026, 15:40": which build is installed.
    static var buildLine: String {
        let info = Bundle.main.infoDictionary
        var parts = ["v\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"]
        if let commit = DeviceInfo.buildCommit { parts.append(commit) }
        if let date = DeviceInfo.buildDate {
            parts.append("built " + date.formatted(date: .abbreviated, time: .shortened))
        }
        return parts.joined(separator: " · ")
    }

    private var hero: some View {
        ZStack(alignment: .topLeading) {
            // SwiftUI keeps this screen alive under a full-screen cover or a pushed page, and
            // RealityKit would go on drawing the hidden car: heat for nothing during a drive.
            if showRecorder || showDisplay || !path.isEmpty {
                Color.clear
            } else {
                CarSceneView(profile: app.selectedCar, viewpoint: .hero, showPhone: false, autoRotate: true)
                    .ignoresSafeArea()
                    .id(app.selectedCar.id)
                    .transition(.opacity)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("IDA")
                    .font(DriveFont.title(40))
                    .foregroundStyle(theme.textPrimary)
                Text("Intelligent Driving Assistant")
                    .font(DriveFont.label(14))
                    .foregroundStyle(theme.textSecondary)
                Text(Self.buildLine)
                    .font(DriveFont.label(11))
                    .foregroundStyle(theme.textSecondary.opacity(0.7))
                    .padding(.top, 2)
            }
            .padding(.leading, 28)
            .padding(.top, 20)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 16) {
            Spacer(minLength: 0)
            carPicker
            calibrationStatus

            if UIDevice.current.userInterfaceIdiom == .pad {
                Button {
                    showDisplay = true
                } label: {
                    Label("Show the iPhone's drive", systemImage: "ipad.landscape")
                        .font(DriveFont.value(19))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.glassProminent)
                .tint(theme.accent)
                Toggle("Open it when IDA starts", isOn: $autoDisplay)
                    .font(DriveFont.label(13))
                    .foregroundStyle(theme.textSecondary)
                    .tint(theme.accent)
            }

            Button {
                showRecorder = true
            } label: {
                Label("Record a drive", systemImage: "record.circle")
                    .font(DriveFont.value(19))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.glassProminent)
            .tint(theme.recording)

            HStack(spacing: 12) {
                tile("Sessions", value: "\(app.sessions.count)", icon: "film.stack", route: .sessions)
                tile("Calibrate", value: app.selectedCar.isCalibrated ? "Done" : "To do", icon: "level",
                     route: .calibration)
                tile("Device", value: "Report", icon: "iphone.gen3", route: .device)
            }
            Spacer(minLength: 0)
        }
    }

    private var carPicker: some View {
        Menu {
            ForEach(app.profiles) { car in
                Button {
                    withAnimation(.smooth) { app.selectedCarId = car.id }
                } label: {
                    if car.id == app.selectedCarId { Label(car.name, systemImage: "checkmark") } else { Text(car.name) }
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "car.side.fill").font(.system(size: 20))
                    .foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Car").font(DriveFont.label(11)).foregroundStyle(theme.textSecondary)
                    Text(app.selectedCar.name).font(DriveFont.value(18)).foregroundStyle(theme.textPrimary)
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down").foregroundStyle(theme.textSecondary)
            }
            .padding(14)
            .drivePanel(cornerRadius: 20, interactive: true)
        }
        .buttonStyle(.plain)
    }

    private var calibrationStatus: some View {
        let car = app.selectedCar
        return HStack(spacing: 8) {
            StatusChip(String(format: "Camera %.2f m", car.cameraHeight), systemImage: "arrow.up.and.down")
            if !link.displays.isEmpty {
                StatusChip(link.displays.map(\.device).joined(separator: ", "), systemImage: "ipad.landscape", severity: .ok)
            }
            if car.isCalibrated {
                StatusChip("Pitch \(DriveFormat.degrees(car.pitch))", systemImage: "checkmark.seal.fill", severity: .ok)
            } else {
                StatusChip("Not calibrated", systemImage: "exclamationmark.circle", severity: .caution)
            }
        }
    }

    private func tile(_ title: String, value: String, icon: String, route: Route) -> some View {
        Button {
            path.append(route)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon).font(.system(size: 20, weight: .semibold)).foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(DriveFont.label(12)).foregroundStyle(theme.textSecondary)
                    Text(value).font(DriveFont.value(17)).foregroundStyle(theme.textPrimary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .drivePanel(cornerRadius: 20, interactive: true)
        }
        .buttonStyle(.plain)
    }
}
