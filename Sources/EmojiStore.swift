import Foundation

// MARK: - EmojiStore
// Pure emoji recency + favorites (Foundation-only). Raycast/Maccy MRU
// pattern: most-recent-used first row, favorites pinned, usage count
// ranks search ties. Skin-tone variants are deliberately absent: tones
// only compose on toneable bases (hands/people) and the catalog carries
// no tone metadata, appending modifiers blindly would emit broken
// sequences. Tone support needs catalog work first (follow-up).

struct EmojiStore: Equatable, Codable {
    static let maxRecents = 24
    private static let defaultsKey = "utilix_emoji_store_v1"

    /// Most-recent-first char list (deduplicated, capped).
    var recents: [String] = []
    var favorites: Set<String> = []
    /// Total picks per char (search ranking).
    var useCounts: [String: Int] = [:]

    /// Loads the persisted store (empty when never saved). Called once per
    /// pane appear; the pane writes back on pick/favorite (C6).
    static func load(defaults: UserDefaults = .standard) -> EmojiStore {
        guard let data = defaults.data(forKey: defaultsKey),
              let store = try? JSONDecoder().decode(EmojiStore.self, from: data) else {
            return EmojiStore()
        }
        return store
    }

    /// Persists the store (best-effort; a failed encode keeps memory state).
    func save(defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    mutating func picked(_ char: String) {
        recents.removeAll { $0 == char }
        recents.insert(char, at: 0)
        if recents.count > Self.maxRecents {
            recents = Array(recents.prefix(Self.maxRecents))
        }
        useCounts[char, default: 0] += 1
    }

    mutating func toggleFavorite(_ char: String) {
        if favorites.contains(char) {
            favorites.remove(char)
        } else {
            favorites.insert(char)
        }
    }

    /// Search ranking: favorites first, then use count, then name order.
    /// `matches` is the caller's EmojiItem predicate; this only orders.
    static func rank<T>(items: [T], char: (T) -> String, name: (T) -> String,
                       store: EmojiStore) -> [T] {
        items.sorted {
            let lf = store.favorites.contains(char($0)), rf = store.favorites.contains(char($1))
            if lf != rf { return lf }
            let lc = store.useCounts[char($0)] ?? 0, rc = store.useCounts[char($1)] ?? 0
            if lc != rc { return lc > rc }
            return name($0) < name($1)
        }
    }

    /// `:shortcode:` from a keyword name + `U+1F600` codepoints for copy-as.
    static func shortcode(name: String) -> String {
        ":" + name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "_") + ":"
    }

    static func codepoints(_ char: String) -> String {
        char.unicodeScalars.map { "U+" + String(format: "%04X", $0.value) }.joined(separator: " ")
    }
}
