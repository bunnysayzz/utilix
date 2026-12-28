import Foundation
import SQLite3

// MARK: - SQLiteConnection (S1: raw sqlite3 wrapper, zero dependencies)
//
// One serial DispatchQueue per file + busy_timeout + WAL + NORMAL sync +
// foreign_keys. All sqlite3 calls happen on that queue (sqlite3 is NOT
// thread-safe across a shared handle). Values cross as Swift types only.
//
// Error model: every throwing API surfaces SQLiteError with the engine
// message, callers decide fallback vs quarantine, never this layer.

struct SQLiteError: Error, Equatable {
    var message: String
    init(_ message: String) { self.message = message }
}

/// SQLite scalar: the only types the stores use. Deterministic mapping:
/// Bool/Int/Double/String/Data + nil. Dates travel as Int64 epoch seconds
/// (matches the JSON stores' .secondsSince1970), UUIDs as lowercase strings.
enum SQLiteValue: Equatable {
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
    case null

    static func from(_ value: Any?) -> SQLiteValue {
        guard let value else { return .null }
        switch value {
        case let v as Int64: return .integer(v)
        case let v as Int: return .integer(Int64(v))
        case let v as UInt: return .integer(Int64(v))
        case let v as Bool: return .integer(v ? 1 : 0)
        case let v as Double: return .real(v)
        case let v as String: return .text(v)
        case let v as Data: return .blob(v)
        case let v as UUID: return .text(v.uuidString.lowercased())
        case let v as Date: return .integer(Int64(v.timeIntervalSince1970))
        default: return .text(String(describing: value))
        }
    }
}

final class SQLiteConnection {
    private let queue: DispatchQueue
    private var db: OpaquePointer?
    private let path: String
    private(set) var isOpen = false

    init(path: String, label: String) {
        self.path = path
        self.queue = DispatchQueue(label: label, qos: .utility)
    }

    deinit {
        let db = self.db
        if db != nil { sqlite3_close(db) }
    }

    /// Opens (creating parents), enables WAL + NORMAL + FK + 5s busy
    /// timeout. Throws with the engine message on any failure.
    func open() throws {
        try sync {
            let dir = (self.path as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            var handle: OpaquePointer?
            guard sqlite3_open(self.path, &handle) == SQLITE_OK, let handle else {
                throw SQLiteError(String(cString: sqlite3_errmsg(handle)))
            }
            self.db = handle
            try self.execLocked("PRAGMA journal_mode=WAL;")
            try self.execLocked("PRAGMA synchronous=NORMAL;")
            try self.execLocked("PRAGMA foreign_keys=ON;")
            try self.execLocked("PRAGMA busy_timeout=5000;")
            self.isOpen = true
        }
    }

    func close() {
        sync {
            if let db = self.db { sqlite3_close(db) }
            self.db = nil
            self.isOpen = false
        }
    }

    /// Runs `work` serially on the connection queue, propagating throws.
    @discardableResult
    func sync<T>(_ work: () throws -> T) rethrows -> T {
        try queue.sync(execute: work)
    }

    /// Raw exec (DDL/PRAGMA/transactions). Must be called on the queue
    /// (via sync or inside transaction).
    @discardableResult
    func exec(_ sql: String) throws -> Int {
        guard let db else { throw SQLiteError("not open: \(path)") }
        var err: UnsafeMutablePointer<CChar>?
        defer { sqlite3_free(err) }
        guard sqlite3_exec(db, sql, nil, nil, &err) == SQLITE_OK else {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            throw SQLiteError("\(msg) [\(sql.prefix(80))]")
        }
        return Int(sqlite3_changes(db))
    }

    private func execLocked(_ sql: String) throws {
        guard let db else { throw SQLiteError("not open: \(path)") }
        var err: UnsafeMutablePointer<CChar>?
        defer { sqlite3_free(err) }
        guard sqlite3_exec(db, sql, nil, nil, &err) == SQLITE_OK else {
            throw SQLiteError(err.map { String(cString: $0) } ?? "unknown")
        }
    }

    /// Runs `work` inside BEGIN IMMEDIATE/COMMIT (ROLLBACK on throw).
    /// IMMEDIATE (not DEFERRED): a writer must fail fast with SQLITE_BUSY
    /// instead of deadlocking against a concurrent reader.
    func transaction(_ work: () throws -> Void) throws {
        try sync {
            try self.exec("BEGIN IMMEDIATE;")
            do {
                try work()
                try self.exec("COMMIT;")
            } catch {
                _ = try? self.exec("ROLLBACK;")
                throw error
            }
        }
    }

    /// Prepared-statement query. Binds `args` (?N positional), steps all
    /// rows, returns column-name → value dicts. Throws on prepare/step error.
    func query(_ sql: String, _ args: [SQLiteValue] = []) throws -> [[String: SQLiteValue]] {
        guard let db else { throw SQLiteError("not open: \(path)") }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteError(String(cString: sqlite3_errmsg(db)))
        }
        try bind(stmt, args)
        var rows: [[String: SQLiteValue]] = []
        let columnCount = Int(sqlite3_column_count(stmt))
        var names: [String] = []
        for i in 0..<columnCount {
            names.append(String(cString: sqlite3_column_name(stmt, Int32(i))))
        }
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_ROW {
                var row: [String: SQLiteValue] = [:]
                for i in 0..<columnCount {
                    row[names[i]] = columnValue(stmt, Int32(i))
                }
                rows.append(row)
            } else if step == SQLITE_DONE {
                break
            } else {
                throw SQLiteError(String(cString: sqlite3_errmsg(db)))
            }
        }
        return rows
    }

    /// Prepared-statement write (INSERT/UPDATE/DELETE). Returns rows changed.
    @discardableResult
    func run(_ sql: String, _ args: [SQLiteValue] = []) throws -> Int {
        guard let db else { throw SQLiteError("not open: \(path)") }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteError(String(cString: sqlite3_errmsg(db)))
        }
        try bind(stmt, args)
        let step = sqlite3_step(stmt)
        guard step == SQLITE_DONE else {
            throw SQLiteError(String(cString: sqlite3_errmsg(db)))
        }
        return Int(sqlite3_changes(db))
    }

    func lastInsertRowID() -> Int64? {
        guard let db else { return nil }
        return sqlite3_last_insert_rowid(db)
    }

    // MARK: - Binding / columns

    private func bind(_ stmt: OpaquePointer?, _ args: [SQLiteValue]) throws {
        for (index, value) in args.enumerated() {
            let i = Int32(index + 1)
            let code: Int32
            switch value {
            case .integer(let v): code = sqlite3_bind_int64(stmt, i, v)
            case .real(let v): code = sqlite3_bind_double(stmt, i, v)
            case .text(let v):
                code = v.withCString { sqlite3_bind_text(stmt, i, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            case .blob(let v):
                code = v.withUnsafeBytes { sqlite3_bind_blob(stmt, i, $0.baseAddress, Int32($0.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            case .null: code = sqlite3_bind_null(stmt, i)
            }
            guard code == SQLITE_OK else {
                throw SQLiteError("bind \(index) failed (\(code))")
            }
        }
    }

    private func columnValue(_ stmt: OpaquePointer?, _ index: Int32) -> SQLiteValue {
        switch sqlite3_column_type(stmt, index) {
        case SQLITE_INTEGER:
            return .integer(sqlite3_column_int64(stmt, index))
        case SQLITE_FLOAT:
            return .real(sqlite3_column_double(stmt, index))
        case SQLITE_TEXT:
            guard let cstr = sqlite3_column_text(stmt, index) else { return .null }
            return .text(String(cString: cstr))
        case SQLITE_BLOB:
            guard let bytes = sqlite3_column_blob(stmt, index) else { return .null }
            let count = Int(sqlite3_column_bytes(stmt, index))
            guard count > 0 else { return .blob(Data()) }
            return .blob(Data(bytes: bytes, count: count))
        default:
            return .null
        }
    }
}

// MARK: - Row conveniences (decode helpers shared by all stores)

extension Dictionary where Key == String, Value == SQLiteValue {
    func text(_ key: String) -> String? {
        if case .text(let v) = self[key] { return v }
        return nil
    }
    func int(_ key: String) -> Int? {
        if case .integer(let v) = self[key] { return Int(v) }
        return nil
    }
    func int64(_ key: String) -> Int64? {
        if case .integer(let v) = self[key] { return v }
        return nil
    }
    func double(_ key: String) -> Double? {
        switch self[key] {
        case .real(let v): return v
        case .integer(let v): return Double(v)
        default: return nil
        }
    }
    func bool(_ key: String) -> Bool {
        if case .integer(let v) = self[key] { return v != 0 }
        return false
    }
    func date(_ key: String) -> Date? {
        if case .integer(let v) = self[key] { return Date(timeIntervalSince1970: TimeInterval(v)) }
        return nil
    }
    func uuid(_ key: String) -> UUID? {
        guard let s = text(key) else { return nil }
        return UUID(uuidString: s)
    }
    func blob(_ key: String) -> Data? {
        if case .blob(let v) = self[key] { return v }
        return nil
    }
}
