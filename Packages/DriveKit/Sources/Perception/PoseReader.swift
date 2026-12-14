import CoreImage
import CoreVideo
import DriveCore
import Foundation
import Vision

/// Body pose of people (M4) with Vision's built-in body-pose request (no model to bundle).
/// Each person's box, with a margin, is cropped and searched as its own image, so the joints
/// come back relative to the crop and are moved to the box.
public struct PoseReader: Sendable {
    /// Margin added on each side of the box (fraction of its size). Vision needs to see the person
    /// in their surroundings: on 20 s of a town drive a tight crop (0.15) gave a pose for 5 % of the
    /// people, 0.6 for 40 %, 1.0 for 43 %, wider ones fewer again. Scaling small crops up didn't help.
    public var margin = 1.0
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
            let x0 = max(0, (b.x - margin * b.w) * iw), x1 = min(iw, (b.x + b.w * (1 + margin)) * iw)
            let top = max(0, (b.y - margin * b.h) * ih), bottom = min(ih, (b.y + b.h * (1 + margin)) * ih)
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
