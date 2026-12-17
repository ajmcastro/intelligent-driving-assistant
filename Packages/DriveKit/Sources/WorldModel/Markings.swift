import DriveCore
import Foundation

/// A crossing or stop line on the ground, in the car's frame (M3).
public struct GroundMarking: Sendable, Codable, Equatable, Identifiable {
    public var id: Int
    public var kind: MarkingKind
    /// Distance (m) from the camera to the near edge, along the road; the far edge for crossings.
    public var near: Double
    public var far: Double?
    /// Lateral extent (m, right positive) at the near edge.
    public var left: Double
    public var right: Double
    public var p: Double
    /// Last time the image showed it (host time); between sightings it is moved by the ego speed,
    /// so it stays known after it disappears under the bonnet.
    public var lastSeen: Double
    public var sightings: Int

    /// Does it cross the car's own lane (x = 0 ± half a lane)?
    public var inPath: Bool { left < 1.2 && right > -1.2 }
}

/// Turns image-space markings into `GroundMarking`s and keeps them over frames.
public struct MarkingTracker: Sendable {
    public struct Config: Sendable {
        public var minDistance = 2.0
        public var maxDistance = 60.0
        /// A crossing's depth (near to far edge, m): Portuguese ones are 2.5–6 m; outside this
        /// range the pair is not a crossing and the near edge is taken as a stop line.
        public var crossingDepth = 1.8...8.0
        /// Sightings before a marking is reported.
        public var confirmations = 2
        /// How far (m, or share of the distance) a sighting may be from the prediction.
        public var matchAbsolute = 2.5
        public var matchRelative = 0.2
        /// Unconfirmed markings are dropped after this long unseen (s); confirmed ones are
        /// carried until passed, for at most `carry` seconds.
        public var hold = 0.6
        /// ...or this many lane reads, if longer (1.2 s hot, when the lane model runs 5 times a second):
        /// a stop line found in only some reads was otherwise never seen twice in time. Hot replay of
        /// the five drives to 15 Dec: 67 → 68 of 94 warnings, false alerts unchanged; cool and
        /// every-frame runs keep the 0.6 s.
        public var holdReads = 6.0
        public var carry = 5.0
        public var alpha = 0.5
        public init() {}
    }

    public var config: Config
    private var markings: [GroundMarking] = []
    private var lastT: Double?
    private var lastRead: Double?
    /// Typical time between lane reads (`lanesRead` not false), smoothed.
    private var readInterval = 0.1
    private var nextID = 1

    public init(config: Config = Config()) {
        self.config = config
    }

    public mutating func reset() {
        markings = []
        lastT = nil
        lastRead = nil
        readInterval = 0.1
    }

    /// Ground position of one image marking, or nil when off the road model.
    public func ground(_ m: RoadMarking, cameraHeight h: Double, pitch: Double, intrinsics k: CameraIntrinsics)
        -> (kind: MarkingKind, near: Double, far: Double?, left: Double, right: Double)?
    {
        func edge(_ e: [[Double]]) -> (z: Double, left: Double, right: Double)? {
            guard e.count == 2, e[0].count == 2, e[1].count == 2 else { return nil }
            let row = (e[0][1] + e[1][1]) / 2 * Double(k.height)
            guard let z = Geometry.groundDistance(imageRow: row, cameraHeight: h, pitch: pitch, intrinsics: k) else {
                return nil
            }
            return (z, Geometry.lateralOffset(imageColumn: e[0][0] * Double(k.width), distance: z, intrinsics: k),
                    Geometry.lateralOffset(imageColumn: e[1][0] * Double(k.width), distance: z, intrinsics: k))
        }
        guard let n = edge(m.near), (config.minDistance...config.maxDistance).contains(n.z) else { return nil }
        if m.kind == .crossing, let f = m.far.flatMap(edge), config.crossingDepth.contains(f.z - n.z) {
            return (.crossing, n.z, f.z, n.left, n.right)
        }
        return (.stopLine, n.z, nil, n.left, n.right)
    }

    /// - Parameter speed: ego speed (m/s), to move markings between sightings.
    public mutating func update(_ road: RoadFrame?, t: Double, speed: Double?, cameraHeight h: Double, pitch: Double,
                                intrinsics k: CameraIntrinsics) -> [GroundMarking] {
        let c = config
        let dt = lastT.map { t - $0 } ?? 0
        if dt < 0 || dt > 2 { markings = [] }
        lastT = t
        let moved = max(0, speed ?? 0) * max(0, dt)
        for i in markings.indices {
            markings[i].near -= moved
            markings[i].far = markings[i].far.map { $0 - moved }
        }

        if let road, road.lanesRead != false {
            if let r = lastRead, t - r > 0, t - r < 2 { readInterval += 0.2 * (t - r - readInterval) }
            lastRead = t
        }
        let hold = max(c.hold, c.holdReads * readInterval)

        var matched = Set<Int>()
        for m in road?.markings ?? [] {
            guard let g = ground(m, cameraHeight: h, pitch: pitch, intrinsics: k) else { continue }
            let tolerance = max(c.matchAbsolute, c.matchRelative * g.near)
            let best = markings.indices.filter { i in
                !matched.contains(markings[i].id) && markings[i].kind == g.kind
                    && abs(markings[i].near - g.near) < tolerance
                    && min(markings[i].right, g.right) > max(markings[i].left, g.left)
            }.min { abs(markings[$0].near - g.near) < abs(markings[$1].near - g.near) }
            // The same paint is read as a crossing when its far edge is found and as a stop line
            // when not: a stop-line reading at a crossing's near edge also counts for the crossing,
            // and a new crossing takes over the sightings of a stop line at its near edge. Otherwise
            // its sightings split between two markings and, at the lane model's live rate, it was
            // often not confirmed in time (crossing reminders 23 → 18 of 24 at nominal heat).
            let twin = markings.indices.first { i in
                markings[i].kind != g.kind && !matched.contains(markings[i].id)
                    && abs(markings[i].near - g.near) < tolerance
                    && min(markings[i].right, g.right) > max(markings[i].left, g.left)
            }
            if g.kind == .stopLine, let j = twin, markings[j].kind == .crossing {
                markings[j].sightings += 1
                markings[j].lastSeen = t
                matched.insert(markings[j].id)
            }
            if let i = best {
                let a = c.alpha
                var o = markings[i]
                o.near += a * (g.near - o.near)
                if let f = g.far { o.far = o.far.map { $0 + a * (f - $0) } ?? f }
                o.left += a * (g.left - o.left)
                o.right += a * (g.right - o.right)
                o.p += a * (m.p - o.p)
                o.lastSeen = t
                o.sightings += 1
                markings[i] = o
                matched.insert(o.id)
            } else {
                let earlier = g.kind == .crossing ? twin.map { markings[$0].sightings } ?? 0 : 0
                let o = GroundMarking(id: nextID, kind: g.kind, near: g.near, far: g.far, left: g.left, right: g.right,
                                      p: m.p, lastSeen: t, sightings: 1 + earlier)
                nextID += 1
                markings.append(o)
                matched.insert(o.id)
            }
        }

        markings.removeAll { m in
            let passed = (m.far ?? m.near) < -1
            let confirmed = m.sightings >= c.confirmations
            return passed || t - m.lastSeen > (confirmed ? c.carry : hold)
        }
        return markings.filter { $0.sightings >= c.confirmations }.sorted { $0.near < $1.near }
    }
}
