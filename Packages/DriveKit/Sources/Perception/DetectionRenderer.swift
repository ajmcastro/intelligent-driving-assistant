import CoreGraphics
import CoreText
import CoreVideo
import DriveCore
import Foundation

/// Draws detections onto a BGRA pixel buffer (for annotated review videos made on the Mac).
/// The app draws its own overlay in SwiftUI; this mirrors its colours.
public enum DetectionRenderer {
    /// Colour per class (RGB 0…1), matching `DriveUI.DetectionOverlay`.
    public static func rgb(_ cls: ObjectClass) -> (Double, Double, Double) {
        switch cls {
        case .person: (1.0, 0.72, 0.20)          // amber: vulnerable
        case .bicycle, .motorcycle: (1.0, 0.55, 0.25)
        case .animal: (0.95, 0.45, 0.85)
        case .car: (0.25, 0.85, 0.75)            // teal
        case .bus, .truck, .train: (0.40, 0.70, 1.0)
        case .trafficLight, .stopSign: (0.95, 0.95, 0.95)
        }
    }

    /// Draws boxes and labels in place. `geometry` adds a distance to grounded objects.
    public static func draw(_ detections: [Detection], on pixelBuffer: CVPixelBuffer,
                            geometry: (cameraHeight: Double, pitch: Double, intrinsics: CameraIntrinsics)? = nil) {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else { return }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        let width = CVPixelBufferGetWidth(pixelBuffer), height = CVPixelBufferGetHeight(pixelBuffer)
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pixelBuffer), width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        // Flip so y grows downwards, like our normalised boxes.
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        let W = Double(width), H = Double(height)
        let line = max(2, W / 640)
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, max(14, W / 70), nil)

        for d in detections {
            let (r, g, b) = rgb(d.cls)
            let color = CGColor(srgbRed: r, green: g, blue: b, alpha: 1)
            let rect = CGRect(x: d.x * W, y: d.y * H, width: d.w * W, height: d.h * H)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(line)
            ctx.stroke(rect)

            var text = "\(d.cls.label) \(Int((d.p * 100).rounded()))%"
            if let geo = geometry,
               let dist = d.groundDistance(cameraHeight: geo.cameraHeight, pitch: geo.pitch, intrinsics: geo.intrinsics) {
                text += String(format: " · %.0f m", dist)
            }
            let attr = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
            ])
            let ctLine = CTLineCreateWithAttributedString(attr)
            let bounds = CTLineGetBoundsWithOptions(ctLine, [])
            let pad = 4.0
            let tag = CGRect(x: rect.minX, y: max(0, rect.minY - bounds.height - 2 * pad),
                             width: bounds.width + 2 * pad, height: bounds.height + 2 * pad)
            ctx.setFillColor(color)
            ctx.fill(tag)
            // Text is drawn unflipped.
            ctx.saveGState()
            ctx.translateBy(x: tag.minX + pad, y: tag.maxY - pad + bounds.origin.y)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textPosition = .zero
            CTLineDraw(ctLine, ctx)
            ctx.restoreGState()
        }
    }
}
