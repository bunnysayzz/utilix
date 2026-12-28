import AppKit
import Foundation

// MARK: - System toggles (palette commands, each independent)
//
// One-key switches for system state Apple scatters across Settings and
// Control Center. Every toggle is independent (one OS regression can't sink
// the set) and honest about its mechanism in comments. Heavy work runs
// off-main with NotificationCenter-free completion via AppNotifications.
//
// Deliberately absent: Focus modes (no reliable API — the Shortcuts
// "Set Focus" action is the supported path) and Lock Screen (the OS hotkey
// Ctrl-Cmd-Q already exists; a second one adds nothing).
enum ToggleError: Error {
    case spawnFailed
}

enum SystemToggles {
    // MARK: Pure builders (unit-tested)

    /// Focus shortcut name (user-renamable, Tier-3; default matches the
    /// setup copy below). Missing key = default (nothing written until the
    /// user renames, so fresh installs never pollute defaults).
    static let focusShortcutKey = "utilix.systemToggleFocusShortcut"
    static let defaultFocusShortcut = "Toggle Focus"

    /// AppleScript flipping dark mode (self-toggling: needs no read).
    /// First run raises the Automation prompt for System Events — the OS
    /// owns that sheet; error -1743 below translates it honestly.
    static func darkModeScript() -> String {
        #"tell application "System Events" to tell appearance preferences to set dark mode to not dark mode"#
    }

    /// Live appearance (cached global domain; lags one refresh after a
    /// toggle, which is why the toggle itself never reads first).
    static func isDarkMode() -> Bool {
        (UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain) as? [String: Any])?["AppleInterfaceStyle"] as? String == "Dark"
    }

    static func desktopIconsShown(from defaultsReadOutput: String?) -> Bool {
        // Missing key = Finder default = icons shown.
        guard let output = defaultsReadOutput?.trimmingCharacters(in: .whitespacesAndNewlines),
              !output.isEmpty else { return true }
        return output == "1"
    }

    static func desktopIconsWriteArgv(shown: Bool) -> [String] {
        ["write", "com.apple.finder", "CreateDesktop", "-bool", shown ? "YES" : "NO"]
    }

    // MARK: Finder-domain state, read without a subprocess
    //
    // The palette status pills run inside the palette's body, so shelling out
    // to `defaults read` per render is not an option. CFPreferences reads the
    // same domain for free, with the same semantics the parsed-output helpers
    // already had: a missing key is Finder's default (icons shown, dotfiles
    // hidden). Audit ST1.

    private static func finderPreference(_ key: String) -> Any? {
        UserDefaults(suiteName: "com.apple.finder")?.object(forKey: key)
    }

    /// `defaults read`-shaped value in, bool out (unit-tested).
    static func desktopIconsShown(rawValue: Any?) -> Bool {
        (rawValue as? NSNumber)?.boolValue ?? true
    }

    static func hiddenFilesShown(rawValue: Any?) -> Bool {
        (rawValue as? NSNumber)?.boolValue ?? false
    }

    static func desktopIconsShownNow() -> Bool {
        desktopIconsShown(rawValue: finderPreference("CreateDesktop"))
    }

    static func hiddenFilesShownNow() -> Bool {
        hiddenFilesShown(rawValue: finderPreference("AppleShowAllFiles"))
    }

    // MARK: Runners (background, notify on main)

    private static func run(_ launchPath: String, _ args: [String], timeout: TimeInterval = 10) throws -> Data {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: launchPath)
        proc.arguments = args
        proc.standardOutput = Pipe()
        proc.standardError = FileHandle.nullDevice
        return try MonitorProcess.run(proc, timeout: timeout)
    }

    private static func relaunchFinder() throws {
        _ = try run("/usr/bin/killall", ["Finder"])
    }

    static func toggleDarkMode() {
        DispatchQueue.global(qos: .utility).async {
            var message: (title: String, body: String)? = nil
            if let script = NSAppleScript(source: darkModeScript()) {
                var error: NSDictionary?
                script.executeAndReturnError(&error)
                if let error {
                    let code = (error[NSAppleScript.errorNumber] as? Int) ?? 0
                    message = code == -1743
                        ? ("Couldn't switch appearance",
                           "Allow Utilix under System Settings → Privacy → Automation.")
                        : ("Couldn't switch appearance", "System Events didn't respond.")
                }
            } else {
                message = ("Couldn't switch appearance", "System Events didn't respond.")
            }
            if let message {
                AppNotifications.send(title: message.title, body: message.body, sound: false)
            }
        }
    }

    static func toggleDesktopIcons() {
        DispatchQueue.global(qos: .utility).async {
            do {
                // Optional.flatMap over Data would iterate BYTES (Data is a
                // Sequence): bind first, then decode.
                guard let data = try? run("/usr/bin/defaults", ["read", "com.apple.finder", "CreateDesktop"]) else {
                    throw ToggleError.spawnFailed
                }
                let shown = desktopIconsShown(from: String(data: data, encoding: .utf8))
                _ = try run("/usr/bin/defaults", desktopIconsWriteArgv(shown: !shown))
                try relaunchFinder()
                AppNotifications.send(title: shown ? "Desktop icons hidden" : "Desktop icons shown",
                                      body: "Finder was relaunched to apply it.",
                                      sound: false)
            } catch {
                AppNotifications.send(title: "Couldn't flip desktop icons",
                                      body: "Try again, or toggle in Finder directly.",
                                      sound: false)
            }
        }
    }

    /// Shared by the palette command AND the Services action (single
    /// implementation; AppDelegate's closure forwards here).
    static func toggleHiddenFiles() {
        DispatchQueue.global(qos: .utility).async {
            do {
                guard let data = try? run("/usr/bin/defaults", ["read", "com.apple.finder", "AppleShowAllFiles"]) else {
                    throw ToggleError.spawnFailed
                }
                let shown = ServicesProvider.hiddenFilesShown(from: String(data: data, encoding: .utf8))
                _ = try run("/usr/bin/defaults", ServicesProvider.hiddenFilesWriteArgv(shown: !shown))
                try relaunchFinder()
                AppNotifications.send(title: shown ? "Hidden files hidden" : "Hidden files shown",
                                      body: "Finder was relaunched to apply it.",
                                      sound: false)
            } catch {
                AppNotifications.send(title: "Couldn't flip hidden files",
                                      body: "Try again, or toggle in Finder directly.",
                                      sound: false)
            }
        }
    }

    static func sleepDisplay() {
        // pmset needs no privilege for displaysleepnow and the screen going
        // dark IS the confirmation. A spawn failure, though, was
        // indistinguishable from success (audit ST4), so it reports.
        DispatchQueue.global(qos: .utility).async {
            do {
                _ = try run("/usr/bin/pmset", ["displaysleepnow"])
            } catch {
                AppNotifications.send(title: "Couldn't sleep the display",
                                      body: "Run it again, or use ⌃⇧⏏.",
                                      sound: false)
            }
        }
    }

    // MARK: Focus toggle (Shortcuts CLI + user-owned shortcut)
    //
    // Sources (adapted, not copied): Apple `shortcuts(1)` (run by name,
    // exit 0/1), heyfocus Focus-from-Terminal guide (Set Focus action +
    // `shortcuts run`), Blake Crosley practitioners' reference (a prompting
    // shortcut pauses the CLI forever — the 15s timeout below is
    // load-bearing, not generous). No Apple API toggles Focus, so the user
    // owns one setup step: a "Toggle Focus"-named shortcut with a Set Focus
    // action. Missing shortcut reads as setup copy, never a silent fail.

    /// `shortcuts run "<name>"` argv (unit-tested).
    static func focusRunArgv(shortcutName: String) -> [String] {
        ["run", shortcutName]
    }

    // NOTE (audit ST3): there is deliberately no Focus state reader here. The
    // community "NSStatusItem Visible FocusModes" key describes whether the
    // Focus control is VISIBLE in Control Center, not whether a Focus is on,
    // so the palette's On/Off pill could report the opposite of the truth. A
    // wrong state is worse than no state, so the pill is gone until macOS
    // exposes a real query. The toggle itself is unaffected.

    static func focusShortcutName(defaults: UserDefaults = .standard) -> String {
        let stored = defaults.string(forKey: focusShortcutKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let stored, !stored.isEmpty else { return defaultFocusShortcut }
        return stored
    }

    /// Whether the named Shortcuts shortcut exists. Used as a prerequisite
    /// before arming the Focus hotkey: a global key that runs a missing
    /// shortcut would capture the combo and do nothing (audit/13, section D).
    /// Runs `shortcuts list` (no prompt, no Automation grant needed) and must be
    /// called off the main thread: it is a subprocess.
    static func focusShortcutExists(name: String? = nil, defaults: UserDefaults = .standard) -> Bool {
        let wanted = (name ?? focusShortcutName(defaults: defaults)).lowercased()
        guard let data = try? run("/usr/bin/shortcuts", ["list"], timeout: 10),
              let list = String(data: data, encoding: .utf8) else { return false }
        return list.components(separatedBy: .newlines).contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == wanted
        }
    }

    static func toggleFocus(shortcutName: String? = nil) {
        let name = shortcutName ?? focusShortcutName()
        DispatchQueue.global(qos: .utility).async {
            do {
                _ = try run("/usr/bin/shortcuts", focusRunArgv(shortcutName: name), timeout: 15)
            } catch {
                // Nonzero exit: either the shortcut is missing (setup copy)
                // or it prompted/hung past the timeout (honest copy). Tell
                // the two apart with one `shortcuts list` read.
                var missing = false
                if let data = try? run("/usr/bin/shortcuts", ["list"], timeout: 10),
                   let list = String(data: data, encoding: .utf8) {
                    missing = !list.components(separatedBy: .newlines).contains(name)
                }
                if missing {
                    AppNotifications.send(title: "Set up Focus first",
                                          body: "Create a Shortcuts shortcut named \"\(name)\" with a Set Focus action, then retry.",
                                          sound: false)
                } else {
                    AppNotifications.send(title: "Couldn't toggle Focus",
                                          body: "The shortcut may be asking for input — run it once in Shortcuts.",
                                          sound: false)
                }
            }
        }
    }
}
