import Foundation

// MARK: - SQLite first-boot wipe (S2: production clean-room)
//
// On first SQLite boot (no db/ dir yet, legacy Tier-2 JSON present), the
// old world is deleted per the approved plan: user said "i dont care old
// data". Order is crash-safe: Downloads backup FIRST, deletions second,
// DB creation last (S2 strangler opens DBs after this runs).
//
// Wipe scope: Tier-2 JSON + payloads + chat images + Backups +
// compressed outputs + recordings + exports + settings.json + Tier-3
// utilix*/ai* UserDefaults. Keychain API keys are EXPLICITLY EXCLUDED
// (UpdateSafety era, see deleteLegacyState): the old scope covered keys
// and destroyed them after updates. Secrets leave ONLY via AI Settings →
// Clear All AI Data. temp_note.txt + macvision_last.txt + settings.json are
// snapshotted into ONE human-readable UtilixBackup-<epoch>.txt in
// ~/Downloads first ("backup.text in downloads ... i can get it from here").

enum SQLiteFirstBootWipe {
    /// Legacy Tier-2 JSON files (deleted; content unrecoverable after).
    static let legacyJSONFiles = [
        "clipboard_history.json", "snippets.json", "qr_codes.json",
        "compressed_files.json", "settings.json", "chat_sessions.json",
        "rename_batches.json",
    ]

    /// Sentinel: db/ exists + clipboard.sqlite exists → wipe already ran.
    static func needsWipe(appSupportURL: URL) -> Bool {
        let db = appSupportURL.appendingPathComponent(SQLiteDatabase.dbDirectoryName, isDirectory: true)
        let sentinel = db.appendingPathComponent("clipboard.sqlite")
        guard !FileManager.default.fileExists(atPath: sentinel.path) else { return false }
        // Only wipe when there is actually legacy state to clear (fresh
        // installs skip straight to DB creation, nothing to back up).
        return legacyJSONFiles.contains {
            FileManager.default.fileExists(atPath: appSupportURL.appendingPathComponent($0).path)
        }
    }

    /// Backs up temp_note + last_capture (+ settings dump) to Downloads,
    /// then deletes everything in scope. Returns the backup URL (nil when
    /// nothing was worth backing up, still deletes).
    /// `downloadsDirectory` is a test seam: production passes nil (real
    /// ~/Downloads); tests pass a temp dir. Never derive it from $HOME ,
    /// FileManager.homeDirectoryForCurrentUser ignores $HOME on macOS, so
    /// the old setenv("HOME") trick wrote 79 junk backups into the user's
    /// real Downloads folder on every test run.
    @discardableResult
    static func run(appSupportURL: URL, downloadsDirectory: URL? = nil) -> URL? {
        let backupURL = writeDownloadsBackup(appSupportURL: appSupportURL, downloadsDirectory: downloadsDirectory)
        deleteLegacyState(appSupportURL: appSupportURL)
        return backupURL
    }

    // MARK: Downloads backup (human-readable text)

    private static func writeDownloadsBackup(appSupportURL: URL, downloadsDirectory: URL? = nil) -> URL? {
        let fm = FileManager.default
        var sections: [String] = []
        func read(_ name: String) -> String? {
            let url = appSupportURL.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url),
                  let text = String(data: data, encoding: .utf8),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return text
        }
        if let note = read("temp_note.txt") {
            sections.append("## TEMP_NOTE\n\(note)")
        }
        if let capture = read("macvision_last.txt") {
            sections.append("## LAST_CAPTURE\n\(capture)")
        }
        if let settings = read("settings.json") {
            sections.append("## SETTINGS_JSON\n\(settings)")
        }
        guard !sections.isEmpty else { return nil }
        let downloads = downloadsDirectory
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        try? fm.createDirectory(at: downloads, withIntermediateDirectories: true)
        let url = downloads.appendingPathComponent("UtilixBackup-\(Int(Date().timeIntervalSince1970)).txt")
        let body = "Utilix pre-SQLite backup (\(Date()))\n\n" + sections.joined(separator: "\n\n---\n\n") + "\n"
        guard (try? body.write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
        return url
    }

    // MARK: Deletion (everything in the approved wipe scope)

    private static func deleteLegacyState(appSupportURL: URL) {
        let fm = FileManager.default
        func remove(_ url: URL) {
            try? fm.removeItem(at: url)
        }
        // Tier-2 JSON + restore-tmp leftovers.
        for name in legacyJSONFiles {
            remove(appSupportURL.appendingPathComponent(name))
        }
        for name in (try? fm.contentsOfDirectory(atPath: appSupportURL.path)) ?? [] {
            if name.hasSuffix(".restore-tmp") {
                remove(appSupportURL.appendingPathComponent(name))
            }
        }
        // Backups/, payloads, chat images.
        remove(appSupportURL.appendingPathComponent("Backups"))
        remove(appSupportURL.appendingPathComponent("clipboard_payloads"))
        remove(appSupportURL.appendingPathComponent("chat_images"))
        // Plain-text Tier-2 files (already snapshotted to Downloads).
        remove(appSupportURL.appendingPathComponent("temp_note.txt"))
        remove(appSupportURL.appendingPathComponent("macvision_last.txt"))
        // Compressed outputs at AppSupport root (<base>_utilix_*).
        for name in (try? fm.contentsOfDirectory(atPath: appSupportURL.path)) ?? [] {
            if name.contains("_utilix_") {
                remove(appSupportURL.appendingPathComponent(name))
            }
        }
        // Screen recordings in the same dir.
        for name in (try? fm.contentsOfDirectory(atPath: appSupportURL.path)) ?? [] {
            if name.hasPrefix("UtilixCapture-") {
                remove(appSupportURL.appendingPathComponent(name))
            }
        }
        // Old export files (human recovery now lives in Downloads backup).
        for name in (try? fm.contentsOfDirectory(atPath: appSupportURL.path)) ?? [] {
            if name.hasPrefix("Utilix_Export_") && name.hasSuffix(".json") {
                remove(appSupportURL.appendingPathComponent(name))
            }
        }
        // Tier-3 UserDefaults: every Tier-3 allowlisted key + legacy keys.
        // (Unknown utilix*/ai* keys match the audit's owned-prefix rule.
        // The unprefixed owned set mirrors PersistenceService.auditUserDefaults
        // extraOwned; keep the two in sync when adding keys.)
        // Excluded, on the same principle as the keychain keys above: the
        // shortcut table holds choices a user made, and this wipe's scope is the
        // pre-SQLite world, which it is not part of
        // (audit/13-dynamic-shortcuts.md, L).
        for key in Array(UserDefaults.standard.dictionaryRepresentation().keys) {
            let owned = key.hasPrefix("utilix") || key.hasPrefix("ai") || key.hasPrefix("Utilix")
                || key == "autoCheckForUpdates" || key == "autoInstallUpdates" || key == "showNotifications"
                || key == "shortcutsEnabled" || key == "macVisionShortcutEnabled"
                || key == "translateShortcutEnabled" || key == "windowSnapShortcutEnabled"
                || key == "paletteWidth" || key == "paletteAnimateOpenClose"
                || key.hasPrefix("EdgeGlow.")
            guard !PersistenceService.survivesEveryReset.contains(key) else { continue }
            if owned || PersistenceService.userDefaultsAllowlist.contains(key) {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        // Keychain API keys: NEVER wiped here. deleteLegacyState runs on any
        // launch whose sentinel is missing, including a repaired install or
        // a Sparkle update that landed while the DB dir was absent, where
        // live Tier-0 secrets may still exist. Wiping keys on a file-presence
        // heuristic destroyed API keys after updates (the reported data-loss
        // symptom). UpdateSafety's verify+stitch compensates drift instead;
        // explicit user action (AI Settings → Clear All AI Data) is the only
        // path that clears keys.
    }
}
