import Foundation
import Combine

// MARK: - AgentAuditLog
//
// Audit 09 follow-up, P1: ToolExecutionEntry died with the session, so "what
// did the assistant actually do to my machine" had no answer, and the new
// deletion refusals were invisible. This store keeps the last 200 terminal
// outcomes (completed, error, user-denied, app-blocked) on disk under the app
// support directory, newest first, and feeds the Settings → AI "Agent
// Activity" list. Denied and blocked calls are included on purpose.
//
// Deliberately NOT stored: tool results, file contents, clipboard text. The
// argument summary is a short preview (what was asked), the detail is limited
// to error and refusal reasons. The transcript and the tools themselves remain
// the only places full content lives.

enum AgentAuditOutcome: String, Codable {
    case completed
    case error
    case denied    // the user pressed Deny
    case blocked   // the app refused before it could run (deletion guard / autonomy Never)

    var label: String {
        switch self {
        case .completed: return "Ran"
        case .error: return "Failed"
        case .denied: return "Denied"
        case .blocked: return "Blocked"
        }
    }
}

struct AgentAuditRecord: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let toolName: String
    let argumentSummary: String
    let safety: String
    let outcome: AgentAuditOutcome
    /// Short error or refusal reason. Never the tool result itself.
    let detail: String?

    var displayName: String {
        toolName.replacingOccurrences(of: "_", with: " ").capitalized
    }

    init(id: UUID, date: Date, toolName: String, argumentSummary: String,
         safety: String, outcome: AgentAuditOutcome, detail: String?) {
        self.id = id
        self.date = date
        self.toolName = toolName
        self.argumentSummary = argumentSummary
        self.safety = safety
        self.outcome = outcome
        self.detail = detail
    }

    /// Nil for in-flight states: the log only records what actually happened.
    init?(entry: ToolExecutionEntry) {
        let outcome: AgentAuditOutcome
        let detail: String?
        switch entry.status {
        case .completed:
            outcome = .completed
            detail = nil
        case .error(let message):
            outcome = .error
            detail = AgentAuditRecord.preview(message, limit: 120)
        case .denied:
            outcome = .denied
            detail = nil
        case .blocked(let reason):
            outcome = .blocked
            detail = AgentAuditRecord.preview(reason, limit: 120)
        case .pending, .executing:
            return nil
        }
        self.init(id: entry.id, date: entry.timestamp, toolName: entry.toolName,
                  argumentSummary: AgentAuditRecord.summarize(entry.arguments),
                  safety: entry.safety.rawValue, outcome: outcome, detail: detail)
    }

    /// One readable line for an argument dictionary: sorted keys, values
    /// flattened and shortened. What was asked, not what came back.
    static func summarize(_ arguments: [String: Any]) -> String {
        guard !arguments.isEmpty else { return "" }
        var out = arguments.keys.sorted()
            .map { "\($0): \(preview(value: arguments[$0]))" }
            .joined(separator: ", ")
        if out.count > 200 {
            out = String(out.prefix(200)) + "..."
        }
        return out
    }

    private static func preview(value: Any?) -> String {
        switch value {
        case let text as String:
            return preview(text, limit: 60)
        case let flag as Bool:
            return flag ? "true" : "false"
        case let number as NSNumber:
            return number.stringValue
        case let value?:
            if JSONSerialization.isValidJSONObject(value),
               let data = try? JSONSerialization.data(withJSONObject: value),
               let json = String(data: data, encoding: .utf8) {
                return preview(json, limit: 60)
            }
            return preview(String(describing: value), limit: 60)
        case .none:
            return ""
        }
    }

    /// Single line, trimmed, capped. Newlines collapse so a multi-line
    /// command cannot turn one log row into a wall.
    static func preview(_ text: String, limit: Int) -> String {
        let single = text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return single.count > limit ? String(single.prefix(limit)) + "..." : single
    }
}

@MainActor
final class AgentAuditLog: ObservableObject {

    static let shared = AgentAuditLog(
        fileURL: MemoryManager.shared.appSupportURL.appendingPathComponent("agent_audit.json")
    )
    static let maxRecords = 200

    /// Newest first. @Published so Settings follows live while the agent runs.
    @Published private(set) var records: [AgentAuditRecord] = []

    private let fileURL: URL?
    private let writeQueue = DispatchQueue(label: "com.utilix.agent-audit", qos: .utility)

    /// - Parameter fileURL: nil keeps the log in memory (tests); the app
    ///   passes the app-support path.
    init(fileURL: URL?) {
        self.fileURL = fileURL
        self.records = Self.load(from: fileURL)
    }

    func record(_ entry: ToolExecutionEntry) {
        guard let record = AgentAuditRecord(entry: entry) else { return }
        records.insert(record, at: 0)
        if records.count > Self.maxRecords {
            records.removeLast(records.count - Self.maxRecords)
        }
        persist()
    }

    func clear() {
        records = []
        persist()
    }

    private func persist() {
        guard let fileURL else { return }
        let snapshot = records
        writeQueue.async {
            do {
                try FileManager.default.createDirectory(
                    at: fileURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let data = try JSONEncoder().encode(snapshot)
                try data.write(to: fileURL, options: .atomic)
            } catch {
                // A failed write must never break the agent loop; the
                // in-memory list stays right and the next record retries.
            }
        }
    }

    private static func load(from fileURL: URL?) -> [AgentAuditRecord] {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([AgentAuditRecord].self, from: data) else {
            return []
        }
        return Array(decoded.prefix(maxRecords))
    }
}
