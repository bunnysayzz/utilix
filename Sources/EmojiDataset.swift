import Foundation

// MARK: - EmojiDataset
//
// The picker used to carry 386 hand-written entries. Unicode publishes the real
// set as `emoji-test.txt` (UTS #51 test data, ~3,700 fully-qualified sequences
// with their CLDR short names): it ships in the bundle as a resource and is
// parsed here. No package, and nothing about coverage is guessed.
//
// The same file is why skin tones were previously impossible: a tone only
// composes onto a tone-capable base, and the hand-written catalog carried no
// way to know which ones those are. The file lists every tone variant as its
// own sequence, so a variant's code points minus the modifier give the base,
// and that base is exactly the set tones compose onto.
//
// Everything in this file is pure and fixture-tested: parsing, tone
// composition, synonym expansion, group presentation. Only `EmojiCatalog` (in
// QuickTools) touches the bundle.

/// A skin-tone modifier as defined by UTS #51 (Emoji Modifier).
enum EmojiTone: String, CaseIterable, Identifiable {
    case none
    case light
    case mediumLight
    case medium
    case mediumDark
    case dark

    var id: String { rawValue }

    /// The modifier scalar this tone inserts, nil for "none".
    var modifier: UInt32? {
        switch self {
        case .none: return nil
        case .light: return 0x1F3FB
        case .mediumLight: return 0x1F3FC
        case .medium: return 0x1F3FD
        case .mediumDark: return 0x1F3FE
        case .dark: return 0x1F3FF
        }
    }

    var label: String {
        switch self {
        case .none: return "None"
        case .light: return "Light"
        case .mediumLight: return "Medium light"
        case .medium: return "Medium"
        case .mediumDark: return "Medium dark"
        case .dark: return "Dark"
        }
    }

    /// Preview glyph for the swatch: the same hand in every tone, so the row
    /// reads as one control instead of six unrelated pictures.
    var preview: String { EmojiDataset.apply(tone: self, to: "1F44B") }

    static let defaultsKey = "utilix_emoji_tone"

    /// Persisted across panes and launches: the popover, the palette and the
    /// Settings mirror all read this one value, so they cannot disagree.
    static var selected: EmojiTone {
        get {
            guard let raw = UserDefaults.standard.string(forKey: defaultsKey),
                  let tone = EmojiTone(rawValue: raw) else { return .none }
            return tone
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
        }
    }
}

/// One fully-qualified emoji from `emoji-test.txt`.
struct EmojiRecord: Equatable {
    /// Space-separated upper-case code points, e.g. "1F600".
    let codepoints: String
    /// The composed character(s).
    let char: String
    /// CLDR short name, e.g. "grinning face".
    let name: String
    /// Unicode group ("Smileys & Emotion", "People & Body", ...).
    let group: String
    /// True when a skin-tone modifier composes onto this sequence.
    let toneable: Bool
}

enum EmojiDataset {
    static let resourceName = "emoji-test"
    static let resourceExtension = "txt"

    // MARK: Loading

    /// The dataset text, from wherever this build keeps it: the app bundle's
    /// flat Resources copy first (install.sh and test/run_test.sh place
    /// `Sources/Resources/emoji-test.txt` there by hand, the same way the icons
    /// and the Web Chat tiles get there), else the SwiftPM resource bundle that
    /// `swift run` and the test suite leave next to the executable. Nil when
    /// neither exists, which the caller turns into an explicit fallback rather
    /// than an empty picker.
    ///
    /// `Bundle.module` is deliberately NOT touched anywhere in this file. It is
    /// a lazily-initialised accessor whose initialiser calls `fatalError` when
    /// SwiftPM's resource bundle cannot be found (resource_bundle_accessor.swift:
    /// 44), and that bundle is never embedded into the .app. So the old
    /// `Bundle.module ?? Bundle.main` order did not fall back in the shipped
    /// app: it trapped on the first line and killed the process the moment the
    /// palette asked for the emoji count. The test suite could not catch it
    /// because `swift run` puts the resource bundle next to the test binary,
    /// which is exactly the case where `Bundle.module` succeeds. Both locations
    /// are found by path below instead, which cannot trap.
    static func bundledText() -> String? {
        guard let url = datasetURL(flatResource: Bundle.main.url(forResource: resourceName,
                                                                withExtension: resourceExtension),
                                   searchDirectories: searchDirectories()),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return text
    }

    /// Directories that may hold a SwiftPM resource bundle: the app bundle's
    /// Resources, the bundle root, and the executable's own folder (`swift run`
    /// writes `Utilix_UtilixCore.bundle` beside the binaries).
    static func searchDirectories() -> [URL] {
        var dirs: [URL] = []
        for candidate in [Bundle.main.resourceURL,
                          Bundle.main.bundleURL,
                          Bundle.main.executableURL?.deletingLastPathComponent()] {
            guard let candidate else { continue }
            if !dirs.contains(candidate) { dirs.append(candidate) }
        }
        return dirs
    }

    /// Resolves the dataset URL, preferring the flat copy and only then the
    /// resource bundle found by scanning the given directories. Split out from
    /// `bundledText` so the order and the never-traps contract are pinned by
    /// test with fixtures instead of the live bundle layout.
    ///
    /// The scan lists each directory by PATH, not with
    /// `contentsOfDirectory(at:includingPropertiesForKeys:)`. That URL-based API
    /// fails with ENOTDIR ("Not a directory") when the directory is reached
    /// through a symlink, and `.build/debug` is a symlink to
    /// `out/Products/Debug`. That matters because the release gate runs the
    /// test binary by path ("$TEST_BIN" directly) while day-to-day runs go
    /// through `swift run`; only the symlinked form tripped the URL API, so a
    /// green `swift run` hid a red release gate. The path-based API follows the
    /// link and both launch styles resolve.
    static func datasetURL(flatResource: URL?,
                           searchDirectories: [URL],
                           fileManager: FileManager = .default) -> URL? {
        if let flatResource, fileManager.isReadableFile(atPath: flatResource.path) {
            return flatResource
        }
        for directory in searchDirectories {
            guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { continue }
            for name in names where (name as NSString).pathExtension == "bundle" {
                guard let bundle = Bundle(url: directory.appendingPathComponent(name)),
                      let url = bundle.url(forResource: resourceName, withExtension: resourceExtension),
                      fileManager.isReadableFile(atPath: url.path) else { continue }
                return url
            }
        }
        return nil
    }

    // MARK: Parsing

    /// Parses the UTS #51 test file.
    ///
    /// Kept: `fully-qualified` entries only. Skipped: `minimally-qualified` and
    /// `unqualified` (the same emoji with a presentation selector missing) and
    /// `component` (the bare modifiers and hair colours, which are not pickable
    /// emoji). Skin-tone variants are folded into their base: the base is kept
    /// and marked toneable, the variant is dropped, so the grid shows "waving
    /// hand" once instead of six times.
    static func parse(_ text: String) -> [EmojiRecord] {
        var group = "Other"
        var kept: [(codepoints: String, char: String, name: String, group: String)] = []
        var toneBases = Set<String>()

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("# group:") {
                group = line.replacingOccurrences(of: "# group:", with: "").trimmingCharacters(in: .whitespaces)
                continue
            }
            if line.hasPrefix("#") || line.isEmpty { continue }
            guard let semicolon = line.firstIndex(of: ";") else { continue }
            let status = line[line.index(after: semicolon)...]
            guard status.trimmingCharacters(in: .whitespaces).hasPrefix("fully-qualified") else { continue }
            guard let hash = line.firstIndex(of: "#") else { continue }

            let codepoints = line[line.startIndex..<semicolon].trimmingCharacters(in: .whitespaces)
            // After "#": the character, then "E<version>", then the short name.
            let afterHash = line[line.index(after: hash)...].trimmingCharacters(in: .whitespaces)
            let parts = afterHash.split(separator: " ")
            guard parts.count >= 3 else { continue }
            let char = String(parts[0])
            let name = parts.dropFirst(2).joined(separator: " ")
            guard !char.isEmpty, !name.isEmpty else { continue }

            let scalars = codepoints.split(separator: " ").compactMap { UInt32($0, radix: 16) }
            guard !scalars.isEmpty else { continue }

            if scalars.contains(where: isModifier) {
                // A tone variant: the base is the same sequence without the
                // modifiers, and that is the sequence tones compose onto.
                let base = scalars.filter { !isModifier($0) }.map { String(format: "%04X", $0) }.joined(separator: " ")
                toneBases.insert(base)
                continue
            }
            kept.append((codepoints: codepoints, char: char, name: name, group: group))
        }

        return kept.map { entry in
            EmojiRecord(codepoints: entry.codepoints,
                        char: entry.char,
                        name: entry.name,
                        group: entry.group,
                        toneable: toneBases.contains(entry.codepoints))
        }
    }

    static func isModifier(_ scalar: UInt32) -> Bool {
        (0x1F3FB...0x1F3FF).contains(scalar)
    }

    // MARK: Tone composition

    /// The same sequence in the given tone. UTS #51 puts the modifier
    /// immediately after the first code point of the base (before any ZWJ, so
    /// "woman technologist" toned stays valid). `.none` returns the base and is
    /// a no-op, never an appended modifier on an untoneable emoji.
    static func apply(tone: EmojiTone, to sequence: String) -> String {
        let scalars = sequence.split(separator: " ").compactMap { UInt32($0, radix: 16) }
        guard let tone = tone.modifier, let first = scalars.first else {
            return scalars.compactMap(UnicodeScalar.init).map(String.init).joined()
        }
        var composed: [UInt32] = [first, tone]
        composed.append(contentsOf: scalars.dropFirst())
        return composed.compactMap(UnicodeScalar.init).map(String.init).joined()
    }

    /// The character a pick should copy for this record and tone.
    static func char(for record: EmojiRecord, tone: EmojiTone) -> String {
        guard record.toneable, tone.modifier != nil else { return record.char }
        return apply(tone: tone, to: record.codepoints)
    }

    // MARK: Copy forms

    /// GitHub/Slack-style shortcode from a CLDR name: "grinning face" becomes
    /// ":grinning_face:". Every run of non-alphanumerics collapses to a single
    /// underscore, so "flag: United States" becomes ":flag_united_states:"
    /// rather than carrying the colon in the middle of the code.
    static func shortcode(for name: String) -> String {
        var code = ""
        var pendingSeparator = false
        for scalar in name.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                if pendingSeparator && !code.isEmpty { code.append("_") }
                pendingSeparator = false
                code.unicodeScalars.append(scalar)
            } else {
                pendingSeparator = true
            }
        }
        return ":\(code.lowercased()):"
    }

    /// "U+1F44B", or "U+1F44B U+1F3FD" for a toned pick. Read from the composed
    /// character rather than the record, so the label always describes the
    /// glyph that would actually be copied, modifier included.
    static func codepointLabel(for char: String) -> String {
        char.unicodeScalars
            .map { String(format: "U+%04X", $0.value) }
            .joined(separator: " ")
    }

    // MARK: Search

    /// Intent words that are not in any CLDR name. Small on purpose: an entry
    /// earns its place only if people type that word and the name never has it.
    private static let synonyms: [String: [String]] = [
        "grinning": ["happy", "smile"],
        "grin": ["happy", "smile"],
        "smiling": ["happy", "smile"],
        "beaming": ["happy"],
        "joy": ["laugh", "happy", "tears"],
        "laughing": ["funny"],
        "weeping": ["sad", "cry"],
        "crying": ["sad", "tears"],
        "frowning": ["sad"],
        "disappointed": ["sad"],
        "heart": ["love"],
        "hearts": ["love"],
        "kiss": ["love"],
        "angry": ["mad"],
        "rage": ["angry", "mad"],
        "fire": ["hot", "lit", "flame"],
        "thumbs": ["like", "ok", "approve"],
        "check": ["done", "tick", "yes", "correct"],
        "cross": ["no", "wrong", "error"],
        "warning": ["alert", "caution"],
        "prohibited": ["no", "forbidden", "stop"],
        "rocket": ["launch", "fast"],
        "tada": ["party", "celebrate", "congrats"],
        "bug": ["error", "issue"],
        "gear": ["settings", "config", "preferences"],
        "locked": ["secure", "private"],
        "key": ["password", "auth"],
        "clipboard": ["copy", "paste"],
        "memo": ["note", "write"],
        "pencil": ["edit", "write"],
        "chart": ["graph", "data", "analytics"],
        "money": ["cash", "dollar"],
        "phone": ["call", "mobile"],
        "envelope": ["email", "mail"],
        "bookmark": ["save"],
        "star": ["favorite"],
        "eyes": ["look", "watch"],
        "skull": ["dead", "rip"],
        "sleeping": ["tired", "zzz"],
        "nauseated": ["sick"],
    ]

    /// Name words plus their synonym expansions, deduplicated and capped so a
    /// long CLDR name cannot make an entry match everything.
    static func keywords(for name: String, cap: Int = 14) -> [String] {
        var words: [String] = []
        func add(_ word: String) {
            let trimmed = word.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard !trimmed.isEmpty, !words.contains(trimmed) else { return }
            words.append(trimmed)
        }
        for word in name.split(separator: " ") { add(String(word)) }
        for word in words {
            for extra in synonyms[word] ?? [] { add(extra) }
        }
        return Array(words.prefix(cap))
    }

    // MARK: Group presentation

    /// Section title + SF Symbol per Unicode group. Symbols are limited to the
    /// ones present on the macOS 13 floor.
    static func groupPresentation(_ group: String) -> (title: String, icon: String) {
        switch group {
        case "Smileys & Emotion": return ("Smileys & Emotion", "face.smiling")
        case "People & Body": return ("People & Body", "person.2")
        case "Animals & Nature": return ("Animals & Nature", "pawprint")
        case "Food & Drink": return ("Food & Drink", "fork.knife")
        case "Travel & Places": return ("Travel & Places", "airplane")
        case "Activities": return ("Activities", "soccerball")
        case "Objects": return ("Objects", "lightbulb")
        case "Symbols": return ("Symbols", "heart")
        case "Flags": return ("Flags", "flag")
        default: return (group, "square.grid.2x2")
        }
    }
}
