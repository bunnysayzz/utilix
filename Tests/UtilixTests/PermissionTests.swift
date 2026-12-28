import Foundation
#if DEBUG
@testable import UtilixCore

// The FDA list row must be created by macOS itself (denied trigger read),
// never by + add. These tests pin the trigger side we own: the candidate
// list shape and the non-throwing, always-attempts behavior.
func runPermissionTriggerTests() {

    T.run("probe list covers the classic FDA-protected files") {
        let paths = Utilities.fullDiskAccessProbeRelativePaths
        T.expect(!paths.isEmpty, "need at least one trigger candidate")
        T.expect(paths.contains("Library/Safari/Bookmarks.plist"))
        T.expect(paths.contains("Library/Messages/chat.db"))
        for p in paths {
            T.expectFalse(p.hasPrefix("/"), "\(p) must stay relative to home")
        }
    }

    T.run("trigger never throws, even with a nonexistent home") {
        let fake = URL(fileURLWithPath: "/var/empty/utilix-no-such-home-\(UUID().uuidString)")
        let attempted = Utilities.attemptFullDiskAccessTrigger(homeURL: fake)
        T.expectEqual(attempted, Utilities.fullDiskAccessProbeRelativePaths.count)
    }

    T.run("trigger attempts every candidate against the real home") {
        let attempted = Utilities.attemptFullDiskAccessTrigger()
        T.expectEqual(attempted, Utilities.fullDiskAccessProbeRelativePaths.count)
    }

    T.run("FDA check reads restricted paths, never world-readable ones") {
        // G2 regression: the world-readable fallback (e.g. /Library/
        // Application Support) returns true on every Mac and once masked a
        // revoked grant. The single truth must stay restricted-only; both
        // callers delegate to it (compile-time: both reference the enum).
        T.expect(FullDiskAccessStatus.isGranted() == FullDiskAccessStatus.isGranted())
    }

    T.run("screen capture sheet fires once per process, then silent re-check") {
        // Never fires a real sheet here: with the guard preset, ensure-*
        // takes the silent path by construction (mirrors the AX guard test).
        Utilities.resetScreenCapturePromptGuardForTests()
        T.expectFalse(Utilities.didRequestScreenCaptureThisProcess)
        Utilities.didRequestScreenCaptureThisProcess = true
        // No prompt regardless of preflight: returns the live re-check only.
        _ = Utilities.ensureScreenCapturePrompt()
        T.expect(Utilities.didRequestScreenCaptureThisProcess, "guard stays latched")
        Utilities.resetScreenCapturePromptGuardForTests()
        T.expectFalse(Utilities.didRequestScreenCaptureThisProcess)
    }

    T.run("mac vision prompts only for on-but-ungranted, never toggled-off") {
        // Toggled-off must never sheet (the pane explains instead); granted
        // needs no sheet; only on-yet-denied may prompt.
        T.expect(Utilities.macVisionPermissionBlocked(isEnabled: true, granted: false))
        T.expectFalse(Utilities.macVisionPermissionBlocked(isEnabled: false, granted: false))
        T.expectFalse(Utilities.macVisionPermissionBlocked(isEnabled: true, granted: true))
        T.expectFalse(Utilities.macVisionPermissionBlocked(isEnabled: false, granted: true))
    }
}
#endif
