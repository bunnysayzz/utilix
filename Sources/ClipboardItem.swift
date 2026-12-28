import AppKit
import SwiftUI

// MARK: - ClipboardItem
// Rich clipboard entry. Migration path: the on-disk store was a plain [String]
// array; MemoryManager now encodes [ClipboardItem] and transparently migrates
// legacy string-only archives on load. Pinned items sort above everything else
// and survive history trimming.

struct ClipboardItem: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var text: String
    var isPinned: Bool
    var createdAt: Date
    var lastUsed: Date
    /// Rich payload discriminator (v2, additive). Old archives decode as .text.
    var payload: ClipboardPayload
    /// AppSupport-relative filename under `clipboard_payloads/` for image/rtf
    /// bytes. Nil for text/file (files store paths inline in `text`).
    var fileRef: String?
    /// Capturing app bundle ID (for future per-app display/filtering).
    var sourceApp: String?

    init(text: String,
         isPinned: Bool = false,
         createdAt: Date = Date(),
         lastUsed: Date = Date(),
         payload: ClipboardPayload = .text,
         fileRef: String? = nil,
         sourceApp: String? = nil) {
        self.id = UUID()
        self.text = text
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.lastUsed = lastUsed
        self.payload = payload
        self.fileRef = fileRef
        self.sourceApp = sourceApp
    }

    // Tolerant decode: archives from before payload/fileRef/sourceApp gain
    // defaults instead of failing the whole history file.
    enum CodingKeys: String, CodingKey {
        case id, text, isPinned, createdAt, lastUsed, payload, fileRef, sourceApp
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        let now = Date()
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? now
        lastUsed = try c.decodeIfPresent(Date.self, forKey: .lastUsed) ?? now
        payload = try c.decodeIfPresent(ClipboardPayload.self, forKey: .payload) ?? .text
        fileRef = try c.decodeIfPresent(String.self, forKey: .fileRef)
        sourceApp = try c.decodeIfPresent(String.self, forKey: .sourceApp)
    }

    /// Coarse content classification drives previews and list icons.
    enum Kind {
        case text, link, email, color, number
    }

    /// Storage payload (v2 rich types). `kind` above stays the text
    /// classifier for icons; `payload` is what was actually captured.
    enum ClipboardPayload: String, Codable {
        case text, image, file, rtf
    }

    /// File-list paths for `.file` payloads (newline-separated in `text`).
    /// Import merge (MemoryManager.importData): incoming wins per id,
    /// live-only entries survive. Non-empty import merges; an EMPTY array
    /// replaces (explicit emptiness restores a cleared library).
    static func merge(_ incoming: [ClipboardItem], into live: [ClipboardItem]) -> [ClipboardItem] {
        guard !incoming.isEmpty else { return [] }
        var byID = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })
        for item in incoming { byID[item.id] = item }
        return Array(byID.values)
    }
    var filePaths: [String] {
        guard payload == .file else { return [] }
        return text.components(separatedBy: "\n").filter { !$0.isEmpty }
    }

    var isRich: Bool { payload != .text }

    /// One-line summary for non-text rows (agent tools, meta lines).
    var richSummary: String {
        switch payload {
        case .text: return preview
        case .image: return text.isEmpty ? "Image" : text
        case .file:
            let n = filePaths.count
            return n == 1 ? (filePaths.first.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "1 file") : "\(n) files"
        case .rtf: return preview.isEmpty ? "Rich text" : preview
        }
    }

    var kind: Kind {
        Self.classify(trimmed)
    }

    /// Pure classifier over an already-trimmed string. `kind` above is the
    /// full-text entry point (unchanged semantics); `rowDisplay` passes a
    /// capped head so a 256KB paste costs 2KB of classification. Identical
    /// for every input under the cap (the head IS the whole string).
    static func classify(_ s: String) -> Kind {
        if ClipboardItem.isHexColor(s) { return .color }
        if let url = URL(string: s), let scheme = url.scheme?.lowercased(),
           ["http", "https", "ftp", "file"].contains(scheme), url.host != nil {
            return .link
        }
        if s.contains("@"), !s.contains(" "), !s.contains("://"),
           ClipboardItem.isEmail(s) {
            return .email
        }
        if Double(s) != nil { return .number }
        return .text
    }

    var kindIcon: String {
        // Rich payloads get their own glyphs; text classifier applies only
        // to plain text (a file-list summary must not show doc.plaintext).
        switch payload {
        case .image: return "photo"
        case .file: return "doc.on.doc"
        case .rtf: return "doc.richtext"
        case .text: break
        }
        switch kind {
        case .text: return "doc.plaintext"
        case .link: return "link"
        case .email: return "envelope"
        case .color: return "paintpalette"
        case .number: return "number"
        }
    }

    /// A swatch for hex-color items, nil for everything else.
    var colorSwatch: Color? {
        guard kind == .color else { return nil }
        return ClipboardItem.color(fromHex: trimmed)
    }

    /// Display preview: single-line, whitespace collapsed, capped so layout
    /// truncation is the backstop, not the mechanism (popovers are 200-400pt;
    /// a 256KB paste must never reach a lineLimit(1..2) Text uncapped).
    static let maxPreviewChars = 120

    /// Chars examined for classification/preview heads. Everything the row
    /// shows fits in 120 chars; 2048 gives every head-anchored classifier
    /// (link scheme+host, email, hex, number) full context while bounding
    /// copies, URL parsing, and regex to 2KB per evaluation.
    static let displayScanCap = 2048

    /// Precomputed per-row display data. The palette row renders EXCLUSIVELY
    /// from this — never from `item` directly — so one evaluation costs one
    /// bounded pass instead of 3× full-string `trimmed` copies + repeated
    /// `kind` classification + regexes (the scroll-lag fix; see rowDisplay).
    /// All fields are plain values: computing them has no view identity cost.
    /// (Not Equatable: Color isn't. Tests compare fields individually.)
    struct RowDisplay {
        /// Main-line text (preview for text/rtf, summary for image/file).
        var preview: String
        /// SF Symbol name for the badge.
        var icon: String
        /// Link tint for the badge (ember instead of tertiary).
        var isLink: Bool
        /// Hex swatch dot, nil unless the item is a color.
        var swatch: Color?
        /// Trailing meta ("N chars" for text, summary otherwise).
        var meta: String
        /// Raw char count backing the meta line (single O(n) pass here,
        /// never re-walked by the row).
        var charCount: Int
    }

    /// Builds the row's display data in one bounded pass. Byte-identical to
    /// the legacy per-accessor rendering for every input under the scan cap
    /// (the head IS the whole string there); longer inputs classify on the
    /// head, which is all any 120-char surface can show.
    static func rowDisplay(for item: ClipboardItem) -> RowDisplay {
        switch item.payload {
        case .image:
            let text = item.text.isEmpty ? "Image" : item.text
            return RowDisplay(preview: text, icon: "photo", isLink: false,
                              swatch: nil, meta: text, charCount: item.text.count)
        case .file:
            let summary = item.richSummary
            return RowDisplay(preview: summary, icon: "doc.on.doc", isLink: false,
                              swatch: nil, meta: summary, charCount: item.text.count)
        case .rtf:
            let preview = cappedPreview(item.text)
            return RowDisplay(preview: preview.isEmpty ? "Rich text" : preview,
                              icon: "doc.richtext", isLink: false,
                              swatch: nil, meta: preview.isEmpty ? "Rich text" : preview,
                              charCount: item.text.count)
        case .text:
            let head = String(item.text.prefix(displayScanCap))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let kind = classify(head)
            let icon: String
            switch kind {
            case .text: icon = "doc.plaintext"
            case .link: icon = "link"
            case .email: icon = "envelope"
            case .color: icon = "paintpalette"
            case .number: icon = "number"
            }
            let swatch: Color? = kind == .color ? color(fromHex: head) : nil
            return RowDisplay(preview: cappedPreview(item.text), icon: icon,
                              isLink: kind == .link, swatch: swatch,
                              meta: "\(item.text.count) chars", charCount: item.text.count)
        }
    }

    /// Single-line preview (newlines and runs of whitespace collapsed,
    /// capped at maxPreviewChars).
    var preview: String {
        Self.capPreview(Self.collapseWhitespace(of: trimmed))
    }

    /// Shared collapse step (factored so the capped path below produces
    /// byte-identical output, never a second implementation to drift).
    static func collapseWhitespace(of s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    /// Shared cap step (factored with collapse, same drift rule).
    static func capPreview(_ collapsed: String) -> String {
        guard collapsed.count > Self.maxPreviewChars else { return collapsed }
        return String(collapsed.prefix(Self.maxPreviewChars)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Bounded preview: byte-identical to `preview` whenever the 120-char
    /// window fits inside the collapsed head (always, except pathological
    /// whitespace-heavy heads that collapse short — those take the exact
    /// full path). Collapse only shrinks, so a head that already yields
    /// 120 chars proves the full string yields the same 120.
    static func cappedPreview(_ text: String) -> String {
        if text.utf8.count <= displayScanCap {
            return capPreview(collapseWhitespace(of: text.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        let head = collapseWhitespace(of: String(text.prefix(displayScanCap)))
        if head.count >= maxPreviewChars {
            return capPreview(head)
        }
        return capPreview(collapseWhitespace(of: text.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Short kind name for the row subtitle ("rly" alone reads bare ,
    /// "Text · 2m ago" tells the user what it is and when it arrived).
    var kindLabel: String {
        switch payload {
        case .image: return "Image"
        case .file: return filePaths.count > 1 ? "\(filePaths.count) files" : "File"
        case .rtf: return "Rich text"
        case .text: break
        }
        switch kind {
        case .text: return "Text"
        case .link: return "Link"
        case .email: return "Email"
        case .color: return "Color"
        case .number: return "Number"
        }
    }

    /// Compact relative time ("2m ago") for the row subtitle. Pure and
    /// injectable for tests.
    static func timeAgo(_ date: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60)m ago" }
        if s < 86_400 { return "\(s / 3600)h ago" }
        return "\(s / 86_400)d ago"
    }

    /// Second-line context under the preview: kind, age, pin state.
    func rowSubtitle(now: Date = Date()) -> String {
        var parts = [kindLabel, Self.timeAgo(lastUsed, now: now)]
        if isPinned { parts.append("Pinned") }
        return parts.joined(separator: " · ")
    }

    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        // Bounded precheck: most hits match early, deciding without
        // scanning a 256KB tail on every keystroke. A miss still scans
        // full — identical results, early-out wins. The byte bound is
        // exact: utf8.count <= cap means the prefix IS the whole string.
        let head = String(text.prefix(Self.matchScanCap))
        if head.localizedCaseInsensitiveContains(query) { return true }
        guard text.utf8.count > Self.matchScanCap else { return false }
        return text.localizedCaseInsensitiveContains(query)
    }

    /// Chars pre-scanned for a query hit. Covers heads/titles where real
    /// matches live; tails fall through to the full scan above.
    static let matchScanCap = 8192

    // MARK: - Detection helpers

    /// Compiled once, `kind` evaluates per row per render, and compiling a
    /// regex per call costs ~ms each.
    private static let hexDigitsRegex = try? NSRegularExpression(pattern: "^[0-9a-fA-F]+$")
    private static let emailRegex = try? NSRegularExpression(pattern: "^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$")

    private static func isHexColor(_ s: String) -> Bool {
        guard s.hasPrefix("#") else { return false }
        let digits = String(s.dropFirst())
        guard [3, 4, 6, 8].contains(digits.count) else { return false }
        guard let regex = hexDigitsRegex else {
            return digits.range(of: #"^[0-9a-fA-F]+$"#, options: .regularExpression) != nil
        }
        return regex.firstMatch(in: digits, range: NSRange(digits.startIndex..., in: digits)) != nil
    }

    private static func isEmail(_ s: String) -> Bool {
        guard let regex = emailRegex else {
            return s.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil
        }
        return regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static func color(fromHex hex: String) -> Color? {
        var value: UInt64 = 0
        let digits = String(hex.dropFirst())
        let full: String
        switch digits.count {
        case 3: full = digits.map { String(repeating: $0, count: 2) }.joined()
        case 4: full = digits.map { String(repeating: $0, count: 2) }.joined()
        case 6, 8: full = digits
        default: return nil
        }
        guard Scanner(string: full).scanHexInt64(&value) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255
        let g = Double((value >> 8) & 0xFF) / 255
        let b = Double(value & 0xFF) / 255
        let a: Double
        if full.count == 8 { a = Double((value >> 24) & 0xFF) / 255 } else { a = 1 }
        return Color(red: r, green: g, blue: b, opacity: a)
    }
}
