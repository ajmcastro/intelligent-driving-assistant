import SwiftUI

/// What an alert shows on screen. Built by the app from the alert engine's state.
public struct AlertPresentation: Sendable, Equatable, Identifiable, Codable {
    public enum Side: String, Sendable, Equatable, Codable {
        case left, centre, right

        /// Screen edge that glows: centre hazards light the bottom edge.
        public var edge: EdgeGlow.Side {
            switch self {
            case .left: .left
            case .centre: .bottom
            case .right: .right
            }
        }
    }

    public var id: Int
    /// 2–3 words, pt-PT (e.g. "Trave!").
    public var title: String
    /// Distance and/or time, e.g. "12 m · 1.4 s".
    public var detail: String?
    public var severity: Severity
    public var systemImage: String
    public var side: Side

    public init(id: Int, title: String, detail: String?, severity: Severity, systemImage: String, side: Side) {
        self.id = id
        self.title = title
        self.detail = detail
        self.severity = severity
        self.systemImage = systemImage
        self.side = side
    }
}

/// Alert pill at the bottom of the driving screen: icon, 2–3 words, distance (docs/09-ui-ux.md §9.5).
public struct AlertPill: View {
    @Environment(\.driveTheme) private var theme
    var alert: AlertPresentation

    public init(_ alert: AlertPresentation) {
        self.alert = alert
    }

    public var body: some View {
        let c = theme.color(alert.severity)
        HStack(spacing: 12) {
            Image(systemName: alert.systemImage)
                .font(.system(size: alert.severity == .critical ? 26 : 20, weight: .bold))
                .symbolEffect(.pulse, isActive: alert.severity == .critical)
            Text(alert.title)
                .font(DriveFont.title(alert.severity == .critical ? 28 : 22))
            if let detail = alert.detail {
                Text(detail)
                    .font(DriveFont.value(alert.severity == .critical ? 22 : 18))
                    .monospacedDigit()
                    .opacity(0.9)
            }
        }
        .foregroundStyle(theme.textOn(alert.severity))
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        // Nearly opaque: the text colour is chosen against the alert colour, not against what's behind.
        .background(Capsule().fill(c.opacity(0.94)))
        .glassEffect(.regular.tint(c.opacity(0.4)), in: Capsule())
        .shadow(color: c.opacity(0.6), radius: alert.severity == .critical ? 24 : 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([alert.title, alert.detail].compactMap { $0 }.joined(separator: ", "))
    }
}

#Preview("Alerts") {
    ZStack {
        Color.gray
        EdgeGlow(side: .bottom, severity: .critical)
        VStack(spacing: 20) {
            AlertPill(AlertPresentation(id: 1, title: "Trave!", detail: "9 m", severity: .critical,
                                        systemImage: "exclamationmark.octagon.fill", side: .centre))
            AlertPill(AlertPresentation(id: 2, title: "Atenção à frente", detail: "18 m", severity: .warning,
                                        systemImage: "car.rear.fill", side: .centre))
            AlertPill(AlertPresentation(id: 3, title: "Distância curta", detail: "14 m", severity: .caution,
                                        systemImage: "arrow.down.and.line.horizontal.and.arrow.up", side: .centre))
        }
    }
    .frame(width: 900, height: 420)
    .environment(\.driveTheme, .night)
}
