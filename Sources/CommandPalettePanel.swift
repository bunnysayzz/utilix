import Cocoa
import SwiftUI

// MARK: - CommandPalettePanel
// Custom NSPanel: borderless, floating, dark background with subtle blur.
// Designed to look like Raycast, dark, solid, with subtle transparency.

class CommandPalettePanel: NSPanel {
    
    var onDismiss: (() -> Void)?
    var hideIsToggle: Bool = false
    /// Esc asks the controller instead of hiding directly, so isVisible flips
    /// synchronously and hideIsToggle is set (the old direct path left both
    /// stale for the animation duration, inviting double-hides).
    var onEscapeRequest: (() -> Void)?
    /// True while a modal sheet/dialog (e.g. the attach-image file panel) is
    /// up: resigning key then is expected, not a dismiss signal.
    var isPresentingModal: Bool = false

    /// Show/hide generation: a hide whose animation completes after a newer
    /// show is stale and must not orderOut the fresh panel or fire onDismiss
    /// (rapid Cmd+Space double-taps used to hide the just-shown palette and
    /// corrupt the controller's isVisible).
    private var surfaceGeneration = 0
    
    private var hostingView: NSHostingView<CommandPaletteView>?
    
    // Dragging state
    private var isDragging = false
    private var dragOrigin: NSPoint = .zero
    
    // MARK: - Init
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: UXLayout.paletteWidth, height: UXLayout.paletteMinHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        configureWindow()
    }
    
    private func configureWindow() {
        // .popUpMenu sits above regular windows, Finder, floating panels and
        // the Dock, the palette is always on top when summoned (Spotlight-style).
        level = .popUpMenu
        // Deliberately NO .canJoinAllSpaces: the panel belongs to the Space
        // it was summoned on. Joining all Spaces drags it through the swipe
        // animation (visible flash on the incoming Space) and desyncs the
        // toggle; the controller dismisses on Space/display change instead,
        // so every summon is one fresh show where the user is.
        collectionBehavior = [.fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        isExcludedFromWindowsMenu = true
        
        // Set up dark background with corner radius. masksToBounds stays OFF
        // on the window content layer: combined with hasShadow it forces an
        // offscreen render on every frame of the show/hide/resize animators.
        // The inner container clips instead (see setContent).
        // The layer is transparent: the SwiftUI root paints a
        // VisualEffectBackground + canvas wash, so the palette blurs the
        // desktop instead of sitting as a painted rectangle.
        contentView?.wantsLayer = true
        contentView?.layer?.cornerRadius = UXLayout.paletteCornerRadius
        contentView?.layer?.masksToBounds = false
        contentView?.layer?.backgroundColor = NSColor.clear.cgColor
        contentView?.layer?.borderWidth = 1.0
        contentView?.layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor
    }
    
    // Key so search typing works, never main: the palette borrows the
    // keyboard without becoming the app's main window or activating the
    // app, so the field the user was typing in keeps first responder.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    
    // MARK: - Content
    /// Concrete `CommandPaletteView` (not `AnyView`-erased) so SwiftUI keeps
    /// structural identity across updates instead of diffing one opaque node.
    func setContent(_ view: CommandPaletteView) {
        hostingView?.removeFromSuperview()

        // Create a container that allows background dragging
        let container = DraggableContainerView(panel: self)
        container.frame = contentView?.bounds ?? .zero
        container.autoresizingMask = [.width, .height]
        // Clip here (not on the window content layer) so rounded corners
        // don't force offscreen rendering during frame animations.
        container.wantsLayer = true
        container.layer?.cornerRadius = UXLayout.paletteCornerRadius
        container.layer?.masksToBounds = true

        let hosting = NSHostingView(rootView: view)
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        hostingView = hosting
        container.addSubview(hosting)
        
        contentView?.addSubview(container)
    }
    
    // MARK: - Positioning
    func centerOnActiveScreen() {
        guard let screen = activeScreen() else { return }
        let sf = screen.visibleFrame
        let w = frame.size
        // Clamp into the visible frame: a 740pt width on a narrow secondary
        // used to strand the edges off-screen.
        var x = sf.midX - (w.width / 2)
        x = min(max(x, sf.minX + 4), max(sf.minX + 4, sf.maxX - w.width - 4))
        let y = sf.maxY - (sf.height * UXLayout.paletteVerticalRatio) - (w.height / 2)
        setFrameOrigin(NSPoint(x: x, y: y))
    }
    
    private func activeScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
    }
    
    /// Applies Settings → Command Palette on every show (not just init) so
    /// the Width / Animate controls take effect immediately.
    /// Defaults preserve the historic behavior when untouched (700pt,
    /// animated). The panel is always pinned to its summoning Space (see
    /// configureWindow), no all-Spaces mode.
    private func applyPalettePrefs() {
        var f = frame
        f.size.width = PalettePrefs.width
        setFrame(f, display: false)
    }

    private var animatesOpenClose: Bool {
        PalettePrefs.animateOpenClose
    }

    // MARK: - Show / Hide
    func showAnimated() {
        surfaceGeneration += 1
        applyPalettePrefs()
        centerOnActiveScreen()

        // Rise + fade with a STATIC frame. The old 97→100% size animation
        // forced layout + shadow recompute every frame on a borderless blur
        // panel and read as a weird micro-expand on toggle; origin/alpha
        // animate on the compositor and stay smooth.
        let finalFrame = frame
        let animated = animatesOpenClose && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animated {
            setFrame(NSRect(
                x: finalFrame.origin.x,
                y: finalFrame.origin.y - 6,
                width: finalFrame.width,
                height: finalFrame.height
            ), display: false)
            alphaValue = 0
        }

        // Non-activating show (the Maccy pattern): order front and take
        // key WITHOUT NSApp.activate. Activating here deactivated the
        // app the user was typing in and lost its focused field, which
        // is why picks beeped and pasted nowhere. The target app stays
        // frontmost the whole time; closing hands key straight back.
        orderFrontRegardless()
        makeKey()

        guard animated else {
            alphaValue = 1
            setFrame(finalFrame, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
            self.animator().alphaValue = 1
            self.animator().setFrame(finalFrame, display: true)
        }
    }
    
    func hideAnimated(completion: (() -> Void)? = nil) {
        surfaceGeneration += 1
        let generation = surfaceGeneration
        let animated = animatesOpenClose && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard animated else {
            orderOut(nil)
            alphaValue = 1
            completion?()
            onDismiss?()
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            self.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.surfaceGeneration == generation else { return }
            self.orderOut(nil)
            self.alphaValue = 1
            completion?()
            self.onDismiss?()
        })
    }
    
    // MARK: - Resize
    func expandForChat(animated: Bool = true) {
        let newH = UXLayout.paletteMaxHeight
        // Currently min == max (no resize on AI toggle), skip the animator
        // entirely instead of running a no-op frame animation.
        guard abs(newH - frame.height) > 0.5 else { return }
        let delta = newH - frame.height
        let newFrame = NSRect(x: frame.origin.x, y: frame.origin.y - delta,
                              width: frame.width, height: newH)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                self.animator().setFrame(newFrame, display: true)
            }
        } else {
            setFrame(newFrame, display: true)
        }
    }
    
    func contractToSearch(animated: Bool = true) {
        let newH = UXLayout.paletteMinHeight
        guard abs(frame.height - newH) > 0.5 else { return }
        let delta = frame.height - newH
        let newFrame = NSRect(x: frame.origin.x, y: frame.origin.y + delta,
                              width: frame.width, height: newH)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                self.animator().setFrame(newFrame, display: true)
            }
        } else {
            setFrame(newFrame, display: true)
        }
    }
    
    // MARK: - Keyboard
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // ESC
            if let onEscapeRequest {
                onEscapeRequest()
            } else {
                hideAnimated()
            }
            return
        }
        super.keyDown(with: event)
    }
    
    /// True while the controller's showcase grace covers this resign (set by
    /// showPaletteForUpdateShowcase). Checked through the controller so the
    /// deadline lives in exactly one place. Test seam: shutdownDeactivateHide.
    var showcaseGraceActive: (() -> Bool)?

    override func resignKey() {
        super.resignKey()
        guard isVisible && !hideIsToggle && !isPresentingModal else { return }
        // Showcase grace: a show racing background-relaunch activation
        // resigns in the same tick it opens. Never dismiss those.
        if showcaseGraceActive?() == true { return }
        // System dialogs (confirms, file pickers) presented from palette UI
        // take key as our own windows: resigning to them is expected, not a
        // dismiss signal, hiding here was the "Clear All closes the
        // palette" bug (and every other palette confirm had it too).
        // Defer one tick so activation settles, then hide only if focus
        // truly left the app (the popover's transient-dismiss twin). A
        // controller-level app-deactivate observer covers a racing switch.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // A menu, popover, dialog or Settings window of ours taking
            // key is not focus leaving: with a non-activating panel the
            // app is normally inactive, so appActive alone can no longer
            // tell those apart from a click into another app.
            let ownWindowIsKey = NSApp.keyWindow != nil
                && NSApp.keyWindow !== self
            guard PaletteDismiss.shouldHideOnResign(
                appActive: NSApp.isActive,
                ownWindowIsKey: ownWindowIsKey,
                hideIsToggle: self.hideIsToggle,
                isModal: self.isPresentingModal,
                stillVisible: self.isVisible) else { return }
            self.hideAnimated()
        }
    }
}

// MARK: - Palette Dismiss Rule (pure, unit-tested)
// The panel hides on key-resign only when focus truly left: the app is
// inactive (normal for a non-activating panel) AND no other Utilix
// window took key. In-app key moves (menus, popovers, system dialogs,
// Settings) keep the palette; surfaces that take over dismiss it
// explicitly at their call sites, never by resign timing.
enum PaletteDismiss {
    static func shouldHideOnResign(appActive: Bool, ownWindowIsKey: Bool,
                                   hideIsToggle: Bool,
                                   isModal: Bool, stillVisible: Bool) -> Bool {
        stillVisible && !hideIsToggle && !isModal
            && !appActive && !ownWindowIsKey
    }
}

// MARK: - DraggableContainerView
// Transparent NSView that enables Option+Click drag on the palette window.
// Also forwards unhandled mouseDown as window drag via performDrag.
class DraggableContainerView: NSView {
    weak var panel: NSPanel?
    
    init(panel: NSPanel) {
        self.panel = panel
        super.init(frame: .zero)
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }
    
    override func mouseDown(with event: NSEvent) {
        // Option+Click anywhere = drag the window
        if event.modifierFlags.contains(.option) {
            panel?.performDrag(with: event)
            return
        }
        super.mouseDown(with: event)
    }
    
    override var mouseDownCanMoveWindow: Bool { true }
}
