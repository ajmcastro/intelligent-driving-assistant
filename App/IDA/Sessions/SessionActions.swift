import CoreTransferable
import DriveCore
import DriveUI
import SwiftUI

/// Share and delete, the same in the sessions list and in playback.
///
/// SwiftUI note: `ShareLink` opens the iOS share sheet (AirDrop, Messages, Save to Files…). What it
/// shares must be `Transferable`: a type that says which kind of file it can hand to other apps.
struct SessionActions: View {
    @Environment(AppModel.self) private var app
    var session: SessionSummary
    var onDelete: () -> Void

    private var title: String { session.meta.created.formatted(date: .abbreviated, time: .shortened) }

    var body: some View {
        Section(session.meta.anonymization.status == .raw ? "Not blurred: may show faces and plates" : "Share") {
            ShareLink(item: SessionVideo(url: session.url.appending(path: SessionLayout.video),
                                         name: session.meta.sessionId),
                      preview: SharePreview("Drive, \(title)")) {
                Label("Share video", systemImage: "film")
            }
            // The folder as it is: zipping would need as much free space again.
            ShareLink(item: session.url) {
                Label("Share all data (video, GPS, logs)", systemImage: "folder")
            }
        }
        Section {
            // Kept drives are never removed by clean-up (Sessions › Free space).
            Button { app.toggleKeep(session) } label: {
                app.isKept(session) ? Label("Don't keep", systemImage: "pin.slash") : Label("Keep", systemImage: "pin")
            }
            Button(role: .destructive, action: onDelete) { Label("Delete…", systemImage: "trash") }
        }
    }
}

/// A drive's video, named after its session instead of "video.mov".
struct SessionVideo: Transferable {
    var url: URL
    var name: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .quickTimeMovie) { SentTransferredFile($0.url) }
            .suggestedFileName { "\($0.name).mov" }
    }
}

extension View {
    /// Asks before deleting `session` (nothing is asked while it is nil).
    func confirmDelete(_ session: Binding<SessionSummary?>, delete: @escaping (SessionSummary) -> Void) -> some View {
        alert("Delete this recording?", isPresented: .init(
            get: { session.wrappedValue != nil }, set: { if !$0 { session.wrappedValue = nil } }),
              presenting: session.wrappedValue) { s in
            Button("Delete", role: .destructive) { delete(s) }
            Button("Cancel", role: .cancel) {}
        } message: { s in
            Text("\(s.meta.created.formatted(date: .abbreviated, time: .shortened)), \(DriveFormat.bytes(s.sizeBytes)). "
                 + "The video and all its data are removed from this device. This can't be undone.")
        }
    }
}
