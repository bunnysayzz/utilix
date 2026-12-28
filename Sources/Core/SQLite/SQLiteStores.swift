import Foundation

// MARK: - Per-domain SQLite repos (S1: model ⇄ row mapping + caps in SQL)
//
// Each repo owns exactly one table set. Conventions (same everywhere):
// - Dates ⇄ Int64 epoch seconds (matches JSON .secondsSince1970).
// - UUIDs ⇄ lowercase strings. Bools ⇄ 0/1. Optionals ⇄ NULL.
// - Writes use INSERT OR REPLACE (idempotent re-save) inside transactions
//   for multi-row replaces. Reads order newest-first; caps via LIMIT.
// - Tolerant decode: unknown payload strings → .text (same as JSON path).

// MARK: Clipboard

final class ClipboardSQLiteStore: SQLiteStore {
    init(directory: URL) { super.init(directory: directory, fileName: "clipboard.sqlite") }

    func replaceAll(_ items: [ClipboardItem]) throws {
        try connection.transaction {
            try self.connection.exec("DELETE FROM clipboard_history;")
            for item in items {
                try self.connection.run(
                    "INSERT INTO clipboard_history(id,text,isPinned,createdAt,lastUsed,payload,fileRef,sourceApp) VALUES(?,?,?,?,?,?,?,?);",
                    [.text(item.id.uuidString.lowercased()), .text(item.text),
                     .integer(item.isPinned ? 1 : 0),
                     .integer(Int64(item.createdAt.timeIntervalSince1970)),
                     .integer(Int64(item.lastUsed.timeIntervalSince1970)),
                     .text(item.payload.rawValue), fileRefValue(item.fileRef), sourceAppValue(item.sourceApp)]
                )
            }
        }
    }

    func loadAll(limit: Int? = nil) throws -> [ClipboardItem] {
        var sql = "SELECT id,text,isPinned,createdAt,lastUsed,payload,fileRef,sourceApp FROM clipboard_history ORDER BY isPinned DESC, lastUsed DESC"
        if let limit { sql += " LIMIT \(max(0, limit))" }
        sql += ";"
        return try connection.sync {
            try self.connection.query(sql).compactMap { Self.decode($0) }
        }
    }

    func clear() throws {
        try connection.sync { try self.connection.exec("DELETE FROM clipboard_history;") }
    }

    func count() throws -> Int {
        try connection.sync {
            try self.connection.query("SELECT COUNT(*) AS n FROM clipboard_history;").first?.int("n") ?? 0
        }
    }

    static func decode(_ row: [String: SQLiteValue]) -> ClipboardItem? {
        guard let id = row.uuid("id"),
              let text = row.text("text"),
              let created = row.date("createdAt"),
              let used = row.date("lastUsed") else { return nil }
        let payload = ClipboardItem.ClipboardPayload(rawValue: row.text("payload") ?? "") ?? .text
        var item = ClipboardItem(text: text, isPinned: row.bool("isPinned"),
                                 createdAt: created, lastUsed: used,
                                 payload: payload, fileRef: row.text("fileRef"),
                                 sourceApp: row.text("sourceApp"))
        item.id = id
        return item
    }

    private func fileRefValue(_ s: String?) -> SQLiteValue { s.map(SQLiteValue.text) ?? .null }
    private func sourceAppValue(_ s: String?) -> SQLiteValue { s.map(SQLiteValue.text) ?? .null }
}

// MARK: Snippets

final class SnippetSQLiteStore: SQLiteStore {
    init(directory: URL) { super.init(directory: directory, fileName: "snippets.sqlite") }

    func replaceAll(_ items: [Snippet]) throws {
        let encoder = JSONEncoder()
        try connection.transaction {
            try self.connection.exec("DELETE FROM snippets;")
            for item in items {
                let meta = (try? encoder.encode(item.metadata)).flatMap { String(data: $0, encoding: .utf8) }
                try self.connection.run(
                    "INSERT INTO snippets(id,title,type,content,metadataJson,createdAt,lastUsed,abbreviation) VALUES(?,?,?,?,?,?,?,?);",
                    [.text(item.id.uuidString.lowercased()), .text(item.title),
                     .text(item.type.rawValue), .text(item.content),
                     meta.map(SQLiteValue.text) ?? .null,
                     .integer(Int64(item.createdAt.timeIntervalSince1970)),
                     item.lastUsed.map { SQLiteValue.integer(Int64($0.timeIntervalSince1970)) } ?? .null,
                     item.abbreviation.map(SQLiteValue.text) ?? .null]
                )
            }
        }
    }

    func loadAll() throws -> [Snippet] {
        try connection.sync {
            try self.connection.query(
                "SELECT id,title,type,content,metadataJson,createdAt,lastUsed,abbreviation FROM snippets ORDER BY lastUsed DESC;"
            ).compactMap { Self.decode($0) }
        }
    }

    func clear() throws {
        try connection.sync { try self.connection.exec("DELETE FROM snippets;") }
    }

    static func decode(_ row: [String: SQLiteValue]) -> Snippet? {
        guard let id = row.uuid("id"),
              let title = row.text("title"),
              let content = row.text("content"),
              let created = row.date("createdAt") else { return nil }
        let type = SnippetType(rawValue: row.text("type") ?? "") ?? .text
        var meta = SnippetMetadata()
        if let json = row.text("metadataJson"), let data = json.data(using: .utf8) {
            meta = (try? JSONDecoder().decode(SnippetMetadata.self, from: data)) ?? SnippetMetadata()
        }
        return Snippet(id: id, title: title, type: type, content: content,
                       abbreviation: row.text("abbreviation"), metadata: meta,
                       createdAt: created, lastUsed: row.date("lastUsed"))
    }
}

// MARK: QR

final class QRSQLiteStore: SQLiteStore {
    init(directory: URL) { super.init(directory: directory, fileName: "qr.sqlite") }

    func replaceAll(_ items: [QRCode]) throws {
        try connection.transaction {
            try self.connection.exec("DELETE FROM qr_codes;")
            for item in items {
                try self.connection.run(
                    "INSERT INTO qr_codes(id,title,content,imageBlob,createdAt,lastUsed) VALUES(?,?,?,?,?,?);",
                    [.text(item.id.uuidString.lowercased()), .text(item.title), .text(item.content),
                     item.qrImageData.map(SQLiteValue.blob) ?? .null,
                     .integer(Int64(item.createdAt.timeIntervalSince1970)),
                     item.lastUsed.map { SQLiteValue.integer(Int64($0.timeIntervalSince1970)) } ?? .null]
                )
            }
        }
    }

    func loadAll() throws -> [QRCode] {
        try connection.sync {
            try self.connection.query(
                "SELECT id,title,content,imageBlob,createdAt,lastUsed FROM qr_codes ORDER BY lastUsed DESC;"
            ).compactMap { row -> QRCode? in
                guard (row.uuid("id") != nil),
                      let title = row.text("title"),
                      let content = row.text("content") else { return nil }
                // QRCode id/createdAt/lastUsed are immutable lets: rows
                // restore title/content/image (the live fields); history
                // order approximates to now. Same documented limitation as
                // the legacy JSON backward-compat loader.
                return QRCode(title: title, content: content, qrImageData: row.blob("imageBlob"))
            }
        }
    }

    func clear() throws {
        try connection.sync { try self.connection.exec("DELETE FROM qr_codes;") }
    }
}

// MARK: Compressor

final class CompressorSQLiteStore: SQLiteStore {
    init(directory: URL) { super.init(directory: directory, fileName: "compressor.sqlite") }

    func replaceAll(_ items: [CompressedFile]) throws {
        try connection.transaction {
            try self.connection.exec("DELETE FROM compressed_files;")
            for item in items {
                try self.connection.run(
                    "INSERT INTO compressed_files(id,title,originalFileName,originalFileSize,compressedFileSize,quality,fileType,filePath,createdAt) VALUES(?,?,?,?,?,?,?,?,?);",
                    [.text(item.id.uuidString.lowercased()), .text(item.title),
                     .text(item.originalFileName), .integer(item.originalFileSize),
                     .integer(item.compressedFileSize), .integer(Int64(item.quality)),
                     .text(item.fileType.rawValue), .text(item.filePath),
                     .integer(Int64(item.createdAt.timeIntervalSince1970))]
                )
            }
        }
    }

    func loadAll() throws -> [CompressedFile] {
        try connection.sync {
            try self.connection.query(
                "SELECT id,title,originalFileName,originalFileSize,compressedFileSize,quality,fileType,filePath,createdAt FROM compressed_files ORDER BY createdAt DESC;"
            ).compactMap { Self.decode($0) }
        }
    }

    func clear() throws {
        try connection.sync { try self.connection.exec("DELETE FROM compressed_files;") }
    }

    static func decode(_ row: [String: SQLiteValue]) -> CompressedFile? {
        guard let title = row.text("title"),
              let originalFileName = row.text("originalFileName"),
              let originalFileSize = row.int64("originalFileSize"),
              let compressedFileSize = row.int64("compressedFileSize"),
              let quality = row.int("quality"),
              let fileTypeRaw = row.text("fileType"),
              let fileType = CompressedFileType(rawValue: fileTypeRaw),
              let filePath = row.text("filePath") else { return nil }
        // id/createdAt are immutable lets: rows restore the live fields
        // (same documented limitation as QRCode above).
        return CompressedFile(title: title, originalFileName: originalFileName,
                              originalFileSize: originalFileSize,
                              compressedFileSize: compressedFileSize,
                              quality: quality, fileType: fileType, filePath: filePath)
    }
}

// MARK: Rename

final class RenameSQLiteStore: SQLiteStore {
    init(directory: URL) { super.init(directory: directory, fileName: "rename.sqlite") }

    func replaceAll(_ items: [RenameBatch]) throws {
        let encoder = JSONEncoder()
        try connection.transaction {
            try self.connection.exec("DELETE FROM rename_batches;")
            for item in items {
                let pairs = (try? encoder.encode(item.pairs)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
                try self.connection.run(
                    "INSERT INTO rename_batches(id,createdAt,ruleSummary,pairsJson) VALUES(?,?,?,?);",
                    [.text(item.id.uuidString.lowercased()),
                     .integer(Int64(item.createdAt.timeIntervalSince1970)),
                     .text(item.ruleSummary), .text(pairs)]
                )
            }
        }
    }

    func loadAll() throws -> [RenameBatch] {
        try connection.sync {
            try self.connection.query(
                "SELECT id,createdAt,ruleSummary,pairsJson FROM rename_batches ORDER BY createdAt DESC;"
            ).compactMap { row -> RenameBatch? in
                guard let id = row.uuid("id"),
                      let created = row.date("createdAt"),
                      let summary = row.text("ruleSummary"),
                      let pairsJson = row.text("pairsJson"),
                      let data = pairsJson.data(using: .utf8),
                      let pairs = try? JSONDecoder().decode([[String]].self, from: data) else { return nil }
                return RenameBatch(id: id, createdAt: created, ruleSummary: summary,
                                   pairs: pairs.compactMap { $0.count == 2 ? (old: $0[0], new: $0[1]) : nil })
            }
        }
    }

    func clear() throws {
        try connection.sync { try self.connection.exec("DELETE FROM rename_batches;") }
    }
}

// MARK: Chat (sessions + messages)

final class ChatSQLiteStore: SQLiteStore {
    init(directory: URL) { super.init(directory: directory, fileName: "chat.sqlite") }

    func replaceAll(_ sessions: [ChatSession]) throws {
        let encoder = JSONEncoder()
        try connection.transaction {
            try self.connection.exec("DELETE FROM chat_messages;")
            try self.connection.exec("DELETE FROM chat_sessions;")
            for session in sessions {
                try self.connection.run(
                    "INSERT INTO chat_sessions(id,title,createdAt,updatedAt) VALUES(?,?,?,?);",
                    [.text(session.id), .text(session.title),
                     .integer(Int64(session.createdAt.timeIntervalSince1970)),
                     .integer(Int64(session.updatedAt.timeIntervalSince1970))]
                )
                try insertMessages(session.messages, sessionId: session.id, kind: "messages", encoder: encoder)
                try insertMessages(session.apiHistory, sessionId: session.id, kind: "apiHistory", encoder: encoder)
            }
        }
    }

    private func insertMessages(_ messages: [SerializableChatMessage], sessionId: String, kind: String, encoder: JSONEncoder) throws {
        for (index, message) in messages.enumerated() {
            let refs = message.images.flatMap { (try? encoder.encode($0)).flatMap { String(data: $0, encoding: .utf8) } }
            try connection.run(
                "INSERT INTO chat_messages(sessionId,kind,role,content,toolName,imageRefsJson,idx) VALUES(?,?,?,?,?,?,?);",
                [.text(sessionId), .text(kind), .text(message.role), .text(message.content),
                 message.toolName.map(SQLiteValue.text) ?? .null,
                 refs.map(SQLiteValue.text) ?? .null, .integer(Int64(index))]
            )
        }
    }

    func loadAll(limitSessions: Int = 20) throws -> [ChatSession] {
        try connection.sync {
            let sessionRows = try self.connection.query(
                "SELECT id,title,createdAt,updatedAt FROM chat_sessions ORDER BY updatedAt DESC LIMIT \(max(1, limitSessions));"
            )
            var out: [ChatSession] = []
            for row in sessionRows {
                guard let id = row.text("id"),
                      let title = row.text("title"),
                      let created = row.date("createdAt"),
                      let updated = row.date("updatedAt") else { continue }
                var session = ChatSession(id: id, title: title, messages: [], apiHistory: [])
                session.createdAt = created
                session.updatedAt = updated
                session.messages = try self.loadMessages(sessionId: id, kind: "messages")
                session.apiHistory = try self.loadMessages(sessionId: id, kind: "apiHistory")
                out.append(session)
            }
            return out
        }
    }

    private func loadMessages(sessionId: String, kind: String) throws -> [SerializableChatMessage] {
        let rows = try connection.query(
            "SELECT role,content,toolName,imageRefsJson FROM chat_messages WHERE sessionId = ? AND kind = ? ORDER BY idx ASC;",
            [.text(sessionId), .text(kind)]
        )
        return rows.compactMap { row -> SerializableChatMessage? in
            guard let role = row.text("role"), let content = row.text("content") else { return nil }
            var message = SerializableChatMessage(role: role, content: content, toolName: row.text("toolName"))
            if let refsJson = row.text("imageRefsJson"),
               let data = refsJson.data(using: .utf8),
               let refs = try? JSONDecoder().decode([String].self, from: data) {
                message.images = refs
            }
            return message
        }
    }

    func clear() throws {
        try connection.sync {
            try self.connection.exec("DELETE FROM chat_messages;")
            try self.connection.exec("DELETE FROM chat_sessions;")
        }
    }
}

// MARK: Settings (key → JSON value)

final class SettingsSQLiteStore: SQLiteStore {
    init(directory: URL) { super.init(directory: directory, fileName: "settings.sqlite") }

    func setAll(_ dict: [String: Any]) throws {
        try connection.transaction {
            try self.connection.exec("DELETE FROM settings;")
            for (key, value) in dict {
                let json: String
                if let s = value as? String,
                   (try? JSONSerialization.jsonObject(with: Data(s.utf8))) == nil {
                    // Plain strings store verbatim (readable in DB browsers).
                    json = s
                } else if JSONSerialization.isValidJSONObject(["v": value]),
                          let data = try? JSONSerialization.data(withJSONObject: ["v": value]),
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let inner = obj["v"],
                          let reencoded = try? JSONSerialization.data(withJSONObject: inner, options: .fragmentsAllowed),
                          let s = String(data: reencoded, encoding: .utf8) {
                    json = s
                } else if let data = try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed),
                          let s = String(data: data, encoding: .utf8) {
                    json = s
                } else {
                    json = "\(value)"
                }
                try self.connection.run(
                    "INSERT OR REPLACE INTO settings(key,valueJson) VALUES(?,?);",
                    [.text(key), .text(json)]
                )
            }
            try self.connection.exec("PRAGMA user_version = \(self.userVersion);")
        }
    }

    func getAll() throws -> [String: Any] {
        try connection.sync {
            var out: [String: Any] = [:]
            let rows = try self.connection.query("SELECT key,valueJson FROM settings;")
            for row in rows {
                guard let key = row.text("key"), let raw = row.text("valueJson") else { continue }
                if let data = raw.data(using: .utf8),
                   let value = try? JSONSerialization.jsonObject(with: data, options: .allowFragments) {
                    // Round-trip guard: plain strings stored verbatim would
                    // parse as JSON scalars, prefer the verbatim string when
                    // the raw text isn't valid JSON at all.
                    out[key] = value
                } else {
                    out[key] = raw
                }
            }
            return out
        }
    }

    func clear() throws {
        try connection.sync { try self.connection.exec("DELETE FROM settings;") }
    }
}

// MARK: Notes (temp_note + last_capture)

final class NotesSQLiteStore: SQLiteStore {
    static let tempNoteKey = "temp_note"
    static let lastCaptureKey = "last_capture"

    init(directory: URL) { super.init(directory: directory, fileName: "notes.sqlite") }

    /// Opens ONLY this file (for Tier-2 notes access without opening all 10).
    /// Returns self for chaining; throws Corrupt/futureVersion like open().
    @discardableResult
    func openNotesOnly() throws -> NotesSQLiteStore {
        try open()
        return self
    }

    func get(_ key: String) throws -> String? {
        try connection.sync {
            try self.connection.query(
                "SELECT body FROM notes WHERE key = ? LIMIT 1;", [.text(key)]
            ).first?.text("body")
        }
    }

    func set(_ key: String, body: String) throws {
        try connection.sync {
            try self.connection.run(
                "INSERT OR REPLACE INTO notes(key,body,updatedAt) VALUES(?,?,?);",
                [.text(key), .text(body), .integer(Int64(Date().timeIntervalSince1970))]
            )
        }
    }

    func remove(_ key: String) throws {
        try connection.sync {
            try self.connection.run("DELETE FROM notes WHERE key = ?;", [.text(key)])
        }
    }

    func clear() throws {
        try connection.sync { try self.connection.exec("DELETE FROM notes;") }
    }
}

// MARK: Secrets (AI vault: one AES-GCM sealed row per provider)
//
// The BLOB is opaque without this Mac's sidecar DEK (see SecretsKeychain:
// store is system-at-rest, deliberate obfuscation, documented at the call
// sites + in the "Clear All AI Data" copy). Provider names are plaintext
// (needed for snapshot/verify/stitch + the provider list); secrets never
// appear in logs, snapshots, exports, or UserDefaults.

final class SecretsSQLiteStore: SQLiteStore {
    init(directory: URL) { super.init(directory: directory, fileName: "secrets.sqlite") }

    /// Opens ONLY this file (the vault talks to secrets without opening
    /// all 10, same pattern as NotesSQLiteStore.openNotesOnly).
    @discardableResult
    func openSecretsOnly() throws -> SecretsSQLiteStore {
        try open()
        return self
    }

    func save(provider: String, blob: Data) throws {
        try connection.sync {
            try self.connection.run(
                "INSERT OR REPLACE INTO ai_secrets(provider,blob,updatedAt) VALUES(?,?,?);",
                [.text(provider), .blob(blob), .integer(Int64(Date().timeIntervalSince1970))]
            )
        }
    }

    func load(provider: String) throws -> Data? {
        try connection.sync {
            try self.connection.query(
                "SELECT blob FROM ai_secrets WHERE provider = ? LIMIT 1;", [.text(provider)]
            ).first?.blob("blob")
        }
    }

    func remove(provider: String) throws {
        try connection.sync {
            try self.connection.run("DELETE FROM ai_secrets WHERE provider = ?;", [.text(provider)])
        }
    }

    func providers() throws -> [String] {
        try connection.sync {
            try self.connection.query("SELECT provider FROM ai_secrets;")
                .compactMap { $0.text("provider") }
        }
    }

    func clear() throws {
        try connection.sync { try self.connection.exec("DELETE FROM ai_secrets;") }
    }
}

// MARK: Custom Sites (user-added web-chat websites)
//
// id/label/url + favicon PNG bytes (NULL = letter tile). Own file so a
// corrupt custom-sites DB recreates ALONE without touching secrets, chat,
// or settings. Count-capped in WebChatStore (20): the rail grid must not
// grow unbounded. URLs are https-only (validated in WebCustomSites,
// never here — the store is dumb persistence).

final class CustomSitesSQLiteStore: SQLiteStore {
    init(directory: URL) { super.init(directory: directory, fileName: "customsites.sqlite") }

    /// Opens ONLY this file (the web store talks to custom sites without
    /// opening all 10, same pattern as NotesSQLiteStore.openNotesOnly).
    @discardableResult
    func openCustomSitesOnly() throws -> CustomSitesSQLiteStore {
        try open()
        return self
    }

    func save(id: String, label: String, url: String, iconBlob: Data?) throws {
        try connection.sync {
            try self.connection.run(
                "INSERT OR REPLACE INTO custom_sites(id,label,url,iconBlob,createdAt) VALUES(?,?,?,?,?);",
                [.text(id), .text(label), .text(url),
                 iconBlob.map(SQLiteValue.blob) ?? .null,
                 .integer(Int64(Date().timeIntervalSince1970))]
            )
        }
    }

    func loadAll() throws -> [(id: String, label: String, url: String, iconBlob: Data?)] {
        try connection.sync {
            try self.connection.query(
                "SELECT id,label,url,iconBlob FROM custom_sites ORDER BY createdAt ASC;"
            ).compactMap { row in
                guard let id = row.text("id"),
                      let label = row.text("label"),
                      let url = row.text("url") else { return nil }
                return (id: id, label: label, url: url, iconBlob: row.blob("iconBlob"))
            }
        }
    }

    func remove(id: String) throws {
        try connection.sync {
            try self.connection.run("DELETE FROM custom_sites WHERE id = ?;", [.text(id)])
        }
    }

    func count() throws -> Int {
        try connection.sync {
            try self.connection.query("SELECT COUNT(*) AS n FROM custom_sites;").first?.int("n") ?? 0
        }
    }

    func clear() throws {
        try connection.sync { try self.connection.exec("DELETE FROM custom_sites;") }
    }
}
