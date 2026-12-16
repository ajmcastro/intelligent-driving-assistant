import DriveUI
import SwiftUI

/// Device › Diagnostics: the events in `DiagnosticsLog`, newest first, and Apple's crash reports.
/// Share the folder to look at a long drive on the Mac.
struct DiagnosticsView: View {
    @Environment(\.driveTheme) private var theme
    @State private var confirmClear = false
    private var log: DiagnosticsLog { .shared }

    var body: some View {
        List {
            Section {
                LabeledContent("Events", value: "\(log.recent.count)")
                LabeledContent("Apple crash/hang reports", value: "\(log.reportCount)")
                LabeledContent("Detection stalls", value: "\(log.recent.filter { $0.kind == .stall }.count)")
            } footer: {
                Text("Also in the Files app: On My iPhone › IDA › Diagnostics. Apple's reports arrive the next "
                     + "time IDA starts after a crash.")
            }
            Section("Recent") {
                if log.recent.isEmpty { Text("Nothing logged.").foregroundStyle(theme.textSecondary) }
                ForEach(log.recent.prefix(100)) { e in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Image(systemName: symbol(e.kind)).foregroundStyle(colour(e.kind))
                            Text(e.message).font(DriveFont.body(14))
                        }
                        Text([e.date.formatted(date: .abbreviated, time: .standard), e.session,
                              e.thermal.map { "heat \($0.rawValue)" },
                              e.battery.flatMap { $0 >= 0 ? "battery \(Int($0 * 100)) %" : nil }]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(DriveFont.label(11)).foregroundStyle(theme.textSecondary)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(DriveBackdrop())
        .navigationTitle("Diagnostics")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: log.folder) { Label("Share", systemImage: "square.and.arrow.up") }
            }
            ToolbarItem(placement: .secondaryAction) {
                Button("Clear…", role: .destructive) { confirmClear = true }
            }
        }
        .alert("Clear the diagnostics log?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) { log.clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Events and Apple's reports are removed from this device.")
        }
    }

    private func symbol(_ k: DiagnosticsLog.Event.Kind) -> String {
        switch k {
        case .error: "exclamationmark.triangle"
        case .stall: "pause.circle"
        case .thermal: "thermometer.medium"
        case .memory: "memorychip"
        case .crash: "xmark.octagon"
        case .launch: "info.circle"
        }
    }

    private func colour(_ k: DiagnosticsLog.Event.Kind) -> Color {
        switch k {
        case .error, .crash: theme.color(.critical)
        case .stall, .memory: theme.color(.warning)
        case .thermal: theme.color(.caution)
        case .launch: theme.textSecondary
        }
    }
}
