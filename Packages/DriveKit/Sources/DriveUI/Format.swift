import Foundation

/// Display formatting shared by all screens.
public enum DriveFormat {
    /// "62" from m/s; "–" when unknown.
    public static func speedKmh(_ metersPerSecond: Double?) -> String {
        guard let v = metersPerSecond, v >= 0 else { return "–" }
        return String(Int((v * 3.6).rounded()))
    }

    /// Compass point for a heading in degrees.
    public static func compass(_ degrees: Double?) -> String {
        guard let d = degrees, d >= 0 else { return "–" }
        let points = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        return points[Int(((d.truncatingRemainder(dividingBy: 360)) + 22.5) / 45) % 8]
    }

    /// "1:05:09" or "05:09".
    public static func duration(_ seconds: Double?) -> String {
        guard let s = seconds, s.isFinite, s >= 0 else { return "–" }
        let total = Int(s)
        let h = total / 3600, m = (total % 3600) / 60, sec = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }

    public static func bytes(_ count: Int64) -> String {
        guard count >= 0 else { return "–" }
        return ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    public static func degrees(_ radians: Double, digits: Int = 1) -> String {
        String(format: "%+.\(digits)f°", radians * 180 / .pi)
    }

    public static func coordinate(_ lat: Double, _ lon: Double) -> String {
        String(format: "%.5f, %.5f", lat, lon)
    }
}
