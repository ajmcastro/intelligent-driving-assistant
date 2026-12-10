import Foundation

/// `labels.json`: what should (or should not) happen in a session, for evaluating the risk rules.
/// Written by the synthetic scenarios now; for real drives, by hand when cutting event clips (M2
/// task 10).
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

    public var scenario: String?
    public var expectations: [Expectation]

    public init(scenario: String? = nil, expectations: [Expectation]) {
        self.scenario = scenario
        self.expectations = expectations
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
