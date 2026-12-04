import Foundation

/// 1-D constant-velocity Kalman filter (state: position, velocity).
///
/// Process noise is white acceleration with standard deviation `accelStd` (units/s²). Small and
/// closed-form, so trackers can run hundreds of these per frame. Used per box coordinate in the
/// tracker (as SORT/ByteTrack do, but with the axes decoupled).
public struct KalmanCV: Sendable, Equatable {
    public private(set) var x: Double
    public private(set) var v: Double
    // Covariance [[p00, p01], [p01, p11]].
    public private(set) var p00: Double
    public private(set) var p01: Double
    public private(set) var p11: Double

    public init(x: Double, v: Double = 0, posStd: Double, velStd: Double) {
        self.x = x
        self.v = v
        p00 = posStd * posStd
        p01 = 0
        p11 = velStd * velStd
    }

    public var posStd: Double { sqrt(max(p00, 0)) }
    public var velStd: Double { sqrt(max(p11, 0)) }

    public mutating func predict(dt: Double, accelStd: Double) {
        guard dt > 0 else { return }
        let q = accelStd * accelStd
        let dt2 = dt * dt
        x += v * dt
        p00 += 2 * dt * p01 + dt2 * p11 + q * dt2 * dt2 / 4
        p01 += dt * p11 + q * dt2 * dt / 2
        p11 += q * dt2
    }

    /// Updates with a position measurement of standard deviation `measStd`.
    public mutating func update(_ z: Double, measStd: Double) {
        let s = p00 + measStd * measStd
        guard s > 0 else { return }
        let k0 = p00 / s, k1 = p01 / s
        let y = z - x
        x += k0 * y
        v += k1 * y
        let n00 = (1 - k0) * p00
        let n01 = (1 - k0) * p01
        let n11 = p11 - k1 * p01
        p00 = n00
        p01 = n01
        p11 = n11
    }

    /// Normalised innovation squared for a measurement (≈ χ² with 1 dof): large means "doesn't fit".
    public func mahalanobis2(_ z: Double, measStd: Double) -> Double {
        let s = p00 + measStd * measStd
        return s > 0 ? (z - x) * (z - x) / s : .infinity
    }
}

/// 1-D constant-acceleration Kalman filter (state: position, velocity, acceleration).
///
/// Process noise is white jerk with standard deviation `jerkStd` (units/s³). Used for the range to
/// each tracked object, so closing speed and closing acceleration (lead car braking) come out of
/// the same filter.
public struct KalmanCA: Sendable, Equatable {
    public private(set) var state: [Double]  // x, v, a
    public private(set) var p: [Double]  // 3×3 row-major

    public init(x: Double, v: Double = 0, a: Double = 0, posStd: Double, velStd: Double, accStd: Double) {
        state = [x, v, a]
        p = [posStd * posStd, 0, 0, 0, velStd * velStd, 0, 0, 0, accStd * accStd]
    }

    public var x: Double { state[0] }
    public var v: Double { state[1] }
    public var a: Double { state[2] }
    public var posStd: Double { sqrt(max(p[0], 0)) }
    public var velStd: Double { sqrt(max(p[4], 0)) }
    public var accStd: Double { sqrt(max(p[8], 0)) }

    public mutating func predict(dt: Double, jerkStd: Double) {
        guard dt > 0 else { return }
        let f: [Double] = [1, dt, dt * dt / 2, 0, 1, dt, 0, 0, 1]
        state = Self.mul(f, state)
        // Q for white jerk: q * [dt^5/20 dt^4/8 dt^3/6; dt^4/8 dt^3/3 dt^2/2; dt^3/6 dt^2/2 dt]
        let q = jerkStd * jerkStd
        let d2 = dt * dt, d3 = d2 * dt, d4 = d3 * dt, d5 = d4 * dt
        let qm: [Double] = [d5 / 20, d4 / 8, d3 / 6, d4 / 8, d3 / 3, d2 / 2, d3 / 6, d2 / 2, dt].map { $0 * q }
        let fp = Self.mul3(f, p)
        let fpft = Self.mul3(fp, Self.transpose(f))
        p = zip(fpft, qm).map { $0 + $1 }
    }

    public mutating func update(_ z: Double, measStd: Double) {
        let r = measStd * measStd
        let s = p[0] + r
        guard s > 0 else { return }
        let k = [p[0] / s, p[3] / s, p[6] / s]
        let y = z - state[0]
        for i in 0..<3 { state[i] += k[i] * y }
        // P = (I − K H) P with H = [1 0 0]
        let row0 = [p[0], p[1], p[2]]
        var n = p
        for i in 0..<3 {
            for j in 0..<3 { n[i * 3 + j] -= k[i] * row0[j] }
        }
        p = n
    }

    public func mahalanobis2(_ z: Double, measStd: Double) -> Double {
        let s = p[0] + measStd * measStd
        return s > 0 ? (z - state[0]) * (z - state[0]) / s : .infinity
    }

    private static func mul(_ m: [Double], _ v: [Double]) -> [Double] {
        (0..<3).map { i in m[i * 3] * v[0] + m[i * 3 + 1] * v[1] + m[i * 3 + 2] * v[2] }
    }

    private static func mul3(_ a: [Double], _ b: [Double]) -> [Double] {
        var r = [Double](repeating: 0, count: 9)
        for i in 0..<3 {
            for j in 0..<3 {
                r[i * 3 + j] = a[i * 3] * b[j] + a[i * 3 + 1] * b[3 + j] + a[i * 3 + 2] * b[6 + j]
            }
        }
        return r
    }

    private static func transpose(_ m: [Double]) -> [Double] {
        [m[0], m[3], m[6], m[1], m[4], m[7], m[2], m[5], m[8]]
    }
}
