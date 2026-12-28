import Foundation
#if DEBUG
@testable import UtilixCore

// MARK: - Where saved screenshots go
//
// The owner's brief: save to a Screenshots folder by default, let the user pick
// any folder once, and never fall over when that folder (or the default) is not
// there. The rules are pure so the fallback order is testable without touching
// the real home directory.

func runScreenshotDestinationTests() {

    let scr = URL(fileURLWithPath: "/tmp/utilix-test/Screenshots", isDirectory: true)
    let downloads = URL(fileURLWithPath: "/tmp/utilix-test/Downloads", isDirectory: true)
    let desktop = URL(fileURLWithPath: "/tmp/utilix-test/Desktop", isDirectory: true)
    let home = URL(fileURLWithPath: "/tmp/utilix-test", isDirectory: true)

    T.run("the default destination is the Screenshots folder") {
        var created: [URL] = []
        let resolution = ScreenshotDestination.resolution(
            stored: nil,
            candidates: [scr, downloads, desktop, home],
            ensure: { created.append($0); return true },
            exists: { _ in false })
        T.expectEqual(resolution.url, scr, "first candidate is the Screenshots folder")
        T.expectFalse(resolution.isChosen, "the default is not the user's choice")
        T.expectEqual(created, [scr], "only the chosen folder is created, never the fallbacks")
    }

    T.run("a Screenshots folder that cannot be made falls back in order") {
        // Pictures is read-only (managed accounts, a broken symlink): the save
        // must land in Downloads rather than fail.
        let resolution = ScreenshotDestination.resolution(
            stored: nil,
            candidates: [scr, downloads, desktop, home],
            ensure: { $0 != scr },
            exists: { _ in false })
        T.expectEqual(resolution.url, downloads, "Downloads is the first fallback")
        // Everything gone: home is the last candidate and, failing that, the
        // caller is told there is no folder instead of getting a bogus path.
        let last = ScreenshotDestination.resolution(stored: nil,
                                                    candidates: [scr, downloads, desktop, home],
                                                    ensure: { $0 == home },
                                                    exists: { _ in false })
        T.expectEqual(last.url, home)
        let none = ScreenshotDestination.resolution(stored: nil,
                                                    candidates: [scr, downloads],
                                                    ensure: { _ in false },
                                                    exists: { _ in false })
        T.expectNil(none.url, "no usable folder must be nil, never a guess")
    }

    T.run("a chosen folder wins while it exists, and is dropped when it is gone") {
        let chosen = "/tmp/utilix-test/My Shots"
        let kept = ScreenshotDestination.resolution(stored: chosen,
                                                    candidates: [scr],
                                                    ensure: { _ in false },
                                                    exists: { $0.path == chosen })
        T.expectEqual(kept.url?.path, chosen)
        T.expect(kept.isChosen, "a stored folder is reported as the user's choice")
        // Deleted or unplugged since: fall back instead of failing every save.
        let gone = ScreenshotDestination.resolution(stored: chosen,
                                                    candidates: [scr],
                                                    ensure: { _ in true },
                                                    exists: { _ in false })
        T.expectEqual(gone.url, scr)
        T.expectFalse(gone.isChosen)
    }

    T.run("the old destination setting migrates once") {
        let suite = UserDefaults(suiteName: "UtilixTestDestinationMigration")!
        suite.removePersistentDomain(forName: "UtilixTestDestinationMigration")
        // Nothing stored: no path, the default applies.
        T.expectNil(ScreenshotDestination.storedPath(defaults: suite))
        // A legacy folder choice becomes the chosen folder, and the legacy key
        // is consumed (a later "Use Default" must not be undone by it).
        suite.set("downloads", forKey: ScreenshotDestination.legacyDirKey)
        let migrated = try! T.unwrap(ScreenshotDestination.storedPath(defaults: suite))
        T.expect(migrated.hasSuffix("/Downloads"), "legacy downloads migrated, got \(migrated)")
        T.expectNil(suite.string(forKey: ScreenshotDestination.legacyDirKey))
        suite.removeObject(forKey: ScreenshotDestination.folderPathKey)
        T.expectNil(ScreenshotDestination.storedPath(defaults: suite),
                    "the consumed legacy value must not come back")
        // The old "ask each time" becomes the toggle, with no folder set.
        suite.set("ask", forKey: ScreenshotDestination.legacyDirKey)
        T.expectNil(ScreenshotDestination.storedPath(defaults: suite))
        T.expect(ScreenshotDestination.askEachTime(defaults: suite))
        // Garbage (the old fallback case) resolves to the default.
        suite.set(true, forKey: ScreenshotDestination.askEachTimeKey)
        suite.set("nonsense", forKey: ScreenshotDestination.legacyDirKey)
        T.expectNil(ScreenshotDestination.storedPath(defaults: suite))
        suite.removePersistentDomain(forName: "UtilixTestDestinationMigration")
    }

    T.run("choosing a folder remembers it, and clearing goes back to the default") {
        let suite = UserDefaults(suiteName: "UtilixTestDestinationChoice")!
        suite.removePersistentDomain(forName: "UtilixTestDestinationChoice")
        let chosen = URL(fileURLWithPath: "/tmp/utilix-test/Shots", isDirectory: true)
        ScreenshotDestination.setChosenFolder(chosen, defaults: suite)
        T.expectEqual(ScreenshotDestination.storedPath(defaults: suite), chosen.path)
        ScreenshotDestination.setChosenFolder(nil, defaults: suite)
        T.expectNil(ScreenshotDestination.storedPath(defaults: suite))
        ScreenshotDestination.setAskEachTime(true, defaults: suite)
        T.expect(ScreenshotDestination.askEachTime(defaults: suite))
        suite.removePersistentDomain(forName: "UtilixTestDestinationChoice")
    }

    T.run("the folder picker remembers the folder it returned") {
        // The real panel cannot open in the headless test host; the plumbing the
        // palette row calls is what matters (choose -> persist -> publish).
        let suite = UserDefaults(suiteName: "UtilixTestDestinationPicker")!
        suite.removePersistentDomain(forName: "UtilixTestDestinationPicker")
        let picked = URL(fileURLWithPath: "/tmp/utilix-test/Picked", isDirectory: true)
        ScreenshotDestination.requestFolderPicker = { _, completion in completion(picked) }
        defer { ScreenshotDestination.requestFolderPicker = nil }
        var got: URL?
        ScreenshotDestination.chooseFolder(current: nil, completion: { got = $0 }, defaults: suite)
        T.expectEqual(got, picked)
        T.expectEqual(ScreenshotDestination.storedPath(defaults: suite), picked.path,
                      "the picker's answer is persisted, not just returned")
        // A cancelled picker changes nothing.
        ScreenshotDestination.requestFolderPicker = { _, completion in completion(nil) }
        ScreenshotDestination.chooseFolder(current: nil, completion: { got = $0 }, defaults: suite)
        T.expectNil(got)
        T.expectEqual(ScreenshotDestination.storedPath(defaults: suite), picked.path)
        suite.removePersistentDomain(forName: "UtilixTestDestinationPicker")
    }

    T.run("path labels shorten home and never come back empty") {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let inside = home.appendingPathComponent("Pictures/Screenshots", isDirectory: true)
        T.expectEqual(ScreenshotDestination.displayPath(for: inside), "~/Pictures/Screenshots")
        T.expectEqual(ScreenshotDestination.displayName(for: inside), "Screenshots")
        T.expectEqual(ScreenshotDestination.displayName(for: URL(fileURLWithPath: "/", isDirectory: true)), "/")
    }
}
#endif
