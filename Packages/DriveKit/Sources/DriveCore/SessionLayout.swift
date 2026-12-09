import Foundation

/// File names inside a session folder. See docs/03-architecture.md §3.4.
public enum SessionLayout {
    public static let meta = "meta.json"
    public static let video = "video.mov"
    public static let frames = "frames.jsonl"
    public static let location = "location.jsonl"
    public static let motion = "motion.jsonl"
    public static let heading = "heading.jsonl"
    public static let device = "device.jsonl"
    public static let obd = "obd.jsonl"
    /// Live detections (M1): what the phone saw while recording.
    public static let detections = "detections.jsonl"
    /// Perception performance, 1 Hz (M1).
    public static let perf = "perf.jsonl"
    /// Tracked objects in metres, per analysed frame (M2).
    public static let tracks = "tracks.jsonl"
    /// Alerts starting, escalating and ending (M2).
    public static let alerts = "alerts.jsonl"
    /// Signs, traffic lights and lane lines per analysed frame, in image space (M3).
    public static let road = "road.jsonl"
    /// Expected alerts, for evaluation (synthetic scenarios now, labelled event clips later).
    public static let labels = "labels.json"

    /// Sensor log files (everything except meta and video).
    public static let logs = [frames, location, motion, heading, device, obd, detections, perf, tracks, alerts, road, labels]

    /// Folder name for a new session, e.g. `2026-12-04T17-42-10_cx5`.
    public static func folderName(start: Date, carId: String?, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        let base = f.string(from: start)
        guard let carId, !carId.isEmpty else { return base }
        return "\(base)_\(carId)"
    }

    /// True if `folder` looks like a session (has `meta.json`).
    public static func isSession(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: meta).path)
    }

    /// Session folders directly inside `root`, newest first.
    public static func sessions(in root: URL) -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
            return []
        }
        return items.filter(isSession).sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}
