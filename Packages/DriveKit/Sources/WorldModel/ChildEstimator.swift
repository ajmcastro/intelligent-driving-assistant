import DriveCore
import Foundation

/// Child or adult (M4), from three cues, each wrong too often on its own:
///
/// - *Proportions*: a child's head is a larger share of their height. Measured from body poses as
///   eyes-to-ankles over eyes-to-neck: about 7 for adults (2 % below 5.5) and 5–6 for young
///   children. People sitting or crouching read low too.
/// - *Beside someone taller*: walking next to a person whose feet are on the same image row (the
///   same distance), their height ratio is just the box-height ratio, true on slopes and kerbs.
/// - *Shorter than the people around*: the height learned from the ground cue, over the median of
///   the other people seen in the last seconds. On the first drives absolute heights were often
///   0.6–1.1 m for adults (downhill streets, raised pavements), so only the ratio is used.
///
/// Two of three make a child, and the track stays one. On the 12 Dec town drive this marked 13
/// people: 4 children, 3 sitting or crouching, 2 riders missed as riders, 4 adults on steep
/// streets. A wrong mark only makes the pedestrian alert a little earlier.
public struct ChildEstimator: Sendable {
    public struct Config: Sendable {
        /// Boxes shorter than this (pixels) give no proportions: the joints are too coarse.
        public var minPosePixels = 80.0
        public var minPoses = 5
        public var maxProportion = 6.0
        public var minBeside = 3
        public var maxBesideRatio = 0.8
        public var maxHeightRatio = 0.8
        /// Readings kept per cue.
        public var memory = 40
        public init() {}
    }

    public var config = Config()
    private var proportions: [Double] = []
    private var beside: [Double] = []
    private var heightRatio: Double?
    public private(set) var isChild = false

    public init() {}

    /// Eyes-to-ankles over eyes-to-neck from one pose (box units: the ratio doesn't need pixels);
    /// nil when a joint is missing or the box is under `minPosePixels` tall.
    public static func proportion(_ r: PoseReading, imageHeight: Double, config: Config = Config()) -> Double? {
        guard r.h * imageHeight >= config.minPosePixels, let neck = r.joint("neck", minConfidence: 0.5) else { return nil }
        let eyes = ["leftEye", "rightEye"].compactMap { r.joint($0, minConfidence: 0.5) }
        let ankles = ["leftAnkle", "rightAnkle"].compactMap { r.joint($0, minConfidence: 0.5) }
        guard !eyes.isEmpty, !ankles.isEmpty else { return nil }
        let eye = eyes.map(\.y).reduce(0, +) / Double(eyes.count)
        let ankle = ankles.map(\.y).reduce(0, +) / Double(ankles.count)
        let head = neck.y - eye
        guard head > 0.02, ankle > neck.y else { return nil }
        return (ankle - eye) / head
    }

    public mutating func add(proportion: Double) { push(&proportions, proportion) }
    public mutating func add(besideRatio: Double) { push(&beside, besideRatio) }
    public mutating func set(heightRatio: Double?) { if let heightRatio { self.heightRatio = heightRatio } }

    /// Updates and returns the decision.
    @discardableResult
    public mutating func decide() -> Bool {
        guard !isChild else { return true }
        let c = config
        var cues = 0
        if proportions.count >= c.minPoses, Self.median(proportions) < c.maxProportion { cues += 1 }
        if beside.count >= c.minBeside, Self.median(beside) < c.maxBesideRatio { cues += 1 }
        if let r = heightRatio, r < c.maxHeightRatio { cues += 1 }
        isChild = cues >= 2
        return isChild
    }

    private func push(_ list: inout [Double], _ v: Double) {
        list.append(v)
        if list.count > config.memory { list.removeFirst(list.count - config.memory) }
    }

    static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}
