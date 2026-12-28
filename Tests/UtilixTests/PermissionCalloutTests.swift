import Foundation
#if DEBUG
@testable import UtilixCore

// Permission callouts (Sources/PermissionCallout.swift): which pane a refusal
// sentence is about, and that every pane has a real deep link. A wrong answer
// here sends the user to the wrong System Settings pane, which is worse than no
// button at all.
func runPermissionCalloutTests() {

    T.run("every status this codebase emits routes to the right pane") {
        // The exact strings the capture paths set.
        T.expectEqual(PermissionCallout.kind(inStatus: "Needs Screen Recording"), .screenRecording)
        T.expectEqual(PermissionCallout.kind(inStatus:
            "Screen recording permission required. Grant it in System Settings > Privacy & Security > Screen Recording."),
            .screenRecording)
        T.expectEqual(PermissionCallout.kind(inStatus:
            "Automatic scrolling needs Accessibility — scroll the page yourself for now."),
            .accessibility)
        T.expectEqual(PermissionCallout.kind(inStatus:
            "macOS 13 can't capture a fullscreen app's Space. Leave fullscreen (⌃⌘F) and try again."),
            nil)
        T.expectEqual(PermissionCallout.kind(inStatus: "Couldn't capture that area. Try again."), nil)
        T.expectEqual(PermissionCallout.kind(inStatus: "Ready"), nil)
    }

    T.run("a sentence naming both permissions is about Screen Recording") {
        // The GIF recorder's refusal names recording first and is fixed by the
        // recording toggle, so it must not route to Accessibility.
        let both = "Screen recording permission required. Accessibility is already granted."
        T.expectEqual(PermissionCallout.kind(inStatus: both), .screenRecording)
    }

    T.run("each kind deep-links its own pane with a real button label") {
        let kinds = PermissionCallout.Kind.allCases
        T.expectEqual(Set(kinds.map { $0.urlString }).count, kinds.count,
                      "one distinct pane per kind")
        for kind in kinds {
            T.expect(kind.urlString.hasPrefix("x-apple.systempreferences:"), kind.urlString)
            T.expect(kind.buttonLabel.contains("Settings"), kind.buttonLabel)
            T.expect(!kind.footnote.isEmpty, "a grant without the footnote hides the relaunch")
        }
        T.expect(PermissionCallout.Kind.screenRecording.urlString.contains("Privacy_ScreenCapture"))
        T.expect(PermissionCallout.Kind.accessibility.urlString.contains("Privacy_Accessibility"))
        T.expect(PermissionCallout.Kind.fullDiskAccess.urlString.contains("Privacy_AllFiles"))
        // Screen Recording is the one that makes macOS ask for a restart: the
        // footnote is the only place that is said.
        T.expect(PermissionCallout.Kind.screenRecording.footnote.lowercased().contains("restart"))
    }

    T.run("a fullscreen capture failure on macOS 13 is not blamed on permission") {
        // The failure sentence must never name Screen Recording itself: a
        // granted permission is exactly the case that produces it.
        let reason = Utilities.captureFailureReason()
        T.expectFalse(reason.lowercased().contains("screen recording"),
                      "a granted-permission failure must not blame the permission: \(reason)")
        T.expect(reason.hasSuffix("."), reason)
    }
}
#endif
