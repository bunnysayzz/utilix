import AppKit
import Carbon.HIToolbox
import CoreGraphics

// MARK: - Paste back into the previously focused app
//
// The Maccy/Clipy pattern, adapted to Utilix's two surfaces:
// - The palette is a non-activating panel, so the app the user was typing
//   in never deactivates. On pick we hide the panel, confirm that app is
//   still frontmost, and post a real Cmd+V chord.
// - The menu-bar popover does activate Utilix, so on pick we close it,
//   reactivate the app captured before it opened, wait until that app is
//   verifiably frontmost, settle briefly, and only then post.
//
// There is deliberately no Accessibility-role gate on the target. Web
// content, Electron fields, terminals and canvas editors report roles
// outside the native text set (or no readable role at all), and gating on
// the role silently turned most picks into copy-only. Maccy pastes by
// default and lets the target decide; so do we. The honest refusals are
// the ones we can actually know: no target app, no event-post permission,
// or Secure Input held by a password field / secure keyboard entry.

/// What a pick should do, decided before any UI hides. Pure, unit-tested.
enum PasteBackDecision: Equatable {
    case paste
    /// Nothing to paste into (Utilix itself was frontmost and no earlier
    /// app was captured). The copy stands; this is copy mode, not a fail.
    case noTarget
    /// CGPreflightPostEventAccess is false: posting would be a silent
    /// no-op, so we refuse out loud instead.
    case permissionMissing
    /// Secure Input is on (password field, secure keyboard entry).
    /// Never post into it; the user pastes by hand if they want to.
    case secureInput
}

/// What a pick did, so the surface that hosted it knows whether to
/// hide now, hide after the copied flash, or stay open with the notice.
/// Why a pick copied instead of pasting, in one short line with at
/// most one button. The old banner was a paragraph of System Settings
/// directions with no way to act on it; that is the frustration this
/// replaces. Pure values, unit-tested.
enum PasteNoticeKind: Equatable, Hashable {
    /// PostEvent access missing and Accessibility not granted either:
    /// one tap opens the exact Settings pane.
    case permission
    /// Accessibility already reads granted but PostEvent still reads
    /// false. macOS freezes the PostEvent verdict for the life of the
    /// process, so the toggle being on changes nothing until relaunch.
    /// One tap restarts Utilix.
    case restartToApply
    /// Running from Desktop/Downloads/a mounted DMG: a test copy with
    /// its own TCC identity. Granting it permission creates the
    /// duplicate-entry trap; the installed app is the one to use.
    case testCopy
    case secureInput
    case other
}

enum PasteNoticeAction: Equatable {
    case openAccessibilitySettings
    case restartUtilix
    case openInstalledUtilix

    var buttonTitle: String {
        switch self {
        case .openAccessibilitySettings: return "Open Settings"
        case .restartUtilix: return "Restart Utilix"
        case .openInstalledUtilix: return "Open Installed App"
        }
    }
}

struct PasteNoticeContent: Equatable {
    let text: String
    let kind: PasteNoticeKind
    let action: PasteNoticeAction?
}

enum PastePickResult: Equatable {
    /// Paste is in flight: hide the surface immediately.
    case pasting
    /// Copy only (Option pick, or no target app): hide like a copy.
    case copiedOnly
    /// Copied but paste refused (permission / Secure Input): stay open
    /// and show Utilities.pasteNotice.
    case blockedNotice
}

/// Detached relaunch helper command. Pure, unit-tested.
///
/// The 1.0.72 restart opened a second instance while this process was
/// still alive, then terminated this one. The second instance died
/// with it (single-instance handoff to the dying process), so Restart
/// simply quit. The fix never overlaps instances: a detached shell
/// waits for this PID to exit, then opens the same bundle fresh with
/// `open -n`. The helper is reparented to launchd when we terminate,
/// so it survives us. Bundle path and PID travel as argv, never
/// interpolated into the script, so spaces/quotes in the path are safe.
struct RelaunchCommand: Equatable {
    let executable: String
    let arguments: [String]

    static func make(pid: Int32, bundlePath: String) -> RelaunchCommand {
        RelaunchCommand(
            executable: "/bin/sh",
            arguments: [
                "-c",
                "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; "
                    + "exec /usr/bin/open -n \"$2\"",
                "utilix-relaunch",
                String(pid),
                bundlePath,
            ])
    }
}

enum PasteBack {
    /// Decision order matters for the message: a missing target is copy
    /// mode even without permission, and Secure Input is the more useful
    /// explanation when both it and the permission are missing.
    static func decide(hasTarget: Bool, postEventAccess: Bool,
                       secureInput: Bool) -> PasteBackDecision {
        guard hasTarget else { return .noTarget }
        if secureInput { return .secureInput }
        if !postEventAccess { return .permissionMissing }
        return .paste
    }

    /// A copy running outside /Applications is a test copy (Desktop,
    /// Downloads, mounted DMG, build folder). It has a different code
    /// signature, so macOS treats its permission as a different app
    /// and the Accessibility list grows a duplicate Utilix entry.
    static func isTestCopyPath(_ bundlePath: String) -> Bool {
        !bundlePath.hasPrefix("/Applications/")
    }

    /// The one-tap notice for a permission-blocked pick. Order: test
    /// copy first (never send the user to grant it anything), then the
    /// already-granted-but-frozen case (restart is the real fix), then
    /// the plain missing grant (Settings deep link).
    static func permissionNotice(axTrusted: Bool,
                                 bundlePath: String) -> PasteNoticeContent {
        if isTestCopyPath(bundlePath) {
            return PasteNoticeContent(
                text: "Copied. This is the test copy. Use the installed Utilix to auto-paste.",
                kind: .testCopy, action: .openInstalledUtilix)
        }
        if axTrusted {
            return PasteNoticeContent(
                text: "Copied. Restart Utilix to finish permission.",
                kind: .restartToApply, action: .restartUtilix)
        }
        return PasteNoticeContent(
            text: "Copied. Turn on Accessibility to auto-paste.",
            kind: .permission, action: .openAccessibilitySettings)
    }

    /// Once the user dismisses a notice kind, later picks in the same
    /// session copy quietly instead of nagging on every pick.
    static func shouldShowNotice(kind: PasteNoticeKind,
                                 dismissed: Set<PasteNoticeKind>) -> Bool {
        !dismissed.contains(kind)
    }

    /// Option+click / Option+Enter copies only (the Maccy convention,
    /// inverted: plain pick pastes, Option pick copies).
    static func isCopyOnly(modifiers: NSEvent.ModifierFlags) -> Bool {
        modifiers.contains(.option)
    }

    /// Capture rule for the paste target, applied when a surface opens,
    /// BEFORE it shows. A real other app frontmost becomes the target.
    /// Utilix itself frontmost clears the target (the pick then copies
    /// only) unless this show is chained from a surface that already
    /// captured (popover "Show all" into the palette, the translate
    /// hotkey), where the earlier capture is the whole point.
    static func capturedTargetID(frontmostID: String?, ownID: String?,
                                 previousID: String?,
                                 keepPreviousIfSelf: Bool) -> String? {
        if let frontmostID, !frontmostID.isEmpty, frontmostID != ownID {
            return frontmostID
        }
        return keepPreviousIfSelf ? previousID : nil
    }

    /// Target resolution at pick time. If a real other app is frontmost
    /// (the non-activating palette path), that app holds the focus and
    /// gets the paste, whatever was captured. Only when Utilix is
    /// frontmost (popover path) does the captured app get reactivated.
    static func targetID(frontmostID: String?, ownID: String?,
                         capturedID: String?) -> String? {
        if let frontmostID, !frontmostID.isEmpty, frontmostID != ownID {
            return frontmostID
        }
        guard let capturedID, !capturedID.isEmpty, capturedID != ownID else {
            return nil
        }
        return capturedID
    }

    /// Name of the app holding Secure Input, when the session dictionary
    /// says. Lets the notice name the holder ("Terminal has Secure
    /// Keyboard Entry on") instead of looking like a Utilix failure.
    static func secureInputHolderName() -> String? {
        guard let session = CGSessionCopyCurrentDictionary(),
              let pid = ((session as NSDictionary)["kCGSSessionSecureInputPID"]
                            as? NSNumber)?.int32Value,
              pid > 0 else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.localizedName
    }

    /// Layout-aware V keycode: the key that types "v" on the current
    /// keyboard layout, so Cmd+V is still Cmd+V on Dvorak/AZERTY instead
    /// of whatever sits at the QWERTY V position. Falls back to the ANSI
    /// V keycode (9) whenever the layout cannot be read. The
    /// Dvorak-QWERTY-Command layouts switch to QWERTY while Command is
    /// held, so for those the ANSI position is the right answer.
    static func pasteKeyCode() -> CGKeyCode {
        let ansiV: CGKeyCode = 9
        guard let sourceRef = TISCopyCurrentKeyboardLayoutInputSource() else {
            return ansiV
        }
        let source = sourceRef.takeRetainedValue()
        if let idPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) {
            let layoutID = Unmanaged<CFString>.fromOpaque(idPtr)
                .takeUnretainedValue() as String
            if layoutID.localizedCaseInsensitiveContains("Dvorak-QWERTY") {
                return ansiV
            }
        }
        guard let layoutPtr = TISGetInputSourceProperty(
                source, kTISPropertyUnicodeKeyLayoutData) else { return ansiV }
        let layoutData = Unmanaged<CFData>.fromOpaque(layoutPtr)
            .takeUnretainedValue() as Data
        // Same UCKeyTranslate shape as PaletteHotkey.translatedKeyLabel.
        return layoutData.withUnsafeBytes { ptr -> CGKeyCode in
            guard let layout = ptr.bindMemory(to: UCKeyboardLayout.self)
                .baseAddress else { return ansiV }
            for code in 0...127 {
                var deadKeyState: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(
                    layout, UInt16(code), UInt16(kUCKeyActionDown), 0,
                    UInt32(LMGetKbdType()),
                    UInt32(kUCKeyTranslateNoDeadKeysMask),
                    &deadKeyState, 4, &length, &chars)
                // 0x76 is "v", 0x56 is "V".
                if status == noErr, length == 1,
                   chars[0] == 0x76 || chars[0] == 0x56 {
                    return CGKeyCode(code)
                }
            }
            return ansiV
        }
    }
}

// MARK: - Snippet pick text

/// A snippet resolved for a palette/popover pick: tokens expanded the
/// same way typed expansion expands them, the {cursor} sentinel taken
/// out of the text and turned into a Left-arrow count to apply after
/// the paste lands. Pure, unit-tested.
struct SnippetPickText: Equatable {
    let text: String
    let cursorBackCount: Int

    static func resolve(content: String, clipboardText: String?,
                        now: Date = Date()) -> SnippetPickText {
        let resolved = SnippetTokenResolver.resolve(
            content: content, clipboardText: clipboardText, now: now)
        let sentinel = String(SnippetTokenResolver.cursorSentinel)
        guard let index = resolved.firstIndex(
                of: SnippetTokenResolver.cursorSentinel) else {
            return SnippetPickText(text: resolved, cursorBackCount: 0)
        }
        let afterCursor = resolved[resolved.index(after: index)...]
        return SnippetPickText(
            text: resolved.replacingOccurrences(of: sentinel, with: ""),
            cursorBackCount: afterCursor.count)
    }
}

// MARK: - Paste engine

/// Posts the Cmd+V once the target app is verifiably frontmost.
/// Main-queue only. The caller writes the pasteboard first (so a failed
/// paste still leaves the item ready for a manual Cmd+V) and hides its
/// UI synchronously after start() returns; the first engine tick runs
/// after that, so the chord can never land in Utilix's own search field.
final class PasteBackEngine {
    /// True while a paste is in flight. The popover's close handler
    /// reads this so its focus-yield does not race the reactivation.
    private(set) static var isPending = false

    private var generation = 0

    func start(target: NSRunningApplication, cursorBackCount: Int,
               onAbort: @escaping (PasteNoticeContent) -> Void) {
        generation += 1
        let gen = generation
        Self.isPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            self?.ensureFrontmost(
                gen: gen, target: target, cursorBackCount: cursorBackCount,
                deadline: Date().addingTimeInterval(1.0),
                activatedAt: nil, onAbort: onAbort)
        }
    }

    private func ensureFrontmost(gen: Int, target: NSRunningApplication,
                                 cursorBackCount: Int, deadline: Date,
                                 activatedAt: Date?,
                                 onAbort: @escaping (PasteNoticeContent) -> Void) {
        guard gen == generation else { return }
        if target.isTerminated {
            abort(gen: gen, onAbort: onAbort, notice: PasteNoticeContent(
                text: "Copied. That app quit. Press Cmd+V.",
                kind: .other, action: nil))
            return
        }
        let front = NSWorkspace.shared.frontmostApplication
        if isFrontmost(front, target: target) {
            // Settle: activation and key-window/first-responder restore
            // are not the same instant, and posting into that gap is the
            // classic beep. Then wait for physical modifiers to lift.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.waitForModifiers(
                    gen: gen, target: target,
                    cursorBackCount: cursorBackCount,
                    deadline: Date().addingTimeInterval(0.6),
                    onAbort: onAbort)
            }
            return
        }
        // A third app frontmost well after we asked for the target means
        // the user switched away mid-pick. Pasting into whatever they
        // switched to would be worse than not pasting.
        if let front, front.bundleIdentifier != Bundle.main.bundleIdentifier,
           let activatedAt, Date() > activatedAt.addingTimeInterval(0.3) {
            abort(gen: gen, onAbort: onAbort, notice: PasteNoticeContent(
                text: "Copied. You switched apps. Press Cmd+V.",
                kind: .other, action: nil))
            return
        }
        if Date() > deadline {
            abort(gen: gen, onAbort: onAbort, notice: PasteNoticeContent(
                text: "Copied. \(target.localizedName ?? "That app") did not come forward. Press Cmd+V.",
                kind: .other, action: nil))
            return
        }
        var nextActivatedAt = activatedAt
        if activatedAt == nil {
            // Cooperative activation (macOS 14+): the active app yields
            // to the target, then the target activates. On the palette
            // path Utilix is not active and this branch never runs,
            // because the target is already frontmost.
            if NSApp.isActive, #available(macOS 14.0, *) {
                NSApp.yieldActivation(to: target)
            }
            _ = target.activate(options: [])
            nextActivatedAt = Date()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) { [weak self] in
            self?.ensureFrontmost(
                gen: gen, target: target, cursorBackCount: cursorBackCount,
                deadline: deadline, activatedAt: nextActivatedAt,
                onAbort: onAbort)
        }
    }

    private func isFrontmost(_ front: NSRunningApplication?,
                             target: NSRunningApplication) -> Bool {
        guard let front else { return false }
        if front.processIdentifier == target.processIdentifier { return true }
        // Same bundle, different process (helper/relaunch): still the
        // app the user came from. Never Utilix itself.
        guard let frontID = front.bundleIdentifier,
              frontID != Bundle.main.bundleIdentifier else { return false }
        return frontID == target.bundleIdentifier
    }

    /// A held Shift/Option/Control would turn the chord into
    /// paste-and-match-style or worse in some apps. Wait briefly for
    /// the user's fingers to lift; the event flags are set explicitly
    /// either way, so a timeout still posts.
    private func waitForModifiers(gen: Int, target: NSRunningApplication,
                                  cursorBackCount: Int, deadline: Date,
                                  onAbort: @escaping (PasteNoticeContent) -> Void) {
        guard gen == generation else { return }
        let held = CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskShift, .maskAlternate, .maskControl, .maskCommand])
        if held.isEmpty || Date() > deadline {
            postChord(gen: gen, target: target,
                      cursorBackCount: cursorBackCount, onAbort: onAbort)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
            self?.waitForModifiers(
                gen: gen, target: target, cursorBackCount: cursorBackCount,
                deadline: deadline, onAbort: onAbort)
        }
    }

    private func postChord(gen: Int, target: NSRunningApplication,
                           cursorBackCount: Int,
                           onAbort: @escaping (PasteNoticeContent) -> Void) {
        guard gen == generation else { return }
        // Last-moment re-checks: focus or Secure Input can change while
        // we wait, and posting into Utilix or a password field is the
        // exact failure this file exists to prevent.
        let front = NSWorkspace.shared.frontmostApplication
        guard isFrontmost(front, target: target) else {
            abort(gen: gen, onAbort: onAbort, notice: PasteNoticeContent(
                text: "Copied. Focus moved. Press Cmd+V.",
                kind: .other, action: nil))
            return
        }
        if IsSecureEventInputEnabled() {
            let holder = PasteBack.secureInputHolderName()
            abort(gen: gen, onAbort: onAbort, notice: PasteNoticeContent(
                text: "Copied. Secure Input is on"
                    + (holder.map { " in \($0)" } ?? "") + ". Press Cmd+V.",
                kind: .secureInput, action: nil))
            return
        }
        guard CGPreflightPostEventAccess() else {
            abort(gen: gen, onAbort: onAbort, notice: PasteBack.permissionNotice(
                axTrusted: AccessibilityPermission.isTrusted(),
                bundlePath: Bundle.main.bundlePath))
            return
        }

        let source = CGEventSource(stateID: .combinedSessionState)
        // Keep the user's real keyboard from interleaving with the
        // synthetic chord (the Maccy/Clipy suppression filter).
        source?.setLocalEventsFilterDuringSuppressionState(
            [.permitLocalMouseEvents, .permitSystemDefinedEvents],
            state: .eventSuppressionStateSuppressionInterval)
        // Real Command down/up bracketing the V, not a flag-only chord:
        // Chromium-class targets misfire on flag-only chords. The
        // 0x000008 bit is the device-dependent left-Command flag.
        let cmdFlags = CGEventFlags(
            rawValue: CGEventFlags.maskCommand.rawValue | 0x000008)
        let vKey = PasteBack.pasteKeyCode()
        post(source: source, key: 55, flags: cmdFlags, keyDown: true)
        post(source: source, key: vKey, flags: cmdFlags, keyDown: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            guard let self, gen == self.generation else { return }
            self.post(source: source, key: vKey, flags: cmdFlags, keyDown: false)
            self.post(source: source, key: 55, flags: [], keyDown: false)
            self.finish(gen: gen, source: source,
                        cursorBackCount: cursorBackCount)
        }
    }

    /// After the paste: walk the caret back over the text that followed
    /// a snippet's {cursor} token, then close out the pending flag.
    private func finish(gen: Int, source: CGEventSource?,
                        cursorBackCount: Int) {
        let steps = min(max(cursorBackCount, 0), 5000)
        guard steps > 0 else {
            if gen == generation { Self.isPending = false }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, gen == self.generation else { return }
            for _ in 0..<steps {
                self.post(source: source, key: 123, flags: [], keyDown: true)
                self.post(source: source, key: 123, flags: [], keyDown: false)
            }
            Self.isPending = false
        }
    }

    private func post(source: CGEventSource?, key: CGKeyCode,
                      flags: CGEventFlags, keyDown: Bool) {
        guard let event = CGEvent(keyboardEventSource: source,
                                  virtualKey: key, keyDown: keyDown)
        else { return }
        event.flags = flags
        event.post(tap: .cgSessionEventTap)
    }

    private func abort(gen: Int, onAbort: (PasteNoticeContent) -> Void,
                       notice: PasteNoticeContent) {
        guard gen == generation else { return }
        Self.isPending = false
        // If Utilix is still frontmost with nothing on screen, hand
        // focus back to the previous app instead of stranding the next
        // keystroke in an app with no key window.
        let anyWindowUp = NSApplication.shared.windows.contains { $0.isVisible }
        if NSApp.isActive, !anyWindowUp {
            NSApplication.shared.hide(nil)
        }
        onAbort(notice)
    }
}
