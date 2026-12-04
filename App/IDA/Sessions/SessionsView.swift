import DriveCore
import DriveUI
import Replay
import SwiftUI

/// Recorded drives, newest first.
struct SessionsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.driveTheme) private var theme
    @State private var pendingDelete: SessionSummary?

    var body: some View {
        ZStack {
            DriveBackdrop()
            if app.sessions.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .navigationTitle("Sessions")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // A menu of synthetic drives; two of them contain a hazard that should alert.
                Menu {
                    ForEach(DemoSessionBuilder.Scenario.allCases, id: \.self) { scenario in
                        Button(Self.title(scenario)) {
                            Task { await app.generateDemoSession(scenario) }
                        }
                    }
                } label: {
                    if app.isGeneratingDemo {
                        ProgressView()
                    } else {
                        Label("Demo drive", systemImage: "wand.and.stars")
                    }
                }
                .disabled(app.isGeneratingDemo)
            }
        }
        .navigationDestination(for: SessionSummary.self) { SessionReplayView(summary: $0) }
        .onAppear { app.refreshSessions() }
        .confirmationDialog(
            "Delete this session permanently?", isPresented: .init(
                get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible, presenting: pendingDelete
        ) { session in
            Button("Delete \(session.meta.sessionId)", role: .destructive) { app.delete(session) }
        } message: { session in
            Text("The video and all sensor logs (\(DriveFormat.bytes(session.sizeBytes))) are removed from this "
                 + "iPhone. This cannot be undone.")
        }
    }

    private var list: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14) {
                ForEach(app.sessions) { session in
                    NavigationLink(value: session) {
                        SessionCard(session: session)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        ShareLink(item: session.url) { Label("Share folder", systemImage: "square.and.arrow.up") }
                        Button(role: .destructive) { pendingDelete = session } label: {
                            Label("Delete…", systemImage: "trash")
                        }
                    }
                }
            }
            .padding(DriveMetrics.gutter)
            Text("Sessions are also in the Files app (On My iPhone › IDA › Sessions) and in Finder when the "
                 + "iPhone is connected. Raw sessions must be anonymised on the Mac before any other use.")
                .font(DriveFont.label(12))
                .foregroundStyle(theme.textSecondary)
                .padding(.horizontal, DriveMetrics.gutter)
                .padding(.bottom, 24)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "film.stack").font(.system(size: 46, weight: .semibold))
                .foregroundStyle(theme.accent)
            Text("No drives yet").font(DriveFont.title(24)).foregroundStyle(theme.textPrimary)
            Text("Record a drive, or generate a 20-second demo drive to try replay without a camera.")
                .font(DriveFont.body())
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            Button {
                Task { await app.generateDemoSession() }
            } label: {
                Label(app.isGeneratingDemo ? "Generating…" : "Generate demo drive", systemImage: "wand.and.stars")
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.glassProminent)
            .disabled(app.isGeneratingDemo)
        }
    }
}

struct SessionCard: View {
    @Environment(\.driveTheme) private var theme
    var session: SessionSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(session.meta.created.formatted(date: .abbreviated, time: .shortened))
                    .font(DriveFont.value(17))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                statusChip
            }
            HStack(spacing: 14) {
                Label(DriveFormat.duration(session.meta.duration), systemImage: "clock")
                Label(session.meta.car?.name ?? "–", systemImage: "car.side")
                Label(DriveFormat.bytes(session.sizeBytes), systemImage: "internaldrive")
            }
            .font(DriveFont.label(12))
            .foregroundStyle(theme.textSecondary)
            .labelStyle(.titleAndIcon)
            Text(session.meta.sessionId)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(theme.textSecondary.opacity(0.7))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .drivePanel(cornerRadius: 22, interactive: true)
    }

    @ViewBuilder private var statusChip: some View {
        if session.meta.synthetic {
            StatusChip("Demo", systemImage: "wand.and.stars", severity: .info)
        } else {
            switch session.meta.anonymization.status {
            case .raw: StatusChip("Raw", systemImage: "eye", severity: .caution)
            case .anonymized: StatusChip("Blurred", systemImage: "eye.slash", severity: .ok)
            case .notApplicable: StatusChip("n/a", systemImage: "minus.circle")
            }
        }
    }
}

extension SessionsView {
    static func title(_ s: DemoSessionBuilder.Scenario) -> String {
        switch s {
        case .following: "Following traffic"
        case .stoppedTraffic: "Stopped traffic ahead (alert)"
        case .leadBraking: "Car ahead brakes hard (alert)"
        case .steady: "Steady cruise"
        }
    }
}
