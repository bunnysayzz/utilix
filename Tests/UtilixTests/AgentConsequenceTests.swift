import Foundation
#if DEBUG
@testable import UtilixCore

/// Audit batch 7 findings, pinned as rules: the consent card must name the
/// consequence (not just the tool), and the Settings dial must show the
/// position that is actually in force, including the cases where the tool's
/// own default is not "Ask".
func runAgentConsequenceTests() {

    // MARK: AgentConsequence.summary

    T.run("empty trash names the count and that it cannot be undone") {
        let text = AgentConsequence.summary(tool: "empty_trash", arguments: [:], trashItemCount: 412)
        T.expect(text?.contains("412") == true, "the count is the whole point of the line")
        T.expect(text?.contains("cannot be undone") == true)
    }

    T.run("empty trash singular reads as one item") {
        let text = AgentConsequence.summary(tool: "empty_trash", arguments: [:], trashItemCount: 1)
        T.expect(text?.contains("1 item ") == true, "got \(text ?? "nil")")
    }

    T.run("empty trash on an already-empty Trash says so instead of threatening") {
        let text = AgentConsequence.summary(tool: "empty_trash", arguments: [:], trashItemCount: 0)
        T.expect(text?.contains("already empty") == true, "got \(text ?? "nil")")
        T.expect(text?.contains("cannot be undone") == false, "nothing is destroyed, so no warning")
    }

    T.run("empty trash without a live count still warns without inventing a number") {
        let text = AgentConsequence.summary(tool: "empty_trash", arguments: [:])
        T.expect(text?.contains("cannot be undone") == true)
        T.expect(text?.contains("0") == false && text?.contains("1") == false)
    }

    T.run("default browser names the browser and macOS confirmation") {
        let text = AgentConsequence.summary(tool: "set_default_browser",
                                            arguments: ["browser": "Safari"])
        T.expect(text?.contains("Safari") == true)
        T.expect(text?.contains("macOS") == true)
    }

    T.run("shell and AppleScript state the reach, not a fake count") {
        T.expect(AgentConsequence.summary(tool: "run_shell_command", arguments: [:])?
            .contains("outside Utilix") == true)
        T.expect(AgentConsequence.summary(tool: "run_applescript", arguments: [:])?
            .contains("other applications") == true)
    }

    T.run("read file states the cap it will apply") {
        let text = AgentConsequence.summary(tool: "read_file",
                                           arguments: ["path": "/tmp/a/b/notes.txt", "max_lines": 900])
        T.expect(text?.contains("500") == true, "the cap is 500 even when asked for more")
        T.expect(text?.contains("notes.txt") == true)
    }

    T.run("read-only tools without a stored story return nil, so the card is not padded") {
        T.expect(AgentConsequence.summary(tool: "get_system_info", arguments: [:]) == nil)
        T.expect(AgentConsequence.summary(tool: "get_battery_info", arguments: [:]) == nil)
    }

    T.run("clipboard copy says it replaces what is there when something is there") {
        T.expect(AgentConsequence.summary(tool: "copy_to_clipboard", arguments: [:],
                                          clipboardHasContent: true)?
            .contains("right now") == true)
        T.expect(AgentConsequence.summary(tool: "copy_to_clipboard", arguments: [:],
                                          clipboardHasContent: false)?
            .contains("Replaces") == true)
    }

    T.run("keep awake names the duration, or that it stops") {
        T.expect(AgentConsequence.summary(tool: "keep_awake", arguments: ["minutes": 30])?
            .contains("30 minutes") == true)
        T.expect(AgentConsequence.summary(tool: "keep_awake", arguments: ["minutes": 0])?
            .contains("Stops") == true)
    }

    T.run("shortPath keeps long paths from widening the card") {
        T.expectEqual(AgentConsequence.shortPath("/Users/example/Desktop/Reports/q3.pdf"),
                      ".../Reports/q3.pdf")
        T.expectEqual(AgentConsequence.shortPath("notes.txt"), "notes.txt")
        T.expectEqual(AgentConsequence.shortPath("/tmp/a.txt"), "/tmp/a.txt")
    }

    // MARK: ToolAutonomyDisplay

    T.run("an explicit override is the position shown") {
        T.expectEqual(ToolAutonomyDisplay.position(override: .never, safety: "consent",
                                                   globalAutoApproveSafe: false), .never)
        T.expectEqual(ToolAutonomyDisplay.position(override: .always, safety: "safe",
                                                   globalAutoApproveSafe: false), .always)
    }

    T.run("a safe tool follows the global switch instead of reading as Ask") {
        T.expectEqual(ToolAutonomyDisplay.position(override: nil, safety: "safe",
                                                   globalAutoApproveSafe: true), .always)
        T.expectEqual(ToolAutonomyDisplay.position(override: nil, safety: "safe",
                                                   globalAutoApproveSafe: false), .ask)
    }

    T.run("consent and dangerous tools default to Ask when untouched") {
        T.expectEqual(ToolAutonomyDisplay.position(override: nil, safety: "consent",
                                                   globalAutoApproveSafe: true), .ask)
        T.expectEqual(ToolAutonomyDisplay.position(override: nil, safety: "dangerous",
                                                   globalAutoApproveSafe: true), .ask)
    }

    T.run("destructive tools are not offered Always, which the policy ignores") {
        T.expectEqual(ToolAutonomyDisplay.options(safety: "dangerous").contains(.always), false)
        T.expectEqual(ToolAutonomyDisplay.options(safety: "dangerous"), [.ask, .never])
        T.expectEqual(ToolAutonomyDisplay.options(safety: "consent").contains(.always), true)
    }

    T.run("picking the default stores nothing, so no fake choice is persisted") {
        T.expect(ToolAutonomyDisplay.storedOverride(position: .ask, safety: "consent",
                                                    globalAutoApproveSafe: false) == nil)
        T.expect(ToolAutonomyDisplay.storedOverride(position: .ask, safety: "dangerous",
                                                    globalAutoApproveSafe: true) == nil)
        T.expect(ToolAutonomyDisplay.storedOverride(position: .never, safety: "consent",
                                                    globalAutoApproveSafe: false) == .never)
    }

    T.run("with the global switch on, Always on a safe tool is the default and stores nothing") {
        T.expect(ToolAutonomyDisplay.storedOverride(position: .always, safety: "safe",
                                                    globalAutoApproveSafe: true) == nil)
        T.expect(ToolAutonomyDisplay.storedOverride(position: .ask, safety: "safe",
                                                    globalAutoApproveSafe: true) == .ask)
        T.expect(ToolAutonomyDisplay.storedOverride(position: .always, safety: "safe",
                                                    globalAutoApproveSafe: false) == .always)
    }

    T.run("the explanation matches the position, and destructive tools say they always ask") {
        T.expect(ToolAutonomyDisplay.explanation(position: .always, safety: "consent")
            .contains("without asking") == true)
        T.expect(ToolAutonomyDisplay.explanation(position: .never, safety: "consent")
            .contains("Blocked") == true)
        T.expect(ToolAutonomyDisplay.explanation(position: .ask, safety: "dangerous")
            .contains("Always asks") == true)
        T.expect(ToolAutonomyDisplay.explanation(position: .never, safety: "dangerous")
            .contains("Blocked") == true)
    }

    T.run("the store round-trips an override and clears it") {
        let probe = "utilix_test_probe_tool"
        defer { ToolAutonomyStore.setOverride(nil, for: probe) }
        T.expect(ToolAutonomyStore.override(for: probe) == nil)
        ToolAutonomyStore.setOverride(.never, for: probe)
        T.expectEqual(ToolAutonomyStore.override(for: probe), .never)
        ToolAutonomyStore.setOverride(nil, for: probe)
        T.expect(ToolAutonomyStore.override(for: probe) == nil)
    }

    T.run("every registered tool has a display name and a valid dial") {
        for tool in ToolRegistry.shared.tools {
            T.expect(!tool.displayName.isEmpty, "\(tool.name) has no readable name")
            T.expect(!ToolAutonomyDisplay.options(safety: tool.safety.rawValue).isEmpty,
                     "\(tool.name) offers no dial positions")
        }
    }
}
#endif
