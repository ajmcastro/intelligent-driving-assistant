import Foundation

/// Runs async work on inputs one at a time, keeping only the newest waiting input.
///
/// The camera delivers 30 frames per second whatever the detector manages. If the detector is
/// busy when a frame arrives, the frame waits in a single slot; a newer frame replaces it (the old
/// one is counted as skipped). Freshness matters more than completeness: a 300 ms old frame is
/// useless for a warning. See docs/03-architecture.md §3.2.
///
/// Swift note: state is guarded by a lock so `submit` can be called from the camera's queue while
/// results are delivered from a background task.
public final class LatestOnlyRunner<Input: Sendable, Output: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var pending: Input?
    private var skippedCount = 0
    private var processedCount = 0
    private let work: @Sendable (Input) async -> Output
    private let deliver: @Sendable (Input, Output) -> Void

    /// - Parameters:
    ///   - work: the job, e.g. running the detector on a frame.
    ///   - deliver: called with each input and its result, on a background task.
    public init(work: @escaping @Sendable (Input) async -> Output,
                deliver: @escaping @Sendable (Input, Output) -> Void) {
        self.work = work
        self.deliver = deliver
    }

    /// Inputs dropped because a newer one arrived while the runner was busy.
    public var skipped: Int { lock.withLock { skippedCount } }
    /// Inputs processed so far.
    public var processed: Int { lock.withLock { processedCount } }

    /// Hands in a new input. Never blocks.
    public func submit(_ input: Input) {
        let start: Bool = lock.withLock {
            if busy {
                if pending != nil { skippedCount += 1 }
                pending = input
                return false
            }
            busy = true
            return true
        }
        if start { run(input) }
    }

    /// Drops the waiting input, if any (e.g. when the user seeks in a replay).
    public func clearPending() {
        lock.withLock { pending = nil }
    }

    private func run(_ input: Input) {
        Task.detached(priority: .userInitiated) { [self] in
            var current = input
            while true {
                let output = await work(current)
                deliver(current, output)
                let next: Input? = lock.withLock {
                    processedCount += 1
                    guard let p = pending else {
                        busy = false
                        return nil
                    }
                    pending = nil
                    return p
                }
                guard let next else { return }
                current = next
            }
        }
    }
}
