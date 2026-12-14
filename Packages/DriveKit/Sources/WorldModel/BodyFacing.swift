import DriveCore
import Foundation

/// Which way a person's body faces (M4, from body pose), as an angle in the image's terms: 0° =
/// towards the camera, ±180° = away, +90° = towards the image's right, −90° = its left.
///
/// - *Towards or away, and how much*: shoulders look as wide as about 0.75 of the torso's height
///   seen from the front or back and narrow side-on, which gives |cos|; which shoulder is on which
///   side of the image gives its sign.
/// - *Left or right*: someone facing the image's right shows the camera their own left side, so
///   their left joints (ear, eye, shoulder, hip, knee…) are seen with more confidence than their
///   right ones; the nose's offset from the shoulders' middle adds to it when the face is visible.
public struct FacingEstimator: Sendable {
    public struct Config: Sendable {
        public var window = 1.0
        public var minVotes = 3
        /// Length of the mean of the votes' unit vectors (1 = all agree) needed.
        public var minAgreement = 0.6
        /// Shoulder width over torso height seen square-on.
        public var squareRatio = 0.75
        /// Closer to square-on than this (|cos|), left and right don't matter.
        public var squareCos = 0.92
        /// Weight of the nose's offset (in torso heights) against the confidence asymmetry, and
        /// the least evidence for a side.
        public var noseWeight = 1.5
        public var minSideEvidence = 0.03
        public init() {}
    }

    public var config = Config()
    private var votes: [(t: Double, angle: Double)] = []

    public init() {}

    static let sides = ["Ear", "Eye", "Shoulder", "Elbow", "Wrist", "Hip", "Knee", "Ankle"]

    /// Facing angle (degrees) from one pose; nil when unclear. `imageAspect` = image width /
    /// height in pixels.
    public static func angle(_ r: PoseReading, imageAspect: Double, config: Config = Config()) -> Double? {
        guard let ls = r.joint("leftShoulder"), let rs = r.joint("rightShoulder") else { return nil }
        let hipY: Double
        if let lh = r.joint("leftHip"), let rh = r.joint("rightHip") { hipY = (lh.y + rh.y) / 2 }
        else if let root = r.joint("root") { hipY = root.y }
        else { return nil }
        let xScale = r.w / r.h * imageAspect  // box x units → box heights
        let torso = hipY - (ls.y + rs.y) / 2
        guard torso > 0.1 else { return nil }  // lying, bent over or a wrong pose
        // Facing the camera, a person's left shoulder is on the image's right.
        let width = (ls.x - rs.x) * xScale
        let cos = min(1, abs(width) / torso / config.squareRatio) * (width > 0 ? 1 : -1)
        if abs(cos) > config.squareCos { return cos > 0 ? 0 : 180 }
        let conf = { (name: String) in r.j[name].map { $0[2] } ?? 0 }
        let asymmetry = sides.reduce(0) { $0 + conf("left" + $1) - conf("right" + $1) } / Double(sides.count)
        let nose = r.joint("nose", minConfidence: 0.3).map { ($0.x - (ls.x + rs.x) / 2) * xScale / torso } ?? 0
        let evidence = asymmetry + config.noseWeight * nose
        guard abs(evidence) >= config.minSideEvidence else { return nil }
        let sin = (1 - cos * cos).squareRoot() * (evidence > 0 ? 1 : -1)
        return atan2(sin, cos) * 180 / .pi
    }

    /// Adds this frame's angle (nil = pose not read or unclear) and returns the voted angle: the
    /// direction of the mean of the last second's unit vectors, when they agree enough.
    public mutating func add(t: Double, _ angle: Double?) -> Double? {
        if let angle { votes.append((t, angle)) }
        return state(at: t)
    }

    public mutating func state(at t: Double) -> Double? {
        votes.removeAll { $0.t < t - config.window }
        guard votes.count >= config.minVotes else { return nil }
        let n = Double(votes.count)
        let c = votes.reduce(0) { $0 + Foundation.cos($1.angle * .pi / 180) } / n
        let s = votes.reduce(0) { $0 + Foundation.sin($1.angle * .pi / 180) } / n
        guard (c * c + s * s).squareRoot() >= config.minAgreement else { return nil }
        return (atan2(s, c) * 180 / .pi).rounded()
    }
}
