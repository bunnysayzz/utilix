import Foundation

// MARK: - SQLiteStore base (S1: shared open/integrity/version per file)
//
// Every per-domain store owns ONE SQLiteConnection + its DDL from
// SQLiteSchema. Open contract (same for all 10 files):
//   1. open() (creates parents + WAL/NORMAL/FK/timeout)
//   2. PRAGMA user_version → if 0, apply DDL + set 1; if > current, throw
//      (future downgrade guard, fail loudly, never silently misread)
//   3. PRAGMA quick_check → must start with "ok", else throw Corrupt
// Callers (SQLiteDatabase) catch Corrupt → delete file → recreate fresh.
// One store never touches another store's file.

enum SQLiteStoreError: Error, Equatable {
    case corrupt(String)
    case futureVersion(Int)
    case notOpen
}

class SQLiteStore {
    let connection: SQLiteConnection
    let fileName: String
    var userVersion: Int { SQLiteSchema.userVersion }

    init(directory: URL, fileName: String) {
        self.fileName = fileName
        self.connection = SQLiteConnection(
            path: directory.appendingPathComponent(fileName).path,
            label: "utilix.sqlite.\(fileName)"
        )
    }

    /// Opens + migrates (v0 → v1) + integrity-checks. Throws Corrupt (caller
    /// recreates this file only) or futureVersion.
    func open() throws {
        try connection.open()
        let version = try connection.sync {
            try self.connection.query("PRAGMA user_version;").first?.int("user_version") ?? 0
        }
        if version > userVersion {
            throw SQLiteStoreError.futureVersion(version)
        }
        if version == 0 {
            try connection.sync {
                for ddl in SQLiteSchema.files[fileName] ?? [] {
                    try self.connection.exec(ddl)
                }
                try self.connection.exec("PRAGMA user_version = \(self.userVersion);")
            }
        }
        let check = try connection.sync {
            try self.connection.query("PRAGMA quick_check;")
        }
        let first = check.first?.text("quick_check") ?? ""
        guard first.lowercased() == "ok" else {
            throw SQLiteStoreError.corrupt(first)
        }
    }

    func close() {
        connection.close()
    }
}
