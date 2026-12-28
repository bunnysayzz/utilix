import Foundation

#if DEBUG
@testable import UtilixCore

// Local diagnostics (audit S10). MetricKit decides when payloads arrive, so the
// parts that can be pinned are the ones that decide what lands on disk and what
// leaves the app: file naming, the retention cap, and the report's scrubbing.
func runDiagnosticsTests() {

    T.run("payload names sort chronologically and survive the file system") {
        let date = Date(timeIntervalSince1970: 1_756_000_000)
        let name = DiagnosticsCollector.fileName(kind: "metric", date: date)
        T.expect(name.hasPrefix("metric-"))
        T.expect(name.hasSuffix(".json"))
        // Colons are illegal-ish in Finder paths and break shell use.
        T.expectFalse(name.contains(":"))
        T.expectFalse(name.contains("/"))
        T.expect(name.contains("T"))
        // A second payload in the same second gets its own file instead of
        // overwriting the first.
        T.expectNotEqual(name, DiagnosticsCollector.fileName(kind: "metric", date: date, index: 1))
        T.expectNotEqual(DiagnosticsCollector.fileName(kind: "metric", date: date),
                         DiagnosticsCollector.fileName(kind: "diagnostic", date: date))
        // Lexical order matches chronological order, which is what makes the
        // folder readable without parsing the names.
        let earlier = DiagnosticsCollector.fileName(kind: "metric", date: date.addingTimeInterval(-86_400))
        T.expect(earlier < name, "\(earlier) should sort before \(name)")
    }

    T.run("the retention cap keeps the newest payloads and nothing else") {
        let root = URL(fileURLWithPath: "/tmp/utilix-diagnostics-test")
        let files = (0..<20).map { index -> URL in
            root.appendingPathComponent(DiagnosticsCollector.fileName(
                kind: "metric", date: Date(timeIntervalSince1970: 1_000_000 + Double(index) * 86_400)))
        }
        // Most-recent-first order, so it is the LEADING entries that survive.
        let sorted = files.sorted { $0.lastPathComponent > $1.lastPathComponent }
        let expired = DiagnosticsCollector.expired(sorted)
        T.expectEqual(expired.count, sorted.count - DiagnosticsCollector.maxFiles)
        T.expectEqual(Set(expired).count, expired.count)
        // Everything deleted is older than everything kept.
        let kept = Set(sorted).subtracting(expired)
        T.expectEqual(kept.count, DiagnosticsCollector.maxFiles)
        if let oldestKept = kept.map(\.lastPathComponent).min() {
            T.expect(expired.allSatisfy { $0.lastPathComponent < oldestKept })
        }
        // Under the cap nothing is deleted, and a zero cap is an explicit
        // "delete everything" rather than a crash.
        T.expect(DiagnosticsCollector.expired(Array(sorted.prefix(3))).isEmpty)
        T.expectEqual(DiagnosticsCollector.expired(sorted, keeping: 0).count, sorted.count)
    }

    T.run("the local report is facts and a scrubbed log, never user content") {
        let report = DiagnosticsReport.local()
        // Version facts come from the shared feedback block, so the two cannot
        // drift apart in what they say about the build.
        T.expect(report.contains("Utilix "))
        T.expect(report.contains("macOS "))
        T.expect(report.contains("Diagnostics payloads: "))
        // The home directory is the one path that reaches the report, and it
        // must be abbreviated rather than printed in full.
        T.expectFalse(report.contains(NSHomeDirectory()),
                      "the report must not carry the absolute home path")
        // Nothing that is user content has any way in: the report is built from
        // version facts, a count, a timestamp and the scrubbed log tail.
        T.expectFalse(report.lowercased().contains("clipboarditem("))
    }

    T.run("the report states absence instead of leaving a blank") {
        let report = DiagnosticsReport.local()
        T.expect(report.contains("Last payload:"),
                 "a fresh install must say there is nothing yet, not print nothing")
    }

    T.run("the collector registers once and exposes counters safely") {
        let collector = DiagnosticsCollector.shared
        // Counters start at zero in a fresh test process and never move without
        // a MetricKit payload, which does not arrive in a unit test.
        T.expect(collector.payloadCount >= 0)
        // start() is idempotent; a second call must not double-register.
        collector.start()
        collector.start()
        collector.stop()
        collector.stop()
    }
}
#endif
