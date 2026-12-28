import Cocoa
import SwiftUI
import Carbon.HIToolbox

// MARK: - HotkeyRecorder (Settings combo capture)
//
// SwiftUI bridge over a focusable NSView that captures the NEXT keypress as a
// combo. The method is sindresorhus/KeyboardShortcuts' RecorderCocoa (the
// reference implementation every Mac app with a recorder follows), adapted to
// this app's Carbon storage: the view reports keyCode + Carbon modifiers,
// never NSEvent objects, so the model stays UI-free.
//
// What was actually broken, measured: the view reported NO intrinsic size, so
// SwiftUI laid the pill out at 0x0pt and the row showed an empty hole where
// the record button should be ("not loading properly"). `pillSize` below is
// the single source of the control's size, `intrinsicContentSize` and
// `sizeThatFits` both return it, and `Tests/UtilixTests/HotkeyRecorderTests`
// hosts the real control and fails if it ever measures zero again.
//
// Two other things follow RecorderCocoa rather than the old keyDown path:
// recording runs on a LOCAL EVENT MONITOR, so the capture does not depend on
// the view holding first responder and menu key equivalents (⌘S, ⌘W, …)
// cannot fire while the user is recording one; and the pill is discarded in
// `draw` with the frame left alone (the old draw called setFrameSize on
// itself, fighting whatever SwiftUI had laid out).
//
// Behavior contract (rules pinned by test in `HotkeyRecorderInput`):
// - Click (or Tab-focus + Space/Enter) arms recording; the pill reads
//   "Press keys…" while armed.
// - Esc cancels (never recorded — validation rejects it too).
// - Delete/Backspace with no modifiers clears to ⌘Space (the default),
//   matching RecorderCocoa's clear gesture.
// - Tab alone leaves the field and moves focus on; ⌘Tab records.
// - Bare keys / shift-only never commit (validation reason surfaces inline).
// - Clicking away / window resign disarms without committing.
// - Reserved + menu conflicts surface as amber warnings (non-blocking —
//   Carbon registration is the real arbiter, same as RecorderCocoa's
//   warn policy).

/// What one keystroke means to an armed recorder. Pure (unit-tested) so the
/// rules can be exercised without an event stream, and so the view below only
/// has to route events at it. The rules are RecorderCocoa's:
///
/// - Esc cancels recording (never a commit).
/// - Bare Delete/Backspace clears back to the default combo; with a modifier
///   it is an ordinary key.
/// - Tab alone leaves the field so focus moves on (the event is NOT swallowed).
/// - Everything else goes through `PaletteHotkey.validationError`, so bare
///   keys and shift-only combos are refused with the model's own reason.
///   One deliberate difference from RecorderCocoa: a bare function key is
///   refused here too, because Carbon would then swallow an F-key system-wide.
enum HotkeyRecorderInput: Equatable {
    case cancel
    case clearToDefault
    case passThrough
    case reject(String)
    case commit(PaletteHotkey)

    static func decision(keyCode: Int, modifiers: UInt32) -> HotkeyRecorderInput {
        if keyCode == Int(kVK_Escape) { return .cancel }
        if modifiers == 0, keyCode == Int(kVK_Delete) || keyCode == Int(kVK_ForwardDelete) {
            return .clearToDefault
        }
        if modifiers == 0, keyCode == Int(kVK_Tab) { return .passThrough }
        if let reason = PaletteHotkey.validationError(keyCode: keyCode, modifiers: modifiers) {
            return .reject(reason)
        }
        return .commit(PaletteHotkey(keyCode: keyCode, modifiers: modifiers))
    }
}

struct HotkeyRecorder: NSViewRepresentable {
    /// Live combo (drives the pill). Nil renders the explicit unbound
    /// state — never a placeholder combo (a placeholder here once painted
    /// ⌘Space on every unbound row). Written only via onCommit.
    var current: PaletteHotkey?
    /// Called with a VALIDATED combo (model validation already passed).
    var onCommit: (PaletteHotkey) -> Void
    /// Called with the plain-language reason when validation rejects.
    var onReject: (String) -> Void
    /// Amber non-blocking warnings (reserved/menu conflicts).
    var onWarn: (String?) -> Void
    /// Focus/active appearance.
    var scale: CGFloat = 1

    func makeNSView(context: Context) -> RecorderView {
        let v = RecorderView()
        v.onCommit = onCommit
        v.onReject = onReject
        v.onWarn = onWarn
        v.refreshDisplay(current: current, scale: scale)
        return v
    }

    func updateNSView(_ v: RecorderView, context: Context) {
        v.onCommit = onCommit
        v.onReject = onReject
        v.onWarn = onWarn
        // Never stomp mid-recording display with the stored value: while
        // armed the pill shows live modifiers, not last commit.
        if !v.isRecording {
            v.refreshDisplay(current: current, scale: scale)
        }
        v.displayScale = scale
        v.invalidateIntrinsicContentSize()
        v.needsDisplay = true
    }

    /// The size SwiftUI should give the pill. Without this the view has no
    /// intrinsic size in a plain HStack and gets a zero-width slot.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RecorderView, context: Context) -> CGSize? {
        nsView.pillSize
    }

    final class RecorderView: NSView {
        var onCommit: ((PaletteHotkey) -> Void)?
        var onReject: ((String) -> Void)?
        var onWarn: ((String?) -> Void)?
        var displayScale: CGFloat = 1

        private(set) var isRecording = false
        private var displayCombo: PaletteHotkey? = nil
        private var liveModifiers: NSEvent.ModifierFlags = []
        private var tracking: NSTrackingArea?
        /// Live only while armed: the recorder must capture keys no matter
        /// who holds first responder, and must swallow them before the menu
        /// gets a chance at a key equivalent.
        private var monitor: Any?

        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            resetTracking()
            // Replace, don't stack: a view that moves between Settings
            // windows (tab switches) would otherwise collect one observer
            // per move and disarm several times per resign.
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowResigned),
                name: NSWindow.didResignKeyNotification, object: window)
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
            removeMonitor()
        }

        @objc private func windowResigned() {
            if isRecording { disarm() }
        }

        private func resetTracking() {
            if let t = tracking { removeTrackingArea(t) }
            tracking = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .mouseEnteredAndExited],
                                      owner: self, userInfo: nil)
            if let t = tracking { addTrackingArea(t) }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            resetTracking()
        }

        // MARK: - Text + size (one source for both)

        /// What the pill says right now, plus whether it is the explicit
        /// unbound state (secondary tone, "+ Record").
        private var displayText: (text: String, isUnbound: Bool) {
            if isRecording {
                let mods = PaletteHotkey.glyphs(for: PaletteHotkey.carbonModifiers(from: liveModifiers))
                return (mods.isEmpty ? "Press keys…" : "\(mods)…", false)
            }
            if let combo = displayCombo { return (combo.displayString, false) }
            return ("+ Record", true)
        }

        private var textFont: NSFont { .systemFont(ofSize: 11 * displayScale, weight: .medium) }

        /// The pill's real size: the text plus its padding, never zero.
        var pillSize: NSSize {
            let size = (displayText.text as NSString).size(withAttributes: [.font: textFont])
            let padX: CGFloat = 10 * displayScale
            return NSSize(width: ceil(size.width + padX * 2), height: 24 * displayScale)
        }

        override var intrinsicContentSize: NSSize { pillSize }

        func refreshDisplay(current: PaletteHotkey?, scale: CGFloat) {
            displayCombo = current
            displayScale = scale
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }

        // MARK: - Arming

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            arm()
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            // Tab-focused + Space/Enter arms like a button (keyboard-only path).
            if !isRecording, event.keyCode == 49 || event.keyCode == 36,
               event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                arm()
                return true
            }
            return super.performKeyEquivalent(with: event)
        }

        override func resignFirstResponder() -> Bool {
            if isRecording { disarm() }
            return super.resignFirstResponder()
        }

        private func arm() {
            guard !isRecording else { return }
            isRecording = true
            liveModifiers = []
            onWarn?(nil)
            invalidateIntrinsicContentSize()
            needsDisplay = true
            installMonitor()
            // VoiceOver + keyboard users: the pill announces its state.
            setAccessibilityLabel("Recording shortcut. Press keys, Escape to cancel.")
        }

        private func disarm() {
            removeMonitor()
            isRecording = false
            liveModifiers = []
            invalidateIntrinsicContentSize()
            needsDisplay = true
            setAccessibilityLabel(nil)
        }

        /// Ends recording, gives focus back so Tab order continues past the
        /// pill, and repaints.
        private func finishRecording() {
            if window?.firstResponder === self { window?.makeFirstResponder(nil) }
            disarm()
        }

        // MARK: - Capture (local event monitor)

        /// Local monitors see this app's events, which is exactly the window
        /// the recorder is used in: Settings is active while the user records.
        private func installMonitor() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.keyDown, .flagsChanged, .leftMouseUp, .rightMouseUp]
            ) { [weak self] event in
                guard let self, self.isRecording else { return event }
                return self.handle(event)
            }
        }

        private func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        /// Returns nil to swallow the event (the recorder owns it), the event
        /// itself to let it through (clicks, Tab so focus keeps moving).
        private func handle(_ event: NSEvent) -> NSEvent? {
            switch event.type {
            case .flagsChanged:
                liveModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift, .capsLock])
                invalidateIntrinsicContentSize()
                needsDisplay = true
                return nil
            case .leftMouseUp, .rightMouseUp:
                // Mouse monitoring ends recording on an outside click and
                // never swallows the click itself: a swallowed mouse-up is a
                // dead button (RecorderCocoa's rule, kept).
                let point = convert(event.locationInWindow, from: nil)
                if !bounds.insetBy(dx: -4, dy: -4).contains(point) { finishRecording() }
                return event
            default:
                break
            }

            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let carbon = PaletteHotkey.carbonModifiers(from: flags)
            switch HotkeyRecorderInput.decision(keyCode: Int(event.keyCode), modifiers: carbon) {
            case .cancel:
                finishRecording()
                return nil
            case .passThrough:
                // Tab alone: stop recording, let focus move on.
                finishRecording()
                return event
            case .clearToDefault:
                finishRecording()
                onCommit?(.default)
                return nil
            case .reject(let reason):
                onReject?(reason)
                NSSound.beep()
                // Stay armed (RecorderCocoa stays open on invalid input) so
                // the user can immediately press a valid combo.
                return nil
            case .commit(let combo):
                // Warn-only conflicts (registration arbitrates, like warn policy).
                var warnings: [String] = []
                if let r = PaletteHotkey.reservedConflict(keyCode: combo.keyCode, modifiers: combo.modifiers) {
                    warnings.append(r)
                }
                if let m = PaletteHotkey.menuConflict(keyCode: combo.keyCode, modifiers: combo.modifiers,
                                                      in: NSApp.mainMenu) {
                    warnings.append(m)
                }
                onWarn?(warnings.isEmpty ? nil : warnings.joined(separator: " "))
                finishRecording()
                displayCombo = combo
                invalidateIntrinsicContentSize()
                needsDisplay = true
                onCommit?(combo)
                return nil
            }
        }

        // MARK: - Drawing (pill: keycaps + focus ring, token-styled)

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            let s = displayScale
            let (text, isUnbound) = displayText
            let attrs: [NSAttributedString.Key: Any] = [
                .font: textFont,
                .foregroundColor: isRecording ? NSColor(UXColors.ember)
                    : (isUnbound ? NSColor.secondaryLabelColor : NSColor.labelColor),
            ]
            // Always the pill's own size, centered in whatever slot SwiftUI
            // gave (normally exactly that size). Never resized from inside
            // draw: that is layout's job.
            let pill = NSRect(x: (bounds.width - pillSize.width) / 2,
                              y: (bounds.height - pillSize.height) / 2,
                              width: pillSize.width, height: pillSize.height)
            let path = NSBezierPath(roundedRect: pill, xRadius: 6 * s, yRadius: 6 * s)
            NSColor.controlBackgroundColor.setFill()
            path.fill()
            NSColor.separatorColor.withAlphaComponent(0.6).setStroke()
            path.lineWidth = 1
            path.stroke()
            if window?.firstResponder == self || isRecording {
                NSColor(UXColors.ember).setStroke()
                // Inside the pill: the row gives exactly this height, so a ring
                // drawn outside the bounds would be clipped.
                let ring = NSBezierPath(roundedRect: pill.insetBy(dx: 1, dy: 1),
                                        xRadius: 5 * s, yRadius: 5 * s)
                ring.lineWidth = 2
                ring.stroke()
            }
            let size = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(at: NSPoint(x: pill.minX + 10 * s,
                                                y: pill.midY - size.height / 2),
                                    withAttributes: attrs)
        }

        // MARK: - Accessibility

        override func accessibilityRole() -> NSAccessibility.Role? { .button }
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityLabel() -> String? {
            accessibilityLabelOverride
                ?? displayCombo.map { "Summon shortcut, currently \($0.displayString). Activate to record a new one." }
                ?? "No shortcut bound. Activate to record one."
        }
        override func accessibilityPerformPress() -> Bool {
            arm()
            return true
        }
        private var accessibilityLabelOverride: String?
        override func setAccessibilityLabel(_ label: String?) {
            accessibilityLabelOverride = label
            super.setAccessibilityLabel(label)
        }
    }
}
