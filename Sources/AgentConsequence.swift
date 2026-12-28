import Foundation

// MARK: - AgentConsequence
//
// Audit batch 7: the approval card named the tool and showed raw arguments but
// never said what the call would touch ("this deletes 412 items"). The app's
// own panes are careful about that (the Trash confirm dialog names the count),
// and the agent path was the one place it was not. These are pure rules so the
// wording is pinned by tests; the counts come in as parameters because the
// numbers live on `Utilities`, not in the tool registry.

enum AgentConsequence {

    /// One plain sentence the consent card can show above Approve, or nil when
    /// the tool's own description is already the whole story (read-only tools).
    ///
    /// - Parameters:
    ///   - trashItemCount: current Trash contents, let the card name the count.
    ///   - clipboardHasContent: whether `copy_to_clipboard` would replace something.
    static func summary(tool: String,
                        arguments: [String: Any],
                        trashItemCount: Int? = nil,
                        clipboardHasContent: Bool? = nil) -> String? {
        switch tool {
        case "empty_trash":
            guard let count = trashItemCount else {
                return "Deletes everything in the Trash. This cannot be undone."
            }
            if count == 0 {
                return "The Trash is already empty, so this changes nothing."
            }
            return "Deletes \(count) item\(count == 1 ? "" : "s") from the Trash permanently. This cannot be undone."

        case "set_default_browser":
            guard let browser = arguments["browser"] as? String, !browser.isEmpty else {
                return "Changes the default web browser. macOS asks you to confirm."
            }
            return "Makes \(browser) handle web links. macOS asks you to confirm the change."

        case "run_shell_command":
            return "Runs with your user's permissions, outside Utilix."

        case "run_applescript":
            return "Controls other applications on your Mac."

        case "read_file":
            guard let path = arguments["path"] as? String else {
                return "Reads a file on this Mac."
            }
            let lines = arguments["max_lines"] as? Int ?? 100
            return "Reads up to \(min(lines, 500)) lines of \(shortPath(path))."

        case "list_directory":
            guard let path = arguments["path"] as? String else {
                return "Lists the names of files and folders."
            }
            return "Lists up to 50 entries in \(shortPath(path))."

        case "capture_screen_text":
            return "Captures the screen region you drag over next and reads the text in it."

        case "copy_to_clipboard":
            if clipboardHasContent == false {
                return "Replaces the clipboard contents."
            }
            if clipboardHasContent == true {
                return "Replaces what is on your clipboard right now."
            }
            return nil

        case "keep_awake":
            guard let minutes = arguments["minutes"] as? Int else {
                return "Keeps the Mac awake until you turn it off."
            }
            return minutes <= 0
                ? "Stops keeping the Mac awake."
                : "Keeps the Mac awake for \(minutes) minute\(minutes == 1 ? "" : "s")."

        default:
            return nil
        }
    }

    /// Last two path components, so a long path does not push the card wide.
    /// A bare name (or a path the user typed short) is returned unchanged.
    static func shortPath(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let parts = expanded.split(separator: "/").map(String.init)
        guard parts.count > 2 else { return path }
        return ".../" + parts.suffix(2).joined(separator: "/")
    }

    /// The reminder shown next to the Always control: dangerous tools never
    /// honour it, and saying so is better than offering a switch that silently
    /// does nothing.
    static func alwaysAllowFootnote(safety: String) -> String? {
        safety == "dangerous"
            ? "Destructive tools always ask, whatever you set here."
            : nil
    }
}
