import Capture
import DriveCore
import DriveUI
import Scene3D
import SwiftUI

/// Reads the phone's tilt from gravity, averaged over the last second for a steady value.
@Observable
@MainActor
final class LevelModel {
    private(set) var pitch: Double = 0
    private(set) var roll: Double = 0
    private(set) var hasData = false
    private let motion = MotionSource()
    private var buffer: [Vector3] = []

    func start() {
        motion.start(rate: 50) { [weak self] sample in
            let g = sample.gravity
            Task { @MainActor in self?.add(g) }
        }
    }

    func stop() { motion.stop() }

    private func add(_ g: Vector3) {
        buffer.append(g)
        if buffer.count > 50 { buffer.removeFirst(buffer.count - 50) }
        let n = Double(buffer.count)
        let mean = Vector3(buffer.map(\.x).reduce(0, +) / n, buffer.map(\.y).reduce(0, +) / n,
                           buffer.map(\.z).reduce(0, +) / n)
        pitch = Geometry.pitch(deviceGravity: mean)
        roll = Geometry.roll(deviceGravity: mean)
        hasData = true
    }
}

/// Mount calibration: camera height (measured), tilt and roll (from gravity, parked on flat ground).
struct CalibrationView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.driveTheme) private var theme
    @State private var level = LevelModel()
    @State private var heightCm: Double = 135
    @State private var saved = false

    private var car: CarProfile { app.selectedCar }
    private var isLevel: Bool { abs(level.roll) < 1.5 * .pi / 180 }
    private var previewProfile: CarProfile {
        var p = car
        p.cameraHeight = heightCm / 100
        return p
    }

    var body: some View {
        ZStack {
            DriveBackdrop()
            GeometryReader { geo in
                if geo.size.height > geo.size.width {
                    // Portrait (iPad): scene on top, steps below.
                    VStack(spacing: 0) {
                        scene.frame(height: geo.size.height * 0.42)
                        panel
                            .frame(maxWidth: 560)
                            .padding(DriveMetrics.gutter)
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    HStack(spacing: 0) {
                        scene.frame(maxWidth: .infinity)
                        panel
                            .frame(width: 340)
                            .padding(DriveMetrics.gutter)
                    }
                }
            }
        }
        .navigationTitle("Calibrate \(car.name)")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            heightCm = (car.cameraHeight * 100).rounded()
            level.start()
        }
        .onDisappear { level.stop() }
        .onChange(of: app.selectedCarId) { heightCm = (car.cameraHeight * 100).rounded() }
    }

    private var scene: some View {
        CarSceneView(profile: previewProfile, viewpoint: .side, pitch: level.hasData ? level.pitch : car.pitch,
                     showPhone: true)
            .ignoresSafeArea()
    }

    private var panel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                step(1, "Park on flat ground", "Mount the phone in landscape, top edge to the left, camera looking "
                     + "straight ahead through the windshield.")

                step(2, "Camera height", "Measure from the road to the camera lens with a tape.")
                HStack {
                    Text("\(Int(heightCm)) cm").font(DriveFont.value(26)).foregroundStyle(theme.textPrimary)
                    Spacer()
                    Stepper("", value: $heightCm, in: 60...250, step: 1).labelsHidden()
                }

                step(3, "Tilt", "Read live from the motion sensor. Aim for roll within ±1.5°.")
                HStack(spacing: 10) {
                    gauge("Pitch", level.pitch, severity: abs(level.pitch) < 0.15 ? .ok : .caution)
                    gauge("Roll", level.roll, severity: isLevel ? .ok : .caution)
                }
                BubbleLevel(roll: level.roll, pitch: level.pitch)
                    .frame(height: 70)

                Button {
                    var p = car
                    p.cameraHeight = heightCm / 100
                    p.pitch = level.pitch
                    p.roll = level.roll
                    p.calibratedAt = Date()
                    app.save(p)
                    saved.toggle()
                } label: {
                    Label("Save calibration", systemImage: "checkmark.seal")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .disabled(!level.hasData)
                .sensoryFeedback(.success, trigger: saved)

                if let date = car.calibratedAt {
                    Text("Last saved \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(DriveFont.label(12)).foregroundStyle(theme.textSecondary)
                }
                if !level.hasData {
                    Text("No motion data (the Simulator has no motion sensor).")
                        .font(DriveFont.label(12)).foregroundStyle(theme.caution)
                }
            }
            .padding(18)
        }
        .drivePanel(cornerRadius: 28)
    }

    private func step(_ n: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)").font(DriveFont.label(13)).foregroundStyle(theme.background)
                .frame(width: 22, height: 22).background(Circle().fill(theme.accent))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(DriveFont.value(16)).foregroundStyle(theme.textPrimary)
                Text(detail).font(DriveFont.label(12)).foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func gauge(_ title: String, _ radians: Double, severity: Severity) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(DriveFont.label(11)).foregroundStyle(theme.textSecondary)
            Text(level.hasData ? DriveFormat.degrees(radians) : "–")
                .font(DriveFont.value(20)).foregroundStyle(level.hasData ? theme.color(severity) : theme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(.white.opacity(0.05)))
    }
}

/// Spirit level: the bubble moves with roll (horizontal) and pitch (vertical).
struct BubbleLevel: View {
    @Environment(\.driveTheme) private var theme
    var roll: Double
    var pitch: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let range = 6 * Double.pi / 180
            let x = max(-1, min(1, roll / range)) * (w / 2 - h / 2)
            let y = max(-1, min(1, pitch / range)) * (h / 2 - 12)
            let ok = abs(roll) < 1.5 * .pi / 180
            ZStack {
                Capsule().fill(.white.opacity(0.06))
                Capsule().stroke(theme.hairline)
                Rectangle().fill(theme.textSecondary.opacity(0.4)).frame(width: 1, height: h * 0.7)
                Circle()
                    .fill((ok ? theme.ok : theme.caution).gradient)
                    .frame(width: 24, height: 24)
                    .shadow(color: (ok ? theme.ok : theme.caution).opacity(0.6), radius: 8)
                    .offset(x: x, y: y)
                    .animation(.smooth(duration: 0.2), value: x)
            }
        }
    }
}
