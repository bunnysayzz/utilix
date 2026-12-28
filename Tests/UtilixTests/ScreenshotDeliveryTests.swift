import Foundation
#if DEBUG
@testable import UtilixCore

// Screenshot naming + delivery outcome (Sources/ScreenshotDelivery.swift). The
// naming math and the success/failure wording are pure, and both carry bugs
// that only show up as lost files: a same-second overwrite, and a "Both"
// delivery whose failed save was reported as a clean copy.
func runScreenshotDeliveryTests() {

    T.run("names are sortable, colon-free, and timestamped") {
        let epoch = Date(timeIntervalSince1970: 0)
        let stem = ScreenshotNaming.stem(now: epoch)
        // Local clock time (what a filename should show), so only the shape is
        // pinned here, not a timezone.
        T.expect(stem.hasPrefix("Screenshot "), "shape: \(stem)")
        T.expect(stem.contains(" at "), "shape: \(stem)")
        T.expectFalse(stem.contains(":"), "colons are legal but ugly in Finder: \(stem)")
        T.expect(ScreenshotNaming.fileName(now: epoch).hasSuffix(".png"))
        // The property that matters for a folder of shots: lexicographic order
        // is chronological order.
        let earlier = ScreenshotNaming.fileName(now: epoch)
        let later = ScreenshotNaming.fileName(now: epoch.addingTimeInterval(1))
        let muchLater = ScreenshotNaming.fileName(now: epoch.addingTimeInterval(86_400))
        T.expect(earlier < later, "\(earlier) must sort before \(later)")
        T.expect(later < muchLater, "\(later) must sort before \(muchLater)")
        // The Utilities facade and the naming service are one formatter.
        T.expectEqual(Utilities.screenshotFileName(now: epoch),
                      ScreenshotNaming.fileName(now: epoch))
    }

    T.run("a taken name gets a suffix instead of being overwritten") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("utilix-naming-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let stem = "Screenshot 2026-09-21 at 14.03.07"
        let base = dir.appendingPathComponent("\(stem).png")
        // Free name: exactly the base name.
        T.expectEqual(ScreenshotNaming.uniqueURL(in: dir, stem: stem).lastPathComponent,
                      "\(stem).png")
        // The same second again: a suffix, never a silent replace.
        try? Data("one".utf8).write(to: base)
        T.expectEqual(ScreenshotNaming.uniqueURL(in: dir, stem: stem).lastPathComponent,
                      "\(stem) 2.png")
        try? Data("two".utf8).write(to: dir.appendingPathComponent("\(stem) 2.png"))
        T.expectEqual(ScreenshotNaming.uniqueURL(in: dir, stem: stem).lastPathComponent,
                      "\(stem) 3.png")
        // The original bytes are untouched by any of that.
        T.expectEqual((try? String(contentsOf: base, encoding: .utf8)) ?? "?", "one")
    }

    T.run("a half-done delivery never reads as done") {
        // Copied, save failed: the case that used to toast "Screenshot copied".
        let partial = ScreenshotDelivery.Outcome(
            copied: true,
            savedURL: nil,
            failures: [ScreenshotDelivery.saveFailed(folder: "Desktop", reason: "not permitted")])
        T.expect(partial.succeeded, "the copy did happen")
        T.expect(partial.summary.contains("copied"))
        T.expect(partial.summary.contains("couldn't save to Desktop"),
                "the failed save must be named: \(partial.summary)")
        T.expectEqual(partial.failureNote, "couldn't save to Desktop (not permitted)")

        // Both channels fine: a clean, plain summary.
        let full = ScreenshotDelivery.Outcome(
            copied: true,
            savedURL: URL(fileURLWithPath: "/tmp/Screenshot 2026-09-21 at 14.03.07.png"),
            failures: [])
        T.expectEqual(full.summary, "copied + saved as Screenshot 2026-09-21 at 14.03.07.png")
        T.expectNil(full.failureNote)

        // Nothing worked: say so once, with the reasons.
        let failed = ScreenshotDelivery.Outcome(
            copied: false,
            savedURL: nil,
            failures: [ScreenshotDelivery.folderUnavailable("Desktop")])
        T.expectFalse(failed.succeeded)
        T.expectEqual(failed.summary, "Couldn't deliver the shot: the Desktop folder isn't available.")

        // Save-only with a refusal from the clipboard is not a failure of the
        // save, and an empty outcome still says something.
        T.expectEqual(ScreenshotDelivery.Outcome().summary, "Couldn't deliver the shot.")
        T.expect(ScreenshotDelivery.Outcome(savedURL: URL(fileURLWithPath: "/tmp/a.png"))
            .summary.hasPrefix("saved as a.png"))
    }
}
#endif
