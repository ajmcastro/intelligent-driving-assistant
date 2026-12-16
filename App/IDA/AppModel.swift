import Capture
import DriveCore
import Foundation
import Observation
import Replay

/// A session folder with its metadata, for the sessions list.
struct SessionSummary: Identifiable, Hashable, Sendable {
    var url: URL
    var meta: SessionMeta
    var sizeBytes: Int64

    var id: URL { url }

    static func == (a: SessionSummary, b: SessionSummary) -> Bool { a.url == b.url && a.meta == b.meta }
    func hash(into h: inout Hasher) { h.combine(url) }
}

/// App-wide state: car profiles, the sessions folder and the device capability report.
@Observable
@MainActor
final class AppModel {
    private(set) var profiles: [CarProfile]
    var selectedCarId: String {
        didSet { UserDefaults.standard.set(selectedCarId, forKey: "selectedCarId") }
    }
    private(set) var sessions: [SessionSummary] = []
    private(set) var capabilityReportURL: URL?
    private(set) var isGeneratingDemo = false
    var lastError: String?

    /// Documents/Sessions — visible in the Files app and in Finder (file sharing is on).
    let sessionsRoot: URL
    private let profileStore: CarProfileStore

    init() {
        let docs = URL.documentsDirectory
        sessionsRoot = docs.appending(path: "Sessions", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: sessionsRoot, withIntermediateDirectories: true)
        profileStore = CarProfileStore(url: docs.appending(path: "car-profiles.json"))
        profiles = profileStore.load()
        selectedCarId = UserDefaults.standard.string(forKey: "selectedCarId") ?? CarProfile.cx5.id
    }

    var selectedCar: CarProfile {
        profiles.first { $0.id == selectedCarId } ?? profiles.first ?? .cx5
    }

    func onLaunch() async {
        refreshSessions()
        await writeCapabilityReportIfNeeded()
    }

    // MARK: - Car profiles

    func save(_ profile: CarProfile) {
        if let i = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[i] = profile
        } else {
            profiles.append(profile)
        }
        do { try profileStore.save(profiles) } catch { lastError = "Could not save car profile: \(error)" }
    }

    // MARK: - Sessions

    func refreshSessions() {
        let root = sessionsRoot
        sessions = SessionLayout.sessions(in: root).compactMap { url in
            guard let meta = try? SessionMeta.read(from: url) else { return nil }
            return SessionSummary(url: url, meta: meta, sizeBytes: Self.folderSize(url))
        }
    }

    /// The list entry for one session folder (e.g. the one just recorded).
    func sessionSummary(at url: URL) -> SessionSummary? {
        sessions.first { $0.url.standardizedFileURL == url.standardizedFileURL }
            ?? (try? SessionMeta.read(from: url)).map { SessionSummary(url: url, meta: $0, sizeBytes: Self.folderSize(url)) }
    }

    /// Permanently deletes a session folder (the UI confirms first).
    func delete(_ session: SessionSummary) {
        do {
            try FileManager.default.removeItem(at: session.url)
        } catch {
            lastError = "Could not delete \(session.meta.sessionId): \(error.localizedDescription)"
        }
        refreshSessions()
    }

    /// Generates a 20 s synthetic drive, so replay can be used without a camera (Simulator).
    func generateDemoSession(_ scenario: DemoSessionBuilder.Scenario = .following) async {
        guard !isGeneratingDemo else { return }
        isGeneratingDemo = true
        defer { isGeneratingDemo = false }
        var builder = DemoSessionBuilder.scenario(scenario)
        builder.car = selectedCar
        let root = sessionsRoot
        do {
            _ = try await Task.detached(priority: .userInitiated) { try await builder.build(in: root) }.value
        } catch {
            lastError = "Demo generation failed: \(error.localizedDescription)"
        }
        refreshSessions()
    }

    nonisolated static func folderSize(_ url: URL) -> Int64 {
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return items.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // MARK: - Capability report

    private func writeCapabilityReportIfNeeded() async {
        let url = URL.documentsDirectory.appending(path: "capabilities.json")
        capabilityReportURL = url
        // Regenerate on every launch: cheap, and stays correct after iOS updates.
        let report = CapabilityReport.make()
        do { try report.write(to: url) } catch { lastError = "Could not write capabilities.json" }
    }
}
