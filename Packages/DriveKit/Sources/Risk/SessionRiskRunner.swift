import DriveCore
import Foundation
import Replay
import WorldModel

/// Runs the full pipeline (tracking → world model → risk → alerts) over a recorded session's
/// detections, with the ego state rebuilt from the session's own sensor logs. Used by
/// `ida-replay risk` / `eval` and by the tests.
public enum SessionRiskRunner {
    public struct Result: Sendable {
        public var tracks: [TracksFrame]
        public var events: [AlertEvent]
        /// Host time of the first video frame (event times in labels are relative to it).
        public var videoStart: Double
    }

    /// - Parameter detections: frames to use; default the live detections saved in the session.
    public static func run(_ session: RecordedSession, detections: [DetectionFrame]? = nil,
                           car: CarProfile? = nil) -> Result {
        let car = car ?? session.meta.car ?? .cx5
        let k = session.meta.camera?.intrinsics ?? CameraIntrinsics.fromHorizontalFOV(degrees: 68, width: 1920, height: 1080)
        var pipeline = DrivePipeline(car: car)
        var tracks: [TracksFrame] = []
        var events: [AlertEvent] = []
        for frame in (detections ?? session.detections).sorted(by: { $0.t < $1.t }) {
            let ego = EgoEstimator.ego(at: frame.t, location: session.location(at: frame.t),
                                       recentMotion: Array(session.motions(from: frame.t - 0.3, to: frame.t)),
                                       fallbackPitch: car.pitch)
            let out = pipeline.process(frame, ego: ego, intrinsics: k)
            tracks.append(TracksFrame(out.snapshot))
            events += out.events
        }
        return Result(tracks: tracks, events: events, videoStart: session.startTime ?? 0)
    }
}

/// Checks alerts against `labels.json`.
public enum LabelEvaluator {
    public struct Outcome: Sendable, CustomStringConvertible {
        public var expectation: SessionLabels.Expectation
        public var passed: Bool
        /// For "should warn": first matching alert, seconds from the video start.
        public var warnedAt: Double?
        /// Seconds of warning before the event (positive = early enough if ≥ lead).
        public var margin: Double?
        /// For "should not warn": alerts that started in the window.
        public var falseAlerts: Int

        public var description: String {
            let e = expectation
            if e.shouldWarn {
                guard let w = warnedAt, let m = margin else {
                    return "\(passed ? "PASS" : "FAIL")  should warn (\(e.kinds.joined(separator: "/"))) — no alert"
                }
                return "\(passed ? "PASS" : "FAIL")  should warn: alert at \(String(format: "%.2f", w)) s, "
                    + "\(String(format: "%.2f", m)) s before the event (need ≥ \(String(format: "%.1f", e.lead)) s)"
            }
            return "\(passed ? "PASS" : "FAIL")  should not warn: \(falseAlerts) alert(s)"
        }
    }

    public static func evaluate(_ labels: SessionLabels, events: [AlertEvent], videoStart: Double) -> [Outcome] {
        let starts = events.filter { $0.event == .start }
        return labels.expectations.map { e in
            let matching = starts.filter { s in
                e.kinds.isEmpty ? s.level >= .warning : e.kinds.contains(s.kind.rawValue)
            }
            if e.shouldWarn {
                let first = matching.map { $0.t - videoStart }.min()
                let margin = zip([first], [e.eventTime]).compactMap { w, ev -> Double? in
                    guard let w, let ev else { return nil }
                    return ev - w
                }.first
                return Outcome(expectation: e, passed: (margin ?? -1) >= e.lead, warnedAt: first, margin: margin,
                               falseAlerts: 0)
            }
            let inWindow = matching.filter { s in
                let rel = s.t - videoStart
                return rel >= (e.from ?? -.infinity) && rel <= (e.to ?? .infinity)
            }
            return Outcome(expectation: e, passed: inWindow.isEmpty, warnedAt: nil, margin: nil,
                           falseAlerts: inWindow.count)
        }
    }
}
