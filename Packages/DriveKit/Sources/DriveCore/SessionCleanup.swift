import Foundation

/// Which recorded drives to delete to free space on the phone (M6). Pure: the app passes the
/// sessions and the free space, shows the plan, and deletes only after the driver confirms it (or,
/// when automatic clean-up is turned on, without asking).
///
/// Rules, in order:
/// - never a drive marked "Keep", nor one recorded in the last `protectHours` (not copied yet);
/// - drives older than `maxAgeDays` go;
/// - then, while free space is below `minFreeBytes`, the oldest remaining go, demo drives first.
public struct SessionCleanup: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public var id: String
        public var created: Date
        public var bytes: Int64
        public var kept: Bool
        public var synthetic: Bool

        public init(id: String, created: Date, bytes: Int64, kept: Bool = false, synthetic: Bool = false) {
            (self.id, self.created, self.bytes, self.kept, self.synthetic) = (id, created, bytes, kept, synthetic)
        }
    }

    public enum Reason: String, Sendable { case old, space }

    /// nil = keep drives whatever their age.
    public var maxAgeDays: Int?
    /// Free space to keep for the next drive (a 1-hour drive is about 6 GB).
    public var minFreeBytes: Int64
    public var protectHours: Double

    public init(maxAgeDays: Int? = 30, minFreeBytes: Int64 = 12_000_000_000, protectHours: Double = 24) {
        self.maxAgeDays = maxAgeDays
        self.minFreeBytes = minFreeBytes
        self.protectHours = protectHours
    }

    /// The drives to delete, oldest first, with why.
    public func plan(_ items: [Item], freeBytes: Int64, now: Date = Date()) -> [(item: Item, reason: Reason)] {
        let deletable = items.filter { !$0.kept && now.timeIntervalSince($0.created) >= protectHours * 3600 }
        var out: [(Item, Reason)] = []
        var free = freeBytes
        if let maxAgeDays {
            for i in deletable.sorted(by: { $0.created < $1.created })
            where now.timeIntervalSince(i.created) > Double(maxAgeDays) * 86_400 {
                out.append((i, .old))
                free += i.bytes
            }
        }
        let taken = Set(out.map(\.0.id))
        let rest = deletable.filter { !taken.contains($0.id) }
            .sorted { ($0.synthetic ? 0 : 1, $0.created) < ($1.synthetic ? 0 : 1, $1.created) }
        for i in rest where free < minFreeBytes {
            out.append((i, .space))
            free += i.bytes
        }
        return out.sorted { $0.0.created < $1.0.created }
    }
}
