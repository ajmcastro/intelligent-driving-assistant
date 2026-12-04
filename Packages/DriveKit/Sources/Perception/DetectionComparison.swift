import DriveCore
import Foundation

/// Compares two detection runs over the same frames, e.g. the live run saved while recording with a
/// replay of the same session. Frames are paired by host time; objects by class and IoU.
public struct DetectionComparison: Sendable, CustomStringConvertible {
    public var framesCompared = 0
    public var objectsA = 0
    public var objectsB = 0
    public var matched = 0
    public var meanIoU = 0.0

    /// Share of objects found by both runs: matched / mean object count (1 = identical).
    public var agreement: Double {
        let mean = Double(objectsA + objectsB) / 2
        return mean > 0 ? Double(matched) / mean : 1
    }

    /// - Parameters:
    ///   - a, b: the two runs. Only frames present in both are compared.
    ///   - minIoU: boxes of the same class overlapping at least this much count as the same object.
    ///   - minConfidence: ignore weaker detections in both runs (they flicker across the threshold).
    public init(_ a: [DetectionFrame], _ b: [DetectionFrame], minIoU: Double = 0.5, minConfidence: Double = 0.5) {
        var byTime: [Int64: DetectionFrame] = [:]
        for f in b { byTime[Self.key(f.t)] = f }
        var iouSum = 0.0
        for fa in a {
            guard let fb = byTime[Self.key(fa.t)] else { continue }
            framesCompared += 1
            let da = fa.det.filter { $0.p >= minConfidence }
            var db = fb.det.filter { $0.p >= minConfidence }
            objectsA += da.count
            objectsB += db.count
            // Greedy: best-overlapping unmatched box of the same class.
            for d in da.sorted(by: { $0.p > $1.p }) {
                var best = -1
                var bestIoU = minIoU
                for (j, e) in db.enumerated() where e.cls == d.cls {
                    let v = d.iou(e)
                    if v >= bestIoU { best = j; bestIoU = v }
                }
                if best >= 0 {
                    matched += 1
                    iouSum += bestIoU
                    db.remove(at: best)
                }
            }
        }
        meanIoU = matched > 0 ? iouSum / Double(matched) : 0
    }

    /// Host times to the microsecond, so the same frame pairs up despite float formatting.
    static func key(_ t: Double) -> Int64 { Int64((t * 1_000_000).rounded()) }

    public var description: String {
        """
        Frames compared:  \(framesCompared)
        Objects (A / B):  \(objectsA) / \(objectsB)
        Matched:          \(matched)  (mean IoU \(String(format: "%.2f", meanIoU)))
        Agreement:        \(String(format: "%.1f", agreement * 100)) %
        """
    }
}
