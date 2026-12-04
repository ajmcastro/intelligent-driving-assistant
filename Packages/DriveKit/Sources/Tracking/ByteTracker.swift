import DriveCore
import Foundation

/// Multi-object tracker in the style of ByteTrack (Zhang et al., 2022).
///
/// Each frame:
/// 1. Every track's box is predicted forward to the frame time (Kalman, constant velocity).
/// 2. **High-confidence** detections are matched to all tracks by IoU.
/// 3. **Low-confidence** detections are matched to the tracks still unmatched. This is ByteTrack's
///    key idea: a partly hidden car often comes back with a low score, and using it keeps the ID
///    instead of dropping the track.
/// 4. Unmatched high-confidence detections start new (tentative) tracks; tracks not seen for
///    `maxLostTime` are removed.
///
/// Matching is greedy by IoU (best pairs first) rather than Hungarian: with a few dozen objects
/// the results are practically the same and it is simpler. Times are host seconds, so a frame rate
/// that varies (skipped frames) is handled naturally.
public struct ByteTracker: Sendable {
    public struct Config: Sendable {
        /// Detections at or above this start tracks and are matched first.
        public var highThreshold = 0.5
        /// Detections between this and `highThreshold` only extend existing tracks.
        public var lowThreshold = 0.2
        /// Minimum IoU (predicted box vs detection) for a first-round match.
        public var matchIoU = 0.2
        /// Minimum IoU for a low-confidence match (stricter: they are less reliable).
        public var lowMatchIoU = 0.4
        /// Detections needed before a track is reported.
        public var confirmHits = 2
        /// A tentative track not matched within this time is dropped.
        public var tentativeTimeout = 0.25
        /// A confirmed track not matched for this long is dropped.
        public var maxLostTime = 1.0
        /// Measured boxes kept per track.
        public var history = 1.5
        /// A gap longer than this between frames (e.g. after a seek) resets the tracker.
        public var resetGap = 2.0

        public init() {}
    }

    public var config: Config
    public private(set) var tracks: [Track] = []
    public private(set) var lastTime: Double?
    private var nextID = 1

    public init(config: Config = Config()) {
        self.config = config
    }

    public mutating func reset() {
        tracks = []
        lastTime = nil
    }

    /// Tracks worth reporting: confirmed, or recently lost (their predicted box is still useful).
    public var reported: [Track] { tracks.filter { $0.state != .tentative } }

    /// Feeds one frame of detections; returns the reported tracks at the frame time.
    @discardableResult
    public mutating func update(_ frame: DetectionFrame) -> [Track] {
        let t = frame.t
        if let last = lastTime, t < last || t - last > config.resetGap { reset() }
        lastTime = t

        for i in tracks.indices { tracks[i].predict(to: t) }

        let dets = frame.det.filter { $0.p >= config.lowThreshold }
        let high = dets.indices.filter { dets[$0].p >= config.highThreshold }
        let low = dets.indices.filter { dets[$0].p < config.highThreshold }

        // Round 1: high detections ↔ all tracks (confirmed and lost first, then tentative).
        let allTracks = Array(tracks.indices)
        let (m1, unmatchedTracks1, unmatchedHigh) = Self.match(tracks: allTracks, dets: high, in: tracks, dets,
                                                                minIoU: config.matchIoU)
        for (ti, di) in m1 { tracks[ti].update(with: dets[di], at: t, history: config.history) }

        // Round 2: low detections ↔ remaining non-tentative tracks.
        let remaining = unmatchedTracks1.filter { tracks[$0].state != .tentative }
        let (m2, _, _) = Self.match(tracks: remaining, dets: low, in: tracks, dets, minIoU: config.lowMatchIoU)
        for (ti, di) in m2 { tracks[ti].update(with: dets[di], at: t, history: config.history) }

        // States.
        for i in tracks.indices {
            if tracks[i].isUpdated {
                if tracks[i].state == .tentative, tracks[i].hits >= config.confirmHits { tracks[i].state = .confirmed }
                if tracks[i].state == .lost { tracks[i].state = .confirmed }
            } else if tracks[i].state == .confirmed {
                tracks[i].state = .lost
            }
        }
        tracks.removeAll { tr in
            switch tr.state {
            case .tentative: tr.timeSinceSeen > config.tentativeTimeout
            case .lost, .confirmed: tr.timeSinceSeen > config.maxLostTime
            }
        }
        // Boxes predicted off-image are gone.
        tracks.removeAll { tr in
            let b = tr.box
            return b.x > 1 || b.y > 1 || b.x + b.w < 0 || b.y + b.h < 0
        }

        // New tracks from unmatched high detections.
        for di in unmatchedHigh {
            tracks.append(Track(id: nextID, detection: dets[di], t: t))
            nextID += 1
        }
        return reported
    }

    /// Greedy IoU matching between track indices and detection indices.
    static func match(tracks trackIdx: [Int], dets detIdx: [Int], in tracks: [Track], _ dets: [Detection],
                      minIoU: Double) -> (pairs: [(Int, Int)], unmatchedTracks: [Int], unmatchedDets: [Int]) {
        var candidates: [(iou: Double, ti: Int, di: Int)] = []
        let boxes = Dictionary(uniqueKeysWithValues: trackIdx.map { ($0, tracks[$0].box) })
        for ti in trackIdx {
            let tb = boxes[ti]!
            for di in detIdx where Self.compatible(tracks[ti].cls, dets[di].cls) {
                let v = tb.iou(dets[di])
                if v >= minIoU { candidates.append((v, ti, di)) }
            }
        }
        // Prefer confirmed tracks on ties, then higher IoU.
        candidates.sort { a, b in
            if a.iou != b.iou { return a.iou > b.iou }
            return tracks[a.ti].hits > tracks[b.ti].hits
        }
        var usedT = Set<Int>(), usedD = Set<Int>()
        var pairs: [(Int, Int)] = []
        for c in candidates where !usedT.contains(c.ti) && !usedD.contains(c.di) {
            pairs.append((c.ti, c.di))
            usedT.insert(c.ti)
            usedD.insert(c.di)
        }
        return (pairs, trackIdx.filter { !usedT.contains($0) }, detIdx.filter { !usedD.contains($0) })
    }

    /// Classes the detector confuses with each other may continue the same track.
    static func compatible(_ a: ObjectClass, _ b: ObjectClass) -> Bool {
        family(a) == family(b)
    }

    static func family(_ c: ObjectClass) -> Int {
        switch c {
        case .car, .truck, .bus, .train: 0
        case .bicycle, .motorcycle: 1
        case .person: 2
        case .animal: 3
        case .trafficLight: 4
        case .stopSign: 5
        }
    }
}
