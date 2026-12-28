import AppKit
import CoreGraphics
import Foundation
import SwiftUI

// MARK: - Multi-Snap
//
// Several areas, one image: drag an area, get the screen back, drag the next one
// from a small floating HUD, finish, and the editor opens ONCE with everything
// already merged. Enter (or Done) keeps, Esc discards.
//
// What this replaces, and why it was the complaint: the loop lived inside the
// annotation editor. A first region capture opened a full editor window, and each
// extra shot meant finding "Add Capture", which hid the editor, re-armed the
// selector, and then dropped the shot on the canvas as a draggable LAYER. So
// combining three areas was a canvas-editing exercise with a button hunt in the
// middle of it, and the shots were objects to position rather than one picture.
//
// The version after that moved the loop onto the overlay and held the selector
// up for the whole session. That is the one being replaced now, for two reasons,
// both reported as "I cannot take Multi-Snap, the screen freezes after one snap":
//
//   1. The screen stayed dimmed and captured for the entire loop. Between shots
//      the user could not touch their own desktop at all.
//   2. The loop's only visible control was behind that dim. The selector panels
//      are built at OverlayPresentation.overlayLevel (.screenSaver + 100) and the
//      pill was built at FullscreenContext.currentLevel(minimum: .floating), so
//      the count and the Done button were UNDERNEATH the overlay: invisible, and
//      unclickable because the overlay above them swallowed the click. The only
//      exits left were keys, on a screen that looked frozen.
//
// So the loop's home is now a HUD that floats above everything, and the selector
// only exists while an area is being dragged.

enum MultiSnapPlan {

    /// Hard bound on a session: every shot is held in memory as a full-size
    /// bitmap until the composite is built, so an unbounded loop is an
    /// unbounded allocation. Generous for real use (a page in pieces, a few
    /// dialogs side by side) and honest when it stops.
    static let maxShots = 12

    /// Shots smaller than this in either direction are clicks, not captures:
    /// the capture pipeline refuses them anyway, and the overlay should not
    /// count them as a shot.
    static let minShotSide: CGFloat = 10

    static func canAddShot(existing: Int) -> Bool { existing < maxShots }

    static func accepts(side: CGFloat) -> Bool { side >= minShotSide }

    // MARK: Copy

    /// The selector's instruction line for the area about to be dragged. It
    /// carries the whole contract while the selector is up, because the selector
    /// is the only thing on screen during a drag.
    static func hint(shots: Int) -> String {
        switch shots {
        case 0:
            return "Drag the first area — add as many shots as you need"
        case 1:
            return "1 shot · drag the next area · ⏎ to finish · ⎋ to discard"
        default:
            return "\(shots) shots · drag the next area · ⏎ to finish · ⎋ to discard"
        }
    }

    /// The HUD's line between shots. Short: the two buttons carry the actions,
    /// this only says how much is in.
    static func hudLine(shots: Int) -> String {
        switch shots {
        case 0: return "No shots yet"
        case 1: return "1 shot"
        default: return "\(shots) shots"
        }
    }

    static let addButtonTitle = "Add Area"
    static let addButtonHint = "Capture another area and add it to the combined image."
    static let doneButtonTitle = "Done"
    static let doneButtonHint = "Finish and open the editor with every shot combined."
    /// The thumbnail's accessibility label, which reports the count too so a
    /// reader gets the same answer the picture gives.
    static func thumbnailLabel(shots: Int) -> String {
        shots <= 0 ? "No shot captured yet" : "Last of \(shots) shots"
    }

    static let finishing = "Combining shots…"
    static let nothingCaptured = "Nothing captured — no area was selected."
    static let limitReached = "That's \(maxShots) shots — finishing."

    static func finished(shots: Int, height: Int) -> String {
        shots <= 1
            ? "1 shot · \(height) px tall."
            : "\(shots) shots combined · \(height) px tall."
    }

    // MARK: The HUD's own geometry

    /// Wide enough for a thumbnail, the count and two buttons.
    static let hudSize = NSSize(width: 366, height: 48)

    /// Longest side of the preview in the HUD. Small on purpose: it is a "did
    /// that capture something" check, not an editor.
    static let thumbnailHeight: CGFloat = 30

    /// Bottom center of `screenFrame`, clamped inside it. Pure, so the flip and
    /// the clamp are pinned rather than eyeballed: this panel sits over the
    /// user's work between shots, and half of it off the display would put a
    /// button out of reach.
    static func hudOrigin(hudSize: CGSize = MultiSnapPlan.hudSize,
                          screenFrame: CGRect,
                          gap: CGFloat = 40,
                          margin: CGFloat = 6) -> CGPoint {
        let maxX = max(screenFrame.minX + margin,
                       screenFrame.maxX - hudSize.width - margin)
        let x = min(max(screenFrame.midX - hudSize.width / 2, screenFrame.minX + margin), maxX)
        let maxY = max(screenFrame.minY + margin,
                       screenFrame.maxY - hudSize.height - margin)
        let y = min(max(screenFrame.minY + gap, screenFrame.minY + margin), maxY)
        return CGPoint(x: x, y: y)
    }

    /// A small copy of a shot for the HUD, drawn off-main before it gets here.
    /// Answers the one question the user has between shots: did that capture
    /// anything? Nil when the copy cannot be allocated, which just leaves the
    /// empty slot.
    static func thumbnail(_ image: CGImage, maxHeight: CGFloat = MultiSnapPlan.thumbnailHeight) -> NSImage? {
        guard image.height > 0, maxHeight > 0 else { return nil }
        let scale = min(1, maxHeight / CGFloat(image.height))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let small = context.makeImage() else { return nil }
        return NSImage(cgImage: small, size: NSSize(width: width, height: height))
    }
}

// MARK: - Compositing

/// Bakes shots into one image. The editor's version placed each shot as a
/// draggable layer on a growing canvas; this draws them into the pixels, because
/// the promise here is one picture rather than a scene to arrange.
enum MultiSnapComposer {

    /// `shot` drawn onto `base` per the placement engine's plan for the given
    /// axis. Shots are stacked edge to edge (no gap): they are meant to read as
    /// one image, and a gap would draw a seam the user did not ask for.
    ///
    /// Returns nil only when the merged image cannot be allocated, which the
    /// caller reports rather than silently dropping the shot.
    static func merge(base: CGImage, shot: CGImage, axis: MultiSnapPlacement.Axis) -> CGImage? {
        let canvas = CGSize(width: base.width, height: base.height)
        let shotSize = CGSize(width: shot.width, height: shot.height)
        let plan = MultiSnapPlacement.place(canvas: canvas, shot: shotSize, axis: axis, gap: 0)
        let width = Int(plan.canvas.width.rounded())
        let height = Int(plan.canvas.height.rounded())
        guard width > 0, height > 0 else { return nil }
        guard let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.interpolationQuality = .none
        // The placement engine works in TOP-LEFT pixel space (the space the
        // editor's shapes use); CoreGraphics draws from the bottom-left, so every
        // rect is flipped through the canvas height. Getting this wrong pastes the
        // shot above the base instead of below it, which is why it lives in one
        // helper and is pinned by a pixel test.
        func flipped(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: CGFloat(height) - rect.minY - rect.height,
                   width: rect.width, height: rect.height)
        }
        context.draw(base, in: flipped(CGRect(x: 0, y: 0, width: base.width, height: base.height)))
        context.draw(shot, in: flipped(plan.rect))
        return context.makeImage()
    }
}

// MARK: - The between-shots HUD

/// The loop's home between shots: a preview of the last capture, the count, and
/// the two things a mouse can do (add another area, or finish).
///
/// It floats above the selector (`overlayFloatLevel`) so it can never end up
/// behind the dim the way the old pill did, and it is hidden while an area is
/// being dragged so it cannot cover a selection or swallow a drag that starts on
/// it. Both buttons are `FirstMouseButton`: the HUD is shown without activating
/// this app, so a plain button would need two clicks (see FirstMouseView).
final class MultiSnapHUDControl: NSObject {

    private var panel: NSWindow?
    private let view = MultiSnapHUDView(frame: NSRect(origin: .zero, size: MultiSnapPlan.hudSize))
    private var keyMonitor: Any?
    private var textScale: CGFloat = 1

    var onAdd: (() -> Void)?
    var onDone: (() -> Void)?
    var onCancel: (() -> Void)?

    /// `screen` is only where it appears: the HUD stays put while areas are
    /// picked on any display.
    init(screen: NSScreen, textScale: CGFloat) {
        self.textScale = textScale
        super.init()
        let size = MultiSnapPlan.hudSize
        let origin = MultiSnapPlan.hudOrigin(hudSize: size, screenFrame: screen.frame)
        let frame = NSRect(origin: origin, size: size)

        view.apply(textScale: textScale)
        view.onAdd = { [weak self] in self?.onAdd?() }
        view.onDone = { [weak self] in self?.onDone?() }
        view.show(shots: 0, thumbnail: nil)

        // Same overlay recipe as every other Utilix surface, one band above the
        // selector it has to stay clickable over. Keyable, like the selector: a
        // panel that refuses key status takes no clicks at all while this app is
        // inactive (measured: with `keyable: false` a synthetic click at the
        // Add button's own center was never delivered to this panel). It is never
        // keyed by us, only by a click, so the user's app keeps the keyboard
        // until they actually click the HUD.
        let panel = OverlayPresentation.makeOverlayPanel(contentRect: frame,
                                                        level: OverlayPresentation.overlayFloatLevel,
                                                        keyable: true)
        panel.contentView = view
        view.frame = NSRect(origin: .zero, size: size)
        view.autoresizingMask = [.width, .height]
        OverlayPresentation.present(panel)
        self.panel = panel
        installKeyMonitor()
    }

    /// Enter keeps every shot, Esc throws the session away. A global monitor
    /// because the HUD deliberately never takes key status (it must not pull
    /// focus off whatever the user is working in), so the keys have to be caught
    /// before they reach the frontmost app. The buttons are the mouse path and
    /// stay the fallback when the monitor cannot see keys.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return }
            switch event.keyCode {
            case 53: // Esc
                DispatchQueue.main.async { self.onCancel?() }
            case 36, 76: // Return / keypad Enter
                DispatchQueue.main.async { self.onDone?() }
            default:
                break
            }
        }
    }

    func update(shots: Int, thumbnail: NSImage?) {
        view.show(shots: shots, thumbnail: thumbnail)
    }

    /// Hidden while an area is being selected: the HUD sits where a drag might
    /// start, and a click on it would be a click on the HUD instead of the start
    /// of a selection.
    func setHidden(_ hidden: Bool) {
        guard let panel else { return }
        if hidden {
            panel.orderOut(nil)
        } else {
            OverlayPresentation.present(panel)
        }
    }

    /// Test/probe seams: the buttons, the line they sit next to, and where they
    /// are on screen (for a synthetic click that has to reach them for real).
    var debugAddButton: NSButton? { view.debugAddButton }
    var debugDoneButton: NSButton? { view.debugDoneButton }
    var debugShownText: String? { view.shownText }
    var debugPanelIsVisible: Bool { panel?.isVisible ?? false }
    var debugPanelLevel: NSWindow.Level? { panel?.level }
    var debugPanelCanBecomeKey: Bool? { panel?.canBecomeKey }
    var debugPanelIsKey: Bool? { panel?.isKeyWindow }

    /// Probe seam: where the panel is and what it thinks is on top of it. A click
    /// on a visible panel that nothing logs has two possible causes (wrong
    /// geometry, or an event that never arrived) and this line separates them.
    var debugGeometry: String {
        guard let panel else { return "no-panel" }
        let frame = panel.frame
        let centers = debugButtonCenters
        return String(format: "panel=%.0f,%.0f %.0fx%.0f key=%@ visible=%@",
                      frame.origin.x, frame.origin.y, frame.width, frame.height,
                      panel.isKeyWindow ? "yes" : "no",
                      panel.isVisible ? "yes" : "no")
            + " level=\(Int(panel.level.rawValue))"
            + String(format: " add=%.0f,%.0f", centers?.add.x ?? -1, centers?.add.y ?? -1)
            + String(format: " done=%.0f,%.0f", centers?.done.x ?? -1, centers?.done.y ?? -1)
    }

    /// Probe seam: this panel's own hit test at a screen point.
    func debugHitTest(atScreen point: NSPoint) -> String {
        guard let panel, let content = panel.contentView else { return "no-panel" }
        let inView = content.convert(panel.convertPoint(fromScreen: point), from: nil)
        guard let hit = content.hitTest(inView) else { return "nil" }
        return String(describing: type(of: hit))
    }

    /// Button centers in screen coordinates (AppKit's bottom-left space, the one
    /// the panel already converts to).
    var debugButtonCenters: (add: NSPoint, done: NSPoint)? {
        guard let panel, let add = view.debugAddButton, let done = view.debugDoneButton else {
            return nil
        }
        func center(_ button: NSButton) -> NSPoint {
            let rect = button.convert(button.bounds, to: nil)
            return panel.convertPoint(toScreen: NSPoint(x: rect.midX, y: rect.midY))
        }
        return (center(add), center(done))
    }

    func close() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }
}

/// The HUD's pixels: a thumbnail slot, the count, and Add Area / Done.
final class MultiSnapHUDView: FirstMouseView {

    var onAdd: (() -> Void)?
    var onDone: (() -> Void)?

    private let thumbnailView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let addButton = FirstMouseButton(title: MultiSnapPlan.addButtonTitle,
                                             target: nil, action: nil)
    private let doneButton = FirstMouseButton(title: MultiSnapPlan.doneButtonTitle,
                                              target: nil, action: nil)
    private var textScale: CGFloat = 1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        // Empty slot rather than no slot: the user should see where the preview
        // will appear, so "nothing captured yet" reads as a state and not as a
        // missing control.
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = UXRadius.sm
        thumbnailView.layer?.masksToBounds = true
        thumbnailView.layer?.backgroundColor = NSColor(UXColors.surfaceOverlay).cgColor
        thumbnailView.layer?.borderWidth = 1
        thumbnailView.layer?.borderColor = NSColor(UXColors.border).cgColor
        thumbnailView.setAccessibilityElement(true)
        thumbnailView.setAccessibilityRole(.image)
        addSubview(thumbnailView)

        label.translatesAutoresizingMaskIntoConstraints = false
        label.textColor = NSColor(UXColors.textPrimary)
        label.font = Self.font(size: 11 * textScale, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityLabel("Multi-Snap shots captured")
        addSubview(label)

        style(addButton, tint: UXColors.ember, action: #selector(addTapped))
        style(doneButton, tint: UXColors.textPrimary, action: #selector(doneTapped))
        addButton.setAccessibilityLabel(MultiSnapPlan.addButtonTitle)
        addButton.setAccessibilityHelp(MultiSnapPlan.addButtonHint)
        doneButton.setAccessibilityLabel(MultiSnapPlan.doneButtonTitle)
        doneButton.setAccessibilityHelp(MultiSnapPlan.doneButtonHint)

        NSLayoutConstraint.activate([
            thumbnailView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            thumbnailView.centerYAnchor.constraint(equalTo: centerYAnchor),
            thumbnailView.widthAnchor.constraint(equalToConstant: 48),
            thumbnailView.heightAnchor.constraint(equalToConstant: MultiSnapPlan.thumbnailHeight),
            // 10pt floor: the type scale never goes below it (DESIGN.md), even
            // when the user has turned the app's text scale down.
            label.leadingAnchor.constraint(equalTo: thumbnailView.trailingAnchor, constant: 10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor,
                                               constant: 10),
            addButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 26),
            doneButton.leadingAnchor.constraint(equalTo: addButton.trailingAnchor, constant: 6),
            doneButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            doneButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            doneButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 26),
        ])
    }

    required init?(coder: NSCoder) { nil }

    private static func font(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        .systemFont(ofSize: max(10, size), weight: weight)
    }

    private func style(_ button: NSButton, tint: Color, action: Selector) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.bezelStyle = .recessed
        button.isBordered = false
        button.contentTintColor = NSColor(tint)
        button.font = Self.font(size: 11 * textScale, weight: .semibold)
        button.target = self
        button.action = action
        addSubview(button)
    }

    /// The HUD paints itself; the buttons are the interactive children, so
    /// hit-testing must reach them rather than being swallowed here.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) }

    @objc private func addTapped() {
        AppLog.append("multisnap hud add pressed")
        onAdd?()
    }

    @objc private func doneTapped() {
        AppLog.append("multisnap hud done pressed")
        onDone?()
    }

    func apply(textScale: CGFloat) {
        self.textScale = textScale
        label.font = Self.font(size: 11 * textScale, weight: .medium)
        addButton.font = Self.font(size: 11 * textScale, weight: .semibold)
        doneButton.font = Self.font(size: 11 * textScale, weight: .semibold)
    }

    func show(shots: Int, thumbnail: NSImage?) {
        label.stringValue = MultiSnapPlan.hudLine(shots: shots)
        thumbnailView.image = thumbnail
        thumbnailView.setAccessibilityLabel(MultiSnapPlan.thumbnailLabel(shots: shots))
        // The count is the state, so it is the accessibility value a reader can
        // query without the picture.
        setAccessibilityValue(MultiSnapPlan.hudLine(shots: shots))
    }

    var debugAddButton: NSButton? { addButton }
    var debugDoneButton: NSButton? { doneButton }
    var shownText: String { label.stringValue }

    /// Release-visible record of what the panel actually received. The reported
    /// failure ("I cannot take Multi-Snap") cannot be told apart from a click
    /// that never reached this view without it, and this view is the only place
    /// that knows.
    override func mouseDown(with event: NSEvent) {
        AppLog.append(String(format: "multisnap hud click at %.0f,%.0f",
                             event.locationInWindow.x, event.locationInWindow.y))
        super.mouseDown(with: event)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                xRadius: UXRadius.lg, yRadius: UXRadius.lg)
        NSColor(UXColors.surfaceElevated).setFill()
        path.fill()
        NSColor(UXColors.border).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}
