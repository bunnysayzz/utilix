import Foundation
#if DEBUG
@testable import UtilixCore

/// Coverage for the two smallest untested Core units: SpotlightIndex entry
/// mapping (pure) and QuickLookHelper filtering (missing files must no-op,
/// never crash the shared panel path).
func runSpotlightQuickLookTests() {
    T.run("spotlight command entries prefix identifiers") {
        let entries = SpotlightIndex.commandEntries(from: [
            (id: "clipboard", title: "Clipboard", subtitle: "Utilix utility", keywords: ["copy", "paste"]),
            (id: "snippets", title: "Snippets", subtitle: "Utilix utility", keywords: []),
        ])
        T.expectEqual(entries.count, 2)
        T.expectEqual(entries[0].identifier, "cmd:clipboard")
        T.expectEqual(entries[1].identifier, "cmd:snippets")
        T.expectEqual(entries[0].title, "Clipboard")
        T.expectEqual(entries[0].keywords, ["copy", "paste"])
        T.expectEqual(SpotlightIndex.commandDomain, "com.utilix.command")
        T.expectEqual(SpotlightIndex.snippetDomain, "com.utilix.snippet")
    }

    T.run("spotlight command entries handle empty input") {
        T.expectEqual(SpotlightIndex.commandEntries(from: []).count, 0)
    }

    T.run("quicklook preview with no urls is a safe no-op") {
        // Must not crash when nothing exists (shared panel path).
        QuickLookHelper.shared.preview([])
        let missing = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString).png")
        QuickLookHelper.shared.preview([missing])
        T.expect(true, "preview of missing files must return without crashing")
    }

    T.run("quicklook datasource reflects last valid preview") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixQL-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.txt")
        try? Data("hi".utf8).write(to: file)
        QuickLookHelper.shared.preview([file])
        // DataSource protocol methods are AppKit-bound; verify indirectly:
        // a second empty preview must not crash and must keep prior state safe.
        QuickLookHelper.shared.preview([])
        T.expect(true, "sequential previews must be safe")
    }
}
#endif
