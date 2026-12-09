import CoreVideo
import DriveCore
import Foundation

/// A small greyscale copy of a frame, at the lane mask's resolution (640x360), so image rows and
/// mask rows line up. Made by nearest-neighbour sampling: no scaling filter is needed for
/// stripes half a metre wide.
public struct LumaGrid: Sendable {
    public let width: Int
    public let height: Int
    /// Row-major luma, 0…255.
    public var values: [UInt8]

    public init(width: Int, height: Int, values: [UInt8]) {
        precondition(values.count == width * height)
        self.width = width
        self.height = height
        self.values = values
    }

    /// Samples a camera frame (420 bi-planar: the luma plane; BGRA: Rec. 601 weights). Only rows
    /// from `fromRow` down are filled (markings are on the road, below the horizon); the rest are 0.
    public init?(pixelBuffer pb: CVPixelBuffer, width: Int, height: Int, fromRow: Int = 0) {
        let format = CVPixelBufferGetPixelFormatType(pb)
        let biplanar = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        guard biplanar || format == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let base = biplanar ? CVPixelBufferGetBaseAddressOfPlane(pb, 0) : CVPixelBufferGetBaseAddress(pb)
        guard let base else { return nil }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let iw = biplanar ? CVPixelBufferGetWidthOfPlane(pb, 0) : CVPixelBufferGetWidth(pb)
        let ih = biplanar ? CVPixelBufferGetHeightOfPlane(pb, 0) : CVPixelBufferGetHeight(pb)
        let stride = biplanar ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb)
        var out = [UInt8](repeating: 0, count: width * height)
        let cols = (0..<width).map { min(iw - 1, Int((Double($0) + 0.5) * Double(iw) / Double(width))) }
        for y in max(0, fromRow)..<height {
            let sy = min(ih - 1, Int((Double(y) + 0.5) * Double(ih) / Double(height)))
            let row = bytes + sy * stride
            for x in 0..<width {
                if biplanar {
                    out[y * width + x] = row[cols[x]]
                } else {
                    let p = row + cols[x] * 4  // B, G, R, A
                    out[y * width + x] = UInt8((29 * Int(p[0]) + 150 * Int(p[1]) + 77 * Int(p[2])) >> 8)
                }
            }
        }
        self.init(width: width, height: height, values: out)
    }

    @inline(__always) subscript(x: Int, y: Int) -> UInt8 { values[y * width + x] }
}

/// Finds pedestrian crossings and stop lines (M3).
///
/// The lane segmenter (TwinLiteNet, trained on BDD100K) marks lines painted *across* the road as
/// well as lane lines: BDD100K labels a crossing by its near and far edges, and stop lines as
/// lines. Runs in the lane mask much wider than a lane line are such lines.
/// - Two of them, one above the other and overlapping, are a **crossing**. When the image
///   between them shows regular white bars (a zebra), confidence is higher.
/// - A line on its own is a **stop line**.
///
/// The world model checks the edges' distance apart in metres and drops implausible pairs. On
/// 400 BDD100K daytime photos, a line across the road was found in 2 % of photos without a
/// crossing and about two thirds of those with one. Runs in about a millisecond on 640x360.
public struct MarkingExtractor: Sendable {
    public struct Config: Sendable {
        /// Rows above this share of the height are not searched (above the road).
        public var topRow = 0.5
        /// Lines: lane-mask runs at least this wide (share of width), at most this thick (share of height).
        public var lineThreshold: Float = 0.5
        public var minLineRun = 0.12
        public var maxLineRows = 0.035
        /// A crossing's far edge: at least this many rows above the near one, at most this share of
        /// the height, overlapping by half the shorter line.
        public var minPairGap = 3
        public var maxPairGap = 0.3
        public var minOverlap = 0.5
        public var maxMarkings = 3
        /// Zebra bars: bright against a wide local mean, of plausible width, evenly spaced.
        public var window = 0.25
        public var contrast = 14
        public var minBar = 3
        public var maxBar = 0.12
        public var minBars = 3
        /// Bars-only crossings (no edges in the lane mask): bars per row and rows per band.
        public var bandBars = 5
        public var bandRows = 5
        /// Share of the rows between the edges that must show bars.
        public var stripedRows = 0.3
        /// Mount prior for a crossing seen by one edge only (see `singleEdgeBand`).
        public var horizonGuess = 0.47
        public var focalHeight = 650.0
        public init() {}
    }

    public var config: Config

    public init(config: Config = Config()) {
        self.config = config
    }

    struct Line: Equatable {
        /// Centre row, ends.
        var y: Int
        var x0: Int
        var x1: Int
        var rows: Int
        var p: Double

        func overlap(_ o: Line) -> Int { min(x1, o.x1) - max(x0, o.x0) }
    }

    /// Crossings and stop lines, nearest first. `lanes` is the segmenter's lane probability map;
    /// `luma` (same grid) is used to check for zebra bars and may be nil.
    public func extract(lanes: UnsafeBufferPointer<Float>, width w: Int, height h: Int, luma: LumaGrid?,
                        drivable: UnsafeBufferPointer<Float>? = nil) -> [RoadMarking]
    {
        let c = config
        let lines = transverseLines(lanes, width: w, height: h)  // nearest (lowest) first
        var used = Set<Int>()
        var out: [RoadMarking] = []
        for (i, near) in lines.enumerated() where !used.contains(i) {
            // The closest line above that overlaps it.
            let far = lines.indices.filter { j in
                j != i && !used.contains(j) && lines[j].y < near.y - c.minPairGap
                    && Double(near.y - lines[j].y) <= c.maxPairGap * Double(h)
                    && Double(near.overlap(lines[j])) >= c.minOverlap * Double(min(near.x1 - near.x0, lines[j].x1 - lines[j].x0))
            }.max { lines[$0].y < lines[$1].y }
            used.insert(i)
            if let j = far {
                used.insert(j)
                let f = lines[j]
                let striped = luma.map { zebraBars(in: $0, from: f.y, to: near.y, x0: max(near.x0, f.x0), x1: min(near.x1, f.x1)) }
                let p = min(0.95, (near.p + f.p) / 2 * (striped == true ? 1.15 : 0.85))
                out.append(RoadMarking(kind: .crossing, p: round4(p),
                                       near: [norm(near.x0, near.y, w, h), norm(near.x1, near.y, w, h)],
                                       far: [norm(f.x0, f.y, w, h), norm(f.x1, f.y, w, h)]))
            } else if let luma, let band = singleEdgeBand(near, height: h),
                      let side = [band.above, band.below].first(where: {
                          zebraBars(in: luma, from: $0.lowerBound, to: $0.upperBound, x0: near.x0, x1: near.x1)
                      }) {
                // One edge seen, zebra bars beside it: a crossing whose other edge is estimated.
                let top = side.lowerBound, bottom = side.upperBound
                let x0 = near.x0, x1 = near.x1
                out.append(RoadMarking(kind: .crossing, p: round4(near.p * 0.85),
                                       near: [norm(x0, bottom, w, h), norm(x1, bottom, w, h)],
                                       far: [norm(x0, top, w, h), norm(x1, top, w, h)]))
            } else {
                out.append(RoadMarking(kind: .stopLine, p: round4(near.p),
                                       near: [norm(near.x0, near.y, w, h), norm(near.x1, near.y, w, h)]))
            }
        }
        // Zebras whose edges the lane segmenter missed (far away, no edge lines painted).
        if let luma {
            for b in barBands(luma, drivable: drivable) {
                let covered = out.contains { m in
                    let ny = m.near[0][1] * Double(h), fy = (m.far?[0][1] ?? m.near[0][1]) * Double(h)
                    return Double(b.bottom) >= fy - 4 && Double(b.top) <= ny + 4
                }
                guard !covered else { continue }
                out.append(RoadMarking(kind: .crossing, p: 0.6,
                                       near: [norm(b.x0, b.bottom, w, h), norm(b.x1, b.bottom, w, h)],
                                       far: [norm(b.x0, b.top, w, h), norm(b.x1, b.top, w, h)]))
            }
            out.sort { $0.near[0][1] > $1.near[0][1] }
        }
        return Array(out.prefix(c.maxMarkings))
    }

    // MARK: - Lines across the road

    /// Thin, wide lines in the lane mask, nearest (lowest in the image) first.
    func transverseLines(_ lanes: UnsafeBufferPointer<Float>, width w: Int, height h: Int) -> [Line] {
        let c = config
        let minRun = Int(c.minLineRun * Double(w))
        var open: [Line] = []
        var done: [Line] = []
        var y = h - 1
        while y >= Int(c.topRow * Double(h)) {
            var x = 0
            while x < w {
                guard lanes[y * w + x] >= c.lineThreshold else { x += 1; continue }
                let start = x
                var sum = 0.0
                while x < w, lanes[y * w + x] >= c.lineThreshold { sum += Double(lanes[y * w + x]); x += 1 }
                guard x - start >= minRun else { continue }
                let p = sum / Double(x - start)
                if let k = open.firstIndex(where: { $0.y - y <= 2 && min($0.x1, x) - max($0.x0, start) > 0 }) {
                    let l = open[k]
                    open[k] = Line(y: y, x0: min(l.x0, start), x1: max(l.x1, x), rows: l.rows + 1,
                                   p: (l.p * Double(l.rows) + p) / Double(l.rows + 1))
                } else {
                    open.append(Line(y: y, x0: start, x1: x, rows: 1, p: p))
                }
            }
            let (keep, closed) = open.partitioned { $0.y - y <= 2 }
            open = keep
            done += closed
            y -= 1
        }
        let maxRows = max(2, Int(c.maxLineRows * Double(h)))
        // `y` is the top row reached; the line's centre is half its thickness lower.
        return (done + open).filter { $0.rows <= maxRows }
            .map { var l = $0; l.y += l.rows / 2; return l }
            .sorted { $0.y > $1.y }
    }

    // MARK: - Zebra bars

    /// Rows a 4 m deep crossing would span above (line = near edge) or below (line = far edge)
    /// a line, from a rough mount prior: horizon near `horizonGuess`, focal × camera height
    /// `focalHeight` (pixels·m on the 640-wide grid; ~500 px × 1.3 m).
    func singleEdgeBand(_ l: Line, height h: Int) -> (above: ClosedRange<Int>, below: ClosedRange<Int>)? {
        let c = config
        let r = Double(l.y) - c.horizonGuess * Double(h)
        guard r > 4 else { return nil }
        let depth = 4.0
        let z = c.focalHeight / r
        let up = r - c.focalHeight / (z + depth)
        let down = c.focalHeight / max(0.5, z - depth) - r
        let a = max(0, l.y - Int(up.rounded()))
        let b = min(h - 1, l.y + Int(min(down, Double(h)).rounded()))
        guard l.y - a >= 6 else { return nil }
        return (a...(l.y - 1), (l.y + 1)...max(l.y + 2, b))
    }

    /// Do enough rows between the edges show evenly spaced bright bars?
    func zebraBars(in luma: LumaGrid, from top: Int, to bottom: Int, x0: Int, x1: Int) -> Bool {
        let rows = Array(Swift.stride(from: top + 2, through: bottom - 2, by: 1))
        guard !rows.isEmpty, x1 - x0 > 20 else { return false }
        let hits = rows.filter { barCount(luma, row: $0, x0: x0, x1: x1) >= config.minBars }.count
        return Double(hits) >= config.stripedRows * Double(rows.count)
    }

    /// Bright bars in a row segment whose centres are spaced a whole number (1–3) of one period
    /// apart (worn or hidden bars leave wider gaps).
    func barCount(_ luma: LumaGrid, row y: Int, x0: Int, x1: Int) -> Int {
        bars(luma, row: y, x0: x0, x1: x1, strict: false).count
    }

    /// The longest evenly spaced run of bars in a row segment: count and pixel extent. `strict`
    /// also wants bars narrower than the gaps between them (as painted), for bars-only search.
    func bars(_ luma: LumaGrid, row y: Int, x0: Int, x1: Int, strict: Bool) -> (count: Int, x0: Int, x1: Int) {
        let c = config
        let w = luma.width
        let half = max(4, Int(c.window * Double(w) / 2))
        let maxBar = Int(c.maxBar * Double(w))
        var prefix = [Int](repeating: 0, count: w + 1)
        for x in 0..<w { prefix[x + 1] = prefix[x] + Int(luma[x, y]) }
        var bars: [(start: Int, len: Int)] = []
        var runStart: Int?
        for x in x0...min(x1, w - 1) {
            let a = max(0, x - half), b = min(w, x + half + 1)
            let bright = Int(luma[x, y]) > (prefix[b] - prefix[a]) / (b - a) + c.contrast
            if bright, runStart == nil { runStart = x }
            if !bright || x == min(x1, w - 1), let s = runStart {
                let len = x - s + (bright ? 1 : 0)
                if (c.minBar...maxBar).contains(len) { bars.append((s, len)) }
                runStart = nil
            }
        }
        guard bars.count >= 2 else { return (bars.count, x0, x1) }
        let centres = bars.map { Double($0.start) + Double($0.len) / 2 }
        let diffs = zip(centres.dropFirst(), centres).map { $0 - $1 }
        let period = diffs.sorted()[diffs.count / 4]
        guard period > 0 else { return (1, x0, x1) }
        var best = (count: 1, from: 0, to: 0), from = 0
        for (i, d) in diffs.enumerated() {
            let k = (d / period).rounded()
            let fits = (1...3).contains(Int(k)) && abs(d / period - k) <= 0.25 * k
                && (!strict || Double(max(bars[i].len, bars[i + 1].len)) < 0.8 * period)
            if !fits { from = i + 1 }
            if i + 2 - from > best.count { best = (i + 2 - from, from, i + 1) }
        }
        return (best.count, bars[best.from].start, bars[best.to].start + bars[best.to].len)
    }

    /// Crossings with no edge lines in the lane mask: bands of rows with many evenly spaced bars
    /// across the middle of the image, on road pixels. Stricter than the check between edges.
    func barBands(_ luma: LumaGrid, drivable: UnsafeBufferPointer<Float>?) -> [(top: Int, bottom: Int, x0: Int, x1: Int)] {
        let c = config
        let w = luma.width, h = luma.height
        var rows: [(y: Int, x0: Int, x1: Int)] = []
        var y = h - 1
        while y >= Int(c.topRow * Double(h)) {
            let b = bars(luma, row: y, x0: 0, x1: w - 1, strict: true)
            if b.count >= c.bandBars, Double(b.x0) < 0.55 * Double(w), Double(b.x1) > 0.45 * Double(w) {
                rows.append((y, b.x0, b.x1))
            }
            y -= 2
        }
        var bands: [[(y: Int, x0: Int, x1: Int)]] = []
        for r in rows {  // bottom first
            if let k = bands.indices.last, let last = bands[k].last, last.y - r.y <= 6,
               min(last.x1, r.x1) - max(last.x0, r.x0) > 0 {
                bands[k].append(r)
            } else {
                bands.append([r])
            }
        }
        return bands.filter { $0.count >= c.bandRows }.compactMap { band in
            let top = band.map(\.y).min()!, bottom = band.map(\.y).max()!
            let x0 = band.map(\.x0).sorted()[band.count / 2], x1 = band.map(\.x1).sorted()[band.count / 2]
            if let drivable {
                var road = 0, n = 0
                for yy in Swift.stride(from: top, through: bottom, by: 2) {
                    for xx in Swift.stride(from: x0, to: x1, by: 4) {
                        n += 1
                        if drivable[yy * w + xx] >= 0.5 { road += 1 }
                    }
                }
                guard n > 0, Double(road) / Double(n) >= 0.35 else { return nil }
            }
            return (top, bottom + 1, x0, x1)
        }
    }

    // MARK: - Helpers

    private func norm(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> [Double] {
        [round4(Double(x) / Double(w)), round4(Double(min(h, y)) / Double(h))]
    }
}

extension Array {
    /// Elements that pass, and those that don't, keeping order.
    func partitioned(by pass: (Element) -> Bool) -> ([Element], [Element]) {
        var yes: [Element] = [], no: [Element] = []
        for e in self { if pass(e) { yes.append(e) } else { no.append(e) } }
        return (yes, no)
    }
}
