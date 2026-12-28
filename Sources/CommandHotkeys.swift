import Foundation

// MARK: - Per-command global hotkeys
//
// Any bindable palette command can hold a global key, and that key is now an
// ordinary entry in the shortcut registry (audit/13-dynamic-shortcuts.md): the
// rows read and write `utilix.shortcuts.v2`, and ShortcutRegistrar assigns the
// Carbon ids. What is left here is the shape the rows and the one-time
// migration use: the binding value, the bindable-id rule, and the legacy
// `utilix.commandHotkeys` table the migration reads exactly once.
//
// Destructive commands never bind (empty_trash today): a hotkey must not
// fire an irreversible action. The exclusion is enforced at bind time AND
// at fire time (belt and suspenders — a hand-edited defaults file must not
// arm it either).
enum CommandHotkeys {
    struct Binding: Codable, Equatable {
        var keyCode: Int
        var modifiers: UInt32
    }

    /// Legacy store, read only by `ShortcutMigration`; the live table is the
    /// registry's. Retired in the same step that drops the other legacy keys.
    static let storeKey = "utilix.commandHotkeys"

    /// Command ids that must never hold a global key.
    static let nonBindable: Set<String> = ["empty_trash"]

    static func isBindable(_ commandID: String) -> Bool {
        !nonBindable.contains(commandID)
    }

    /// Loads the table, dropping corrupt entries and non-bindable ids
    /// (a hand-edited empty_trash binding disarms itself on load).
    static func load(defaults: UserDefaults = .standard) -> [String: Binding] {
        guard let raw = defaults.dictionary(forKey: storeKey) else { return [:] }
        var table: [String: Binding] = [:]
        for (id, value) in raw {
            guard isBindable(id),
                  let dict = value as? [String: Any],
                  let keyCode = dict["keyCode"] as? Int,
                  let modifiers = dict["modifiers"] as? Int,
                  PaletteHotkey.validationError(keyCode: keyCode, modifiers: UInt32(modifiers)) == nil else {
                continue
            }
            table[id] = Binding(keyCode: keyCode, modifiers: UInt32(modifiers))
        }
        return table
    }

    static func save(_ table: [String: Binding], defaults: UserDefaults = .standard) {
        var raw: [String: [String: Int]] = [:]
        for (id, binding) in table {
            raw[id] = ["keyCode": binding.keyCode, "modifiers": Int(binding.modifiers)]
        }
        defaults.set(raw, forKey: storeKey)
    }

}
