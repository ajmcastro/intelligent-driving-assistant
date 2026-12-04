import CoreGraphics

/// Where a camera image sits inside a view, for drawing overlays on top of it.
/// `fill` = aspect-fill (live preview, edges cropped); otherwise aspect-fit (replay, letterboxed).
public struct ImageFit: Sendable, Equatable {
    public let scale: Double
    public let origin: CGPoint
    public let imageSize: CGSize

    public init(imageWidth: Int, imageHeight: Int, in view: CGSize, fill: Bool) {
        let w = Double(imageWidth), h = Double(imageHeight)
        let sx = view.width / w, sy = view.height / h
        scale = fill ? max(sx, sy) : min(sx, sy)
        origin = CGPoint(x: (view.width - w * scale) / 2, y: (view.height - h * scale) / 2)
        imageSize = CGSize(width: w, height: h)
    }

    /// Image pixel → view point.
    public func point(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: origin.x + x * scale, y: origin.y + y * scale)
    }

    /// Normalised image coordinates (0…1) → view point.
    public func point(normalized x: Double, _ y: Double) -> CGPoint {
        point(x * imageSize.width, y * imageSize.height)
    }

    /// The image's rectangle in the view (may extend past the view when filling).
    public var imageRect: CGRect {
        CGRect(origin: origin, size: CGSize(width: imageSize.width * scale, height: imageSize.height * scale))
    }
}
