import DriveCore
import Foundation
import Testing

@Suite struct SessionCleanupTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func day(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }
    let gb: Int64 = 1_000_000_000

    @Test func oldDrivesGoUnlessKept() {
        let items = [
            SessionCleanup.Item(id: "old", created: day(40), bytes: gb),
            SessionCleanup.Item(id: "old-kept", created: day(50), bytes: gb, kept: true),
            SessionCleanup.Item(id: "new", created: day(3), bytes: gb),
        ]
        let plan = SessionCleanup(maxAgeDays: 30).plan(items, freeBytes: 100 * gb, now: now)
        #expect(plan.map(\.item.id) == ["old"])
        #expect(plan.first?.reason == .old)
    }

    @Test func spaceFreesOldestDemoFirstAndStops() {
        let items = [
            SessionCleanup.Item(id: "a", created: day(10), bytes: 4 * gb),
            SessionCleanup.Item(id: "b", created: day(5), bytes: 4 * gb),
            SessionCleanup.Item(id: "demo", created: day(2), bytes: gb, synthetic: true),
            SessionCleanup.Item(id: "today", created: now.addingTimeInterval(-3600), bytes: 6 * gb),
        ]
        // 7 GB free, 12 needed: the demo (1) then the oldest drive (4) → 12.
        let plan = SessionCleanup(maxAgeDays: nil, minFreeBytes: 12 * gb).plan(items, freeBytes: 7 * gb, now: now)
        #expect(Set(plan.map(\.item.id)) == ["demo", "a"])
        #expect(plan.allSatisfy { $0.reason == .space })
        // Today's drive is never offered, however short of space.
        let tight = SessionCleanup(maxAgeDays: nil, minFreeBytes: 100 * gb).plan(items, freeBytes: 0, now: now)
        #expect(!tight.map(\.item.id).contains("today"))
    }

    @Test func nothingWhenSpaceIsFine() {
        let items = [SessionCleanup.Item(id: "a", created: day(10), bytes: gb)]
        #expect(SessionCleanup().plan(items, freeBytes: 50 * gb, now: now).isEmpty)
    }
}
