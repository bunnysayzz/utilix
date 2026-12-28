import Carbon.HIToolbox
import Foundation
#if DEBUG
@testable import UtilixCore

// The shortcut settings surface (audit/13-dynamic-shortcuts.md, sections I/J,
// phase 3): the write path every row uses, and the grouping/search the
// Shortcuts tab is built from. All of it is pure or store-only, so it runs
// headless and never touches the user's own defaults.
func runShortcutSettingsTests() {

    func freshSuite(_ label: String) -> UserDefaults {
        let name = "utilix.shortcutSettingsTests.\(label).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    T.run("a recorded key is stored, reset, and clear means clear") {
        let defaults = freshSuite("write")
        let store = ShortcutSettingsStore(defaults: defaults)
        let utilities = Utilities()
        let id = ShortcutRegistry.commandID("keep_awake")
        let combo = PaletteHotkey(keyCode: Int(kVK_ANSI_K), modifiers: UInt32(controlKey | optionKey))

        store.setCombo(combo, id: id, utilities: utilities)
        T.expectEqual(ShortcutSettingsStore.storedCombo(id, defaults: defaults), combo)

        // Reset drops the override, and a command has no default to fall back to.
        store.reset(id: id)
        T.expectNil(ShortcutSettingsStore.storedCombo(id, defaults: defaults))

        // Clear is an explicit "unbound": still stored, never a fallback.
        store.clear(id: id)
        T.expectNil(ShortcutSettingsStore.storedCombo(id, defaults: defaults))
        T.expectEqual(ShortcutStore.load(defaults: defaults)[id]?.cleared, true,
                      "clearing is remembered as a choice, not as absence")
    }

    T.run("recording the shipped default writes no override") {
        // Storing ⌥X as a value would freeze today's default against a future
        // one; the absence of an override is what "still the default" means.
        let defaults = freshSuite("default")
        let store = ShortcutSettingsStore(defaults: defaults)
        let utilities = Utilities()
        let definition = ShortcutRegistry.definitions(utilities: utilities)
            .first { $0.id == ShortcutRegistry.macVisionID }!
        store.setCombo(definition.defaultCombo!, id: ShortcutRegistry.macVisionID,
                       utilities: utilities)
        T.expectNil(ShortcutStore.load(defaults: defaults)[ShortcutRegistry.macVisionID]?.combo)
    }

    T.run("a combo another key holds is refused, and the owner is named") {
        // Two entries on one key is the one state that must not exist: the
        // loser would look active and do nothing.
        let defaults = freshSuite("duplicate")
        let store = ShortcutSettingsStore(defaults: defaults)
        let utilities = Utilities()
        let snapID = ShortcutRegistry.snapID(.leftHalf)
        let taken = ShortcutRegistry.definitions(utilities: utilities)
            .first { $0.id == snapID }!.defaultCombo!

        store.setCombo(taken, id: ShortcutRegistry.commandID("keep_awake"), utilities: utilities)
        T.expectNil(ShortcutSettingsStore.storedCombo(ShortcutRegistry.commandID("keep_awake"),
                                                      defaults: defaults))
        T.expect(store.reject[ShortcutRegistry.commandID("keep_awake")]?
                    .contains("Snap Left Half") ?? false,
                 "the refusal names the key that already owns it")
    }

    T.run("the palette keeps ⌘Space, and every other key is refused it") {
        let defaults = freshSuite("space")
        let store = ShortcutSettingsStore(defaults: defaults)
        let utilities = Utilities()
        store.setCombo(.default, id: ShortcutRegistry.paletteSummonID, utilities: utilities)
        T.expectNil(store.reject[ShortcutRegistry.paletteSummonID], "the summon may hold it")

        let commandID = ShortcutRegistry.commandID("keep_awake")
        store.setCombo(.default, id: commandID, utilities: utilities)
        T.expectNil(ShortcutSettingsStore.storedCombo(commandID, defaults: defaults))
        T.expect(store.reject[commandID]?.contains("command palette") ?? false)
    }

    T.run("clear all keeps the switches, reset all forgets everything") {
        let defaults = freshSuite("bulk")
        let store = ShortcutSettingsStore(defaults: defaults)
        let utilities = Utilities()
        let first = ShortcutRegistry.commandID("keep_awake")
        let second = ShortcutRegistry.commandID("toggle_dark_mode")
        store.setCombo(PaletteHotkey(keyCode: Int(kVK_ANSI_K), modifiers: UInt32(controlKey)),
                       id: first, utilities: utilities)
        store.setCombo(PaletteHotkey(keyCode: Int(kVK_ANSI_D), modifiers: UInt32(controlKey)),
                       id: second, utilities: utilities)
        store.setEnabled(false, id: second)

        store.clearAll()
        T.expectNil(ShortcutSettingsStore.storedCombo(first, defaults: defaults))
        T.expectNil(ShortcutSettingsStore.storedCombo(second, defaults: defaults))
        T.expectEqual(ShortcutStore.load(defaults: defaults)[second]?.enabled, false,
                      "unbinding every key must not silently re-enable a paused one")

        store.resetAll()
        T.expectEqual(ShortcutStore.load(defaults: defaults).count, 0,
                      "reset all is back to the shipped table")
    }

    T.run("one utility's keys reset without touching anyone else's") {
        let defaults = freshSuite("family")
        let store = ShortcutSettingsStore(defaults: defaults)
        let utilities = Utilities()
        let mine = ShortcutRegistry.snapID(.leftHalf)
        let theirs = ShortcutRegistry.commandID("keep_awake")
        store.setCombo(PaletteHotkey(keyCode: Int(kVK_ANSI_L), modifiers: UInt32(controlKey)),
                       id: mine, utilities: utilities)
        store.setCombo(PaletteHotkey(keyCode: Int(kVK_ANSI_K), modifiers: UInt32(controlKey)),
                       id: theirs, utilities: utilities)

        store.reset(ids: [mine])
        T.expectNil(ShortcutStore.load(defaults: defaults)[mine])
        T.expectEqual(ShortcutSettingsStore.storedCombo(theirs, defaults: defaults)?.keyCode,
                      Int(kVK_ANSI_K), "the other key is untouched")
    }

    T.run("each page draws its own keys, and no page opens empty") {
        // audit/14 §2: one row per key, on the page that owns it, and no page
        // that ships nothing. Numbers are the shipped tables, so a change to
        // either has to be deliberate.
        let utilities = Utilities()
        let resolved = ShortcutRegistry.resolvedAll(utilities: utilities)
        let overrides = ShortcutStore.load()

        func rows(_ owner: ShortcutOwner) -> [String] {
            ShortcutRegistry.entries(for: owner, resolved: resolved, overrides: overrides)
                .map { $0.definition.id }
        }

        T.expectEqual(rows(.utility(.screenshot)).count, 6, "Screenshot's six capture keys")
        T.expectEqual(rows(.utility(.windowSnap)).count, 12, "eleven snap keys plus centre")
        T.expectEqual(rows(.utility(.translate)).count, 4)
        T.expectEqual(rows(.utility(.macVision)).count, 1)
        T.expectEqual(rows(.utility(.devTools)).count, 6, "its six text tools")
        T.expectEqual(rows(.utility(.pomodoro)).count, 1)
        T.expectEqual(rows(.palette).count, 1, "the summon")
        T.expectEqual(rows(.popover).count, 1)
        T.expectEqual(rows(.ai).count, 1)
        T.expectEqual(rows(.utility(.emptyTrash)).count, 0, "destructive, never offered")

        // The page that only ships a pane key still opens with one, which is
        // the whole point of the per-page keys.
        for section in UtilitySection.allCases where section != .emptyTrash {
            T.expectFalse(rows(.utility(section)).isEmpty,
                          "\(section.settingsTitle) would open with no key")
        }

        // And the rows are a partition: no key is drawn by two pages.
        var drawn: [String] = []
        let owners: [ShortcutOwner] = [.palette, .popover, .ai, .about]
            + UtilitySection.allCases.map { ShortcutOwner.utility($0) }
        for owner in owners { drawn += rows(owner) }
        T.expectEqual(drawn.count, Set(drawn).count, "a key is drawn by more than one page")
    }

    T.run("search finds a key by name, by owner, and by combo") {
        let utilities = Utilities()
        let resolved = ShortcutRegistry.resolvedAll(utilities: utilities)

        T.expectEqual(ShortcutRegistry.filtered(resolved, query: "   ").count, resolved.count,
                      "a blank query is not a filter")
        T.expect(ShortcutRegistry.filtered(resolved, query: "mac vision")
            .contains { $0.definition.id == ShortcutRegistry.macVisionID },
                 "by title")
        T.expect(ShortcutRegistry.filtered(resolved, query: "window snap")
            .contains { $0.definition.id == ShortcutRegistry.snapID(.leftHalf) },
                 "by the utility it belongs to")
        T.expect(ShortcutRegistry.filtered(resolved, query: "⌃⌥S")
            .contains { $0.definition.id == ShortcutRegistry.screenshotID },
                 "by the combo on the row")
        T.expect(ShortcutRegistry.filtered(resolved, query: "nothing-matches-this").isEmpty)
    }

    T.run("every shipped key is distinct, free of macOS, and types nothing") {
        // audit/14 §4: the whole shipped set, checked as a set. No Suggest
        // button exists any more, so this is the only place a shipped combo can
        // be wrong -- and it fails the build when one is.
        let defaults = ShortcutRegistry.definitions(utilities: Utilities())
            .compactMap { definition -> (String, PaletteHotkey)? in
                guard let combo = definition.defaultCombo else { return nil }
                return (definition.id, combo)
            }
        T.expect(defaults.count >= 50, "expected the full shipped set, got \(defaults.count)")

        let identifiers = defaults.map { "\($0.1.keyCode)-\($0.1.modifiers)" }
        T.expectEqual(identifiers.count, Set(identifiers).count, "two entries ship the same key")

        // The summon is the one deliberate overlap: ⌘Space is Spotlight's on a
        // fresh Mac, kept because it is what this app has always shipped
        // (audit/13 section D, consequence 1, and the row says so).
        for (id, combo) in defaults where id != ShortcutRegistry.paletteSummonID {
            T.expectNil(MacOSReservedShortcuts.collidesWithSystem(combo),
                        "\(id) ships \(combo.displayString), which macOS already owns")
        }

        // The safe families: ⌃⌥ and ⌃⌥⇧ type nothing. The two exceptions are the
        // bare-⌥ utility keys that shipped before this plan and are kept.
        let keptBare = [ShortcutRegistry.macVisionID, ShortcutRegistry.translateID]
        for (id, combo) in defaults where !keptBare.contains(id) && id != ShortcutRegistry.paletteSummonID {
            let modifiers = combo.modifiers
            T.expect(modifiers == UInt32(controlKey | optionKey)
                     || modifiers == UInt32(controlKey | optionKey | shiftKey),
                     "\(id) ships \(combo.displayString), outside the families that type nothing")
        }
    }

    T.run("a shipped key always draws; an added key draws only while it holds one") {
        // The two halves of the rendering rule (audit/14 §2 and §3).
        let utilities = Utilities()
        let resolved = ShortcutRegistry.resolvedAll(utilities: utilities)
        let shipped = resolved.first { $0.definition.defaultCombo != nil }!
        T.expect(ShortcutRegistry.isRenderable(shipped, overrides: [:]),
                 "a shipped key draws on a fresh install")

        // Clearing a shipped key keeps its row: that row is the record button.
        let cleared = [shipped.definition.id: ShortcutOverride(combo: nil, cleared: true, enabled: true)]
        T.expect(ShortcutRegistry.isRenderable(shipped, overrides: cleared),
                 "a cleared shipped key must still draw its record button")

        // A command with no shipped key draws nothing until a key is added, and
        // stops drawing the moment that key is cleared.
        let aboutID = ShortcutRegistry.commandID("report_bug")
        guard let added = resolved.first(where: { $0.definition.id == aboutID }) else {
            T.expect(false, "report_bug should be in the registry as an About entry")
            return
        }
        T.expectFalse(ShortcutRegistry.isRenderable(added, overrides: [:]),
                      "an entry that ships no key draws no row")
        T.expect(ShortcutRegistry.isRenderable(added, overrides: [
            aboutID: ShortcutOverride(combo: PaletteHotkey(keyCode: Int(kVK_ANSI_B),
                                                          modifiers: UInt32(controlKey)),
                                      cleared: false, enabled: true)
        ]), "an added key draws its row")
        T.expectFalse(ShortcutRegistry.isRenderable(added, overrides: [
            aboutID: ShortcutOverride(combo: nil, cleared: true, enabled: true)
        ]), "clearing an added key removes its row")
    }

    T.run("the recorder's own-key warning list matches the shipped defaults") {
        // The list is what stops a recorded summon from eating a family's key.
        // It is written by hand (the recorder has no Utilities), so it is
        // pinned here: a new default that is missing from it would be silently
        // claimable, and a stale entry would warn about a key nobody has.
        let defaults = ShortcutRegistry.definitions(utilities: Utilities())
            .compactMap { definition -> (String, PaletteHotkey)? in
                guard let combo = definition.defaultCombo else { return nil }
                return (definition.id, combo)
            }
        for (id, combo) in defaults where id != ShortcutRegistry.paletteSummonID {
            T.expect(PaletteHotkey.reservedConflict(keyCode: combo.keyCode,
                                                    modifiers: combo.modifiers) != nil,
                     "\(id) ships \(combo.displayString) and the recorder does not warn about it")
        }
        for entry in PaletteHotkey.reservedCombos {
            T.expect(defaults.contains { $0.1.keyCode == entry.keyCode && $0.1.modifiers == entry.modifiers },
                     "\(entry.label) is no longer a shipped default")
        }
    }

    T.run("a backup carries the keys, and a restore brings them back") {
        // Plan L: recorded keys ride the existing Back Up / Restore, and a
        // restore must take effect without a relaunch (it posts the same
        // change the registrar listens for).
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("utilix-shortcut-backup-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let manager = MemoryManager(baseDirectory: dir)
        let id = ShortcutRegistry.commandID("keep_awake")
        let combo = PaletteHotkey(keyCode: Int(kVK_ANSI_K), modifiers: UInt32(controlKey | optionKey))
        ShortcutStore.save([id: ShortcutOverride(combo: combo, cleared: false, enabled: true)])

        let file = dir.appendingPathComponent("backup.json")
        T.expect(manager.writeExport(to: file), "the export has to be writable")
        let payload = (try? Data(contentsOf: file))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        T.expect(payload?["shortcuts"] != nil, "the keys are in the file")

        // Wipe the live table, then restore: the key comes back.
        ShortcutStore.save([:])
        T.expectNil(ShortcutStore.load()[id])
        _ = manager.importData(from: file)
        T.expectEqual(ShortcutStore.load()[id]?.combo, combo,
                      "a restore brings the recorded key back")
        ShortcutStore.save([:])
    }

    T.run("every row can name its own icon and owner") {
        // A blank icon renders as an invisible row; a missing owner means the
        // map would group an entry under nothing.
        for entry in ShortcutRegistry.resolvedAll(utilities: Utilities()) {
            T.expectFalse(entry.definition.rowIcon.isEmpty,
                          "\(entry.definition.id) has no icon")
            T.expectFalse(entry.definition.owner.title.isEmpty,
                          "\(entry.definition.id) has no owner name")
        }
    }
}
#endif
