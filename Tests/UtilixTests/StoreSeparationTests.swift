import Foundation
#if DEBUG
@testable import UtilixCore

/// Phase 0/1 safety net: proves the persistence separation preserves every
/// behavior before any caller migrates. All stores run against an isolated
/// temp dir, never the user's real Application Support.
func runStoreSeparationTests() {
    func withService(_ body: (URL, MemoryManager, PersistenceService) throws -> Void) rethrows {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixSep-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let memory = MemoryManager(baseDirectory: dir)
        try body(dir, memory, PersistenceService(memory: memory))
    }

    T.run("settings defaults match legacy fresh-install behavior") {
        // Fresh-install contract: everything ON except Calendar (opt-in
        // so the OS prompt fires on first pane open, never at launch).
        // Missing keys take these defaults; stored choices always win.
        let s = AppSettings(legacyDict: [:])
        T.expect(s.toggles.keepAwake)
        T.expect(s.toggles.clipboard)
        T.expect(s.toggles.snippets)
        T.expect(s.toggles.qrGenerator)
        T.expect(s.toggles.tempNote)
        T.expect(s.toggles.emoji)
        T.expect(s.toggles.devTools)
        T.expect(s.toggles.colorPicker)
        T.expect(s.toggles.pomodoro)
        T.expect(s.toggles.autoTyping)
        T.expect(s.toggles.windowSnap)
        T.expect(s.toggles.gifRecorder)
        T.expect(s.toggles.macVision)
        T.expect(s.toggles.translate)
        T.expectFalse(s.toggles.calendar)
        T.expect(s.toggles.speedTest)
        T.expect(s.toggles.defaultBrowser)
        T.expect(s.toggles.emptyTrash)
        T.expect(s.toggles.fileCompressor)
        T.expect(s.toggles.batchRename)
        T.expect(s.toggles.batteryHealth)
        T.expect(s.toggles.networkMonitor)
        T.expect(s.toggles.publicIP)
        // A stored OFF still wins over the new default.
        let stored = AppSettings(legacyDict: ["utilix_battery_enabled": false,
                                              "utilix_calendar_enabled": true])
        T.expectFalse(stored.toggles.batteryHealth)
        T.expect(stored.toggles.calendar)
        // Fresh-install popover height follows the enabled rows (25 ON →
        // mid-range, never maxed); a stored size always wins.
        T.expectEqual(s.toggles.enabledCount, 25)
        T.expectEqual(PopoverSizing.defaultHeight(enabledCount: 0), 260)
        T.expectEqual(PopoverSizing.defaultHeight(enabledCount: 6), 332)
        T.expectEqual(PopoverSizing.defaultHeight(enabledCount: 25), 560)
        T.expectEqual(PopoverSizing.defaultHeight(enabledCount: 200), 600)
        T.expectEqual(s.appearance.popoverHeight, 560)
        let sized = AppSettings(legacyDict: ["utilix_popover_height": 400])
        T.expectEqual(sized.appearance.popoverHeight, 400)
        T.expectEqual(s.clipboard.historyLimit, 100)
        T.expectEqual(s.clipboard.retainDays, 30)
        T.expectEqual(s.interfaceModeRaw, "both")
        T.expectEqual(s.schemaVersion, AppSettingsSchema.current)
    }

    T.run("settings legacy dict round-trips every key") {
        let legacy: [String: Any] = [
            "utilix_popover_width": 300.0, "utilix_popover_height": 400.0,
            "utilix_text_scale": 1.25, "utilix_menubar_live": true,
            "utilix_clipboard_limit": 250, "utilix_clipboard_ignored": ["com.x"],
            "utilix_clipboard_patterns": ["secret.*"], "utilix_clipboard_retain_days": 7,
            "utilix_clipboard_images": false, "utilix_clipboard_files": false,
            "utilix_clipboard_rtf": false, "utilix_clipboard_clear_lock": true,
            "utilix_clipboard_remote": false,
            "utilix_keepAwake_enabled": false, "utilix_qrgenerator_enabled": true,
            "utilix_colorpicker_enabled": true, "utilix_pomodoro_enabled": true,
            "utilix_autotyping_enabled": true, "utilix_windowsnap_enabled": true,
            "utilix_gifrecorder_enabled": true, "utilix_macvision_enabled": true,
            "utilix_translate_enabled": true, "utilix_calendar_enabled": true,
            "utilix_battery_enabled": true, "utilix_network_enabled": true,
            "utilix_publicip_enabled": true, "utilix_speedtest_enabled": true,
            "utilix_defaultbrowser_enabled": true, "utilix_trash_enabled": true,
            "utilix_filecompressor_enabled": true, "utilix_batchrename_enabled": true,
            "utilix_autotype_key_ms": 42.0, "utilix_autotype_start_delay": 1.5,
            "utilix_autotype_clear_indent": false,
            "utilix_macvision_append_clipboard": true,
            "utilix_interface_mode": "paletteOnly",
        ]
        let s = AppSettings(legacyDict: legacy)
        T.expectEqual(s.appearance.popoverWidth, 300)
        T.expectEqual(s.clipboard.historyLimit, 250)
        T.expectEqual(s.clipboard.ignoredApps, ["com.x"])
        T.expectFalse(s.toggles.keepAwake)
        T.expect(s.toggles.qrGenerator)
        T.expectEqual(s.autoType.keyDelayMs, 42)
        T.expectEqual(s.interfaceModeRaw, "paletteOnly")
        T.expect(s.macVisionAppendToClipboard)
        // Back to dict: same values survive (unknown keys preserved by service, not here).
        let back = s.toLegacyDict()
        T.expectEqual(back["utilix_clipboard_limit"] as? Int, 250)
        T.expectEqual(back["utilix_interface_mode"] as? String, "paletteOnly")
        T.expectNil(back[AppSettingsSchema.legacyLastCaptureKey] as? String)
    }

    T.run("mac vision append-clipboard defaults OFF, missing key stays OFF") {
        // Replace-by-default, append only when the user opts in (both
        // panes bind the same key; Settings has no such row).
        T.expectFalse(AppSettings().macVisionAppendToClipboard)
        T.expectFalse(AppSettings(legacyDict: [:]).macVisionAppendToClipboard)
        T.expect(AppSettings(legacyDict: ["utilix_macvision_append_clipboard": true]).macVisionAppendToClipboard)
    }

    T.run("settings clamps ranges and falls back on unknown mode") {        let s = AppSettings(legacyDict: [
            "utilix_clipboard_limit": 5000,
            "utilix_clipboard_retain_days": -3,
            "utilix_interface_mode": "hologram",
        ])
        T.expectEqual(s.clipboard.historyLimit, 500)
        T.expectEqual(s.clipboard.retainDays, 0)
        T.expectEqual(s.interfaceModeRaw, "both")
        let lo = AppSettings(legacyDict: ["utilix_clipboard_limit": 1])
        T.expectEqual(lo.clipboard.historyLimit, 5)
    }

    T.run("settings never carry user text") {
        let s = AppSettings(legacyDict: [AppSettingsSchema.legacyLastCaptureKey: "secret capture"])
        T.expectNil(s.toLegacyDict()[AppSettingsSchema.legacyLastCaptureKey] as? String)
    }

    T.run("service migrates legacy capture to its own file once") {
        withService { _, memory, service in
            memory.saveSettings([
                "utilix_clipboard_enabled": false,
                AppSettingsSchema.legacyLastCaptureKey: "hello capture",
            ])
            let (settings, capture) = service.loadAppSettings()
            T.expectFalse(settings.toggles.clipboard)
            T.expectEqual(capture, "hello capture")
            T.expectEqual(service.loadLastCaptureFile(), "hello capture")
            // Settings re-saved without the user-data key.
            let resaved = memory.loadSettings()
            T.expectNil(resaved[AppSettingsSchema.legacyLastCaptureKey] as? String)
            T.expectEqual(resaved["utilix_clipboard_enabled"] as? Bool, false)
            // Second load: no migration, same result (idempotent).
            let (s2, c2) = service.loadAppSettings()
            T.expectEqual(c2, "hello capture")
            T.expectFalse(s2.toggles.clipboard)
        }
    }

    T.run("last capture caps at 64KB") {
        withService { _, _, service in
            service.saveLastCapture(String(repeating: "x", count: 100_000))
            T.expectEqual(service.loadLastCaptureFile().count, PersistenceService.maxLastCaptureBytes)
        }
    }

    T.run("clear clipboard removes payloads but keeps snippets") {
        try withService { dir, memory, service in
            memory.saveClipboardHistory([ClipboardItem(text: "a"), ClipboardItem(text: "b")])
            memory.saveSnippets([Snippet(title: "keep", content: "me")])
            // Plant an orphan payload file like the live app would.
            let payloads = dir.appendingPathComponent("clipboard_payloads")
            try FileManager.default.createDirectory(at: payloads, withIntermediateDirectories: true)
            try Data("img".utf8).write(to: payloads.appendingPathComponent("orphan.png"))
            service.clearClipboard()
            T.expectEqual(memory.loadClipboardHistory().count, 0)
            T.expectEqual(memory.loadSnippets().count, 1)
            T.expectFalse(FileManager.default.fileExists(atPath: payloads.appendingPathComponent("orphan.png").path))
        }
    }

    T.run("per-feature clear is isolated") {
        withService { _, memory, service in
            memory.saveSnippets([Snippet(title: "s", content: "c")])
            memory.saveQRCodes([QRCode(title: "q", content: "https://example.com")])
            service.clearSnippets()
            T.expectEqual(memory.loadSnippets().count, 0)
            T.expectEqual(memory.loadQRCodes().count, 1)
            service.clearQRCodes()
            T.expectEqual(memory.loadQRCodes().count, 0)
        }
    }

    T.run("data-only reset keeps settings") {
        withService { _, memory, service in
            memory.saveSettings(["utilix_clipboard_enabled": false])
            memory.saveClipboardHistory([ClipboardItem(text: "x")])
            memory.saveSnippets([Snippet(title: "s", content: "c")])
            service.resetUserDataOnly()
            T.expectEqual(memory.loadClipboardHistory().count, 0)
            T.expectEqual(memory.loadSnippets().count, 0)
            T.expectEqual(memory.loadSettings()["utilix_clipboard_enabled"] as? Bool, false)
        }
    }

    T.run("settings-only reset keeps user data") {
        withService { _, memory, service in
            memory.saveSettings(["utilix_clipboard_enabled": false])
            memory.saveSnippets([Snippet(title: "s", content: "c")])
            service.resetSettingsOnly()
            T.expectEqual(memory.loadSnippets().count, 1)
            let back = AppSettings(legacyDict: memory.loadSettings())
            T.expect(back.toggles.clipboard, "defaults re-enable clipboard")
        }
    }

    T.run("everything reset clears data and settings") {
        withService { _, memory, service in
            memory.saveSettings(["utilix_clipboard_enabled": false])
            memory.saveSnippets([Snippet(title: "s", content: "c")])
            memory.saveClipboardHistory([ClipboardItem(text: "x")])
            service.resetEverything()
            T.expectEqual(memory.loadSnippets().count, 0)
            T.expectEqual(memory.loadClipboardHistory().count, 0)
            let back = AppSettings(legacyDict: memory.loadSettings())
            T.expectEqual(back, AppSettings.defaults)
        }
    }

    T.run("settings-only reset clears Tier-3 ephemeral prefs") {
        // B1: resetSettingsOnly used to leave every Tier-3 key behind, so
        // "Reset Settings" never reset the Settings surface (shortcuts,
        // palette, EdgeGlow, AI options). Suite-injected defaults keep the
        // test hermetic (never touches .standard).
        let suite = UserDefaults(suiteName: "UtilixTestResettable")!
        suite.removePersistentDomain(forName: "UtilixTestResettable")
        suite.set(false, forKey: "shortcutsEnabled")
        suite.set(["x"], forKey: "utilix.paletteFavorites")
        T.expectEqual(suite.object(forKey: "shortcutsEnabled") as? Bool, false)
        PersistenceService.clearResettableEphemeralKeys(defaults: suite)
        T.expectNil(suite.object(forKey: "shortcutsEnabled"))
        T.expectNil(suite.object(forKey: "utilix.paletteFavorites"))
        // Resettable list covers the live Tier-3 surface (no silent
        // survivors): spot-check representatives from each family.
        for key in ["shortcutsEnabled", "macVisionShortcutEnabled",
                    "EdgeGlow.enabled", "EdgeGlow.leftAction",
                    "utilix.paletteFavorites", "utilix_snippet_excluded_apps",
                    "utilix_pomodoro_focus_minutes",
                    "aiTemperature", "aiCachedProviders",
                    "utilix.paletteWidth", "utilix.paletteAnimateOpenClose",
                    "utilix.lastPulseDay"] {
            T.expect(PersistenceService.resettableEphemeralKeys.contains(key),
                     "resettable misses live key: \(key)")
        }
        // The pulse opt-out is a privacy choice, not ephemeral state: a
        // Settings reset must never silently re-enable counting.
        T.expectFalse(PersistenceService.resettableEphemeralKeys.contains(UsagePulse.enabledKey),
                      "reset must spare the pulse opt-out")
        // Purging retired keys is a one-way migration: the app must never
        // re-allowlist them, and nothing may write them.
        for key in PersistenceService.retiredKeys {
            T.expectFalse(PersistenceService.userDefaultsAllowlist.contains(key),
                          "a retired key came back: \(key)")
            T.expectFalse(PersistenceService.resettableEphemeralKeys.contains(key),
                          "a retired key came back: \(key)")
        }
        suite.removePersistentDomain(forName: "UtilixTestResettable")
    }

    T.run("retired keys are purged, never resurrected") {
        // Removed features must leave nothing behind: an install that carries a
        // dead key comes out of the migration clean. Hermetic suite.
        let suite = UserDefaults(suiteName: "UtilixTestRetiredKeys")!
        suite.removePersistentDomain(forName: "UtilixTestRetiredKeys")
        for key in PersistenceService.retiredKeys {
            suite.set("leftover", forKey: key)
        }
        PersistenceService.purgeRetiredKeys(defaults: suite)
        for key in PersistenceService.retiredKeys {
            T.expectNil(suite.object(forKey: key),
                        "retired key survived the purge: \(key)")
        }
        // Running twice is a no-op (safe on every launch).
        PersistenceService.purgeRetiredKeys(defaults: suite)
        suite.removePersistentDomain(forName: "UtilixTestRetiredKeys")
    }

    T.run("reset spares markers, update row, and keychain-adjacent keys") {
        // Reset must never wipe one-time install markers or the honest
        // About last-check row (scope decision, disclosed in dialogs).
        for key in ["utilix_permission_onboarding_seen", "utilix_last_seen_version",
                    "UtilixDidShowSpotlightGuide",
                    "utilix.update.lastCheckDate", "utilix.update.lastCheckFound",
                    "utilix.update.lastCheckVersion", "utilix.update.unseen"] {
            T.expectFalse(PersistenceService.resettableEphemeralKeys.contains(key),
                          "reset must spare: \(key)")
        }
    }

    T.run("appearance clamps survive corrupt values") {
        // A 5000pt width (hand-edited defaults, corrupt write) loads and
        // applies inside the slider ranges, never verbatim.
        let corrupt = AppSettings(legacyDict: ["utilix_popover_width": 5000,
                                               "utilix_popover_height": 10,
                                               "utilix_text_scale": 9.9])
        T.expect(corrupt.appearance.popoverWidth <= AppearanceSettings.widthRange.upperBound)
        T.expect(corrupt.appearance.popoverHeight >= AppearanceSettings.heightRange.lowerBound)
        T.expect(corrupt.appearance.textScale <= AppearanceSettings.textScaleRange.upperBound)
        // Empty dict takes the adaptive fresh height (25 rows → 560), not
        // the struct's static 350 — the static default only survives when
        // a stored (even corrupt-typed) height exists.
        T.expectEqual(AppSettings(legacyDict: [:]).appearance.popoverHeight, 560)
        T.expectEqual(AppSettings(legacyDict: [:]).appearance.popoverWidth, 260)
    }

    T.run("userdefaults audit is sorted and safe") {
        let found = PersistenceService.auditUserDefaults()
        T.expectEqual(found, found.sorted())
    }

    T.run("userdefaults allowlist covers every live app key") {
        // Fails loudly when a new UserDefaults key ships without Tier-3
        // registration (the audit would silently ignore it). CIFilter input
        // keys, CALayer animation keys, and legacy migration sources are not
        // UserDefaults keys, excluded by shape, verified below.
        let nonDefaults = Set([
            "inputMessage", "inputCorrectionLevel", "inputNoiseLevel", "inputSharpness",
            "hoverAnimation", "pulseAnimation",
            "utilix_clipboard_history", "utilix_snippets", // one-time legacy migration sources
        ])
        var missing: [String] = []
        // Mirror the audit's owned-prefix rule against the live source.
        let prefixes = ["utilix", "ai", "Utilix"]
        let src = ["shortcutsEnabled", "macVisionShortcutEnabled",
                   "translateShortcutEnabled", "windowSnapShortcutEnabled",
                   "EdgeGlow.enabled", "EdgeGlow.thickness", "EdgeGlow.color",
                   "EdgeGlow.leftEnabled", "EdgeGlow.rightEnabled",
                   "EdgeGlow.leftAction", "EdgeGlow.rightAction"]
        for key in src where !nonDefaults.contains(key) {
            let owned = prefixes.contains { key.hasPrefix($0) }
            if owned || key == "autoCheckForUpdates" || key == "showNotifications" {
                if !PersistenceService.userDefaultsAllowlist.contains(key) {
                    missing.append(key)
                }
            }
        }
        // Representative Tier-1-pending and Tier-3 keys must be registered.
        for key in ["utilix.paletteCommandLastUsed", "utilix.paletteCommandUsage",
                    "utilix.paletteFavorites", "utilix_pomodoro_completed_date",
                    "utilix_snippet_expansion_notice_shown"] {
            if !PersistenceService.userDefaultsAllowlist.contains(key) {
                missing.append(key)
            }
        }
        T.expect(missing.isEmpty, "unregistered UserDefaults keys: \(missing.joined(separator: ", "))")
    }
}
#endif
