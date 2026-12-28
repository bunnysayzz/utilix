import Foundation

// MARK: - Update Safety Net (Sparkle update data-loss guard)
//
// Why this exists: a Sparkle update replaces /Applications/Utilix.app while
// its data lives in three OUTSIDE-the-bundle places (encrypted secrets DB
// under ~/Library/Application Support/Utilix/db/secrets.sqlite + DEK sidecar
// under .../secrets/, 10 SQLite files under .../db/, Tier-3 UserDefaults).
// Reinstalls do not touch any of them, but two launch paths silently
// destroyed data after an update landed:
//
//   1. Vault drift (reported symptom: "API keys gone after update"). Old
//      Keychain builds lost items to access-group drift; load() then saw
//      zero providers, indistinguishable from "never configured anything".
//      The full-DB vault fixes the class: presence = DB rows + cached
//      provider list, no OS identity involved. A recreated secrets file
//      still reads as missing rows, which the stitch below compensates.
//   2. FirstBootWipe.deleteLegacyState deleted legacy JSON, and called
//      APIKeyManager.shared.clearAll(), on ANY launch whose sentinel was
//      missing, including a wiped/repaired install where the user still had
//      live data elsewhere. (Fixed separately: the wipe arm is neutered,
//      see SQLiteFirstBootWipe; wipe of legacy JSON stays.)
//   3. Silent zero-restore of UserDefaults (ai* provider/model/validated
//      keys): indistinguishable from fresh install, so nothing compensated.
//
// Design (three phases, layered on the existing reset taxonomy, never
// replacing it, never merging with it):
//
//   Phase A, pre-install snapshot (UpdateCenter willInstallUpdate, via
//   AppDelegate): enumerate vault providers (names only), hash-count SQLite
//   rows per domain, read Tier-3 AI UserDefaults. Stored in-memory AND in a
//   temp JSON file (survives the relaunch, memory does not).
//   Phase B, post-update verify (AppDelegate launch, after Utilities()
//   exists): enumerate the same three terrains, diff, run once per version
//   (UserDefaults marker "utilix_update_verified_<version>").
//   Phase C, restore stitching: missing providers re-appear as .untested
//   with their PREVIOUS previews/validated flags + saved model selections,
//   so the UI shows what was there instead of a blank vault. Local snapshots
//   self-heal (prune to last 5 on read).
//
// Everything here is idempotent, crash-safe (partial snapshots read as
// "unknown", never "confirmed lost"), and conservative by construction:
// the stitcher only ADDS .untested placeholders, it never writes secrets,
// never deletes, never touches secrets outside the vault DB.

// MARK: - Snapshot model (Codable, versioned)

/// One pre-update capture of the three data terrains. version==1.
struct UpdateDataSnapshot: Codable, Equatable {
    static let currentVersion = 1
    var version: Int = currentVersion
    /// App version (CFBundleShortVersionString) that took the snapshot.
    var takenAtAppVersion: String
    var takenAt: Date
    /// Vault provider accounts present (e.g. "key_agentrouter"), NAMES ONLY.
    /// Secrets are never read, never serialized, never logged.
    var keychainAccounts: [String]
    /// SQLite row counts per domain (clipboard/snippets/qr/compressor/
    /// rename/chat/settings/notes). Missing DB dir → counts omitted.
    var sqliteRowCounts: [String: Int]
    /// Tier-3 AI UserDefaults that must survive (validated flags, model
    /// selections, active provider, custom endpoint config).
    var aiDefaults: [String: String]

    /// Vault enum (DB rows + cache) is authoritative for Tier-0
    /// selection/metadata; the provider is "present" iff its vault account
    /// ("key_<raw>") is listed here.
    var providersPresent: [String] {
        keychainAccounts.compactMap { account in
            guard account.hasPrefix(APIKeyManager.keyAccountPrefix) else { return nil }
            return String(account.dropFirst(APIKeyManager.keyAccountPrefix.count))
        }
    }
}

/// Post-update diff of one snapshot against current state. Only "missing"
/// now-vs-"present" then counts as possiblyLost; growth and equality are
/// fine (user adds a key between snapshot and verify all the time).
/// `countsComplete=false` (missing DB dir, open failure, per-domain throw)
/// forces shrunkDomains empty + flags inconclusive: unknown counts must
/// never read as zeros that false-positive "shrank" (R3).
// Manual Equatable: the shrunk tuple dict can't synthesize it.
struct UpdateDataDiff: Equatable {
    var missingProviders: [String]
    var missingDefaultsKeys: [String]
    /// Domains whose row count DECREASED since the snapshot (same-file
    /// recreation or a partial restore both show up here).
    var shrunkDomains: [String: (before: Int, after: Int)]
    var snapshotVersion: String
    /// False when counts were incomplete: the diff is inconclusive for
    /// shrunk-domains (providers/defaults still evaluate).
    var countsComplete: Bool = true

    static func == (lhs: UpdateDataDiff, rhs: UpdateDataDiff) -> Bool {
        lhs.missingProviders == rhs.missingProviders
            && lhs.missingDefaultsKeys == rhs.missingDefaultsKeys
            && lhs.snapshotVersion == rhs.snapshotVersion
            && lhs.countsComplete == rhs.countsComplete
            && lhs.shrunkDomains.count == rhs.shrunkDomains.count
            && lhs.shrunkDomains.allSatisfy { key, value in
                guard let other = rhs.shrunkDomains[key] else { return false }
                return other.before == value.before && other.after == value.after
            }
    }

    var isClean: Bool {
        missingProviders.isEmpty && missingDefaultsKeys.isEmpty && shrunkDomains.isEmpty
    }

    /// Inconclusive counts (missing dir, open failure) still surface a
    /// clean providers/defaults verdict; only the shrunk-domains leg is
    /// unknown. Callers log this distinctly from clean.
    var isCountsInconclusive: Bool { !countsComplete }
}

enum UpdateSafety {

    /// Durable directory for pre-update snapshots (Application Support, NOT
    /// tmp: macOS may purge temporaryDirectory on reboot, which silently
    /// skipped the post-update verify, R2). No secrets ever land here
    /// (account names + counts + masked previews only).
    static func snapshotsDirectory(appSupportURL: URL? = nil) -> URL {
        let base: URL
        if let appSupportURL {
            base = appSupportURL
        } else {
            base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
        }
        return base.appendingPathComponent("Utilix", isDirectory: true)
            .appendingPathComponent("UpdateSnapshots", isDirectory: true)
    }

    // MARK: Snapshot capture

    /// Builds a snapshot from live state. providers + aiDefaults are passed
    /// in (AppDelegate reads them from APIKeyManager/UserDefaults); the
    /// SQLite counts are read here via a throwaway DB so the running
    /// backend's connections are never disturbed.
    static func makeSnapshot(appVersion: String,
                             keychainAccounts: [String],
                             aiDefaults: [String: String],
                             appSupportURL: URL) -> UpdateDataSnapshot {
        UpdateDataSnapshot(
            takenAtAppVersion: appVersion,
            takenAt: Date(),
            keychainAccounts: keychainAccounts.sorted(),
            sqliteRowCounts: rowCounts(appSupportURL: appSupportURL),
            aiDefaults: aiDefaults)
    }

    /// Row counts per domain via a throwaway SQLiteDatabase (open → count →
    /// close, errors → domain omitted, never thrown). Runs on the caller's
    /// queue, willInstallUpdate arrives on main, and these are 9 tiny
    /// COUNT(*) reads, not a migration.
    /// Reports completeness: when the DB dir is missing or open fails, the
    /// diff MUST treat counts as unknown (inconclusive), never as zeros
    /// that false-positive "shrank" (R3). Callers check `complete`.
    struct RowCountsResult: Equatable {
        var counts: [String: Int] = [:]
        /// False when any domain could not be read (missing dir, open
        /// failure, per-domain throw). Diff then skips shrunk-domains.
        var complete: Bool = true
    }

    static func rowCounts(appSupportURL: URL) -> [String: Int] {
        rowCountsResult(appSupportURL: appSupportURL).counts
    }

    static func rowCountsResult(appSupportURL: URL) -> RowCountsResult {
        let dir = appSupportURL.appendingPathComponent(SQLiteDatabase.dbDirectoryName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.path) else {
            return RowCountsResult(counts: [:], complete: false)
        }
        let db = SQLiteDatabase(baseDirectory: appSupportURL)
        var counts: [String: Int] = [:]
        var complete = true
        do {
            try db.openAll()
            defer { db.closeAll() }
            // Per-domain reads: a throw marks incomplete but keeps the
            // domains that did read (partial verdict, never partial zeros).
            // Local funcs can't throw past the outer do/catch cleanly, so
            // each read is an inline do/catch (a `func read(... )` helper
            // needs `try` at the call site AND a throwing helper, which
            // reads worse than the repetition).
            do { counts["clipboard"] = try db.clipboard.count() } catch { complete = false }
            do { counts["snippets"] = try db.snippets.loadAll().count } catch { complete = false }
            do { counts["qr"] = try db.qr.loadAll().count } catch { complete = false }
            do { counts["compressor"] = try db.compressor.loadAll().count } catch { complete = false }
            do { counts["rename"] = try db.rename.loadAll().count } catch { complete = false }
            do { counts["chat"] = try db.chat.loadAll(limitSessions: 1000).count } catch { complete = false }
            do { counts["settings"] = try db.settings.getAll().count } catch { complete = false }
            // Vault presence is the signal (row COUNT would still be a
            // count, not a secret, but presence matches the notes pattern
            // and keeps the snapshot free of anything vault-shaped).
            do { counts["secrets"] = try db.secrets.providers().isEmpty ? 0 : 1 } catch { complete = false }
            // Notes store has no count API; presence is the signal.
            // (Single try: the || is inside one expression so the rethrows
            // checker sees one throwing call, not two.)
            do {
                let hasTemp = try db.notes.get(NotesSQLiteStore.tempNoteKey) != nil
                let hasCapture = try db.notes.get(NotesSQLiteStore.lastCaptureKey) != nil
                counts["notes"] = (hasTemp || hasCapture) ? 1 : 0
            } catch {
                complete = false
            }
        } catch {
            return RowCountsResult(counts: counts, complete: false)
        }
        return RowCountsResult(counts: counts, complete: complete)
    }

    // MARK: Diff

    /// Diffs a snapshot against current state. Pure, unit-tested.
    /// `countsComplete=false` skips the shrunk-domains leg (unknown counts
    /// are not zeros) while providers/defaults still evaluate.
    static func diff(snapshot: UpdateDataSnapshot,
                     currentAccounts: [String],
                     currentDefaults: [String: String],
                     currentCounts: [String: Int],
                     countsComplete: Bool = true) -> UpdateDataDiff {
        let before = Set(snapshot.providersPresent)
        let now = Set(currentAccounts.compactMap { account -> String? in
            guard account.hasPrefix(APIKeyManager.keyAccountPrefix) else { return nil }
            return String(account.dropFirst(APIKeyManager.keyAccountPrefix.count))
        })
        let missingProviders = before.subtracting(now).sorted()
        let missingDefaultsKeys = snapshot.aiDefaults.keys
            .filter { currentDefaults[$0] == nil }
            .sorted()
        var shrunk: [String: (before: Int, after: Int)] = [:]
        if countsComplete {
            for (domain, beforeCount) in snapshot.sqliteRowCounts {
                if let after = currentCounts[domain], after < beforeCount {
                    shrunk[domain] = (beforeCount, after)
                }
            }
        }
        return UpdateDataDiff(missingProviders: missingProviders,
                              missingDefaultsKeys: missingDefaultsKeys,
                              shrunkDomains: shrunk,
                              snapshotVersion: snapshot.takenAtAppVersion,
                              countsComplete: countsComplete)
    }

    // MARK: Snapshot file store (durable dir, self-healing)

    /// Snapshot read/write result: distinguishes "no snapshot" (first
    /// install, nothing to verify) from "write/read failed" (verify must
    /// report inconclusive, never silently skip, R2/R3).
    enum SnapshotStoreResult: Equatable {
        case saved
        case saveFailed(reason: String)
    }

    static func snapshotFile(forAppVersion version: String, in directory: URL? = nil) -> URL {
        let dir = directory ?? snapshotsDirectory()
        return dir.appendingPathComponent("UtilixUpdateSnapshot-\(version).json")
    }

    @discardableResult
    static func saveSnapshot(_ snapshot: UpdateDataSnapshot, in directory: URL? = nil) -> SnapshotStoreResult {
        let dir = directory ?? snapshotsDirectory()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: snapshotFile(forAppVersion: snapshot.takenAtAppVersion, in: dir), options: .atomic)
            pruneSnapshots(keep: 5, in: dir)
            return .saved
        } catch {
            UpdateLog.snapshot("Update snapshot NOT saved (\(error.localizedDescription)), post-update verify will report inconclusive")
            return .saveFailed(reason: error.localizedDescription)
        }
    }

    /// Returns nil when no snapshot exists (first install) AND when the
    /// file is unreadable; use loadSnapshotResult when the distinction
    /// matters (verify path).
    static func loadSnapshot(forAppVersion version: String, in directory: URL? = nil) -> UpdateDataSnapshot? {
        try? loadSnapshotResult(forAppVersion: version, in: directory).get()
    }

    static func loadSnapshotResult(forAppVersion version: String,
                                   in directory: URL? = nil) -> Result<UpdateDataSnapshot, Error> {
        let url = snapshotFile(forAppVersion: version, in: directory)
        do {
            let data = try Data(contentsOf: url)
            let snapshot = try JSONDecoder().decode(UpdateDataSnapshot.self, from: data)
            guard snapshot.version == UpdateDataSnapshot.currentVersion else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return .success(snapshot)
        } catch {
            return .failure(error)
        }
    }

    /// Keeps only the newest `keep` snapshot files (by filename sort, the
    /// version strings sort chronologically for our 1.0.NN scheme).
    static func pruneSnapshots(keep: Int = 5, in directory: URL? = nil) {
        let dir = directory ?? snapshotsDirectory()
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil) else { return }
        let snaps = files
            .filter { $0.lastPathComponent.hasPrefix("UtilixUpdateSnapshot-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for stale in snaps.dropLast(keep) {
            try? FileManager.default.removeItem(at: stale)
        }
    }

    // MARK: Stitch extras (masked previews + validated flags, per version)
    //
    // Persisted next to the snapshot because the post-update launch is a NEW
    // process (in-memory state dies at relaunch). Masked previews + boolean
    // flags only, secrets never leave the vault, enforced by type (the
    // writer only ever receives currentPreviewsByRaw/currentValidatedByRaw).

    struct StitchExtras: Codable, Equatable {
        var previews: [String: String] = [:]
        var validated: [String: Bool] = [:]
    }

    static func stitchFile(forAppVersion version: String, in directory: URL? = nil) -> URL {
        let dir = directory ?? snapshotsDirectory()
        return dir.appendingPathComponent("UtilixUpdateStitch-\(version).json")
    }

    static func saveStitchExtras(version: String,
                                 previews: [String: String],
                                 validated: [String: Bool],
                                 in directory: URL? = nil) {
        let dir = directory ?? snapshotsDirectory()
        let extras = StitchExtras(previews: previews, validated: validated)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(extras)
            try data.write(to: stitchFile(forAppVersion: version, in: dir), options: .atomic)
            pruneSnapshots(keep: 5, in: dir)
        } catch {
            // Stitch extras are best-effort (previews only): log loudly,
            // the snapshot itself carries the provider list.
            UpdateLog.snapshot("Update stitch extras NOT saved (\(error.localizedDescription))")
        }
    }

    static func loadStitchExtras(version: String, in directory: URL? = nil) -> StitchExtras? {
        let url = stitchFile(forAppVersion: version, in: directory)
        guard let data = try? Data(contentsOf: url),
              let extras = try? JSONDecoder().decode(StitchExtras.self, from: data) else { return nil }
        return extras
    }

    // MARK: Verify bookkeeping (once per version)

    static func verifyMarkerKey(forAppVersion version: String) -> String {
        "utilix_update_verified_\(version)"
    }

    static func alreadyVerified(version: String) -> Bool {
        UserDefaults.standard.bool(forKey: verifyMarkerKey(forAppVersion: version))
    }

    static func markVerified(version: String) {
        UserDefaults.standard.set(true, forKey: verifyMarkerKey(forAppVersion: version))
    }
}

// MARK: - Snapshot request bus (Sparkle → AppDelegate)
//
// willInstallUpdate arrives on UpdateCenter (no Utilities reference),
// but the snapshot needs live state (APIKeyManager.shared, UserDefaults,
// appSupport dir). So the delegate posts; AppDelegate observes (registered
// at launch) and captures. Decoupled by design: no retain cycles, and if
// AppDelegate is gone the request is a harmless no-op.

enum UpdateSafetySnapshotRequest {
    static let name = Notification.Name("UtilixUpdateSafetySnapshotRequest")

    static func post(center: NotificationCenter = .default) {
        center.post(name: name, object: nil)
    }
}
