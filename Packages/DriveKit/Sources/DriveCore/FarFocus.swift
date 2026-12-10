import CoreVideo
import Foundation

/// Finds the sharpest *far* lens position and keeps it.
///
/// Autofocus, even limited to far, kept focusing on the dirt on the windshield on the first night
/// drive. The lens's end stop isn't a safe answer either: Apple documents that position 1.0 is not
/// focus at infinity. So the camera tries a few positions in the far part of its range, measures
/// how sharp the road looks at each, and locks the best one. The glass, some 15 cm away, can't be
/// in focus at any of them.
///
/// This type only decides; `CameraSource` moves the lens. Feed it one sharpness value per frame.
public struct FarFocus: Sendable {
    public enum Step: Sendable, Equatable {
        /// Nothing to do for this frame.
        case wait
        /// Move the lens here and lock it.
        case move(Double)
        /// Sweep finished: lock the lens here for good.
        case done(Double)
    }

    public static let positions = [0.70, 0.74, 0.78, 0.82, 0.86, 0.90, 0.95, 1.0]
    /// Frames ignored after each move (the lens travels, and frames already in flight are old).
    static let settle = 5
    /// Frames averaged per position.
    static let measure = 3

    private var index = -1
    private var frames = 0
    private var sum = 0.0
    private var scores: [Double] = []

    public init() {}

    public mutating func next(sharpness: Double) -> Step {
        if index < 0 {
            index = 0
            return .move(Self.positions[0])
        }
        guard index < Self.positions.count else { return .wait }
        frames += 1
        guard frames > Self.settle else { return .wait }
        sum += sharpness
        guard frames == Self.settle + Self.measure else { return .wait }
        scores.append(sum / Double(Self.measure))
        (frames, sum) = (0, 0)
        index += 1
        return index < Self.positions.count ? .move(Self.positions[index]) : .done(Self.best(scores))
    }

    /// Middle of the positions within 5 % of the sharpest: many far positions look the same, and
    /// the middle one is the safest.
    static func best(_ scores: [Double]) -> Double {
        let top = scores.max() ?? 0
        let good = zip(positions, scores).filter { $0.1 >= 0.95 * top }.map(\.0)
        return good.isEmpty ? positions[positions.count / 2] : good[good.count / 2]
    }

    /// How abrupt the strongest edges around the horizon are, 0…1: the brightness step over 1 pixel
    /// compared with the step over 8 pixels (99.5th percentiles). A ratio hardly depends on the
    /// scene or the light, so values from a moving car can be compared.
    public static func sharpness(_ buffer: CVPixelBuffer) -> Double? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        // Plane 0 of the camera's 4:2:0 format is brightness, one byte per pixel.
        guard CVPixelBufferGetPlaneCount(buffer) >= 1, let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else {
            return nil
        }
        let w = CVPixelBufferGetWidthOfPlane(buffer, 0), h = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let luma = base.assumingMemoryBound(to: UInt8.self)
        var fine = [Int](repeating: 0, count: 256), coarse = fine
        for y in Swift.stride(from: h / 4, to: h * 6 / 10, by: 4) {
            let row = luma + y * stride
            for x in (w * 15 / 100)..<(w * 85 / 100) {
                fine[abs(Int(row[x + 1]) - Int(row[x]))] += 1
                coarse[abs(Int(row[x + 8]) - Int(row[x]))] += 1
            }
        }
        func percentile(_ hist: [Int]) -> Double {
            var left = hist.reduce(0, +) / 200
            for v in hist.indices.reversed() {
                left -= hist[v]
                if left < 0 { return Double(v) }
            }
            return 0
        }
        let c = percentile(coarse)
        return c >= 8 ? percentile(fine) / c : nil  // too flat to tell
    }
}
