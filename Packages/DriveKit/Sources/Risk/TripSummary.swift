import DriveCore
import Foundation
import Replay

/// What happened on one drive, for the parked trip-summary screen (M5): distance and speeds, the
/// route, and the key moments (alerts and hard braking) with where they happened, so each can be
/// replayed.
public struct TripSummary: Sendable {
    public struct Moment: Sendable, Identifiable, Equatable {
        public enum What: Sendable, Equatable {
            case alert(HazardKind)
            /// Braking at `g` (positive) from the motion log.
            case hardBrake(g: Double)
        }

        public var id: Int
        public var what: What
        /// Highest level reached (hard braking counts as Warning).
        public var level: AlertLevel
        /// Host time it started.
        public var t: Double
        /// Seconds from the start of the video.
        public var videoTime: Double
        /// How long the alert stayed on (s); nil for hard braking.
        public var seconds: Double?
        /// Distance to the hazard when it started (m).
        public var distance: Double?
        /// The rule's figure (km/h over the limit for speeding).
        public var value: Double?
        public var child: Bool?
        public var latitude: Double?
        public var longitude: Double?

        /// Short pt-PT text, as the alert pill showed it.
        public var text: String {
            switch what {
            case .alert(let kind): kind.text(child: child)
            case .hardBrake: "Travagem forte"
            }
        }
    }

    /// Key moments less than `episodeGap` apart, taken as one event ("Atenção à frente" then
    /// "Trave!" for the same car): what the summary lists and marks on the map.
    public struct Episode: Sendable, Identifiable, Equatable {
        public var moments: [Moment]
        public var id: Int { moments[0].id }
        /// The highest-level moment (the earliest of those).
        public var lead: Moment {
            moments.reduce(moments[0]) { $1.level > $0.level ? $1 : $0 }
        }
        /// Seconds from the start of the video to the first moment.
        public var videoTime: Double { moments[0].videoTime }
    }

    /// Where the alerts came from.
    public enum AlertSource: String, Sendable {
        /// `alerts.jsonl`, what the driver saw and heard.
        case recorded
        /// The pipeline run again over the saved detections (demo drives, sessions without alerts.jsonl).
        case recomputed
        case none
    }

    public var duration: Double
    /// Metres along the route.
    public var distance: Double
    /// Seconds at more than 5 km/h.
    public var movingTime: Double
    /// m/s.
    public var maxSpeed: Double?
    /// m/s, distance over moving time.
    public var averageSpeed: Double?
    /// GPS fixes thinned to about one every 10 m, for drawing.
    public var route: [(lat: Double, lon: Double)]
    /// Alerts (one per alert, at its highest level) and hard braking, in time order.
    public var moments: [Moment]
    public var alertSource: AlertSource

    /// Moments worth replaying: Warning and Critical alerts and hard braking.
    public var keyMoments: [Moment] { moments.filter { $0.level >= .warning } }

    /// Key moments grouped into episodes.
    public var episodes: [Episode] {
        var out: [Episode] = []
        var lastT = -Double.infinity
        for m in keyMoments {
            if !out.isEmpty, m.t - lastT < Self.episodeGap {
                out[out.count - 1].moments.append(m)
            } else {
                out.append(Episode(moments: [m]))
            }
            lastT = max(lastT, m.t + (m.seconds ?? 0))
        }
        return out
    }

    public func count(_ level: AlertLevel) -> Int {
        moments.filter { if case .alert = $0.what { $0.level == level } else { false } }.count
    }

    /// Braking harder than this (g) is a key moment. Normal braking is below 0.2 g; 0.3 g is firm.
    public static let hardBrakeG = 0.3
    /// Key moments closer than this (s, from the end of one alert to the start of the next) are one episode.
    public static let episodeGap = 4.0
    /// Fixes less accurate than this (m) are left out of distance and route.
    static let maxAccuracy = 30.0

    /// Builds the summary. `events` overrides the session's alerts (tests); otherwise
    /// `alerts.jsonl` is used when the live pipeline ran, and the pipeline is run again when not.
    public static func build(_ session: RecordedSession, events: [AlertEvent]? = nil) -> TripSummary {
        let videoStart = session.startTime ?? session.locations.first?.t ?? 0
        var source = AlertSource.recorded
        var alertEvents = events ?? []
        if events == nil {
            // The live pipeline ran while recording when tracks.jsonl has lines: then alerts.jsonl is
            // the full record, even when empty. Demo drives and old sessions have empty files.
            let url = session.folder.appending(path: SessionLayout.alerts)
            alertEvents = (try? JSONLines.readIfPresent(AlertEvent.self, from: url)) ?? []
            if alertEvents.isEmpty, fileSize(session.folder.appending(path: SessionLayout.tracks)) == 0,
               !session.detections.isEmpty {
                alertEvents = SessionRiskRunner.run(session).events
                source = .recomputed
            } else if alertEvents.isEmpty, session.detections.isEmpty {
                source = .none
            }
        }

        // Distance, speeds, route from GPS.
        let fixes = session.locations.filter { $0.hAcc >= 0 && $0.hAcc <= maxAccuracy }
        var distance = 0.0, moving = 0.0, movingDistance = 0.0, maxSpeed: Double?
        var route: [(lat: Double, lon: Double)] = []
        for (i, f) in fixes.enumerated() {
            if f.speed >= 0 { maxSpeed = max(maxSpeed ?? 0, f.speed) }
            if i > 0 {
                let p = fixes[i - 1]
                let step = Geo.metres(p.lat, p.lon, f.lat, f.lon)
                let dt = f.t - p.t
                // A jump faster than 70 m/s (250 km/h) is a bad fix, not driving.
                if dt > 0, step / dt < 70 {
                    distance += step
                    // The average uses only steps while moving: a fix jumping about while the car
                    // stands would otherwise add distance without time.
                    if max(p.speed, f.speed) > 5 / 3.6 {
                        moving += dt
                        movingDistance += step
                    }
                }
            }
            if let last = route.last, Geo.metres(last.lat, last.lon, f.lat, f.lon) < 10, i != fixes.count - 1 { continue }
            route.append((f.lat, f.lon))
        }

        // One moment per alert id, at its highest level.
        var byID: [Int: Moment] = [:]
        var order: [Int] = []
        for e in alertEvents.sorted(by: { $0.t < $1.t }) {
            switch e.event {
            case .start:
                let fix = session.location(at: e.t) ?? fixes.first
                byID[e.id] = Moment(id: e.id, what: .alert(e.kind), level: e.level, t: e.t, videoTime: e.t - videoStart,
                                    distance: e.d, value: e.value, child: e.kid, latitude: fix?.lat, longitude: fix?.lon)
                order.append(e.id)
            case .escalate:
                if let m = byID[e.id], e.level > m.level {
                    byID[e.id]?.level = e.level
                    if e.value != nil { byID[e.id]?.value = e.value }
                }
            case .end:
                if let m = byID[e.id] { byID[e.id]?.seconds = e.t - m.t }
            }
        }
        var moments = order.compactMap { byID[$0] }

        // Hard braking: deceleration is positive when braking (sign confirmed on real drives).
        let nextID = (moments.map(\.id).max() ?? 0) + 1
        for (i, b) in BrakeEventFinder.find(in: session, threshold: hardBrakeG).enumerated() where b.deceleration > 0 {
            let fix = session.location(at: b.hostTime)
            moments.append(Moment(id: nextID + i, what: .hardBrake(g: b.deceleration), level: .warning, t: b.hostTime,
                                  videoTime: b.hostTime - videoStart, latitude: fix?.lat, longitude: fix?.lon))
        }
        moments.sort { $0.t < $1.t }

        var duration = session.meta.duration ?? ((session.endTime ?? 0) - (session.startTime ?? 0))
        if duration <= 0, let a = session.locations.first, let b = session.locations.last { duration = b.t - a.t }
        return TripSummary(duration: duration, distance: distance, movingTime: moving, maxSpeed: maxSpeed,
                           averageSpeed: moving > 10 ? movingDistance / moving : nil, route: route, moments: moments,
                           alertSource: source)
    }
}

private func fileSize(_ url: URL) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
}

/// Great-circle distance, enough for metres between GPS fixes.
enum Geo {
    static func metres(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = 6_371_000.0, rad = Double.pi / 180
        let dLat = (lat2 - lat1) * rad, dLon = (lon2 - lon1) * rad
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1 * rad) * cos(lat2 * rad) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(a)))
    }
}
