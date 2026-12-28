import AppKit
import Foundation
#if DEBUG
@testable import UtilixCore

// Presentation contract for system panels, save destinations, and the
// fullscreen context probe (Sources/Core/PanelPresentation.swift). Pure rules
// only: nothing here opens a real panel, window, or web view, so the suite
// stays headless.

/// `CGWindowListCopyWindowInfo`-shaped entry for the probe tests.
private func utilixWindowInfo(pid: Int32, layer: Int, bounds: CGRect) -> [String: Any] {
    [
        kCGWindowOwnerPID as String: NSNumber(value: pid),
        kCGWindowLayer as String: NSNumber(value: layer),
        kCGWindowBounds as String: bounds.dictionaryRepresentation,
    ]
}

func runPanelPresentationTests() {

    /// Runs the main queue until `done` or the timeout. The app defers some
    /// work by one main-queue tick on purpose, and this process runs the whole
    /// suite: unrelated work already queued can delay the drain past any single
    /// interval, so a fixed wait would be a coin flip.
    func drainMainQueue(until done: () -> Bool, timeout: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(timeout)
        while !done() && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }

    T.run("every interactive overlay surface takes the initial click") {
        // Overlays are presented WITHOUT activating this app (see
        // OverlayPresentation.present), so the panel is not key when it appears
        // and AppKit uses a mouse-down in an inactive window to make it key
        // instead of handing it to the view — unless the view says it accepts
        // the first mouse. That is the reported "the first drag does nothing,
        // the second one works", in the screenshot selector and in Mac Vision
        // (one view), and it is equally true of the session pills' Stop/Done
        // button and the ruler's measure surface. Any new interactive surface
        // on a presented panel belongs in this list.
        T.expect(NativeSelectionView(frame: .zero).acceptsFirstMouse(for: nil),
                 "the selector would eat the first drag")
        T.expect(StatusPillView(frame: .zero).acceptsFirstMouse(for: nil),
                 "a session's only control would need two clicks")
        T.expect(RulerMeasureView(frame: .zero).acceptsFirstMouse(for: nil),
                 "the ruler would eat the first measure drag")
        T.expect(FirstMouseButton(title: "Stop", target: nil, action: nil)
                    .acceptsFirstMouse(for: nil),
                 "a button on a pill would need two clicks")
    }

    T.run("atomic copy creates, replaces, and never deletes the destination first") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("utilix-atomic-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = dir.appendingPathComponent("source.bin")
        let destination = dir.appendingPathComponent("destination.bin")
        try? Data("new".utf8).write(to: source)

        // Create path.
        do { try AtomicFileCopy.replace(destination: destination, withContentsOf: source) }
        catch { T.fail("create path threw: \(error)") }
        T.expectEqual((try? String(contentsOf: destination, encoding: .utf8)) ?? "?", "new")

        // Replace path: the destination exists, the new bytes must win.
        try? Data("newer".utf8).write(to: source)
        do { try AtomicFileCopy.replace(destination: destination, withContentsOf: source) }
        catch { T.fail("replace path threw: \(error)") }
        T.expectEqual((try? String(contentsOf: destination, encoding: .utf8)) ?? "?", "newer")

        // Failure path: a missing source must throw and leave the destination
        // intact. The old remove-then-copy deleted it before the copy could
        // fail, so a failed save destroyed the file it was replacing.
        let missing = dir.appendingPathComponent("does-not-exist.bin")
        var threw = false
        do { try AtomicFileCopy.replace(destination: destination, withContentsOf: missing) }
        catch { threw = true }
        T.expect(threw, "missing source must throw")
        T.expectEqual((try? String(contentsOf: destination, encoding: .utf8)) ?? "?", "newer")

        // And no temp file survives the failure.
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        T.expectFalse(leftovers.contains { $0.hasPrefix(".utilix-") },
                      "temp copy left behind: \(leftovers)")
    }

    T.run("remembered save folder round-trips and never hands back a dead path") {
        let suiteName = "utilix.tests.panel.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            T.fail("could not open a throwaway defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        T.expectNil(UtilixPanelPresenter.rememberedDirectory(defaults: defaults),
                    "fresh suite must have no remembered folder")

        let temp = FileManager.default.temporaryDirectory
        let live = temp.appendingPathComponent("utilix-live-\(UUID().uuidString)")
        let dead = temp.appendingPathComponent("utilix-dead-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: live) }

        UtilixPanelPresenter.rememberDirectory(live, defaults: defaults)
        T.expectEqual(UtilixPanelPresenter.rememberedDirectory(defaults: defaults)?.path ?? "", live.path)

        // A folder that does not exist is never stored, so it cannot replace a
        // good one (the "save into folder A, next panel opens in folder B" bug).
        UtilixPanelPresenter.rememberDirectory(dead, defaults: defaults)
        T.expectEqual(UtilixPanelPresenter.rememberedDirectory(defaults: defaults)?.path ?? "", live.path)

        // Once the remembered folder is gone, the panel gets no stale path.
        try? FileManager.default.removeItem(at: live)
        T.expectNil(UtilixPanelPresenter.rememberedDirectory(defaults: defaults),
                    "deleted folder must not be handed back")
    }

    T.run("modal bracket is only needed for the palette host") {
        T.expect(UtilixPanelPresenter.needsModalBracket(hostIsPalette: true))
        T.expectFalse(UtilixPanelPresenter.needsModalBracket(hostIsPalette: false))
        T.expectEqual(UtilixPanelPresenter.lastDirectoryKey, "utilix.lastSaveDirectory")
    }

    T.run("fullscreen probe: foreign screen-covering window only") {
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)

        // Another app covering the whole display: a fullscreen Space.
        T.expect(FullscreenContext.coversDisplay(
            windows: [utilixWindowInfo(pid: 4242, layer: 0, bounds: display)],
            ownPID: 1, displayBounds: display))

        // Our own window never counts, however big.
        T.expectFalse(FullscreenContext.coversDisplay(
            windows: [utilixWindowInfo(pid: 1, layer: 0, bounds: display)],
            ownPID: 1, displayBounds: display))

        // A zoomed (green-button) window on a desktop stays shorter than the
        // display frame because of the menu bar, so it is not a fullscreen Space.
        T.expectFalse(FullscreenContext.coversDisplay(
            windows: [utilixWindowInfo(pid: 4242, layer: 0, bounds: CGRect(x: 0, y: 0, width: 1440, height: 875))],
            ownPID: 1, displayBounds: display))

        // Floating panels and overlays are above layer 0 and prove nothing.
        T.expectFalse(FullscreenContext.coversDisplay(
            windows: [utilixWindowInfo(pid: 4242, layer: 101, bounds: display)],
            ownPID: 1, displayBounds: display))

        // Nothing on screen: ordinary desktop.
        T.expectFalse(FullscreenContext.coversDisplay(windows: [], ownPID: 1, displayBounds: display))
    }

    T.run("presentation band never floats outside a fullscreen context") {
        // The anti-pattern this pins: a raised band everywhere would park
        // Settings above other apps' windows on an ordinary desktop.
        T.expectEqual(FullscreenContext.level(forForeignFullscreen: false).rawValue,
                      NSWindow.Level.normal.rawValue)
        T.expectEqual(FullscreenContext.level(forForeignFullscreen: true).rawValue,
                      NSWindow.Level.popUpMenu.rawValue)
    }

    T.run("runModal panel follows its host's band, never guesses one") {
        // Ordinary host (a desktop Settings window): the system default holds.
        T.expectEqual(UtilixPanelPresenter.modalBand(hostLevel: .normal).rawValue,
                      NSWindow.Level.modalPanel.rawValue)
        // Host carrying the fullscreen band: the panel must be raised with it or
        // an export from that window opens behind the window that asked for it.
        T.expectEqual(UtilixPanelPresenter.modalBand(hostLevel: .popUpMenu).rawValue,
                      NSWindow.Level.popUpMenu.rawValue)
    }

    T.run("overlay Space contract: every Space, and never by activating us") {
        // A selector summoned with ⌥X inside a fullscreen app used to land on a
        // desktop, because the overlay was a plain window ordered front after
        // NSApp.activate. Apple's answer for this exact problem (DTS, forum
        // thread 826308, macOS 26) is a non-activating panel that is present on
        // every Space, at a level above full-screen content.
        let behavior = OverlayPresentation.spaceBehavior
        T.expect(behavior.contains(.canJoinAllSpaces),
                 "the overlay has to be present on the Space the user is on")
        T.expect(behavior.contains(.canJoinAllApplications),
                 "canJoinAllSpaces alone does not span other apps' Spaces")
        T.expect(behavior.contains(.fullScreenAuxiliary),
                 "an overlay must be allowed over a fullscreen Space")
        // The panel half of the recipe: a titled or activating window cannot
        // be shown over another app's fullscreen Space without a Space switch.
        T.expect(OverlayPresentation.panelStyleMask.contains(.nonactivatingPanel),
                 "the overlay panel must not activate this app when ordered front")
        T.expectFalse(OverlayPresentation.panelStyleMask.contains(.titled),
                      "the overlays are borderless")
        // The floats above the overlay band, one level at a time, so a loupe
        // drawn over a measure overlay cannot end up under it (audit R4).
        T.expect(OverlayPresentation.overlayFloatLevel.rawValue
                    > OverlayPresentation.overlayLevel.rawValue,
                 "the floating overlay band sits above the overlay band")
        T.expect(OverlayPresentation.overlayLevel.rawValue >= NSWindow.Level.screenSaver.rawValue,
                 "below the screen-saver band, full-screen content covers the overlay")
        T.expect(OverlayPresentation.overlayLevel.rawValue > NSWindow.Level.popUpMenu.rawValue,
                 "a full-display overlay sits above the palette band")
    }

    T.run("auxiliary surfaces are non-activating and do not move with activation") {
        // The annotate editor and Settings go up while the user is working in
        // another app's fullscreen Space. An activating window ordered front
        // there is the swipe the owner kept reporting (measured: showing the
        // editor cold left it visible but NOT key, and zero keystrokes reached
        // it; the fix is the palette's recipe).
        T.expect(OverlayPresentation.editorStyleMask.contains(.nonactivatingPanel),
                 "the editor must take key status without activating this app")
        T.expect(OverlayPresentation.editorStyleMask.contains(.titled),
                 "the editor is a real window the user moves, resizes and closes")
        T.expect(OverlayPresentation.editorStyleMask.contains(.closable),
                 "the editor needs its close button")
        let behavior = OverlayPresentation.editorSpaceBehavior
        T.expect(behavior.contains(.fullScreenAuxiliary),
                 "the editor must be composable over a fullscreen Space")
        T.expectFalse(behavior.contains(.moveToActiveSpace),
                      ".moveToActiveSpace is what let activation drag the window and the user across Spaces")
        T.expectFalse(behavior.contains(.canJoinAllSpaces),
                      "an editor on every Space flashes through swipes for no benefit")
    }

    T.run("Settings follows the user on a desktop and never drags them off fullscreen") {
        // Regression (reported): Settings is a singleton that is only ordered
        // out, never destroyed, so it keeps the Space association of wherever
        // it last lived. The desktop show activates (the window would otherwise
        // sit behind the frontmost app), and Apple's rule for the flag is
        // exact: `.moveToActiveSpace` is "moved to the active space instead of
        // switching spaces". Drop the flag and macOS answers the summon by
        // switching to the window's old Space, sliding the user back (the
        // "opening Settings on another desktop takes me back" report).
        let desktop = OverlayPresentation.settingsSpaceBehavior(raisedBand: false)
        T.expect(desktop.contains(.moveToActiveSpace),
                 "a desktop summon must pull the window to the summoning Space")
        T.expect(desktop.contains(.fullScreenAuxiliary),
                 "the window must stay admissible over a fullscreen Space")
        // Over a foreign fullscreen Space the presentation is non-activating,
        // so the flag must not ride along: activation plus
        // `.moveToActiveSpace` is what dragged the window, and the user,
        // across Spaces in that case.
        let fullscreen = OverlayPresentation.settingsSpaceBehavior(raisedBand: true)
        T.expectFalse(fullscreen.contains(.moveToActiveSpace),
                      "a fullscreen summon must not move with activation")
        T.expect(fullscreen.contains(.fullScreenAuxiliary),
                 "the fullscreen summon must be composable over the Space")
    }

    T.run("an auxiliary surface only skips activation over a foreign fullscreen") {
        // Over fullscreen: activating is what leaves the Space, so present
        // without it (measured: 0 Space changes, keys still arrive).
        T.expect(OverlayPresentation.presentsWithoutActivating(raisedBand: true))
        // On a desktop: the window is at .normal, and an inactive app's normal
        // window fronts behind the active app's windows, so it must activate.
        T.expectFalse(OverlayPresentation.presentsWithoutActivating(raisedBand: false))
    }

    T.run("a summoning surface only steps aside when the capture will start") {
        // The palette and the popover hide for the selection so the user is
        // looking at their screen, not at a panel the overlay covers. But a
        // refusal must leave the pane in place: that pane is what shows the
        // reason, and on a live capture the same press means Stop.
        T.expectFalse(Utilities.macVisionDismissesSurface(availabilityError: "No Screen Recording",
                                                         isCapturing: false))
        T.expectFalse(Utilities.macVisionDismissesSurface(availabilityError: nil, isCapturing: true))
        T.expect(Utilities.macVisionDismissesSurface(availabilityError: nil, isCapturing: false))
    }

    T.run("the surface that stepped aside comes back when the capture ends") {
        // Every ending runs the same teardown, so a cancel (Escape, or the
        // capture timing out) cannot strand the user on a desktop with the
        // palette they asked from closed for good.
        let utilities = Utilities()
        var restored = 0
        var dismissed = 0
        utilities.registerMacVisionSurfaceReturn(Utilities.MacVisionSurfaceReturn(
            dismiss: { dismissed += 1 },
            restore: { restored += 1 }))
        T.expectEqual(dismissed, 0, "registering the surface never dismisses it")
        utilities.cancelMacVisionCapture()
        // The restore is queued one tick so it lands after the overlay teardown
        // and the focus hand-back; drive the queue until it lands. Bounded, not
        // a fixed interval: this process runs the whole suite, so unrelated work
        // already queued on main can delay the drain past any single window.
        drainMainQueue(until: { restored == 1 })
        T.expectEqual(restored, 1, "the surface is put back on cancel")
        utilities.cancelMacVisionCapture()
        drainMainQueue(until: { restored > 1 }, timeout: 0.5)
        T.expectEqual(restored, 1, "a second teardown must not resurrect it")
    }

    T.run("Mac Vision summons are a toggle on every surface") {
        // ⌥X used to ignore the second press mid-capture, and the palette's
        // command row never started or stopped one at all. One rule now.
        T.expectEqual(Utilities.macVisionToggle(isCapturing: false), .start)
        T.expectEqual(Utilities.macVisionToggle(isCapturing: true), .stop)
    }

    T.run("pin cap evicts oldest, never refuses the newest pin") {
        T.expectEqual(PinnedScreenshotStore.evictionsNeeded(existing: 0), 0)
        T.expectEqual(PinnedScreenshotStore.evictionsNeeded(existing: 7), 0)
        T.expectEqual(PinnedScreenshotStore.evictionsNeeded(existing: 8), 1)
        T.expectEqual(PinnedScreenshotStore.evictionsNeeded(existing: 9), 2)
        T.expectEqual(PinnedScreenshotStore.evictionsNeeded(existing: 1, max: 1), 1)
        T.expectEqual(PinnedScreenshotStore.maxPinned, 8)
    }
}
#endif
