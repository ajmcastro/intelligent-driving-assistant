import DriveCore
import SwiftUI

/// A Portuguese road sign drawn small and crisp (vector shapes, no images), for the HUD.
public struct SignIcon: View {
    var cls: SignClass
    var size: CGFloat

    public init(_ cls: SignClass, size: CGFloat = 40) {
        self.cls = cls
        self.size = size
    }

    static let red = Color(red: 0.84, green: 0.07, blue: 0.10)
    static let blue = Color(red: 0.0, green: 0.32, blue: 0.63)

    public var body: some View {
        Group {
            if let v = cls.speedLimit {
                SpeedLimitSign(v, size: size)
            } else {
                switch cls {
                case .stop:
                    ZStack {
                        Octagon().fill(.white)
                        Octagon().inset(by: size * 0.05).fill(Self.red)
                        Text("STOP").font(.system(size: size * 0.26, weight: .heavy)).foregroundStyle(.white)
                    }
                case .yield:
                    ZStack {
                        Triangle(pointingDown: true).fill(Self.red)
                        Triangle(pointingDown: true).inset(by: size * 0.14).fill(.white)
                    }
                case .noEntry:
                    ZStack {
                        Circle().fill(Self.red)
                        Capsule().fill(.white).frame(width: size * 0.66, height: size * 0.16)
                    }
                case .endSpeedLimit, .endAllRestrictions, .endNoOvertaking:
                    ZStack {
                        Circle().fill(.white)
                        Circle().strokeBorder(.gray, lineWidth: 1)
                        Rectangle().fill(.gray.opacity(0.9)).frame(width: size * 0.1, height: size * 0.9).rotationEffect(.degrees(45))
                    }
                case .noOvertaking:
                    ZStack {
                        Circle().fill(.white)
                        Circle().strokeBorder(Self.red, lineWidth: size * 0.12)
                        Image(systemName: "car.side.fill").font(.system(size: size * 0.32)).foregroundStyle(.black)
                    }
                case .priorityRoad, .endPriorityRoad:
                    ZStack {
                        Diamond().fill(.white)
                        Diamond().inset(by: size * 0.17).fill(Color(red: 0.98, green: 0.75, blue: 0.0))
                        if cls == .endPriorityRoad {
                            Rectangle().fill(.black.opacity(0.7)).frame(width: size * 0.08, height: size * 0.7)
                                .rotationEffect(.degrees(45))
                        }
                    }
                case .roundabout:
                    ZStack {
                        Circle().fill(Self.blue)
                        Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: size * 0.5, weight: .bold))
                            .foregroundStyle(.white)
                    }
                case .pedestrianCrossing:
                    ZStack {
                        RoundedRectangle(cornerRadius: size * 0.1).fill(Self.blue)
                        Triangle(pointingDown: false).fill(.white).padding(size * 0.1)
                        Image(systemName: "figure.walk").font(.system(size: size * 0.36, weight: .bold)).foregroundStyle(.black)
                            .offset(y: size * 0.06)
                    }
                case .townEntry, .townExit:
                    ZStack {
                        RoundedRectangle(cornerRadius: size * 0.05).fill(.white)
                        RoundedRectangle(cornerRadius: size * 0.05).strokeBorder(.black, lineWidth: size * 0.05)
                        Image(systemName: "building.2.fill").font(.system(size: size * 0.24)).foregroundStyle(.black)
                        if cls == .townExit { bar(width: size * 1.05) }
                    }
                    .frame(width: size, height: size * 0.5)
                case .motorway, .endMotorway, .expressway, .endExpressway:
                    ZStack {
                        RoundedRectangle(cornerRadius: size * 0.12).fill(Self.blue)
                        RoundedRectangle(cornerRadius: size * 0.09).strokeBorder(.white, lineWidth: size * 0.04)
                            .padding(size * 0.06)
                        Image(systemName: cls == .motorway || cls == .endMotorway ? "road.lanes" : "car.fill")
                            .font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(.white)
                        if cls == .endMotorway || cls == .endExpressway { bar(width: size * 1.25) }
                    }
                default:
                    warning(symbol)
                }
            }
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        .accessibilityLabel(cls.text)
    }

    /// The red diagonal of "end of" panels.
    private func bar(width: CGFloat) -> some View {
        Capsule().fill(Self.red).frame(width: width, height: size * 0.09).rotationEffect(.degrees(-30))
    }

    private var symbol: String {
        switch cls {
        case .children: "figure.2.and.child.holdinghands"
        case .trafficSignalsAhead: "light.beacon.max"
        case .roadWorks: "hammer.fill"
        default: "exclamationmark"
        }
    }

    private func warning(_ symbol: String) -> some View {
        ZStack {
            Triangle(pointingDown: false).fill(Self.red)
            Triangle(pointingDown: false).inset(by: size * 0.13).fill(.white)
            Image(systemName: symbol).font(.system(size: size * 0.3, weight: .bold)).foregroundStyle(.black)
                .offset(y: size * 0.1)
        }
    }
}

struct Triangle: InsettableShape {
    var pointingDown: Bool
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset * 0.9)
        var p = Path()
        if pointingDown {
            p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.07))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.07))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        } else {
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - r.height * 0.07))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY - r.height * 0.07))
        }
        p.closeSubpath()
        return p
    }

    func inset(by amount: CGFloat) -> Triangle { var t = self; t.inset += amount; return t }
}

struct Octagon: InsettableShape {
    var inset: CGFloat = 0
    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        let c = CGPoint(x: r.midX, y: r.midY), rad = min(r.width, r.height) / 2 / cos(.pi / 8)
        var p = Path()
        for k in 0..<8 {
            let a = Double.pi / 8 + Double(k) * .pi / 4
            let pt = CGPoint(x: c.x + rad * cos(a) * cos(.pi / 8), y: c.y + rad * sin(a) * cos(.pi / 8))
            if k == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }

    func inset(by amount: CGFloat) -> Octagon { var o = self; o.inset += amount; return o }
}

struct Diamond: InsettableShape {
    var inset: CGFloat = 0
    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.midY))
        p.closeSubpath()
        return p
    }

    func inset(by amount: CGFloat) -> Diamond { var d = self; d.inset += amount; return d }
}

/// The current speed limit, large, next to the speed. Over the limit it pulses in the alert
/// colour; unknown shows a dash.
public struct SpeedLimitBadge: View {
    @Environment(\.driveTheme) private var theme
    var limit: Int?
    var speeding: Severity?
    var assumed: Bool
    var size: CGFloat

    /// - Parameter assumed: the limit is the road type's default (no sign read): drawn dimmer with
    ///   a small "?" so it reads as a best guess.
    public init(limit: Int?, speeding: Severity? = nil, assumed: Bool = false, size: CGFloat = 56) {
        self.limit = limit
        self.speeding = speeding
        self.assumed = assumed
        self.size = size
    }

    public var body: some View {
        SpeedLimitSign(limit, size: size)
            .opacity(limit == nil ? 0.45 : assumed ? 0.7 : 1)
            .overlay(alignment: .bottomTrailing) {
                if assumed, limit != nil {
                    Text("?").font(.system(size: size * 0.24, weight: .heavy)).foregroundStyle(.white)
                        .frame(width: size * 0.34, height: size * 0.34)
                        .background(Circle().fill(.black.opacity(0.75)))
                        .offset(x: size * 0.06, y: size * 0.06)
                        .accessibilityLabel("assumed")
                }
            }
            .background {
                if let s = speeding {
                    Circle().fill(theme.color(s).opacity(0.55)).blur(radius: 10)
                        .phaseAnimator([0.9, 1.25]) { v, scale in v.scaleEffect(scale) } animation: { _ in .easeInOut(duration: 0.6) }
                }
            }
            .contentTransition(.numericText())
            .animation(.spring(duration: 0.4, bounce: 0.35), value: limit)
    }
}

/// Recently read signs, newest first, each popping in with a spring as it is confirmed: the
/// "dock" the AR sign tags fly to (docs/09-ui-ux.md §9.4).
public struct SignDock: View {
    var signs: [RoadScene.Sign]
    var size: CGFloat
    var maxCount: Int

    public init(signs: [RoadScene.Sign], size: CGFloat = 40, maxCount: Int = 3) {
        self.signs = signs
        self.size = size
        self.maxCount = maxCount
    }

    public var body: some View {
        let shown = Array(signs.filter { $0.cls.isShown && $0.cls.speedLimit == nil }.prefix(maxCount))
        HStack(spacing: 8) {
            ForEach(shown) { s in
                VStack(spacing: 2) {
                    SignIcon(s.cls, size: size)
                    if let d = s.distance, s.box != nil {
                        Text("\(Int(d.rounded())) m").font(DriveFont.label(10)).monospacedDigit().foregroundStyle(.white.opacity(0.85))
                    }
                }
                .transition(.asymmetric(insertion: .scale(scale: 2.2, anchor: .topTrailing).combined(with: .opacity),
                                        removal: .scale(scale: 0.6).combined(with: .opacity)))
            }
        }
        .animation(.spring(duration: 0.5, bounce: 0.3), value: shown.map(\.id))
    }
}

/// A small three-lamp light showing the state of the traffic light ahead.
public struct LightIndicator: View {
    var state: LightState
    var distance: Double?
    var arrow: LightArrow?

    public init(_ state: LightState, distance: Double? = nil, arrow: LightArrow? = nil) {
        self.arrow = arrow
        self.state = state
        self.distance = distance
    }

    public var body: some View {
        HStack(spacing: 8) {
            VStack(spacing: 3) {
                lamp(.red, Self.red)
                lamp(.yellow, Self.yellow)
                lamp(.green, Self.green)
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.8)))
            VStack(alignment: .leading, spacing: 2) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 15, weight: .heavy)).foregroundStyle(colour)
                }
                if let d = distance {
                    Text("\(Int(d.rounded())) m").font(DriveFont.label(12)).monospacedDigit().foregroundStyle(.white)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Semáforo \(state.text) \(arrow?.text ?? "")")
    }

    private static let red = Color(red: 1, green: 0.2, blue: 0.15)
    private static let yellow = Color(red: 1, green: 0.78, blue: 0.1)
    private static let green = Color(red: 0.2, green: 0.95, blue: 0.5)

    private var colour: Color {
        switch state {
        case .red: Self.red
        case .yellow: Self.yellow
        case .green: Self.green
        case .off: .white
        }
    }

    /// SF Symbol for the arrow; a plain light shows none.
    private var symbol: String? {
        switch arrow {
        case .left: "arrow.left"
        case .right: "arrow.right"
        case .straight: "arrow.up"
        case .straightLeft: "arrow.up.left"
        case .straightRight: "arrow.up.right"
        case .circle, nil: nil
        }
    }

    private func lamp(_ s: LightState, _ c: Color) -> some View {
        Circle().fill(state == s ? c : c.opacity(0.18)).frame(width: 10, height: 10)
            .shadow(color: state == s ? c : .clear, radius: 4)
    }
}

#Preview("Road signs") {
    VStack(spacing: 20) {
        HStack(spacing: 12) {
            ForEach(SignClass.allCases, id: \.self) { SignIcon($0, size: 36) }
        }
        HStack(spacing: 30) {
            SpeedLimitBadge(limit: 50, speeding: .warning)
            SpeedLimitBadge(limit: nil)
            SpeedLimitBadge(limit: 50, assumed: true)
            SignDock(signs: RoadScene.preview.signs)
            LightIndicator(.red, distance: 42)
            LightIndicator(.green, distance: 42, arrow: .straight)
        }
    }
    .padding(30)
    .background(Color(white: 0.12))
    .environment(\.driveTheme, .night)
}

/// The light ahead and recently read signs, under the speed panel. Hidden when there is nothing.
public struct RoadStrip: View {
    var scene: RoadScene?

    public init(scene: RoadScene?) {
        self.scene = scene
    }

    public var body: some View {
        let s = scene
        let hasSigns = s?.signs.contains { $0.cls.isShown && $0.cls.speedLimit == nil } ?? false
        if let s, s.light != nil || hasSigns {
            HStack(spacing: 12) {
                if let light = s.light, light != .off {
                    LightIndicator(light, distance: s.lightDistance, arrow: s.lightArrow)
                        .transition(.scale.combined(with: .opacity))
                }
                SignDock(signs: s.signs, size: 36)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .drivePanel(cornerRadius: 18)
            .animation(.spring(duration: 0.4), value: s.light)
        }
    }
}
