import Foundation

// MARK: - RetrievalMemory
//
// Audit 09 follow-up, P2: instead of stuffing snippets and clipboard history
// into the prompt, the model gets a `recall` tool that searches them and
// returns the top matches. Deliberately small and local: a keyword index over
// the user's own saved items, rebuilt per call (hundreds of items at most),
// so nothing extra is stored and no embedding model is needed.
//
// Pure search and formatting so ranking and excerpts are pinned by tests.

enum RetrievalSource: String {
    case snippet = "Snippet"
    case clipboard = "Clipboard"
}

struct RetrievalDocument: Equatable {
    let id: String
    let source: RetrievalSource
    /// Empty when the source has no natural title (clipboard entries).
    let title: String
    let text: String
}

struct RetrievalMatch: Equatable {
    let document: RetrievalDocument
    let score: Double
    let excerpt: String
}

enum RetrievalMemory {

    /// Words of two or more alphanumerics, lowercased, deduped, capped. One
    /// character of query noise ("a", "?") would otherwise match everything.
    static func tokenize(_ text: String, limit: Int = 12) -> [String] {
        var seen = Set<String>()
        var tokens: [String] = []
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        for word in words {
            let token = String(word)
            guard token.count >= 2, !seen.contains(token) else { continue }
            seen.insert(token)
            tokens.append(token)
            if tokens.count >= limit { break }
        }
        return tokens
    }

    /// Keyword search: occurrences of each query token (capped at three per
    /// token so one repeated word cannot dominate) plus a title boost. Ties
    /// sort by title so the order is deterministic.
    static func search(_ query: String, in documents: [RetrievalDocument], limit: Int = 5) -> [RetrievalMatch] {
        let queryTokens = tokenize(query)
        guard !queryTokens.isEmpty, limit > 0 else { return [] }

        var matches: [RetrievalMatch] = []
        for document in documents {
            let haystack = (document.title + " " + document.text).lowercased()
            let title = document.title.lowercased()
            var score = 0.0
            for token in queryTokens {
                let occurrences = haystack.components(separatedBy: token).count - 1
                if occurrences > 0 {
                    score += Double(min(occurrences, 3))
                }
                if title.contains(token) {
                    score += 2
                }
            }
            guard score > 0 else { continue }
            matches.append(RetrievalMatch(
                document: document,
                score: score,
                excerpt: excerpt(in: document.text, matching: queryTokens)
            ))
        }

        let sorted = matches.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.document.title < $1.document.title
        }
        return Array(sorted.prefix(limit))
    }

    /// A one-line window around the first query hit, with "..." when either
    /// side was clipped. Falls back to the head of the text when the hit was
    /// only in the title.
    static func excerpt(in text: String, matching query: String) -> String {
        excerpt(in: text, matching: tokenize(query))
    }

    static func excerpt(in text: String, matching queryTokens: [String], maxLength: Int = 160) -> String {
        let single = text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !single.isEmpty else { return "" }
        guard single.count > maxLength else { return single }

        var hitOffset: Int?
        for token in queryTokens {
            if let range = single.range(of: token, options: .caseInsensitive) {
                let offset = single.distance(from: single.startIndex, to: range.lowerBound)
                if hitOffset == nil || offset < hitOffset! {
                    hitOffset = offset
                }
            }
        }
        guard let anchor = hitOffset else {
            return String(single.prefix(maxLength)) + "..."
        }

        let startOffset = max(0, anchor - maxLength / 3)
        let endOffset = min(single.count, startOffset + maxLength)
        let start = single.index(single.startIndex, offsetBy: startOffset)
        let end = single.index(single.startIndex, offsetBy: endOffset)
        var out = String(single[start..<end])
        if startOffset > 0 { out = "..." + out }
        if endOffset < single.count { out += "..." }
        return out
    }

    /// The text the `recall` tool returns. Honest empty state instead of a
    /// silent blank the model would fill with a guess.
    static func report(query: String, documents: [RetrievalDocument], limit: Int = 5) -> String {
        let matches = search(query, in: documents, limit: limit)
        guard !matches.isEmpty else {
            return "No saved snippets or clipboard entries match \"\(query)\"."
        }
        return matches.enumerated().map { index, match -> String in
            let label = match.document.title.isEmpty ? "" : " \(match.document.title)"
            return "\(index + 1). \(match.document.source.rawValue)\(label): \(match.excerpt)"
        }.joined(separator: "\n")
    }

    /// Snapshot of the searchable items, built on the main actor (Utilities is
    /// main-thread-bound). Text snippets only, each item capped at 2000
    /// characters, so a giant clipboard entry cannot blow up the search.
    @MainActor
    static func documents(from utilities: Utilities) -> [RetrievalDocument] {
        var documents: [RetrievalDocument] = []

        for snippet in utilities.snippets where snippet.type == .text {
            let text = String(snippet.content.prefix(2000))
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let title = snippet.abbreviation.map { "\(snippet.title) (\($0))" } ?? snippet.title
            documents.append(RetrievalDocument(
                id: "snippet-\(snippet.id)", source: .snippet, title: title, text: text))
        }

        for item in utilities.clipboardHistory {
            let text = String(item.text.prefix(2000))
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            documents.append(RetrievalDocument(
                id: "clipboard-\(item.id)", source: .clipboard, title: "", text: text))
        }

        return documents
    }
}
