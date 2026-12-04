import DriveCore
import SwiftUI

/// Draws the horizon and a centre guide over the camera image, from the camera's pitch and roll.
/// Used to check that the phone is mounted level and looking straight ahead.
///
/// The view is assumed to show the whole camera image, aspect-fill or aspect-fit given by `fill`.
public struct HorizonOverlay: View {
    @Environment(\.driveTheme) private var theme
    var pitch: Double
    var roll: Double
    var intrinsics: CameraIntrinsics
    var fill: Bool
    var showDistanceMarks: Bool
    var cameraHeight: Double

    public init(pitch: Double, roll: Double, intrinsics: CameraIntrinsics, fill: Bool = true,
                showDistanceMarks: Bool = false, cameraHeight: Double = 1.3) {
        self.pitch = pitch
        self.roll = roll
        self.intrinsics = intrinsics
        self.fill = fill
        self.showDistanceMarks = showDistanceMarks
        self.cameraHeight = cameraHeight
    }

    public var body: some View {
        Canvas { ctx, size in
            let k = intrinsics
            let sx = size.width / Double(k.width), sy = size.height / Double(k.height)
            let scale = fill ? max(sx, sy) : min(sx, sy)
            let ox = (size.width - Double(k.width) * scale) / 2
            let oy = (size.height - Double(k.height) * scale) / 2
            func toView(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: ox + x * scale, y: oy + y * scale) }
            // Draw only over the image itself, never on letterbox bars.
            ctx.clip(to: Path(CGRect(x: ox, y: oy, width: Double(k.width) * scale, height: Double(k.height) * scale)))

            // Horizon line, rotated by roll around the point where it crosses the centre column.
            let hy = Geometry.horizonRow(pitch: pitch, intrinsics: k)
            let centre = toView(k.cx, hy)
            let half = size.width
            let dx = cos(roll) * half, dy = sin(roll) * half
            var horizon = Path()
            horizon.move(to: CGPoint(x: centre.x - dx, y: centre.y - dy))
            horizon.addLine(to: CGPoint(x: centre.x + dx, y: centre.y + dy))
            let levelOK = abs(roll) < 1.5 * .pi / 180
            ctx.stroke(horizon, with: .color((levelOK ? theme.accent : theme.caution).opacity(0.9)),
                       style: StrokeStyle(lineWidth: 2, dash: [14, 8]))

            // Centre cross.
            let c = toView(k.cx, k.cy)
            var cross = Path()
            cross.move(to: CGPoint(x: c.x - 18, y: c.y)); cross.addLine(to: CGPoint(x: c.x + 18, y: c.y))
            cross.move(to: CGPoint(x: c.x, y: c.y - 18)); cross.addLine(to: CGPoint(x: c.x, y: c.y + 18))
            ctx.stroke(cross, with: .color(.white.opacity(0.8)), lineWidth: 1.5)

            // Distance marks on the road (ignoring roll): where 10, 20 and 40 m fall.
            if showDistanceMarks {
                for d in [10.0, 20, 40] {
                    let angle = atan(cameraHeight / d) - pitch
                    let row = k.cy + k.fy * tan(angle)
                    let p = toView(k.cx, row)
                    let w = 60 * 20 / d + 30
                    var mark = Path()
                    mark.move(to: CGPoint(x: p.x - w, y: p.y)); mark.addLine(to: CGPoint(x: p.x + w, y: p.y))
                    ctx.stroke(mark, with: .color(.white.opacity(0.55)), lineWidth: 1.5)
                    ctx.draw(Text("\(Int(d)) m").font(DriveFont.label(11)).foregroundStyle(.white.opacity(0.8)),
                             at: CGPoint(x: p.x + w + 22, y: p.y))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

#Preview("Horizon overlay") {
    let k = CameraIntrinsics.fromHorizontalFOV(degrees: 68, width: 1920, height: 1080)
    return ZStack {
        LinearGradient(colors: [.blue.opacity(0.6), .gray], startPoint: .top, endPoint: .bottom)
        HorizonOverlay(pitch: 0.03, roll: 0.02, intrinsics: k, showDistanceMarks: true, cameraHeight: 1.35)
    }
    .frame(width: 800, height: 450)
}
