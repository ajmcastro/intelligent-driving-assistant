import Foundation

/// `labels.json`: what should (or should not) happen in a session, for evaluating the risk rules.
/// Written by the synthetic scenarios, and for real drives by `ida-label` (ml/) from answered clips.
public struct SessionLabels: Codable, Sendable, Equatable {
    public struct Expectation: Codable, Sendable, Equatable {
        /// True: an alert of one of `kinds` must start at least `lead` seconds before `eventTime`
        /// (and not before `from`, so an earlier false alert doesn't count as the warning).
        /// False: no alert of `kinds` (empty = any warning or critical alert) between `from` and `to`.
        public var shouldWarn: Bool
        /// Hazard kinds (`fcw`, `brake`, `headway`, `lead_braking`); empty = any.
        public var kinds: [String]
        /// Seconds from the start of the video: the moment a collision would happen with no reaction.
        public var eventTime: Double?
        /// Required warning time before `eventTime` (s).
        public var lead: Double
        /// Window, seconds from the start of the video (nil = open). `to` is only for `shouldWarn == false`.
        public var from: Double?
        public var to: Double?
        public var note: String?

        enum CodingKeys: String, CodingKey {
            case shouldWarn = "should_warn", kinds, eventTime = "event_time", lead, from, to, note
        }

        public init(shouldWarn: Bool, kinds: [String] = [], eventTime: Double? = nil, lead: Double = 1.5,
                    from: Double? = nil, to: Double? = nil, note: String? = nil) {
            self.shouldWarn = shouldWarn
            self.kinds = kinds
            self.eventTime = eventTime
            self.lead = lead
            self.from = from
            self.to = to
            self.note = note
        }
    }

    /// A vehicle's turn signal as a person saw it in the video (`ida-label`), to score the app's
    /// reading (`WorldObject.turnSignal`).
    public struct Signal: Codable, Sendable, Equatable {
        public struct Box: Codable, Sendable, Equatable {
            public var x, y, w, h: Double
            public init(x: Double, y: Double, w: Double, h: Double) { (self.x, self.y, self.w, self.h) = (x, y, w, h) }
        }
        /// Seconds from the start of the video when `box` (normalised, top-left origin) was the vehicle.
        public var t: Double
        public var box: Box
        /// `left`, `right`, `hazard`, or `none` (lamps clearly visible and not blinking).
        public var side: String
        /// Window it blinked in (or didn't), seconds from the start of the video.
        public var from: Double
        public var to: Double
        public var note: String?

        public init(t: Double, box: Box, side: String, from: Double, to: Double, note: String? = nil) {
            (self.t, self.box, self.side, self.from, self.to, self.note) = (t, box, side, from, to, note)
        }
    }

    public var scenario: String?
    public var expectations: [Expectation]
    public var signals: [Signal]?
    /// Conditions the clock and the sensors can't tell, for the evaluation report's breakdown
    /// (e.g. `rain`, `fog`, `glare`). Day/night and speed bands are worked out from the session.
    public var tags: [String]?

    public init(scenario: String? = nil, expectations: [Expectation], signals: [Signal]? = nil, tags: [String]? = nil) {
        self.scenario = scenario
        self.expectations = expectations
        self.signals = signals
        self.tags = tags
    }

    public static func read(from folder: URL) throws -> SessionLabels? {
        let url = folder.appending(path: SessionLayout.labels)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(SessionLabels.self, from: Data(contentsOf: url))
    }

    public func write(to folder: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: folder.appending(path: SessionLayout.labels))
    }
}
