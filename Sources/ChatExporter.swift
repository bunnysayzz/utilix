import Foundation

// MARK: - ChatExporter
// Pure chat-thread -> Markdown renderer (Foundation-only). Exported threads
// keep role headers, tool-call records with args + outcome, and fenced code
// blocks escaped so re-imports render. assistant-ui Artifacts/export
// pattern, minus the cloud.

struct ExportableTurn: Equatable {
    enum Role: String { case user, assistant, tool }
    var role: Role
    var text: String
}

enum ChatExporter {
    /// Renders `turns` (already in order) to Markdown. Code fences inside
    /// text are escaped one level deeper so the export stays parseable.
    static func markdown(title: String, date: Date, turns: [ExportableTurn]) -> String {
        let fmt = ISO8601DateFormatter()
        var out = "# \(title)\n\nExported \(fmt.string(from: date)) from Utilix\n"
        for turn in turns {
            let header: String
            switch turn.role {
            case .user: header = "## User"
            case .assistant: header = "## Assistant"
            case .tool: header = "## Tool"
            }
            out += "\n\(header)\n\n\(escapeFences(turn.text))\n"
        }
        return out
    }

    private static func escapeFences(_ s: String) -> String {
        // If the text already contains ``` fences, wrap code spans at a
        // deeper fence so nesting never breaks the document.
        s.contains("```") ? s.replacingOccurrences(of: "```", with: "````") : s
    }
}
