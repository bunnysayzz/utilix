import Cocoa
import Carbon.HIToolbox

// MARK: - PaletteHotkey (Phase 3: remappable palette summon)
//
// The palette summon was a hardcoded ⌘Space Carbon registration: users who
// keep Spotlight on ⌘Space had no alternative and the app was unsummonable
// for them. This type owns the combo end to end — model, persistence,
// Carbon/NSEvent flag mapping, key display, and validation — so the
// controller registers whatever is stored and Settings records it.
//
// Established method (adapted, not copied): the recorder rules follow
// sindresorhus/KeyboardShortcuts' RecorderCocoa — Esc cancels, Delete
// clears, a shortcut needs a real modifier (shift alone doesn't count),
// menu-item and system-shortcut conflicts surface instead of failing
// silently. Registration itself stays on the existing Carbon
// RegisterEventHotKey path (same as Raycast/Alfred); only the keycode +
// modifiers are now stored instead of hardcoded.

/// A global summon combo: Carbon virtual keycode + Carbon modifiers.
struct PaletteHotkey: Codable, Equatable {
    /// Carbon virtual keycode (e.g. kVK_Space = 49).
    var keyCode: Int
    /// Carbon modifier flags (cmdKey/shiftKey/optionKey/controlKey bits).
    var modifiers: UInt32

    /// Factory default: ⌘Space (historic behavior, unchanged for existing users).
    static var `default`: PaletteHotkey {
        PaletteHotkey(keyCode: Int(kVK_Space), modifiers: UInt32(cmdKey))
    }

    /// UserDefaults storage (Tier-3 ephemeral pref: resets with Settings,
    /// never touches the secrets vault).
    static let userDefaultsKey = "utilix.paletteHotkey"

    /// Loads the stored combo, falling back to ⌘Space on missing/corrupt data.
    /// Corrupt data must never strand the summon — default, don't throw.
    static func load(from defaults: UserDefaults = .standard) -> PaletteHotkey {
        guard let data = defaults.data(forKey: userDefaultsKey),
              let combo = try? JSONDecoder().decode(PaletteHotkey.self, from: data),
              validationError(keyCode: combo.keyCode, modifiers: combo.modifiers) == nil else {
            return .default
        }
        return combo
    }

    /// Persists the combo (called from Utilities' @Published didSet).
    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.userDefaultsKey)
        }
    }

    // MARK: - Flag mapping

    /// NSEvent modifierFlags → Carbon modifier bits (for the recorder).
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var out: UInt32 = 0
        if flags.contains(.command) { out |= UInt32(cmdKey) }
        if flags.contains(.shift) { out |= UInt32(shiftKey) }
        if flags.contains(.option) { out |= UInt32(optionKey) }
        if flags.contains(.control) { out |= UInt32(controlKey) }
        return out
    }

    /// Carbon modifier bits → NSEvent flags (for menu-conflict comparison).
    static func eventModifiers(from carbon: UInt32) -> NSEvent.ModifierFlags {
        var out = NSEvent.ModifierFlags()
        if carbon & UInt32(cmdKey) != 0 { out.insert(.command) }
        if carbon & UInt32(shiftKey) != 0 { out.insert(.shift) }
        if carbon & UInt32(optionKey) != 0 { out.insert(.option) }
        if carbon & UInt32(controlKey) != 0 { out.insert(.control) }
        return out
    }

    /// True when at least one "real" modifier is held. Shift alone doesn't
    /// count (RecorderCocoa rule: shift-only Carbon combos don't fire
    /// reliably, and bare keys as global hotkeys are hostile).
    static func hasRealModifier(_ carbon: UInt32) -> Bool {
        carbon & (UInt32(cmdKey) | UInt32(controlKey) | UInt32(optionKey)) != 0
    }

    // MARK: - Validation

    /// Virtual keycodes of F1–F20 (function keys may stand with lighter
    /// modifiers, but never bare — a bare F-key global still steals keys).
    static let functionKeyCodes: Set<Int> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,
        105, 107, 113, 106, 64, 79, 80, 90,
    ]

    /// Nil when the combo is recordable, otherwise a plain-language reason.
    /// Pure (unit-tested): the recorder and the load path share it.
    static func validationError(keyCode: Int, modifiers: UInt32) -> String? {
        if keyCode == Int(kVK_Escape) {
            return "Escape cancels recording — pick another key."
        }
        if keyCode == Int(kVK_Tab) && !hasRealModifier(modifiers) {
            return "Tab alone would break every text field — add ⌘, ⌥ or ⌃."
        }
        if !hasRealModifier(modifiers) {
            return "Add ⌘, ⌥ or ⌃ — a bare key would fire while you type."
        }
        return nil
    }

    // MARK: - Display

    /// Short label for one Carbon modifier bit, in ⌃⌥⇧⌘ order.
    static func glyphs(for modifiers: UInt32) -> String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s
    }

    /// Human key label for a virtual keycode on the current layout
    /// (UCKeyTranslate, same technique as KeyboardShortcuts' key-equivalent
    /// mapping), with a static fallback for non-printables and layout gaps.
    static func keyLabel(for keyCode: Int) -> String {
        if let translated = translatedKeyLabel(for: keyCode), !translated.isEmpty {
            // Readable names survive uppercasing ("Space", not "SPACE").
            if translated == "Space" { return "Space" }
            return translated.uppercased()
        }
        return fallbackKeyLabel(for: keyCode)
    }

    /// Full display string, e.g. "⌘Space" or "⌃⌥P".
    var displayString: String {
        Self.glyphs(for: modifiers) + Self.keyLabel(for: keyCode)
    }

    /// Keycap pieces for the Settings row, e.g. ["⌘", "Space"].
    var keycapPieces: [String] {
        var pieces: [String] = []
        let m = modifiers
        if m & UInt32(controlKey) != 0 { pieces.append("⌃") }
        if m & UInt32(optionKey) != 0 { pieces.append("⌥") }
        if m & UInt32(shiftKey) != 0 { pieces.append("⇧") }
        if m & UInt32(cmdKey) != 0 { pieces.append("⌘") }
        pieces.append(Self.keyLabel(for: keyCode))
        return pieces
    }

    private static func translatedKeyLabel(for keyCode: Int) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = layoutData.withUnsafeBytes { ptr -> OSStatus in
            guard let layout = ptr.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
                return OSStatus(fnfErr)
            }
            return UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDown),
                                  0, UInt32(LMGetKbdType()),
                                  UInt32(kUCKeyTranslateNoDeadKeysMask),
                                  &deadKeys, 4, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        let s = String(utf16CodeUnits: chars, count: length)
        // Control characters (space translates to " ") get readable names.
        if s == " " { return "Space" }
        guard s.unicodeScalars.allSatisfy({ !$0.properties.isDefaultIgnorableCodePoint }) else { return nil }
        return s
    }

    /// The text this combo actually produces in a text field on the current
    /// keyboard layout, or nil when it produces nothing printable.
    ///
    /// Measured with `UCKeyTranslate`, the translator AppKit itself uses, so a
    /// warning like "⌥X also types ≈" is a fact about this machine instead of a
    /// hardcoded claim (audit/13-dynamic-shortcuts.md, D3).
    static func typedCharacter(keyCode: Int, modifiers: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 8)
        var length = 0
        // UCKeyTranslate wants the classic Carbon modifier bits for the state.
        let state = modifiers & UInt32(cmdKey | shiftKey | optionKey | controlKey)
        let status = layoutData.withUnsafeBytes { ptr -> OSStatus in
            guard let layout = ptr.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
                return OSStatus(fnfErr)
            }
            return UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDown),
                                  UInt32(state), UInt32(LMGetKbdType()),
                                  UInt32(kUCKeyTranslateNoDeadKeysMask),
                                  &deadKeys, 8, &length, &chars)
        }
        guard status == noErr, length > 0, deadKeys == 0 else { return nil }
        let text = String(utf16CodeUnits: chars, count: length)
        // Only a real, printable character counts as "this key types something".
        guard !text.isEmpty,
              text.unicodeScalars.allSatisfy({ !$0.properties.isDefaultIgnorableCodePoint
                                                  && !CharacterSet.controlCharacters.contains($0)
                                                  && !CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            return nil
        }
        return text
    }

    /// Non-printables and layout-independent names. Pure (unit-tested).
    static func fallbackKeyLabel(for keyCode: Int) -> String {
        switch keyCode {
        case Int(kVK_Space): return "Space"
        case Int(kVK_Return): return "↩"
        case Int(kVK_Tab): return "⇥"
        case Int(kVK_Delete): return "⌫"
        case Int(kVK_ForwardDelete): return "⌦"
        case Int(kVK_Escape): return "⎋"
        case Int(kVK_LeftArrow): return "←"
        case Int(kVK_RightArrow): return "→"
        case Int(kVK_UpArrow): return "↑"
        case Int(kVK_DownArrow): return "↓"
        case Int(kVK_Home): return "↖"
        case Int(kVK_End): return "↘"
        case Int(kVK_PageUp): return "⇞"
        case Int(kVK_PageDown): return "⇟"
        case Int(kVK_F1): return "F1"
        case Int(kVK_F2): return "F2"
        case Int(kVK_F3): return "F3"
        case Int(kVK_F4): return "F4"
        case Int(kVK_F5): return "F5"
        case Int(kVK_F6): return "F6"
        case Int(kVK_F7): return "F7"
        case Int(kVK_F8): return "F8"
        case Int(kVK_F9): return "F9"
        case Int(kVK_F10): return "F10"
        case Int(kVK_F11): return "F11"
        case Int(kVK_F12): return "F12"
        case Int(kVK_F13): return "F13"
        case Int(kVK_F14): return "F14"
        case Int(kVK_F15): return "F15"
        case Int(kVK_F16): return "F16"
        case Int(kVK_F17): return "F17"
        case Int(kVK_F18): return "F18"
        case Int(kVK_F19): return "F19"
        case Int(kVK_F20): return "F20"
        default: return "Key \(keyCode)"
        }
    }

    // MARK: - Conflicts

    /// Utilix's own global keys a custom summon could swallow. Each is
    /// (label, keyCode, modifiers); the recorder warns on exact matches so a new
    /// summon never silently eats ⌥X/⌥T/snap keys.
    ///
    /// The families that shipped before audit/14 keep their hand-written labels
    /// below; everything that plan added is appended from the registry itself,
    /// so the warning list cannot drift from what ships. That was the bug the
    /// old test caught by hand: the list was maintained separately from the
    /// defaults and went stale the moment a key was added.
    static var reservedCombos: [(label: String, keyCode: Int, modifiers: UInt32)] {
        var combos: [(label: String, keyCode: Int, modifiers: UInt32)] = [
            ("Mac Vision (⌥X)", Int(kVK_ANSI_X), UInt32(optionKey)),
            ("Translate (⌥T)", Int(kVK_ANSI_T), UInt32(optionKey)),
            ("Screenshot (⌃⌥S)", Int(kVK_ANSI_S), UInt32(controlKey | optionKey)),
            // Snap family (WindowSnapManager hotkey table): assigning the
            // palette to one of these silently eats window snapping, so
            // every member is listed (the old table stopped at ⌥X/⌥T).
            ("Snap left half (⌃⌥←)", Int(kVK_LeftArrow), UInt32(controlKey | optionKey)),
            ("Snap right half (⌃⌥→)", Int(kVK_RightArrow), UInt32(controlKey | optionKey)),
            ("Snap top half (⌃⌥↑)", Int(kVK_UpArrow), UInt32(controlKey | optionKey)),
            ("Snap bottom half (⌃⌥↓)", Int(kVK_DownArrow), UInt32(controlKey | optionKey)),
            ("Snap maximize (⌃⌥↩)", Int(kVK_Return), UInt32(controlKey | optionKey)),
            ("Snap restore (⌃⌥⌫)", Int(kVK_Delete), UInt32(controlKey | optionKey)),
            ("Snap third 1 (⌃⌥1)", Int(kVK_ANSI_1), UInt32(controlKey | optionKey)),
            ("Snap third 2 (⌃⌥2)", Int(kVK_ANSI_2), UInt32(controlKey | optionKey)),
            ("Snap third 3 (⌃⌥3)", Int(kVK_ANSI_3), UInt32(controlKey | optionKey)),
            ("Snap next display (⌃⌥N)", Int(kVK_ANSI_N), UInt32(controlKey | optionKey)),
            ("Snap previous display (⌃⌥P)", Int(kVK_ANSI_P), UInt32(controlKey | optionKey)),
            // The Focus bridge (ShortcutRegistry.focusToggleID). It registers
            // only once a Shortcuts shortcut named "Toggle Focus" exists, so
            // this warning is the recorder's answer to "that key is ours".
            ("Toggle Focus (⌃⌥F)", Int(kVK_ANSI_F), UInt32(controlKey | optionKey)),
        ]
        var seen = Set(combos.map { "\($0.keyCode)-\($0.modifiers)" })
        for (id, combo) in ShortcutRegistry.addedDefaultCombos() {
            let identity = "\(combo.keyCode)-\(combo.modifiers)"
            guard !seen.contains(identity) else { continue }
            seen.insert(identity)
            combos.append((id, combo.keyCode, combo.modifiers))
        }
        return combos
    }

    /// Warns (never blocks — registration is the real arbiter) when the
    /// combo equals one of our own families. Pure (unit-tested).
    static func reservedConflict(keyCode: Int, modifiers: UInt32) -> String? {
        reservedCombos.first { $0.keyCode == keyCode && $0.modifiers == modifiers }
            .map { "Also triggers \($0.label) — the palette will win." }
    }

    /// Menu items in the app's own main menu bound to this combo (⌘Q/⌘,
    /// would stop working while Utilix is frontmost — the global hotkey
    /// consumes the event first). Warn-only, same as RecorderCocoa's
    /// menu-item policy. Takes the menu to stay testable (pass nil in tests
    /// for "no menu").
    static func menuConflict(keyCode: Int, modifiers: UInt32, in menu: NSMenu?) -> String? {
        guard let menu else { return nil }
        let wantFlags = eventModifiers(from: modifiers)
        // Carbon keycodes aren't NSMenu keyEquivalents; compare via the
        // printable label the combo would produce for a plain key.
        let wantKey = keyLabel(for: keyCode).lowercased()
        func scan(_ menu: NSMenu) -> String? {
            for item in menu.items {
                if item.hasSubmenu, let sub = item.submenu, let hit = scan(sub) {
                    return hit
                }
                let equiv = item.keyEquivalent.lowercased()
                guard !equiv.isEmpty, equiv == wantKey,
                      item.keyEquivalentModifierMask.intersection(
                        [.command, .option, .control, .shift]) == wantFlags else {
                    continue
                }
                return "Also triggers “\(item.title)” in Utilix menus — the palette will win."
            }
            return nil
        }
        return scan(menu)
    }
}
