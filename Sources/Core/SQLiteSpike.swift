import Foundation
import SQLite3

// MARK: - S0 spike: raw sqlite3 link + open/close/WAL smoke
//
// Answers ONE question before the migration starts: does
// `.linkedLibrary("sqlite3")` + `import SQLite3` work under swift-tools 5.9,
// macOS 13 floor, CLT-only builds (no Xcode)? If this file compiles, links,
// and the S0 tests pass, the engine choice is proven and S1 can build the
// real wrapper on top. Temporary: replaced by Sources/Core/SQLite/ in S1.
enum SQLiteSpike {
    /// Opens (creating) a database at `url`, enables WAL, writes one row,
    /// reads it back, closes. Returns the read-back value or throws.
    static func roundTrip(at url: URL) throws -> String {
        var db: OpaquePointer?
        defer { if db != nil { sqlite3_close(db) } }
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else {
            throw SpikeError.openFailed
        }
        try exec(db, "PRAGMA journal_mode=WAL;")
        try exec(db, "CREATE TABLE IF NOT EXISTS spike(id INTEGER PRIMARY KEY, value TEXT NOT NULL);")
        try exec(db, "INSERT INTO spike(value) VALUES('hello-sqlite');")
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT value FROM spike LIMIT 1;", -1, &stmt, nil) == SQLITE_OK else {
            throw SpikeError.prepareFailed
        }
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let cstr = sqlite3_column_text(stmt, 0) else {
            throw SpikeError.noRow
        }
        return String(cString: cstr)
    }

    private static func exec(_ db: OpaquePointer, _ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        defer { sqlite3_free(err) }
        guard sqlite3_exec(db, sql, nil, nil, &err) == SQLITE_OK else {
            throw SpikeError.execFailed(String(cString: err ?? UnsafeMutablePointer(mutating: ("?" as NSString).utf8String!)))
        }
    }

    enum SpikeError: Error {
        case openFailed
        case prepareFailed
        case noRow
        case execFailed(String)
    }
}
