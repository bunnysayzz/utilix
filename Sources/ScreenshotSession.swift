import Foundation

// MARK: - Screenshot session decision
//
// One place that answers "may this capture start right now, and if not, why?"
// Every entry point funnels through the decision below: the palette pane, the
// menu-bar popover, the palette commands, the opt-in hotkey, and any agent/URL
// route. Before this, `startScreenshot`, `startScrollCapture`,
// `annotateLastScreenshot` and `repeatLastRegion` returned silently when they
// could not run, so the palette closed and nothing happened with no
// explanation; and because none of them checked a live scroll session, a
// second editor could open over one and the `isAnnotateSessionLive` flag then
// lied for the rest of the session.
//
// Pure and stateless: the live state stays in Utilities
// (`screenshotSessionKind` is derived from the existing flags), so there is
// exactly one model of what is running and no second copy to desync.

enum ScreenshotSessionKind: String, Equatable, CaseIterable {
    case idle
    case selecting
    case scrolling
    case annotating
}

/// What the user asked for. Deliberately the user's vocabulary, not the
/// implementation's: the pane, a command, and a hotkey all land on the same
/// cases.
enum ScreenshotRequest: Equatable, CaseIterable {
    case captureRegion
    case captureWindow
    case captureFullScreen
    case repeatRegion
    case startScroll
    case stopScroll
    /// Another region for the editor that is already open (Multi-Snap's Add
    /// Capture). The only capture request the editor state allows, because it
    /// comes from that editor rather than fighting it.
    case addCapture
    case beginEditor
    case annotateLast
    case copyLast
}

enum ScreenshotDecision: Equatable {
    case accepted
    case refused(String)

    /// The plain-language reason, or nil when the request may proceed.
    var reason: String? {
        if case .refused(let reason) = self { return reason }
        return nil
    }
}

enum ScreenshotSessionMachine {

    /// The request may proceed (nothing is in its way).
    static func decision(for request: ScreenshotRequest,
                         kind: ScreenshotSessionKind,
                         captureEnabled: Bool,
                         hasLastShot: Bool,
                         hasLastRegion: Bool) -> ScreenshotDecision {
        // Teardown requests are always honoured: a user who wants the overlay
        // or scroll session gone must never be argued with.
        if request == .stopScroll { return .accepted }

        // Copying the last shot touches nothing that can conflict, so it only
        // needs a shot to exist.
        if request == .copyLast {
            return hasLastShot ? .accepted : .refused(noShot)
        }

        if !captureEnabled {
            return .refused(utilityOff)
        }

        if request == .annotateLast && !hasLastShot {
            return .refused(noShot)
        }

        // Add Capture is asked FOR by the open editor, so the editor state is
        // not an obstacle (every other capture request is). Only a live scroll
        // session or an already-open selection can be in its way.
        if request == .addCapture {
            if kind == .scrolling { return .refused(scrollingRunning) }
            if kind == .selecting { return .refused(selectionOpen) }
            return .accepted
        }

        // The editor is the one session that cannot be joined from outside.
        if kind == .annotating {
            return .refused(request == .beginEditor ? editorAlreadyOpen : editorOpen)
        }

        if kind == .scrolling {
            return .refused(scrollingRunning)
        }

        switch request {
        case .captureRegion, .captureWindow, .captureFullScreen, .startScroll:
            if kind == .selecting { return .refused(selectionOpen) }
            return .accepted
        case .repeatRegion:
            if kind == .selecting { return .refused(selectionOpen) }
            return hasLastRegion ? .accepted : .refused(noRegion)
        case .beginEditor, .annotateLast, .addCapture:
            return .accepted
        case .stopScroll, .copyLast:
            return .accepted
        }
    }

    // MARK: - Reasons
    //
    // Plain language, each naming the next step. These strings are the UI: the
    // pane and popover render them verbatim and the command path posts them as
    // a notification, so a refusal is never a mystery.

    static let utilityOff =
        "Screenshot is off. Turn it on in Settings, Utilities."
    static let selectionOpen =
        "A selection is already open. Press Esc to cancel it first."
    static let scrollingRunning =
        "A scrolling capture is running. Press Stop to keep what was captured, or Esc to discard it."
    static let editorOpen =
        "The editor is open. Close it, then capture again."
    static let editorAlreadyOpen =
        "The editor is already open."
    static let noShot =
        "No shot yet, capture something first."
    static let noRegion =
        "No previous region yet. Select a region once, then Repeat works."

    /// Does a capture path open the editor?
    ///
    /// `composing` is for a caller whose capture is worth marking up whatever the
    /// preference says (a request that came from the user asking to compose, not
    /// from a plain capture). Multi-Snap no longer needs it: the loop now merges
    /// on the overlay and the finished image goes through the same
    /// "Open editor on capture" switch as every other capture. Ordinary captures
    /// (Repeat, window, full screen) follow that preference. Pure so the truth
    /// table is a test, not a claim.
    static func opensEditor(prefersEditor: Bool, composing: Bool) -> Bool {
        composing || prefersEditor
    }
}

// MARK: - Scroll session policy
//
// What each step means and every word the session says. Pure and unit-tested.
//
// There is no "when may the session end itself" rule any more, and that is the
// point: the previous flow asked the user to scroll an invisible fixed camera and
// watched a timer to guess when they had stopped (finishing early on anyone who
// paused, reading slow scrolls as no movement, and needing a Stop button to
// escape). Now the drag is the control, so the extent is what the user dragged
// and the end is when they let go. Nothing here can end a session.

extension ScreenshotSessionMachine {

    /// What one settled step means.
    enum ScrollFrameVerdict: Equatable {
        /// Seeds the strip.
        case firstFrame
        /// Aligned: the strip grows by this many pixels.
        case grew(pixels: Int)
        /// Identical to the previous frame: this step moved nothing.
        case unchanged
        /// Content moved but could not be aligned (step outran the overlap).
        case unaligned
        /// The height cap stopped the strip growing; what was captured is kept.
        case capped
    }

    /// What the session knows about the run so far.
    struct ScrollTickState: Equatable {
        var frameNumber: Int
        var stripHeight: Int
        var idleSteps: Int
        var maxHeight: Int
        /// Who is scrolling: the copy says who scrolls, because that is the one
        /// thing the user cannot guess from the readout alone.
        var mode: ScrollCaptureMode = .auto
    }

    /// The ONE status string the pane and the on-screen pill both render, so
    /// they can never disagree about what is happening.
    static func scrollStatus(_ verdict: ScrollFrameVerdict, state: ScrollTickState) -> String {
        let readout = state.mode == .auto
            ? ScrollCapturePlan.autoReadout(frames: state.frameNumber, stripHeight: state.stripHeight)
            : ScrollCapturePlan.manualReadout(frames: state.frameNumber, stripHeight: state.stripHeight)
        switch verdict {
        case .firstFrame, .grew:
            return readout
        case .unchanged:
            // Auto mode keeps going through an unmoved step (it may be the app
            // swallowing one, or the signal to hand over to the user), so it
            // must not announce the end of the page here.
            if state.mode == .manual, ScrollCapturePlan.reachedEnd(idleSteps: state.idleSteps) {
                return ScrollCapturePlan.manualEnd
            }
            return state.mode == .auto
                ? "No new content in that step — still capturing"
                : "Nothing new yet — scroll a little more"
        case .unaligned:
            return "That step was too far to line up — still capturing"
        case .capped:
            return ScrollCapturePlan.capped(state.maxHeight)
        }
    }

    /// Finish copy: what was kept, in the user's terms.
    static func scrollFinishedStatus(frames: Int, stripHeight: Int) -> String {
        frames <= 1
            ? "Nothing scrolled — captured the selection as it was."
            : "\(frames) frames · \(stripHeight) px"
    }

    /// Height-cap copy: the strip was kept, the limit is named (a bare "Height
    /// limit reached" left the user unable to tell the app from the page).
    static func scrollHeightLimitStatus(cap: Int) -> String {
        "Height limit \(cap)px reached — keeping what was captured."
    }

    // MARK: Scroll capture height cap

    /// Settings key + bounds for the height cap. A long capture is 4 bytes per
    /// pixel in memory (Shottr documents ~1GB for a 3072x80000 strip), so the
    /// limit is a real trade the user gets to set.
    static let scrollMaxHeightKey = "utilix.screenshot.scrollMaxHeight"
    static let scrollMaxHeightDefault = 16000
    static func scrollMaxHeight(defaults: UserDefaults = .standard) -> Int {
        let stored = defaults.integer(forKey: scrollMaxHeightKey)
        guard stored > 0 else { return scrollMaxHeightDefault }
        return min(max(stored, 2000), 60000)
    }

    /// Whether the app scrolls the page for the user (needs Accessibility) or
    /// the user scrolls it and the app only captures.
    ///
    /// OFF by default. Posting scroll events lands them in the window under the
    /// region, so the page moves whether or not that is where the reader wanted
    /// to stop: the owner reported the old always-on behaviour as a hijack. The
    /// user-driven mode also needs no permission, so the default path is the one
    /// that works on a fresh install.
    /// A NEW name on purpose: an older build owned
    /// `utilix.screenshot.scrollAutoScroll` (the mode switch the drag handle
    /// replaced), it sits in `PersistenceService.retiredKeys`, and that list is
    /// purged on every launch. Reusing the name would delete the user's choice
    /// every time they opened the app.
    static let scrollAutoScrollKey = "utilix.screenshot.scrollPageForMe"

    static func scrollAutoScroll(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: scrollAutoScrollKey)
    }
}
