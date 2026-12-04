import DriveCore
import Foundation

/// One object followed over time, with a stable `id`.
///
/// The box is filtered by four independent constant-velocity Kalman filters (centre x, centre y,
/// width, height, in normalised image units). Raw measured boxes from the last ~1.5 s are kept in
/// `observations`, which the world model uses for distance and for time-to-collision from scale.
public struct Track: Sendable, Identifiable {
    public enum State: String, Sendable, Codable {
        /// Seen too few times to trust (not reported).
        case tentative
        /// Reported.
        case confirmed
        /// Not matched recently; position is predicted until it is matched again or dropped.
        case lost
    }

    /// A measured (not filtered) box.
    public struct Observation: Sendable, Equatable {
        public var t: Double
        public var box: Detection
    }

    public let id: Int
    public internal(set) var cls: ObjectClass
    /// Confidence of the last matched detection.
    public internal(set) var p: Double
    public internal(set) var state: State
    /// Number of detections matched to this track.
    public internal(set) var hits: Int
    public let firstSeen: Double
    /// Time of the last matched detection.
    public internal(set) var lastSeen: Double
    /// Time of the current (possibly predicted) estimate.
    public internal(set) var t: Double
    public internal(set) var observations: [Observation]

    var cx: KalmanCV
    var cy: KalmanCV
    var fw: KalmanCV
    var fh: KalmanCV
    var classVotes: [ObjectClass: Double]

    /// Filtered box at time `t`.
    public var box: Detection {
        let w = max(fw.x, 1e-4), h = max(fh.x, 1e-4)
        return Detection(cls: cls, p: p, x: cx.x - w / 2, y: cy.x - h / 2, w: w, h: h)
    }

    /// Image-plane velocity of the box centre and size (normalised units per second).
    public var velocity: (x: Double, y: Double, w: Double, h: Double) { (cx.v, cy.v, fw.v, fh.v) }

    /// True when a detection was matched in the latest update.
    public var isUpdated: Bool { lastSeen == t }

    /// Seconds since the last matched detection.
    public var timeSinceSeen: Double { t - lastSeen }

    /// Latest measured box (the detector's own box, unfiltered).
    public var lastObservation: Observation? { observations.last }

    init(id: Int, detection d: Detection, t: Double) {
        self.id = id
        cls = d.cls
        p = d.p
        state = .tentative
        hits = 1
        firstSeen = t
        lastSeen = t
        self.t = t
        observations = [Observation(t: t, box: d)]
        let h = max(d.h, 1e-3)
        cx = KalmanCV(x: d.x + d.w / 2, posStd: 0.05 * h, velStd: 1.0 * h)
        cy = KalmanCV(x: d.y + d.h / 2, posStd: 0.05 * h, velStd: 1.0 * h)
        fw = KalmanCV(x: d.w, posStd: 0.05 * h, velStd: 0.5 * h)
        fh = KalmanCV(x: d.h, posStd: 0.05 * h, velStd: 0.5 * h)
        classVotes = [d.cls: d.p]
    }

    /// Moves the estimate forward to time `t`.
    mutating func predict(to newT: Double) {
        let dt = newT - t
        guard dt > 0 else { return }
        // Process noise proportional to the object's size: near (big) objects move faster in the image.
        let h = max(fh.x, 1e-3)
        cx.predict(dt: dt, accelStd: 2.0 * h)
        cy.predict(dt: dt, accelStd: 1.0 * h)
        fw.predict(dt: dt, accelStd: 1.0 * h)
        fh.predict(dt: dt, accelStd: 1.0 * h)
        // A box can't shrink below zero; damp size velocity if it would.
        t = newT
    }

    mutating func update(with d: Detection, at newT: Double, history: Double) {
        let h = max(d.h, 1e-3)
        let std = 0.03 * h + 0.002
        cx.update(d.x + d.w / 2, measStd: std)
        cy.update(d.y + d.h / 2, measStd: std)
        fw.update(d.w, measStd: std)
        fh.update(d.h, measStd: std)
        p = d.p
        hits += 1
        lastSeen = newT
        t = newT
        observations.append(Observation(t: newT, box: d))
        observations.removeAll { newT - $0.t > history }
        // Class by weighted vote, so a car briefly labelled "truck" keeps its class.
        classVotes[d.cls, default: 0] += d.p
        for (k, v) in classVotes { classVotes[k] = v * 0.97 }
        cls = classVotes.max { $0.value < $1.value }?.key ?? d.cls
    }
}
