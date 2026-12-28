import Foundation

// MARK: - SequentialQueue
// Pure sequential-paste cursor (Foundation-only). Extracted from
// Utilities.nextSequentialPasteItem so the wrap/expiry rules are tested
// without a live history store. Raycast pattern: each fire pastes the
// next item most-recent-first; the cursor resets after 30s idle, when the
// history length changes, or when it runs past the end.

struct SequentialQueue {
    var index: Int = 0
    var expiry: Date? = nil
    var lastCount: Int = 0
    static let timeout: TimeInterval = 30

    /// Returns the next position to paste for a history of `count` items,
    /// or nil when the queue is exhausted (caller resets + stops). Passing
    /// a different `count` than last time resets first (new copy arrived).
    mutating func next(count: Int, now: Date = Date()) -> Int? {
        guard count > 0 else { reset(); return nil }
        if count != lastCount {
            index = 0
            expiry = nil
        }
        lastCount = count
        if let expiry, expiry < now {
            index = 0
        }
        guard index < count else {
            reset()
            lastCount = count
            return nil
        }
        let position = index
        index += 1
        expiry = now.addingTimeInterval(Self.timeout)
        return position
    }

    mutating func reset() {
        index = 0
        expiry = nil
    }
}
