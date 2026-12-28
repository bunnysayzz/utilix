import Foundation
#if DEBUG
@testable import UtilixCore

/// Persistence tests run against an isolated temporary directory so they never
/// touch the user's real `~/Library/Application Support/Utilix` data.
func runMemoryManagerTests() {
    func withTempManager(_ body: (URL, () -> MemoryManager) throws -> Void) rethrows {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir, { MemoryManager(baseDirectory: dir) })
    }

    // MARK: Clipboard history

    T.run("clipboard history round-trips") {        withTempManager { _, make in
            let manager = make()
            let texts = ["first", "second", "third with émoji 🚀", ""]
            var history = texts.map { ClipboardItem(text: $0) }
            history[0].isPinned = true
            manager.saveClipboardHistory(history)
            let loaded = manager.loadClipboardHistory()
            T.expectEqual(loaded.map(\.text), texts)
            T.expectEqual(loaded.map(\.isPinned), [true, false, false, false])
            T.expectEqual(loaded.map(\.id), history.map(\.id), "ids must survive the round-trip")
        }
    }

    T.run("clipboard history empty round-trips") {
        withTempManager { _, make in
            let manager = make()
            manager.saveClipboardHistory([])
            T.expectEqual(manager.loadClipboardHistory().map(\.text), [])
        }
    }

    T.run("clipboard history survives repeated saves") {
        // Regression: the third and later saves used to fail because the
        // pre-save backup copy threw when a backup file already existed, and
        // the failure path then reverted the data to an older state.
        withTempManager { _, make in
            let manager = make()
            for i in 1...5 {
                manager.saveClipboardHistory([ClipboardItem(text: "save \(i)")])
            }
            T.expectEqual(manager.loadClipboardHistory().map(\.text), ["save 5"])
        }
    }

    T.run("clipboard history clears") {
        withTempManager { _, make in
            let manager = make()
            manager.saveClipboardHistory([ClipboardItem(text: "something")])
            manager.clearClipboardHistory()
            T.expectEqual(manager.loadClipboardHistory().map(\.text), [])
        }
    }

    T.run("clipboard history recovers from a corrupt primary file") {
        try withTempManager { dir, make in
            let manager = make()
            manager.saveClipboardHistory([ClipboardItem(text: "good data")])
            manager.saveClipboardHistory([ClipboardItem(text: "good data"), ClipboardItem(text: "newer")])  // creates a backup

            // Corrupt the primary file, then let a fresh manager's integrity
            // check recover from the backup.
            try Data("not json at all".utf8).write(to: dir.appendingPathComponent("clipboard_history.json"))

            let recovered = make().loadClipboardHistory()
            T.expectFalse(recovered.isEmpty, "expected recovery from backup, got empty history")
            T.expect(recovered.contains(where: { $0.text == "good data" }), "recovered data missing expected entry")
        }
    }

    T.run("clipboard history migrates legacy string archives") {
        try withTempManager { dir, make in
            // JSON-backend era test: pre-upgrade plain-[String] archives
            // migrated transparently on load. SQLite era: old data is wiped
            // on first boot per the approved production plan (no migration),
            // so this now pins decodeClipboardHistory (kept for export
            // import of legacy files) instead of the load path.
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let legacy = ["legacy one", "legacy two"]
            let data = try JSONSerialization.data(withJSONObject: legacy)
            try data.write(to: dir.appendingPathComponent("clipboard_history.json"))

            let manager = make()
            T.expect(manager.usesSQLiteBackend, "tests run on the SQLite backend")
            let decoded = manager.decodeClipboardHistory(data)
            T.expectEqual(decoded?.map(\.text), legacy)
            T.expectEqual(decoded?.map(\.isPinned), [false, false])
            T.expectFalse(decoded?.contains(where: { $0.id == UUID(uuidString: "00000000-0000-0000-0000-000000000000") }) ?? true, "legacy entries need fresh ids")
            // And the live load path starts empty (legacy JSON is not read).
            T.expectEqual(manager.loadClipboardHistory().map(\.text), [])
        }
    }

    // MARK: Snippets

    T.run("snippets round-trip") {
        withTempManager { _, make in
            let manager = make()
            manager.saveSnippets([
                Snippet(title: "Greeting", content: "Hello, world"),
                Snippet(title: "Empty", content: ""),
            ])
            let loaded = manager.loadSnippets()
            T.expectEqual(loaded.count, 2)
            T.expectEqual(loaded.map(\.title), ["Greeting", "Empty"])
            T.expectEqual(loaded.map(\.content), ["Hello, world", ""])
        }
    }

    // MARK: QR codes

    T.run("qr codes round-trip") {
        withTempManager { _, make in
            let manager = make()
            manager.saveQRCodes([QRCode(title: "Site", content: "https://example.com")])
            let loaded = manager.loadQRCodes()
            T.expectEqual(loaded.count, 1)
            T.expectEqual(loaded.first?.content, "https://example.com")
        }
    }

    // MARK: Settings

    T.run("settings round-trip") {
        withTempManager { _, make in
            let manager = make()
            manager.saveSettings(["enabled": true, "width": 260, "name": "utilix"])
            let loaded = manager.loadSettings()
            T.expectEqual(loaded["enabled"] as? Bool, true)
            T.expectEqual(loaded["width"] as? Int, 260)
            T.expectEqual(loaded["name"] as? String, "utilix")
        }
    }

    // MARK: Chat sessions

    T.run("chat sessions round-trip") {
        withTempManager { _, make in
            let manager = make()
            let session = ChatSession(
                title: "Test Chat",
                messages: [SerializableChatMessage(role: "user", content: "hi")],
                apiHistory: [
                    SerializableChatMessage(role: "system", content: "prompt"),
                    SerializableChatMessage(role: "user", content: "hi"),
                    SerializableChatMessage(role: "assistant", content: "hello"),
                ]
            )
            manager.saveChatSessions([session])
            let loaded = manager.loadChatSessions()
            T.expectEqual(loaded.count, 1)
            T.expectEqual(loaded.first?.title, "Test Chat")
            T.expectEqual(loaded.first?.apiHistory.count, 3)
            T.expectEqual(loaded.first?.messages.first?.content, "hi")
        }
    }

    T.run("serializable chat message role mapping") {
        T.expectEqual(SerializableChatMessage(role: "user", content: "x").toChatMessage().role, .user)
        T.expectEqual(SerializableChatMessage(role: "assistant", content: "x").toChatMessage().role, .assistant)
        T.expectEqual(SerializableChatMessage(role: "system", content: "x").toChatMessage().role, .system)
    }

    T.run("import rejects unknown format version") {
        withTempManager { dir, make in
            let manager = make()
            let url = dir.appendingPathComponent("bad.json")
            let payload: [String: Any] = ["formatVersion": 99, "clipboardHistory": []]
            let data = try! JSONSerialization.data(withJSONObject: payload)
            try! data.write(to: url)
            let report = manager.importData(from: url)
            T.expectEqual(report.imported.count, 0, "nothing applies on version mismatch")
        }
    }

    T.run("import of wrong-shaped stores keeps existing data (no wipe)") {
        withTempManager { dir, make in
            let manager = make()
            manager.saveSnippets([Snippet(title: "Keep", content: "me")])
            manager.saveQRCodes([QRCode(title: "Keep", content: "me")])
            let existingSnippets = manager.loadSnippets()
            let existingQR = manager.loadQRCodes()
            T.expectEqual(existingSnippets.count, 1)
            T.expectEqual(existingQR.count, 1)
            // snippets = dict (not array), qrCodes = array of strings:
            // both present but wrong-shaped — must be rejected, not saved.
            let url = dir.appendingPathComponent("foreign.json")
            let payload: [String: Any] = [
                "formatVersion": 2,
                "snippets": ["title": "not an entry"],
                "qrCodes": ["just", "strings"],
            ]
            let data = try! JSONSerialization.data(withJSONObject: payload)
            try! data.write(to: url)
            let report = manager.importData(from: url)
            T.expectEqual(report.imported["snippets"], nil, "wrong-shaped store must not import")
            T.expectEqual(report.rejected["snippets"], "expected an array of entries")
            T.expectEqual(report.rejected["qrCodes"], "expected an array of entries")
            T.expectEqual(manager.loadSnippets().map(\.title), existingSnippets.map(\.title),
                          "live snippets must survive a bad import")
            T.expectEqual(manager.loadQRCodes().map(\.title), existingQR.map(\.title),
                          "live QR codes must survive a bad import")
        }
    }

    T.run("import merges by id: live-only entries survive, incoming wins") {
        withTempManager { dir, make in
            let manager = make()
            let liveOnly = Snippet(title: "Live", content: "stays")
            let sharedOld = Snippet(title: "Shared", content: "old")
            manager.saveSnippets([liveOnly, sharedOld])
            // Build an export carrying: updated shared + brand-new entry.
            var sharedNew = sharedOld
            // Same id, new title: encode/decode round-trip preserves id.
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            let sharedDict = try! JSONSerialization.jsonObject(
                with: encoder.encode([sharedOld])) as! [[String: Any]]
            var renamed = sharedDict[0]
            renamed["title"] = "Shared-renamed"
            let fresh = Snippet(title: "Fresh", content: "new")
            let freshDict = try! JSONSerialization.jsonObject(
                with: encoder.encode([fresh])) as! [[String: Any]]
            let url = dir.appendingPathComponent("partial.json")
            let payload: [String: Any] = [
                "formatVersion": 2,
                "snippets": [renamed, freshDict[0]],
            ]
            let data = try! JSONSerialization.data(withJSONObject: payload)
            try! data.write(to: url)
            let report = manager.importData(from: url)
            T.expectEqual(report.imported["snippets"], 2)
            let titles = Set(manager.loadSnippets().map(\.title))
            T.expect(titles.contains("Live"), "live-only entry must survive a partial import")
            T.expect(titles.contains("Shared-renamed"), "incoming version must win per id")
            T.expect(titles.contains("Fresh"), "new incoming entry must land")
            _ = sharedNew // (kept for symmetry with the id-preservation comment)
        }
    }

    T.run("export/import round-trips rename + temp note") {
        withTempManager { _, make in
            let manager = make()
            manager.saveRenameBatches([RenameBatch(ruleSummary: "r", pairs: [(old: "a", new: "b")])])
            guard let url = manager.exportAllData() else {
                T.expect(false, "export must succeed")
                return
            }
            defer { try? FileManager.default.removeItem(at: url) }
            let fresh = MemoryManager(baseDirectory: url.deletingLastPathComponent())
            let report = fresh.importData(from: url)
            T.expectEqual(report.imported["renameBatches"], 1)
        }
    }

    T.run("missing files are fresh, not corrupt") {
        withTempManager { _, make in
            let manager = make()
            T.expect(manager.corruptStores.isEmpty, "empty dir must not quarantine")
        }
    }

    // MARK: Split backup/restore (audit FS1)

    T.run("the export reports each store before it reads it") {
        withTempManager { _, make in
            let manager = make()
            manager.saveSnippets([Snippet(title: "s", content: "body")])
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("UtilixExport-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: url) }
            var labels: [String] = []
            let ok = manager.writeExport(to: url, progress: { labels.append($0) })
            T.expect(ok, "an uncancelled export must succeed")
            // The line names work about to happen, in the order the stores are
            // read, and ends by naming the write itself.
            T.expectEqual(labels.first, "clipboard history")
            T.expectEqual(labels.last, "writing the file")
            // Nine stores: the eight data stores plus the shortcut table, which
            // has to ride the export or a restore loses every recorded key.
            T.expectEqual(labels.count, 9)
            T.expect(labels.contains("shortcuts"), "the keys must be announced like any store")
            T.expect(FileManager.default.fileExists(atPath: url.path), "the file must exist")
        }
    }

    T.run("a cancelled export writes nothing at all") {
        withTempManager { _, make in
            let manager = make()
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("UtilixExport-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: url) }
            let cancel = WorkCancellation()
            cancel.cancel()
            let ok = manager.writeExport(to: url, isCancelled: { cancel.isCancelled })
            T.expectFalse(ok)
            T.expectFalse(FileManager.default.fileExists(atPath: url.path),
                          "a cancelled export must not leave a half-written file")
        }
    }

    T.run("a cancelled restore keeps what landed and says so") {
        withTempManager { dir, make in
            let source = make()
            source.saveSnippets([Snippet(title: "kept?", content: "body")])
            let exportURL = dir.appendingPathComponent("export.json")
            T.expect(source.writeExport(to: exportURL), "fixture export must succeed")

            let target = MemoryManager(baseDirectory: dir.appendingPathComponent("target"))
            let cancel = WorkCancellation()
            var seen: [String] = []
            let report = target.importData(
                from: exportURL,
                // Stop after the first store: the clipboard block has run, the
                // snippets block must not.
                progress: { name in
                    seen.append(name)
                    if seen.count == 1 { cancel.cancel() }
                },
                isCancelled: { cancel.isCancelled })
            T.expect(report.cancelled, "the report must record the stop")
            T.expectEqual(target.loadSnippets().count, 0, "stores after the stop stay untouched")
            T.expect(DataManagementCard.restoreStatus(for: report).contains("cancelled"),
                     "the status line must read as cancelled, not failed")
        }
    }

    T.run("restore status distinguishes cancelling, refusing and succeeding") {
        var cancelled = MemoryManager.DataImportReport()
        cancelled.cancelled = true
        T.expectEqual(DataManagementCard.restoreStatus(for: cancelled),
                      "Restore cancelled before anything was applied.")

        var partial = MemoryManager.DataImportReport()
        partial.cancelled = true
        partial.imported["snippets"] = 4
        T.expectEqual(DataManagementCard.restoreStatus(for: partial),
                      "Restore stopped early, 4 items applied so far, relaunch to apply")

        var rejected = MemoryManager.DataImportReport()
        rejected.rejected["snippets"] = "expected an array of entries"
        T.expectEqual(DataManagementCard.restoreStatus(for: rejected),
                      "Nothing imported (snippets not Utilix entries), your data is unchanged")

        var good = MemoryManager.DataImportReport()
        good.imported["snippets"] = 2
        good.skipped["snippets"] = 1
        T.expectEqual(DataManagementCard.restoreStatus(for: good),
                      "Imported 2 items (1 bad entries skipped), relaunch to apply")
    }

    T.run("the cancel flag is safe to set and read across threads") {
        let cancel = WorkCancellation()
        T.expectFalse(cancel.isCancelled)
        cancel.cancel()
        T.expect(cancel.isCancelled)
        // Setting twice is idempotent, and reading from a worker while the main
        // thread sets it must not trap (the lock's whole reason for existing).
        cancel.cancel()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            for _ in 0..<1_000 { _ = cancel.isCancelled }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 5)
        T.expect(cancel.isCancelled)
    }
}
#endif
