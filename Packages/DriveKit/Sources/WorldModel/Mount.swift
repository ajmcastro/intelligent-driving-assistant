import DriveCore
import Foundation

/// Measures, while driving, where the phone points sideways and how far it sits from the middle of
/// the car.
///
/// Pitch and roll come from gravity, but gravity says nothing about left and right. On the first
/// real drives the phone was turned by 2.6° one way and 2.7° the other, which moves a car 20 m
/// ahead by almost a metre: enough to put parked cars in our lane. On a straight road the lane
/// lines run parallel to the car, so their average slope is the phone's angle; the middle of the
/// lane, on average, is the middle of the car.
public struct MountEstimator: Sendable {
    public struct Config: Sendable {
        /// Only when clearly driving straight: speed (m/s) and turn rate (rad/s).
        public var minSpeed = 7.0
        public var maxYawRate = 0.012
        /// Lines must be seen over this length (m).
        public var minSpan = 8.0
        /// Larger slopes are bends or wrong lines.
        public var maxSlope = 0.15
        /// Samples needed before the result is used, and kept for the median.
        public var needed = 60
        public var keep = 600
        /// Largest believable offset from the car's middle (m).
        public var maxOffset = 0.6
        public init() {}
    }

    public var config = Config()
    /// Sideways angle (rad, as a slope): where the car's forward direction lies in the image,
    /// positive = right of its centre (the phone is turned to the left).
    public private(set) var heading = 0.0
    /// Middle of the car relative to the camera (m, positive = the phone is left of the middle).
    public private(set) var offset = 0.0
    private var slopes: [Double] = []
    private var centres: [Double] = []
    private var added = 0

    public init() {}

    /// Starts from an earlier drive's result, used until this drive has measured enough itself.
    public init(heading: Double, offset: Double) {
        self.heading = heading
        self.offset = max(-config.maxOffset, min(config.maxOffset, offset))
    }

    /// Measured on this drive (not only carried over from an earlier one).
    public var measured: Bool { slopes.count >= config.needed }

    /// - Parameter lines: lane lines fitted *without* the heading correction.
    public mutating func update(_ lines: [LaneBoundary], ego: EgoState) {
        let c = config
        guard let v = ego.speed, v >= c.minSpeed, abs(ego.yawRate) <= c.maxYawRate else { return }
        // Slope between two points inside the seen part (a fitted c1 alone also absorbs curvature).
        let seen = lines.compactMap { l -> (x: Double, slope: Double)? in
            let a = max(l.zMin, 4), b = min(l.zMax, 30)
            guard b - a >= c.minSpan else { return nil }
            let slope = (l.x(at: b) - l.x(at: a)) / (b - a)
            return abs(slope) < c.maxSlope ? (l.x(at: 6) - 6 * slope, slope) : nil
        }
        // x is now the line's position beside the car.
        let left = seen.filter { (-3.5)...(-0.5) ~= $0.x }.max { $0.x < $1.x }
        let right = seen.filter { 0.5...3.5 ~= $0.x }.min { $0.x < $1.x }
        for l in [left, right].compactMap({ $0 }) { Self.append(l.slope, to: &slopes, keep: c.keep) }
        if let l = left, let r = right, 2.6...4.2 ~= r.x - l.x {
            Self.append((l.x + r.x) / 2, to: &centres, keep: c.keep)
        }
        guard left != nil || right != nil else { return }
        added += 1
        guard added % 10 == 0 else { return }  // the median is cheap but not free
        if slopes.count >= c.needed { heading = Self.median(slopes) }
        if centres.count >= c.needed { offset = max(-c.maxOffset, min(c.maxOffset, Self.median(centres))) }
    }

    private static func append(_ v: Double, to a: inout [Double], keep: Int) {
        a.append(v)
        if a.count > keep { a.removeFirst(a.count - keep) }
    }

    private static func median(_ a: [Double]) -> Double { a.sorted()[a.count / 2] }
}
