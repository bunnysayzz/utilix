import Foundation

// MARK: - RegexPreviewEngine
// Pure regex tester (Foundation-only). Compiles on every keystroke like
// DevUtils continuous mode: invalid patterns return a typed error (shown
// inline in danger color) instead of throwing through the Run button.
// Test input is capped so catastrophic patterns stay cheap.

struct RegexHit: Equatable {
    var match: String
    var groups: [String]  // capture groups in order; "" when unmatched
}

enum RegexPreviewEngine {
    /// Max test-input bytes scanned. Longer inputs are prefix-scanned.
    static let maxScanBytes = 20 * 1024
    /// Wall-clock budget per match call (S11: catastrophic patterns used to
    /// run unbounded on the caller's thread, always the UI thread today).
    /// Over-budget throws a typed timeout instead of hanging.
    static let matchBudget: TimeInterval = 0.5

    /// Input convention for the `regex` tool: `PATTERN\n---\nTEXT`
    /// (same split as `diff`). Inline `(?i)` flags work; no flag row.
    static let separator = "\n---\n"

    static func splitToolInput(_ input: String) throws -> (pattern: String, text: String) {
        guard let range = input.range(of: separator) else {
            throw RegexPreviewError.message("Use PATTERN\\n---\\nTEXT")
        }
        let pattern = String(input[..<range.lowerBound])
        guard !pattern.isEmpty else { throw RegexPreviewError.message("Missing pattern before ---") }
        return (pattern, String(input[range.upperBound...]))
    }

    static func match(pattern: String, text: String) throws -> [RegexHit] {
        let regex: NSRegularExpression
        do {
            regex = try NSRegularExpression(pattern: pattern)
        } catch {
            throw RegexPreviewError.message("Invalid pattern: \(error.localizedDescription)")
        }
        let scanned: String
        if text.utf8.count > maxScanBytes {
            var prefix = text.prefix(maxScanBytes)
            while prefix.utf8.count > maxScanBytes { prefix = prefix.dropLast() }
            scanned = String(prefix)
        } else {
            scanned = text
        }
        let range = NSRange(scanned.startIndex..., in: scanned)
        return try matchBudgeted(regex: regex, text: scanned, range: range)
    }

    /// Runs matches() on a worker and takes the hits only within budget.
    /// Same fail-closed rule as ClipboardIgnore.CompiledPatterns.
    private static func matchBudgeted(regex: NSRegularExpression, text: String,
                                      range: NSRange) throws -> [RegexHit] {
        var hits: [RegexHit]?
        var done = false
        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            hits = regex.matches(in: text, range: range).map { m in
                let full = Range(m.range, in: text).map { String(text[$0]) } ?? ""
                var groups: [String] = []
                for i in 1..<m.numberOfRanges {
                    let r = m.range(at: i)
                    groups.append(Range(r, in: text).map { String(text[$0]) } ?? "")
                }
                return RegexHit(match: full, groups: groups)
            }
            done = true
            sem.signal()
        }
        guard sem.wait(timeout: .now() + matchBudget) == .success, done, let out = hits else {
            throw RegexPreviewError.message("Pattern timed out, simplify it (nested quantifiers like (a+)+ are exponential).")
        }
        return out
    }

    static func render(_ hits: [RegexHit]) -> String {
        guard !hits.isEmpty else { return "No matches" }
        return hits.enumerated().map { (i, h) in
            var line = "\(i + 1). \(h.match)"
            if !h.groups.isEmpty {
                line += "  (" + h.groups.enumerated().map { "$\($0.offset + 1)=\($0.element)" }.joined(separator: ", ") + ")"
            }
            return line
        }.joined(separator: "\n")
    }
}

enum RegexPreviewError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let m) = self { return m }
        return nil
    }
}
