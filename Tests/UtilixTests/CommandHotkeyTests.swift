import Foundation
#if DEBUG
@testable import UtilixCore

// Per-command hotkeys: the legacy table (read once by the migration), the
// bindable-id rule, and the registry entry the rows actually write. Carbon
// assignment and dispatch moved to ShortcutRegistrar, so they are pinned in
// ShortcutRegistrarTests instead of here.
func runCommandHotkeyTests() {

    func suite() -> UserDefaults {
        let d = UserDefaults(suiteName: "UtilixTestCommandHotkeys")!
        d.removePersistentDomain(forName: "UtilixTestCommandHotkeys")
        return d
    }

    T.run("table round-trips, garbage and destructive ids drop") {
        let d = suite()
        T.expectEqual(CommandHotkeys.load(defaults: d), [:])
        CommandHotkeys.save([
            "sleep_display": CommandHotkeys.Binding(keyCode: 1, modifiers: 4096 | 2048),
            "empty_trash": CommandHotkeys.Binding(keyCode: 2, modifiers: 4096 | 2048),
        ], defaults: d)
        let loaded = CommandHotkeys.load(defaults: d)
        T.expectEqual(loaded.count, 1, "the destructive entry disarms on load")
        T.expectEqual(loaded["sleep_display"], CommandHotkeys.Binding(keyCode: 1, modifiers: 4096 | 2048))
        d.removePersistentDomain(forName: "UtilixTestCommandHotkeys")
    }

    T.run("a recorded command key lives in the registry, not the legacy table") {
        // One table now: the row writes the shortcut store and the registrar
        // registers from the same place, so the two can never disagree.
        let utilities = Utilities()
        let id = ShortcutRegistry.commandID("sleep_display")
        utilities.setShortcutCombo(PaletteHotkey(keyCode: 1, modifiers: 4096 | 2048), id: id)
        T.expectEqual(ShortcutSettingsStore.storedCombo(id)?.keyCode, 1)
        utilities.clearShortcut(id)
        T.expectNil(ShortcutSettingsStore.storedCombo(id))
        utilities.resetShortcut(id)
        T.expectNil(ShortcutSettingsStore.storedCombo(id))
    }

    T.run("destructive commands never bind, anywhere") {
        T.expectFalse(CommandHotkeys.isBindable("empty_trash"))
        T.expect(CommandHotkeys.isBindable("sleep_display"))
        T.expect(CommandHotkeys.isBindable("toggle_dark_mode"))
    }

    T.run("store key is Tier-3 registered") {
        T.expect(PersistenceService.userDefaultsAllowlist.contains(CommandHotkeys.storeKey))
        T.expect(PersistenceService.resettableEphemeralKeys.contains(CommandHotkeys.storeKey))
    }
}
#endif
