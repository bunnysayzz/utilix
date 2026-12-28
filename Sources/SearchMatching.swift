import Foundation

// MARK: - Search Matching
// Shared matching logic for the command palette's fuzzy search.

enum SearchMatching {
    /// Subsequence match: true when every character of `query` appears in
    /// `text` in order (not necessarily contiguously). Comparison is done on
    /// the strings as given, lowercase both sides for case-insensitive search.
    static func fuzzyMatch(_ query: String, _ text: String) -> Bool {
        guard !query.isEmpty else { return true }
        var qi = query.startIndex
        var ti = text.startIndex
        while qi < query.endIndex && ti < text.endIndex {
            if query[qi] == text[ti] { qi = query.index(after: qi) }
            ti = text.index(after: ti)
        }
        return qi == query.endIndex
    }

    // MARK: - Ranked scoring

    /// Returns a quality score for `rawQuery` against `rawText`, or nil when
    /// there is no reasonable match. Higher is better. Tiers, from best to
    /// worst: exact > whole-text prefix > substring starting at a word
    /// boundary > substring anywhere > pure subsequence > typo-tolerant
    /// subsequence (small substitution budget). Kept deliberately coarse so
    /// callers can layer recency/usage boosts on top without them ever
    /// outweighing match quality.
    static func score(_ rawQuery: String, in rawText: String) -> Int? {
        let q = rawQuery.lowercased()
        let t = rawText.lowercased()
        guard !q.isEmpty, q.count <= t.count else { return nil }

        if q == t { return 1_000 }
        if t.hasPrefix(q) {
            // Longer, more specific prefixes rank above shorter ones but stay
            // below the perfect-equality tier above.
            return 960 + min(q.count, 30)
        }

        if let range = t.range(of: q) {
            // Bonus when the match starts at a word boundary (including the
            // string start): "clip" hitting "clipboard" beats it hitting
            // "autoclippy".
            let boundary = range.lowerBound == t.startIndex
                || t[t.index(before: range.lowerBound)] == " "
            let base = boundary ? 820 : 740
            return base + min(q.count, 20)
        }

        // Subsequence and typo paths need at least two characters, otherwise a
        // single stray letter would match every command.
        guard q.count >= 2 else { return nil }

        let (isSubsequence, gaps) = subsequenceWithGaps(q, t)
        if isSubsequence {
            // Long-distance letter hops are useful ("kpawk" → keep awake) but
            // clearly worse than any contiguous hit.
            return 620 - min(gaps, 250)
        }

        // Typo tolerance: allow a small substitution budget while embedding
        // the query in order. Only kicks in for longer queries so short typos
        // don't produce nonsense ("xqw" must not match everything).
        if q.count >= 4 {
            let allowed = max(1, q.count / 3)
            if let substitutions = minEmbedSubstitutions(q, in: t), substitutions <= allowed {
                return 330 - substitutions * 40
            }
        }
        return nil
    }

    /// Command ranking entry: single-token queries take the legacy
    /// whole-text path (behavior identical, byte for byte); multi-token
    /// queries require EVERY token to land, best field wins per token
    /// (title ×3, subtitle ×2, keywords ×1). "clipboard history" is two
    /// requirements, not one noisy subsequence.
    static func commandScore(query rawQuery: String, title: String,
                             subtitle: String, keywords: [String]) -> Int? {
        let tokens = rawQuery.lowercased().split(separator: " ")
            .map(String.init).filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        if tokens.count == 1 {
            return score(tokens[0], in: ([title, subtitle] + keywords).joined(separator: " "))
        }
        var total = 0
        for token in tokens {
            var best: Int? = nil
            if let s = score(token, in: title) { best = max(best ?? 0, s * 3) }
            if let s = score(token, in: subtitle) { best = max(best ?? 0, s * 2) }
            for kw in keywords {
                if let s = score(token, in: kw) { best = max(best ?? 0, s) }
            }
            guard let b = best else { return nil }
            total += b
        }
        return total
    }

    /// True when `q` appears in `t` in order, counting how many characters of
    /// `t` were skipped between the first and last matched character.
    private static func subsequenceWithGaps(_ q: String, _ t: String) -> (Bool, Int) {
        var qi = q.startIndex
        var gaps = 0
        var started = false
        for tc in t {
            if qi < q.endIndex {
                let qc = q[qi]
                if qc == tc {
                    qi = q.index(after: qi)
                    started = true
                } else if started {
                    gaps += 1
                }
            }
        }
        return (qi == q.endIndex, gaps)
    }

    /// Minimum number of single-character substitutions needed to embed `q`
    /// in `t` in order (skipping characters of `t` is free), or nil when `q`
    /// cannot fit in `t` at all.
    private static func minEmbedSubstitutions(_ q: String, in t: String) -> Int? {
        guard q.count <= t.count else { return nil }
        let qChars = Array(q)
        // best[i] = cheapest way to embed qChars[0..<i] into the text
        // processed so far, measured in substitutions.
        var best = [Int](repeating: Int.max, count: qChars.count + 1)
        best[0] = 0
        for tc in t {
            for i in stride(from: qChars.count, through: 1, by: -1) where best[i - 1] != Int.max {
                let cost = best[i - 1] + (tc == qChars[i - 1] ? 0 : 1)
                if cost < best[i] { best[i] = cost }
            }
        }
        return best[qChars.count] == Int.max ? nil : best[qChars.count]
    }
}
