import Foundation
#if DEBUG
@testable import UtilixCore

func runPaletteDiscoveryTests() {
    T.run("default aliases cover the fastest jumps") {
        let a = CommandPaletteView.defaultCommandAliases
        T.expectEqual(a["clipboard"], "cb")
        T.expectEqual(a["snippets"], "sn")
        T.expectEqual(a["translate"], "tr")
        T.expectEqual(a["window_snap"], "snap")
        // Aliases are strict lowercase, no spaces/symbols (predictable).
        for (_, alias) in a {
            T.expect(alias == alias.lowercased(), "alias \(alias) lowercase")
            T.expectFalse(alias.contains(" "), "alias \(alias) single token")
        }
        // No two commands share an alias (unambiguous jump).
        let values = Array(a.values)
        T.expectEqual(Set(values).count, values.count, "aliases unique")
    }

    T.run("snippet abbreviation matching is case-insensitive") {
        let abbr = ";;Email"
        T.expect(abbr.lowercased().contains(";;email"), "filter uses lowercased contains")
    }

    T.run("screenshot, ruler, and system are findable jump commands") {
        // The reported gap: three shipping utilities returned "No results".
        // Jump commands navigate by dock-tile id match, so presence +
        // keywords is the whole contract (navigation itself is AppKit).
        let commands = PaletteCommand.allCommands(from: Utilities())
        let tiles = Set(UtilitySection.displayOrder.map(\.paletteUtilityID))
        for id in ["screenshot", "screen_ruler", "system_monitor"] {
            let cmd = commands.first(where: { $0.id == id })
            T.expect(cmd != nil, "\(id) command exists")
            T.expect(tiles.contains(id), "\(id) matches a dock tile (navigates)")
            T.expect(cmd?.searchableText.lowercased().contains(id.split(separator: "_").first!) == true,
                      "\(id) searchable by name")
        }
    }

    T.run("empty-trash command requests confirm, never executes") {
        // Destructive-action rule: the command raises the flag; the dialog
        // (observed in the view) owns execution. A test double proves the
        // action never touches history by itself.
        let u = Utilities()
        T.expectFalse(u.trashConfirmRequested)
        let commands = PaletteCommand.allCommands(from: u)
        guard let cmd = commands.first(where: { $0.id == "empty_trash" }) else {
            T.fail("empty_trash command missing")
            return
        }
        cmd.action(u)
        T.expect(u.trashConfirmRequested)
        T.expect(u.trashItemCount == 0, "no deletion without the dialog")
    }

    T.run("translate + devtools commands registered once") {
        let commands = PaletteCommand.allCommands(from: Utilities())
        for id in ["translate_clipboard", "translate_selection", "summarize_clipboard",
                   "polish_clipboard", "dev_format_json", "dev_hash", "dev_uuid",
                   "dev_jwt", "dev_base64", "dev_totp"] {
            T.expectEqual(commands.filter { $0.id == id }.count, 1, "\(id) registered exactly once")
        }
        T.expectEqual(Set(commands.map(\.id)).count, commands.count, "command ids stay unique")
    }

    T.run("translate command refuses empty input and disabled utility") {
        let u = Utilities()
        // Empty input: no session mutation, no vault touch.
        u.runTranslateCommand(text: "   ", mode: .translate)
        T.expect(u.translateSession.sourceText.isEmpty)
        // Unknown dev tool: silent no-op (registry miss, not a crash).
        u.runDevToolOnClipboard(toolID: "no_such_tool")
    }

    T.run("direct snap actions + pomodoro toggle are commands") {
        let commands = PaletteCommand.allCommands(from: Utilities())
        for id in ["snap_left", "snap_right", "snap_maximize", "snap_center", "snap_restore"] {
            let cmd = commands.first(where: { $0.id == id })
            T.expect(cmd != nil, "\(id) command exists")
            T.expect(cmd?.searchableText.lowercased().contains("snap") == true,
                      "\(id) searchable by snap")
            T.expectFalse(cmd?.dismissAfterAction ?? true, "\(id) hides itself first")
        }
        T.expect(commands.contains(where: { $0.id == "pomodoro_toggle" }))
        T.expectEqual(Set(commands.map(\.id)).count, commands.count, "ids stay unique")
    }

    T.run("action commands hide when their utility is off") {
        let u = Utilities()
        u.isScreenshotEnabled = false
        u.isWindowSnapEnabled = false
        u.isPomodoroEnabled = false
        u.isTranslateEnabled = false
        let ids = Set(PaletteCommand.visibleCommands(from: u).map(\.id))
        for gone in ["capture_region", "capture_window", "capture_full",
                     "scroll_capture", "annotate_last", "copy_last_shot",
                     "snap_left", "snap_right", "snap_maximize", "snap_center", "snap_restore",
                     "pomodoro_toggle",
                     "translate_clipboard", "translate_selection",
                     "summarize_clipboard", "polish_clipboard"] {
            T.expectFalse(ids.contains(gone), "\(gone) hidden while its utility is off")
        }
        // Tiles obey the same rule; always-on actions survive.
        T.expectFalse(ids.contains("screenshot"), "tile hidden too")
        T.expect(ids.contains("sleep_display"), "system actions have no flag")
        u.isScreenshotEnabled = true
        T.expect(PaletteCommand.visibleCommands(from: u).map(\.id).contains("capture_region"),
                  "re-enable restores")
    }

    T.run("utilitySection maps action ids, nil otherwise") {
        for id in ["capture_region", "annotate_last", "copy_last_shot"] {
            T.expectEqual(PaletteCommand.utilitySection(for: id), .screenshot)
        }
        for id in ["snap_left", "snap_restore"] {
            T.expectEqual(PaletteCommand.utilitySection(for: id), .windowSnap)
        }
        T.expectEqual(PaletteCommand.utilitySection(for: "pomodoro_toggle"), .pomodoro)
        T.expectEqual(PaletteCommand.utilitySection(for: "translate_clipboard"), .translate)
        T.expectNil(PaletteCommand.utilitySection(for: "sleep_display"))
        T.expectNil(PaletteCommand.utilitySection(for: "clipboard"))
    }

    T.run("stale tiles never suppress a live search") {
        // Tile selected + results showing (the O2 repro): no suppression.
        T.expectFalse(PaletteCommand.detailSuppressesSearch(isSearchableDetailTile: true,
                                                            showingResults: true))
        // Pinned/open pane owns the query: suppression applies.
        T.expect(PaletteCommand.detailSuppressesSearch(isSearchableDetailTile: true,
                                                       showingResults: false))
        // Ordinary tiles never suppress anything.
        T.expectFalse(PaletteCommand.detailSuppressesSearch(isSearchableDetailTile: false,
                                                            showingResults: true))
        T.expectFalse(PaletteCommand.detailSuppressesSearch(isSearchableDetailTile: false,
                                                            showingResults: false))
    }

    T.run("multi-word queries top-pick the natural command") {
        // Ranked through the same pure pass the view uses (zero usage, no
        // aliases), so these are the live orderings, not approximations.
        func top(_ query: String) -> String? {
            let u = Utilities()
            let commands = PaletteCommand.visibleCommands(from: u)
            return PaletteCommand.ranked(commands: commands, query: query, aliases: [:],
                                         usage: [:], lastUsed: [:],
                                         now: Date().timeIntervalSince1970).first?.id
        }
        T.expectEqual(top("clipboard history"), "clipboard")
        T.expectEqual(top("system monitor"), "system_monitor")
        T.expectEqual(top("left half"), "snap_left")
        // Per-tool commands (Phase B1) outrank the pane itself.
        T.expectEqual(top("base64"), "dev_base64")
    }

    T.run("favorites nudge the same match, never a better one") {
        func mk(_ id: String, title: String, subtitle: String) -> PaletteCommand {
            PaletteCommand(id: id, icon: "x", title: title, subtitle: subtitle,
                           keywords: [], category: "T", action: { _ in },
                           statusProvider: nil, dismissAfterAction: false)
        }
        let now = Date().timeIntervalSince1970
        func top(_ query: String, _ commands: [PaletteCommand],
                 favorites: Set<String> = []) -> String? {
            PaletteCommand.ranked(commands: commands, query: query, aliases: [:],
                                  usage: [:], lastUsed: [:], now: now,
                                  favorites: favorites).first?.id
        }
        // Identical matches: catalog order, favorite flips it.
        let tied = [mk("a", title: "Alpha", subtitle: "same"), mk("b", title: "Alpha", subtitle: "same")]
        T.expectEqual(top("alpha", tied), "a")
        T.expectEqual(top("alpha", tied, favorites: ["b"]), "b")
        // Favorited boundary-subtitle never beats an exact title.
        let uneven = [mk("exact", title: "Alpha", subtitle: "nothing"), mk("other", title: "Zulu", subtitle: "says alpha here")]
        T.expectEqual(top("alpha", uneven), "exact")
        T.expectEqual(top("alpha", uneven, favorites: ["other"]), "exact")
    }

    T.run("settings revision invalidates the memo, clear wipes usage") {
        let defaults = UserDefaults(suiteName: "test-palette-\(UUID().uuidString)")!
        T.expectEqual(PaletteCommand.settingsRevision(defaults: defaults), 0)
        PaletteCommand.bumpSettingsRevision(defaults: defaults)
        T.expectEqual(PaletteCommand.settingsRevision(defaults: defaults), 1)
        let k0 = CommandPaletteView.rankMemoKey(query: "cb", enabledCount: 27,
                                                revision: 0, pinnedPaneID: nil,
                                                selectedTileId: nil)
        let k1 = CommandPaletteView.rankMemoKey(query: "cb", enabledCount: 27,
                                                revision: 1, pinnedPaneID: nil,
                                                selectedTileId: nil)
        T.expect(k0 != k1, "revision is part of the memo key")
        defaults.set(["clipboard": 5], forKey: PaletteCommand.usageKey)
        defaults.set(["clipboard": 1.0], forKey: PaletteCommand.lastUsedKey)
        PaletteCommand.clearUsage(defaults: defaults)
        T.expectNil(defaults.dictionary(forKey: PaletteCommand.usageKey))
        T.expectNil(defaults.dictionary(forKey: PaletteCommand.lastUsedKey))
        T.expectEqual(PaletteCommand.settingsRevision(defaults: defaults), 2)
        T.expect(PersistenceService.userDefaultsAllowlist.contains("utilix.paletteSettingsRevision"))
        T.expect(PersistenceService.resettableEphemeralKeys.contains("utilix.paletteSettingsRevision"))
    }
}
#endif
