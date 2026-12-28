import Foundation

// MARK: - SQLite schema v1 (per-domain files, FTS-ready)
//
// One file per bounded context under db/ (isolation: one corrupt file
// recreates alone, never takes the rest down). Columns mirror the current
// model fields exactly (same names where SQLite allows) so the strangler
// keeps MemoryManager's signatures. FTS5 tables are DEFINED but not
// queried in v1 (schema-ready per plan; current in-memory filtering stays).

enum SQLiteSchema {
    static let userVersion = 1

    /// File name → DDL statements (CREATE TABLE IF NOT EXISTS + indexes).
    /// Applied in filename order by each store on open.
    static let files: [String: [String]] = [
        "clipboard.sqlite": [
            """
            CREATE TABLE IF NOT EXISTS clipboard_history(
                id TEXT PRIMARY KEY,
                text TEXT NOT NULL,
                isPinned INTEGER NOT NULL DEFAULT 0,
                createdAt INTEGER NOT NULL,
                lastUsed INTEGER NOT NULL,
                payload TEXT NOT NULL DEFAULT 'text',
                fileRef TEXT,
                sourceApp TEXT
            );
            """,
            "CREATE INDEX IF NOT EXISTS idx_clipboard_recency ON clipboard_history(isPinned DESC, lastUsed DESC);",
            "CREATE INDEX IF NOT EXISTS idx_clipboard_used ON clipboard_history(lastUsed DESC);",
            // FTS5 (v1: schema-ready only, queries cut over later with tests).
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS clipboard_fts USING fts5(
                text, content='clipboard_history', content_rowid='rowid'
            );
            """,
        ],
        "snippets.sqlite": [
            """
            CREATE TABLE IF NOT EXISTS snippets(
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                type TEXT NOT NULL DEFAULT 'text',
                content TEXT NOT NULL,
                metadataJson TEXT,
                createdAt INTEGER NOT NULL,
                lastUsed INTEGER,
                abbreviation TEXT
            );
            """,
            "CREATE INDEX IF NOT EXISTS idx_snippets_used ON snippets(lastUsed DESC);",
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS snippets_fts USING fts5(
                title, content, content='snippets', content_rowid='rowid'
            );
            """,
        ],
        "qr.sqlite": [
            """
            CREATE TABLE IF NOT EXISTS qr_codes(
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                content TEXT NOT NULL,
                imageBlob BLOB,
                createdAt INTEGER NOT NULL,
                lastUsed INTEGER
            );
            """,
        ],
        "compressor.sqlite": [
            """
            CREATE TABLE IF NOT EXISTS compressed_files(
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                originalFileName TEXT NOT NULL,
                originalFileSize INTEGER NOT NULL,
                compressedFileSize INTEGER NOT NULL,
                quality INTEGER NOT NULL,
                fileType TEXT NOT NULL,
                filePath TEXT NOT NULL,
                createdAt INTEGER NOT NULL
            );
            """,
        ],
        "rename.sqlite": [
            """
            CREATE TABLE IF NOT EXISTS rename_batches(
                id TEXT PRIMARY KEY,
                createdAt INTEGER NOT NULL,
                ruleSummary TEXT NOT NULL,
                pairsJson TEXT NOT NULL
            );
            """,
        ],
        "chat.sqlite": [
            """
            CREATE TABLE IF NOT EXISTS chat_sessions(
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                createdAt INTEGER NOT NULL,
                updatedAt INTEGER NOT NULL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS chat_messages(
                sessionId TEXT NOT NULL REFERENCES chat_sessions(id) ON DELETE CASCADE,
                kind TEXT NOT NULL,
                role TEXT NOT NULL,
                content TEXT NOT NULL,
                toolName TEXT,
                imageRefsJson TEXT,
                idx INTEGER NOT NULL,
                PRIMARY KEY(sessionId, kind, idx)
            );
            """,
            "CREATE INDEX IF NOT EXISTS idx_chat_sessions_updated ON chat_sessions(updatedAt DESC);",
        ],
        "settings.sqlite": [
            """
            CREATE TABLE IF NOT EXISTS settings(
                key TEXT PRIMARY KEY,
                valueJson TEXT NOT NULL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS meta(
                key TEXT PRIMARY KEY,
                value INTEGER NOT NULL
            );
            """,
        ],
        "notes.sqlite": [
            """
            CREATE TABLE IF NOT EXISTS notes(
                key TEXT PRIMARY KEY,
                body TEXT NOT NULL,
                updatedAt INTEGER NOT NULL
            );
            """,
        ],
        // Secrets vault (full-DB model): one row per provider, the BLOB is
        // an AES-GCM sealed box (nonce‖ciphertext‖tag, see SecretSealedBox).
        // Per-domain isolation like every other file: a corrupt secrets DB
        // recreates ALONE and the user re-adds keys (missing-row state, never
        // a blank "empty vault" mystery). No key material in UserDefaults.
        "secrets.sqlite": [
            """
            CREATE TABLE IF NOT EXISTS ai_secrets(
                provider TEXT PRIMARY KEY,
                blob BLOB NOT NULL,
                updatedAt INTEGER NOT NULL
            );
            """,
        ],
        // Custom web-chat sites (user-added provider websites, Phase B):
        // id/label/url + favicon PNG bytes (NULL = letter tile). Own file
        // so a corrupt custom-sites DB recreates ALONE without touching
        // secrets, chat, or settings. Count-capped in the store (20).
        "customsites.sqlite": [
            """
            CREATE TABLE IF NOT EXISTS custom_sites(
                id TEXT PRIMARY KEY,
                label TEXT NOT NULL,
                url TEXT NOT NULL,
                iconBlob BLOB,
                createdAt INTEGER NOT NULL
            );
            """,
        ],
    ]
}
