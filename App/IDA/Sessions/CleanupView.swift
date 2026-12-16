import DriveCore
import DriveUI
import SwiftUI

/// Sessions › Free space (M6): how much room is left, the clean-up rule, and the drives it would
/// delete. Nothing is deleted without the button and its confirmation, unless "Clean up
/// automatically" is turned on (off by default).
///
/// SwiftUI note: `@AppStorage("key")` is a property backed by `UserDefaults`: changing it saves the
/// setting and redraws the view; `AppModel` reads the same keys.
struct CleanupView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.driveTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @AppStorage("cleanupDays") private var days = 30
    @AppStorage("cleanupFreeGB") private var freeGB = 12
    @AppStorage("autoCleanup") private var auto = false
    @State private var confirming = false
    @State private var done: (count: Int, bytes: Int64)?

    private var plan: [(session: SessionSummary, reason: SessionCleanup.Reason)] {
        _ = (days, freeGB)  // redraw when the rule changes
        return app.cleanupPlan()
    }

    var body: some View {
        let plan = self.plan
        let bytes = plan.reduce(Int64(0)) { $0 + $1.session.sizeBytes }
        let free = DiskSpace.free()
        let used = app.sessions.reduce(Int64(0)) { $0 + $1.sizeBytes }
        Form {
            Section {
                LabeledContent("Free on this iPhone", value: free >= 0 ? DriveFormat.bytes(free) : "–")
                LabeledContent("Drives", value: "\(app.sessions.count), \(DriveFormat.bytes(used))")
                LabeledContent("Kept", value: "\(app.sessions.filter(app.isKept).count)")
            }
            Section {
                Picker("Delete drives older than", selection: $days) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                    Text("Never").tag(0)
                }
                Picker("Keep free for the next drive", selection: $freeGB) {
                    Text("6 GB (≈ 1 h)").tag(6)
                    Text("12 GB (≈ 2 h)").tag(12)
                    Text("24 GB (≈ 4 h)").tag(24)
                }
                Toggle("Clean up automatically", isOn: $auto)
            } header: {
                Text("Rule")
            } footer: {
                Text("Drives marked Keep and drives from the last 24 hours are never deleted. When space is short, "
                     + "demo drives go first, then the oldest. Automatic clean-up runs when IDA starts and after "
                     + "each drive, without asking. Copy drives you want to the Mac first.")
            }
            Section {
                if plan.isEmpty {
                    Text("Nothing to delete under this rule.").foregroundStyle(theme.textSecondary)
                }
                ForEach(plan, id: \.session.id) { p in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.session.meta.created.formatted(date: .abbreviated, time: .shortened))
                            Text(p.reason == .old ? "older than \(days) days" : "space")
                                .font(DriveFont.label(12)).foregroundStyle(theme.textSecondary)
                        }
                        Spacer()
                        Text(DriveFormat.bytes(p.session.sizeBytes)).foregroundStyle(theme.textSecondary)
                    }
                }
                if !plan.isEmpty {
                    Button("Delete \(plan.count) drive\(plan.count == 1 ? "" : "s") (\(DriveFormat.bytes(bytes)))…",
                           role: .destructive) { confirming = true }
                }
            } header: {
                Text("Would be deleted now")
            }
            if let done {
                Section { Text("Deleted \(done.count) drive(s), \(DriveFormat.bytes(done.bytes)) freed.") }
            }
        }
        .scrollContentBackground(.hidden)
        .background(DriveBackdrop())
        .navigationTitle("Free space")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .alert("Delete \(plan.count) drive(s)?", isPresented: $confirming) {
            Button("Delete", role: .destructive) { done = app.cleanUp(plan) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(DriveFormat.bytes(bytes)) of video and data are removed from this iPhone. This can't be undone.")
        }
        .onAppear { app.refreshSessions() }
    }
}
