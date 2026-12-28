import Foundation
#if DEBUG
@testable import UtilixCore

// Feedback intake contract: client validation, payload caps, diagnostics
// shape, error mapping. Pure (no network in the suite — send() itself is
// covered by build + the live curl check at deploy time).
func runFeedbackTests() {

    T.run("kinds carry titles, icons, and placeholders") {
        T.expectEqual(FeedbackKind.bug.title, "Report a Bug")
        T.expectEqual(FeedbackKind.feature.title, "Request a Feature")
        T.expectFalse(FeedbackKind.bug.icon.isEmpty)
        T.expectFalse(FeedbackKind.feature.icon.isEmpty)
        T.expectFalse(FeedbackKind.bug.titlePlaceholder.isEmpty)
        T.expectFalse(FeedbackKind.feature.detailsPlaceholder.isEmpty)
    }

    T.run("validation hints blanks, passes real input") {
        T.expectEqual(FeedbackReporter.validationHint(title: "", details: "x"),
                      "Give it a one-line title.")
        T.expectEqual(FeedbackReporter.validationHint(title: "   ", details: "x"),
                      "Give it a one-line title.")
        T.expect(FeedbackReporter.validationHint(title: "t", details: "") != nil)
        T.expect(FeedbackReporter.validationHint(title: "t", details: "   ") != nil)
        T.expectNil(FeedbackReporter.validationHint(title: "Crash on paste", details: "Steps…"))
    }

    T.run("payload caps mirror the worker (120/4000/2000)") {
        T.expectEqual(FeedbackReporter.maxTitleChars, 120)
        T.expectEqual(FeedbackReporter.maxDetailsChars, 4000)
        T.expectEqual(FeedbackReporter.maxDiagnosticsChars, 2000)
        let long = String(repeating: "x", count: 5000)
        let body = FeedbackReporter.requestBody(kind: .bug, title: long,
                                                details: long, includeDiagnostics: false)
        T.expectEqual((body["title"] as? String)?.count, 120)
        T.expectEqual((body["details"] as? String)?.count, 4000)
        T.expectEqual(body["kind"] as? String, "bug")
        T.expectNil(body["diagnostics"])
    }

    T.run("request body carries kind + capped diagnostics when opted in") {
        let old = FeedbackReporter.endpointHost
        FeedbackReporter.endpointHost = "https://example.invalid"
        defer { FeedbackReporter.endpointHost = old }
        let body = FeedbackReporter.requestBody(kind: .feature, title: "t",
                                                details: "d", includeDiagnostics: true)
        T.expectEqual(body["kind"] as? String, "feature")
        let diag = body["diagnostics"] as? String ?? ""
        T.expect(diag.hasPrefix("Utilix "), "diagnostics open with the app version")
        T.expect(diag.contains("macOS "), "diagnostics name the OS")
        T.expect(diag.count <= FeedbackReporter.maxDiagnosticsChars)
    }

    T.run("diagnostics block is version + OS + chip, nothing else") {
        let block = FeedbackReporter.diagnosticsBlock(appVersion: "1.0.24",
                                                      macOSVersion: "15.1",
                                                      architecture: "arm64")
        T.expectEqual(block, "Utilix 1.0.24 · macOS 15.1 · arm64")
        // Closed vocabulary: no free-text fields can leak in.
        T.expectFalse(block.lowercased().contains("clipboard"))
        T.expectFalse(block.lowercased().contains("snippet"))
        T.expectFalse(block.lowercased().contains("chat"))
        T.expectFalse(block.lowercased().contains("key"))
    }

    T.run("diagnostics block appends model, memory, and last check") {
        let block = FeedbackReporter.diagnosticsBlock(appVersion: "1.0.25",
                                                      macOSVersion: "15.1",
                                                      architecture: "arm64",
                                                      model: "MacBookAir15,2",
                                                      memoryGB: 16,
                                                      lastCheckSummary: "checked 9:41 PM, nothing new")
        T.expectEqual(block, "Utilix 1.0.25 · macOS 15.1 · arm64 · MacBookAir15,2 · 16GB\nLast check: checked 9:41 PM, nothing new")
        // Absent fields omit cleanly (never "unknown"/"nil" as data).
        let bare = FeedbackReporter.diagnosticsBlock(appVersion: "1.0.25",
                                                     macOSVersion: "15.1",
                                                     architecture: "arm64",
                                                     model: nil, memoryGB: nil,
                                                     lastCheckSummary: nil)
        T.expectEqual(bare, "Utilix 1.0.25 · macOS 15.1 · arm64")
        T.expectFalse(bare.contains("unknown"))
        let zeroMem = FeedbackReporter.diagnosticsBlock(appVersion: "1.0.25",
                                                        macOSVersion: "15.1",
                                                        architecture: "arm64",
                                                        model: "", memoryGB: 0,
                                                        lastCheckSummary: "")
        T.expectEqual(zeroMem, "Utilix 1.0.25 · macOS 15.1 · arm64")
        // Closed vocabulary holds with the new fields too.
        for word in ["clipboard", "snippet", "chat", "password", "token", "permission"] {
            T.expectFalse(block.lowercased().contains(word), "leak: \(word)")
        }
    }

    T.run("hardware model + memory read live, never throw") {
        // Shape only (values vary by machine): non-empty model or nil,
        // positive GB or nil. Must never crash on any Mac.
        let model = FeedbackReporter.hardwareModel()
        if let model { T.expectFalse(model.isEmpty) }
        let mem = FeedbackReporter.memoryGB()
        if let mem { T.expect(mem > 0) }
    }

    T.run("last-check line reads the persisted row, nil when never checked") {
        let suite = UserDefaults(suiteName: "UtilixTestFeedbackCheck")!
        suite.removePersistentDomain(forName: "UtilixTestFeedbackCheck")
        defer { suite.removePersistentDomain(forName: "UtilixTestFeedbackCheck") }
        T.expectNil(FeedbackReporter.lastCheckSummaryFromDefaults(suite))
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        suite.set(date, forKey: UpdateCenter.lastCheckDateKey)
        suite.set(false, forKey: UpdateCenter.lastCheckFoundKey)
        let when = date.formatted(date: .omitted, time: .shortened)
        T.expectEqual(FeedbackReporter.lastCheckSummaryFromDefaults(suite),
                      "checked \(when), nothing new")
        suite.set(true, forKey: UpdateCenter.lastCheckFoundKey)
        suite.set("1.0.25", forKey: UpdateCenter.lastCheckVersionKey)
        T.expectEqual(FeedbackReporter.lastCheckSummaryFromDefaults(suite),
                      "checked \(when), found 1.0.25")
    }

    T.run("architecture reads the build target") {
        #if arch(arm64)
        T.expectEqual(FeedbackReporter.currentArchitecture(), "arm64")
        #else
        T.expectEqual(FeedbackReporter.currentArchitecture(), "x86_64")
        #endif
    }

    T.run("worker error codes map to the closed message set") {
        T.expectEqual(FeedbackReporter.SendError.from(code: "rate_limited"), .rateLimited)
        T.expectEqual(FeedbackReporter.SendError.from(code: "upstream_error"), .upstreamError)
        T.expectEqual(FeedbackReporter.SendError.from(code: "missing_fields"), .missingFields)
        T.expectEqual(FeedbackReporter.SendError.from(code: "duplicate"), .duplicate)
        T.expectEqual(FeedbackReporter.SendError.from(code: "nope-unknown"), .sendFailed)
        T.expectEqual(FeedbackReporter.SendError.from(code: nil), .sendFailed)
        for error in [FeedbackReporter.SendError.rateLimited, .duplicate, .offline,
                      .timedOut, .sendFailed, .notConfigured, .upstreamLimited] {
            T.expectFalse(error.message.isEmpty, "\(error) needs copy")
        }
    }

    T.run("limit copy never discloses counts, windows, or IP") {
        // The user hears "tomorrow", never "3/day", "24h", or "IP".
        let limitMessages = [FeedbackReporter.SendError.rateLimited.message,
                             FeedbackReporter.SendError.upstreamLimited.message,
                             FeedbackReporter.SendError.duplicate.message]
        for message in limitMessages {
            let lower = message.lowercased()
            T.expectFalse(lower.contains("limit"), "must not say limit: \(message)")
            T.expectFalse(lower.contains("ip"), "must not mention IP: \(message)")
            T.expectFalse(lower.contains("24h") || lower.contains("24 h"),
                          "must not name the window: \(message)")
            T.expectFalse(lower.contains("3/") || lower.contains("3 per"),
                          "must not name the count: \(message)")
            T.expectFalse(lower.range(of: "[0-9]", options: .regularExpression) != nil
                          && (lower.contains("report") && lower.contains("day") && lower.contains("3")),
                          "must not smuggle the quota: \(message)")
        }
    }

    T.run("install ID persists, regenerates on blank, hermetic") {
        let suite = UserDefaults(suiteName: "UtilixTestFeedbackInstall")!
        suite.removePersistentDomain(forName: "UtilixTestFeedbackInstall")
        defer { suite.removePersistentDomain(forName: "UtilixTestFeedbackInstall") }
        let first = FeedbackReporter.installID(defaults: suite)
        T.expectFalse(first.isEmpty)
        T.expectEqual(FeedbackReporter.installID(defaults: suite), first, "stable across reads")
        T.expectEqual(FeedbackReporter.installIDKey, "utilix.feedbackInstallID")
        suite.set("", forKey: FeedbackReporter.installIDKey)
        let regen = FeedbackReporter.installID(defaults: suite)
        T.expectFalse(regen.isEmpty)
        T.expectNotEqual(regen, "", "blank stored value regenerates")
    }

    T.run("install ID key is Tier-3 registered + resettable") {
        T.expect(PersistenceService.userDefaultsAllowlist.contains(FeedbackReporter.installIDKey),
                 "allowlist must cover the install ID")
        T.expect(PersistenceService.resettableEphemeralKeys.contains(FeedbackReporter.installIDKey),
                 "reset must clear the install ID")
    }

    T.run("request body carries install ID + report UUID") {
        let suite = UserDefaults(suiteName: "UtilixTestFeedbackBody")!
        suite.removePersistentDomain(forName: "UtilixTestFeedbackBody")
        defer { suite.removePersistentDomain(forName: "UtilixTestFeedbackBody") }
        let body = FeedbackReporter.requestBody(kind: .bug, title: "t", details: "d",
                                                includeDiagnostics: false,
                                                installID: "install-1",
                                                reportUUID: "report-1",
                                                defaults: suite)
        T.expectEqual(body["installID"] as? String, "install-1")
        T.expectEqual(body["reportUUID"] as? String, "report-1")
        // Live path falls back to the persisted install ID + fresh UUID.
        let live = FeedbackReporter.requestBody(kind: .bug, title: "t", details: "d",
                                                includeDiagnostics: false, defaults: suite)
        T.expectFalse((live["installID"] as? String ?? "").isEmpty)
        T.expectFalse((live["reportUUID"] as? String ?? "").isEmpty)
        T.expectEqual(live["installID"] as? String,
                      FeedbackReporter.installID(defaults: suite))
    }

    T.run("report command id cannot collide with a pane id") {
        // runPaletteCommand pins unknown ids to the action path (opens
        // Settings); a collision would pin a pane instead and strand the
        // form. Fail loudly if the utility catalog ever grows this id.
        let paneIDs = Set(UtilitySection.allCases.map(\.paletteUtilityID))
        T.expectFalse(paneIDs.contains("report_bug"), "collision would strand the form")
        T.expect(PaletteCommand.allCommands(from: Utilities()).contains(where: { $0.id == "report_bug" }))
    }

    T.run("system toggles registered once, builders honest") {
        // Dark-mode script flips without reading; desktop-icons parse
        // fails closed to shown (missing key = Finder default).
        T.expect(SystemToggles.darkModeScript().contains("dark mode to not dark mode"))
        T.expect(SystemToggles.desktopIconsShown(from: "1\n"))
        T.expectFalse(SystemToggles.desktopIconsShown(from: "0\n"))
        T.expect(SystemToggles.desktopIconsShown(from: nil), "missing key = Finder default = shown")
        T.expectEqual(SystemToggles.desktopIconsWriteArgv(shown: true),
                      ["write", "com.apple.finder", "CreateDesktop", "-bool", "YES"])
        let commands = PaletteCommand.allCommands(from: Utilities())
        for id in ["toggle_dark_mode", "toggle_desktop_icons", "toggle_hidden_files", "sleep_display",
                   "toggle_focus"] {
            T.expectEqual(commands.filter { $0.id == id }.count, 1, "\(id) registered exactly once")
        }
        T.expectEqual(Set(commands.map(\.id)).count, commands.count, "command ids stay unique")

        // Audit ST1: the two Finder rows show their state from a domain read
        // (no subprocess, since a status provider runs in the palette's body).
        T.expect(SystemToggles.desktopIconsShown(rawValue: NSNumber(value: true)))
        T.expectFalse(SystemToggles.desktopIconsShown(rawValue: NSNumber(value: false)))
        T.expect(SystemToggles.desktopIconsShown(rawValue: nil),
                 "missing key = Finder default = icons shown")
        T.expect(SystemToggles.hiddenFilesShown(rawValue: NSNumber(value: true)))
        T.expectFalse(SystemToggles.hiddenFilesShown(rawValue: nil),
                      "missing key = dotfiles hidden")
    }

    T.run("focus toggle builds argv, defaults the name") {
        // No state assertion here: the Focus pill was removed because the only
        // readable key reports Control Center visibility, not Focus state
        // (audit ST3). The command and its argv are unaffected.
        T.expectEqual(SystemToggles.focusRunArgv(shortcutName: "Toggle Focus"), ["run", "Toggle Focus"])
        let suite = UserDefaults(suiteName: "UtilixTestFocus")!
        suite.removePersistentDomain(forName: "UtilixTestFocus")
        T.expectEqual(SystemToggles.focusShortcutName(defaults: suite), "Toggle Focus")
        suite.set("My Focus", forKey: SystemToggles.focusShortcutKey)
        T.expectEqual(SystemToggles.focusShortcutName(defaults: suite), "My Focus")
        suite.set("   ", forKey: SystemToggles.focusShortcutKey)
        T.expectEqual(SystemToggles.focusShortcutName(defaults: suite), "Toggle Focus")
        T.expect(PersistenceService.userDefaultsAllowlist.contains(SystemToggles.focusShortcutKey))
        suite.removePersistentDomain(forName: "UtilixTestFocus")
    }

    T.run("palette popover is bug-only, ideas link out to GitHub") {
        // Locked UX contract: the fast in-app path files bugs with no
        // kind picker to tap past; ideas open on GitHub (About link).
        T.expectEqual(FeedbackPopoverView.offeredKinds, [.bug])
        T.expectEqual(FeedbackKind.allCases, [.bug, .feature])
        T.expect(FeedbackReporter.ideasURLString.hasPrefix("https://github.com/bunnysayzz/utilix/"))
    }

    T.run("About's machine line is composed once and read by both consumers") {
        // The pane's "This Mac" row and the bug report's diagnostics block
        // both come from machineSummary, so they can never describe the
        // machine differently. Unreadable values are omitted, never printed
        // as "unknown".
        T.expectEqual(FeedbackReporter.machineSummary(macOSVersion: "15.1", architecture: "arm64"),
                      "macOS 15.1 · arm64")
        T.expectEqual(FeedbackReporter.machineSummary(macOSVersion: "15.1", architecture: "arm64",
                                                      model: "MacBookAir15,2", memoryGB: 16),
                      "macOS 15.1 · arm64 · MacBookAir15,2 · 16GB")
        T.expectEqual(FeedbackReporter.machineSummary(macOSVersion: "15.1", architecture: "arm64",
                                                      model: "", memoryGB: 0),
                      "macOS 15.1 · arm64")
        T.expectFalse(FeedbackReporter.machineSummary(macOSVersion: "15.1", architecture: "arm64",
                                                      model: nil, memoryGB: nil).contains("unknown"))
        // The live read is the same rule over the running process.
        let live = FeedbackReporter.liveMachineSummary()
        T.expect(live.hasPrefix("macOS "), "live line must name the OS: \(live)")
        T.expect(live.contains(FeedbackReporter.currentArchitecture()))
    }

    T.run("About's outbound links point at the public repo and Sparkle") {
        // The About card links the PUBLIC update home (releases + issues) and
        // the update framework. Pinning them against the repo the app already
        // uses for ideas keeps a refactor from pointing users at the wrong
        // repo (the private source repo must never be linked from the UI).
        T.expect(AboutTab.repositoryURL.hasPrefix("https://github.com/bunnysayzz/utilix"))
        T.expect(FeedbackReporter.ideasURLString.hasPrefix(AboutTab.repositoryURL))
        T.expect(AboutTab.sparkleURL.hasPrefix("https://"), "Sparkle must be an https link")
        T.expectFalse(AboutTab.repositoryURL.contains("utilix-v2"),
                      "the private source repo must never be linked")
    }

    T.run("feedback router name is pinned, command stays in-window") {        // Renaming the notification silently disconnects the command from
        // the popover (same rule as every other RouterAction raw value).
        T.expectEqual(RouterAction.openFeedbackPopover.name.rawValue, "UtilixOpenFeedbackPopover")
        // The popover lives IN the palette window: dismissing on fire
        // would kill it the same tick it opens.
        guard let cmd = PaletteCommand.allCommands(from: Utilities()).first(where: { $0.id == "report_bug" }) else {
            T.fail("report_bug command missing")
            return
        }
        T.expectFalse(cmd.dismissAfterAction, "popover command must not dismiss the palette")
    }

    T.run("log scrub masks home dir and UUIDs, leaves facts") {
        let home = NSHomeDirectory()
        let raw = "\(home)/Library/Logs/Utilix/app.log opened, report 550E8400-E29B-41D4-A716-446655440000 sent, update check finished found 1.0.27"
        let scrubbed = AppLogScrub.scrub(raw)
        T.expectFalse(scrubbed.contains(home), "home dir must not survive")
        T.expect(scrubbed.contains("~/Library/Logs/Utilix/app.log"), "path shape stays for triage")
        T.expect(scrubbed.contains("<id>"), "UUID collapses to a placeholder")
        T.expectFalse(scrubbed.contains("550E8400"), "no UUID remnant")
        T.expect(scrubbed.contains("update check finished found 1.0.27"), "facts survive")
        // Scrubbing only shrinks: safe to scrub after truncation.
        T.expect(scrubbed.count <= raw.count)
    }

    T.run("log tail is empty without a log file") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            AppLog.directoryOverride = nil
            try? FileManager.default.removeItem(at: dir)
        }
        AppLog.directoryOverride = dir
        T.expectEqual(AppLog.tailForReport(maxChars: 1000), "")
    }

    T.run("log tail keeps the end on line boundaries within budget") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            AppLog.directoryOverride = nil
            try? FileManager.default.removeItem(at: dir)
        }
        let lines = (0..<200).map { "2026-09-18T00:00:00Z line \($0) padding-padding-padding" }
        try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent(AppLog.fileName),
                                                atomically: true, encoding: .utf8)
        AppLog.directoryOverride = dir
        let tail = AppLog.tailForReport(maxChars: 300)
        T.expect(tail.count <= 300, "tail respects the budget, got \(tail.count)")
        T.expect(tail.contains("line 199"), "tail keeps the newest line")
        T.expectFalse(tail.contains("line 0\n") || tail.hasPrefix("line 0"), "tail drops the oldest lines")
    }

    T.run("report diagnostics carry the scrubbed tail inside the 2000 cap") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            AppLog.directoryOverride = nil
            try? FileManager.default.removeItem(at: dir)
        }
        let home = NSHomeDirectory()
        let fat = String(repeating: "update check finished found 1.0.27 from \(home) id 550E8400-E29B-41D4-A716-446655440000 padding\n", count: 60)
        try? fat.write(to: dir.appendingPathComponent(AppLog.fileName), atomically: true, encoding: .utf8)
        AppLog.directoryOverride = dir
        let body = FeedbackReporter.requestBody(kind: .bug, title: "t", details: "d",
                                                includeDiagnostics: true)
        let diag = body["diagnostics"] as? String ?? ""
        T.expect(diag.hasPrefix("Utilix "), "facts still open the block")
        T.expect(diag.contains("Recent log:"), "tail rides along when a log exists")
        T.expect(diag.count <= FeedbackReporter.maxDiagnosticsChars, "whole block fits the worker cap")
        T.expectFalse(diag.contains(home), "no home dir in the payload")
        T.expectFalse(diag.contains("550E8400"), "no UUID in the payload")
    }
}
#endif
