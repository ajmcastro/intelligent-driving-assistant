import DriveCore
import Foundation

/// A lane line on the road in the car's frame: lateral position x(z) = c0 + c1·z + c2·z² (m,
/// positive right of the camera) for forward distances zMin…zMax (m).
public struct LaneBoundary: Sendable, Codable, Equatable {
    public var c0: Double
    public var c1: Double
    public var c2: Double
    public var zMin: Double
    public var zMax: Double
    /// Mean segmenter probability along the line.
    public var p: Double

    public init(c0: Double, c1: Double, c2: Double, zMin: Double, zMax: Double, p: Double) {
        self.c0 = c0
        self.c1 = c1
        self.c2 = c2
        self.zMin = zMin
        self.zMax = zMax
        self.p = p
    }

    public func x(at z: Double) -> Double { c0 + c1 * z + c2 * z * z }

    /// Curvature (1/m, positive = bending right) near the car.
    public var curvature: Double { 2 * c2 }

    /// Fits a line to ground points (x, z) by weighted least squares; quadratic only when the
    /// points span enough distance for the bend to be measurable.
    public static func fit(_ pts: [(x: Double, z: Double)], p: Double) -> LaneBoundary? {
        guard pts.count >= 4, let zMin = pts.map(\.z).min(), let zMax = pts.map(\.z).max(), zMax - zMin >= 4 else {
            return nil
        }
        // Near points are measured better: weight 1/z.
        let quadratic = zMax - zMin >= 15
        let n = quadratic ? 3 : 2
        var a = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        var b = [Double](repeating: 0, count: n)
        for (x, z) in pts {
            let w = 1 / max(z, 1)
            let basis = quadratic ? [1, z, z * z] : [1, z]
            for i in 0..<n {
                b[i] += w * basis[i] * x
                for j in 0..<n { a[i][j] += w * basis[i] * basis[j] }
            }
        }
        if quadratic { a[2][2] += 50 }  // ridge: prefer gentle bends
        guard let c = solve(a, b) else { return nil }
        return LaneBoundary(c0: c[0], c1: c[1], c2: quadratic ? c[2] : 0, zMin: zMin, zMax: zMax, p: p)
    }

    /// Gaussian elimination with partial pivoting for tiny systems.
    static func solve(_ a: [[Double]], _ b: [Double]) -> [Double]? {
        var m = a, v = b
        let n = v.count
        for col in 0..<n {
            guard let pivot = (col..<n).max(by: { abs(m[$0][col]) < abs(m[$1][col]) }), abs(m[pivot][col]) > 1e-12 else {
                return nil
            }
            m.swapAt(col, pivot)
            v.swapAt(col, pivot)
            for r in (col + 1)..<n {
                let f = m[r][col] / m[col][col]
                for c in col..<n { m[r][c] -= f * m[col][c] }
                v[r] -= f * v[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = v[r]
            for c in (r + 1)..<n { s -= m[r][c] * x[c] }
            x[r] = s / m[r][r]
        }
        return x
    }

    func blended(with o: LaneBoundary, alpha: Double) -> LaneBoundary {
        LaneBoundary(c0: c0 + alpha * (o.c0 - c0), c1: c1 + alpha * (o.c1 - c1), c2: c2 + alpha * (o.c2 - c2),
                     zMin: o.zMin, zMax: zMax + alpha * (o.zMax - zMax), p: p + alpha * (o.p - p))
    }
}

/// The lane the car is in (M3): its left and right lines, plus other visible lines.
public struct LaneGeometry: Sendable, Codable, Equatable {
    public var left: LaneBoundary?
    public var right: LaneBoundary?
    public var others: [LaneBoundary]
    /// Rate of change of the camera's lateral position in the lane (m/s, positive = drifting
    /// right), smoothed.
    public var lateralSpeed: Double

    public init(left: LaneBoundary?, right: LaneBoundary?, others: [LaneBoundary] = [], lateralSpeed: Double = 0) {
        self.left = left
        self.right = right
        self.others = others
        self.lateralSpeed = lateralSpeed
    }

    /// Lane width at the car (m), when both lines are seen.
    public var width: Double? {
        guard let l = left, let r = right else { return nil }
        return r.c0 - l.c0
    }

    /// Lateral position of the lane centre (m) at distance z; nil without both lines.
    public func centre(at z: Double) -> Double? {
        guard let l = left, let r = right else { return nil }
        return (l.x(at: z) + r.x(at: z)) / 2
    }

    /// Curvature of the lane (1/m), from whichever lines are seen.
    public var curvature: Double? {
        let ks = [left, right].compactMap { $0 }.filter { $0.zMax - $0.zMin >= 15 }.map(\.curvature)
        return ks.isEmpty ? nil : ks.reduce(0, +) / Double(ks.count)
    }

    public var isEmpty: Bool { left == nil && right == nil && others.isEmpty }
}

/// Turns lane polylines (image space, per frame) into a smoothed `LaneGeometry`.
public struct LaneTracker: Sendable {
    public struct Config: Sendable {
        public var minDistance = 3.0
        public var maxDistance = 60.0
        /// Where the ego's own lines are looked for (m from the camera, at z = 6 m).
        public var nearestLine = 0.3
        public var farthestLine = 3.2
        /// Smoothing of coefficients and drift per reading (0…1, higher follows faster) at 20
        /// readings a second; slower readings count for more, so the delay stays the same.
        public var alpha = 0.35
        public var speedAlpha = 0.25
        /// A side is dropped when not seen for this long (s).
        public var hold = 0.6
        /// A jump this large at z = 6 m means a new line (lane change), not noise.
        public var jump = 0.9
        public var minWidth = 2.3
        public var maxWidth = 4.8
        public init() {}
    }

    public var config: Config
    private var left: (line: LaneBoundary, t: Double)?
    private var right: (line: LaneBoundary, t: Double)?
    private var lastOffset: (value: Double, t: Double)?
    private var lateralSpeed = 0.0
    private var lastRead: (geometry: LaneGeometry?, t: Double)?

    public init(config: Config = Config()) {
        self.config = config
    }

    public mutating func reset() {
        left = nil
        right = nil
        lastOffset = nil
        lateralSpeed = 0
        lastRead = nil
    }

    /// Ground points of an image polyline (normalised coordinates).
    public func groundPoints(_ line: LanePolyline, cameraHeight h: Double, pitch: Double,
                             intrinsics k: CameraIntrinsics) -> [(x: Double, z: Double)] {
        line.pts.compactMap { pt -> (x: Double, z: Double)? in
            guard pt.count == 2,
                  let z = Geometry.groundDistance(imageRow: pt[1] * Double(k.height), cameraHeight: h, pitch: pitch,
                                                  intrinsics: k),
                  z >= config.minDistance, z <= config.maxDistance else { return nil }
            return (Geometry.lateralOffset(imageColumn: pt[0] * Double(k.width), distance: z, intrinsics: k), z)
        }
    }

    public mutating func update(_ road: RoadFrame?, t: Double, cameraHeight: Double, pitch: Double,
                                intrinsics k: CameraIntrinsics) -> LaneGeometry? {
        // The lane model didn't look at this frame: keep the last reading for a moment.
        if road?.lanesRead == false {
            guard let r = lastRead, t >= r.t, t - r.t <= config.hold else { return nil }
            return r.geometry
        }
        let dt = lastRead.flatMap { t > $0.t ? t - $0.t : nil } ?? 0.05
        var c = config
        func timed(_ a: Double) -> Double { 1 - pow(1 - a, min(dt, 0.5) * 20) }
        c.alpha = timed(c.alpha)
        let geometry = read(road, t: t, config: c, speedAlpha: timed(c.speedAlpha), cameraHeight: cameraHeight, pitch: pitch,
                            intrinsics: k)
        lastRead = (geometry, t)
        return geometry
    }

    private mutating func read(_ road: RoadFrame?, t: Double, config c: Config, speedAlpha: Double, cameraHeight: Double,
                               pitch: Double, intrinsics k: CameraIntrinsics) -> LaneGeometry? {
        let fits = (road?.lanes ?? []).compactMap { line in
            LaneBoundary.fit(groundPoints(line, cameraHeight: cameraHeight, pitch: pitch, intrinsics: k), p: line.p)
        }
        let probe = 6.0
        var newLeft = fits.filter { (-c.farthestLine)...(-c.nearestLine) ~= $0.x(at: probe) }
            .max { $0.x(at: probe) < $1.x(at: probe) }
        var newRight = fits.filter { c.nearestLine...c.farthestLine ~= $0.x(at: probe) }
            .min { $0.x(at: probe) < $1.x(at: probe) }
        if let l = newLeft, let r = newRight, !(c.minWidth...c.maxWidth ~= r.x(at: probe) - l.x(at: probe)) {
            if l.p < r.p { newLeft = nil } else { newRight = nil }
        }
        left = Self.merge(left, newLeft, t: t, config: c, probe: probe)
        right = Self.merge(right, newRight, t: t, config: c, probe: probe)

        guard left != nil || right != nil || !fits.isEmpty else {
            lastOffset = nil
            lateralSpeed = 0
            return nil
        }
        // Lateral speed from the camera's offset to whichever line is seen.
        let offset: Double? = if let l = left?.line, let r = right?.line { -(l.c0 + r.c0) / 2 }
            else if let l = left?.line { -l.c0 } else if let r = right?.line { -r.c0 } else { nil }
        if let o = offset, let last = lastOffset, t > last.t, t - last.t < 0.5, abs(o - last.value) < 0.5 {
            let v = (o - last.value) / (t - last.t)
            lateralSpeed += speedAlpha * (v - lateralSpeed)
        } else if offset == nil {
            lateralSpeed = 0
        }
        lastOffset = offset.map { ($0, t) }
        let used = [left?.line, right?.line].compactMap { $0 }
        let others = fits.filter { f in !used.contains { abs($0.x(at: probe) - f.x(at: probe)) < 0.5 } }
        // The offset grows as the car moves right (the lines slide left), so its rate is the drift.
        return LaneGeometry(left: left?.line, right: right?.line, others: others, lateralSpeed: lateralSpeed)
    }

    private static func merge(_ old: (line: LaneBoundary, t: Double)?, _ new: LaneBoundary?, t: Double, config c: Config,
                              probe: Double) -> (line: LaneBoundary, t: Double)? {
        if let new {
            if let old, t - old.t <= c.hold, abs(old.line.x(at: probe) - new.x(at: probe)) < c.jump {
                return (old.line.blended(with: new, alpha: c.alpha), t)
            }
            return (new, t)
        }
        if let old, t - old.t <= c.hold { return old }
        return nil
    }
}
