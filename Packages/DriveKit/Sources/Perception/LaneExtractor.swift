import DriveCore
import Foundation

/// Turns the lane segmenter's per-pixel lane probability into lane-line polylines.
///
/// Rows are scanned from the bottom of the image upwards. In each row the runs of lane pixels give
/// one point each (probability-weighted centre); a point joins the line whose extrapolated
/// position is closest, or starts a new one. Painted lines are thin and continuous, so this simple
/// chaining is enough, and it runs in well under a millisecond on a 640x360 mask.
public struct LaneExtractor: Sendable {
    public struct Config: Sendable {
        public var threshold: Float = 0.5
        /// Rows between samples.
        public var rowStep = 3
        /// Runs wider than this share of the image width are not lines (stop lines, crossings).
        public var maxRunWidth = 0.08
        /// How far (share of width) a point may be from a line's predicted position.
        public var joinTolerance = 0.03
        /// A line ends after this many sampled rows without a point.
        public var maxGapSteps = 5
        public var minPoints = 6
        /// Minimum vertical extent (share of height).
        public var minSpan = 0.05
        public var maxLines = 6
        /// Points kept per line.
        public var maxPointsOut = 24
        public init() {}
    }

    public var config: Config

    public init(config: Config = Config()) {
        self.config = config
    }

    private struct Chain {
        var xs: [Double] = []
        var ys: [Double] = []
        var pSum = 0.0
        var lastStep = 0
        var slope = 0.0  // dx per pixel of y (y decreasing upwards)

        func predict(at y: Double) -> Double {
            guard let x = xs.last, let y0 = ys.last else { return 0 }
            return x + slope * (y - y0)
        }
    }

    /// - Parameters:
    ///   - probs: row-major lane probabilities, `width * height` values.
    /// - Returns: polylines in normalised image coordinates, near to far.
    public func extract(probs: UnsafeBufferPointer<Float>, width: Int, height: Int) -> [LanePolyline] {
        precondition(probs.count >= width * height)
        let c = config
        let maxRun = Int(c.maxRunWidth * Double(width))
        let tol = max(4, c.joinTolerance * Double(width))
        var open: [Chain] = []
        var done: [Chain] = []
        var step = 0
        var y = height - 1
        while y >= 0 {
            // Runs of lane pixels in this row.
            var points: [(x: Double, p: Double)] = []
            let row = y * width
            var x = 0
            while x < width {
                guard probs[row + x] >= c.threshold else { x += 1; continue }
                var sw = 0.0, sx = 0.0
                let start = x
                while x < width, probs[row + x] >= c.threshold {
                    let p = Double(probs[row + x])
                    sw += p
                    sx += p * Double(x)
                    x += 1
                }
                if x - start <= maxRun { points.append((sx / sw, sw / Double(x - start))) }
            }

            // Greedy matching: closest (chain, point) pairs first.
            var pairs: [(d: Double, ci: Int, pi: Int)] = []
            for (ci, ch) in open.enumerated() {
                let px = ch.predict(at: Double(y))
                for (pi, pt) in points.enumerated() {
                    let d = abs(pt.x - px)
                    if d <= tol { pairs.append((d, ci, pi)) }
                }
            }
            pairs.sort { $0.d < $1.d }
            var usedC = Set<Int>(), usedP = Set<Int>()
            for pr in pairs where !usedC.contains(pr.ci) && !usedP.contains(pr.pi) {
                usedC.insert(pr.ci)
                usedP.insert(pr.pi)
                var ch = open[pr.ci]
                let pt = points[pr.pi]
                if let lx = ch.xs.last, let ly = ch.ys.last, ly != Double(y) {
                    let s = (pt.x - lx) / (Double(y) - ly)
                    ch.slope = ch.xs.count < 3 ? s : 0.7 * ch.slope + 0.3 * s
                }
                ch.xs.append(pt.x)
                ch.ys.append(Double(y))
                ch.pSum += pt.p
                ch.lastStep = step
                open[pr.ci] = ch
            }
            for (pi, pt) in points.enumerated() where !usedP.contains(pi) {
                var ch = Chain()
                ch.xs = [pt.x]
                ch.ys = [Double(y)]
                ch.pSum = pt.p
                ch.lastStep = step
                open.append(ch)
            }
            // Close chains that have gone quiet.
            var still: [Chain] = []
            for ch in open {
                if step - ch.lastStep > c.maxGapSteps { done.append(ch) } else { still.append(ch) }
            }
            open = still
            y -= c.rowStep
            step += 1
        }
        done += open

        let w = Double(width), h = Double(height)
        let lines = done.filter { ch in
            guard ch.xs.count >= c.minPoints, let first = ch.ys.first, let last = ch.ys.last else { return false }
            return (first - last) / h >= c.minSpan
        }
        .sorted { $0.xs.count > $1.xs.count }
        .prefix(c.maxLines)
        return lines.map { ch in
            let n = ch.xs.count
            let stride = max(1, Int((Double(n) / Double(c.maxPointsOut)).rounded(.up)))
            var pts: [[Double]] = []
            for k in Swift.stride(from: 0, to: n, by: stride) {
                pts.append([round4((ch.xs[k] + 0.5) / w), round4((ch.ys[k] + 0.5) / h)])
            }
            if (n - 1) % stride != 0 { pts.append([round4((ch.xs[n - 1] + 0.5) / w), round4((ch.ys[n - 1] + 0.5) / h)]) }
            return LanePolyline(pts: pts, p: round4(ch.pSum / Double(n)))
        }
    }

    public func extract(probs: [Float], width: Int, height: Int) -> [LanePolyline] {
        probs.withUnsafeBufferPointer { extract(probs: $0, width: width, height: height) }
    }

    /// Share of drivable pixels in the bottom-centre strip (rows 75–95 %, columns 35–65 %).
    public static func drivableShare(probs: UnsafeBufferPointer<Float>, width: Int, height: Int) -> Double {
        var n = 0, k = 0
        for y in Int(Double(height) * 0.75)..<Int(Double(height) * 0.95) {
            for x in Int(Double(width) * 0.35)..<Int(Double(width) * 0.65) {
                n += 1
                if probs[y * width + x] >= 0.5 { k += 1 }
            }
        }
        return n > 0 ? Double(k) / Double(n) : 0
    }
}

@inline(__always) func round4(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }
