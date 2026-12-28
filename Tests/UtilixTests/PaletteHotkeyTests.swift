import Cocoa
import Foundation
#if DEBUG
@testable import UtilixCore

// Phase 3.1: PaletteHotkey — the remappable summon combo. Pure model:
// persistence round-trip, flag mapping, validation, display, conflicts.
// (Registration + recorder UI are covered by build + manual pass.)
func runPaletteHotkeyTests() {

    T.run("default is Cmd+Space, historic behavior unchanged") {
        let d = PaletteHotkey.default
        T.expectEqual(d.keyCode, 49, "kVK_Space")
        T.expectEqual(d.displayString, "⌘Space")
        T.expectEqual(d.keycapPieces, ["⌘", "Space"])
    }

    T.run("round-trips through UserDefaults, corrupt falls back to default") {
        let d = UserDefaults.standard
        let key = PaletteHotkey.userDefaultsKey
        let old = d.object(forKey: key)
        defer {
            if let old { d.set(old, forKey: key) } else { d.removeObject(forKey: key) }
        }
        // Carbon bits: cmd=256 shift=512 option=2048 control=4096
        // (1024 is alphaLock, never a hotkey modifier).
        let combo = PaletteHotkey(keyCode: 35, modifiers: 6144) // ⌃⌥P
        combo.save()
        T.expectEqual(PaletteHotkey.load(), combo)
        d.set("garbage-not-json".data(using: .utf8)!, forKey: key)
        T.expectEqual(PaletteHotkey.load(), .default)
        d.set(Data([0x01, 0x02]), forKey: key)
        T.expectEqual(PaletteHotkey.load(), .default)
        d.removeObject(forKey: key)
        T.expectEqual(PaletteHotkey.load(), .default)
    }

    T.run("invalid stored combos heal to default instead of stranding") {
        let d = UserDefaults.standard
        let key = PaletteHotkey.userDefaultsKey
        let old = d.object(forKey: key)
        defer {
            if let old { d.set(old, forKey: key) } else { d.removeObject(forKey: key) }
        }
        PaletteHotkey(keyCode: 53, modifiers: 0).save() // bare Escape
        T.expectEqual(PaletteHotkey.load(), .default)
    }

    T.run("validation: bare keys, esc, and tab rejected with reasons") {
        T.expectNil(PaletteHotkey.validationError(keyCode: 35, modifiers: 256))
        T.expectNil(PaletteHotkey.validationError(keyCode: 49, modifiers: 768))
        T.expect(PaletteHotkey.validationError(keyCode: 35, modifiers: 0) != nil)
        T.expect(PaletteHotkey.validationError(keyCode: 35, modifiers: 512) != nil,
                  "shift alone must not count (RecorderCocoa rule)")
        T.expect(PaletteHotkey.validationError(keyCode: 53, modifiers: 256) != nil)
        T.expect(PaletteHotkey.validationError(keyCode: 48, modifiers: 0) != nil,
                  "bare Tab would break text fields")
        T.expectNil(PaletteHotkey.validationError(keyCode: 48, modifiers: 256))
    }

    T.run("flag mapping round-trips both directions") {
        let carbon: UInt32 = 256 | 512 | 2048 | 4096 // ⌘⇧⌥⌃
        let flags = PaletteHotkey.eventModifiers(from: carbon)
        T.expectEqual(PaletteHotkey.carbonModifiers(from: flags), carbon)
        T.expectEqual(PaletteHotkey.carbonModifiers(from: []), 0)
        T.expectFalse(PaletteHotkey.hasRealModifier(512), "shift alone")
        T.expect(PaletteHotkey.hasRealModifier(256))
        T.expect(PaletteHotkey.hasRealModifier(4096))
        T.expect(PaletteHotkey.hasRealModifier(2048))
    }

    T.run("display: glyph order and fallback labels") {
        T.expectEqual(PaletteHotkey.glyphs(for: 256), "⌘")
        T.expectEqual(PaletteHotkey.glyphs(for: 256 | 512 | 2048 | 4096), "⌃⌥⇧⌘")
        T.expectEqual(PaletteHotkey.glyphs(for: 0), "")
        T.expectEqual(PaletteHotkey.fallbackKeyLabel(for: 49), "Space")
        T.expectEqual(PaletteHotkey.fallbackKeyLabel(for: 36), "↩")
        T.expectEqual(PaletteHotkey.fallbackKeyLabel(for: 123), "←")
        T.expectEqual(PaletteHotkey.fallbackKeyLabel(for: 96), "F5")
        T.expectEqual(PaletteHotkey.fallbackKeyLabel(for: 9999), "Key 9999")
    }

    T.run("reserved conflicts warn on our own families only") {
        T.expect(PaletteHotkey.reservedConflict(keyCode: 7, modifiers: 2048) != nil,
                 "⌥X is Mac Vision's")
        T.expect(PaletteHotkey.reservedConflict(keyCode: 17, modifiers: 2048) != nil,
                 "⌥T is Translate's")
        T.expectNil(PaletteHotkey.reservedConflict(keyCode: 49, modifiers: 256))
        T.expectNil(PaletteHotkey.reservedConflict(keyCode: 7, modifiers: 256),
                    "⌘X is not ours to warn about")
        // Snap family (the reported hole: palette assigned Ctrl-Opt-Left
        // used to win over snapping silently). control|option = 6144.
        for code in [123, 124, 125, 126, 36, 51, 18, 19, 20, 45, 35] {
            T.expect(PaletteHotkey.reservedConflict(keyCode: code, modifiers: 6144) != nil,
                     "snap key \(code) must warn")
        }
        T.expectNil(PaletteHotkey.reservedConflict(keyCode: 123, modifiers: 256),
                    "⌘← is not ours to warn about")
    }

    T.run("menu conflict is nil without a menu, warns on exact match") {
        T.expectNil(PaletteHotkey.menuConflict(keyCode: 12, modifiers: 256, in: nil))
        let menu = NSMenu()
        let item = NSMenuItem(title: "Quit", action: nil, keyEquivalent: "q")
        item.keyEquivalentModifierMask = .command
        menu.addItem(item)
        // ⌘Q by keycode: kVK_ANSI_Q = 12, layout translate gives "q".
        T.expect(PaletteHotkey.menuConflict(keyCode: 12, modifiers: 256, in: menu) != nil)
        T.expectNil(PaletteHotkey.menuConflict(keyCode: 35, modifiers: 256 | 2048, in: menu))
    }

    T.run("unbound commands hold no combo, and clearing one stays cleared") {
        // Regression for the Shortcuts-tab display bug (every unbound row
        // painted ⌘Space): an unbound command has NO combo in the store, so
        // nothing can leak the display placeholder into the table.
        let utilities = Utilities()
        let id = ShortcutRegistry.commandID("copy_last_shot")
        utilities.resetShortcut(id)
        T.expectNil(ShortcutSettingsStore.storedCombo(id))
        // The summon combo stays the palette's own: recording ⌘Space on a
        // command row is refused with a reason, so no command can claim it.
        ShortcutSettingsStore.shared.setCombo(.default, id: id, utilities: utilities)
        T.expectNil(ShortcutSettingsStore.storedCombo(id))
        T.expect(ShortcutSettingsStore.shared.reject[id]?.contains("command palette") ?? false,
                 "the refusal says whose key it is")
        utilities.resetShortcut(id)
    }
}
#endif
