import Foundation
#if DEBUG
@testable import UtilixCore

// The 2026-10-06 freeze.
//
// scheduleTempNoteSave's completion mutated the @Published tempNoteVersions
// ring on the `utilix.persistence` queue, so objectWillChange was sent
// off-main. SwiftUI invalidated its attribute graph on that thread and
// blocked in Attribute.syncMainIfReferences waiting for main, while main
// blocked on the Combine publisher lock that send held. A permanent
// deadlock: the main thread sampled parked in
// ObservableObjectPublisher.Inner.send, and the app read as frozen.
//
// The fix routes every such mutation through Utilities.onMain. These two
// cases pin the mechanism and the ring's one writer.
func runTempNotePersistenceTests() {
    T.run("onMain runs inline on main and hops a background caller to main") {
        T.expect(Thread.isMainThread, "the harness runs on the main thread")

        // Already on main: must run inline, or a UI call loses its
        // synchronous ordering (callers read the ring right after).
        var inlineRan = false
        Utilities.onMain { inlineRan = true }
        T.expect(inlineRan, "an already-main caller runs inline, never deferred")

        // Background caller: the hop must land on main. Pump the run loop
        // rather than blocking main on a semaphore, because a blocked main
        // can never drain the very block under test.
        var ranOnMain: Bool?
        DispatchQueue.global(qos: .utility).async {
            Utilities.onMain { ranOnMain = Thread.isMainThread }
        }
        let deadline = Date().addingTimeInterval(2)
        while ranOnMain == nil && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        T.expectEqual(ranOnMain, true, "a background caller's work lands on main")
    }

    T.run("version ring persists and reloads through its defaults key") {
        // Isolated suite: the test must never touch the ring key a real
        // note's recovery depends on.
        let suiteName = "utilix.tests.tempNoteVersions"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            T.fail("isolated defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.removePersistentDomain(forName: suiteName)
        T.expectNil(Utilities.loadTempNoteVersions(from: defaults), "nothing stored yet")

        var ring = TempNoteVersions()
        ring.snapshot(body: "first body", now: Date(timeIntervalSince1970: 1_000_000))
        Utilities.persistTempNoteVersions(ring, defaults: defaults)

        guard let back = Utilities.loadTempNoteVersions(from: defaults) else {
            T.fail("the stored ring decodes")
            return
        }
        T.expectEqual(back.versions.count, 1, "one version stored")
        T.expectEqual(back.versions.first?.body ?? "", "first body", "body preserved")
        T.expectEqual(back, ring, "the ring round-trips exactly")

        // An empty ring persists as an empty ring, not as unreadable data:
        // Settings → Clear versions must survive a relaunch.
        Utilities.persistTempNoteVersions(TempNoteVersions(), defaults: defaults)
        T.expectEqual(Utilities.loadTempNoteVersions(from: defaults)?.versions.count, 0,
                      "a cleared ring reloads empty")
    }
}
#endif
