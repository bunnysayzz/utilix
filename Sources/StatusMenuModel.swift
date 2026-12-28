import Foundation
import CoreGraphics

// MARK: - Status Menu Model (right-click menu)
// Pure model for the menu-bar right-click menu. Same four actions as the
// historic menu (order preserved for muscle memory), plus a read-only
// version footer. Unit-tested; the AppDelegate maps actions to NSMenuItems.
//
// Shell history: the black-chrome StatusMenuPanel/StatusMenuView (custom
// NSPanel + SwiftUI) was REPLACED by a native NSMenu shown via
// statusItem.menu + button.performClick (VibeTunnel/Peekaboo popUp pattern
// for ownership, StackOverflow 59635971 for AppKit-centered positioning) ,
// the panel's nonactivating style meant outside clicks often never resigned
// key (nothing hid), hover/keyboard fought over two selection states
// (flicker), and right-click never toggled. Native menus dismiss on any
// outside click / Esc / Cmd-Tab by construction, with zero custom highlight
// state. The keyboard/highlight helpers below went with the panel;
// rows/titles/hints/order stay as the single tested contract.

enum StatusMenuAction: String, CaseIterable {
    case settings
    case checkForUpdates
    case about
    case reportBug
    case quit

    var title: String {
        switch self {
        case .settings: return "Settings…"
        case .checkForUpdates: return "Check for Updates…"
        case .about: return "About Utilix"
        case .reportBug: return "Report a Bug…"
        case .quit: return "Quit Utilix"
        }
    }

    var icon: String {
        // Kept for future custom surfaces: NSMenu renders its own look and
        // macOS injects "standard" images on Settings/Quit titles (stripped
        // in AppDelegate.stripMenuItemImages), so icons don't apply there.
        switch self {
        case .settings: return "gearshape"
        case .checkForUpdates: return "arrow.down.circle"
        case .about: return "info.circle"
        case .reportBug: return "exclamationmark.bubble"
        case .quit: return "power"
        }
    }

    /// Only shortcuts that are genuinely wired (see
    /// AppDelegate.setupMainMenu: ⌘, Settings and ⌘Q Quit) may claim a
    /// keyEquivalent, AppDelegate.menuItem(for:) enforces this 1:1, so an
    /// unwired hint can never appear. Showing a hint for an unwired
    /// shortcut would be dishonest.
    var keyHint: String? {
        switch self {
        case .settings: return "⌘,"
        case .quit: return "⌘Q"
        case .checkForUpdates, .about, .reportBug: return nil
        }
    }

    var accessibilityHint: String {
        switch self {
        case .settings: return "Opens Settings"
        case .checkForUpdates: return "Opens Settings · About and checks for updates"
        case .about: return "Opens Settings · About"
        case .reportBug: return "Opens Settings · About and starts a bug report"
        case .quit: return "Quits Utilix"
        }
    }
}

enum StatusMenuRow {
    case action(StatusMenuAction)
    case separator
}

struct StatusMenuModel {
    /// Fixed order mirrors the old NSMenu so existing muscle memory holds.
    /// Groups: Settings | Check for Updates | About + Report a Bug | Quit,
    /// each group split by a separator (plus the version footer AppDelegate
    /// appends). "Report a Bug…" routes to Settings → About (the single
    /// feedback UI) and pops the bug form there.
    /// "Check for Updates…" routes to Settings → About (the single update
    /// UI), it works in every build, so the row is always present.
    /// `includeUpdates` is kept for API compatibility; pass false only to
    /// assert the slim shape in tests.
    static func rows(includeUpdates: Bool = true) -> [StatusMenuRow] {
        var rows: [StatusMenuRow] = [.action(.settings), .separator]
        if includeUpdates {
            rows += [.action(.checkForUpdates), .separator]
        }
        rows += [.action(.about),
                 .action(.reportBug),
                 .separator,
                 .action(.quit)]
        return rows
    }

    static func actionRows() -> [StatusMenuAction] {
        rows().compactMap {
            if case .action(let a) = $0 { return a }
            return nil
        }
    }

    /// Toggle decision for the right-click menu: an open menu dismisses on
    /// second right-click (AppDelegate clears statusItem.menu either way in
    /// menuDidClose, no monitor, nothing to leak). Pure so the delegate
    /// and tests share it; the retired panel never toggled because
    /// showContextMenu() always re-showed.
    static func shouldDismissOnRightClick(menuOpen: Bool) -> Bool {
        menuOpen
    }

    /// One-click contract for the "Check for Updates…" row: the delegate
    /// calls this to decide whether starting a check is safe to add on top
    /// of opening About. Skips when updates can't run (dev/test bundle) or
    /// a manual check is already in flight, About opens either way.
    /// Pure so AppDelegate and tests share it.
    static func shouldStartCheckOnOpen(canCheck: Bool, alreadyChecking: Bool) -> Bool {
        canCheck && !alreadyChecking
    }

    /// X-offset (in the status-item button's own coordinate space) that
    /// centers an NSMenu under the icon. popUp(positioning:at:in:) pins the
    /// menu's TOP-LEFT at the given point (Apple docs), so centering means
    /// shifting left by half the width delta: menuCenter == iconCenter.
    /// Pure so AppDelegate and tests share it. A wider-than-icon menu (the
    /// normal case) yields a negative x, correct, it extends left.
    static func centeredMenuX(buttonWidth: CGFloat, menuWidth: CGFloat) -> CGFloat {
        (buttonWidth - menuWidth) / 2
    }
}
