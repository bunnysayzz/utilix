import Cocoa

// MARK: - UtilixPanelPresenter
//
// One place that decides how a system panel (NSOpenPanel/NSSavePanel) is put
// on screen, instead of every call site improvising.
//
// Why: the palette is a borderless NSPanel at .popUpMenu, so app-modal panels
// (default level .modalPanel) rendered BEHIND it while still blocking its
// events. Exactly one call site worked around that (AIChatView.attachFile hid
// the palette, slept 0.15s, activated the app and stamped .popUpMenu onto the
// system panel); every other save panel from a palette pane opened behind the
// palette, and the chat export even opened behind a palette it had also made
// unresponsive (app-modal session).
//
// The native answer is the one WebChat uploads/downloads already use: attach
// the panel as a SHEET to the window the user is looking at
// (`beginSheetModal(for:)`, AppKit's own guidance). Sheets are child windows,
// so they come to the front with their parent and need no level surgery. This
// presenter never touches a system panel's level.
//
// It also owns folder continuity: `NSSavePanel` remembers its own last folder
// per panel "kind", which is why a save in folder A could be followed by a
// panel opening in folder B. One shared remembered folder fixes that across
// every pane.

enum UtilixPanelPresenter {

    /// UserDefaults key for the shared last-used save folder. Pinned by test.
    static let lastDirectoryKey = "utilix.lastSaveDirectory"

    /// The Utilix window a system panel should attach to. The palette comes
    /// first: it is the surface the user is looking at when panes trigger a
    /// save, and it already hosts WebChat's upload/download sheets. Then the
    /// key window, then the main window. Nil means no window can host a sheet
    /// (launch-time alerts, headless test host): fall back to app-modal, which
    /// is what a single-window app would do anyway.
    static func hostWindow() -> NSWindow? {
        if let palette = CommandPaletteController.shared?.paletteWindow, palette.isVisible {
            return palette
        }
        if let key = NSApp.keyWindow, key.isVisible { return key }
        if let main = NSApp.mainWindow, main.isVisible { return main }
        return nil
    }

    /// Pure rule (unit-tested): only the palette needs the modal bracket. Its
    /// resign-key path would otherwise treat the sheet stealing key as a
    /// dismissal signal; every other owner is a normal window whose resign is
    /// already inert.
    static func needsModalBracket(hostIsPalette: Bool) -> Bool { hostIsPalette }

    /// Presents a save/open panel as a sheet on the right owner, applying the
    /// remembered folder when the caller did not name one. `completion` gets
    /// the standard modal response and `panel.url`/`panel.urls` stay the
    /// source of the chosen items, so call sites read the same as before.
    static func present(_ panel: NSSavePanel,
                        completion: @escaping (NSApplication.ModalResponse) -> Void) {
        applyDefaults(panel)
        guard let owner = hostWindow() else {
            panel.begin(completionHandler: completion)
            return
        }
        let brackets = needsModalBracket(hostIsPalette: owner is CommandPalettePanel)
        if brackets { CommandPaletteController.shared?.beginModal() }
        panel.beginSheetModal(for: owner) { response in
            if brackets { CommandPaletteController.shared?.endModal() }
            if response == .OK { rememberDirectory(directoryToRemember(for: panel)) }
            completion(response)
        }
    }

    /// Pure rule (unit-tested): a panel is a folder picker only when it can
    /// choose folders and nothing else. Kept as plain booleans so the rule
    /// itself is testable without instantiating a panel (creating one in the
    /// headless test host would wake the AppKit app object the tests rely on
    /// staying asleep).
    static func isFolderPicker(canChooseDirectories: Bool, canChooseFiles: Bool) -> Bool {
        canChooseDirectories && !canChooseFiles
    }

    static func isFolderPicker(_ panel: NSSavePanel) -> Bool {
        guard let open = panel as? NSOpenPanel else { return false }
        return isFolderPicker(canChooseDirectories: open.canChooseDirectories,
                              canChooseFiles: open.canChooseFiles)
    }

    /// Pure rule (unit-tested): what a finished panel should leave behind as
    /// "where I was". A save panel names a file, so the folder is its parent; a
    /// folder picker names the folder itself, and remembering the parent would
    /// make the next panel open one level too high.
    static func directoryToRemember(chosen: URL?, isFolderPicker: Bool) -> URL? {
        guard let chosen else { return nil }
        return isFolderPicker ? chosen : chosen.deletingLastPathComponent()
    }

    /// The rule above, applied to a panel that just finished.
    static func directoryToRemember(for panel: NSSavePanel) -> URL? {
        directoryToRemember(chosen: panel.url, isFolderPicker: isFolderPicker(panel))
    }

    /// Shared defaults for a panel the caller presents itself (synchronous
    /// `runModal` paths that cannot hand us a completion): caller-set directory
    /// intent wins, otherwise the remembered folder, plus folder creation.
    static func applyDefaults(_ panel: NSSavePanel) {
        if panel.directoryURL == nil {
            panel.directoryURL = rememberedDirectory()
        }
        // A panel that cannot create a folder makes "save into a new folder" a
        // dead end, so every path gets it.
        panel.canCreateDirectories = true
    }

    /// Pure rule (unit-tested): the band a system panel needs to front over its
    /// host. Ordinary hosts leave it at `.modalPanel`; a host that carries the
    /// raised fullscreen band needs the panel raised with it, or the panel opens
    /// behind the very window that asked for it.
    static func modalBand(hostLevel: NSWindow.Level) -> NSWindow.Level {
        hostLevel.rawValue > NSWindow.Level.modalPanel.rawValue ? hostLevel : .modalPanel
    }

    /// Applies `modalBand` for the runModal paths (a sheet needs none of this:
    /// sheets are children of their parent and order with it).
    static func matchHostBand(_ panel: NSSavePanel, host: NSWindow? = hostWindow()) {
        guard let host else { return }
        panel.level = modalBand(hostLevel: host.level)
    }

    // MARK: - Folder continuity

    /// Last folder the user saved into, nil when unset or gone (a deleted
    /// folder must never be handed back to a panel).
    static func rememberedDirectory(defaults: UserDefaults = .standard) -> URL? {
        guard let path = defaults.string(forKey: lastDirectoryKey), !path.isEmpty else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// Remembers a folder only while it still exists, so a save that raced a
    /// deleted folder cannot poison the next panel.
    static func rememberDirectory(_ url: URL?, defaults: UserDefaults = .standard) {
        guard let url else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return }
        defaults.set(url.path, forKey: lastDirectoryKey)
    }
}

// MARK: - AtomicFileCopy
//
// Save paths used to do `if exists { removeItem }` then `copyItem`. A copy
// that fails after the removal (disk full, permission, unplugged volume,
// read-only parent) destroys the file the user was overwriting, and the
// NSSavePanel already collected their "replace it" consent. Copy to a sibling
// temp name and swap only on success instead.

enum AtomicFileCopy {
    /// Replaces (or creates) `destination` with the bytes at `source`.
    /// Throws without touching `destination` when the copy itself fails.
    static func replace(destination: URL, withContentsOf source: URL) throws {
        let temporary = destination
            .deletingLastPathComponent()
            .appendingPathComponent(".utilix-\(UUID().uuidString).tmp")
        try FileManager.default.copyItem(at: source, to: temporary)
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: destination)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
}

// MARK: - FullscreenContext
//
// Which presentation band a surface needs depends on what the user is looking
// at, because macOS gives a fullscreen app its own Space and composites that
// window above the normal band. An auxiliary surface can only join that Space
// if it sits above the band too. That is the whole difference between the
// surfaces that behave and the one that did not: the palette, the annotate
// editor, the pinned shots and the capture overlays all live at .popUpMenu or
// higher and appear over fullscreen apps, while Settings (a .normal-level
// window) could not be placed there at all, so every summon from a fullscreen
// Space forced Mission Control to reveal a desktop Space instead.
//
// There is no public "am I inside someone else's fullscreen Space" query, so
// this reads the window list: another process owning a layer-0 window that
// covers the display the pointer is on. A zoomed (green-button) window on a
// normal desktop does NOT match, because the menu bar keeps it shorter than
// the display frame; the deliberate trade is that with "Automatically hide and
// show the menu bar" on, a zoomed window can read as fullscreen, which only
// costs Settings the raised band it would have had in fullscreen anyway. The
// level is re-evaluated on every Space change, so the state never sticks.

// MARK: - OverlayPresentation
//
// The one rule every Utilix capture overlay follows, in one place so it cannot
// drift again: appear over whatever the user is looking at, another app's
// fullscreen Space included, without moving them off it.
//
// The recipe is Apple's own, given for this exact problem by a DTS engineer in
// the AppKit forums (developer.apple.com/forums/thread/826308, May 2026,
// tested against fullscreen Safari, QuickTime and YouTube on macOS 26):
//
// 1. `NSPanel` with `.nonactivatingPanel`. "An NSWindow activates its app when
//    ordered front, which can cause a full-screen app to exit its Space. An
//    NSPanel with the .nonactivatingPanel style mask doesn't."
// 2. Never `NSApp.activate` for an overlay. Activating this app (accessory
//    policy, no window on the user's Space) is what makes macOS swipe to a
//    desktop Space. A plain window ordered front while inactive is parked on
//    the app's own Space, and then the overlay is on the desktop the system
//    just swiped to.
// 3. `.screenSaver` level or above: `.floating` and `.statusBar` both sit
//    below full-screen content.
// 4. `[.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary,
//    .stationary]`: the panel has to be present on the Space in use, which is
//    what makes the fullscreen case work at all.
//
// Two earlier attempts are recorded here so nobody repeats them. Activating
// first and ordering second still swipes: the swipe IS the activation. And
// `.canJoinAllSpaces` was blamed for parking overlays on the desktop — the
// parking was the activation, not the collection behavior, so the correct
// behavior is now required here rather than forbidden.

enum OverlayPresentation {

    /// Collection behavior for an overlay that must appear exactly where the
    /// user summoned it, fullscreen included. Pinned by test.
    static var spaceBehavior: NSWindow.CollectionBehavior {
        [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary]
    }

    /// Style mask every overlay panel is built with. Pinned by test: a titled
    /// window, or anything that is not a non-activating panel, cannot be shown
    /// over another app's fullscreen Space without activating this app.
    static let panelStyleMask: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]

    /// Builds a capture overlay panel: full-display sized, over every Space,
    /// keyable on request, and shown without activating this app. One factory
    /// so a new overlay cannot get the recipe half right.
    static func makeOverlayPanel(contentRect: NSRect,
                                 level: NSWindow.Level = overlayLevel,
                                 keyable: Bool = true) -> OverlayPanel {
        let panel = OverlayPanel(contentRect: contentRect,
                                 styleMask: panelStyleMask,
                                 backing: .buffered,
                                 defer: false)
        panel.acceptsKeyStatus = keyable
        // ORDER MATTERS, and this bit was wired backwards for a while:
        // `isFloatingPanel = true` is implemented as `setLevel(.floating)`, so
        // setting it AFTER the level silently threw the level away and every
        // overlay in the app came out at .floating (3) instead of
        // .screenSaver + 100. Measured in the Multi-Snap probe (the panel reported
        // level=3 after being built at 1101), and it is exactly why the loop's
        // control could sit behind the dim overlay and under the Dock: both are
        // above level 3. Flag first, level last.
        panel.isFloatingPanel = true
        panel.level = level
        // Required, not cosmetic: an NSPanel hides itself when the app
        // deactivates by default, and this app is deliberately inactive the
        // whole time the overlay is up.
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = false
        panel.isMovable = false
        panel.collectionBehavior = spaceBehavior
        return panel
    }

    /// Style mask for an auxiliary EDITING window (the annotate editor today,
    /// Settings' panel is its sibling). Real window chrome the user can move,
    /// resize and close, but NON-ACTIVATING: ordering an activating window
    /// front while another app owns the display is what swipes the user to a
    /// desktop Space, and a capture's editor opens exactly then (the palette,
    /// which has the same problem, is a non-activating panel for the same
    /// reason). Pinned by test: no editor may drop `.nonactivatingPanel`.
    static let editorStyleMask: NSWindow.StyleMask =
        [.titled, .closable, .resizable, .miniaturizable, .nonactivatingPanel]

    /// Collection behavior for an auxiliary editing window. NOT
    /// `.moveToActiveSpace` (that is the ScreenRuler-era behavior that let
    /// activation drag the window, and the user, to another Space) and NOT
    /// `.canJoinAllSpaces` (an always-on-every-Space editor flashes through
    /// swipes for no benefit). `.fullScreenAuxiliary` is the piece that lets
    /// the window be composited over another app's fullscreen Space at all.
    static let editorSpaceBehavior: NSWindow.CollectionBehavior = [.fullScreenAuxiliary]

    /// Collection behavior for Settings, per summon. Settings is a singleton
    /// that is only ever ordered out, so it keeps the Space association of
    /// wherever it last lived, and every show decides whether the WINDOW comes
    /// to the user or the user is taken to the window.
    ///
    /// On a desktop the show activates (a menu-bar app's window is otherwise
    /// shelved behind the frontmost app), and Apple's wording for the flag is
    /// exact: with `.moveToActiveSpace` the window "is moved to the active
    /// space instead of switching spaces". Without it, macOS reveals the
    /// singleton on its old Space and slides the user there — the reported
    /// "opening Settings on another desktop takes me back to the first one".
    ///
    /// Over a foreign fullscreen Space the presentation is non-activating
    /// (presentsWithoutActivating), and there the flag must NOT be present:
    /// activation plus `.moveToActiveSpace` is what dragged the window, and
    /// the user, across Spaces in the first place.
    static func settingsSpaceBehavior(raisedBand: Bool) -> NSWindow.CollectionBehavior {
        raisedBand ? editorSpaceBehavior : [.moveToActiveSpace, .fullScreenAuxiliary]
    }

    /// Builds an auxiliary editing panel: titled, closable, resizable, floating
    /// at a band fullscreen content cannot cover, and non-activating.
    static func makeEditorPanel(contentRect: NSRect,
                                title: String,
                                level: NSWindow.Level = .popUpMenu) -> OverlayPanel {
        let panel = OverlayPanel(contentRect: contentRect,
                                 styleMask: editorStyleMask,
                                 backing: .buffered,
                                 defer: false)
        panel.title = title
        // Flag first, level LAST: `isFloatingPanel` is implemented as
        // setLevel(.floating) and would otherwise throw the band away (see
        // makeOverlayPanel for the measurement).
        panel.isFloatingPanel = true
        panel.level = level
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = editorSpaceBehavior
        return panel
    }

    /// Pure rule (unit-tested): how an auxiliary surface should be presented.
    ///
    /// Over another app's fullscreen Space it must NOT activate this app, or
    /// the activation is what leaves the Space (the measured, reported bug).
    /// On an ordinary desktop it must activate: a `.normal`-level window of an
    /// inactive app fronts behind the active app's windows, and Settings is a
    /// window the user has to see and use (the palette escapes that only
    /// because it lives at `.popUpMenu`).
    static func presentsWithoutActivating(raisedBand: Bool) -> Bool { raisedBand }

    /// Brings an auxiliary panel (annotate editor, Settings) front and makes it
    /// KEY without activating this app. A `.nonactivatingPanel` takes key
    /// status while the app stays inactive, which is the whole reason these
    /// surfaces can be typed in over another app's fullscreen Space without
    /// taking the user off it (measured by scripts/space_probe.sh: `keys=` in
    /// the log is real synthetic typing).
    ///
    /// Replaces the activate-first rituals that stood here before (the
    /// annotate editor activated by construction; Settings ordered out,
    /// activated, flipped its activation policy and ordered back in).
    /// Activation is the thing Apple's guidance names as the Space mover, and
    /// a non-activating panel does not need any of it.
    static func presentAuxiliaryPanel(_ panel: NSWindow) {
        panel.makeKeyAndOrderFront(nil)
        AppLog.append("auxiliary show keyable=" + (panel.canBecomeKey ? "yes" : "no")
                      + " level=" + String(Int(panel.level.rawValue))
                      + " appActive=" + (NSApp.isActive ? "yes" : "no")
                      + " onActiveSpace=" + (panel.isOnActiveSpace ? "yes" : "no")
                      + " key=" + (panel.isKeyWindow ? "yes" : "no"))
    }

    /// Shows an overlay panel without activating this app.
    ///
    /// `orderFrontRegardless`, never `makeKeyAndOrderFront`. Measured on macOS
    /// 26 with another app in a fullscreen Space: orderFrontRegardless leaves
    /// this app inactive and the Space untouched, while makeKeyAndOrderFront
    /// still activates it (NSApp.isActive goes true), which is the condition
    /// Apple warns takes the user off the fullscreen Space. Key status is not
    /// needed to show the overlay: a click on the panel keys it for a
    /// non-activating panel, which is how Esc and Enter reach the selection
    /// view (Esc is also covered by a global monitor).
    static func present(_ panel: NSWindow) {
        panel.orderFrontRegardless()
        // One release-visible line per overlay show. Whether this app stayed
        // inactive is the whole contract (an activating overlay takes the user
        // off a fullscreen Space), and nothing else records it: the overlay is
        // gone by the time anyone asks why the Space moved. The level is in the
        // line because it is invisible until a click lands somewhere else: a
        // panel at .floating sits under the Dock and under any fullscreen content.
        AppLog.append("overlay show keyable=" + (panel.canBecomeKey ? "yes" : "no")
                      + " level=" + String(Int(panel.level.rawValue))
                      + " appActive=" + (NSApp.isActive ? "yes" : "no")
                      + " onActiveSpace=" + (panel.isOnActiveSpace ? "yes" : "no"))
    }

    /// The band a full-display capture or measure overlay carries, above the
    /// menu bar so nothing of the app underneath shows through. One constant
    /// because two overlays had it hardcoded and a third (the ruler's loupe)
    /// drifted a level off (audit R4).
    static let overlayLevel: NSWindow.Level = .screenSaver + 100
    /// One band above `overlayLevel`, for a panel that must float over the
    /// overlay that spawned it (the ruler's loupe).
    static let overlayFloatLevel: NSWindow.Level = .screenSaver + 101

}

// MARK: - First mouse
//
// Everything the user drags or clicks on an overlay must take the INITIAL
// mouse-down as well as later ones.
//
// The recipe above shows overlays without activating the app, so the panel is
// not key when it appears, and AppKit uses a mouse-down in a window whose app is
// inactive to make that window key instead of handing it to the view (unless the
// view says it accepts the first mouse). The selector therefore ate the first
// drag after being summoned and selected on the next one — reported as "the first
// drag does nothing, the second one works", in both the screenshot selector and
// Mac Vision, which share one view. The same trap applies to the session pill's
// Stop/Done button and to the ruler's measure surface, so the answer lives here
// once and every interactive overlay surface inherits it.
//
// Inherit from these instead of NSView/NSButton for anything clickable that sits
// on a panel presented by `OverlayPresentation.present`.

/// An overlay view that takes the initial click while this app stays inactive.
class FirstMouseView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// An overlay button that takes the initial click (the pills' Stop and Done).
final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Borderless non-activating panel: it can take key status (Esc, Enter, drag)
/// while this app stays inactive, which is what keeps macOS from leaving
/// another app's fullscreen Space (Apple DTS, forum thread 826308).
final class OverlayPanel: NSPanel {

    /// Whether this panel may take key status. The dim panels on the displays
    /// that are not being selected on refuse it by design: only the display
    /// being selected on takes Esc/Enter.
    var acceptsKeyStatus = true

    override var canBecomeKey: Bool { acceptsKeyStatus }
    override var canBecomeMain: Bool { false }
}

enum FullscreenContext {

    /// Pure rule (unit-tested) over a `CGWindowListCopyWindowInfo`-shaped list:
    /// another process owns a layer-0 window that covers `displayBounds`.
    static func coversDisplay(windows: [[String: Any]],
                              ownPID: pid_t,
                              displayBounds: CGRect) -> Bool {
        for info in windows {
            guard let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer == 0,
                  let owner = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  owner != ownPID,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
            else { continue }
            // A point of slop absorbs scaled-mode rounding.
            if bounds.width >= displayBounds.width - 1,
               bounds.height >= displayBounds.height - 1 {
                return true
            }
        }
        return false
    }

    /// Pure rule (unit-tested): the band a surface needs for its context. The
    /// default `.normal` minimum is what keeps Settings from floating over other
    /// apps' windows on an ordinary desktop; a surface that is supposed to float
    /// (the scroll-capture HUD) passes its own minimum instead, and rises to the
    /// fullscreen band only while another app owns the Space.
    static func level(forForeignFullscreen: Bool,
                      minimum: NSWindow.Level = .normal) -> NSWindow.Level {
        forForeignFullscreen ? .popUpMenu : minimum
    }

    /// Live probe for the display under the pointer (where Utilix surfaces are
    /// summoned). False when the window list is unavailable: the safe default
    /// is the ordinary desktop band, never a raised one.
    static func isForeignFullscreenUnderPointer() -> Bool {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
                ?? NSScreen.main else { return false }
        guard let infos = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return false }
        return coversDisplay(windows: infos, ownPID: getpid(), displayBounds: screen.frame)
    }

    /// Level a key-able auxiliary surface should carry right now.
    static func currentLevel(minimum: NSWindow.Level = .normal) -> NSWindow.Level {
        level(forForeignFullscreen: isForeignFullscreenUnderPointer(), minimum: minimum)
    }
}
