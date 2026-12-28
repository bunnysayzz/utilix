import Foundation

// MARK: - TranslateBatch
// Pure translation batch helpers (Foundation-only). Multi-line input
// becomes one row per line with per-row retry upstream; this file owns
// what is sharable without the network: placeholder protection (code,
// format args, template vars survive translation verbatim), glossary
// pre-application, formality prompt flags, and an exact-match memory
// (TM) so repeats skip the model. DeepL glossary/formality + Apple
// TranslationSession per-language-batch patterns, adapted to prompt text.

enum TranslateFormality: String, CaseIterable {
    case auto, formal, informal
}

enum TranslateBatch {
    /// Splits batch input into non-blank rows (per-row retry upstream).
    static func rows(_ text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    // MARK: Placeholder protection

    /// Masks `{var}`, `%@`, `%d`, `%s`, `{{x}}`, `$NAME`, `<tag>` spans as
    /// indexed tokens so the model copies them instead of translating.
    /// Returns masked text + table; unmask restores exactly.
    static func protect(_ text: String) -> (masked: String, table: [String]) {
        let pattern = #"\{\{[^{}]*\}\}|\{[^{}]*\}|%[@dsdufi@]|%[0-9]+\$[@dsdufi@]|\$[A-Z_][A-Z0-9_]*|</?[a-zA-Z][^>]*>"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return (text, [])
        }
        var table: [String] = []
        var out = ""
        var last = text.startIndex
        let ns = text as NSString
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let r = Range(m.range, in: text) else { continue }
            out += text[last..<r.lowerBound]
            out += "⟦\(table.count)⟧"
            table.append(String(text[r]))
            last = r.upperBound
        }
        out += text[last...]
        return (out, table)
    }

    static func unmask(_ text: String, table: [String]) -> String {
        var out = text
        for (i, original) in table.enumerated() {
            out = out.replacingOccurrences(of: "⟦\(i)⟧", with: original)
        }
        return out
    }

    // MARK: Glossary + formality prompt flags

    /// Applies glossary pairs (source → required target term) as a prompt
    /// block. Exact-phrase matching happens model-side; an empty glossary
    /// yields "" (no prompt noise).
    static func glossaryBlock(_ glossary: [String: String]) -> String {
        guard !glossary.isEmpty else { return "" }
        let lines = glossary.keys.sorted().map { "  - \"\($0)\" must be translated as \"\(glossary[$0]!)\"" }
        return "Use these exact terms:\n" + lines.joined(separator: "\n") + "\n"
    }

    static func formalityLine(_ formality: TranslateFormality, language: String) -> String {
        switch formality {
        case .auto: return ""
        case .formal: return "Use formal address in \(language).\n"
        case .informal: return "Use informal address in \(language).\n"
        }
    }
}

// MARK: - TranslationMemory
// Exact-match reuse: identical (source, target-lang, mode) rows skip the
// model. In-memory LRU, cap 200; session-only (history already persists
// full turns elsewhere).

struct TranslationMemory {
    struct Key: Hashable {
        var source: String
        var target: String
        var mode: String
    }

    static let maxEntries = 200
    private var store: [Key: String] = [:]
    private var order: [Key] = []

    mutating func lookup(source: String, target: String, mode: String) -> String? {
        store[Key(source: source, target: target, mode: mode)]
    }

    mutating func record(source: String, target: String, mode: String, result: String) {
        let key = Key(source: source, target: target, mode: mode)
        if store[key] == nil {
            order.append(key)
        }
        store[key] = result
        while order.count > Self.maxEntries, let oldest = order.first {
            order.removeFirst()
            store.removeValue(forKey: oldest)
        }
    }
}
