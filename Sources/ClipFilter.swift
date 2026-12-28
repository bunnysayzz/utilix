import Foundation

// MARK: - ClipFilter
// Pure clipboard-history filtering (Foundation-only). The palette/view maps
// ClipboardItem -> FilterableClip so this engine stays free of AppKit and
// fully unit-testable. Query matching reuses localized case-insensitive
// contains (same semantics as ClipboardItem.matches); app/date/payload
// narrow the set like Pastery Overview Mode / Raycast type filter.

struct FilterableClip: Equatable {
    var id: UUID
    var text: String
    var payload: String   // ClipboardPayload rawValue ("text"/"image"/"file"/"rtf")
    var sourceApp: String?
    var createdAt: Date
    /// Text row whose detected kind is a URL. The type chips need this: a
    /// link is a `.text` payload, so "Links" cannot be a payload match.
    var isLink: Bool

    init(id: UUID = UUID(), text: String, payload: String,
         sourceApp: String? = nil, createdAt: Date = Date(),
         isLink: Bool = false) {
        self.id = id
        self.text = text
        self.payload = payload
        self.sourceApp = sourceApp
        self.createdAt = createdAt
        self.isLink = isLink
    }
}

/// Which rows the clipboard type chips show. Lives here, not in the palette
/// view, so the same value can drive the list, the arrow keys, Enter and
/// delete (audit C1: with a chip and an app filter both active the four call
/// sites disagreed and Enter copied a row that was not on screen).
enum ClipTypeFilter: String, CaseIterable {
    case all = "All", text = "Text", images = "Images", files = "Files", links = "Links"

    func matches(_ clip: FilterableClip) -> Bool {
        switch self {
        case .all: return true
        case .text: return clip.payload == "text" || clip.payload == "rtf"
        case .images: return clip.payload == "image"
        case .files: return clip.payload == "file"
        case .links: return clip.payload == "text" && clip.isLink
        }
    }
}

/// Clipboard pause countdown. Two jobs: the label the three surfaces share,
/// and the honest end. A pause with no end shown (and no republish at expiry)
/// let the app claim "copies aren't recorded" while it had resumed recording
/// on its own (audit C3).
enum ClipboardPause {
    /// The duration every surface's Pause button uses when it offers one.
    static let defaultMinutes = 15

    /// Durations the pause menu offers (audit C8: one hardcoded 15 minutes was
    /// either too long for a password paste or too short for a recording).
    /// Ordered shortest first, and `defaultMinutes` is the one a single-click
    /// caller uses.
    static let options = [5, 15, 60, 240]

    /// Menu label for a duration.
    static func label(for minutes: Int) -> String {
        switch minutes {
        case ..<60: return "\(minutes) minutes"
        case 60: return "1 hour"
        default:
            let hours = minutes / 60
            return hours == 1 ? "1 hour" : "\(hours) hours"
        }
    }

    /// Minutes left, nil when recording is live. Rounds up, so a pause with
    /// 20 seconds left reads "1 min" and never "0 min".
    static func remainingMinutes(until: Date?, now: Date = Date()) -> Int? {
        guard let until, until > now else { return nil }
        return max(1, Int(ceil(until.timeIntervalSince(now) / 60)))
    }

    /// Shared label. Nil means recording is live, so a caller that renders
    /// nothing when nil can never show a stale "Paused" banner.
    static func label(until: Date?, now: Date = Date()) -> String? {
        guard let minutes = remainingMinutes(until: until, now: now) else { return nil }
        return minutes == 1 ? "Paused · 1 min left" : "Paused · \(minutes) min left"
    }
}

enum ClipFilter {
    /// Empty-state copy for a filtered list: a live query that matches
    /// nothing is "no match", never "empty history" (the O3 false-empty
    /// wording, shared with the pin-clears-query fix).
    static func emptyState(query: String) -> (title: String, subtitle: String) {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ("Clipboard history is empty", "Copy something and it will show up here")
        }
        return ("No items match", "Clear the search to see everything")
    }

    /// THE clipboard row pipeline. Display, arrow navigation, the primary
    /// action and delete must all call this and nothing else: the four used to
    /// each re-implement the rule, and the three inline copies omitted app and
    /// date, so with a filter active `selectedDetailIndex` indexed an array the
    /// user could not see and Enter copied the wrong row (audit C1).
    static func rows(_ clips: [FilterableClip],
                     query: String,
                     type: ClipTypeFilter,
                     sourceApp: String? = nil,
                     since: Date? = nil) -> [FilterableClip] {
        filter(clips, query: query, sourceApp: sourceApp, since: since)
            .filter { type.matches($0) }
    }

    /// Filters `clips`, preserving order. All predicates are AND-combined;
    /// nil/empty criteria match everything.
    static func filter(_ clips: [FilterableClip],
                       query: String,
                       payloads: Set<String>? = nil,
                       sourceApp: String? = nil,
                       since: Date? = nil) -> [FilterableClip] {
        clips.filter { clip in
            if !query.isEmpty,
               !clip.text.localizedCaseInsensitiveContains(query) { return false }
            if let payloads, !payloads.contains(clip.payload) { return false }
            if let sourceApp, !sourceApp.isEmpty, clip.sourceApp != sourceApp { return false }
            if let since, clip.createdAt < since { return false }
            return true
        }
    }
}
