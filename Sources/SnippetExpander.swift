import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - Snippet Expansion Matcher (pure, unit-testable)
// Decides whether a typed buffer ends with a snippet abbreviation as a
// standalone token. `;;x`-style trigger abbreviations (first char is not a
// letter or digit) are unambiguous anywhere; plain-word abbreviations like
// "addr" only expand at word boundaries so "addressing" never triggers.

enum SnippetExpansionMatcher {
    static func matches(buffer: String, abbreviation: String) -> Bool {
        let abbr = abbreviation.lowercased()
        guard !abbr.isEmpty, buffer.count >= abbr.count else { return false }
        guard String(buffer.suffix(abbr.count).lowercased()) == abbr else { return false }

        let boundaryStart = buffer.index(buffer.endIndex, offsetBy: -abbr.count)
        if boundaryStart == buffer.startIndex { return true }
        let isPrefixTrigger = abbr.first.map { !$0.isLetter && !$0.isNumber } ?? false
        if isPrefixTrigger { return true }
        let prev = buffer[buffer.index(before: boundaryStart)]
        return prev.isWhitespace || !(prev.isLetter || prev.isNumber)
    }

    /// Longest matching abbreviation wins (more specific trigger).
    static func bestMatch(buffer: String, abbreviations: [String]) -> String? {
        abbreviations
            .filter { matches(buffer: buffer, abbreviation: $0) }
            .max { $0.count < $1.count }
    }

    /// Splits a multi-alias field (`;;em, ;;email`) into triggers.
    static func splitAliases(_ field: String) -> [String] {
        field.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Matches when any alias in a comma-separated field matches, or when
    /// a `/regex/` field matches the buffer tail (espanso Choice/regex
    /// pattern). Single abbreviations behave exactly like matches().
    static func matchesAny(buffer: String, abbreviationField: String) -> Bool {
        let field = abbreviationField.trimmingCharacters(in: .whitespacesAndNewlines)
        if field.hasPrefix("/"), field.hasSuffix("/"), field.count >= 2 {
            return matchesRegex(buffer: buffer, pattern: String(field.dropFirst().dropLast()))
        }
        return splitAliases(field).contains { matches(buffer: buffer, abbreviation: $0) }
    }

    /// Regex trigger: true when the pattern matches a substring ending at
    /// the buffer end. Callers cache the compiled regex for per-keystroke
    /// use; this helper compiles per call (tests, one-shot checks).
    static func matchesRegex(buffer: String, pattern: String) -> Bool {
        guard !pattern.isEmpty,
              let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(buffer.startIndex..., in: buffer)
        return regex.matches(in: buffer, range: range).contains {
            $0.range.upperBound == (buffer as NSString).length
        }
    }

    /// Length of the longest alias (or regex match) that fires for
    /// `buffer`, so expansion backspaces exactly what the user typed ,
    /// never the whole multi-alias field. Nil when nothing matches.
    static func matchedLength(buffer: String, abbreviationField: String) -> Int? {
        let field = abbreviationField.trimmingCharacters(in: .whitespacesAndNewlines)
        if field.hasPrefix("/"), field.hasSuffix("/"), field.count >= 2 {
            let pattern = String(field.dropFirst().dropLast())
            guard !pattern.isEmpty,
                  let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            let range = NSRange(buffer.startIndex..., in: buffer)
            let lens = regex.matches(in: buffer, range: range).compactMap { m -> Int? in
                guard m.range.upperBound == (buffer as NSString).length,
                      let r = Range(m.range, in: buffer) else { return nil }
                return buffer[r].count
            }
            return lens.max()
        }
        let lens = splitAliases(field)
            .filter { matches(buffer: buffer, abbreviation: $0) }
            .map(\.count)
        return lens.max()
    }

    /// Longest winning FIELD wins (fields may hold aliases/regex).
    static func bestMatchAny(buffer: String, fields: [String]) -> String? {
        fields
            .filter { matchesAny(buffer: buffer, abbreviationField: $0) }
            .max { $0.count < $1.count }
    }
}

// MARK: - Snippet Fill-in Tokens (pure, unit-testable)
// Dynamic placeholders resolved once, as plain strings, before keystroke
// synthesis: `{date}` → 2026-09-12, `{time}` → 14:05, `{datetime}` → both,
// `{clipboard}` → current pasteboard text (capped), `{cursor}` → final caret
// spot (first wins, extras dropped). Fill-ins (TextExpander pattern):
// `{choice:a|b|c}` → values["choice"] when valid else first option,
// `{fill:name=default}` → values["name"] else default,
// `{if:name?yes:no}` → yes when values["name"] is non-blank else no,
// `{random:N}` → N random digits, `{uuid}` → lowercase UUID v4.
// Unknown `{foo}` stays verbatim; double braces escape (`{{date}}` →
// literal `{date}`). Nested content is never re-scanned, so clipboard text
// containing `{date}` stays literal. No shell, no scripts, no network ,
// String ops only (`{shell:}` is deliberately absent: it needs an approval
// card that does not exist yet). Reference behavior: espanso date vars +
// Choice extension + `$|$` cursor hint, TextExpander fill-ins; adapted to
// single-pass literals (no format DSL in v1).

enum SnippetTokenResolver {
    /// Sentinel marking the caret spot through `AutoTypePlan` normalization
    /// (private-use codepoint; never emitted by the resolver otherwise).
    /// Chosen outside whitespace so trailing-space stripping can't eat it.
    static let cursorSentinel: Character = "\u{E000}"
    /// Cap on the pasted-in clipboard fragment (bounds `typePlanLines` time
    /// at ~1-50ms/char plus the 5000-char expansion ceiling).
    static let maxClipboardChars = 4000

    /// Fixed, documented output shapes (predictable across locales).
    static func dateString(now: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: now)
    }

    static func timeString(now: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f.string(from: now)
    }

    /// Single left-to-right pass over `content`. Returns display text with
    /// the first `{cursor}` replaced by `cursorSentinel` (nil when absent).
    /// `values` supplies fill-in answers (form UI); missing answers fall
    /// back to per-token defaults. Default `[:]` keeps old callers working.
    static func resolve(content: String, clipboardText: String?, now: Date = Date(),
                        values: [String: String] = [:]) -> String {
        let date = dateString(now: now)
        let time = timeString(now: now)
        let datetime = "\(date) \(time)"
        let clip = (clipboardText ?? "").isEmpty ? "" : String((clipboardText ?? "").prefix(maxClipboardChars))
        var out = ""
        out.reserveCapacity(content.count)
        var cursorPlaced = false
        var i = content.startIndex
        while i < content.endIndex {
            let ch = content[i]
            if ch == "{" {
                // `{{...}}` escape: emit the inner braces literally.
                if content[i...].hasPrefix("{{"),
                   let close = content.range(of: "}}", range: content.index(i, offsetBy: 2)..<content.endIndex) {
                    out.append("{")
                    out.append(contentsOf: content[content.index(i, offsetBy: 2)..<close.lowerBound])
                    out.append("}")
                    i = close.upperBound
                    continue
                }
                if let close = content[i...].firstIndex(of: "}"),
                   close > content.index(after: i) {
                    let token = String(content[content.index(after: i)..<close])
                    switch token {
                    case "date":
                        out.append(date)
                    case "time":
                        out.append(time)
                    case "datetime":
                        out.append(datetime)
                    case "clipboard":
                        out.append(clip)
                    case "cursor":
                        if !cursorPlaced {
                            out.append(cursorSentinel)
                            cursorPlaced = true
                        }
                        // Extras dropped (Espanso: one hint only).
                    case "uuid":
                        out.append(UUID().uuidString.lowercased())
                    default:
                        if let filled = resolveFillIn(token: token, values: values) {
                            out.append(filled)
                        } else {
                            // Unknown token stays verbatim (code snippets abound
                            // in braces).
                            out.append("{")
                            out.append(contentsOf: token)
                            out.append("}")
                        }
                    }
                    i = content.index(after: close)
                    continue
                }
                // Lone `{` without a closer stays verbatim.
                out.append(ch)
                i = content.index(after: i)
            } else {
                out.append(ch)
                i = content.index(after: i)
            }
        }
        return out
    }

    /// Fill-in tokens with arguments. Returns nil when `token` is not a
    /// fill-in (caller keeps it verbatim).
    private static func resolveFillIn(token: String, values: [String: String]) -> String? {
        // {choice:a|b|c}, values["choice"] wins when listed, else first.
        if token.hasPrefix("choice:") {
            let options = String(token.dropFirst("choice:".count)).components(separatedBy: "|")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard let first = options.first else { return nil }
            if let picked = values["choice"], options.contains(picked) { return picked }
            return first
        }
        // {fill:name=default}, values["name"] else default (maybe empty).
        if token.hasPrefix("fill:") {
            let rest = String(token.dropFirst("fill:".count))
            if let eq = rest.firstIndex(of: "=") {
                let name = String(rest[..<eq]).trimmingCharacters(in: .whitespaces)
                let def = String(rest[rest.index(after: eq)...])
                guard !name.isEmpty else { return nil }
                return values[name] ?? def
            }
            let name = rest.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            return values[name] ?? ""
        }
        // {if:name?yes:no}, yes when values["name"] is non-blank.
        if token.hasPrefix("if:") {
            let rest = String(token.dropFirst("if:".count))
            guard let q = rest.firstIndex(of: "?") else { return nil }
            let name = String(rest[..<q]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            let branches = String(rest[rest.index(after: q)...])
            let yes: String, no: String
            if let colon = branches.firstIndex(of: ":") {
                yes = String(branches[..<colon])
                no = String(branches[branches.index(after: colon)...])
            } else {
                yes = branches
                no = ""
            }
            let answered = !(values[name]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            return answered ? yes : no
        }
        // {random:N}, N digits (1...32, default 6).
        if token.hasPrefix("random:") {
            let n = Int(token.dropFirst("random:".count).trimmingCharacters(in: .whitespaces)) ?? 6
            let count = min(max(n, 1), 32)
            return String((0..<count).map { _ in String(Int.random(in: 0...9)) }.joined())
        }
        return nil
    }
}

// MARK: - Snippet Expander
// Watches global key input for snippet abbreviations and expands them in the
// frontmost app by backspacing the abbreviation and typing the snippet
// content (never touches the clipboard). Requires Accessibility permission,
// which is also what gates the monitor itself: without it, CGEvent synthesis
// silently does nothing, so the monitor simply does not start.

final class SnippetExpander: NSObject {
    static let enabledKey = "utilix_snippet_expansion_enabled"
    static let excludedAppsKey = "utilix_snippet_excluded_apps"
    static let noticeKey = "utilix_snippet_expansion_notice_shown"

    static let maxBufferSize = 64
    static let maxSnippetLength = 5000
    static let expansionCooldown: TimeInterval = 1.5

    private weak var utilities: Utilities?
    private var monitor: Any?
    private var buffer: [Character] = []
    private let bufferQueue = DispatchQueue(label: "utilix.snippet-buffer")
    private var lastExpansionAt = Date.distantPast
    private var isExpanding = false
    /// Cached once, compared per keystroke, never changes at runtime.
    private static let ownBundleID: String? = Bundle.main.bundleIdentifier

    init(utilities: Utilities) {
        self.utilities = utilities
        super.init()
    }

    var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    /// Whether the global key monitor is currently installed.
    var isRunning: Bool { monitor != nil }

    /// Pure gate (unit-tested). Three things have to be true and only two used
    /// to be checked here: the Snippets UTILITY on, the expansion preference
    /// on, Accessibility granted. Leaving the utility switch out meant turning
    /// Snippets off in the palette hid the pane while the global key monitor
    /// kept rewriting the user's typing system-wide (audit C2).
    static func shouldRun(utilityEnabled: Bool, expansionEnabled: Bool,
                          trusted: Bool) -> Bool {
        utilityEnabled && expansionEnabled && trusted
    }

    /// Live gate. The utility half is read from the store, so disabling
    /// Snippets stops expansion no matter which surface did it.
    var shouldBeRunning: Bool {
        Self.shouldRun(utilityEnabled: utilities?.isSnippetsEnabled ?? true,
                       expansionEnabled: isEnabled,
                       trusted: AccessibilityPermission.isEffectivelyTrusted())
    }

    // MARK: Monitor lifecycle

    func start() {
        stop()
        guard shouldBeRunning else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyDown(event)
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        resetBuffer()
    }

    func resetBuffer() {
        bufferQueue.sync { buffer.removeAll() }
    }

    // MARK: Key handling

    private func handleKeyDown(_ event: NSEvent) {
        // Shortcuts (⌘/⌃/⌥/fn) never carry snippet input; reset so a hotkey
        // sequence can't leave stale characters behind.
        let flags = event.modifierFlags.intersection([.command, .control, .option, .function])
        guard flags.isEmpty else {
            resetBuffer()
            return
        }
        guard let chars = event.charactersIgnoringModifiers, chars.count == 1,
              let ch = chars.first, ch != "\n", ch != "\r", ch != "\t", ch != "\u{7F}" else {
            resetBuffer()
            return
        }
        // Buffer every printable keystroke first: suffix matching spans
        // earlier characters, so even non-trigger keys must be recorded.
        bufferQueue.sync {
            buffer.append(ch)
            if buffer.count > Self.maxBufferSize {
                buffer.removeFirst(buffer.count - Self.maxBufferSize)
            }
        }

        // Only expand when this very keystroke completed the abbreviation, so
        // a lingering suffix can't re-trigger on later unrelated keys.
        // Candidate scan first (pure memory over ≤20 snippets): most keystrokes
        // match nothing, and those must not pay a Workspace IPC.
        let typedLower = Character(String(ch).lowercased())
        guard let candidates = utilities?.snippets.compactMap({ snippet -> (Snippet, String)? in
            guard snippet.type == .text,
                  let abbr = snippet.abbreviation, !abbr.isEmpty,
                  !snippet.content.isEmpty,
                  snippet.content.count <= Self.maxSnippetLength,
                  abbr.lowercased().last == typedLower else { return nil }
            return (snippet, abbr)
        }), !candidates.isEmpty else { return }

        // Utilix's own fields (palette, snippet forms, preferences) must not
        // trigger expansion of snippets the user is literally editing. Checked
        // only on potential-match keystrokes (see above).
        if let own = Self.ownBundleID,
           NSWorkspace.shared.frontmostApplication?.bundleIdentifier == own {
            resetBuffer()
            return
        }

        var match: (snippet: Snippet, abbreviation: String, backspaces: Int)?
        bufferQueue.sync {
            let current = String(buffer)
            if let best = SnippetExpansionMatcher.bestMatchAny(
                buffer: current,
                fields: candidates.map(\.1)
            ), let found = candidates.first(where: { $0.1 == best }) {
                // Backspace only the alias actually typed (multi-alias
                // fields would otherwise over-delete).
                let n = SnippetExpansionMatcher.matchedLength(
                    buffer: current, abbreviationField: found.1) ?? found.1.count
                match = (found.0, found.1, n)
            }
        }
        guard let match else { return }

        DispatchQueue.main.async { [weak self] in
            self?.performExpansion(snippet: match.snippet, abbreviation: match.abbreviation,
                                   backspaceCount: match.backspaces)
        }
    }

    // MARK: Expansion

    private func performExpansion(snippet: Snippet, abbreviation: String, backspaceCount: Int? = nil) {
        guard !isExpanding,
              Date().timeIntervalSince(lastExpansionAt) > Self.expansionCooldown else { return }
        // Secure Input (password field, secure keyboard entry) eats
        // synthetic keys session-wide. The trigger monitor normally
        // never sees keystrokes there, but if Secure Input turned on
        // mid-buffer, refuse instead of backspacing into the void.
        guard !IsSecureEventInputEnabled() else { return }
        // Honor per-app exclusions.
        if let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           Self.isAppExcluded(front) {
            resetBuffer()
            return
        }
        lastExpansionAt = Date()
        isExpanding = true
        resetBuffer()

        guard let typing = utilities?.autoTypingManager else {
            isExpanding = false
            return
        }
        // Fill-in tokens resolve here (main thread, after the exclusion
        // check so ignored apps never pay a pasteboard read). Resolved text
        // that overflows the expansion ceiling aborts quietly, the common
        // case (small snippet + small clipboard) always fits.
        let clipboard = NSPasteboard.general.string(forType: .string)
        let resolved = SnippetTokenResolver.resolve(content: snippet.content, clipboardText: clipboard)
        typing.expandSnippet(backspaceCount: backspaceCount ?? abbreviation.count, text: resolved) { [weak self] in
            self?.isExpanding = false
        }
    }

    // MARK: Exclusions

    static func excludedAppIDs() -> [String] {
        UserDefaults.standard.stringArray(forKey: excludedAppsKey) ?? []
    }

    static func isAppExcluded(_ bundleID: String) -> Bool {
        excludedAppIDs().contains(bundleID)
    }

    static func addExcludedApp(_ bundleID: String) {
        var list = excludedAppIDs()
        if !list.contains(bundleID) {
            list.append(bundleID)
            UserDefaults.standard.set(list, forKey: excludedAppsKey)
        }
    }

    static func clearExclusions() {
        UserDefaults.standard.removeObject(forKey: excludedAppsKey)
    }
}