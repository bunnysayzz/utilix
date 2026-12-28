import Foundation
#if DEBUG
@testable import UtilixCore

// Update Safety Net: pre-update snapshot model, diff, and file store are
// pure (no vault reads, no live DB), fully unit-testable here. App
// wiring (willInstallUpdate observer, AppDelegate capture/verify) is thin
// and verified by review; the stitch path only ADDS .untested placeholders
// (APIKeyManager.stitchMissingProviders), covered by its own invariants.
func runPreUpdateBackupTests() {

    func snapshot(providers: [String] = ["key_agentrouter", "key_openai"],
                  defaults: [String: String] = ["aiActiveProviderRaw": "agentrouter"],
                  counts: [String: Int] = ["clipboard": 10, "chat": 3],
                  version: String = "1.0.04") -> UpdateDataSnapshot {
        UpdateDataSnapshot(takenAtAppVersion: version, takenAt: Date(timeIntervalSince1970: 0),
                           keychainAccounts: providers, sqliteRowCounts: counts, aiDefaults: defaults)
    }

    T.run("snapshot exposes providers from account names, secrets never stored") {
        let s = snapshot()
        T.expectEqual(s.providersPresent.sorted(), ["agentrouter", "openai"])
        // Non-key accounts (legacy leftovers) are ignored by the provider set.
        let mixed = snapshot(providers: ["key_agentrouter", "api_key", "provider"])
        T.expectEqual(mixed.providersPresent, ["agentrouter"])
        T.expectEqual(s.version, UpdateDataSnapshot.currentVersion)
    }

    T.run("clean diff: same state, growth, and unknown domains are fine") {
        let s = snapshot()
        // Identical state → clean.
        var d = UpdateSafety.diff(snapshot: s, currentAccounts: s.keychainAccounts,
                                  currentDefaults: s.aiDefaults, currentCounts: s.sqliteRowCounts)
        T.expect(d.isClean)
        T.expect(d.missingProviders.isEmpty)
        // Growth (user adds a key/data between snapshot and verify) → clean.
        d = UpdateSafety.diff(snapshot: s,
                              currentAccounts: s.keychainAccounts + ["key_groq"],
                              currentDefaults: s.aiDefaults.merging(["aiTemperature": "0.7"]) { _, v in v },
                              currentCounts: ["clipboard": 12, "chat": 5])
        T.expect(d.isClean)
        // Unknown domains in current counts are ignored (forward-compat).
        d = UpdateSafety.diff(snapshot: s, currentAccounts: s.keychainAccounts,
                              currentDefaults: s.aiDefaults,
                              currentCounts: s.sqliteRowCounts.merging(["newdomain": 1]) { _, v in v })
        T.expect(d.isClean)
    }

    T.run("dirty diff: missing providers, defaults, shrunk domains flagged") {
        let s = snapshot()
        let d = UpdateSafety.diff(
            snapshot: s,
            currentAccounts: ["key_openai"], // agentrouter key gone
            currentDefaults: [:],            // all AI defaults gone
            currentCounts: ["clipboard": 4, "chat": 3]) // clipboard shrank
        T.expectFalse(d.isClean)
        T.expectEqual(d.missingProviders, ["agentrouter"])
        T.expectEqual(d.missingDefaultsKeys, ["aiActiveProviderRaw"])
        T.expectEqual(d.shrunkDomains.keys.sorted(), ["clipboard"])
        T.expectEqual(d.shrunkDomains["clipboard"]?.before, 10)
        T.expectEqual(d.shrunkDomains["clipboard"]?.after, 4)
        T.expectEqual(d.snapshotVersion, "1.0.04")
        // Snapshot domains absent from current counts are NOT flagged
        // (unknown = crash-safe, never "confirmed lost").
        let d2 = UpdateSafety.diff(snapshot: s, currentAccounts: s.keychainAccounts,
                                   currentDefaults: s.aiDefaults, currentCounts: [:])
        T.expect(d2.shrunkDomains.isEmpty)
    }

    T.run("snapshot file round-trips, bad versions rejected, prune keeps newest") {
        // Isolated dir: never touches the real snapshots dir or tmp.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixSnapTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = snapshot(version: "9.9.98")
        T.expectEqual(UpdateSafety.saveSnapshot(s, in: dir), .saved)
        let back = UpdateSafety.loadSnapshot(forAppVersion: "9.9.98", in: dir)
        T.expectEqual(back, s)
        // Missing file → nil (first installs have nothing to diff).
        T.expectNil(UpdateSafety.loadSnapshot(forAppVersion: "9.9.97-nope", in: dir))
        // Verify marker round-trips (once-per-version gate).
        let marker = UpdateSafety.verifyMarkerKey(forAppVersion: "9.9.98-test")
        T.expectFalse(UserDefaults.standard.bool(forKey: marker))
        UpdateSafety.markVerified(version: "9.9.98-test")
        T.expect(UserDefaults.standard.bool(forKey: marker))
        UserDefaults.standard.removeObject(forKey: marker)
        // Stitch extras round-trip (masked previews + flags only).
        UpdateSafety.saveStitchExtras(version: "9.9.98",
                                      previews: ["agentrouter": "dsk-1c…e4a7"],
                                      validated: ["agentrouter": true],
                                      in: dir)
        let extras = UpdateSafety.loadStitchExtras(version: "9.9.98", in: dir)
        T.expectEqual(extras?.previews["agentrouter"], "dsk-1c…e4a7")
        T.expectEqual(extras?.validated["agentrouter"], true)
        // Prune keeps newest 5 (by filename sort).
        for v in ["9.9.90", "9.9.91", "9.9.92", "9.9.93", "9.9.94", "9.9.95", "9.9.96"] {
            UpdateSafety.saveSnapshot(snapshot(version: v), in: dir)
        }
        let left = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("UtilixUpdateSnapshot-9.9.9") }
            .map(\.lastPathComponent).sorted()
        T.expect(left.count <= 5, "prune failed: \(left)")
        T.expectFalse(left.contains("UtilixUpdateSnapshot-9.9.90.json"))
        T.expect(left.contains("UtilixUpdateSnapshot-9.9.96.json"))
    }

    T.run("incomplete counts never false-positive shrank") {
        // R3: missing dir / open failure / per-domain throw must read as
        // inconclusive, not as zeros that flag every domain shrunk.
        let s = snapshot()
        let d = UpdateSafety.diff(snapshot: s, currentAccounts: s.keychainAccounts,
                                  currentDefaults: s.aiDefaults, currentCounts: [:],
                                  countsComplete: false)
        T.expect(d.shrunkDomains.isEmpty)
        T.expect(d.isCountsInconclusive)
        T.expect(d.missingProviders.isEmpty)
        // Complete path unchanged: real shrinks still flag.
        let d2 = UpdateSafety.diff(snapshot: s, currentAccounts: s.keychainAccounts,
                                   currentDefaults: s.aiDefaults,
                                   currentCounts: ["clipboard": 4, "chat": 3])
        T.expectEqual(d2.shrunkDomains.keys.sorted(), ["clipboard"])
        T.expectFalse(d2.isCountsInconclusive)
    }

    T.run("rowCountsResult reports completeness honestly") {
        // Missing DB dir → incomplete, not zeros.
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixNoDB-\(UUID().uuidString)", isDirectory: true)
        let r = UpdateSafety.rowCountsResult(appSupportURL: missing)
        T.expectFalse(r.complete)
        T.expect(r.counts.isEmpty)
    }

    T.run("snapshot AIDefaults helper reads selection keys, skips missing") {
        let suite = UserDefaults(suiteName: "utilix.updatesafety.tests.\(UUID().uuidString)")!
        let read = AppDelegate.snapshotAIDefaultsForSuite(suite)
        T.expect(read.isEmpty)
        suite.set("agentrouter", forKey: "aiActiveProviderRaw")
        suite.set(["agentrouter": "deepseek/deepseek-v4-pro"], forKey: "aiModelSelectionByProvider")
        let read2 = AppDelegate.snapshotAIDefaultsForSuite(suite)
        T.expectEqual(read2["aiActiveProviderRaw"], "agentrouter")
        T.expectEqual(read2["aiModelSelectionByProvider.agentrouter"], "deepseek/deepseek-v4-pro")
    }
}
#endif
