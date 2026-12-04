import SwiftUI

// MARK: - Speed

/// Large speed readout with unit. Optionally tinted when above the speed limit.
public struct SpeedReadout: View {
    @Environment(\.driveTheme) private var theme
    var metersPerSecond: Double?
    var limitKmh: Int?
    var size: CGFloat

    public init(metersPerSecond: Double?, limitKmh: Int? = nil, size: CGFloat = 56) {
        self.metersPerSecond = metersPerSecond
        self.limitKmh = limitKmh
        self.size = size
    }

    private var isOver: Bool {
        guard let v = metersPerSecond, let limit = limitKmh else { return false }
        return v * 3.6 > Double(limit) + 3
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(DriveFormat.speedKmh(metersPerSecond))
                .font(DriveFont.speed(size))
                .foregroundStyle(isOver ? theme.warning : theme.textPrimary)
                .contentTransition(.numericText())
                .animation(.snappy, value: DriveFormat.speedKmh(metersPerSecond))
            Text("km/h")
                .font(DriveFont.label(size * 0.24))
                .foregroundStyle(theme.textSecondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Speed \(DriveFormat.speedKmh(metersPerSecond)) kilometres per hour")
    }
}

/// European / Portuguese speed-limit sign: white disc, red ring, black number.
public struct SpeedLimitSign: View {
    var value: Int?
    var size: CGFloat

    public init(_ value: Int?, size: CGFloat = 52) {
        self.value = value
        self.size = size
    }

    public var body: some View {
        ZStack {
            Circle().fill(.white)
            Circle().strokeBorder(Color(red: 0.84, green: 0.07, blue: 0.10), lineWidth: size * 0.12)
            Text(value.map(String.init) ?? "–")
                .font(.system(size: size * (value ?? 0 >= 100 ? 0.34 : 0.42), weight: .bold, design: .default))
                .monospacedDigit()
                .foregroundStyle(.black)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
        .accessibilityLabel(value.map { "Speed limit \($0)" } ?? "Speed limit unknown")
    }
}

// MARK: - Heading

/// Compass point and degrees, with a small arrow rotating to the heading.
public struct HeadingReadout: View {
    @Environment(\.driveTheme) private var theme
    var degrees: Double?

    public init(degrees: Double?) { self.degrees = degrees }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "location.north.fill")
                .font(.system(size: 14, weight: .bold))
                .rotationEffect(.degrees(degrees ?? 0))
                .foregroundStyle(degrees == nil ? theme.textSecondary : theme.accent)
                .animation(.smooth, value: degrees)
            VStack(alignment: .leading, spacing: 0) {
                Text(DriveFormat.compass(degrees)).font(DriveFont.value(18)).foregroundStyle(theme.textPrimary)
                Text(degrees.map { "\(Int($0.rounded()))°" } ?? "–")
                    .font(DriveFont.label(11)).foregroundStyle(theme.textSecondary)
            }
        }
    }
}

// MARK: - Status chips

/// Small capsule with icon + text, coloured by severity. Used for GPS, thermal, storage, etc.
public struct StatusChip: View {
    @Environment(\.driveTheme) private var theme
    var systemImage: String
    var text: String
    var severity: Severity

    public init(_ text: String, systemImage: String, severity: Severity = .neutral) {
        self.text = text
        self.systemImage = systemImage
        self.severity = severity
    }

    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage).font(.system(size: 12, weight: .semibold))
            Text(text).font(DriveFont.label(12)).monospacedDigit().lineLimit(1).fixedSize()
        }
        .foregroundStyle(severity == .neutral ? theme.textSecondary : theme.color(severity))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(theme.color(severity).opacity(severity == .neutral ? 0.08 : 0.16)))
    }
}

// MARK: - Recording

/// Big round record/stop button with a breathing ring while recording.
public struct RecordButton: View {
    @Environment(\.driveTheme) private var theme
    var isRecording: Bool
    var size: CGFloat
    var action: () -> Void

    public init(isRecording: Bool, size: CGFloat = 84, action: @escaping () -> Void) {
        self.isRecording = isRecording
        self.size = size
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            ZStack {
                Circle().strokeBorder(.white.opacity(0.9), lineWidth: 4)
                RoundedRectangle(cornerRadius: isRecording ? size * 0.1 : size * 0.4, style: .continuous)
                    .fill(theme.recording)
                    .frame(width: isRecording ? size * 0.38 : size * 0.78,
                           height: isRecording ? size * 0.38 : size * 0.78)
                    .animation(.spring(duration: 0.35, bounce: 0.3), value: isRecording)
            }
            .frame(width: size, height: size)
            .background {
                if isRecording {
                    Circle()
                        .stroke(theme.recording.opacity(0.6), lineWidth: 3)
                        .phaseAnimator([1.0, 1.35]) { view, scale in
                            view.scaleEffect(scale).opacity(2 - scale * 1.4)
                        } animation: { _ in .easeOut(duration: 1.2) }
                }
            }
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .medium), trigger: isRecording)
        .accessibilityLabel(isRecording ? "Stop recording" : "Start recording")
    }
}

/// "● REC 12:34" badge.
public struct RecordingBadge: View {
    @Environment(\.driveTheme) private var theme
    var elapsed: Double

    public init(elapsed: Double) { self.elapsed = elapsed }

    public var body: some View {
        HStack(spacing: 8) {
            Circle().fill(theme.recording).frame(width: 10, height: 10)
                .phaseAnimator([1.0, 0.3]) { v, o in v.opacity(o) } animation: { _ in .easeInOut(duration: 0.8) }
            Text("REC").font(DriveFont.label(13)).foregroundStyle(theme.recording)
            Text(DriveFormat.duration(elapsed)).font(DriveFont.value(15)).foregroundStyle(theme.textPrimary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .drivePanel(cornerRadius: 18)
    }
}

// MARK: - Alerts (design system v1; driven by the risk engine from M2)

/// Bottom alert: icon + 2–3 words + optional distance.
public struct AlertPill: View {
    @Environment(\.driveTheme) private var theme
    var severity: Severity
    var systemImage: String
    var text: String
    var distance: Double?

    public init(_ text: String, systemImage: String, severity: Severity, distance: Double? = nil) {
        self.text = text
        self.systemImage = systemImage
        self.severity = severity
        self.distance = distance
    }

    public var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage).font(.system(size: 22, weight: .bold))
                .foregroundStyle(theme.color(severity))
            Text(text).font(DriveFont.value(22)).foregroundStyle(theme.textPrimary)
            if let distance {
                Text("· \(Int(distance.rounded())) m").font(DriveFont.value(22)).foregroundStyle(theme.textSecondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .drivePanel(cornerRadius: 26, tint: theme.color(severity))
    }
}

/// Glow along one edge of the screen, on the side of a hazard. Pulses when critical.
public struct EdgeGlow: View {
    public enum Side: Sendable { case left, right, top, bottom }
    @Environment(\.driveTheme) private var theme
    var side: Side
    var severity: Severity

    public init(side: Side, severity: Severity) {
        self.side = side
        self.severity = severity
    }

    public var body: some View {
        let color = theme.color(severity)
        let gradient: LinearGradient = switch side {
        case .left: LinearGradient(colors: [color.opacity(0.75), .clear], startPoint: .leading, endPoint: .trailing)
        case .right: LinearGradient(colors: [color.opacity(0.75), .clear], startPoint: .trailing, endPoint: .leading)
        case .top: LinearGradient(colors: [color.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom)
        case .bottom: LinearGradient(colors: [color.opacity(0.75), .clear], startPoint: .bottom, endPoint: .top)
        }
        GeometryReader { geo in
            let thickness = min(geo.size.width, geo.size.height) * 0.22
            Rectangle().fill(gradient)
                .frame(width: side == .left || side == .right ? thickness : nil,
                       height: side == .top || side == .bottom ? thickness : nil)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: side == .left ? .leading : side == .right ? .trailing
                           : side == .top ? .top : .bottom)
        }
        .allowsHitTesting(false)
        .phaseAnimator(severity == .critical ? [1.0, 0.45] : [1.0]) { v, o in v.opacity(o) } animation: { _ in
            .easeInOut(duration: 0.45)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Previews

#Preview("HUD components — night") {
    ZStack {
        DriveBackdrop()
        VStack(spacing: 24) {
            HStack(spacing: 24) {
                SpeedLimitSign(50)
                SpeedReadout(metersPerSecond: 13.9, limitKmh: 50)
                HeadingReadout(degrees: 23)
                RecordingBadge(elapsed: 754)
            }
            .padding(16)
            .drivePanel()
            HStack {
                StatusChip("GPS ±4 m", systemImage: "location.fill", severity: .ok)
                StatusChip("Fair", systemImage: "thermometer.medium", severity: .caution)
                StatusChip("212 GB", systemImage: "internaldrive")
            }
            HStack(spacing: 30) {
                RecordButton(isRecording: false) {}
                RecordButton(isRecording: true) {}
            }
            AlertPill("Peão à frente", systemImage: "figure.walk", severity: .warning, distance: 18)
        }
    }
    .frame(width: 900, height: 500)
}

#Preview("Severity palette") {
    HStack(spacing: 40) {
        ForEach([DriveTheme.night, DriveTheme.day], id: \.name) { theme in
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Severity.allCases, id: \.self) { s in
                    HStack {
                        RoundedRectangle(cornerRadius: 6).fill(theme.color(s)).frame(width: 40, height: 24)
                        Text(s.label).foregroundStyle(theme.textPrimary)
                    }
                }
            }
            .padding(20)
            .background(theme.background)
            .environment(\.driveTheme, theme)
        }
    }
}
