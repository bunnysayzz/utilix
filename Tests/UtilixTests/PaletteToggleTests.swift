import Foundation
#if DEBUG
@testable import UtilixCore

func runPaletteToggleTests() {
    T.run("settings summon toggles: up takes it away, otherwise bring here") {
        // Same contract as the palette hotkey (gear, app menu ⌘,, status
        // menu): a summon with Settings on screen closes it, anything else
        // brings the singleton here. The stale-flag case (windowExists true,
        // windowVisible false — ordered out, a Space slide, a system dialog)
        // must still SHOW, never toggle into nothing.
        T.expectEqual(AppDelegate.settingsSummon(windowExists: false, windowVisible: false), .bringHere)
        T.expectEqual(AppDelegate.settingsSummon(windowExists: true, windowVisible: false), .bringHere)
        T.expectEqual(AppDelegate.settingsSummon(windowExists: true, windowVisible: true), .toggleOff)
        // A visible window can only exist if it was created.
        T.expectEqual(AppDelegate.settingsSummon(windowExists: false, windowVisible: true), .toggleOff)
    }

    T.run("hidden flag always shows") {
        T.expect(CommandPaletteController.toggleDecision(flagVisible: false, windowVisible: false))
        T.expect(CommandPaletteController.toggleDecision(flagVisible: false, windowVisible: true))
    }

    T.run("stale flag heals to show, live window hides") {
        // Flag says up but the window is gone (Space slide, lost race,
        // system dialog dismissing behind our back): show, never a no-op
        // hide. Companion rule lives in showPalette/onDismiss, which must
        // never refuse a show or ignore a real dismissal based on the flag.
        T.expect(CommandPaletteController.toggleDecision(flagVisible: true, windowVisible: false))
        // Truly up: normal toggle hides.
        T.expectFalse(CommandPaletteController.toggleDecision(flagVisible: true, windowVisible: true))
    }

    T.run("resign hides only when focus left the app") {
        // System dialog took key but the app is still frontmost (chat Clear
        // All confirm): stay up. This was the toggle-off strand.
        T.expectFalse(PaletteDismiss.shouldHideOnResign(
            appActive: true, ownWindowIsKey: true, hideIsToggle: false,
            isModal: false, stillVisible: true))
        // Non-activating palette, a menu/popover/dialog of ours took key
        // while the app stayed inactive: stay up, the menu owns the beat.
        T.expectFalse(PaletteDismiss.shouldHideOnResign(
            appActive: false, ownWindowIsKey: true, hideIsToggle: false,
            isModal: false, stillVisible: true))
        // Clicked out / Cmd+Tabbed away: no Utilix window holds key.
        T.expect(PaletteDismiss.shouldHideOnResign(
            appActive: false, ownWindowIsKey: false, hideIsToggle: false,
            isModal: false, stillVisible: true))
        // Programmatic hides and modal brackets own their lifecycle.
        T.expectFalse(PaletteDismiss.shouldHideOnResign(
            appActive: false, ownWindowIsKey: false, hideIsToggle: true,
            isModal: false, stillVisible: true))
        T.expectFalse(PaletteDismiss.shouldHideOnResign(
            appActive: false, ownWindowIsKey: false, hideIsToggle: false,
            isModal: true, stillVisible: true))
        // Already ordered out: nothing to do.
        T.expectFalse(PaletteDismiss.shouldHideOnResign(
            appActive: false, ownWindowIsKey: false, hideIsToggle: false,
            isModal: false, stillVisible: false))
    }

    T.run("showcase gate: once per version, palette-on, real build, no modal") {
        // The matrix the AppDelegate showcase path implements: exactly one
        // true row. Test builds never (rebuilt constantly, every build is
        // "new"); seen versions never re-show; menu-bar-only respects the
        // explicit choice (silent markSeen); modal up defers.
        T.expect(PaletteShowcaseGate.shouldShowcase(
            isTestBuild: false, isNewVersion: true, paletteEnabled: true, modalUp: false))
        T.expectFalse(PaletteShowcaseGate.shouldShowcase(
            isTestBuild: true, isNewVersion: true, paletteEnabled: true, modalUp: false))
        T.expectFalse(PaletteShowcaseGate.shouldShowcase(
            isTestBuild: false, isNewVersion: false, paletteEnabled: true, modalUp: false))
        T.expectFalse(PaletteShowcaseGate.shouldShowcase(
            isTestBuild: false, isNewVersion: true, paletteEnabled: false, modalUp: false))
        T.expectFalse(PaletteShowcaseGate.shouldShowcase(
            isTestBuild: false, isNewVersion: true, paletteEnabled: true, modalUp: true))
    }

    T.run("launch-open gate: every launch when palette on, real build only") {
        // Quit+reopen lands with the palette up regardless of version seen
        // state; test builds and menu-bar-only never open (modals defer at
        // fire time, not in this gate).
        T.expect(PaletteLaunchOpen.shouldOpen(isTestBuild: false, paletteEnabled: true))
        T.expectFalse(PaletteLaunchOpen.shouldOpen(isTestBuild: true, paletteEnabled: true))
        T.expectFalse(PaletteLaunchOpen.shouldOpen(isTestBuild: false, paletteEnabled: false))
        T.expectFalse(PaletteLaunchOpen.shouldOpen(isTestBuild: true, paletteEnabled: false))
    }
}
#endif
