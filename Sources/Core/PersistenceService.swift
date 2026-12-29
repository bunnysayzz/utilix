import Foundation

// MARK: - PersistenceService (persistence separation + SQLite era)
//
// Thin typed façade over MemoryManager (which now routes to per-domain
// SQLite stores; the JSON mechanics below are dead on live backends but
// kept for export-import of legacy files). Enforces the 3-tier taxonomy so
// settings and user data can never overlap again:
//
//   Tier 0 Secrets   → encrypted DB vault (APIKeyManager + SecretsVault,
//                        secrets.sqlite rows + secrets/ DEK sidecar, NOT here).
//   Tier 1 Settings  → ONE typed AppSettings (SQLite settings table).
//   Tier 2 User data → per-feature SQLite stores + payload dirs
//                      (clipboard_payloads/, chat_images/). Never shared.
//   Tier 3 Ephemeral → in-memory, or a REGISTERED UserDefaults allowlist.
//
// De-overlap: `utilix_macvision_last` (up to 64KB of user text) lives in
// the notes table, never in settings. Clearing one feature deletes only
// its own store (+ payloads for clipboard). SQLite era: temp_note and
// last_capture live in notes.sqlite (file paths below are legacy fallbacks
// used only when the backend is unavailable).
//
// (Architecture: modular monolith, App → Features → Core; researched
// SaneBar/Cotabby/NativeFirst star-graph before choosing a façade over an
// SPM split, compiler walls come later, only where they pay.)

final class PersistenceService {
    /// Max bytes kept for the MacVision last-capture handoff file.
    static let maxLastCaptureBytes = 65_536
    static let lastCaptureFileName = "macvision_last.txt"
    static let tempNoteFileName = "temp_note.txt"
    static let clipboardPayloadsDir = "clipboard_payloads"

    /// Tier 3: the ONLY UserDefaults keys the app may keep outside
    /// AppSettings. Everything else migrates into Tier 1 once, then the old
    /// key is deleted. Unknown `utilix_*`/`ai*` keys are drift, see
    /// `auditUserDefaults()` (report-only, never deletes).
    static let userDefaultsAllowlist: Set<String> = [
        // Window chrome (position, not preference)
        PalettePrefs.widthKey, PalettePrefs.animateKey,
        // One-time / install markers
        "UtilixDidShowSpotlightGuide", "UtilixSpotlightGuideVersion",
        "UtilixTestBuild",
        // Legacy: the launch permission wizard is deleted (no custom
        // permission windows; silent checks + inline status + deep links).
        // The key is kept allowlisted so existing installs never trip the
        // drift audit, but nothing writes it anymore.
        "utilix_permission_onboarding_seen",
        // AX sticky bit (fresh-need vs stale-grant); written only when
        // trust is observed live, never speculatively.
        "utilix_ax_granted_before",
        "utilix_last_seen_version",
        // Pending Tier 1 (fold into AppSettings with migration; allowed but flagged)
        "autoCheckForUpdates", "autoInstallUpdates", "showNotifications",
        // Update engine last-check row (honest About after relaunch) + seen flag
        // + background-attempt record (silent-path observability, same rule)
        "utilix.update.lastCheckDate", "utilix.update.lastCheckFound",
        "utilix.update.lastCheckVersion", "utilix.update.lastCheckInfoOnly",
        "utilix.update.lastCheckInfoURL", "utilix.update.unseen",
        "utilix.update.lastBackgroundAttemptDate", "utilix.update.lastBackgroundAttemptOutcome",
        "utilix.update.backgroundRetryCount",
        "utilix.paletteCommandAliases",
        "utilix.paletteCommandLastUsed", "utilix.paletteCommandUsage",
        "utilix.paletteFavorites", "utilix.paletteSettingsRevision",
        "utilix_calendar_show_all", "utilix_calendar_excluded_ids",
        "utilix_holiday_country",
        // Meeting nudge lead time (0 = off).
        Utilities.meetingReminderKey,
        "utilix_emoji_store_v1",
        // Chosen skin tone for the emoji picker (EmojiTone.selected).
        EmojiTone.defaultsKey,
        // QR generation settings (audit S5): they used to be hard-coded as
        // level H, 8x scale and no quiet zone.
        QRCorrectionLevel.defaultsKey, QRExportSize.defaultsKey, QRStyle.marginKey,
        "utilix_compress_quality", "utilix_compress_format",
        "utilix_compress_edge", "utilix_compress_stripexif",
        "utilix_gif_keep_mp4", "utilix_gif_max_width",
        // Last finished GIF take (GIF/MP4/trim-source paths + duration): user
        // data, one JSON record, resettable (audit G3).
        ScreenRecorder.lastTakeKey,
        // Named colour palettes (user content, resettable; audit CP2).
        "utilix.colorPalettes",
        // Pomodoro durations/counts (real keys; see Pomodoro focusKey etc.)
        "utilix_pomodoro_focus_minutes", "utilix_pomodoro_break_minutes",
        "utilix_pomodoro_completed_date", "utilix_pomodoro_completed_count",
        "utilix.focusStats",
        "utilix_snippet_expansion_enabled",
        "utilix_snippet_expansion_notice_shown", "utilix_snippet_excluded_apps",
        "utilix_color_picker_history",
        "utilix_fx_rates_cache_v1",
        // Hotkey master + per-feature switches (Tier 1 candidates)
        "shortcutsEnabled", "macVisionShortcutEnabled",
        "translateShortcutEnabled", "screenshotShortcutEnabled",
        "windowSnapShortcutEnabled",
        // Desktop Switch state (single source: EdgeGlowManager; read keys
        // only, leftEnabled/rightEnabled never existed, not listed)
        "EdgeGlow.enabled", "EdgeGlow.thickness", "EdgeGlow.color",
        "EdgeGlow.leftAction", "EdgeGlow.rightAction",
        // AI (selection lives here; secrets live in the encrypted DB vault,
        // see APIKeyManager activeProviderDefaultsKey etc.)
        "aiActiveProviderRaw", "aiModelSelectionByProvider",
        "aiValidatedProviders",
        "aiCustomOpenAIBaseURL", "aiCustomOpenAIDefaultModel",
        "aiCachedProviders", "aiCachedPreviews", "aiLegacyMigrationDone",
        "aiSecretsDBMigrated",
        "aiTemperature", "aiMaxTokens", "aiStreamResponses", "aiAutoApproveSafe",
        // Web Chat (web-mode pane, ON by default; see WebChatProviders/WebChatStore.
        // Master toggle + per-provider visibility + persisted mode/last
        // provider + rail collapse. Secrets-free (session lives in WK data).
        "aiWebChatEnabled", "aiWebChatProviders",
        "aiChatMode", "aiWebChatLastProvider", "aiWebChatSidebarCollapsed",
        "aiWebChatPreload",
        // Per-tool autonomy dial (Always/Ask/Never overrides)
        "utilix.toolAutonomy",
        // Anonymous feedback install ID (random UUID, sent with feedback
        // and with the daily usage pulse; Tier-3 anonymous counter, never
        // identity).
        "utilix.feedbackInstallID",
        // Anonymous usage pulse: opt-out flag (allowlisted but NEVER
        // reset, a Settings reset must not silently re-enable counting)
        // + last-pinged UTC day marker (resettable date, not a choice).
        "utilix.pulseEnabled", "utilix.lastPulseDay",
        // Focus toggle shortcut name (user-renamable; missing = default,
        // so fresh installs write nothing). Survives resets: a choice, not
        // ephemeral state.
        "utilix.systemToggleFocusShortcut",
        // The shortcut registry's override table + its version markers
        // (audit/13-dynamic-shortcuts.md, L). A key the user recorded is a
        // choice, so this survives Reset Settings and Erase Everything the way
        // the Focus name does; it is deliberately NOT in
        // `resettableEphemeralKeys`.
        ShortcutStore.key, ShortcutStore.defaultsVersionKey, ShortcutMigration.doneKey,
        // Per-command hotkey table (empty by default; user bindings only).
        "utilix.commandHotkeys",
        // Snap drag-to-edge + custom zones (user prefs, resettable).
        "utilix_snap_drag_enabled", "utilix.snap.customZones",
        // Temp-note version ring JSON (user content history, resettable).
        "utilix.tempNote.versions",
        // Speed history (last-30 runs JSON; record on completion only).
        "utilix.speedHistory",
        // World Clock saved zones (Olson identifiers; user pref, resettable).
        "utilix.worldClockZones",
        // Screenshot capture prefs (ordinary prefs: reset restores
        // copy/Desktop/editor-on/arrow defaults).
        "utilix.screenshot.lastRect", "utilix.screenshot.saveAction",
        "utilix.screenshot.saveFolder", "utilix.screenshot.askEachTime",
        "utilix.screenshot.saveDir", "utilix.screenshot.editorOnCapture",
        "utilix.screenshot.defaultTool",
        // Scroll capture height cap and who drives the scroll (see
        // ScreenshotSessionMachine; reset restores "you scroll")
        "utilix.screenshot.scrollMaxHeight",
        "utilix.screenshot.scrollPageForMe",
        // Multi-Snap stacking axis (where an added shot lands;
        // AnnotateEditorView.multiSnapAxisKey).
        AnnotateEditorView.multiSnapAxisKey,
        // Translate session prefs (real keys; see TranslateEngine)
        "utilix_translate_target", "utilix_translate_mode",
        "utilix.translate.history",
        // Screen Recording first-grant relaunch note (one-shot bit, see
        // PermissionsTab; cleared after the note shows).
        "utilix_screenrec_seen_denied",
    ]

    /// Keys the app used to own and no longer does. Deleted rather than left
    /// behind: an allowlisted key nothing reads is exactly the Tier-3 drift the
    /// audit reports. Pinned by test, never re-added to the allowlist, never
    /// written again.
    static let retiredKeys = [
        // Scroll capture's automatic/manual mode: the drag handle replaced both
        // (the page follows the user's drag, release keeps it). The mode switch
        // exists again under the new key `utilix.screenshot.scrollPageForMe`;
        // this one stays purged so an old choice cannot come back on its own.
        "utilix.screenshot.scrollAutoScroll",
    ]

    /// One-way cleanup of retired keys. Idempotent and safe on every launch;
    /// injectable defaults so the migration is unit-tested.
    static func purgeRetiredKeys(defaults: UserDefaults = .standard) {
        for key in retiredKeys {
            defaults.removeObject(forKey: key)
        }
    }

    private let memory: MemoryManager
    private let fm = FileManager.default

    init(memory: MemoryManager = .shared) {
        self.memory = memory
    }

    var appSupportURL: URL { memory.appSupportURL }
    var lastCaptureURL: URL { appSupportURL.appendingPathComponent(Self.lastCaptureFileName) }
    var tempNoteURL: URL { appSupportURL.appendingPathComponent(Self.tempNoteFileName) }
    var clipboardPayloadsURL: URL { appSupportURL.appendingPathComponent(Self.clipboardPayloadsDir) }

    // MARK: Tier 1, typed settings

    /// Loads typed settings + last-capture. Migrates ONE time: if settings
    /// still carry `utilix_macvision_last` and the file doesn't exist, the
    /// value moves to the file and settings re-save without the key.
    func loadAppSettings() -> (settings: AppSettings, lastCapture: String) {
        let dict = memory.loadSettings()
        let settings = AppSettings(legacyDict: dict)
        var capture = loadLastCaptureFile()
        if capture.isEmpty, let legacy = dict[AppSettingsSchema.legacyLastCaptureKey] as? String,
           !legacy.isEmpty {
            capture = String(legacy.prefix(Self.maxLastCaptureBytes))
            saveLastCapture(capture)
            var cleaned = dict
            cleaned.removeValue(forKey: AppSettingsSchema.legacyLastCaptureKey)
            // Preserve any unknown keys verbatim on this one migration save.
            var merged = settings.toLegacyDict()
            for (k, v) in cleaned where merged[k] == nil { merged[k] = v }
            memory.saveSettings(merged)
        }
        return (settings, capture)
    }

    func saveAppSettings(_ settings: AppSettings) {
        // Preserve unknown keys verbatim (forward-compat: never drop what we
        // don't understand on a plain toggle save).
        var out = settings.toLegacyDict()
        let existing = memory.loadSettings()
        for (k, v) in existing where out[k] == nil && k != AppSettingsSchema.legacyLastCaptureKey {
            out[k] = v
        }
        memory.saveSettings(out)
    }

    // MARK: Tier 2, temp note (notes table, own lifecycle)

    func loadTempNote() -> String {
        if let db = notesDB {
            defer { db.closeAll() }
            return (try? db.notes.get(NotesSQLiteStore.tempNoteKey)) ?? ""
        }
        guard let data = try? Data(contentsOf: tempNoteURL),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    func saveTempNote(_ text: String) {
        if let db = notesDB {
            defer { db.closeAll() }
            try? db.notes.set(NotesSQLiteStore.tempNoteKey, body: text)
            return
        }
        try? text.write(to: tempNoteURL, atomically: true, encoding: .utf8)
    }

    // MARK: Tier 2, last-capture user data (notes table, own lifecycle)

    /// Direct SQLite access for Tier-2 notes (temp_note + last_capture).
    /// MemoryManager has no notes API (it never owned temp_note/last_capture
    /// as stores), so the service talks to the shared backend's database.
    private var notesDB: SQLiteDatabase? {
        // Reach the backend through the shared manager's directory: the DB
        // files live under <appSupport>/db/ regardless of backend state.
        let dir = memory.appSupportURL.appendingPathComponent(SQLiteDatabase.dbDirectoryName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("notes.sqlite").path) else {
            return nil
        }
        let db = SQLiteDatabase(baseDirectory: memory.appSupportURL)
        return (try? db.notes.openNotesOnly()) != nil ? db : nil
    }

    func loadLastCaptureFile() -> String {
        if let db = notesDB {
            defer { db.closeAll() }
            if let body = try? db.notes.get(NotesSQLiteStore.lastCaptureKey) {
                return String(body.prefix(Self.maxLastCaptureBytes))
            }
            return ""
        }
        guard let data = try? Data(contentsOf: lastCaptureURL),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return String(text.prefix(Self.maxLastCaptureBytes))
    }

    func saveLastCapture(_ text: String) {
        let capped = String(text.prefix(Self.maxLastCaptureBytes))
        if let db = notesDB {
            defer { db.closeAll() }
            try? db.notes.set(NotesSQLiteStore.lastCaptureKey, body: capped)
            return
        }
        try? capped.write(to: lastCaptureURL, atomically: true, encoding: .utf8)
    }

    func clearLastCapture() {
        if let db = notesDB {
            defer { db.closeAll() }
            try? db.notes.remove(NotesSQLiteStore.lastCaptureKey)
        }
        try? fm.removeItem(at: lastCaptureURL)
    }

    // MARK: Tier 2, per-feature clear (file + backup + payloads only)

    /// Each clear deletes ONLY its own store. Payload dirs and backups go
    /// with it so a later corrupt-primary event can never resurrect data the
    /// user explicitly deleted (removeFileAndBackup pattern).
    func clearClipboard() {
        memory.clearClipboardHistory()
        sweepClipboardPayloads(referenced: [])
    }

    func clearSnippets() { memory.clearSnippets() }
    func clearQRCodes() { memory.clearQRCodes() }
    func clearCompressedFiles() { memory.clearCompressedFiles() }
    func clearRenameBatches() {
        memory.saveRenameBatches([])
        // Rename has no dedicated clear in MemoryManager; empty-save keeps
        // the backup chain consistent (recovery of [] is []).
    }
    func clearChatSessions() { memory.clearChatSessions() }
    func clearTempNote() {
        if let db = notesDB {
            defer { db.closeAll() }
            try? db.notes.remove(NotesSQLiteStore.tempNoteKey)
        }
        try? fm.removeItem(at: tempNoteURL)
    }
    func clearMacVisionCapture() { clearLastCapture() }

    /// Deletes payload files no history item references. Pass the live refs;
    /// empty set (from clearClipboard) removes everything.
    func sweepClipboardPayloads(referenced: Set<String>) {
        let dir = clipboardPayloadsURL
        guard let files = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        for name in files where !referenced.contains(name) {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    // MARK: 3-way reset (removal UX: settings-only / data-only / everything)

    /// Tier-3 ephemeral keys cleared by resetSettingsOnly/resetEverything.
    /// AI secrets are NOT here (Tier 0, full-DB vault: secrets.sqlite rows +
    /// the secrets/ DEK sidecar need their own explicit "Clear All AI Data"
    /// action in AI Settings, which deletes rows + sidecar together —
    /// deleting one without the other orphans the vault either way).
    /// One-time install markers are NOT here (must survive a reset).
    /// Update last-check row is NOT here (honest About must survive).
    static let resettableEphemeralKeys: [String] = [
        "utilix.paletteCommandAliases",
        "utilix.paletteCommandLastUsed", "utilix.paletteCommandUsage",
        "utilix.paletteFavorites", "utilix.paletteSettingsRevision",
        "utilix_calendar_show_all", "utilix_calendar_excluded_ids",
        "utilix_holiday_country",
        Utilities.meetingReminderKey,
        "utilix_emoji_store_v1",
        EmojiTone.defaultsKey,
        QRCorrectionLevel.defaultsKey, QRExportSize.defaultsKey, QRStyle.marginKey,
        "utilix_compress_quality", "utilix_compress_format",
        "utilix_compress_edge", "utilix_compress_stripexif",
        "utilix_gif_keep_mp4", "utilix_gif_max_width",
        ScreenRecorder.lastTakeKey,
        "utilix.colorPalettes",
        "utilix_pomodoro_focus", "utilix_pomodoro_break", "utilix_pomodoro_count",
        "utilix_pomodoro_completed_date", "utilix_pomodoro_completed_count",
        "utilix_pomodoro_focus_minutes", "utilix_pomodoro_break_minutes",
        "utilix.focusStats",
        "utilix_snippet_expansion_enabled", "utilix_snippet_expansion_excluded",
        "utilix_snippet_expansion_notice_shown", "utilix_snippet_excluded_apps",
        "utilix_color_picker_history",
        "utilix_fx_rates_cache_v1",
        "shortcutsEnabled", "macVisionShortcutEnabled",
        "translateShortcutEnabled", "screenshotShortcutEnabled",
        "windowSnapShortcutEnabled", "utilix.commandHotkeys",
        "utilix_snap_drag_enabled", "utilix.snap.customZones",
        "utilix.tempNote.versions",
        "EdgeGlow.enabled", "EdgeGlow.thickness", "EdgeGlow.color",
        "EdgeGlow.leftAction", "EdgeGlow.rightAction",
        "aiActiveProviderRaw", "aiModelSelectionByProvider",
        "aiValidatedProviders", "aiCachedProviders", "aiCachedPreviews",
        "aiCustomOpenAIBaseURL", "aiCustomOpenAIDefaultModel",
        "aiTemperature", "aiMaxTokens", "aiStreamResponses", "aiAutoApproveSafe",
        "aiWebChatEnabled", "aiWebChatProviders",
        "aiChatMode", "aiWebChatLastProvider", "aiWebChatSidebarCollapsed",
        "aiWebChatPreload",
        "utilix.toolAutonomy",
        "utilix_translate_target", "utilix_translate_mode",
        "utilix.translate.history",
        "utilix.paletteWidth", "utilix.paletteAnimateOpenClose",
        "utilix.feedbackInstallID",
        "utilix.lastPulseDay",
        "utilix.worldClockZones",
        "utilix.screenshot.lastRect", "utilix.screenshot.saveAction",
        "utilix.screenshot.saveFolder", "utilix.screenshot.askEachTime",
        "utilix.screenshot.saveDir", "utilix.screenshot.editorOnCapture",
        "utilix.screenshot.defaultTool",
        "utilix.screenshot.scrollMaxHeight", "utilix.screenshot.scrollPageForMe",
        AnnotateEditorView.multiSnapAxisKey,
        "utilix_screenrec_seen_denied",
    ]

    /// Removes every resettable ephemeral key. Report-only audit stays
    /// untouched; one-time markers + update row + AI secrets vault survive,
    /// and so does the shortcut table (a recorded key is a choice, see L).
    static func clearResettableEphemeralKeys(defaults: UserDefaults = .standard) {
        for key in resettableEphemeralKeys where !survivesEveryReset.contains(key) {
            defaults.removeObject(forKey: key)
        }
    }

    /// Keys that never leave, whatever the reset button says. Currently the
    /// shortcut override table: turning every setting off must not leave the
    /// user unable to summon the app (audit/13-dynamic-shortcuts.md, L/W6).
    static let survivesEveryReset: Set<String> = [
        ShortcutStore.key, ShortcutStore.defaultsVersionKey, ShortcutMigration.doneKey,
    ]

    /// Settings-only: prefs back to defaults, ALL user data untouched.
    func resetSettingsOnly() {
        saveAppSettings(.defaults)
        Self.clearResettableEphemeralKeys()
    }

    /// Data-only: every user-data store cleared, settings untouched.
    func resetUserDataOnly() {
        clearClipboard()
        clearSnippets()
        clearQRCodes()
        clearCompressedFiles()
        clearRenameBatches()
        clearChatSessions()
        clearTempNote()
        clearMacVisionCapture()
    }

    /// Everything: data + settings + backups. The AI secrets vault is NOT
    /// touched (Tier 0 needs its own explicit "Clear All AI Data" action in
    /// AI Settings, which deletes secrets.sqlite rows + the DEK sidecar).
    func resetEverything() {
        resetUserDataOnly()
        resetSettingsOnly()
    }

    // MARK: Tier 3, UserDefaults audit (report-only)

    /// Returns app-owned keys outside the allowlist (drift candidates for a
    /// future one-time migration). Never deletes.
    /// Owned = utilix*/ai*/Utilix* prefixes (covers paletteWidth? No:
    /// unprefixed keys are listed explicitly, same rule as the wipe below).
    static func auditUserDefaults(prefixes: [String] = ["utilix", "ai", "Utilix"],
                                  extraOwned: [String] = [
                                      "autoCheckForUpdates", "autoInstallUpdates",
                                      "showNotifications",
                                      "shortcutsEnabled", "macVisionShortcutEnabled",
                                      "translateShortcutEnabled", "screenshotShortcutEnabled",
                                      "windowSnapShortcutEnabled",
                                      "paletteWidth", "paletteAnimateOpenClose",
                                      "EdgeGlow.enabled", "EdgeGlow.thickness", "EdgeGlow.color",
                                      "EdgeGlow.leftAction", "EdgeGlow.rightAction",
                                  ]) -> [String] {
        let all = UserDefaults.standard.dictionaryRepresentation().keys
        return all.filter { key in
            let owned = prefixes.contains { key.hasPrefix($0) } || extraOwned.contains(key)
            return owned && !userDefaultsAllowlist.contains(key)
        }.sorted()
    }
}
