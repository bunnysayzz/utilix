import Foundation

// MARK: - WorkCancellation
//
// One cancellable-work flag for every long file job (archives, compression,
// rename batches, backup import/export). The work runs on a global queue while
// the UI stays responsive, so the flag is written from the main thread and read
// on that queue: a lock is the cheapest correct owner for that.
//
// Formerly `ArchiveCancellation`, which lived in ArchiveZip.swift. Promoted to
// Core when the compress and rename batches needed the same thing, so there is
// one implementation rather than three copies that drift.

final class WorkCancellation {
    private let lock = NSLock()
    private var flag = false

    func cancel() {
        lock.lock(); flag = true; lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return flag
    }
}
