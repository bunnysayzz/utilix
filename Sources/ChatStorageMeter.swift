import Foundation

// MARK: - ChatStorageMeter
// Pure chat-storage math (Foundation-only). Caps live here so engines,
// views, and tests share one source of truth, no magic numbers scattered
// across the view model and MemoryManager.
//
// Caps: 25MB total store (JSON + images), 2MB text per session, 512KB per
// image, 3MB images per session. Images persist downscaled (Phase C);
// text trims oldest-first with notice (Phase D).

enum ChatStorageMeter {
    static let storeCapBytes = 25 * 1024 * 1024
    static let sessionTextCapBytes = 2 * 1024 * 1024
    static let maxImageBytes = 512 * 1024
    static let sessionImageCapBytes = 3 * 1024 * 1024
    static let maxSessions = 20

    /// Meter SQL for MemoryManager.chatStoreSize: titles live on
    /// chat_sessions, bodies on chat_messages. A single-table SUM over a
    /// nonexistent column throws (log-caught 2026-09-18: the meter read
    /// zero forever and the cap never tripped). Kept here so the
    /// schema-shaped regression test pins the exact strings.
    static let meterMessagesSQL = "SELECT COALESCE(SUM(LENGTH(content)),0) AS n FROM chat_messages;"
    static let meterSessionsSQL = "SELECT COALESCE(SUM(LENGTH(title)),0) AS n FROM chat_sessions;"

    /// Text bytes of a session from raw contents (UTF-8 sum; JSON framing
    /// adds ~10%, callers display this as the content size, honestly).
    static func textBytes(messageContents: [String], apiContents: [String]) -> Int {
        messageContents.reduce(0) { $0 + $1.utf8.count }
            + apiContents.reduce(0) { $0 + $1.utf8.count }
    }

    /// Short Settings subtitle ("12 KB of 25 MB · text only"). Pure so the
    /// length budget is test-pinned; formatting lives here, not in a view.
    /// Stays under 40 chars from empty to full multi-GB (units cap at TB).
    static func storageSubtitle(jsonBytes: Int, imageBytes: Int) -> String {
        "\(formatBytes(Int64(jsonBytes + imageBytes))) of \(formatBytes(Int64(storeCapBytes))) · \(imageBytes > 0 ? "incl. images" : "text only")"
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        guard bytes >= 0 else { return "-" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = Double(bytes), i = 0
        while v >= 1024, i < units.count - 1 { v /= 1024; i += 1 }
        return v.truncatingRemainder(dividingBy: 1) == 0
            ? "\(Int(v)) \(units[i])" : String(format: "%.1f %@", v, units[i])
    }

    /// IDs to evict (oldest-updated first) so `totalBytes - dropped <= cap`.
    /// Returns [] when already under cap. `protectedID` (the live session)
    /// is never evicted, a single session is bounded by the text+image
    /// caps well under the store cap, so skipping it can't wedge the loop.
    /// Pure, the caller deletes + sweeps.
    static func evictionOrder(byAgeOldestFirst ids: [String],
                             sizes: [String: Int],
                             totalBytes: Int,
                             capBytes: Int = storeCapBytes,
                             protectedID: String? = nil) -> [String] {
        var remaining = totalBytes
        var out: [String] = []
        for id in ids {
            guard remaining > capBytes else { break }
            if id == protectedID { continue }
            remaining -= sizes[id] ?? 0
            out.append(id)
        }
        return out
    }

    /// Indices to keep for a byte-capped transcript: newest suffix fitting
    /// `capBytes`, oldest dropped first. When `keepFirst`, index 0 (the
    /// system prompt) is always kept and the suffix fills the remainder.
    /// Empty input → []. Pure, callers map back to their message types.
    static func keptIndices(sizes: [Int], capBytes: Int, keepFirst: Bool = false) -> [Int] {
        guard !sizes.isEmpty else { return [] }
        let head = (keepFirst ? [0] : [])
        var kept: [Int] = []
        var used = keepFirst ? sizes[0] : 0
        for i in stride(from: sizes.count - 1, through: (keepFirst ? 1 : 0), by: -1) {
            if used + sizes[i] > capBytes { break }
            kept.append(i)
            used += sizes[i]
        }
        return head + kept.reversed()
    }
}
