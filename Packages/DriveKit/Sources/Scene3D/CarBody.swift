import DriveCore
import RealityKit
import simd

/// Side-profile and plan description of a car, from which smooth meshes are lofted.
///
/// Positions along the car use `t` in 0...1 (0 = front bumper, 1 = rear bumper), so the same
/// shape scales with the profile's length. Heights are metres above the ground.
struct CarShape {
    var length: Float
    var width: Float
    /// Lowest edge of the body (bumpers and sills), before wheel arches are cut out.
    var bottom: Curve
    /// Top of the lower body: bumper top, bonnet, belt line, tailgate.
    var shoulder: Curve
    /// Roof line over the glass house (only used inside `cabin`).
    var roof: Curve
    var cabin: ClosedRange<Float>
    var roofPanel: ClosedRange<Float>
    var axles: [Float]
    var wheelRadius: Float
    var wheelWidth: Float
    var track: Float
    /// Height of the black lower cladding (0 = none).
    var cladding: Float
    /// Glass-house half width at its base and at the roof, as fractions of the body half width.
    var glassBase: Float
    var glassTop: Float
    /// Plan-view squareness of the ends (higher = blunter nose and tail).
    var endExponent: Float
    var grilleY: Float, grilleHeight: Float, grilleWidth: Float
    var headlightY: Float
    var taillightY: Float
    var darkRoof: Bool
    /// Lamps: height of the lit part and of its housing, and their span across the car as fractions
    /// of the half width (inner, outer edge), front and rear.
    var lamp = Lamps()
    /// Old-style off-roader details: chrome-free grille, bonnet scoop, spare wheel on the tailgate.
    var offroader = false

    struct Lamps {
        var lit: Float = 0.026, housing: Float = 0.085
        var front: (Float, Float) = (0.40, 0.74)
        var rear: (Float, Float) = (0.40, 0.74)
        var rearLit: Float? = nil, rearHousing: Float? = nil
    }

    /// Body half width at `t`, rounded towards the ends.
    func halfWidth(_ t: Float) -> Float {
        let u = abs(2 * t - 1)
        let e = pow(max(0, 1 - pow(u, endExponent)), 1 / endExponent)
        let taper: Float = t < 0.5 ? 0.97 + 0.03 * (t / 0.5) : 1 - 0.02 * ((t - 0.5) / 0.5)
        return width / 2 * e * taper
    }

    func z(_ t: Float) -> Float { (t - 0.5) * length }

    func axleZ(_ i: Int) -> Float { z(axles[i]) }

    var archRadius: Float { wheelRadius + 0.07 }

    /// Body bottom with the wheel arches cut out.
    func bottomWithArches(_ t: Float) -> Float {
        var y = bottom(t)
        let zz = z(t)
        for i in axles.indices {
            let dz = zz - axleZ(i)
            if abs(dz) < archRadius {
                y = max(y, wheelRadius + (archRadius * archRadius - dz * dz).squareRoot())
            }
        }
        return y
    }

    /// The `t` (front half) where the body is `x` metres wide from the centre line.
    func frontT(atHalfWidth x: Float) -> Float {
        var lo: Float = 0, hi: Float = 0.5
        for _ in 0..<30 {
            let mid = (lo + hi) / 2
            if halfWidth(mid) < x { lo = mid } else { hi = mid }
        }
        return hi
    }

    // MARK: - Shapes

    /// Compact SUV (CX-5 2026 proportions; CX-60 has a longer bonnet).
    static func suv(_ p: CarProfile) -> CarShape {
        let s = Float(p.height) / 1.69
        let shift: Float = p.id == "cx60" ? 0.035 : 0
        func h(_ pts: [(Float, Float)]) -> Curve { Curve(pts.map { ($0.0, $0.1 * s) }) }
        func hs(_ pts: [(Float, Float)]) -> Curve { Curve(pts.map { ($0.0 + ($0.0 < 0.9 ? shift : 0), $0.1 * s) }) }
        return CarShape(
            length: Float(p.length), width: Float(p.width),
            bottom: h([(0, 0.44), (0.03, 0.32), (0.10, 0.27), (0.90, 0.27), (0.97, 0.36), (1, 0.50)]),
            shoulder: Curve([(0, 0.66), (0.025, 0.85), (0.08, 0.94), (0.20 + shift, 1.01), (0.31 + shift, 1.06),
                             (0.55, 1.12), (0.80, 1.155), (0.93, 1.16), (0.975, 1.09), (1, 0.92)].map { ($0.0, $0.1 * s) }),
            roof: hs([(0.30, 1.05), (0.34, 1.18), (0.40, 1.38), (0.47, 1.57), (0.54, 1.665), (0.66, 1.69),
                      (0.80, 1.665), (0.89, 1.615), (0.935, 1.50), (0.958, 1.33), (0.975, 1.09)]),
            cabin: (0.30 + shift)...0.975, roofPanel: (0.49 + shift)...0.905,
            axles: [0.196, 0.796], wheelRadius: 0.37, wheelWidth: 0.235, track: 1.60,
            cladding: 0.15 * s, glassBase: 0.87, glassTop: 0.74, endExponent: 6,
            grilleY: 0.60 * s, grilleHeight: 0.30 * s, grilleWidth: 1.06,
            headlightY: 0.835 * s, taillightY: 0.99 * s, darkRoof: false)
    }

    /// Low roadster (MX-5 ND) with a black soft top.
    static func roadster(_ p: CarProfile) -> CarShape {
        let s = Float(p.height) / 1.235
        func h(_ pts: [(Float, Float)]) -> Curve { Curve(pts.map { ($0.0, $0.1 * s) }) }
        return CarShape(
            length: Float(p.length), width: Float(p.width),
            bottom: h([(0, 0.30), (0.04, 0.19), (0.10, 0.16), (0.90, 0.16), (0.97, 0.25), (1, 0.36)]),
            shoulder: h([(0, 0.48), (0.03, 0.62), (0.10, 0.70), (0.30, 0.76), (0.44, 0.80), (0.60, 0.83),
                         (0.85, 0.85), (0.96, 0.82), (1, 0.66)]),
            roof: h([(0.43, 0.80), (0.47, 0.96), (0.52, 1.14), (0.58, 1.225), (0.66, 1.215), (0.72, 1.13),
                     (0.78, 0.84)]),
            cabin: 0.43...0.78, roofPanel: 0.53...0.76,
            axles: [0.197, 0.787], wheelRadius: 0.31, wheelWidth: 0.205, track: 1.50,
            cladding: 0, glassBase: 0.84, glassTop: 0.74, endExponent: 5,
            grilleY: 0.40 * s, grilleHeight: 0.15 * s, grilleWidth: 0.62,
            headlightY: 0.60 * s, taillightY: 0.69 * s, darkRoof: true)
    }

    /// Square 1990s off-roader (Mitsubishi Pajero V20 long wheelbase): flat bonnet, upright
    /// windscreen, flat roof, vertical tailgate, high ground clearance. Taken from a side photo.
    static func offroader(_ p: CarProfile) -> CarShape {
        let s = Float(p.height) / 1.85
        func h(_ pts: [(Float, Float)]) -> Curve { Curve(pts.map { ($0.0, $0.1 * s) }) }
        var shape = CarShape(
            length: Float(p.length), width: Float(p.width),
            bottom: h([(0, 0.58), (0.03, 0.46), (0.08, 0.36), (0.92, 0.36), (0.97, 0.44), (1, 0.48)]),
            shoulder: h([(0, 0.92), (0.012, 1.0), (0.04, 1.04), (0.27, 1.10), (0.30, 1.17), (0.34, 1.20),
                         (0.96, 1.21), (0.985, 1.17), (1, 1.0)]),
            roof: h([(0.285, 1.12), (0.30, 1.32), (0.345, 1.60), (0.39, 1.77), (0.43, 1.83), (0.60, 1.85),
                     (0.90, 1.85), (0.95, 1.83), (0.966, 1.62), (0.975, 1.20)]),
            cabin: 0.285...0.975, roofPanel: 0.42...0.955,
            axles: [0.143, 0.758], wheelRadius: 0.385, wheelWidth: 0.235, track: 1.47,
            cladding: 0.09 * s, glassBase: 0.93, glassTop: 0.86, endExponent: 12,
            grilleY: 0.93 * s, grilleHeight: 0.19 * s, grilleWidth: 0.78,
            headlightY: 0.93 * s, taillightY: 0.98 * s, darkRoof: false)
        shape.lamp = Lamps(lit: 0.11, housing: 0.19, front: (0.50, 0.84), rear: (0.70, 0.88),
                           rearLit: 0.28, rearHousing: 0.32)
        shape.offroader = true
        return shape
    }

    static func forProfile(_ p: CarProfile) -> CarShape {
        if p.id == "pajero" { return offroader(p) }
        return p.height < 1.4 ? roadster(p) : suv(p)
    }
}

/// Smooth interpolation through key points without overshoot (monotone cubic Hermite).
struct Curve {
    private let xs: [Float]
    private let ys: [Float]
    private let ms: [Float]

    init(_ points: [(Float, Float)]) {
        let pts = points.sorted { $0.0 < $1.0 }
        xs = pts.map(\.0)
        ys = pts.map(\.1)
        let n = pts.count
        var d = [Float](repeating: 0, count: max(n - 1, 0))
        for i in 0..<max(n - 1, 0) { d[i] = (ys[i + 1] - ys[i]) / (xs[i + 1] - xs[i]) }
        var m = [Float](repeating: 0, count: n)
        if n > 1 {
            m[0] = d[0]
            m[n - 1] = d[n - 2]
            for i in 1..<(n - 1) { m[i] = d[i - 1] * d[i] <= 0 ? 0 : (d[i - 1] + d[i]) / 2 }
            for i in 0..<(n - 1) where d[i] == 0 {
                m[i] = 0
                m[i + 1] = 0
            }
            for i in 0..<(n - 1) where d[i] != 0 {
                let a = m[i] / d[i], b = m[i + 1] / d[i]
                let r = a * a + b * b
                if r > 9 {
                    let k = 3 / r.squareRoot()
                    m[i] = k * a * d[i]
                    m[i + 1] = k * b * d[i]
                }
            }
        }
        ms = m
    }

    func callAsFunction(_ x: Float) -> Float {
        guard let first = xs.first, let last = xs.last else { return 0 }
        if x <= first { return ys[0] }
        if x >= last { return ys[ys.count - 1] }
        var i = 0
        while xs[i + 1] < x { i += 1 }
        let h = xs[i + 1] - xs[i], s = (x - xs[i]) / h
        let s2 = s * s, s3 = s2 * s
        return (2 * s3 - 3 * s2 + 1) * ys[i] + (s3 - 2 * s2 + s) * h * ms[i]
            + (-2 * s3 + 3 * s2) * ys[i + 1] + (s3 - s2) * h * ms[i + 1]
    }
}

/// One cross-section of a loft: a rounded trapezoid (narrower or wider at the top).
struct Section {
    var bottom: Float
    var top: Float
    var bottomHalfWidth: Float
    var topHalfWidth: Float
    var bottomRadius: Float
    var topRadius: Float
}

enum Loft {
    /// Points per corner arc; every ring has `4 * (arc + 1)` points.
    static let arc = 6

    /// Ring for a section at depth `z`, counter-clockwise when seen from behind the car (+z).
    static func ring(_ s: Section, z: Float) -> [SIMD3<Float>] {
        let h = max(s.top - s.bottom, 0)
        let rb = max(0, min(s.bottomRadius, h * 0.49, s.bottomHalfWidth))
        let rt = max(0, min(s.topRadius, h * 0.49, s.topHalfWidth))
        let corners: [(SIMD2<Float>, Float, Float)] = [
            ([s.bottomHalfWidth - rb, s.bottom + rb], rb, -.pi / 2),
            ([s.topHalfWidth - rt, s.top - rt], rt, 0),
            ([-(s.topHalfWidth - rt), s.top - rt], rt, .pi / 2),
            ([-(s.bottomHalfWidth - rb), s.bottom + rb], rb, .pi),
        ]
        var pts: [SIMD3<Float>] = []
        pts.reserveCapacity(4 * (arc + 1))
        for (c, r, start) in corners {
            for k in 0...arc {
                let a = start + Float(k) / Float(arc) * (.pi / 2)
                pts.append([c.x + r * cos(a), c.y + r * sin(a), z])
            }
        }
        return pts
    }

    /// Mesh through consecutive rings (all with the same point count), with smooth normals.
    static func mesh(rings: [[SIMD3<Float>]], name: String) -> MeshResource? {
        guard let n = rings.first?.count, rings.count > 1 else { return nil }
        var positions: [SIMD3<Float>] = []
        positions.reserveCapacity(rings.count * n)
        for r in rings { positions.append(contentsOf: r) }
        var indices: [UInt32] = []
        indices.reserveCapacity((rings.count - 1) * n * 6)
        for i in 0..<(rings.count - 1) {
            for j in 0..<n {
                let a = UInt32(i * n + j), b = UInt32(i * n + (j + 1) % n)
                let c = UInt32((i + 1) * n + j), d = UInt32((i + 1) * n + (j + 1) % n)
                indices += [a, b, c, b, d, c]
            }
        }
        // Close the ends with fans so the shell is watertight.
        for (ring, flip) in [(0, true), (rings.count - 1, false)] {
            let centre = rings[ring].reduce(SIMD3<Float>(repeating: 0), +) / Float(n)
            let ci = UInt32(positions.count)
            positions.append(centre)
            for j in 0..<n {
                let a = UInt32(ring * n + j), b = UInt32(ring * n + (j + 1) % n)
                indices += flip ? [ci, b, a] : [ci, a, b]
            }
        }
        var normals = [SIMD3<Float>](repeating: .zero, count: positions.count)
        for f in stride(from: 0, to: indices.count, by: 3) {
            let i0 = Int(indices[f]), i1 = Int(indices[f + 1]), i2 = Int(indices[f + 2])
            let nrm = simd_cross(positions[i1] - positions[i0], positions[i2] - positions[i0])
            normals[i0] += nrm
            normals[i1] += nrm
            normals[i2] += nrm
        }
        normals = normals.map { simd_length($0) > 1e-9 ? simd_normalize($0) : [0, 1, 0] }
        var desc = MeshDescriptor(name: name)
        desc.positions = MeshBuffers.Positions(positions)
        desc.normals = MeshBuffers.Normals(normals)
        desc.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [desc])
    }

    /// Lofts `section(t)` over `range`, sampled at `count` stations.
    static func mesh(shape: CarShape, range: ClosedRange<Float>, count: Int, name: String,
                     section: (Float) -> Section) -> MeshResource? {
        let rings = (0..<count).map { i -> [SIMD3<Float>] in
            let t = range.lowerBound + (range.upperBound - range.lowerBound) * Float(i) / Float(count - 1)
            return ring(section(t), z: shape.z(t))
        }
        return mesh(rings: rings, name: name)
    }
}
