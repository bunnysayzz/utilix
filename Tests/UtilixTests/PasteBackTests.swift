import Foundation
import AppKit
#if DEBUG
@testable import UtilixCore

func runPasteBackTests() {

    T.run("paste decision: target, permission and secure input all clear") {
        T.expectEqual(
            PasteBack.decide(hasTarget: true, postEventAccess: true,
                             secureInput: false),
            .paste)
    }

    T.run("paste decision: no target is copy mode, not a failure") {
        T.expectEqual(
            PasteBack.decide(hasTarget: false, postEventAccess: true,
                             secureInput: false),
            .noTarget)
        // Even with permission missing and Secure Input on, no target
        // still reads as copy mode: there was nowhere to paste.
        T.expectEqual(
            PasteBack.decide(hasTarget: false, postEventAccess: false,
                             secureInput: true),
            .noTarget)
    }

    T.run("paste decision: secure input refuses before permission") {
        T.expectEqual(
            PasteBack.decide(hasTarget: true, postEventAccess: true,
                             secureInput: true),
            .secureInput)
        T.expectEqual(
            PasteBack.decide(hasTarget: true, postEventAccess: false,
                             secureInput: true),
            .secureInput)
    }

    T.run("paste decision: missing event-post access refuses out loud") {
        T.expectEqual(
            PasteBack.decide(hasTarget: true, postEventAccess: false,
                             secureInput: false),
            .permissionMissing)
    }

    T.run("option pick copies only, plain pick pastes") {
        T.expect(PasteBack.isCopyOnly(modifiers: [.option]),
                 "Option held means copy only")
        T.expect(PasteBack.isCopyOnly(modifiers: [.option, .shift]),
                 "Option with anything else still copies only")
        T.expectFalse(PasteBack.isCopyOnly(modifiers: []),
                      "plain click/Enter pastes")
        T.expectFalse(PasteBack.isCopyOnly(modifiers: [.command]),
                      "Command alone is not the copy-only modifier")
        T.expectFalse(PasteBack.isCopyOnly(modifiers: [.shift]),
                      "Shift alone pastes")
    }

    T.run("capture: a real other app frontmost becomes the paste target") {
        T.expectEqual(
            PasteBack.capturedTargetID(
                frontmostID: "com.apple.TextEdit", ownID: "com.utilix.menubar",
                previousID: "com.apple.Safari", keepPreviousIfSelf: false),
            "com.apple.TextEdit")
    }

    T.run("capture: Utilix frontmost on a fresh show clears the target") {
        // Palette opened from Settings: pasting into a stale app from an
        // earlier session would be wrong, so the pick copies only.
        T.expectEqual(
            PasteBack.capturedTargetID(
                frontmostID: "com.utilix.menubar", ownID: "com.utilix.menubar",
                previousID: "com.apple.TextEdit", keepPreviousIfSelf: false),
            nil)
        T.expectEqual(
            PasteBack.capturedTargetID(
                frontmostID: nil, ownID: "com.utilix.menubar",
                previousID: "com.apple.TextEdit", keepPreviousIfSelf: false),
            nil)
    }

    T.run("capture: chained show keeps the earlier capture") {
        // Popover "Show all" into the palette, translate hotkey: Utilix
        // is frontmost by now, the captured app is the whole point.
        T.expectEqual(
            PasteBack.capturedTargetID(
                frontmostID: "com.utilix.menubar", ownID: "com.utilix.menubar",
                previousID: "com.apple.TextEdit", keepPreviousIfSelf: true),
            "com.apple.TextEdit")
        // But a real other app frontmost still wins over the chain.
        T.expectEqual(
            PasteBack.capturedTargetID(
                frontmostID: "com.apple.Safari", ownID: "com.utilix.menubar",
                previousID: "com.apple.TextEdit", keepPreviousIfSelf: true),
            "com.apple.Safari")
    }

    T.run("target: frontmost other app wins, captured is the fallback") {
        // Palette path: focus never left the target, paste there.
        T.expectEqual(
            PasteBack.targetID(frontmostID: "com.apple.Safari",
                               ownID: "com.utilix.menubar",
                               capturedID: "com.apple.TextEdit"),
            "com.apple.Safari")
        // Popover path: Utilix frontmost, reactivate the captured app.
        T.expectEqual(
            PasteBack.targetID(frontmostID: "com.utilix.menubar",
                               ownID: "com.utilix.menubar",
                               capturedID: "com.apple.TextEdit"),
            "com.apple.TextEdit")
        // Nothing captured and Utilix frontmost: copy only.
        T.expectEqual(
            PasteBack.targetID(frontmostID: "com.utilix.menubar",
                               ownID: "com.utilix.menubar",
                               capturedID: nil),
            nil)
        // A captured Utilix is never a target.
        T.expectEqual(
            PasteBack.targetID(frontmostID: nil,
                               ownID: "com.utilix.menubar",
                               capturedID: "com.utilix.menubar"),
            nil)
    }

    T.run("snippet pick resolves date and clipboard tokens") {
        let now = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01 UTC
        let resolved = SnippetPickText.resolve(
            content: "on {date} clip: {clipboard}",
            clipboardText: "hello", now: now)
        T.expect(resolved.text.hasPrefix("on 20"),
                 "date token resolved, got \(resolved.text)")
        T.expect(resolved.text.hasSuffix("clip: hello"),
                 "clipboard token resolved, got \(resolved.text)")
        T.expectEqual(resolved.cursorBackCount, 0)
    }

    T.run("snippet pick turns {cursor} into a caret walk-back") {
        let resolved = SnippetPickText.resolve(
            content: "Dear {cursor}, thanks",
            clipboardText: nil)
        T.expectEqual(resolved.text, "Dear , thanks")
        T.expectEqual(resolved.cursorBackCount, ", thanks".count)
    }

    T.run("snippet pick keeps escaped and unknown tokens literal") {
        let resolved = SnippetPickText.resolve(
            content: "{{date}} and {nope}",
            clipboardText: nil)
        T.expectEqual(resolved.text, "{date} and {nope}")
        T.expectEqual(resolved.cursorBackCount, 0)
    }

    T.run("snippet pick with no tokens is the content itself") {
        let resolved = SnippetPickText.resolve(
            content: "plain snippet", clipboardText: "ignored")
        T.expectEqual(resolved, SnippetPickText(text: "plain snippet",
                                                 cursorBackCount: 0))
    }

    T.run("permission notice: missing grant is one tap to Settings") {
        let notice = PasteBack.permissionNotice(
            axTrusted: false, bundlePath: "/Applications/Utilix.app")
        T.expectEqual(notice.kind, .permission)
        T.expectEqual(notice.action, .openAccessibilitySettings)
        T.expect(notice.text.count < 60, "short banner, got: \(notice.text)")
    }

    T.run("permission notice: already granted means restart, not Settings") {
        // Accessibility on but PostEvent frozen false for this process:
        // sending the user back to the toggle is the frustration loop.
        let notice = PasteBack.permissionNotice(
            axTrusted: true, bundlePath: "/Applications/Utilix.app")
        T.expectEqual(notice.kind, .restartToApply)
        T.expectEqual(notice.action, .restartUtilix)
    }

    T.run("permission notice: test copy never gets sent to Settings") {
        for path in ["/Users/x/Desktop/Utilix.app",
                     "/Users/x/Downloads/Utilix.app",
                     "/Volumes/Utilix/Utilix.app"] {
            let notice = PasteBack.permissionNotice(
                axTrusted: false, bundlePath: path)
            T.expectEqual(notice.kind, .testCopy)
            T.expectEqual(notice.action, .openInstalledUtilix)
        }
        // Even with Accessibility granted, a test copy is a test copy.
        T.expectEqual(
            PasteBack.permissionNotice(
                axTrusted: true,
                bundlePath: "/Users/x/Desktop/Utilix.app").kind,
            .testCopy)
        T.expectFalse(PasteBack.isTestCopyPath("/Applications/Utilix.app"),
                      "installed app is not a test copy")
    }

    T.run("dismissed notice kind does not nag again this session") {
        T.expect(PasteBack.shouldShowNotice(kind: .permission, dismissed: []),
                 "first time shows")
        T.expectFalse(
            PasteBack.shouldShowNotice(kind: .permission,
                                       dismissed: [.permission]),
            "dismissed kind stays quiet")
        T.expect(
            PasteBack.shouldShowNotice(kind: .secureInput,
                                       dismissed: [.permission]),
            "other kinds still show")
    }

    T.run("relaunch waits for this pid, then opens same bundle fresh") {
        let cmd = RelaunchCommand.make(
            pid: 4242, bundlePath: "/Applications/Utilix.app")
        T.expectEqual(cmd.executable, "/bin/sh")
        T.expectEqual(cmd.arguments.count, 5)
        T.expect(cmd.arguments[1].contains("kill -0"),
                 "helper waits for the old process to exit")
        T.expect(cmd.arguments[1].contains("open -n"),
                 "helper opens a fresh instance after exit")
        T.expectEqual(cmd.arguments[3], "4242")
        T.expectEqual(cmd.arguments[4], "/Applications/Utilix.app")
    }

    T.run("relaunch keeps odd bundle paths as argv, never in script") {
        let path = "/Users/a b/Utilix 'test'.app"
        let cmd = RelaunchCommand.make(pid: 7, bundlePath: path)
        T.expectEqual(cmd.arguments.last, path)
        T.expectFalse(cmd.arguments[1].contains(path),
                      "path must not be interpolated into the script")
    }
}
#endif
