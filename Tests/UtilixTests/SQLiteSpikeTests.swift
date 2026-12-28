import Foundation
#if DEBUG
@testable import UtilixCore

/// S0 spike tests: prove the raw sqlite3 link works (open/create/WAL/
/// insert/select/close) under the real toolchain before S1 builds on it.
/// Temporary, S1 replaces spike + tests with the real wrapper suite.
func runSQLiteSpikeTests() {
    T.run("sqlite round-trips one row in WAL mode") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixS0-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            let value = try SQLiteSpike.roundTrip(at: dir.appendingPathComponent("spike.sqlite"))
            T.expectEqual(value, "hello-sqlite")
        } catch {
            T.fail("spike round-trip threw: \(error)")
        }
    }
}
#endif
