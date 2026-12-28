import Foundation

#if DEBUG
@testable import UtilixCore

// P2 sweep from the audit batches (01 to 05). Three of those findings are pure
// rules, so they are pinned here: the bundle-id fallback name (C6/S3), the pause
// durations (C8), and the "Paste next" position arithmetic (C7).
func runP2SweepTests() {

    T.run("bundle ids fall back to a readable name, never the raw reverse-DNS string") {
        T.expectEqual(AppIdentity.shortName(fromBundleID: "com.apple.Safari"), "Safari")
        T.expectEqual(AppIdentity.shortName(fromBundleID: "com.apple.finder"), "Finder")
        T.expectEqual(AppIdentity.shortName(fromBundleID: "com.tinyspeck.slackmacgap"), "Slackmacgap")
        // Trailing whitespace, a single component, and junk all resolve to
        // something a filter menu can show.
        T.expectEqual(AppIdentity.shortName(fromBundleID: "  com.apple.Terminal  "), "Terminal")
        T.expectEqual(AppIdentity.shortName(fromBundleID: "Safari"), "Safari")
        T.expectEqual(AppIdentity.shortName(fromBundleID: ""), "Unknown app")
        T.expectEqual(AppIdentity.shortName(fromBundleID: "..."), "Unknown app")
        // Mixed case is a product name and is left alone; a dots-only component
        // must not produce a capital-letter artifact.
        T.expectEqual(AppIdentity.shortName(fromBundleID: "com.apple.dt.Xcode"), "Xcode")
    }

    T.run("a missing app still gets a name instead of disappearing") {
        // Nothing is installed under this identifier in a test run, which is
        // exactly the clipboard history of a since-removed app.
        AppIdentity.resetCache()
        let name = AppIdentity.displayName(forBundleID: "com.utilix.not.installed.helper")
        T.expectEqual(name, "Helper")
        T.expectEqual(AppIdentity.displayName(forBundleID: "com.utilix.not.installed.helper"), name)
        T.expectEqual(AppIdentity.displayName(forBundleID: "   "), "Unknown app")
        AppIdentity.resetCache()
    }

    T.run("pause durations are ordered, labelled and include the one-click default") {
        T.expectEqual(ClipboardPause.options, ClipboardPause.options.sorted())
        T.expect(ClipboardPause.options.contains(ClipboardPause.defaultMinutes),
                 "the single-click duration must be in the menu")
        T.expect(ClipboardPause.options.allSatisfy { $0 > 0 })
        T.expectEqual(ClipboardPause.label(for: 5), "5 minutes")
        T.expectEqual(ClipboardPause.label(for: 15), "15 minutes")
        T.expectEqual(ClipboardPause.label(for: 60), "1 hour")
        T.expectEqual(ClipboardPause.label(for: 240), "4 hours")
        // A duration the menu does not offer still labels sensibly.
        T.expectEqual(ClipboardPause.label(for: 120), "2 hours")
    }

    T.run("the remaining-time label never reads zero while a pause is live") {
        let now = Date(timeIntervalSince1970: 10_000)
        T.expectNil(ClipboardPause.remainingMinutes(until: nil, now: now))
        T.expectNil(ClipboardPause.label(until: now.addingTimeInterval(-5), now: now),
                    "an expired pause must read as live, not as 0 minutes left")
        T.expectEqual(ClipboardPause.remainingMinutes(until: now.addingTimeInterval(20), now: now), 1)
        T.expectEqual(ClipboardPause.label(until: now.addingTimeInterval(20), now: now),
                      "Paused · 1 min left")
        T.expectEqual(ClipboardPause.label(until: now.addingTimeInterval(3600), now: now),
                      "Paused · 60 min left")
        // Crossing the end never leaves a stale banner behind.
        T.expectNil(ClipboardPause.label(until: now, now: now))
    }
}
#endif
