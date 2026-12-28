import Foundation

// MARK: - ClipAppend
// Pure merge-append (Foundation-only). Alfred pattern: Cmd+C+C appends the
// new copy to the previous clip instead of replacing it, so multi-part
// selections accumulate. Joining honors the clipboard byte cap; oversize
// joins are rejected (nil) so the store never silently truncates.

enum ClipAppend {
    /// Alfred-style separator between appended parts.
    static let separator = "\n\n"

    /// Joins `existing` + `new`, or returns nil when blank or over `cap`.
    static func join(existing: String, new: String, cap: Int) -> String? {
        let fresh = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fresh.isEmpty else { return nil }
        let combined = existing.isEmpty ? fresh : existing + separator + fresh
        guard combined.utf8.count <= cap else { return nil }
        return combined
    }
}
