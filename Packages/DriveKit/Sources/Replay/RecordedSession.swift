import DriveCore
import Foundation

/// A recorded drive loaded from disk: metadata plus every sensor log.
public struct RecordedSession: Sendable {
    public let folder: URL
    public let meta: SessionMeta
    public let frames: [FrameRecord]
    public let locations: [LocationSample]
    public let motions: [MotionSample]
    public let headings: [HeadingSample]
    public let devices: [DeviceSample]
    /// Detections made live while recording (M1+); empty for older sessions.
    public let detections: [DetectionFrame]
    /// Lanes, lights and signs seen live (M3); empty for older sessions.
    public let road: [RoadFrame]
    /// Once-a-second performance while recording (M1+): rates, latency, heat, memory.
    public let perf: [PerfSample]
    /// Day or night from the frames' exposure (`DaylightEstimator.timeline`).
    public let daylight: [(t: Double, isDay: Bool)]

    public init(folder: URL) throws {
        self.folder = folder
        meta = try SessionMeta.read(from: folder)
        func url(_ name: String) -> URL { folder.appending(path: name) }
        frames = try JSONLines.readIfPresent(FrameRecord.self, from: url(SessionLayout.frames))
        locations = try JSONLines.readIfPresent(LocationSample.self, from: url(SessionLayout.location))
            .sorted { $0.t < $1.t }
        motions = try JSONLines.readIfPresent(MotionSample.self, from: url(SessionLayout.motion))
        headings = try JSONLines.readIfPresent(HeadingSample.self, from: url(SessionLayout.heading))
        devices = try JSONLines.readIfPresent(DeviceSample.self, from: url(SessionLayout.device))
        detections = try JSONLines.readIfPresent(DetectionFrame.self, from: url(SessionLayout.detections))
            .sorted { $0.t < $1.t }
        road = try JSONLines.readIfPresent(RoadFrame.self, from: url(SessionLayout.road)).sorted { $0.t < $1.t }
        perf = try JSONLines.readIfPresent(PerfSample.self, from: url(SessionLayout.perf)).sorted { $0.t < $1.t }
        daylight = DaylightEstimator.timeline(frames)
    }

    /// Whether it was daylight at `t`; nil when the frames hold no exposure.
    public func isDay(at t: Double) -> Bool? {
        guard !daylight.isEmpty else { return nil }
        let i = Self.firstIndex(daylight, atOrAfter: t + 1e-9, time: \.t)
        return daylight[max(0, i - 1)].isDay
    }

    /// The road frame analysed together with the detection frame at `t` (same timestamp), if any.
    public func road(exactlyAt t: Double) -> RoadFrame? {
        let i = Self.firstIndex(road, atOrAfter: t - 1e-6, time: \.t)
        return i < road.count && abs(road[i].t - t) < 1e-6 ? road[i] : nil
    }

    public var videoURL: URL { folder.appending(path: SessionLayout.video) }

    /// Host time of the first video frame.
    public var startTime: Double? { frames.first?.t }
    public var endTime: Double? { frames.last?.t }

    /// Host time for a position in the video file (seconds from the start of the video).
    public func hostTime(videoTime: Double) -> Double? {
        startTime.map { $0 + videoTime }
    }

    /// Camera intrinsics valid at frame `index` (latest change at or before it, else meta).
    public func intrinsics(atFrame index: Int) -> CameraIntrinsics? {
        var result = meta.camera?.intrinsics
        for f in frames where f.i <= index {
            if let k = f.intrinsics { result = k }
        }
        return result
    }

    // MARK: - Lookups by time

    public func location(at t: Double) -> LocationSample? { Self.latest(locations, at: t, time: \.t) }
    public func motion(at t: Double) -> MotionSample? { Self.latest(motions, at: t, time: \.t) }
    public func heading(at t: Double) -> HeadingSample? { Self.latest(headings, at: t, time: \.t) }
    public func device(at t: Double) -> DeviceSample? { Self.latest(devices, at: t, time: \.t) }
    public func detections(at t: Double) -> DetectionFrame? { Self.latest(detections, at: t, time: \.t) }

    /// Motion samples with from ≤ t ≤ to.
    public func motions(from: Double, to: Double) -> ArraySlice<MotionSample> {
        let lo = Self.firstIndex(motions, atOrAfter: from, time: \.t)
        let hi = Self.firstIndex(motions, atOrAfter: to.nextUp, time: \.t)
        return motions[lo..<max(lo, hi)]
    }

    static func firstIndex<T>(_ items: [T], atOrAfter t: Double, time: KeyPath<T, Double>) -> Int {
        var lo = 0, hi = items.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if items[mid][keyPath: time] < t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Latest element with time ≤ t (binary search; `items` must be sorted by time).
    static func latest<T>(_ items: [T], at t: Double, time: KeyPath<T, Double>) -> T? {
        var lo = 0
        var hi = items.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if items[mid][keyPath: time] <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo > 0 ? items[lo - 1] : nil
    }

    // MARK: - Merged stream

    /// All samples merged into one time-ordered stream, as they would arrive live.
    public func events() -> [ReplayEvent] {
        var all: [ReplayEvent] = []
        all.reserveCapacity(frames.count + locations.count + motions.count + headings.count + devices.count)
        all += frames.map(ReplayEvent.frame)
        all += locations.map(ReplayEvent.location)
        all += motions.map(ReplayEvent.motion)
        all += headings.map(ReplayEvent.heading)
        all += devices.map(ReplayEvent.device)
        return all.sorted { $0.time < $1.time }
    }
}

public enum ReplayEvent: Sendable {
    case frame(FrameRecord)
    case location(LocationSample)
    case motion(MotionSample)
    case heading(HeadingSample)
    case device(DeviceSample)

    public var time: Double {
        switch self {
        case .frame(let s): s.t
        case .location(let s): s.t
        case .motion(let s): s.t
        case .heading(let s): s.t
        case .device(let s): s.t
        }
    }

    public var kind: String {
        switch self {
        case .frame: "frame"
        case .location: "location"
        case .motion: "motion"
        case .heading: "heading"
        case .device: "device"
        }
    }
}
