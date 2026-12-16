import Capture
import DriveCore
import DriveUI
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
    var lastError: String? {
        didSet { if let lastError { DiagnosticsLog.shared.record(.error, lastError) } }
    }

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
        autoCleanUpIfOn()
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

    // MARK: - Keep and clean up (M6)

    /// Drives the driver marked "Keep": never deleted by clean-up. Stored by session id.
    private(set) var kept: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "keptSessions") ?? [])

    func isKept(_ s: SessionSummary) -> Bool { kept.contains(s.meta.sessionId) }

    func toggleKeep(_ s: SessionSummary) {
        if kept.contains(s.meta.sessionId) { kept.remove(s.meta.sessionId) } else { kept.insert(s.meta.sessionId) }
        UserDefaults.standard.set(Array(kept), forKey: "keptSessions")
    }

    /// The clean-up settings (Sessions › Free space): age limit in days (0 = none) and free space to keep.
    var cleanupPolicy: SessionCleanup {
        let d = UserDefaults.standard
        let days = d.object(forKey: "cleanupDays") as? Int ?? 30
        let gb = d.object(forKey: "cleanupFreeGB") as? Int ?? 12
        return SessionCleanup(maxAgeDays: days > 0 ? days : nil, minFreeBytes: Int64(gb) * 1_000_000_000)
    }

    func cleanupPlan(_ policy: SessionCleanup? = nil) -> [(session: SessionSummary, reason: SessionCleanup.Reason)] {
        let byId = Dictionary(sessions.map { ($0.meta.sessionId, $0) }) { a, _ in a }
        let items = sessions.map {
            SessionCleanup.Item(id: $0.meta.sessionId, created: $0.meta.created, bytes: $0.sizeBytes,
                                kept: isKept($0), synthetic: $0.meta.synthetic)
        }
        let free = DiskSpace.free()
        return (policy ?? cleanupPolicy).plan(items, freeBytes: free >= 0 ? free : .max).compactMap { p in
            byId[p.item.id].map { ($0, p.reason) }
        }
    }

    /// Deletes the planned drives; returns how many and the bytes freed.
    @discardableResult
    func cleanUp(_ plan: [(session: SessionSummary, reason: SessionCleanup.Reason)]) -> (count: Int, bytes: Int64) {
        var done = (0, Int64(0))
        for p in plan {
            if (try? FileManager.default.removeItem(at: p.session.url)) != nil {
                done.0 += 1
                done.1 += p.session.sizeBytes
            }
        }
        if done.0 > 0 {
            DiagnosticsLog.shared.record(.launch, "Clean-up: deleted \(done.0) drive(s), \(DriveFormat.bytes(done.1))")
        }
        refreshSessions()
        return done
    }

    /// With "Clean up automatically" on (off by default): at launch and after each drive.
    func autoCleanUpIfOn() {
        guard UserDefaults.standard.bool(forKey: "autoCleanup") else { return }
        refreshSessions()
        let plan = cleanupPlan()
        if !plan.isEmpty { cleanUp(plan) }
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
