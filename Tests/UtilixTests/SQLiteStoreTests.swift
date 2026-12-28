import Foundation
#if DEBUG
@testable import UtilixCore

/// S1 store tests: wrapper open/exec/query/transactions + per-domain repos
/// (round-trip all fields, caps via SQL, tolerant decode, orphan sweep
/// support, settings/notes). All against isolated temp dirs, never the
/// user's real Application Support. Temporary spike tests retire here.
func runSQLiteStoreTests() {
    func withDB(_ body: (SQLiteDatabase) throws -> Void) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixS1-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let db = SQLiteDatabase(baseDirectory: dir)
            try db.openAll()
            defer { db.closeAll() }
            try body(db)
        } catch {
            T.fail("withDB setup threw: \(error)")
        }
    }

    // MARK: Wrapper

    T.run("sqlite wrapper opens, versions, and integrity-checks") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixS1w-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ClipboardSQLiteStore(directory: dir)
        do {
            try store.open()
            T.expect(store.connection.isOpen)
            store.close()
            T.expectFalse(store.connection.isOpen)
        } catch {
            T.fail("open threw: \(error)")
        }
    }

    T.run("sqlite transaction rolls back on throw") {
        withDB { db in
            do {
                try db.clipboard.connection.transaction {
                    try db.clipboard.connection.run(
                        "INSERT INTO clipboard_history(id,text,isPinned,createdAt,lastUsed,payload) VALUES(?,?,?,?,?,?);",
                        [.text(UUID().uuidString.lowercased()), .text("x"), .integer(0),
                         .integer(Int64(Date().timeIntervalSince1970)),
                         .integer(Int64(Date().timeIntervalSince1970)), .text("text")])
                    throw SQLiteError("boom")
                }
                T.fail("transaction must rethrow")
            } catch let e as SQLiteError {
                T.expectEqual(e.message, "boom")
            } catch {
                T.fail("wrong error: \(error)")
            }
            T.expectEqual(try db.clipboard.count(), 0)
        }
    }

    T.run("sqlite value mapping covers bool/date/uuid/nil") {
        T.expectEqual(SQLiteValue.from(true), .integer(1))
        T.expectEqual(SQLiteValue.from(false), .integer(0))
        T.expectEqual(SQLiteValue.from(nil), .null)
        let id = UUID()
        T.expectEqual(SQLiteValue.from(id), .text(id.uuidString.lowercased()))
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        T.expectEqual(SQLiteValue.from(date), .integer(1_700_000_000))
    }

    // MARK: Clipboard

    T.run("clipboard round-trips all fields") {
        withDB { db in
            var item = ClipboardItem(text: "hello émoji 🚀", isPinned: true,
                                     payload: .image, fileRef: "clip-ab12cd34.png",
                                     sourceApp: "com.example.app")
            let id = item.id
            try db.clipboard.replaceAll([item])
            item.text = "mutated"
            let loaded = try db.clipboard.loadAll()
            T.expectEqual(loaded.count, 1)
            T.expectEqual(loaded.first?.id, id)
            T.expectEqual(loaded.first?.text, "hello émoji 🚀")
            T.expectEqual(loaded.first?.isPinned, true)
            T.expectEqual(loaded.first?.payload, .image)
            T.expectEqual(loaded.first?.fileRef, "clip-ab12cd34.png")
            T.expectEqual(loaded.first?.sourceApp, "com.example.app")
        }
    }

    T.run("clipboard tolerant-decodes unknown payload as text") {
        withDB { db in
            try db.clipboard.connection.run(
                "INSERT INTO clipboard_history(id,text,isPinned,createdAt,lastUsed,payload) VALUES(?,?,?,?,?,?);",
                [.text(UUID().uuidString.lowercased()), .text("x"), .integer(0),
                 .integer(Int64(Date().timeIntervalSince1970)),
                 .integer(Int64(Date().timeIntervalSince1970)), .text("hologram")])
            let loaded = try db.clipboard.loadAll()
            T.expectEqual(loaded.count, 1)
            T.expectEqual(loaded.first?.payload, .text)
        }
    }

    T.run("clipboard orders pins first then recency, limit applies") {
        withDB { db in
            let now = Date()
            let items = (0..<5).map { i in
                ClipboardItem(text: "item \(i)", isPinned: i == 3,
                              lastUsed: now.addingTimeInterval(Double(-i * 60)))
            }
            try db.clipboard.replaceAll(items)
            let loaded = try db.clipboard.loadAll()
            T.expectEqual(loaded.first?.text, "item 3")
            T.expectEqual(loaded.count, 5)
            let limited = try db.clipboard.loadAll(limit: 2)
            T.expectEqual(limited.count, 2)
            T.expectEqual(limited.first?.text, "item 3")
        }
    }

    T.run("clipboard clear empties, repeated saves replace") {
        withDB { db in
            try db.clipboard.replaceAll([ClipboardItem(text: "a")])
            try db.clipboard.replaceAll([ClipboardItem(text: "b")])
            T.expectEqual(try db.clipboard.loadAll().map(\.text), ["b"])
            try db.clipboard.clear()
            T.expectEqual(try db.clipboard.count(), 0)
        }
    }

    // MARK: Snippets / QR / compressor / rename

    T.run("snippets round-trip incl metadata + abbreviation") {
        withDB { db in
            let snip = Snippet(id: UUID(), title: "Greeting", type: .text,
                               content: "Hello", abbreviation: ";;hi",
                               metadata: SnippetMetadata(fileName: "a.txt", language: "en"),
                               createdAt: Date(timeIntervalSince1970: 1_700_000_001),
                               lastUsed: Date(timeIntervalSince1970: 1_700_000_010))
            try db.snippets.replaceAll([snip])
            let loaded = try db.snippets.loadAll()
            T.expectEqual(loaded.count, 1)
            T.expectEqual(loaded.first?.id, snip.id)
            T.expectEqual(loaded.first?.title, "Greeting")
            T.expectEqual(loaded.first?.abbreviation, ";;hi")
            T.expectEqual(loaded.first?.metadata.language, "en")
            T.expectEqual(loaded.first?.metadata.fileName, "a.txt")
            T.expectClose(loaded.first?.createdAt.timeIntervalSince1970 ?? 0, 1_700_000_001, accuracy: 1)
        }
    }

    T.run("qr round-trips title/content/blob") {
        withDB { db in
            let blob = Data([0, 1, 2, 3, 4, 5])
            try db.qr.replaceAll([QRCode(title: "Site", content: "https://example.com", qrImageData: blob)])
            let loaded = try db.qr.loadAll()
            T.expectEqual(loaded.count, 1)
            T.expectEqual(loaded.first?.title, "Site")
            T.expectEqual(loaded.first?.content, "https://example.com")
            T.expectEqual(loaded.first?.qrImageData, blob)
        }
    }

    T.run("compressor round-trips sizes + type") {
        withDB { db in
            try db.compressor.replaceAll([CompressedFile(
                title: "doc", originalFileName: "doc.pdf", originalFileSize: 1_000_000,
                compressedFileSize: 250_000, quality: 80, fileType: .pdf, filePath: "/tmp/doc_utilix_ab12.pdf")])
            let loaded = try db.compressor.loadAll()
            T.expectEqual(loaded.count, 1)
            T.expectEqual(loaded.first?.title, "doc")
            T.expectEqual(loaded.first?.originalFileSize, 1_000_000)
            T.expectEqual(loaded.first?.compressedFileSize, 250_000)
            T.expectEqual(loaded.first?.fileType, .pdf)
            T.expectEqual(loaded.first?.filePath, "/tmp/doc_utilix_ab12.pdf")
        }
    }

    T.run("rename round-trips pairs") {
        withDB { db in
            try db.rename.replaceAll([RenameBatch(ruleSummary: "r", pairs: [(old: "a", new: "b"), (old: "c", new: "d")])])
            let loaded = try db.rename.loadAll()
            T.expectEqual(loaded.count, 1)
            T.expectEqual(loaded.first?.ruleSummary, "r")
            T.expectEqual(loaded.first?.pairs, [["a", "b"], ["c", "d"]])
        }
    }

    // MARK: Chat

    T.run("chat round-trips sessions + both histories + image refs") {
        withDB { db in
            var session = ChatSession(id: "s1", title: "Test Chat")
            var user = SerializableChatMessage(role: "user", content: "hi")
            user.images = ["s1/ab12.jpg"]
            session.messages = [user]
            session.apiHistory = [
                SerializableChatMessage(role: "system", content: "prompt"),
                SerializableChatMessage(role: "user", content: "hi"),
                SerializableChatMessage(role: "assistant", content: "hello"),
            ]
            try db.chat.replaceAll([session])
            let loaded = try db.chat.loadAll()
            T.expectEqual(loaded.count, 1)
            T.expectEqual(loaded.first?.id, "s1")
            T.expectEqual(loaded.first?.title, "Test Chat")
            T.expectEqual(loaded.first?.apiHistory.count, 3)
            T.expectEqual(loaded.first?.messages.first?.content, "hi")
            T.expectEqual(loaded.first?.messages.first?.images, ["s1/ab12.jpg"])
        }
    }

    T.run("chat session cap applies newest-first") {
        withDB { db in
            let sessions = (0..<25).map { i in
                ChatSession(id: "s\(i)", title: "t\(i)")
            }
            try db.chat.replaceAll(sessions)
            // Repo stores all; MemoryManager trims to 20 on save path.
            // Direct repo check: loadAll(limitSessions:) honors the cap.
            let loaded = try db.chat.loadAll(limitSessions: 20)
            T.expectEqual(loaded.count, 20)
        }
    }

    T.run("chat meter SQL matches the real schema (title lives on sessions)") {
        // Regression: the meter once SUMmed LENGTH(title) over
        // chat_messages (no such column) → threw → metered zero forever
        // and the 25MB cap never tripped. Both statements must run clean
        // against the real schema and sum the right tables.
        withDB { db in
            var session = ChatSession(id: "s1", title: "12345")
            session.messages = [SerializableChatMessage(role: "user", content: "abcdef")]
            session.apiHistory = [SerializableChatMessage(role: "assistant", content: "gh")]
            try db.chat.replaceAll([session])
            let msgRows = try db.chat.connection.query(ChatStorageMeter.meterMessagesSQL)
            let sesRows = try db.chat.connection.query(ChatStorageMeter.meterSessionsSQL)
            T.expectEqual(msgRows.first?.int("n"), 8, "message bodies: 6 + 2")
            T.expectEqual(sesRows.first?.int("n"), 5, "session title")
        }
    }

    // MARK: Settings + notes

    T.run("settings round-trips mixed JSON values") {
        withDB { db in
            try db.settings.setAll(["enabled": true, "width": 260, "name": "utilix", "ratio": 1.5])
            let back = try db.settings.getAll()
            T.expectEqual(back["enabled"] as? Bool, true)
            T.expectEqual(back["width"] as? Int, 260)
            T.expectEqual(back["name"] as? String, "utilix")
        }
    }

    T.run("notes round-trip temp note + capture, remove one") {
        withDB { db in
            try db.notes.set(NotesSQLiteStore.tempNoteKey, body: "hello note")
            try db.notes.set(NotesSQLiteStore.lastCaptureKey, body: "ocr text")
            T.expectEqual(try db.notes.get(NotesSQLiteStore.tempNoteKey), "hello note")
            T.expectEqual(try db.notes.get(NotesSQLiteStore.lastCaptureKey), "ocr text")
            try db.notes.remove(NotesSQLiteStore.tempNoteKey)
            T.expectNil(try db.notes.get(NotesSQLiteStore.tempNoteKey))
            T.expectEqual(try db.notes.get(NotesSQLiteStore.lastCaptureKey), "ocr text")
        }
    }

    T.run("notes remove with quote in key is safe and bound") {
        // Regression: remove() used string interpolation (SQL injection
        // shape). Now bound, a hostile key deletes only itself.
        withDB { db in
            try db.notes.set("a'b", body: "x")
            try db.notes.set("ab", body: "y")
            try db.notes.remove("a'b")
            T.expectNil(try db.notes.get("a'b"))
            T.expectEqual(try db.notes.get("ab"), "y")
        }
    }

    // MARK: Isolation

    T.run("corrupt file recreates alone, others intact") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixS1c-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = SQLiteDatabase(baseDirectory: dir)
        try db.openAll()
        try db.snippets.replaceAll([Snippet(title: "keep", content: "me")])
        db.closeAll()
        // Corrupt ONLY the clipboard file with garbage bytes.
        try Data("not sqlite at all".utf8).write(to: dir.appendingPathComponent("db/clipboard.sqlite"))
        let db2 = SQLiteDatabase(baseDirectory: dir)
        try db2.openAll()
        defer { db2.closeAll() }
        T.expect(db2.recreatedStores.contains("clipboard"))
        T.expectFalse(db2.recreatedStores.contains("snippets"))
        T.expectEqual(try db2.snippets.loadAll().count, 1)
        T.expectEqual(try db2.clipboard.count(), 0)
    }

    T.run("parallel writes serialize without SQLITE_BUSY") {
        withDB { db in
            let group = DispatchGroup()
            var errors: [Error] = []
            let lock = NSLock()
            for i in 0..<20 {
                group.enter()
                DispatchQueue.global().async {
                    do {
                        try db.clipboard.replaceAll([ClipboardItem(text: "w\(i)")])
                    } catch {
                        lock.lock()
                        errors.append(error)
                        lock.unlock()
                    }
                    group.leave()
                }
            }
            group.wait()
            T.expect(errors.isEmpty, "parallel writes failed: \(errors.prefix(2))")
        }
    }

    T.run("first-boot wipe deletes legacy state, keeps Downloads backup") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixS1w-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Plant legacy state: JSON + payload + txt (settings.json gates the wipe).
        try? Data("{\"a\":1}".utf8).write(to: dir.appendingPathComponent("clipboard_history.json"))
        try? Data("{}".utf8).write(to: dir.appendingPathComponent("settings.json"))
        try? Data("my note".utf8).write(to: dir.appendingPathComponent("temp_note.txt"))
        try? Data("ocr".utf8).write(to: dir.appendingPathComponent("macvision_last.txt"))
        let payloads = dir.appendingPathComponent("clipboard_payloads")
        try? FileManager.default.createDirectory(at: payloads, withIntermediateDirectories: true)
        try? Data("img".utf8).write(to: payloads.appendingPathComponent("clip-ab12.png"))
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("Backups"), withIntermediateDirectories: true)
        T.expect(SQLiteFirstBootWipe.needsWipe(appSupportURL: dir))
        // Backup goes to an injected temp dir (never the real ~/Downloads:
        // homeDirectoryForCurrentUser ignores $HOME, so env-redirect tricks
        // leak files into the user's real Downloads folder).
        let fakeDownloads = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixS1dl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: fakeDownloads) }
        try? FileManager.default.createDirectory(at: fakeDownloads, withIntermediateDirectories: true)
        let backupURL = SQLiteFirstBootWipe.run(appSupportURL: dir, downloadsDirectory: fakeDownloads)
        T.expect(backupURL != nil, "backup written to injected dir")
        T.expect(backupURL?.deletingLastPathComponent().standardizedFileURL == fakeDownloads.standardizedFileURL,
                 "backup lands in injected dir, not ~/Downloads")
        T.expectFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("clipboard_history.json").path))
        T.expectFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("settings.json").path))
        T.expectFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("temp_note.txt").path))
        T.expectFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("macvision_last.txt").path))
        T.expectFalse(FileManager.default.fileExists(atPath: payloads.path))
        T.expectFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Backups").path))
        // After wipe + DB creation, no legacy state remains → no re-wipe.
        let db = SQLiteDatabase(baseDirectory: dir)
        try db.openAll()
        defer { db.closeAll() }
        T.expectFalse(SQLiteFirstBootWipe.needsWipe(appSupportURL: dir))
    }

    T.run("fresh dir without legacy JSON skips wipe") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixS1f-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        T.expectFalse(SQLiteFirstBootWipe.needsWipe(appSupportURL: dir))
    }

    T.run("memory manager attaches SQLite backend on open") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixS1m-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let manager = MemoryManager(baseDirectory: dir)
        T.expect(manager.usesSQLiteBackend)
        T.expect(manager.corruptStores.isEmpty)
        manager.saveClipboardHistory([ClipboardItem(text: "via strangler")])
        T.expectEqual(manager.loadClipboardHistory().map(\.text), ["via strangler"])
        manager.saveSettings(["k": "v"])
        T.expectEqual(manager.loadSettings()["k"] as? String, "v")
    }

    T.run("export v3 writes source sqlite, import v3 round-trips") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixS1e-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let manager = MemoryManager(baseDirectory: dir)
        T.expect(manager.usesSQLiteBackend)
        manager.saveClipboardHistory([ClipboardItem(text: "export me")])
        manager.saveSnippets([Snippet(title: "s", content: "c")])
        guard let url = manager.exportAllData() else {
            T.fail("export must succeed")
            return
        }
        defer { try? FileManager.default.removeItem(at: url) }
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            T.fail("export must be valid JSON")
            return
        }
        T.expectEqual(obj["formatVersion"] as? Int, 3)
        T.expectEqual(obj["source"] as? String, "sqlite")
        manager.saveClipboardHistory([])
        manager.saveSnippets([])
        let report = manager.importData(from: url)
        T.expectEqual(report.imported["clipboardHistory"], 1)
        T.expectEqual(report.imported["snippets"], 1)
        T.expectEqual(manager.loadClipboardHistory().map(\.text), ["export me"])
    }

    T.run("import still rejects unknown future versions") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixS1v-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let manager = MemoryManager(baseDirectory: dir)
        let url = dir.appendingPathComponent("bad.json")
        let payload: [String: Any] = ["formatVersion": 99, "clipboardHistory": []]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
            T.fail("fixture must encode")
            return
        }
        try? data.write(to: url)
        let report = manager.importData(from: url)
        T.expectEqual(report.imported.count, 0)
    }
}
#endif
