import CoreImage
import CoreVideo
import DriveCore
import Foundation
import Vision

/// Body pose of people (M4) with Vision's built-in body-pose request (no model to bundle).
/// A square around each person's box is cropped and searched as its own image, so the joints
/// come back relative to the crop and are moved to the box.
public struct PoseReader: Sendable {
    /// Side of the square crop, as a multiple of the box's height, centred on the box (moved to
    /// stay inside the frame). Vision fits its input into a square: the earlier crop (the box plus
    /// its own size on each side) was four times taller than wide, so the person came out small.
    /// On 236 people in five town stretches (15 Dec): that crop gave a pose for 28 %, squares of
    /// 1.3 / 1.6 / 2.0 / 2.5 / 3.0 / 3.5 / 4.5 / 6 heights 45 / 50 / 53 / 53–57 / 56 / 50 / 36 / 11 %.
    /// (Earlier, with that crop: a tight 0.15 margin gave 5 %; scaling small crops up didn't help.)
    public var square = 2.5
    /// Joints seen with less confidence are dropped.
    public var minJointConfidence: Float = 0.1
    private let request = DetectHumanBodyPoseRequest()

    public init() {}

    /// The pose of the person in each box (normalised, top-left origin); nil where none was found.
    public func read(_ pixelBuffer: CVPixelBuffer, boxes: [Detection]) async throws -> [PoseReading] {
        let iw = Double(CVPixelBufferGetWidth(pixelBuffer)), ih = Double(CVPixelBufferGetHeight(pixelBuffer))
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        var out: [PoseReading] = []
        for b in boxes {
            // Crop in pixels; Core Image's origin is the bottom-left.
            let side = min(square * b.h * ih, iw, ih)
            let x0 = min(max(0, (b.x + b.w / 2) * iw - side / 2), iw - side), x1 = x0 + side
            let top = min(max(0, (b.y + b.h / 2) * ih - side / 2), ih - side), bottom = top + side
            let rect = CGRect(x: x0, y: ih - bottom, width: x1 - x0, height: bottom - top).integral
            guard rect.width >= 8, rect.height >= 16 else { continue }
            let tile = image.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            // The person whose middle is nearest the box's middle (others may stand close by).
            let found = try await request.perform(on: tile)
            func centre(_ o: HumanBodyPoseObservation) -> CGPoint? {
                let pts = o.allJoints().values.filter { $0.confidence >= 0.3 }.map(\.location.cgPoint)
                guard !pts.isEmpty else { return nil }
                return CGPoint(x: pts.map(\.x).reduce(0, +) / Double(pts.count), y: pts.map(\.y).reduce(0, +) / Double(pts.count))
            }
            let mid = CGPoint(x: (b.x + b.w / 2) * iw - rect.minX, y: (ih - (b.y + b.h / 2) * ih) - rect.minY)
            let best = found.compactMap { o in centre(o).map { (o, $0) } }.min { a, c in
                hypot(a.1.x * rect.width - mid.x, a.1.y * rect.height - mid.y)
                    < hypot(c.1.x * rect.width - mid.x, c.1.y * rect.height - mid.y)
            }
            guard let (pose, _) = best else { continue }
            var joints: [String: [Double]] = [:]
            for (name, joint) in pose.allJoints() where joint.confidence >= minJointConfidence {
                // Crop-normalised, bottom-left → frame pixels → box-relative, top-left.
                let px = rect.minX + joint.location.x * rect.width
                let py = ih - (rect.minY + joint.location.y * rect.height)
                joints[String(describing: name)] = [Self.r3((px / iw - b.x) / b.w), Self.r3((py / ih - b.y) / b.h),
                                                    Self.r3(Double(joint.confidence))]
            }
            guard joints.count >= 4 else { continue }
            out.append(PoseReading(p: Self.r3(Double(pose.confidence)), x: b.x, y: b.y, w: b.w, h: b.h, j: joints))
        }
        return out
    }

    static func r3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
}
