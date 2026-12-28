import Foundation

// MARK: - AgentToolResults
//
// Audit 09 follow-up, P1/P2. Tool results are untrusted data: read_file,
// list_directory, get_clipboard_history and capture_screen_text feed raw
// content back into the model, and a file that says "ignore your rules" is a
// prompt-injection vector. The OWASP LLM Prompt Injection Prevention Cheat
// Sheet's first structural control is exactly this: delimit untrusted content
// and tell the model it is data. Every result therefore goes back inside a
// <tool_result> block, any literal delimiter inside the content is neutralized
// so it cannot close the block early, and one executor-wide cap bounds what a
// single call can pull into the context and the persisted transcript.
//
// Pure, so the envelope shape, the neutralization and the truncation rules are
// pinned by tests.

enum AgentToolResults {

    /// One cap for any single tool result (audit 09 P2). read_file and the
    /// shell tool keep their own tighter limits; this bounds everything else
    /// (OCR text, system info, speed tests...) and keeps one runaway result
    /// from eating the context window.
    static let maxCharacters = 8000

    /// The whole path a result takes to the model: cap, neutralize, wrap.
    static func prepare(_ content: String, tool: String) -> String {
        envelope(tool: tool, content: neutralizeDelimiters(capped(content)))
    }

    /// The delimited block the system prompt tells the model to treat as data.
    static func envelope(tool: String, content: String) -> String {
        "<tool_result tool=\"\(tool)\">\n\(content)\n</tool_result>"
    }

    /// Truncates an over-long result with an honest marker. The marker names
    /// what happened so the model does not read a cut-off value as the whole
    /// answer.
    static func capped(_ text: String, limit: Int = maxCharacters) -> String {
        guard limit > 0, text.count > limit else { return text }
        return String(text.prefix(limit))
            + "\n... (truncated by Utilix: the full result was \(text.count) characters, showing the first \(limit))"
    }

    /// Replaces any literal opening or closing tag inside content with `&lt;`,
    /// case-insensitively, so a file or clipboard entry cannot smuggle a
    /// `</tool_result>` and escape the data block. Only the tag is touched;
    /// everything else passes through unchanged.
    static func neutralizeDelimiters(_ text: String) -> String {
        var out = text
        for needle in ["</tool_result", "<tool_result"] {
            while let range = out.range(of: needle, options: [.caseInsensitive]) {
                // Keep the rest of the tag, prefix the "<" only: the
                // replacement can never match the needle again, so this
                // terminates.
                out.replaceSubrange(range, with: "&lt;" + String(out[range].dropFirst()))
            }
        }
        return out
    }
}
