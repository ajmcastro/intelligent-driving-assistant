import SwiftUI

/// Severity levels shared by every alert, overlay and 3D highlight (docs/09-ui-ux.md §9.2).
public enum Severity: Int, Sendable, CaseIterable, Comparable, Codable {
    case neutral, info, ok, caution, warning, critical

    public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }

    public var label: String {
        switch self {
        case .neutral: "Neutral"
        case .info: "Info"
        case .ok: "Clear"
        case .caution: "Caution"
        case .warning: "Warning"
        case .critical: "Critical"
        }
    }
}

/// Design tokens for the driving display. Two variants: `.night` (default, dark cockpit) and
/// `.day` (brighter, for strong sunlight). Parked screens follow the normal system appearance.
public struct DriveTheme: Sendable, Equatable {
    public var name: String
    /// Main background behind panels (and letterboxing around video).
    public var background: Color
    /// Raised surfaces when glass is not used.
    public var surface: Color
    public var textPrimary: Color
    public var textSecondary: Color
    public var hairline: Color
    /// Brand accent (teal-green, also "own path clear").
    public var accent: Color
    public var info: Color
    public var ok: Color
    public var caution: Color
    public var warning: Color
    public var critical: Color
    /// Recording indicator.
    public var recording: Color

    /// Text drawn on a severity colour (the alert pill). Chosen for contrast, ≥ 4.5:1 on every
    /// level: dark text on the bright night colours; on the deeper day colours, white on Info and
    /// Critical, dark on Caution and Warning.
    public func textOn(_ s: Severity) -> Color {
        let dark = Color(red: 0.06, green: 0.07, blue: 0.09)
        guard name == "day" else { return dark }
        return s == .info || s == .critical ? .white : dark
    }

    public func color(_ s: Severity) -> Color {
        switch s {
        case .neutral: textPrimary
        case .info: info
        case .ok: ok
        case .caution: caution
        case .warning: warning
        case .critical: critical
        }
    }

    public static let night = DriveTheme(
        name: "night",
        background: Color(red: 0.035, green: 0.043, blue: 0.055),
        surface: Color(red: 0.09, green: 0.10, blue: 0.12),
        textPrimary: Color(red: 0.94, green: 0.95, blue: 0.96),
        textSecondary: Color(red: 0.60, green: 0.64, blue: 0.69),
        hairline: Color.white.opacity(0.12),
        accent: Color(red: 0.20, green: 0.84, blue: 0.74),
        info: Color(red: 0.38, green: 0.66, blue: 1.00),
        ok: Color(red: 0.20, green: 0.84, blue: 0.62),
        caution: Color(red: 1.00, green: 0.84, blue: 0.22),
        warning: Color(red: 1.00, green: 0.50, blue: 0.14),
        critical: Color(red: 1.00, green: 0.27, blue: 0.27),
        recording: Color(red: 1.00, green: 0.23, blue: 0.30))

    public static let day = DriveTheme(
        name: "day",
        background: Color(red: 0.94, green: 0.95, blue: 0.96),
        surface: Color.white,
        textPrimary: Color(red: 0.06, green: 0.07, blue: 0.09),
        textSecondary: Color(red: 0.36, green: 0.39, blue: 0.44),
        hairline: Color.black.opacity(0.10),
        accent: Color(red: 0.00, green: 0.58, blue: 0.50),
        info: Color(red: 0.05, green: 0.42, blue: 0.90),
        ok: Color(red: 0.00, green: 0.60, blue: 0.40),
        caution: Color(red: 0.86, green: 0.58, blue: 0.00),
        warning: Color(red: 0.92, green: 0.40, blue: 0.00),
        critical: Color(red: 0.86, green: 0.10, blue: 0.12),
        recording: Color(red: 0.90, green: 0.10, blue: 0.20))
}

private struct DriveThemeKey: EnvironmentKey {
    static let defaultValue = DriveTheme.night
}

extension EnvironmentValues {
    public var driveTheme: DriveTheme {
        get { self[DriveThemeKey.self] }
        set { self[DriveThemeKey.self] = newValue }
    }
}

/// Type scale. Numbers use rounded, monospaced digits so they never jitter while changing.
public enum DriveFont {
    public static func speed(_ size: CGFloat = 64) -> Font {
        .system(size: size, weight: .semibold, design: .rounded).monospacedDigit()
    }

    public static func value(_ size: CGFloat = 22) -> Font {
        .system(size: size, weight: .semibold, design: .rounded).monospacedDigit()
    }

    public static func label(_ size: CGFloat = 12) -> Font {
        .system(size: size, weight: .semibold, design: .rounded)
    }

    public static func title(_ size: CGFloat = 28) -> Font {
        .system(size: size, weight: .bold, design: .rounded)
    }

    public static func body(_ size: CGFloat = 15) -> Font {
        .system(size: size, weight: .regular, design: .rounded)
    }
}

/// Spacing and radii.
public enum DriveMetrics {
    public static let gutter: CGFloat = 16
    public static let spacing: CGFloat = 12
    public static let radiusSmall: CGFloat = 12
    public static let radius: CGFloat = 20
    public static let radiusLarge: CGFloat = 28
}
