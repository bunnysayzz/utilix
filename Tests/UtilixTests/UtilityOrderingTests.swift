import Foundation
#if DEBUG
@testable import UtilixCore

// Settings → Utilities ordering, and the catalog the grid draws from.
//
// The owner's rule (audit/12-settings-restructure.md): enabled utilities first,
// disabled ones after all of them, fixed positions inside each group. Switching
// a utility on never reorders anything; switching one off drops it behind every
// enabled one. The popover and the palette list enabled utilities only, so their
// order must be the same order with the second group absent.
func runUtilityOrderingTests() {

    let all = UtilitySection.allCases

    T.run("the catalog lists every utility exactly once") {
        T.expectEqual(UtilitySection.displayOrder.count, all.count)
        T.expectEqual(Set(UtilitySection.displayOrder), Set(all))
    }

    T.run("enabled utilities come first, disabled ones after, nothing lost") {
        let enabled: Set<UtilitySection> = [.keepAwake, .screenshot, .pomodoro]
        let ordered = UtilitySection.orderedForDisplay(enabled: { enabled.contains($0) })
        T.expectEqual(ordered.count, all.count, "no utility may be dropped")
        T.expectEqual(Set(ordered), Set(all), "and none duplicated")
        // Fixed positions inside the enabled group: catalog order, not the order
        // they were switched on in.
        T.expectEqual(Array(ordered.prefix(3)), [.keepAwake, .pomodoro, .screenshot])
        T.expectFalse(ordered.dropFirst(3).contains(where: { enabled.contains($0) }),
                      "no enabled utility may sit behind a disabled one")
    }

    T.run("all on and all off both fall back to plain catalog order") {
        T.expectEqual(UtilitySection.orderedForDisplay(enabled: { _ in true }),
                      UtilitySection.displayOrder)
        T.expectEqual(UtilitySection.orderedForDisplay(enabled: { _ in false }),
                      UtilitySection.displayOrder)
    }

    T.run("the popover and palette order is the same order minus the off ones") {
        // Both surfaces read `displayOrder.filter(enabled)`. That has to be
        // exactly the enabled prefix of the grid's order, or the three surfaces
        // disagree about where a utility lives.
        for enabled in [Set<UtilitySection>(),
                        Set([UtilitySection.clipboardHistory]),
                        Set([.snippets, .gifRecorder, .emptyTrash]),
                        Set(all)] {
            let grid = UtilitySection.orderedForDisplay(enabled: { enabled.contains($0) })
            let surfaces = UtilitySection.displayOrder.filter { enabled.contains($0) }
            let gridEnabled = grid.filter { enabled.contains($0) }
            T.expectEqual(gridEnabled, surfaces, "surfaces must match the grid's enabled order")
            T.expectEqual(Array(grid.prefix(surfaces.count)), surfaces)
        }
    }

    T.run("switching one on does not move the others") {
        // Before: A and B are on. After: C is on too. A and B keep their
        // positions relative to each other, and C keeps its catalog position
        // inside the enabled group instead of jumping to the front.
        let before: Set<UtilitySection> = [.keepAwake, .translate]
        let after = before.union([.colorPicker])
        let a = UtilitySection.orderedForDisplay(enabled: { before.contains($0) })
            .filter { before.contains($0) }
        let b = UtilitySection.orderedForDisplay(enabled: { after.contains($0) })
            .filter { before.contains($0) }
        T.expectEqual(a, b)
        let enabledOrder = UtilitySection.orderedForDisplay(enabled: { after.contains($0) })
            .filter { after.contains($0) }
        T.expectEqual(enabledOrder, [.keepAwake, .colorPicker, .translate])
    }

    T.run("every bound command has exactly one home") {
        // Shortcuts moved onto utility pages (audit/12-settings-restructure.md),
        // which is exactly the kind of move that can lose a command: it can end
        // up claimed by two utilities, or by none. Every bindable command the
        // app offers must be reachable from one place and one only.
        let utilities = Utilities()
        let all = PaletteCommand.allCommands(from: utilities)
            .filter { !$0.hidden && CommandHotkeys.isBindable($0.id) }
        var owned = Set<String>()
        var claimedTwice: [String] = []
        for section in UtilitySection.allCases {
            for cmd in PaletteCommand.commands(for: section, utilities: utilities) {
                if !owned.insert(cmd.id).inserted { claimedTwice.append(cmd.id) }
            }
        }
        T.expect(claimedTwice.isEmpty, "claimed by more than one utility: \(claimedTwice)")
        // No "no utility" bucket since audit/14: the only non-utility home left
        // is the app-surface pages, and nothing may sit in two of them.
        let appSurface = all.filter { cmd in
            switch ShortcutRegistry.owner(forCommandID: cmd.id) {
            case .popover, .ai, .about: return true
            default: return false
            }
        }
        // A duplicate action is covered by the entry it duplicates, so it is
        // the one case with no owner of its own.
        let homeless = all.filter {
            ShortcutRegistry.duplicateActionIDs[$0.id] == nil
                && ShortcutRegistry.owner(forCommandID: $0.id) == nil
        }
        T.expect(homeless.isEmpty, "bindable commands with no home: \(homeless.map(\.id))")
        T.expect(owned.isDisjoint(with: Set(appSurface.map(\.id))),
                 "a command cannot be both a utility's and an app surface's")
        let duplicates = Set(all.map(\.id).filter { ShortcutRegistry.duplicateActionIDs[$0] != nil })
        let lost = Set(all.map(\.id))
            .subtracting(owned)
            .subtracting(appSurface.map(\.id))
            .subtracting(duplicates)
        T.expect(lost.isEmpty, "bindable commands with no home left: \(lost)")
    }

    T.run("a utility owns its own pane command and its action commands") {
        let utilities = Utilities()
        let screenshot = Set(PaletteCommand.commands(for: .screenshot, utilities: utilities).map(\.id))
        T.expect(screenshot.contains(UtilitySection.screenshot.paletteUtilityID),
                 "the command that opens Screenshot belongs to Screenshot")
        T.expect(screenshot.contains("capture_region"), "so does its region capture command")
        let snap = Set(PaletteCommand.commands(for: .windowSnap, utilities: utilities).map(\.id))
        T.expect(snap.contains("snap_left"), "snap commands belong to Window Snap")
        T.expect(snap.contains(UtilitySection.windowSnap.paletteUtilityID))
    }

    T.run("every utility can name and describe itself in Settings") {
        // The grid and each utility's own page read these two strings, so a new
        // utility cannot ship as a blank card.
        for section in all {
            T.expectFalse(section.settingsTitle.isEmpty, "\(section) has no Settings title")
            T.expectFalse(section.gridSummary.isEmpty, "\(section) has no one-line description")
            T.expect(section.settingsTitle.count <= 24, "\(section) title is too long for a card")
        }
    }
}
#endif
