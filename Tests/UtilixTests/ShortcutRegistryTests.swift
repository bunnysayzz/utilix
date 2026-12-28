import Foundation
import Carbon.HIToolbox
#if DEBUG
@testable import UtilixCore

// The shortcut registry (audit/13-dynamic-shortcuts.md).
//
// Two things matter most here: a shipped default must never collide with a combo
// macOS owns (or with another default), and a user's choice must never be
// silently undone — not by a relaunch, not by a future default, and not by the
// migration that moves the pre-registry storage onto this model.
func runShortcutRegistryTests() {

    func freshDefaults(_ label: String) -> UserDefaults {
        let suite = "utilix.shortcutTests.\(label).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    let utilities = Utilities()
    let definitions = ShortcutRegistry.definitions(utilities: utilities)
    let defaults = definitions.compactMap(\.defaultCombo)

    T.run("a shipped default is free on macOS, or says on its row why it is not") {
        for definition in definitions {
            guard let combo = definition.defaultCombo,
                  let owner = MacOSReservedShortcuts.collidesWithSystem(combo) else { continue }
            // The owner kept ⌘Space as the summon (plan section X2). One
            // collision is allowed, and only because the row names it and
            // offers the way out; anything else is a default we shipped blind.
            T.expectEqual(definition.id, ShortcutRegistry.paletteSummonID,
                          "\(definition.id) ships \(combo.displayString), which macOS uses for \(owner)")
            T.expect(definition.note?.contains(owner) ?? false,
                     "\(definition.id) must name the collision on its row")
            T.expect(definition.note?.contains("record another") ?? false,
                     "and offer the way out")
        }
    }

    T.run("the ⌥-key typing warning is measured against the live layout") {
        // The note is the disclosed cost of keeping ⌥X / ⌥T (plan X1). It has to
        // come from UCKeyTranslate, and it has to be absent when the current
        // layout types nothing, otherwise it is a claim we never checked.
        for (id, keyCode) in [(ShortcutRegistry.macVisionID, Int(kVK_ANSI_X)),
                              (ShortcutRegistry.translateID, Int(kVK_ANSI_T))] {
            let definition = definitions.first { $0.id == id }
            guard let typed = PaletteHotkey.typedCharacter(keyCode: keyCode,
                                                           modifiers: UInt32(optionKey)) else {
                T.expectNil(definition?.note,
                            "this layout types nothing for \(id), so it must not claim a character")
                continue
            }
            T.expect(definition?.note?.contains(typed) ?? false,
                     "\(id) must name the character its combo shadows (\(typed))")
        }
    }

    T.run("the reserved table really covers the shortcuts that block us") {
        // ⌘Space is Spotlight, and ⌃⌥Space is the next-input-source shortcut:
        // both are why the palette summon cannot default to something "free".
        T.expectEqual(MacOSReservedShortcuts.owner(keyCode: Int(kVK_Space), modifiers: UInt32(cmdKey)),
                      "Spotlight")
        T.expectEqual(MacOSReservedShortcuts.owner(keyCode: Int(kVK_Space),
                                                   modifiers: UInt32(controlKey | optionKey)),
                      "select the next input source")
        T.expectEqual(MacOSReservedShortcuts.owner(keyCode: Int(kVK_ANSI_4),
                                                   modifiers: UInt32(cmdKey | shiftKey)),
                      "screenshot selection")
        T.expectNil(MacOSReservedShortcuts.owner(keyCode: Int(kVK_ANSI_U),
                                                modifiers: UInt32(controlKey | optionKey)))
    }

    T.run("no two shipped defaults collide with each other") {
        var seen: [String: String] = [:]
        for definition in definitions {
            guard let combo = definition.defaultCombo else { continue }
            let key = "\(combo.keyCode)-\(combo.modifiers)"
            if let other = seen[key] {
                T.expect(false, "\(definition.id) and \(other) both default to \(combo.displayString)")
            }
            seen[key] = definition.id
        }
        T.expectEqual(seen.count, defaults.count)
    }

    T.run("every entry has an id, a title and an owner") {
        var ids = Set<String>()
        for definition in definitions {
            T.expectFalse(definition.id.isEmpty)
            T.expectFalse(definition.title.isEmpty)
            T.expect(ids.insert(definition.id).inserted, "duplicate entry id \(definition.id)")
        }
        // The families that used to be hardcoded are all here now.
        T.expect(ids.contains(ShortcutRegistry.paletteSummonID))
        T.expect(ids.contains(ShortcutRegistry.macVisionID))
        T.expect(ids.contains(ShortcutRegistry.translateID))
        T.expect(ids.contains(ShortcutRegistry.screenshotID))
        T.expect(ids.contains(ShortcutRegistry.focusToggleID))
        for action in SnapAction.allCases where action.carbonKey != nil {
            T.expect(ids.contains(ShortcutRegistry.snapID(action)), "\(action) has no registry entry")
        }
    }

    T.run("the snap family keeps exactly the combos it shipped with") {
        // The move to the registry must not change a single keycap.
        for action in SnapAction.allCases {
            guard let legacy = action.carbonKey else { continue }
            let resolved = ShortcutRegistry.resolvedAll(utilities: utilities)
                .first { $0.definition.id == ShortcutRegistry.snapID(action) }
            T.expectEqual(resolved?.combo?.keyCode, Int(legacy.keyCode), "\(action) keycode moved")
            T.expectEqual(resolved?.combo?.modifiers, legacy.modifiers, "\(action) modifiers moved")
        }
    }

    T.run("every bindable command has a page, and destructive ones are not offered") {
        // audit/14 §4: the "Commands With No Utility" bucket is gone. A command
        // either belongs to a utility, to an app-surface page, or is a duplicate
        // whose action another entry already covers.
        let ids = Set(definitions.map { $0.id })
        for cmd in PaletteCommand.allCommands(from: utilities) where CommandHotkeys.isBindable(cmd.id) {
            if let canonical = ShortcutRegistry.duplicateActionIDs[cmd.id] {
                T.expect(ids.contains(canonical), "\(cmd.id) points at a missing entry")
                continue
            }
            T.expect(ShortcutRegistry.owner(forCommandID: cmd.id) != nil,
                     "\(cmd.id) belongs to no page")
            T.expect(ids.contains(ShortcutRegistry.commandID(cmd.id)),
                     "\(cmd.id) has no registry entry")
        }
        T.expectFalse(definitions.contains { $0.id == ShortcutRegistry.commandID("empty_trash") },
                      "a destructive command can never hold a key")
        // The owner model has no buckets without a page behind them.
        T.expectFalse(definitions.contains { $0.owner == .about && $0.defaultCombo != nil },
                      "only report_bug belongs to About, and it ships no key")
    }

    T.run("resolution: default, override, cleared, off") {
        let def = ShortcutDefinition(id: "test.entry", title: "Test", owner: .popover,
                                     defaultCombo: PaletteHotkey(keyCode: Int(kVK_ANSI_U),
                                                                 modifiers: UInt32(controlKey)))
        let other = PaletteHotkey(keyCode: Int(kVK_ANSI_J), modifiers: UInt32(controlKey | optionKey))

        let byDefault = ShortcutRegistry.resolve([def], overrides: [:], satisfied: [])
        T.expectEqual(byDefault.first?.combo?.keyCode, Int(kVK_ANSI_U))
        T.expectEqual(byDefault.first?.status, .active)
        T.expectEqual(byDefault.first?.isDefault, true)

        let overridden = ShortcutRegistry.resolve(
            [def], overrides: ["test.entry": ShortcutOverride(combo: other)], satisfied: [])
        T.expectEqual(overridden.first?.combo, other)
        T.expectEqual(overridden.first?.isDefault, false)

        // Cleared means unbound on purpose: it must not fall back to the default.
        let cleared = ShortcutRegistry.resolve(
            [def], overrides: ["test.entry": ShortcutOverride(combo: nil, cleared: true)], satisfied: [])
        T.expectNil(cleared.first?.combo, "a cleared entry must stay clear")
        T.expectEqual(cleared.first?.status, .unbound)

        let off = ShortcutRegistry.resolve(
            [def], overrides: ["test.entry": ShortcutOverride(combo: other, enabled: false)], satisfied: [])
        T.expectEqual(off.first?.status, .off)
        T.expectFalse(off.first?.isBound ?? true, "an off entry never registers")
    }

    T.run("an entry with a missing prerequisite waits instead of capturing a key") {
        let def = ShortcutDefinition(id: "test.focus", title: "Focus", owner: .utility(.systemMonitor),
                                     defaultCombo: PaletteHotkey(keyCode: Int(kVK_ANSI_F),
                                                                 modifiers: UInt32(controlKey | optionKey)),
                                     requires: ShortcutPrerequisites.focusToggle)
        let waiting = ShortcutRegistry.resolve([def], overrides: [:], satisfied: [])
        T.expectEqual(waiting.first?.status, .waiting(ShortcutPrerequisites.focusToggle))
        T.expectFalse(waiting.first?.isBound ?? true, "an unmet prerequisite must not register")
        let ready = ShortcutRegistry.resolve([def], overrides: [:],
                                             satisfied: [ShortcutPrerequisites.focusToggle])
        T.expectEqual(ready.first?.status, .active)
    }

    T.run("a fresh install keeps every armed default") {
        // No legacy keys at all: the migration must invent nothing, or a brand
        // new install would lose the keys the owner asked to ship.
        let store = freshDefaults("fresh")
        T.expect(ShortcutMigration.runIfNeeded(defaults: store))
        T.expectEqual(ShortcutStore.load(defaults: store).count, 0,
                      "a fresh install has no overrides, so every default is live")
        let resolved = ShortcutRegistry.resolve(definitions, overrides: [:], satisfied: [])
        for id in [ShortcutRegistry.macVisionID, ShortcutRegistry.translateID, ShortcutRegistry.screenshotID] {
            T.expectEqual(resolved.first { $0.definition.id == id }?.status, .active,
                          "\(id) must be armed out of the box")
        }
    }

    T.run("migration: an explicit off stays off, an on inherits the default") {
        let store = freshDefaults("migration")
        store.set(false, forKey: "macVisionShortcutEnabled")
        store.set(true, forKey: "translateShortcutEnabled")
        store.set(false, forKey: "windowSnapShortcutEnabled")

        T.expect(ShortcutMigration.runIfNeeded(defaults: store), "first run migrates")
        let table = ShortcutStore.load(defaults: store)

        T.expectEqual(table[ShortcutRegistry.macVisionID]?.enabled, false,
                      "a key the user turned off must not come back on")
        T.expectNil(table[ShortcutRegistry.translateID], "an on toggle inherits the shipped default")
        for action in SnapAction.allCases where action.carbonKey != nil {
            T.expectEqual(table[ShortcutRegistry.snapID(action)]?.enabled, false,
                          "the snap family's single toggle must fan out to every member")
        }
        T.expectFalse(ShortcutMigration.runIfNeeded(defaults: store), "and never runs twice")

        // The pre-registry keys are gone after the one pass that reads them:
        // nothing keeps a setting the app no longer looks at (and nothing can
        // re-apply an old toggle over a key the user has chosen since).
        for key in ShortcutMigration.legacyKeys {
            T.expectNil(store.object(forKey: key), "\(key) survived the migration")
        }
        T.expectFalse(ShortcutMigration.legacyKeys
                        .contains { PersistenceService.retiredKeys.contains($0) },
                      "the launch purge must not race the migration for these")
    }

    T.run("migration keeps a stored palette combo and the old command table") {
        let store = freshDefaults("palette")
        let custom = PaletteHotkey(keyCode: Int(kVK_ANSI_U), modifiers: UInt32(controlKey | optionKey))
        store.set(try? JSONEncoder().encode(custom), forKey: PaletteHotkey.userDefaultsKey)
        CommandHotkeys.save(["keep_awake": CommandHotkeys.Binding(keyCode: Int(kVK_ANSI_K),
                                                                  modifiers: UInt32(controlKey | optionKey)),
                             // A duplicate action: `snap_left` runs the same thing
                             // `snap.leftHalf` now binds, so it is no longer an
                             // entry of its own (audit/14 §5).
                             "snap_left": CommandHotkeys.Binding(keyCode: Int(kVK_ANSI_L),
                                                                 modifiers: UInt32(controlKey | optionKey))],
                            defaults: store)

        T.expect(ShortcutMigration.runIfNeeded(defaults: store))
        let table = ShortcutStore.load(defaults: store)
        T.expectEqual(table[ShortcutRegistry.paletteSummonID]?.combo, custom,
                      "a combo the user already chose must survive the migration")
        T.expectEqual(table[ShortcutRegistry.commandID("keep_awake")]?.combo?.keyCode, Int(kVK_ANSI_K),
                      "the old per-command table maps onto the new ids")

        // The duplicate's binding moves onto the entry that covers its action:
        // leaving it under the command id would be a key that fires nothing.
        T.expectNil(table[ShortcutRegistry.commandID("snap_left")],
                    "a duplicate command id must not be stored as an entry")
        T.expectEqual(table[ShortcutRegistry.snapID(.leftHalf)]?.combo?.keyCode, Int(kVK_ANSI_L),
                      "the duplicate's binding lands on the entry that covers the action")
    }

    T.run("the palettes's shipped default stays ⌘Space") {
        let def = definitions.first { $0.id == ShortcutRegistry.paletteSummonID }
        T.expectEqual(def?.defaultCombo, .default)
        T.expectEqual(def?.defaultCombo?.keyCode, Int(kVK_Space))
        T.expect(def?.note?.contains("Spotlight") ?? false,
                 "the row has to say that Spotlight owns it")
    }

    T.run("the utility facades read and write the entry table") {
        let local = Utilities()
        let before = local.macVisionShortcutEnabled
        local.macVisionShortcutEnabled = false
        T.expectFalse(local.macVisionShortcutEnabled)
        T.expectEqual(local.isShortcutEnabled(ShortcutRegistry.macVisionID), false)
        local.macVisionShortcutEnabled = before

        let snapBefore = local.windowSnapShortcutEnabled
        local.windowSnapShortcutEnabled = false
        T.expectFalse(local.windowSnapShortcutEnabled, "the family toggle must reach every member")
        local.windowSnapShortcutEnabled = snapBefore

        // Leave the process's store as we found it.
        for id in ShortcutRegistry.utilityKeyIDs { local.resetShortcut(id) }
        for action in SnapAction.allCases where action.carbonKey != nil {
            local.resetShortcut(ShortcutRegistry.snapID(action))
        }
    }

    T.run("a recorded key survives every reset, and the audit stays quiet") {
        // A stray list edit here silently deletes people's keys (plan L), so the
        // three facts are pinned: allowlisted (no drift report), absent from the
        // reset list, and explicitly preserved by the legacy wipe.
        for key in [ShortcutStore.key, ShortcutStore.defaultsVersionKey, ShortcutMigration.doneKey] {
            T.expect(PersistenceService.userDefaultsAllowlist.contains(key),
                     "\(key) must be allowlisted")
            T.expect(PersistenceService.survivesEveryReset.contains(key),
                     "\(key) must survive Reset and Erase Everything")
            T.expectFalse(PersistenceService.auditUserDefaults().contains(key),
                          "\(key) must not read as drift")
        }
        // Reset: the table is still there afterwards.
        let store = freshDefaults("reset")
        store.set(try? JSONEncoder().encode([ShortcutRegistry.commandID("keep_awake"):
                                                ShortcutOverride(combo: PaletteHotkey(keyCode: Int(kVK_ANSI_K),
                                                                                     modifiers: UInt32(controlKey)))]),
                  forKey: ShortcutStore.key)
        for key in PersistenceService.resettableEphemeralKeys {
            store.removeObject(forKey: key)
        }
        if !PersistenceService.survivesEveryReset.isEmpty {
            // Mirrors what clearResettableEphemeralKeys does on the real store.
            PersistenceService.clearResettableEphemeralKeys(defaults: store)
        }
        T.expectEqual(ShortcutStore.load(defaults: store).count, 1,
                      "Reset Settings must not delete a recorded key")
    }

    T.run("clear and reset mean different things") {
        let local = Utilities()
        let id = ShortcutRegistry.commandID("keep_awake")
        local.setShortcutCombo(PaletteHotkey(keyCode: Int(kVK_ANSI_K),
                                            modifiers: UInt32(controlKey | optionKey)), id: id)
        local.clearShortcut(id)
        let cleared = local.resolvedShortcut(id)
        T.expectNil(cleared?.combo, "cleared is unbound")
        T.expectEqual(cleared?.status, .unbound)
        local.resetShortcut(id)
        T.expectNil(local.shortcutOverrides[id], "reset drops the override entirely")
    }
}
#endif
