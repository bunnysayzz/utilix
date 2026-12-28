import AppKit
import Foundation
#if DEBUG
@testable import UtilixCore

// Fullscreen-Space dropdown: the popover must composite onto the Space the
// user is looking at, not the desktop behind a fullscreen window. AppKit
// owns the actual Space behavior, so what is pinned here is the contract
// AppDelegate applies on every show: activate-before-show (call-site order,
// reviewed not tested) plus these two collection flags stamped onto the
// live popover window after show (pure, tested).
func runPopoverSpaceTests() {

    T.run("prepared behaviors add the fullscreen flags") {
        let prepared = AppDelegate.preparedPopoverBehaviors(from: [])
        T.expect(prepared.contains(.fullScreenAuxiliary))
        T.expect(prepared.contains(.transient))
    }

    T.run("prepared behaviors preserve existing flags and stay idempotent") {
        // The popover window may already carry flags (e.g. managed); the
        // stamp must add, never replace, and re-stamping must be a no-op so
        // every show() can safely re-apply it (AppKit may recreate the
        // window between shows).
        let once = AppDelegate.preparedPopoverBehaviors(from: [.moveToActiveSpace])
        T.expect(once.contains(.moveToActiveSpace))
        T.expect(once.contains(.fullScreenAuxiliary))
        T.expect(once.contains(.transient))
        T.expectEqual(AppDelegate.preparedPopoverBehaviors(from: once), once)
    }
}
#endif
