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
            func project(_ x: Double, _ y: Double, _ z: Double) -> CGPoint? {
                Geometry.project(x: x, y: y, z: z, pitch: s.pitch, roll: s.roll, intrinsics: k).map { fit.point($0.x, $0.y) }
            }

            drawPath(&ctx, project: project)

            let objects = s.objects.filter { $0.cls.isGrounded }
                .sorted { $0.distance < $1.distance }
                .prefix(maxObjects)
                .reversed()  // far first, so near boxes and tags end up on top
            for o in objects {
                drawBox(&ctx, o, project: project, size: size)
            }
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
