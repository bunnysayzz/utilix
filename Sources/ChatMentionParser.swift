import Foundation

// MARK: - ChatMentionParser
// Pure @-mention + /-command parser (Foundation-only). Turns composer text
// into clean prompt text plus structured mentions the executor resolves to
// capped context (assistant-ui @-mentions pattern: included context shown
// as removable chips with token counts; resolution capped so one mention
// can never blow the context window).
//
// Syntax: @clipboard @history:N @snippet:name @vision @file:~/path
// Unknown @words stay literal (people type emails). Commands: line starts
// with /new /retry /model /export-md /clear.

struct ChatMention: Equatable {
    enum Kind: Equatable {
        case clipboard
        case history(Int)   // last N clips
        case snippet(String)
        case vision
        case file(String)
    }
    var kind: Kind
    /// Range in the ORIGINAL text (for chip overlay).
    var range: Range<String.Index>?
    var chipLabel: String

    static func == (lhs: ChatMention, rhs: ChatMention) -> Bool {
        lhs.kind == rhs.kind && lhs.chipLabel == rhs.chipLabel
    }
}

enum ChatCommand: String {
    case new = "/new"
    case retry = "/retry"
    case model = "/model"
    case exportMD = "/export-md"
    case clear = "/clear"
}

enum ChatMentionParser {
    /// Max context chars a single mention may inject. Truncation is flagged
    /// by the resolver (chip shows "truncated"), never silent.
    static let maxMentionChars = 8000

    /// Splits composer text into (cleanText, mentions, command). cleanText
    /// drops mention tokens (chips carry them); command is set only when
    /// the first non-blank line is a known /command.
    static func parse(_ text: String) -> (cleanText: String, mentions: [ChatMention], command: ChatCommand?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var command: ChatCommand? = nil
        if trimmed.hasPrefix("/") {
            let first = trimmed.components(separatedBy: .newlines).first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            let verb = first.components(separatedBy: .whitespaces).first ?? ""
            command = ChatCommand(rawValue: verb)
        }
        var mentions: [ChatMention] = []
        var clean = text
        // Scan for @tokens: @ + letters,_digits/:.~/- (stops at space/punct).
        let pattern = "@[A-Za-z][A-Za-z0-9_:~./-]*"
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return (text, [], command)
        }
        let ns = text as NSString
        let found = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        // Remove back-to-front so earlier ranges stay valid.
        for m in found.reversed() {
            let token = ns.substring(with: m.range)
            if let mention = classify(token) {
                mentions.append(mention)
                if let r = Range(m.range, in: clean) {
                    clean.removeSubrange(r)
                }
            }
        }
        mentions.reverse()
        // Collapse the gaps left by removed tokens.
        clean = clean.replacingOccurrences(of: "[ \t]{2,}", with: " ", options: .regularExpression)
        clean = clean.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return (clean.trimmingCharacters(in: .whitespacesAndNewlines), mentions, command)
    }

    private static func classify(_ token: String) -> ChatMention? {
        let body = String(token.dropFirst())
        if body == "clipboard" {
            return ChatMention(kind: .clipboard, range: nil, chipLabel: "@clipboard")
        }
        if body == "vision" {
            return ChatMention(kind: .vision, range: nil, chipLabel: "@vision")
        }
        if body.hasPrefix("history") {
            let rest = String(body.dropFirst("history".count))
            if rest.isEmpty { return ChatMention(kind: .history(1), range: nil, chipLabel: "@history") }
            if rest.hasPrefix(":"), let n = Int(rest.dropFirst()), n > 0, n <= 20 {
                return ChatMention(kind: .history(n), range: nil, chipLabel: "@history:\(n)")
            }
            return nil
        }
        if body.hasPrefix("snippet:") {
            let name = String(body.dropFirst("snippet:".count))
            guard !name.isEmpty else { return nil }
            return ChatMention(kind: .snippet(name), range: nil, chipLabel: "@snippet:\(name)")
        }
        if body.hasPrefix("file:") {
            let path = String(body.dropFirst("file:".count))
            guard !path.isEmpty else { return nil }
            return ChatMention(kind: .file(path), range: nil, chipLabel: "@file")
        }
        return nil
    }
}
