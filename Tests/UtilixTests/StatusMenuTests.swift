import Foundation
#if DEBUG
@testable import UtilixCore

// Right-click menu model: same four actions in the historic order, honest
// key hints, the toggle decision, and the centering offset. The custom
// panel/view (hover tokens, highlight/confirm indices, moveSelection) were
// DELETED with the native-NSMenu rebuild, hover/keyboard state is AppKit's
// job now; centering is one measured popUp offset (see below).
func runStatusMenuTests() {

    T.run("rows keep the historic order with separators between groups") {
        // Groups: Settings | Check for Updates | About + Report a Bug |
        // Quit, a separator between every group (plus the version footer
        // AppDelegate appends). "Check for Updates…" opens Settings → About
        // AND starts the check (single update UI, one click, no second
        // press needed). "Report a Bug…" opens Settings → About AND pops
        // the bug form (single feedback UI).
        let rows = StatusMenuModel.rows()
        T.expectEqual(rows.count, 8)
        let actions = StatusMenuModel.actionRows()
        T.expectEqual(actions, [.settings, .checkForUpdates, .about, .reportBug, .quit])
        T.expectEqual(StatusMenuAction.checkForUpdates.accessibilityHint, "Opens Settings · About and checks for updates")
        T.expectEqual(StatusMenuAction.reportBug.accessibilityHint, "Opens Settings · About and starts a bug report")
    }

    T.run("every action has icon, title, and honest hints") {
        for action in StatusMenuAction.allCases {
            T.expect(!action.title.isEmpty)
            T.expect(!action.icon.isEmpty)
            T.expect(!action.accessibilityHint.isEmpty)
        }
        // Non-filled glyphs, same family as the popover/palette rows.
        T.expectEqual(StatusMenuAction.settings.icon, "gearshape")
        T.expectEqual(StatusMenuAction.checkForUpdates.icon, "arrow.down.circle")
        T.expectEqual(StatusMenuAction.about.icon, "info.circle")
        T.expectEqual(StatusMenuAction.reportBug.icon, "exclamationmark.bubble")
        T.expectEqual(StatusMenuAction.reportBug.title, "Report a Bug…")
        T.expectEqual(StatusMenuAction.quit.icon, "power")
        // Only genuinely wired shortcuts may show a hint.
        T.expectEqual(StatusMenuAction.settings.keyHint, "⌘,")
        T.expectEqual(StatusMenuAction.quit.keyHint, "⌘Q")
        T.expectNil(StatusMenuAction.checkForUpdates.keyHint)
        T.expectNil(StatusMenuAction.about.keyHint)
        T.expectNil(StatusMenuAction.reportBug.keyHint)
    }

    T.run("second right-click dismisses an open menu") {
        // The reported bug: right-click always re-showed (the retired panel
        // never toggled). Native menu: open + right-click = dismiss.
        T.expect(StatusMenuModel.shouldDismissOnRightClick(menuOpen: true))
        T.expectFalse(StatusMenuModel.shouldDismissOnRightClick(menuOpen: false))
    }

    T.run("check row starts a check only when safe") {
        // One-click contract: About always opens; the check fires only when
        // updates can run and none is already in flight.
        T.expect(StatusMenuModel.shouldStartCheckOnOpen(canCheck: true, alreadyChecking: false))
        T.expectFalse(StatusMenuModel.shouldStartCheckOnOpen(canCheck: false, alreadyChecking: false))
        T.expectFalse(StatusMenuModel.shouldStartCheckOnOpen(canCheck: true, alreadyChecking: true))
        T.expectFalse(StatusMenuModel.shouldStartCheckOnOpen(canCheck: false, alreadyChecking: true))
    }

    T.run("slim shape drops the updates row, separators never collapse") {
        let full = StatusMenuModel.rows()
        T.expect(StatusMenuModel.actionRows().contains(.checkForUpdates))
        let slim = StatusMenuModel.rows(includeUpdates: false)
        let actions = slim.compactMap { row -> StatusMenuAction? in
            if case .action(let a) = row { return a }
            return nil
        }
        T.expectFalse(actions.contains(.checkForUpdates))
        T.expectEqual(actions, [.settings, .about, .reportBug, .quit])
        T.expectEqual(full.count, slim.count + 2)
    }

    T.run("menu x-offset centers the menu under the icon") {
        // popUp(positioning:at:in:) pins the menu's TOP-LEFT at the point
        // (Apple docs), so centering = shift left by half the width delta:
        // menuCenter (x + menuW/2) must equal iconCenter (buttonW/2).
        // The 2026-09 report: performClick anchored the menu's leading edge
        // near the icon, one-sided. This pins the offset contract.
        let x = StatusMenuModel.centeredMenuX(buttonWidth: 22, menuWidth: 222)
        T.expectEqual(x, -100)
        // Identity check, not just the constant: center lands on center.
        T.expectEqual(x + 222 / 2, 22 / 2)
        // Narrower-than-icon menu shifts right instead (same formula).
        T.expectEqual(StatusMenuModel.centeredMenuX(buttonWidth: 100, menuWidth: 60), 20)
        // Equal widths: no shift.
        T.expectEqual(StatusMenuModel.centeredMenuX(buttonWidth: 44, menuWidth: 44), 0)
    }

    T.run("native menu centers under the icon, no manual geometry") {
        // Rows build from the model, and the slim/full row counts differ by
        // exactly the updates row (separators stay so grouping never
        // collapses). Positioning itself is covered by the offset test
        // above; popUp runs in the button's space so multi-display is safe.
        T.expectEqual(StatusMenuModel.rows().count, 8)
        T.expectEqual(StatusMenuModel.rows(includeUpdates: false).count, 6)
    }
}
#endif
