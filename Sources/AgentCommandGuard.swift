import Foundation

// MARK: - AgentCommandGuard
//
// The agent's shell and AppleScript tools run as the user, so this file is the
// only thing between a model mistake and the user's files. A deny list is a
// blunt instrument and every serious implementation says so: Pydantic's shell
// harness ships a default denylist ("rm, dd, shutdown, …") while noting it is
// one layer, and the destructive_command_guard project exists precisely
// because pattern matching cannot be a sandbox. This app has no sandbox to put
// in front of the shell (the commands exist to drive the user's own Mac), so
// the guard is deliberately broad, refuses BEFORE the approval card (no
// approval can make a deletion allowed) and returns a plain-language reason
// the model is told to pass on rather than retry.
//
// Pure and unit-tested: the rules cannot drift from the words the user reads.

enum AgentCommandGuard {

    enum Verdict: Equatable {
        case allow
        case deny(reason: String)

        var isDenied: Bool {
            if case .deny = self { return true }
            return false
        }
    }

    // MARK: - Shell

    /// Command words that delete or wipe data. Matched in command position
    /// only (segment start, or after sudo/env/xargs/…), so `grep rm file`
    /// still runs.
    static let destructiveCommands: Set<String> = [
        "rm", "rmdir", "unlink", "srm", "shred", "trash", "trash-put",
        "mkfs", "newfs", "newfs_hfs", "newfs_msdos", "wipefs", "fdisk", "zap",
    ]

    /// Words that keep the token after them in command position.
    static let commandPrefixes: Set<String> = [
        "sudo", "command", "env", "nice", "nohup", "xargs", "time",
        "do", "then", "else", "eval", "exec", "-exec", "builtin",
    ]

    /// Delete-capable payloads hidden inside a one-liner. Raw scan on purpose:
    /// the payload lives inside the quotes the word scan strips, so a token
    /// walk alone would miss it.
    static let deleteInterpreterMarkers: [String] = [
        "os.remove(", "os.unlink(", "os.rmdir(", "shutil.rmtree(", "rmtree(",
        ".unlink()", ".rmdir(", "path.unlink", "path.rmdir",
        "file.delete", "fileutils.rm", "fs.rm(", "fs.rmdir(", "fs.unlink(",
        "remove-item", "del /f", "del /q",
    ]

    /// Delete-capable calls inside a `python3 -c` / `node -e` / `ruby -e`
    /// payload. Deliberately blunt (a payload is already suspicious) and only
    /// ever applied to the payload, never to the top-level command.
    static let deletePayloadMarkers: [String] = [
        "unlink", "rmtree", "remove(", ".rm(", ".rmdir", "delete(",
        "file.delete", "fileutils.rm", "shutil", "trash",
    ]

    /// Interpreters a model reaches for when a shell one-liner has to delete.
    static let inlineInterpreters: [String] = ["python", "python3", "node", "ruby", "perl", "php"]

    /// Classifies a shell command. `.allow` means "no deletion was found",
    /// never "this command is safe": the consent card and the danger tier are
    /// still the outer layers.
    static func verdict(forShell command: String) -> Verdict {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .allow }
        let lowered = text.lowercased()

        // 1. Interpreter one-liners and downloads piped into a shell: raw
        //    scans, because the payload is inside quotes.
        if let marker = deleteInterpreterMarkers.first(where: { lowered.contains($0) }) {
            return .deny(reason: message(matched: marker, what: "a delete-capable program call"))
        }
        if let pipe = shellPipeMarker(in: lowered) {
            return .deny(reason: message(matched: pipe, what: "piping a download into a shell"))
        }

        // 2. `sh -c "…"` hides a command inside a payload: classify it too.
        for payload in inlineShellPayloads(text) {
            let inner = verdict(forShell: payload)
            if case .deny(let reason) = inner { return .deny(reason: reason) }
        }
        // Interpreter one-liners (`python3 -c`, `node -e`) get their payload
        // read, because that is where a delete call hides from the word scan.
        for payload in inlineInterpreterPayloads(text) {
            let loweredPayload = payload.lowercased()
            if let marker = deletePayloadMarkers.first(where: { loweredPayload.contains($0) }) {
                return .deny(reason: message(matched: marker, what: "a delete-capable script"))
            }
        }

        // 3. Command-position scan, one segment per separator.
        for segment in segments(text) {
            let words = unquotedWords(segment)
            guard !words.isEmpty else { continue }
            if let hit = destructiveSegmentHit(words) {
                return .deny(reason: message(matched: hit, what: "a delete command"))
            }
        }
        return .allow
    }

    // MARK: - AppleScript

    /// Finder deletion and trash-emptying are refused, and `do shell script`
    /// payloads go through the shell rules above (AppleScript reaches the
    /// shell, so the guard has to follow it there).
    static func verdict(forAppleScript script: String) -> Verdict {
        let lowered = script.lowercased()
        if lowered.contains("do shell script") {
            for payload in appleScriptShellPayloads(script) {
                let inner = verdict(forShell: payload)
                if case .deny(let reason) = inner { return .deny(reason: reason) }
            }
        }
        for marker in ["empty trash", "empty the trash", "move to trash", "delete ", "to delete"] {
            if lowered.contains(marker) {
                return .deny(reason: message(matched: marker.trimmingCharacters(in: .whitespaces),
                                             what: "a Finder delete script"))
            }
        }
        return .allow
    }

    // MARK: - Tool entry point

    /// Guard for a tool call. `.allow` also means "not a guarded tool", so the
    /// executor can call this for every call in a batch.
    static func verdict(toolName: String, arguments: [String: Any]) -> Verdict {
        switch toolName {
        case "run_shell_command":
            guard let command = arguments["command"] as? String else { return .allow }
            return verdict(forShell: command)
        case "run_applescript":
            guard let script = arguments["script"] as? String else { return .allow }
            return verdict(forAppleScript: script)
        default:
            return .allow
        }
    }

    /// What the model (and the transcript) is told. It names the matched word
    /// and the rule, so the refusal is explainable instead of a silent no-op,
    /// and it forbids the retry loop a vague error invites.
    static func message(matched: String, what: String) -> String {
        "Blocked by Utilix security: \(what) was refused before it ran (matched: '\(matched)'), "
            + "and no approval can allow it. Nothing was executed. Tell the user plainly what was "
            + "blocked and why, and do not retry it or work around it."
    }

    // MARK: - Scanning helpers

    /// Splits on the shell's separators, ignoring separators inside quotes, so
    /// each piece can be scanned for its own command word. `(`/`)`/backticks
    /// split too: `echo $(rm -rf x)` hides a command in a substitution.
    static func segments(_ command: String) -> [String] {
        var out: [String] = []
        var current = ""
        var quote: Character?
        for ch in command {
            if let q = quote {
                current.append(ch)
                if ch == q { quote = nil }
            } else if ch == "'" || ch == "\"" {
                quote = ch
                current.append(ch)
            } else if ch == ";" || ch == "\n" || ch == "|" || ch == "&"
                        || ch == "(" || ch == ")" || ch == "`" {
                out.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        out.append(current)
        return out
    }

    /// Lowercased words of one segment with quoted spans dropped: `echo
    /// "rm -rf /"` must read as just `echo`.
    static func unquotedWords(_ segment: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quote: Character?
        for ch in segment {
            if let q = quote {
                if ch == q { quote = nil }
            } else if ch == "'" || ch == "\"" {
                quote = ch
            } else if ch.isWhitespace {
                if !current.isEmpty { words.append(current.lowercased()); current = "" }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { words.append(current.lowercased()) }
        return words
    }

    /// The destructive hit in one segment, if any: a delete command in command
    /// position, a delete subcommand of an otherwise ordinary tool, a
    /// `find … -delete`, or a `dd` that writes somewhere.
    static func destructiveSegmentHit(_ words: [String]) -> String? {
        for (index, word) in words.enumerated() {
            let inCommandPosition = index == 0 || commandPrefixes.contains(words[index - 1])
            guard inCommandPosition else { continue }
            // Exact word, or a dotted variant (`mkfs.hfs`, `newfs.msdos`).
            if destructiveCommands.contains(word)
                || destructiveCommands.contains(where: { word.hasPrefix($0 + ".") }) {
                return word
            }
            if let hit = subcommandHit(command: word, args: Array(words.dropFirst(index + 1))) {
                return hit
            }
        }
        if words.first == "find", words.contains("-delete") { return "-delete" }
        return nil
    }

    private static func subcommandHit(command: String, args: [String]) -> String? {
        switch command {
        case "diskutil":
            return args.first { $0.hasPrefix("erase") || $0 == "reformat"
                                || $0 == "zerodisk" || $0 == "securedisk" }
                .map { "diskutil \($0)" }
        case "defaults":
            return args.contains("delete") ? "defaults delete" : nil
        case "security":
            return args.first { $0.hasPrefix("delete") }.map { "security \($0)" }
        case "launchctl":
            return args.contains("remove") ? "launchctl remove" : nil
        case "gpt":
            return args.contains("destroy") ? "gpt destroy" : nil
        case "dd":
            return args.first { $0.hasPrefix("of=") }.map { "dd \($0)" }
        default:
            return nil
        }
    }

    /// `| sh` / `| bash` / `| zsh`, with the pipe inside quotes ignored (the
    /// segment scanner above only runs on the outside text; this scan is raw,
    /// so it stays deliberately small).
    static func shellPipeMarker(in lowered: String) -> String? {
        for shell in ["sh", "bash", "zsh"] {
            for variant in ["| \(shell)", "|\(shell)", "| sudo \(shell)"] {
                if lowered.contains(variant) { return variant }
            }
        }
        return nil
    }

    /// Quoted payloads handed to `sh -c` / `bash -c` / `zsh -c` (sudo
    /// optional), so the inner command is classified too.
    static func inlineShellPayloads(_ command: String) -> [String] {
        quotedPayloads(
            pattern: #"(?:^|[\s;|&(])(?:sudo\s+)?(?:sh|bash|zsh)\s+-c\s+(?:"([^"]*)"|'([^']*)')"#,
            in: command)
    }

    /// Quoted payloads handed to `python3 -c` / `node -e` / `ruby -e` / …
    static func inlineInterpreterPayloads(_ command: String) -> [String] {
        let interpreters = inlineInterpreters.joined(separator: "|")
        return quotedPayloads(
            pattern: #"(?:^|[\s;|&(])(?:\#(interpreters))\s+(?:-c|-e)\s+(?:"([^"]*)"|'([^']*)')"#,
            in: command, caseInsensitive: true)
    }

    /// Quoted payloads handed to AppleScript's `do shell script`.
    static func appleScriptShellPayloads(_ script: String) -> [String] {
        quotedPayloads(
            pattern: #"do\s+shell\s+script\s+(?:"([^"]*)"|'([^']*)')"#,
            in: script, caseInsensitive: true)
    }

    private static func quotedPayloads(pattern: String, in text: String,
                                       caseInsensitive: Bool = false) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: caseInsensitive ? [.caseInsensitive] : []) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            for group in 1..<match.numberOfRanges {
                if let r = Range(match.range(at: group), in: text), !r.isEmpty {
                    return String(text[r])
                }
            }
            return nil
        }
    }
}
