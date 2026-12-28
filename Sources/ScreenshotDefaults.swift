import Foundation
import SwiftUI

// MARK: - Screenshot defaults (one source of truth)
//
// The per-flow defaults (what happens without the editor, where saves land,
// editor-on-capture, first tool, scroll mode) are shown in two places: the
// palette's Screenshot pane and Settings → Utilities. Each surface used to bind
// its own `Binding(get: { read }, set: { write })`, which reads UserDefaults at
// render time: whichever surface you were not looking at kept showing the old
// value until an unrelated redraw, so the two copies visibly disagreed after a
// change. This object is the one place that holds them, publishes a change once,
// and writes through to UserDefaults (which stays the storage: the reset
// contract, the allowlist, and the tests all read it).
//
// Reads delegate to the existing Utilities accessors, so a stored value that is
// missing, blank, or nonsense still resolves the same way everywhere (an unknown
// save action is still .copy, an unknown tool .arrow).

final class ScreenshotDefaults: ObservableObject {

    static let shared = ScreenshotDefaults()

    @Published var saveAction: Utilities.ScreenshotSaveAction {
        didSet { UserDefaults.standard.set(saveAction.rawValue, forKey: Utilities.screenshotSaveActionKey) }
    }
    /// The folder saved shots go into: the user's choice, or nil for the
    /// default (~/Pictures/Screenshots, with fallbacks; see
    /// ScreenshotDestination).
    @Published var saveFolder: URL? {
        didSet {
            ScreenshotDestination.setChosenFolder(saveFolder)
            refreshDestination()
        }
    }
    /// Ask for a folder on every capture (the old `ask` mode).
    @Published var askEachTime: Bool {
        didSet { ScreenshotDestination.setAskEachTime(askEachTime) }
    }
    /// Where a save would land right now, resolved once (the resolver may
    /// create the default folder, so it must never run per render).
    @Published private(set) var destinationFolder: URL?
    @Published var editorOnCapture: Bool {
        didSet { UserDefaults.standard.set(editorOnCapture, forKey: Utilities.screenshotEditorOnCaptureKey) }
    }
    @Published var defaultTool: AnnotTool {
        didSet { UserDefaults.standard.set(defaultTool.rawValue, forKey: Utilities.screenshotDefaultToolKey) }
    }
    /// Who scrolls a long capture: the user (the default, no permission needed)
    /// or the app itself (needs Accessibility). Owned here with the other
    /// per-flow defaults so the palette pane, the popover and Settings cannot
    /// disagree about it, and stored under the key
    /// `ScreenshotSessionMachine` reads at session start.
    @Published var scrollAutoScroll: Bool {
        didSet {
            UserDefaults.standard.set(scrollAutoScroll,
                                      forKey: ScreenshotSessionMachine.scrollAutoScrollKey)
        }
    }

    private init() {
        saveAction = Utilities.screenshotSaveAction()
        saveFolder = ScreenshotDestination.storedPath().map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        askEachTime = ScreenshotDestination.askEachTime()
        editorOnCapture = Utilities.screenshotEditorOnCapture()
        defaultTool = Utilities.screenshotDefaultTool()
        scrollAutoScroll = ScreenshotSessionMachine.scrollAutoScroll()
        destinationFolder = ScreenshotDestination.resolved().url
    }

    /// Re-resolves the folder the saves will land in (after a choice, after a
    /// reset, or when something outside this object touched the keys).
    func refreshDestination() {
        destinationFolder = ScreenshotDestination.resolved().url
    }

    /// What the row shows: the folder's own name, or "Not available" when no
    /// candidate folder could be used at all.
    var destinationName: String {
        destinationFolder.map { ScreenshotDestination.displayName(for: $0) } ?? "Not available"
    }

    /// Full path, home shortened (the subtitle/tooltip: two folders can share a
    /// name, and the user picked a specific one).
    var destinationPath: String {
        destinationFolder.map { ScreenshotDestination.displayPath(for: $0) } ?? "No folder available"
    }

    /// Re-reads UserDefaults. Called when something outside this object changed
    /// a value (the reset contract, a defaults-write from an older surface, a
    /// test), so the published copies follow instead of drifting.
    func reloadFromDefaults() {
        let stored: (Utilities.ScreenshotSaveAction, String?, Bool,
                     Bool, AnnotTool, Bool) = (
            Utilities.screenshotSaveAction(),
            ScreenshotDestination.storedPath(),
            ScreenshotDestination.askEachTime(),
            Utilities.screenshotEditorOnCapture(),
            Utilities.screenshotDefaultTool(),
            ScreenshotSessionMachine.scrollAutoScroll()
        )
        // Assign only what actually changed: each assignment publishes, and
        // republishing an unchanged value re-renders both surfaces for nothing.
        if stored.0 != saveAction { saveAction = stored.0 }
        let folder = stored.1.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if folder != saveFolder { saveFolder = folder }
        if stored.2 != askEachTime { askEachTime = stored.2 }
        if stored.3 != editorOnCapture { editorOnCapture = stored.3 }
        if stored.4 != defaultTool { defaultTool = stored.4 }
        if stored.5 != scrollAutoScroll { scrollAutoScroll = stored.5 }
        refreshDestination()
    }
}
