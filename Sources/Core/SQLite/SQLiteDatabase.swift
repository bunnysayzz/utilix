import Foundation

// MARK: - SQLiteDatabase (S1: owns db/ dir + all 10 per-domain stores)
//
// Single owner of the db/ directory. Each store file opens independently:
// a corrupt file deletes + recreates ALONE (isolation requirement).
// `resetAllData()` wipes every sqlite file (-wal/-shm too); callers then
// re-open fresh. No JSON knowledge here, repos map models ⇄ rows.

final class SQLiteDatabase {
    static let dbDirectoryName = "db"

    let directory: URL
    private(set) var clipboard: ClipboardSQLiteStore!
    private(set) var snippets: SnippetSQLiteStore!
    private(set) var qr: QRSQLiteStore!
    private(set) var compressor: CompressorSQLiteStore!
    private(set) var rename: RenameSQLiteStore!
    private(set) var chat: ChatSQLiteStore!
    private(set) var settings: SettingsSQLiteStore!
    private(set) var notes: NotesSQLiteStore!
    private(set) var secrets: SecretsSQLiteStore!
    private(set) var customSites: CustomSitesSQLiteStore!

    /// Files that failed integrity and were recreated empty this open.
    /// (Per-file replacement for MemoryManager.corruptStores.)
    private(set) var recreatedStores: Set<String> = []

    init(baseDirectory: URL) {
        self.directory = baseDirectory.appendingPathComponent(Self.dbDirectoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.clipboard = ClipboardSQLiteStore(directory: directory)
        self.snippets = SnippetSQLiteStore(directory: directory)
        self.qr = QRSQLiteStore(directory: directory)
        self.compressor = CompressorSQLiteStore(directory: directory)
        self.rename = RenameSQLiteStore(directory: directory)
        self.chat = ChatSQLiteStore(directory: directory)
        self.settings = SettingsSQLiteStore(directory: directory)
        self.notes = NotesSQLiteStore(directory: directory)
        self.secrets = SecretsSQLiteStore(directory: directory)
        self.customSites = CustomSitesSQLiteStore(directory: directory)
    }

    /// Opens all 10 files. A corrupt file recreates alone and records its
    /// name in recreatedStores; future-version errors propagate (loud).
    func openAll() throws {
        recreatedStores = []
        let stores: [(String, SQLiteStore)] = [
            ("clipboard", clipboard), ("snippets", snippets), ("qr", qr),
            ("compressor", compressor), ("rename", rename), ("chat", chat),
            ("settings", settings), ("notes", notes), ("secrets", secrets),
            ("customsites", customSites),
        ]
        for (name, store) in stores {
            do {
                try store.open()
            } catch {
                if case SQLiteStoreError.futureVersion = error {
                    throw error
                }
                // Corrupt (or any open failure): this file alone recreates.
                try recreate(store: store)
                recreatedStores.insert(name)
            }
        }
    }

    func closeAll() {
        for store in [clipboard, snippets, qr, compressor, rename, chat, settings, notes, secrets, customSites] as [SQLiteStore?] {
            store?.close()
        }
    }

    /// Deletes one store file (+ -wal/-shm) and re-opens it fresh.
    func recreate(store: SQLiteStore) throws {
        store.close()
        let base = directory.appendingPathComponent(store.fileName)
        for suffix in ["", "-wal", "-shm"] {
            let url = URL(fileURLWithPath: base.path + suffix)
            try? FileManager.default.removeItem(at: url)
        }
        try store.open()
    }

    /// Wipes every sqlite file (-wal/-shm too). Caller re-opens after.
    func resetAllData() {
        closeAll()
        for file in SQLiteSchema.files.keys {
            let base = directory.appendingPathComponent(file)
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: URL(fileURLWithPath: base.path + suffix))
            }
        }
        recreatedStores = []
    }
}
