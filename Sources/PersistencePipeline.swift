import Foundation

/// Serializes every debounced background save (snippets/QR/compressor/
/// rename/temp-note/clipboard) onto ONE utility queue with per-key
/// coalescing, and — the load-bearing part — lets quit/reset/clear paths
/// JOIN in-flight writes before persisting or wiping.
///
/// The bug it fixes: the old code fanned six `DispatchWorkItem`s onto a
/// shared queue and the flush path cancelled *pending* items only. An
/// already-running (stale) snapshot could finish AFTER the flush's
/// synchronous re-read, clobbering fresh state (lost typing/copies), and a
/// reset's disk wipe could be followed by a stale in-flight save,
/// resurrecting just-deleted data. `cancelAll() + drain()` closes both
/// windows: cancel stops the queued, drain blocks until the running
/// finishes, and only then does the caller write or wipe.
///
/// Ordering contract (single serial queue):
/// - schedule → cancel → drain ⇒ cancelled work never runs, in-flight
///   finishes, and anything scheduled after drain lands last.
/// - Same-key schedule REPLACES pending work (debounce coalescing).
/// - Writes are idempotent full-state snapshots, so last-writer-wins is
///   the correct merge — no versioning needed.
///
/// Threading: schedule/cancel/drain are safe from any thread (the pending
/// table is lock-guarded). drain() BLOCKS the caller — it must never be
/// called from work running on this pipeline's own queue (debug builds
/// trap loudly on that misuse instead of deadlocking silently).
final class PersistencePipeline {
    /// Per-key debounce delay, mirroring the old 0.75s window: bursts of
    /// typing/copies coalesce into one disk write; quit inside the window
    /// still lands via the flush path.
    static let defaultDelay: TimeInterval = 0.75

    private let queue: DispatchQueue
    private let queueKey = DispatchSpecificKey<Void>()
    private let delay: TimeInterval
    private let lock = NSLock()
    private var pending: [String: DispatchWorkItem] = [:]

    init(label: String = "utilix.persistence", delay: TimeInterval = defaultDelay) {
        queue = DispatchQueue(label: label, qos: .utility)
        queue.setSpecific(key: queueKey, value: ())
        self.delay = delay
    }

    /// Schedules `work` after the debounce delay, replacing any still-
    /// pending work under the same key. Work already executing is NOT
    /// interrupted (DispatchWorkItem.cancel can't stop a running block) —
    /// callers that need "nothing older lands after this point" follow
    /// with drain().
    func schedule(key: String, work: @escaping () -> Void) {
        let item = DispatchWorkItem(block: work)
        lock.lock()
        pending[key]?.cancel()
        pending[key] = item
        lock.unlock()
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Drops pending (not-yet-started) work for one key.
    func cancel(key: String) {
        lock.lock()
        pending[key]?.cancel()
        pending[key] = nil
        lock.unlock()
    }

    /// Drops all pending (not-yet-started) work.
    func cancelAll() {
        lock.lock()
        for item in pending.values { item.cancel() }
        pending.removeAll()
        lock.unlock()
    }

    /// Blocks until every in-flight and queued item on the pipeline has
    /// finished. After cancelAll() + drain() returns, no older write can
    /// land — the caller owns the next write. Must not be called from the
    /// pipeline's own queue.
    func drain() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        queue.sync {}
    }

    /// Test seam: how many keys still have pending (uncancelled) work.
    func pendingCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return pending.count
    }
}
