import DriveCore
import SwiftUI

/// AR view v2: the ego path painted on the road and each road user as a 3D box standing on it,
/// projected with the real camera's intrinsics, height, pitch and roll, so they line up with the
/// video (docs/09-ui-ux.md §9.3 A).
///
/// Boxes are placed from the world model's distance and lateral position, not from the detector's
/// image box: when a box doesn't sit on its car, the distance estimate is off, which makes this
/// view a direct visual check of the ranging.
public struct WorldOverlay: View {
    @Environment(\.driveTheme) private var theme
    var scene: RoadScene
    var intrinsics: CameraIntrinsics
    var fill: Bool
    var maxObjects: Int

    public init(scene: RoadScene, intrinsics: CameraIntrinsics, fill: Bool = true, maxObjects: Int = 30) {
        self.scene = scene
        self.intrinsics = intrinsics
        self.fill = fill
        self.maxObjects = maxObjects
    }

    public var body: some View {
        Canvas { ctx, size in
            let k = intrinsics
            let fit = ImageFit(imageWidth: k.width, imageHeight: k.height, in: size, fill: fill)
            ctx.clip(to: Path(fit.imageRect))
            let s = scene
            let ahead = k.turned(by: s.heading)
            func project(_ x: Double, _ y: Double, _ z: Double) -> CGPoint? {
                Geometry.project(x: x, y: y, z: z, pitch: s.pitch, roll: s.roll, intrinsics: ahead).map { fit.point($0.x, $0.y) }
            }

            drawLanes(&ctx, project: project)
            drawMarkings(&ctx, project: project)
            drawPath(&ctx, project: project)

            let objects = s.objects.filter { $0.cls.isGrounded }
                .sorted { $0.distance < $1.distance }
                .prefix(maxObjects)
                .reversed()  // far first, so near boxes and tags end up on top
            for o in objects {
                drawBox(&ctx, o, project: project, size: size)
            }
            drawSigns(&ctx, fit: fit, size: size)
        }
        .allowsHitTesting(false)
    }

    // MARK: - Ego path

    private func drawPath(_ ctx: inout GraphicsContext, project: (Double, Double, Double) -> CGPoint?) {
        let s = scene
        let h = s.cameraHeight
        // The ribbon stops at the car being followed.
        let end = min(s.lead.map { $0.distance } ?? 45, 45)
        guard end > 4 else { return }
        var left: [CGPoint] = [], right: [CGPoint] = []
        var z = 3.0
        while z <= end {
            let c = s.pathCentre(at: z)
            if let l = project(c - s.pathHalfWidth, h, z), let r = project(c + s.pathHalfWidth, h, z) {
                left.append(l)
                right.append(r)
            }
            z += z < 15 ? 1 : 2.5
        }
        guard left.count > 1, let nearL = left.first, let farL = left.last else { return }
        let color = s.pathSeverity.map { theme.color($0) } ?? theme.accent
        var ribbon = Path()
        ribbon.addLines(left)
        ribbon.addLines(right.reversed())
        ribbon.closeSubpath()
        ctx.fill(ribbon, with: .linearGradient(
            Gradient(colors: [color.opacity(0.32), color.opacity(0.04)]),
            startPoint: nearL, endPoint: farL))
        for edge in [left, right] {
            var p = Path()
            p.addLines(edge)
            ctx.stroke(p, with: .linearGradient(Gradient(colors: [color.opacity(0.9), color.opacity(0.1)]),
                                                startPoint: nearL, endPoint: farL),
                       style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
    }

    // MARK: - Lanes and signs (M3)

    /// Lane lines painted over the real ones: the ego lane's lines bright, others faint, a line
    /// being crossed in the alert colour.
    private func drawLanes(_ ctx: inout GraphicsContext, project: (Double, Double, Double) -> CGPoint?) {
        let h = scene.cameraHeight
        for lane in scene.lanes.reversed() {
            var pts: [CGPoint] = []
            var z = max(3, lane.zMin)
            while z <= min(lane.zMax, 50) {
                if let p = project(lane.x(at: z), h, z) { pts.append(p) }
                z += z < 15 ? 1 : 2.5
            }
            guard pts.count > 1, let near = pts.first, let far = pts.last else { continue }
            let ego = lane.kind != .other
            let color = lane.severity.map { theme.color($0) } ?? (ego ? Color.white : Color.white.opacity(0.5))
            var path = Path()
            path.addLines(pts)
            if let s = lane.severity, s >= .caution {
                ctx.stroke(path, with: .color(color.opacity(0.35)), style: StrokeStyle(lineWidth: 14, lineCap: .round))
            }
            ctx.stroke(path, with: .linearGradient(Gradient(colors: [color.opacity(ego ? 0.85 : 0.4), color.opacity(0.05)]),
                                                   startPoint: near, endPoint: far),
                       style: StrokeStyle(lineWidth: ego ? 5 : 3, lineCap: .round))
        }
    }

    /// Crossings as a band of soft white bars on the road, stop lines as a bar across the lane,
    /// in the alert colour when an alert is about them.
    private func drawMarkings(_ ctx: inout GraphicsContext, project: (Double, Double, Double) -> CGPoint?) {
        let h = scene.cameraHeight
        func quad(_ x0: Double, _ x1: Double, _ z0: Double, _ z1: Double) -> Path? {
            guard let a = project(x0, h, z0), let b = project(x1, h, z0), let c = project(x1, h, z1),
                  let d = project(x0, h, z1) else { return nil }
            var p = Path()
            p.addLines([a, b, c, d])
            p.closeSubpath()
            return p
        }
        for m in scene.markings.reversed() where m.near + m.depth > 3 && m.near < 60 {
            let z0 = max(3, m.near), z1 = max(z0 + 0.3, m.near + m.depth)
            let color = m.severity.map { theme.color($0) } ?? .white
            switch m.kind {
            case .crossing:
                if let band = quad(m.left, m.right, z0, z1) {
                    ctx.fill(band, with: .color(color.opacity(0.10)))
                    ctx.stroke(band, with: .color(color.opacity(0.55)), lineWidth: 1.5)
                }
                // Bars 50 cm wide every metre, like the paint.
                var x = (m.left.rounded(.up) + 0.25)
                while x + 0.5 <= m.right {
                    if let bar = quad(x, x + 0.5, z0, z1) { ctx.fill(bar, with: .color(color.opacity(0.35))) }
                    x += 1
                }
            case .stopLine:
                if let bar = quad(m.left, m.right, z0, z1) {
                    if m.severity != nil { ctx.fill(bar, with: .color(color.opacity(0.35))) }
                    ctx.fill(bar, with: .color(color.opacity(0.8)))
                }
            }
        }
    }

    /// A ring around each sign read in this frame, with its name and distance.
    private func drawSigns(_ ctx: inout GraphicsContext, fit: ImageFit, size: CGSize) {
        let k = intrinsics
        for sign in scene.signs where sign.cls.isShown {
            guard let b = sign.box else { continue }
            let tl = fit.point(b.minX * Double(k.width), b.minY * Double(k.height))
            let br = fit.point(b.maxX * Double(k.width), b.maxY * Double(k.height))
            let r = max(br.x - tl.x, br.y - tl.y) / 2 + 6
            let c = CGPoint(x: (tl.x + br.x) / 2, y: (tl.y + br.y) / 2)
            let ring = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            ctx.stroke(ring, with: .color(theme.accent), lineWidth: 2.5)
            var text = sign.cls.text
            if let d = sign.distance { text += " · \(Int(d.rounded())) m" }
            let label = ctx.resolve(Text(text).font(DriveFont.label(12)).monospacedDigit().foregroundStyle(.white))
            let ts = label.measure(in: CGSize(width: 300, height: 40))
            let w = ts.width + 16, hgt = ts.height + 8
            let x = min(max(4, c.x - w / 2), size.width - w - 4), y = max(4, c.y - r - hgt - 4)
            let tag = CGRect(x: x, y: y, width: w, height: hgt)
            ctx.fill(Path(roundedRect: tag, cornerRadius: hgt / 2), with: .color(.black.opacity(0.6)))
            ctx.stroke(Path(roundedRect: tag, cornerRadius: hgt / 2), with: .color(theme.accent.opacity(0.8)), lineWidth: 1)
            ctx.draw(label, at: CGPoint(x: tag.midX, y: tag.midY), anchor: .center)
        }
    }

    // MARK: - Objects

    private func drawBox(_ ctx: inout GraphicsContext, _ o: RoadScene.Object,
                         project: (Double, Double, Double) -> CGPoint?, size: CGSize) {
        let h = scene.cameraHeight
        let dims = o.cls.typicalSize
        let x0 = o.lateral - o.halfWidth, x1 = o.lateral + o.halfWidth
        let z0 = o.distance, z1 = o.distance + min(dims.length, 6)  // keep long vehicles readable
        let top = h - dims.height
        guard let a = project(x0, h, z0), let b = project(x1, h, z0), let c = project(x1, h, z1),
              let d = project(x0, h, z1), let at = project(x0, top, z0), let bt = project(x1, top, z0),
              let ct = project(x1, top, z1), let dt = project(x0, top, z1) else { return }
        let color = theme.color(for: o)
        let alpha = o.coasting ? 0.45 : 1.0
        let alerted = (o.severity ?? .neutral) >= .caution

        // Footprint on the road.
        var foot = Path()
        foot.addLines([a, b, c, d])
        foot.closeSubpath()
        ctx.fill(foot, with: .color(color.opacity((alerted ? 0.45 : 0.28) * alpha)))

        // Far edges faint, near face strong: reads as a solid standing on the road.
        var far = Path()
        far.addLines([d, dt, ct, c])
        far.move(to: dt); far.addLine(to: at)
        far.move(to: ct); far.addLine(to: bt)
        ctx.stroke(far, with: .color(color.opacity(0.35 * alpha)), lineWidth: 1.2)
        var near = Path()
        near.addLines([a, at, bt, b])
        near.closeSubpath()
        ctx.fill(near, with: .color(color.opacity((alerted ? 0.22 : 0.10) * alpha)))
        ctx.stroke(near, with: .color(color.opacity(0.95 * alpha)),
                   style: StrokeStyle(lineWidth: alerted ? 3 : 2, lineJoin: .round))

        drawTag(&ctx, o, color: color, above: CGPoint(x: (at.x + bt.x) / 2, y: min(at.y, bt.y)), size: size)
    }

    private func drawTag(_ ctx: inout GraphicsContext, _ o: RoadScene.Object, color: Color, above p: CGPoint,
                         size: CGSize) {
        var parts = ["\(o.cls.label) · \(Int(o.distance.rounded())) m"]
        if -o.rangeRate > 1 { parts.append("▼\(Int((-o.rangeRate * 3.6).rounded()))") }
        if let ttc = o.ttc, ttc < 5 { parts.append(String(format: "%.1f s", ttc)) }
        let label = ctx.resolve(Text(parts.joined(separator: "  ")).font(DriveFont.label(12)).monospacedDigit()
            .foregroundStyle(.white))
        let ts = label.measure(in: CGSize(width: 400, height: 40))
        let dot: CGFloat = 7, padH: CGFloat = 8, padV: CGFloat = 4
        let w = ts.width + dot + 6 + 2 * padH, h = ts.height + 2 * padV
        let x = min(max(4, p.x - w / 2), size.width - w - 4)
        let y = min(max(4, p.y - h - 6), size.height - h - 4)
        let tag = CGRect(x: x, y: y, width: w, height: h)
        ctx.fill(Path(roundedRect: tag, cornerRadius: h / 2), with: .color(.black.opacity(0.6)))
        ctx.stroke(Path(roundedRect: tag, cornerRadius: h / 2), with: .color(color.opacity(0.8)), lineWidth: 1)
        ctx.fill(Path(ellipseIn: CGRect(x: x + padH, y: tag.midY - dot / 2, width: dot, height: dot)), with: .color(color))
        ctx.draw(label, at: CGPoint(x: x + padH + dot + 6, y: tag.midY), anchor: .leading)
    }
}

#Preview("World overlay") {
    let k = CameraIntrinsics.fromHorizontalFOV(degrees: 68, width: 1920, height: 1080)
    return ZStack {
        LinearGradient(colors: [.blue.opacity(0.5), .gray, .black], startPoint: .top, endPoint: .bottom)
        WorldOverlay(scene: .preview, intrinsics: k)
    }
    .frame(width: 900, height: 506)
    .environment(\.driveTheme, .night)
}
