import SwiftUI

extension View {
    /// Liquid Glass panel: the road (or video) shows through, text stays readable.
    public func drivePanel(cornerRadius: CGFloat = DriveMetrics.radius, tint: Color? = nil,
                           interactive: Bool = false) -> some View {
        modifier(DrivePanelModifier(cornerRadius: cornerRadius, tint: tint, interactive: interactive))
    }
}

struct DrivePanelModifier: ViewModifier {
    var cornerRadius: CGFloat
    var tint: Color?
    var interactive: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        // A light dark scrim keeps secondary text readable over bright video (sky, sunlit road).
        content
            .background(shape.fill(.black.opacity(0.28)))
            .glassEffect(glass, in: shape)
    }

    private var glass: Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint.opacity(0.35)) }
        if interactive { g = g.interactive() }
        return g
    }
}

/// Dark, slightly blue gradient used behind parked screens and the 3D hero.
public struct DriveBackdrop: View {
    @Environment(\.driveTheme) private var theme

    public init() {}

    public var body: some View {
        ZStack {
            theme.background
            RadialGradient(colors: [theme.accent.opacity(0.18), .clear], center: .init(x: 0.25, y: 0.1),
                           startRadius: 10, endRadius: 600)
            RadialGradient(colors: [theme.info.opacity(0.14), .clear], center: .init(x: 0.9, y: 0.95),
                           startRadius: 10, endRadius: 520)
        }
        .ignoresSafeArea()
    }
}
