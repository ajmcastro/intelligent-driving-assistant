import Capture
import DriveCore
import DriveUI
import SwiftUI

/// What this device's cameras and sensors support (from capabilities.json).
struct DeviceReportView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.driveTheme) private var theme
    @State private var report: CapabilityReport?

    var body: some View {
        ZStack {
            DriveBackdrop()
            if let report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        summary(report)
                        ForEach(report.cameras, id: \.deviceType) { camera in
                            cameraCard(camera)
                        }
                        if report.cameras.isEmpty {
                            Text("No cameras found (expected in the Simulator).")
                                .font(DriveFont.body()).foregroundStyle(theme.textSecondary)
                        }
                    }
                    .padding(DriveMetrics.gutter)
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Device")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink { DiagnosticsView() } label: { Label("Diagnostics", systemImage: "stethoscope") }
            }
            if let url = app.capabilityReportURL {
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: url) { Label("Share capabilities.json", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .task { report = CapabilityReport.make() }
    }

    private func summary(_ r: CapabilityReport) -> some View {
        HStack(spacing: 10) {
            StatusChip(r.deviceModel, systemImage: "iphone.gen3")
            StatusChip("iOS \(r.systemVersion)", systemImage: "gearshape")
            StatusChip("IDA \(DeviceInfo.appVersion)", systemImage: "app.badge")
            StatusChip(r.hasLiDAR ? "LiDAR" : "No LiDAR", systemImage: "dot.radiowaves.left.and.right",
                       severity: r.hasLiDAR ? .info : .neutral)
            StatusChip(r.multiCamSupported ? "Multi-cam" : "Single cam", systemImage: "camera.on.rectangle",
                       severity: r.multiCamSupported ? .ok : .neutral)
            StatusChip(r.deviceMotionAvailable ? "Motion" : "No motion", systemImage: "gyroscope",
                       severity: r.deviceMotionAvailable ? .ok : .caution)
        }
    }

    private func cameraCard(_ c: CapabilityReport.Camera) -> some View {
        let hd = c.formats.filter { $0.width == 1920 && $0.height == 1080 }
        let maxFPS = c.formats.map(\.maxFPS).max() ?? 0
        let largest = c.formats.max { $0.width * $0.height < $1.width * $1.height }
        return VStack(alignment: .leading, spacing: 8) {
            Text(c.name).font(DriveFont.value(17)).foregroundStyle(theme.textPrimary)
            Text(c.deviceType).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.textSecondary)
            HStack(spacing: 8) {
                StatusChip("\(c.formats.count) formats", systemImage: "list.bullet")
                StatusChip(hd.isEmpty ? "No 1080p" : "1080p ✓", systemImage: "rectangle.ratio.16.to.9",
                           severity: hd.isEmpty ? .caution : .ok)
                StatusChip("max \(Int(maxFPS)) fps", systemImage: "speedometer")
                if let l = largest { StatusChip("\(l.width)×\(l.height)", systemImage: "arrow.up.left.and.arrow.down.right") }
                if let fov = hd.first?.fieldOfView { StatusChip(String(format: "FOV %.0f°", fov), systemImage: "viewfinder") }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .drivePanel(cornerRadius: 20)
    }
}
