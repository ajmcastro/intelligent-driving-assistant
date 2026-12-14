import Darwin
import Foundation

/// Hardware model identifier, e.g. "iPhone19,2".
public enum DeviceInfo {
    public static var modelIdentifier: String {
        #if targetEnvironment(simulator)
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return sim }
        #endif
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    public static var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    /// Version, build number and, for app builds, the git commit ("0.1.0 (1) d395853"; a "+"
    /// after the commit means uncommitted changes). Saved in each session's `meta.json`.
    public static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0.0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return ["\(short) (\(build))", buildCommit].compactMap { $0 }.joined(separator: " ")
    }

    /// Git commit the app was built from, written into Info.plist by the "Stamp build" script
    /// phase (`IDABuildCommit`); nil for the Mac tools.
    public static var buildCommit: String? {
        Bundle.main.infoDictionary?["IDABuildCommit"] as? String
    }

    /// When the app was built (`IDABuildDate`, ISO 8601, UTC).
    public static var buildDate: Date? {
        (Bundle.main.infoDictionary?["IDABuildDate"] as? String).flatMap { try? Date($0, strategy: .iso8601) }
    }
}

public enum DiskSpace {
    /// Free space available for important data, in bytes (-1 if unknown).
    public static func free(at url: URL = URL.documentsDirectory) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? -1
    }
}
