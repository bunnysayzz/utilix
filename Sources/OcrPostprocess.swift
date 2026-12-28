import Foundation

// MARK: - OcrPostprocess
// Pure OCR text cleanup (Foundation-only). Raw Vision lines carry
// end-of-line hyphens ("unin-\nvasive") and hard breaks that make pasted
// text unusable in docs. TextSniper compensates with keep-vs-strip layout
// intelligence; this is the same idea as a post-pass over delivered text:
// de-hyphenate always, then either keep breaks, strip them, or stitch
// single breaks into paragraphs (double breaks preserved).
//
// Runs at delivery (deliverMacVisionText), after the blank-gate, so
// capture misses never reach it and history stores cleaned text.

struct OcrPostprocessOptions: Equatable {
    /// Keep one break per line (default: today's behavior).
    var keepLineBreaks: Bool = true
    /// Join `word-\nword` hyphenations (default on: strictly better text).
    var dehyphenate: Bool = true
    /// Single `\n` -> space, `\n\n` stays a paragraph (default off).
    var stitchParagraphs: Bool = false

    static let defaults = OcrPostprocessOptions()
}

enum OcrPostprocess {
    static func process(_ text: String, options: OcrPostprocessOptions = .defaults) -> String {
        // Normalize CRLF/CR first so every rule sees \n only.
        var out = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if options.dehyphenate {
            // word-char, hyphen, newline, optional spaces, word-char.
            // Limit to a single pass over \n so intentional "a -\n b" lists
            // (spaces around the hyphen) are untouched.
            if let regex = try? NSRegularExpression(pattern: "(\\w)-\\n[ \\t]*(\\w)") {
                let range = NSRange(out.startIndex..., in: out)
                out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: "$1$2")
            }
        }
        if options.stitchParagraphs {
            // Protect paragraphs, fold singles, restore.
            let sentinel = "\u{E001}"
            out = out.replacingOccurrences(of: "\n\n", with: sentinel)
            // 3+ breaks collapse to one paragraph break (not two).
            while out.contains(sentinel + sentinel) {
                out = out.replacingOccurrences(of: sentinel + sentinel, with: sentinel)
            }
            out = out.replacingOccurrences(of: "\n", with: " ")
            out = out.replacingOccurrences(of: sentinel, with: "\n\n")
        } else if !options.keepLineBreaks {
            out = out.replacingOccurrences(of: "\n", with: " ")
        }
        // Tidy: collapse 3+ breaks, trim line ends + overall.
        if let collapse = try? NSRegularExpression(pattern: "\n{3,}") {
            let range = NSRange(out.startIndex..., in: out)
            out = collapse.stringByReplacingMatches(in: out, range: range, withTemplate: "\n\n")
        }
        let lines = out.components(separatedBy: "\n").map {
            $0.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .init(charactersIn: " \t"))
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
