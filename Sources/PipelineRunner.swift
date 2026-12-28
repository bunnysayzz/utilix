import Foundation

// MARK: - PipelineRunner
// Pure tool-chaining engine (Foundation-only). Runs `input | tool | tool`
// left to right over an injected step map, Boop-style: each step's output
// feeds the next, and a failure aborts with the 1-based step index so the
// UI can name the culprit. Injecting the map (instead of reaching into
// DevTools.tools) keeps this testable and keeps QuickTools as the only
// place that binds real tool ids.

enum PipelineRunner {
    /// Parses `a | b | c` step lists. Empty segments are dropped; an empty
    /// result throws (nothing to run).
    static func parseSteps(_ text: String) throws -> [String] {
        let steps = text.components(separatedBy: "|")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !steps.isEmpty else {
            throw PipelineError.message("Enter steps like base64_decode | json_format")
        }
        return steps
    }

    /// Runs `input` through `steps`, resolving each id in `tools`.
    /// Unknown ids and step failures throw with the step index.
    static func run(_ input: String, steps: [String],
                    tools: [String: (String) throws -> String]) throws -> String {
        var current = input
        for (i, id) in steps.enumerated() {
            guard let tool = tools[id] else {
                throw PipelineError.message("Step \(i + 1): unknown tool '\(id)'")
            }
            do {
                current = try tool(current)
            } catch {
                throw PipelineError.message("Step \(i + 1) (\(id)) failed: \(error.localizedDescription)")
            }
        }
        return current
    }
}

enum PipelineError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let m) = self { return m }
        return nil
    }
}
