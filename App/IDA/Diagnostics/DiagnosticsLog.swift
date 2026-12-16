import Capture
import DriveCore
import Foundation
import MetricKit
import Observation
import UIKit

/// What went wrong while the app ran (M6), kept on the phone in Documents/Diagnostics (visible in the
/// Files app) so a long drive can be checked afterwards:
///
/// - `events.jsonl`: one JSON line per error, detection stall, heat change or memory warning, with
///   the session being recorded, heat and battery at the time;
/// - `metrickit-*.json`: Apple's crash, hang and CPU/disk-exception reports for this app.
///
/// iOS concept: **MetricKit** collects those reports for the app and hands them over on the next
/// launch (a crash can't be logged by the app that crashed). `MXMetricManager.shared.add(_:)` with
/// an object conforming to `MXMetricManagerSubscriber` receives them; they come as JSON already.
@Observable
@MainActor
final class DiagnosticsLog: NSObject {
    static let shared = DiagnosticsLog()

    struct Event: Codable, Identifiable, Sendable {
        enum Kind: String, Codable, Sendable { case error, stall, thermal, memory, crash, launch }
        var date: Date
        var kind: Kind
        var message: String
        var session: String?
        var thermal: ThermalLevel?
        var battery: Double?
        var app: String?
        var id: Date { date }
    }

    let folder = URL.documentsDirectory.appending(path: "Diagnostics", directoryHint: .isDirectory)
    var eventsURL: URL { folder.appending(path: "events.jsonl") }
    /// Newest first, the last 200.
    private(set) var recent: [Event] = []
    private(set) var reportCount = 0
    /// The session being recorded, set by the recorder.
    var session: String?

    private override init() {
        super.init()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let lines = (try? String(contentsOf: eventsURL, encoding: .utf8))?.split(separator: "\n").suffix(200) ?? []
        recent = lines.compactMap { try? Self.decoder.decode(Event.self, from: Data($0.utf8)) }.reversed()
        reportCount = reports().count
    }

    /// Starts listening: MetricKit reports, memory warnings and heat changes.
    func start() {
        MXMetricManager.shared.add(self)
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DiagnosticsLog.shared.record(.memory, "Memory warning") }
        }
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                DiagnosticsLog.shared.record(.thermal, "Heat: \(DeviceStatus.thermal.rawValue)")
            }
        }
        record(.launch, "App started")
    }

    func record(_ kind: Event.Kind, _ message: String) {
        let e = Event(date: Date(), kind: kind, message: message, session: session, thermal: DeviceStatus.thermal,
                      battery: DeviceStatus.battery.level, app: DeviceInfo.appVersion)
        recent.insert(e, at: 0)
        if recent.count > 200 { recent.removeLast() }
        do {
            let line = try Self.encoder.encode(e) + Data("\n".utf8)
            if let h = try? FileHandle(forWritingTo: eventsURL) {
                try h.seekToEnd()
                try h.write(contentsOf: line)
                try h.close()
            } else {
                try line.write(to: eventsURL)
            }
        } catch {
            // Nowhere left to log to; the in-memory list still shows it.
        }
    }

    /// MetricKit report files, newest first.
    func reports() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("metrickit-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func clear() {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        recent = []
        reportCount = 0
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

extension DiagnosticsLog: MXMetricManagerSubscriber {
    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let saved = payloads.map { p -> (Data, String) in
            let crashes = p.crashDiagnostics?.count ?? 0, hangs = p.hangDiagnostics?.count ?? 0
            let cpu = p.cpuExceptionDiagnostics?.count ?? 0, disk = p.diskWriteExceptionDiagnostics?.count ?? 0
            let what = [(crashes, "crash"), (hangs, "hang"), (cpu, "CPU exception"), (disk, "disk-write exception")]
                .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
            return (p.jsonRepresentation(), what.isEmpty ? "diagnostic report" : what)
        }
        Task { @MainActor in
            let log = DiagnosticsLog.shared
            for (data, what) in saved {
                let name = "metrickit-\(Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true)).replacingOccurrences(of: ":", with: "-")).json"
                try? data.write(to: log.folder.appending(path: name))
                log.record(.crash, "Apple report: \(what) (\(name))")
            }
            log.reportCount = log.reports().count
        }
    }
}
