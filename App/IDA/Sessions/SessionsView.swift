import DriveCore
import DriveUI
import Replay
import SwiftUI

/// Recorded drives, newest first.
struct SessionsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.driveTheme) private var theme
    @State private var pendingDelete: SessionSummary?
    @State private var showCleanup = false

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
                Button { showCleanup = true } label: { Label("Free space", systemImage: "internaldrive") }
            }
            ToolbarItem(placement: .primaryAction) {
                // A menu of synthetic drives; two of them contain a hazard that should alert.
                Menu {
                    ForEach(DemoSessionBuilder.Scenario.allCases, id: \.self) { scenario in
                        Button(scenario.title) {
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
        .navigationDestination(for: SessionSummary.self) { TripSummaryView(session: $0) }
        .onAppear { app.refreshSessions() }
        .confirmDelete($pendingDelete) { app.delete($0) }
        .sheet(isPresented: $showCleanup) { NavigationStack { CleanupView() } }
    }

    private var list: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14) {
                ForEach(app.sessions) { session in
                    NavigationLink(value: session) {
                        SessionCard(session: session)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { SessionActions(session: session) { pendingDelete = session } }
                    // On top of the link, not inside it, so a tap here doesn't open the drive.
                    .overlay(alignment: .bottomTrailing) {
                        Menu {
                            SessionActions(session: session) { pendingDelete = session }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(theme.accent)
                                .frame(width: 52, height: 48)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Share or delete")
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
    @Environment(AppModel.self) private var app
    @Environment(\.driveTheme) private var theme
    var session: SessionSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(session.meta.created.formatted(date: .abbreviated, time: .shortened))
                    .font(DriveFont.value(17))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                if app.isKept(session) {
                    Image(systemName: "pin.fill").foregroundStyle(theme.accent).accessibilityLabel("Kept")
                }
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
