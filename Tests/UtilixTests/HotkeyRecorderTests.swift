import AppKit
import Foundation
import SwiftUI
#if DEBUG
@testable import UtilixCore

// MARK: - Shortcut recorder (Settings)
//
// The recorder is a custom NSView pill bridged into Settings. The owner
// reported that it does not load properly, so the first test here does what
// the annotate-toolbar test does: host the REAL control and read the size
// SwiftUI lays it out at. A representable whose view reports no intrinsic
// size gets a zero-width slot, and a zero-width slot is exactly what "the
// record button does not load" looks like.
//
// The second test pins the key rules. They used to live inside the view's
// keyDown, where nothing could exercise them without an event stream; they
// are a pure classifier now, adapted from sindresorhus/KeyboardShortcuts'
// RecorderCocoa (the reference implementation for this control).

func runHotkeyRecorderTests() {

    T.run("the recorder reports the size of its pill") {
        func measure(_ current: PaletteHotkey?) -> CGSize {
            let view = HotkeyRecorder(current: current,
                                      onCommit: { _ in },
                                      onReject: { _ in },
                                      onWarn: { _ in })
            return NSHostingView(rootView: view).fittingSize
        }
        // Unbound ("+ Record") and bound (⌘Space) both have to be real
        // controls: measured before the fix, both came back 0pt wide.
        for (name, combo) in [("unbound", PaletteHotkey?.none),
                              ("bound", PaletteHotkey?.some(.default))] {
            let size = measure(combo)
            T.expect(size.width >= 60,
                     "\(name) pill measured \(size.width)pt wide, needs a real slot")
            T.expect(size.height >= 18 && size.height <= 28,
                     "\(name) pill measured \(size.height)pt tall")
        }
        // A long combo must not blow the row up: the pill grows, the row
        // budget in Settings is a trailing control.
        let wide = measure(PaletteHotkey(keyCode: 105, modifiers: 0x1000 | 0x0800 | 0x0200 | 0x0100))
        T.expect(wide.width <= 240, "long combo pill measured \(wide.width)pt wide")
    }

    T.run("the recorder's key rules match the reference recorder") {
        // Esc cancels: never a commit, never a beep.
        T.expectEqual(HotkeyRecorderInput.decision(keyCode: 53, modifiers: 0), .cancel)
        T.expectEqual(HotkeyRecorderInput.decision(keyCode: 53, modifiers: 0x1000), .cancel)
        // Bare Delete/Backspace clears to the default (RecorderCocoa's clear
        // gesture, wired to this app's ⌘Space reset).
        T.expectEqual(HotkeyRecorderInput.decision(keyCode: 51, modifiers: 0), .clearToDefault)
        T.expectEqual(HotkeyRecorderInput.decision(keyCode: 117, modifiers: 0), .clearToDefault)
        // ...but Delete WITH a modifier is a recordable combo, not a clear.
        T.expectEqual(HotkeyRecorderInput.decision(keyCode: 51, modifiers: 0x1000),
                      .commit(PaletteHotkey(keyCode: 51, modifiers: 0x1000)))
        // Tab alone leaves the field so focus moves on; ⌘Tab is a combo.
        T.expectEqual(HotkeyRecorderInput.decision(keyCode: 48, modifiers: 0), .passThrough)
        T.expectEqual(HotkeyRecorderInput.decision(keyCode: 48, modifiers: 0x1000),
                      .commit(PaletteHotkey(keyCode: 48, modifiers: 0x1000)))
        // Bare keys and shift-only are rejected with a reason, still armed.
        for (code, mods) in [(35, UInt32(0)), (35, UInt32(0x0200)), (49, UInt32(0))] {
            guard case .reject(let reason) = HotkeyRecorderInput.decision(keyCode: code, modifiers: mods) else {
                T.fail("keyCode \(code)/mods \(mods) must be rejected")
                continue
            }
            T.expect(!reason.isEmpty, "rejection carries a reason")
        }
        // A real combo commits, with the model's own validation intact.
        let controlOptionP = UInt32(0x1000 | 0x0800)
        T.expectEqual(HotkeyRecorderInput.decision(keyCode: 35, modifiers: controlOptionP),
                      .commit(PaletteHotkey(keyCode: 35, modifiers: controlOptionP)))
    }
}
#endif
