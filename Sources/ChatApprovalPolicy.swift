import Foundation

// MARK: - ChatApprovalPolicy
// Pure per-tool autonomy decision (Foundation-only). Three dial positions
// per tool, Always / Ask / Never, layered over the registry's own
// ToolSafety (safe/consent/dangerous), following the agentic-UX pattern of
// Suggest/Confirm/Execute + per-risk autonomy. Dangerous tools ALWAYS
// confirm: no override can auto-run them (the dial explains this instead
// of offering a fake choice).

enum ToolAutonomy: String, CaseIterable, Codable {
    case always  // run without asking (safe/consent tools only)
    case ask     // show approval card
    case never   // skip with a sibling result (mirrors denyToolCall)
}

enum ApprovalDecision: Equatable {
    case auto
    case confirm
    case blocked(reason: String)
}

/// Per-tool autonomy overrides, persisted in UserDefaults (Tier 3: small
/// session prefs, registered in PersistenceService's allowlist). Nil =
/// no override (registry default + global switch apply). Dangerous tools
/// ignore `.always` by design, see decide.
enum ToolAutonomyStore {
    static let defaultsKey = "utilix.toolAutonomy"

    static func override(for tool: String) -> ToolAutonomy? {
        guard let raw = (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String])?[tool] else {
            return nil
        }
        return ToolAutonomy(rawValue: raw)
    }

    static func setOverride(_ value: ToolAutonomy?, for tool: String) {
        var dict = (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String]) ?? [:]
        if let value {
            dict[tool] = value.rawValue
        } else {
            dict.removeValue(forKey: tool)
        }
        UserDefaults.standard.set(dict, forKey: defaultsKey)
    }

    static func resetAll() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }
}

/// What Settings shows for a tool, and what it is allowed to offer. Pure so
/// the dial cannot drift from the policy that reads it.
enum ToolAutonomyDisplay {

    /// The dial position to show. An explicit override wins; otherwise the
    /// tool's own default is shown (safe tools follow the global
    /// "auto-approve safe tools" switch, everything else already asks), so a
    /// tool with no override does not read as "Ask" while it is in fact
    /// running unattended.
    static func position(override: ToolAutonomy?,
                         safety: String,
                         globalAutoApproveSafe: Bool) -> ToolAutonomy {
        if let override { return override }
        return safety == "safe" && globalAutoApproveSafe ? .always : .ask
    }

    /// Options the picker offers. Destructive tools cannot be set to Always
    /// (ChatApprovalPolicy uses it only for safe/consent), so offering it
    /// there would be a switch that silently does nothing.
    static func options(safety: String) -> [ToolAutonomy] {
        safety == "dangerous" ? [.ask, .never] : [.always, .ask, .never]
    }

    /// What the current position means in a sentence, shown under the control
    /// so the dial is not a code the user has to learn.
    static func explanation(position: ToolAutonomy, safety: String) -> String {
        if safety == "dangerous" {
            return position == .never
                ? "Blocked. The assistant is told to work without it."
                : "Always asks, whatever the global switch says."
        }
        switch position {
        case .always: return "Runs on its own, without asking."
        case .ask: return "Asks for approval each time."
        case .never: return "Blocked. The assistant is told to work without it."
        }
    }

    /// Whether this position should be written as an override. Ask on a tool
    /// that already asks by default is the default, so storing it would leave
    /// a setting that looks like a choice and is not one.
    static func storedOverride(position: ToolAutonomy, safety: String,
                               globalAutoApproveSafe: Bool) -> ToolAutonomy? {
        let isDefault = position == (safety == "safe" && globalAutoApproveSafe ? .always : .ask)
        return isDefault ? nil : position
    }
}

enum ChatApprovalPolicy {
    /// Decides how a tool call proceeds. `safety` is the registry level
    /// ("safe"/"consent"/"dangerous"), `override` the user's per-tool dial
    /// (nil = default Ask for consent, auto for safe). `globalAutoApproveSafe`
    /// is the Settings "Auto-approve safe tools" switch: it sets the safe
    /// default, but a per-tool Ask/Never still wins; dangerous ALWAYS
    /// confirms (no override can auto-run them).
    static func decide(tool: String, safety: String, override: ToolAutonomy?,
                       globalAutoApproveSafe: Bool = false) -> ApprovalDecision {
        if safety == "dangerous" {
            // No override escapes this: destructive tools always confirm.
            if override == .never {
                return .blocked(reason: "\(tool) is disabled in autonomy settings.")
            }
            return .confirm
        }
        switch override {
        case .always:
            return safety == "safe" || safety == "consent" ? .auto
                : .confirm  // unknown safety levels fail closed
        case .ask:
            return .confirm
        case .never:
            return .blocked(reason: "\(tool) is disabled in autonomy settings.")
        case .none:
            if safety == "safe" { return globalAutoApproveSafe ? .auto : .confirm }
            return .confirm
        }
    }
}
