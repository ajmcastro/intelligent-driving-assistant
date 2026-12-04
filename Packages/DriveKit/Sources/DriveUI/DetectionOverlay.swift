import DriveCore
import SwiftUI

/// AR view v1: detected objects drawn *in* the scene rather than as flat boxes.
///
/// - Road users get a footprint on the road (an ellipse squashed by perspective, so it lies flat
///   on the ground at their feet), corner brackets, and a tag with the class and distance.
/// - Traffic lights and stop signs get a light outline and a small tag.
/// - Colours follow the design system: vulnerable road users in caution amber, vehicles in the
///   accent teal, large vehicles in info blue.
///
/// Distance comes from where the object touches the road (flat-road geometry, `Geometry`), so it
/// is rough beyond ~40 m and wrong on hills; M2 adds tracking and better ranging.
public struct DetectionOverlay: View {
    @Environment(\.driveTheme) private var theme
    var frame: DetectionFrame?
    var intrinsics: CameraIntrinsics
    var cameraHeight: Double
    var pitch: Double
    var fill: Bool
    var dimmed: Bool
    var maxObjects: Int

    /// - Parameters:
    ///   - frame: latest detections; nil draws nothing.
    ///   - intrinsics: of the analysed image (sets its size).
    ///   - dimmed: draw faintly (e.g. results that are getting old).
    public init(frame: DetectionFrame?, intrinsics: CameraIntrinsics, cameraHeight: Double, pitch: Double,
                fill: Bool = true, dimmed: Bool = false, maxObjects: Int = 30) {
        self.frame = frame
        self.intrinsics = intrinsics
        self.cameraHeight = cameraHeight
        self.pitch = pitch
        self.fill = fill
        self.dimmed = dimmed
        self.maxObjects = maxObjects
    }

    public func color(_ cls: ObjectClass) -> Color {
        switch cls {
        case .person, .bicycle, .motorcycle, .animal: theme.caution
        case .car: theme.accent
        case .bus, .truck, .train: theme.info
        case .trafficLight, .stopSign: .white
        }
    }

    public var body: some View {
        Canvas { ctx, size in
            guard let frame else { return }
            let k = intrinsics
            let fit = ImageFit(imageWidth: k.width, imageHeight: k.height, in: size, fill: fill)
            ctx.clip(to: Path(fit.imageRect))
            if dimmed { ctx.opacity = 0.35 }

            // Nearest first, so the most relevant objects survive the cap; then draw far → near so
            // near tags end up on top.
            let items = frame.det.map { d in (d, d.groundDistance(cameraHeight: cameraHeight, pitch: pitch, intrinsics: k)) }
                .sorted { ($0.1 ?? 1e9) < ($1.1 ?? 1e9) }
                .prefix(maxObjects)
                .reversed()

            for (d, distance) in items {
                let c = color(d.cls)
                let a = fit.point(normalized: d.x, d.y)
                let b = fit.point(normalized: d.x + d.w, d.y + d.h)
                let rect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
                let strength = 0.55 + 0.45 * min(1, max(0, (d.p - 0.3) / 0.5))

                if d.cls.isGrounded {
                    drawFootprint(&ctx, d: d, rect: rect, color: c, strength: strength)
                    drawBrackets(&ctx, rect: rect, color: c.opacity(0.9 * strength))
                } else {
                    ctx.stroke(Path(roundedRect: rect, cornerRadius: 4), with: .color(c.opacity(0.6 * strength)),
                               lineWidth: 1.2)
                }
                var text = d.cls.label
                if let distance, distance < 150 { text += " · \(Int(distance.rounded())) m" }
                drawTag(&ctx, text: text, above: rect, color: c, in: size, small: !d.cls.isGrounded)
            }
        }
        .allowsHitTesting(false)
    }

    /// A flat ellipse on the road under the object: a circle on the ground seen from above at angle
    /// θ looks squashed by sin θ.
    private func drawFootprint(_ ctx: inout GraphicsContext, d: Detection, rect: CGRect, color: Color, strength: Double) {
        let footRow = (d.y + d.h) * Double(intrinsics.height)
        let theta = pitch + atan((footRow - intrinsics.cy) / intrinsics.fy)
        guard theta > 0 else { return }
        let w = rect.width * 1.1
        let h = max(4, w * min(0.5, max(0.06, sin(theta))))
        let ellipse = CGRect(x: rect.midX - w / 2, y: rect.maxY - h / 2, width: w, height: h)
        ctx.fill(Path(ellipseIn: ellipse), with: .radialGradient(
            Gradient(colors: [color.opacity(0.45 * strength), color.opacity(0.05)]),
            center: CGPoint(x: ellipse.midX, y: ellipse.midY), startRadius: 0, endRadius: w / 2))
        ctx.stroke(Path(ellipseIn: ellipse), with: .color(color.opacity(0.85 * strength)), lineWidth: 1.5)
    }

    /// Corner brackets instead of a full box: lighter, and the road shows through.
    private func drawBrackets(_ ctx: inout GraphicsContext, rect: CGRect, color: Color) {
        let l = max(6, min(rect.width, rect.height) * 0.22)
        var p = Path()
        for (x, y, dx, dy) in [(rect.minX, rect.minY, 1.0, 1.0), (rect.maxX, rect.minY, -1.0, 1.0),
                               (rect.minX, rect.maxY, 1.0, -1.0), (rect.maxX, rect.maxY, -1.0, -1.0)] {
            p.move(to: CGPoint(x: x + dx * l, y: y))
            p.addLine(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x, y: y + dy * l))
        }
        ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
    }

    /// Dark capsule with a coloured dot and the label, above the object (kept on screen).
    private func drawTag(_ ctx: inout GraphicsContext, text: String, above rect: CGRect, color: Color, in size: CGSize,
                         small: Bool) {
        let label = ctx.resolve(Text(text).font(DriveFont.label(small ? 10 : 12)).foregroundStyle(.white))
        let ts = label.measure(in: CGSize(width: 400, height: 40))
        let dot: CGFloat = small ? 6 : 7
        let padH: CGFloat = 8, padV: CGFloat = 4
        let w = ts.width + dot + 6 + 2 * padH, h = ts.height + 2 * padV
        var x = rect.midX - w / 2
        var y = rect.minY - h - 4
        x = min(max(4, x), size.width - w - 4)
        y = min(max(4, y), size.height - h - 4)
        let tag = CGRect(x: x, y: y, width: w, height: h)
        ctx.fill(Path(roundedRect: tag, cornerRadius: h / 2), with: .color(.black.opacity(0.55)))
        ctx.stroke(Path(roundedRect: tag, cornerRadius: h / 2), with: .color(color.opacity(0.7)), lineWidth: 1)
        ctx.fill(Path(ellipseIn: CGRect(x: x + padH, y: tag.midY - dot / 2, width: dot, height: dot)), with: .color(color))
        ctx.draw(label, at: CGPoint(x: x + padH + dot + 6, y: tag.midY), anchor: .leading)
    }
}

#Preview("Detection overlay") {
    let k = CameraIntrinsics.fromHorizontalFOV(degrees: 68, width: 1920, height: 1080)
    let frame = DetectionFrame(t: 0, det: [
        Detection(cls: .car, p: 0.92, x: 0.42, y: 0.50, w: 0.13, h: 0.11),
        Detection(cls: .car, p: 0.8, x: 0.62, y: 0.50, w: 0.06, h: 0.05),
        Detection(cls: .person, p: 0.85, x: 0.15, y: 0.42, w: 0.03, h: 0.12),
        Detection(cls: .truck, p: 0.7, x: 0.70, y: 0.42, w: 0.12, h: 0.12),
        Detection(cls: .trafficLight, p: 0.6, x: 0.55, y: 0.2, w: 0.012, h: 0.04),
    ])
    return ZStack {
        LinearGradient(colors: [.blue.opacity(0.5), .gray, .black], startPoint: .top, endPoint: .bottom)
        DetectionOverlay(frame: frame, intrinsics: k, cameraHeight: 1.35, pitch: 0.02)
    }
    .frame(width: 900, height: 506)
}
