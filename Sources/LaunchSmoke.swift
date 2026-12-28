import AppKit
import Foundation

/// Artifact smoke sweep: drives every palette pane once at launch, behind an
/// env gate, and logs one health line per pane.
///
/// Why this exists. 1.0.49 crashed the instant the Command Palette rendered
/// (EXC_BREAKPOINT resolving a resource that only resolves in the dev build
/// layout), and nothing automated noticed. The unit suite exercises the library
/// in the dev layout, and test/run_test.sh only asserted the process was still
/// alive after launch. A build that launches cleanly and dies on the first
/// palette open therefore passed every check and shipped to users.
///
/// Launching proves nothing; rendering does. scripts/smoke_test_app.sh launches
/// a REAL assembled bundle with this gate set and fails unless every pane
/// reports, so "the artifact opens and draws" is checked on the artifact
/// instead of inferred from the library.
///
/// Off for every normal launch: nothing here runs unless the env gate is set.
enum LaunchSmoke {
    /// Env gate. Set only by the smoke script.
    static let enableKey = "UTILIX_SMOKE_PALETTE"

    /// Per-pane line prefix. The pane named on the last line before a crash is
    /// the one that died, which is what makes a failure actionable.
    static let paneMarker = "smoke pane="

    /// Written after the last pane reports, so a check can tell "finished the
    /// whole sweep" from "died at pane N".
    static let completionMarker = "smoke complete panes="

    /// Longest a pane may take to show its palette before the sweep calls it a
    /// miss.
    ///
    /// The sweep used to sample visibility once after a fixed 0.3s pause, so a
    /// palette that was merely slow to order front under load was reported as
    /// not drawn: on a loaded machine the whole artifact gate went red on a
    /// different pane each run (measured 2026-09-23, load average 6.9). Polling
    /// keeps the assertion — a pane that never draws still fails — and turns
    /// the guess into a measured latency.
    static let paneWaitSeconds: Double = 3.0

    /// Settle time between panes, and the window in which a pane's palette has
    /// to stay up to count as drawn rather than flashed.
    static let paneSettleSeconds: Double = 0.6

    nonisolated static func isEnabled(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment[enableKey] == "1"
    }

    // MARK: - Overlay presentation probe
    //
    // Shows the real capture overlay once and reports the facts the
    // fullscreen-Space contract depends on: did this app become active, did the
    // Space change, who is still frontmost. Its own gate rather than part of
    // the pane sweep, because it puts a screen-covering overlay up and the
    // release artifact gate must never do that. Written after a selector
    // summoned from a fullscreen app appeared on a desktop Space, with nothing
    // able to measure the presentation at all.

    /// Env gate, set only by the overlay probe script.
    static let overlayProbeKey = "UTILIX_SMOKE_OVERLAY"

    @MainActor
    static func runOverlayProbeIfRequested() {
        // The value is either "1" (run now) or a delay in seconds, so a test
        // can put another app into a fullscreen Space first and measure the
        // overlay over it rather than over a desktop.
        guard let raw = ProcessInfo.processInfo.environment[overlayProbeKey], raw != "0" else { return }
        let delay = max(0.5, Double(raw) ?? 1.0)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { runOverlayProbe() }
    }

    @MainActor
    private static func runOverlayProbe() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            AppLog.append("overlay-probe end no-screen")
            return
        }
        switch ProcessInfo.processInfo.environment[activationProbeKey] {
        case "accessory": NSApp.setActivationPolicy(.accessory)
        case "regular": NSApp.setActivationPolicy(.regular)
        default: break
        }
        let spaces = SpaceChangeCounter()
        spaces.start()
        AppLog.append(overlayProbeLine(stage: "before", spaces: spaces.count))
        // Step 1: the overlay panel with nothing in it. Measures the recipe
        // itself, with no selector view and no screen read to confound it.
        let bare = OverlayPresentation.makeOverlayPanel(contentRect: screen.frame, keyable: false)
        OverlayPresentation.present(bare)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            bare.orderOut(nil)
            bare.close()
            AppLog.append(overlayProbeLine(stage: "bare", spaces: spaces.count))
            // Step 2: the route the user actually takes, which the probe did
            // not cover until now. The palette activates this app
            // (`CommandPaletteController` calls NSApp.activate on both its show
            // paths), and "Capture Text" dismisses the palette, so the overlay
            // goes up while this app is ACTIVE and has no other window left.
            // Step 1 only measured an inactive app, which is why the reported
            // "selector opens on a desktop" case could not be reproduced here.
            CommandPaletteController.shared?.openPalette(at: .macVision)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                AppLog.append(overlayProbeLine(stage: "palette", spaces: spaces.count))
                CommandPaletteController.shared?.hidePalette()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    AppLog.append(overlayProbeLine(stage: "paletteHidden", spaces: spaces.count))
                    // Step 3: the real selector, through the real code path,
                    // from the state step 2 left behind.
                    let overlay = SimpleSelectionOverlay { rect in
                        // Proves the mouse reached the selection view over whatever
                        // Space the overlay landed on: a click or a sliver cancels
                        // (nil), a drag reports its rect.
                        AppLog.append("overlay-probe select " + (rect.map { String(format: "%.0fx%.0f", $0.width, $0.height) } ?? "cancelled"))
                    }
                    overlay.show(on: screen)
                    // Long enough for the test to click inside the selector: the
                    // click is the user's real interaction, and it must not
                    // activate this app or move the Space either.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                        AppLog.append(overlayProbeLine(stage: "selector", spaces: spaces.count))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        overlay.forceCleanup()
                        AppLog.append(overlayProbeLine(stage: "end", spaces: spaces.count))
                        probeScrollPill(spaces: spaces)
                    }
                    }
                }
            }
        }
    }

    /// The scrolling capture's pill, which is now the session's ONLY control.
    ///
    /// Worth a probe of its own because the bug it replaced was a session with
    /// no way out: the old handle had no Stop, its frame panels are click-through
    /// by design, and nothing timed out, so a user whose Accessibility grant was
    /// missing could neither scroll the page nor end the session. This proves the
    /// pill exists on the active Space, sits clear of the capture region, and that
    /// pressing Stop actually runs the stop path.
    @MainActor
    private static func probeScrollPill(spaces: SpaceChangeCounter) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            AppLog.append("overlay-probe scrollPill end no-screen")
            spaces.stop()
            return
        }
        // A region with room below it, so the pill's placement is the shipped
        // one and not the flipped case.
        let region = CGRect(x: 220, y: 240, width: 620, height: 360)
        let hud = ScrollHUDControl(region: region, screen: screen, textScale: 1)
        var stopped = false
        hud.onStop = { stopped = true }
        hud.show(ScrollCapturePlan.autoReadout(frames: 4, stripHeight: 1200), emphasize: false)
        let text = hud.debugShownText ?? "none"
        let onActiveSpace = hud.debugWindowIsOnActiveSpace ?? false
        let button = hud.debugStopButton
        button?.performClick(nil)
        AppLog.append("overlay-probe scrollPill stopButton=" + (button == nil ? "no" : "yes")
                      + " fired=" + (stopped ? "yes" : "no")
                      + " onActiveSpace=" + (onActiveSpace ? "yes" : "no")
                      + " text=\"" + text + "\"")
        hud.close()
        AppLog.append(overlayProbeLine(stage: "scrollPillEnd", spaces: spaces.count))
        spaces.stop()
    }

    /// One probe line. Bundle id only: no titles, no windows, no content.
    @MainActor
    private static func overlayProbeLine(stage: String, spaces: Int) -> String {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
        let active = NSApp.isActive ? "yes" : "no"
        return "overlay-probe " + stage + " frontmost=" + front + " appActive=" + active
            + " policy=" + activationPolicyWord()
            + " spaceChanges=" + String(spaces)
    }

    /// Activation policy this run is using. Apple's overlay guidance (forum
    /// thread 826308) requires an ACCESSORY app for windows to layer over
    /// another app's fullscreen Space; Utilix ships without LSUIElement, so a
    /// probe can force the policy to compare the two before the shipped plist
    /// is touched at all.
    @MainActor
    private static func activationPolicyWord() -> String {
        switch NSApp.activationPolicy() {
        case .accessory: return "accessory"
        case .regular: return "regular"
        case .prohibited: return "prohibited"
        @unknown default: return "unknown"
        }
    }

    /// Env hook for that comparison: "accessory" forces the policy this run.
    static let activationProbeKey = "UTILIX_SMOKE_ACTIVATION"

    // MARK: - Selector drag probe
    //
    // The selector's first-drag contract, measured instead of assumed.
    //
    // Reported as "the first drag does nothing, the second one works", in both
    // the screenshot selector and Mac Vision. Both use this one view, and the
    // overlay is deliberately shown WITHOUT activating the app (why: see
    // OverlayPresentation), so AppKit eats an initial mouse-down in a window
    // whose app is inactive unless the view says it accepts the first mouse.
    // A synthetic press-move-release posted over the overlay from another
    // process, with this app inactive, is therefore the exact test: the log
    // lines below say whether the FIRST drag selected anything.
    // scripts/drag_probe.sh drives it (isolated copy + .build/tools/drag).

    /// Env gate: the value is the delay in seconds before the overlay goes up.
    static let dragProbeKey = "UTILIX_SMOKE_DRAG"

    /// How long the selector stays up for the drags, so the script has time to
    /// send a first attempt and a second one on the same overlay.
    static let dragProbeWindowSeconds: Double = 14

    @MainActor
    static func runDragProbeIfRequested() {
        guard let raw = ProcessInfo.processInfo.environment[dragProbeKey], raw != "0" else { return }
        let delay = max(0.5, Double(raw) ?? 3)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { runDragProbe() }
    }

    @MainActor
    private static func runDragProbe() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            AppLog.append("drag-probe end no-screen")
            NSApp.terminate(nil)
            return
        }
        AppLog.append("drag-probe show appActive=" + (NSApp.isActive ? "yes" : "no")
                      + " frontmost=" + (NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"))
        let overlay = SimpleSelectionOverlay { rect in
            AppLog.append("drag-probe " + (rect.map {
                String(format: "select=%.0fx%.0f", $0.width, $0.height)
            } ?? "cancelled"))
        }
        overlay.show(on: screen)
        // Where the script should drag, in the top-left coordinates the event
        // tools speak, derived from the real screen so the probe works on any
        // display size without the script guessing.
        let primary = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height
            ?? screen.frame.height
        let band = NSRect(x: screen.frame.midX - 200, y: screen.frame.midY - 150,
                          width: 400, height: 300)
        AppLog.append(String(format: "drag-probe aim %.0f %.0f %.0f %.0f",
                             band.minX, primary - band.maxY, band.maxX, primary - band.minY))
        DispatchQueue.main.asyncAfter(deadline: .now() + dragProbeWindowSeconds) {
            overlay.forceCleanup()
            AppLog.append("drag-probe end")
            // The probe owns this run: leaving a screen-covering overlay up for a
            // measurement that already reported would be worse than quitting.
            NSApp.terminate(nil)
        }
    }

    // MARK: - Multi-Snap probe
    //
    // "I cannot take Multi-Snap, the screen freezes after one snap." Two very
    // different failures look identical on a screenshot: the second drag never
    // reaching the selector, and the loop's only control sitting behind the dim
    // overlay where it cannot be seen or clicked. So this drives the REAL session
    // and logs the loop's state on every change, plus the HUD's own button
    // coordinates in the top-left global space the event tools speak, so
    // scripts/multisnap_probe.sh can take shot one, click Add Area, take shot two
    // and click Done with real synthetic input.

    /// Env gate: the value is the delay in seconds before the loop starts.
    static let multiSnapProbeKey = "UTILIX_SMOKE_MULTISNAP"

    @MainActor
    static func runMultiSnapProbeIfRequested(utilities: Utilities) {
        guard let raw = ProcessInfo.processInfo.environment[multiSnapProbeKey], raw != "0" else { return }
        let delay = max(0.5, Double(raw) ?? 4)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            runMultiSnapProbe(utilities: utilities)
        }
    }

    @MainActor
    private static func runMultiSnapProbe(utilities: Utilities) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            AppLog.append("multisnap-probe end no-screen")
            NSApp.terminate(nil)
            return
        }
        let primary = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height
            ?? screen.frame.height
        // Two bands that do not overlap, both clear of the HUD at the bottom
        // center, so each shot is visibly its own area even in a composite.
        let first = NSRect(x: screen.frame.midX - 300, y: screen.frame.midY + 60,
                           width: 320, height: 200)
        let second = NSRect(x: screen.frame.midX + 60, y: screen.frame.midY - 300,
                            width: 320, height: 200)
        func logAim(_ name: String, _ rect: NSRect) {
            AppLog.append(String(format: "multisnap-probe aim-%@ %.0f %.0f %.0f %.0f", name,
                                 rect.minX, primary - rect.maxY,
                                 rect.maxX, primary - rect.minY))
        }

        AppLog.append("multisnap-probe start appActive=" + (NSApp.isActive ? "yes" : "no"))
        utilities.startMultiSnap()
        logAim("first", first)

        var ticks = 0
        var lastState = ""
        var secondAimed = false
        func poll() {
            ticks += 1
            let state = utilities.debugMultiSnapSnapshot
            if state != lastState {
                lastState = state
                AppLog.append("multisnap-probe state " + state)
            }
            // Once the first shot is in, the selector is down and the HUD is the
            // loop's home: that is where the script aims the second drag and
            // clicks Add Area / Done. Only reported in that exact state, so the
            // coordinates can never name a button that is not on screen.
            if !secondAimed, utilities.isMultiSnapActive,
               state.contains("shots=1"), state.contains("hudVisible=yes"),
               let buttons = utilities.debugMultiSnapHUDButtons {
                secondAimed = true
                logAim("second", second)
                AppLog.append(String(format: "multisnap-probe click-add %.0f %.0f",
                                     buttons.add.x, primary - buttons.add.y))
                AppLog.append(String(format: "multisnap-probe click-done %.0f %.0f",
                                     buttons.done.x, primary - buttons.done.y))
                // Is the button really at the point the script is about to click?
                // This is the panel's own hit testing, so it separates "the click
                // never arrived" from "the coordinate is wrong".
                AppLog.append("multisnap-probe hit-add "
                              + utilities.debugMultiSnapHUDHitTest(atScreen: buttons.add)
                              + " hit-done "
                              + utilities.debugMultiSnapHUDHitTest(atScreen: buttons.done))
                // And what the window server thinks is at that point, front to
                // back: if a click goes unanswered, this names the window that
                // took it.
                AppLog.append("multisnap-probe windows-at-add "
                              + windowStack(at: CGPoint(x: buttons.add.x,
                                                       y: primary - buttons.add.y)))
            }
            guard ticks < 60 else {
                AppLog.append("multisnap-probe state " + utilities.debugMultiSnapSnapshot)
                AppLog.append("multisnap-probe end")
                // The probe owns this run: leaving a HUD and a selector up for a
                // measurement that already reported would be worse than quitting.
                NSApp.terminate(nil)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { poll() }
        }
        poll()
    }

    /// Windows at a point in global top-left coordinates, front to back. The
    /// window list is already in that order, so the first hit is the window a
    /// click there would be delivered to.
    static func windowStack(at point: CGPoint, limit: Int = 3) -> String {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return "no-window-list" }
        var found: [String] = []
        for info in list {
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.contains(point) else { continue }
            let owner = info[kCGWindowOwnerName as String] as? String ?? "?"
            let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? -1
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            found.append("\(owner)#\(pid)@\(layer)")
            if found.count >= limit { break }
        }
        return found.isEmpty ? "none" : found.joined(separator: ",")
    }

    @MainActor
    static func runIfRequested() {
        guard isEnabled() else { return }
        let panes = UtilitySection.displayOrder
        AppLog.append("smoke start panes=\(panes.count)")
        sweep(panes, index: 0)
    }

    /// Opens one pane per step and waits for it to actually draw before moving
    /// on, so one line per pane with the time it took.
    @MainActor
    private static func sweep(_ panes: [UtilitySection], index: Int) {
        guard index < panes.count else {
            AppLog.append("\(completionMarker)\(panes.count)")
            return
        }
        let pane = panes[index]
        let started = Date()
        CommandPaletteController.shared?.openPalette(at: pane)
        poll(pane: pane, started: started, panes: panes, index: index)
    }

    /// Reports a pane as soon as its palette is visible, or as a miss once
    /// `paneWaitSeconds` is up.
    @MainActor
    private static func poll(pane: UtilitySection,
                             started: Date,
                             panes: [UtilitySection],
                             index: Int) {
        let elapsed = Date().timeIntervalSince(started)
        let shown = CommandPaletteController.shared?.isPaletteVisible == true
        guard shown || elapsed >= paneWaitSeconds else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                MainActor.assumeIsolated {
                    poll(pane: pane, started: started, panes: panes, index: index)
                }
            }
            return
        }
        // Appearing is not enough: a palette that opens and then hides itself in
        // the same tick (the resign-key trap) reads as "drawn" to a single
        // sample while the user sees a flash. Re-check after the settle delay, so
        // `stayed=no` is a real finding rather than a timing artifact.
        let appearedMillis = Int((elapsed * 1000).rounded())
        DispatchQueue.main.asyncAfter(deadline: .now() + paneSettleSeconds) {
            MainActor.assumeIsolated {
                let stillUp = CommandPaletteController.shared?.isPaletteVisible == true
                AppLog.append("\(paneMarker)\(pane.paletteUtilityID) visible=\(shown ? "yes" : "no")"
                              + " stayed=\(stillUp ? "yes" : "no")"
                              + " ms=\(appearedMillis)")
                sweep(panes, index: index + 1)
            }
        }
    }

    // MARK: - Auxiliary surface probe (annotate editor, Settings)
    //
    // Reported again: the annotate editor a capture opens, and Settings, move a
    // fullscreen app to a desktop Space. Both surfaces go up while this app is
    // the one being used, which is the state the overlay probe never
    // reproduced: it measured an INACTIVE app, where nothing can be revealed by
    // activating. This drives the real route instead (open the palette, which
    // activates this app, dismiss it, then open the surface) and reports every
    // fact the contract depends on: frontmost app, whether this app is active,
    // how many Space changes happened, whether the surface is on the active
    // Space and is key, and whether synthetic keystrokes reach this app while
    // it is up.
    //
    // scripts/space_probe.sh runs it against .build/tools/fsholder, which owns a
    // real fullscreen Space and paints magenta that nothing else draws, so "the
    // user stayed on their Space" is a screen pixel rather than an opinion.

    /// Env gate. Value: "<surface>:<delaySeconds>", e.g. "editor:3" or
    /// "settings:3". Only the two surfaces that are NOT capture overlays.
    ///
    /// The palette route (default) measures the case where this app is already
    /// active, because the palette activated it. `editor-cold` / `settings-cold`
    /// skip that: the app stays inactive with the other app frontmost, which is
    /// the state a capture from a global hotkey leaves behind and the state the
    /// owner reported the swipe from.
    static let surfaceProbeKey = "UTILIX_SMOKE_SURFACE"

    private static var probeSentence: AnnotateSession?
    private static var probeKeyMonitor: Any?
    private static var probeKeyCount = 0

    @MainActor
    static func runSurfaceProbeIfRequested() {
        guard let raw = ProcessInfo.processInfo.environment[surfaceProbeKey], raw != "0" else { return }
        let parts = raw.split(separator: ":")
        let surface = String(parts.first ?? "editor")
        let delay = max(0.5, parts.count > 1 ? (Double(parts[1]) ?? 3) : 3)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            runSurfaceProbe(surface: surface)
        }
    }

    @MainActor
    private static func runSurfaceProbe(surface: String) {
        // "editor-cold" is the same surface with no palette in front of it.
        let surfaceName = surface.replacingOccurrences(of: "-cold", with: "")
        let spaces = SpaceChangeCounter()
        spaces.start()
        func log(_ stage: String) {
            AppLog.append(surfaceProbeLine(stage: stage, surface: surface,
                                           spaces: spaces.count,
                                           facts: surfaceFacts(surface)))
        }
        func after(_ seconds: Double, _ body: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: body)
        }
        log("start")
        func openSurface() {
            startProbeKeyCount()
            switch surfaceName {
            case "settings":
                // General, not the retired Shortcuts tab (audit/14 §6): raw 3 now
                // routes there, but the probe should name the real pane.
                (NSApp.delegate as? AppDelegate)?.showPreferencesWithTab(PreferenceTab.general.rawValue)
            default:
                let session = AnnotateSession()
                probeSentence = session
                session.open(base: probeImage(), tool: .text)
            }
            after(1.2) { log("shown") }
            after(2.8) {
                AppLog.append("surface-probe " + surface + " keys=" + String(stopProbeKeyCount()))
            }
            after(3.6) {
                log("end")
                spaces.stop()
                NSApp.terminate(nil)
            }
        }
        if surface.hasSuffix("-cold") {
            // This app stays inactive and the other app keeps the screen: the
            // state a capture from a global hotkey leaves behind.
            log("cold")
            after(0.6) { openSurface() }
            return
        }
        // The route a capture really takes: the palette (which activates this
        // app), dismissed, then the surface. Leaves this app active with no
        // window on screen.
        CommandPaletteController.shared?.openPalette(at: .screenshot)
        after(1.0) {
            log("palette")
            CommandPaletteController.shared?.hidePalette(immediately: true)
            after(0.4) {
                log("paletteHidden")
                openSurface()
            }
        }
    }

    /// Facts about the surface under test, from the surface itself.
    @MainActor
    private static func surfaceFacts(_ surface: String) -> String {
        if surface.hasPrefix("settings") {
            return (NSApp.delegate as? AppDelegate)?.debugPreferencesFacts ?? "no-app"
        }
        return probeSentence?.debugPanelFacts ?? "no-editor"
    }

    @MainActor
    private static func startProbeKeyCount() {
        probeKeyCount = 0
        probeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            probeKeyCount += 1
            return event
        }
    }

    /// How many key-downs this app actually received while the surface was up.
    /// Zero means the user cannot type into it without this app taking the
    /// Space, which is the trade the fix has to decide.
    @MainActor
    private static func stopProbeKeyCount() -> Int {
        if let probeKeyMonitor { NSEvent.removeMonitor(probeKeyMonitor) }
        probeKeyMonitor = nil
        return probeKeyCount
    }

    /// One probe line. Bundle id only: no titles, no windows, no content.
    @MainActor
    private static func surfaceProbeLine(stage: String, surface: String,
                                         spaces: Int, facts: String) -> String {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
        return "surface-probe " + surface + " " + stage
            + " frontmost=" + front
            + " appActive=" + (NSApp.isActive ? "yes" : "no")
            + " spaceChanges=" + String(spaces)
            + " " + facts
    }

    /// A plain image for the editor probe: it never looks at the pixels, but
    /// the session wants a base image to show.
    @MainActor
    private static func probeImage() -> CGImage {
        let width = 320
        let height = 200
        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return NSImage(size: NSSize(width: 320, height: 200)).cgImage(forProposedRect: nil, context: nil, hints: nil)!
        }
        ctx.setFillColor(CGColor(red: 0.20, green: 0.24, blue: 0.32, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    // MARK: - Shortcuts tab probe (recorder layout)
    //
    // The owner reported the Settings shortcut recorder "not loading
    // properly". The unit test hosts the representable and measures its fitting
    // size (it was 0x0pt before the fix); this one measures the REAL window:
    // it opens Settings on the Shortcuts tab, walks the view tree for the
    // recorder views and reports their laid-out widths. A row that lays a
    // recorder out at zero width is the reported symptom, verbatim.

    /// Env gate. Value is the delay in seconds before Settings opens.
    static let shortcutsProbeKey = "UTILIX_SMOKE_SHORTCUTS"

    @MainActor
    static func runShortcutsProbeIfRequested() {
        guard let raw = ProcessInfo.processInfo.environment[shortcutsProbeKey], raw != "0" else { return }
        let delay = max(0.5, Double(raw) ?? 3)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            runShortcutsProbe()
        }
    }

    @MainActor
    private static func runShortcutsProbe() {
        let delegate = NSApp.delegate as? AppDelegate
        // Recorder rows now live on each utility's own page, so open the one
        // with the most of them (Screenshot draws six) instead of the deleted
        // Shortcuts tab, which would measure zero recorders and read as a
        // regression.
        delegate?.showPreferences(utility: .screenshot)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            guard let window = delegate?.debugPreferencesWindow,
                  let content = window.contentView else {
                AppLog.append("shortcuts-probe end no-window")
                NSApp.terminate(nil)
                return
            }
            let recorders = recorderViews(in: content)
            let widths = recorders.map { Int($0.frame.width.rounded()) }
            let zero = widths.filter { $0 < 1 }.count
            AppLog.append("shortcuts-probe end window=" + String(Int(window.frame.width))
                          + " recorders=" + String(recorders.count)
                          + " zeroWidth=" + String(zero)
                          + " minWidth=" + String(widths.min() ?? 0)
                          + " maxWidth=" + String(widths.max() ?? 0))
            NSApp.terminate(nil)
        }
    }

    /// Every recorder view inside a view tree. SwiftUI hosts the representable
    /// somewhere under the window's content view; the class is the marker.
    @MainActor
    private static func recorderViews(in view: NSView) -> [NSView] {
        var out: [NSView] = []
        if view is HotkeyRecorder.RecorderView { out.append(view) }
        for sub in view.subviews { out.append(contentsOf: recorderViews(in: sub)) }
        return out
    }
}

/// Counts Space changes for the overlay probe. The notification is posted on
/// the WORKSPACE notification center, not the default one.
final class SpaceChangeCounter {
    private(set) var count = 0
    private var token: NSObjectProtocol?

    func start() {
        token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.count += 1
        }
    }

    func stop() {
        if let token {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        token = nil
    }

    deinit {
        stop()
    }
}
