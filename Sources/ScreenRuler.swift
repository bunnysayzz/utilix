import SwiftUI
import AppKit

// MARK: - Screen Ruler Pane (palette)
//
// Measures anything on screen: drag on the overlay, the WxH lands on the
// clipboard. Overlay recipe is the shared one (non-activating panel from
// OverlayPresentation.makeOverlayPanel, overlayLevel, every Space including
// another app's fullscreen one, Esc / right-click cancel, 120s safety timeout)
// with a clear background (a ruler must SEE, not dim) plus crosshair, live
// readout, and an optional magnifier. Earlier attempts are recorded in
// OverlayPresentation: activating the app before ordering front swiped the
// user off their fullscreen Space, and blaming .canJoinAllSpaces for it was a
// misdiagnosis (audit R1).
// Class names carry "Overlay" so the existing focus-management checks
// (AppDelegate/Utilities key-window sweeps) cover these windows.
struct RulerPane: View {
    @ObservedObject var utilities: Utilities
    let controller: CommandPaletteController

    var body: some View {
        VStack(spacing: UXSpacing.md) {
            HStack(spacing: UXSpacing.sm) {
                Image(systemName: "ruler")
                    .font(UXFont.headerGlyph())
                    .foregroundColor(.secondary)
                VStack(alignment: .leading, spacing: UXSpacing.xxs) {
                    Text(utilities.isRulerActive ? "Measuring…" : (utilities.lastRulerMeasurement ?? "Ready"))
                        .font(UXType.rowTitle(utilities.textScaleFactor))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text("Drag on screen, Esc cancels")
                        .font(UXType.micro(utilities.textScaleFactor))
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, UXSpacing.lg)

            HStack(spacing: UXSpacing.sm) {
                // Dismiss-first like ScreenshotPane: the fullscreen overlay
                // must never fight the palette for the screen. Immediate hide:
                // the ruler activates the app right after this, and an
                // activation must not happen while a Utilix panel is still on
                // screen (that is what lets macOS resolve a Space instead).
                Button(action: {
                    controller.hidePalette(immediately: true)
                    utilities.startRuler()
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "ruler")
                        Text(utilities.isRulerActive ? "Measuring…" : "Measure")
                    }
                    .font(UXFont.captionEmphasis())
                }
                .buttonStyle(UXPrimaryButtonStyle())
                .disabled(utilities.isRulerActive)
                .accessibilityLabel("Start measuring")
                Toggle("Magnifier", isOn: Binding(
                    get: { utilities.rulerMagnifier },
                    set: { utilities.rulerMagnifier = $0 }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(UXFont.caption())
                .foregroundColor(.secondary)
                .accessibilityLabel("Magnifier (needs Screen Recording)")
            }
            .padding(.horizontal, UXSpacing.lg)

            // Loupe refusal, named with the button that fixes it instead of a
            // magnifier that silently never appears (audit R2).
            if let error = utilities.rulerMagnifierError {
                VStack(alignment: .leading, spacing: UXSpacing.xxs) {
                    Text(error)
                        .font(UXType.micro(utilities.textScaleFactor))
                        .foregroundColor(UXStatus.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: UXSpacing.sm) {
                        PermissionCalloutButton(kind: .screenRecording,
                                                textScaleFactor: utilities.textScaleFactor)
                        Button("Dismiss") { utilities.rulerMagnifierError = nil }
                            .buttonStyle(.plain)
                            .font(UXType.micro(utilities.textScaleFactor))
                            .foregroundColor(UXColors.textSecondary)
                            .frame(minHeight: 24)
                            .accessibilityLabel("Dismiss magnifier message")
                    }
                }
                .padding(.horizontal, UXSpacing.lg)
            }

            // Measurement history (audit R3): each measurement used to
            // overwrite the last, so a second drag destroyed the first with
            // no way to re-read or re-copy it.
            if utilities.rulerMeasurements.count > 1 {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recent")
                        .font(UXType.micro(utilities.textScaleFactor))
                        .foregroundColor(UXColors.textMuted)
                    ForEach(Array(utilities.rulerMeasurements.enumerated()), id: \.offset) { _, value in
                        Button(action: {
                            utilities.copyToClipboard(value, addToHistory: false)
                            AppNotifications.send(title: value,
                                                  body: "Copied to clipboard.",
                                                  sound: false)
                        }) {
                            HStack(spacing: UXSpacing.xs) {
                                Image(systemName: "doc.on.doc")
                                    .font(UXFont.micro())
                                    .foregroundColor(UXColors.textMuted)
                                Text(value)
                                    .font(UXFont.mono())
                                    .foregroundColor(UXColors.textSecondary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(minHeight: 24)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Copy this measurement again")
                        .accessibilityLabel("Copy measurement \(value)")
                    }
                }
                .padding(.horizontal, UXSpacing.lg)
            }
        }
        .padding(.bottom, UXSpacing.sm)
    }
}

// MARK: - Screen Ruler Popover (menu-bar dropdown)

struct RulerPopoverView: View {
    @ObservedObject var utilities: Utilities
    let popover: NSPopover

    var body: some View {
        HStack(spacing: UXSpacing.sm) {
            Image(systemName: "ruler")
                .font(UXType.rowTitle(utilities.textScaleFactor))
                .foregroundColor(.secondary)
            VStack(alignment: .leading, spacing: UXSpacing.xxs) {
                Text("Screen Ruler")
                    .font(UXType.rowTitle(utilities.textScaleFactor))
                    .foregroundColor(.primary)
                Text(utilities.isRulerActive ? "Measuring…" : (utilities.lastRulerMeasurement ?? "Drag to measure anything"))
                    .font(UXType.micro(utilities.textScaleFactor))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button("Measure") {
                popover.performClose(nil)
                utilities.startRuler()
            }
                .buttonStyle(UXSecondaryButtonStyle())
                .disabled(utilities.isRulerActive)
                .accessibilityLabel("Start measuring")
        }
        .padding(.horizontal, UXSpacing.lg)
        .padding(.vertical, UXSpacing.sm)
        .frame(minHeight: 24)
        .contentShape(Rectangle())
    }
}

// MARK: - Ruler Overlay (fullscreen measure surface)

class RulerOverlay: NSObject {
    private var overlayWindow: NSWindow?
    private var magnifierPanel: NSPanel?
    private var magnifierView: NSImageView?
    private var completion: ((RulerEngine.Measurement?) -> Void)?
    private var isActive = false
    private var targetScreen: NSScreen?
    private var priorApp: NSRunningApplication?
    private var magnifierWanted = true
    private var magnifierDenied = false
    private var lastMagnifierUpdate = Date.distantPast
    /// Fired once when the loupe cannot capture. The old behavior hid the
    /// loupe and said nothing, so the only signal was a magnifier that never
    /// appeared while its toggle stayed on (audit R2).
    var onMagnifierUnavailable: (() -> Void)?
    private var magnifierDenialReported = false

    init(completion: @escaping (RulerEngine.Measurement?) -> Void) {
        self.completion = completion
        super.init()
    }

    func show(on screen: NSScreen, magnifier: Bool) {
        guard !isActive else { return }
        targetScreen = screen
        magnifierWanted = magnifier
        priorApp = NSWorkspace.shared.frontmostApplication
        isActive = true
        createOverlay()
        // Same safety timeout as the selection overlay: never stuck.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
            if self?.isActive == true {
                self?.complete(with: nil)
            }
        }
    }

    private func createOverlay() {
        guard let screen = targetScreen ?? NSScreen.main else {
            complete(with: nil)
            return
        }
        let frame = screen.frame
        let window = OverlayPresentation.makeOverlayPanel(contentRect: frame)
        // The ruler tracks the cursor, which the plain capture overlays do not.
        window.acceptsMouseMovedEvents = true

        let measureView = RulerMeasureView(frame: NSRect(origin: .zero, size: frame.size))
        measureView.scale = screen.backingScaleFactor
        measureView.onMeasure = { [weak self] rect in
            self?.complete(with: rect)
        }
        measureView.onCursor = { [weak self] point in
            self?.updateMagnifier(at: point, on: screen)
        }
        window.contentView = measureView
        overlayWindow = window
        // No activation: see OverlayPresentation (Apple DTS, forum thread
        // 826308). Activating here is what put the ruler on a desktop Space
        // when it was summoned from a fullscreen app (audit R1/R5).
        OverlayPresentation.present(window)
        NSCursor.crosshair.set()
    }

    /// 3x loupe following the cursor. Screen capture needs the Recording
    /// grant: a nil grab hides the loupe for the session (crosshair still
    /// measures — mouse tracking needs no permission), throttled to ~15fps.
    private func updateMagnifier(at point: NSPoint, on screen: NSScreen) {
        guard magnifierWanted, !magnifierDenied else { return }
        guard Date().timeIntervalSince(lastMagnifierUpdate) > 0.066 else { return }
        lastMagnifierUpdate = Date()
        let size: CGFloat = 48
        // View coords are screen points with origin bottom-left here only
        // when the view is non-flipped: convert through the window.
        let screenPoint = overlayWindow?.convertToScreen(NSRect(x: point.x, y: point.y, width: 0, height: 0)).origin
            ?? point
        guard let crop = RulerEngine.magnifierCrop(cursor: screenPoint, size: size, in: screen.frame),
              let image = CGWindowListCreateImage(crop, .optionOnScreenOnly, kCGNullWindowID, .bestResolution) else {
            magnifierDenied = true
            magnifierPanel?.orderOut(nil)
            if !magnifierDenialReported {
                magnifierDenialReported = true
                onMagnifierUnavailable?()
            }
            return
        }
        let panel: NSPanel
        if let existing = magnifierPanel {
            panel = existing
        } else {
            // Same overlay recipe one band up, non-keyable (the loupe never
            // takes focus), with a shadow because it floats over the ruler.
            panel = OverlayPresentation.makeOverlayPanel(
                contentRect: NSRect(x: 0, y: 0, width: 144, height: 144),
                level: OverlayPresentation.overlayFloatLevel,
                keyable: false)
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            let view = NSImageView(frame: NSRect(x: 0, y: 0, width: 144, height: 144))
            view.imageScaling = .scaleAxesIndependently
            view.wantsLayer = true
            view.layer?.cornerRadius = 12
            view.layer?.masksToBounds = true
            view.layer?.borderWidth = 1
            view.layer?.borderColor = NSColor.white.withAlphaComponent(0.4).cgColor
            panel.contentView = view
            magnifierView = view
            magnifierPanel = panel
        }
        magnifierView?.image = NSImage(cgImage: image, size: NSSize(width: 144, height: 144))
        // Loupe floats up-right of the cursor, clamped on-screen.
        var origin = CGPoint(x: screenPoint.x + 20, y: screenPoint.y - 164)
        origin.x = min(max(origin.x, screen.frame.minX), screen.frame.maxX - 144)
        origin.y = min(max(origin.y, screen.frame.minY), screen.frame.maxY - 144)
        panel.setFrameOrigin(origin)
        panel.orderFront(nil)
    }

    private func complete(with measurement: RulerEngine.Measurement?) {
        guard isActive else { return }
        isActive = false
        // Hand focus back where it came from (ruler usually summons from
        // another app via hotkey; leaving Utilix front would strand typing).
        let prior = priorApp
        DispatchQueue.main.async { [weak self] in
            self?.cleanup()
            self?.completion?(measurement)
            self?.completion = nil
            if measurement != nil {
                prior?.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            }
        }
    }

    private func cleanup() {
        NSCursor.arrow.set()
        magnifierPanel?.orderOut(nil)
        magnifierPanel = nil
        magnifierView = nil
        overlayWindow?.orderOut(nil)
        overlayWindow?.close()
        overlayWindow = nil
    }

    func forceCleanup() {
        isActive = false
        cleanup()
        completion?(nil)
        completion = nil
    }
}

// MARK: - Ruler Measure View (crosshair + drag + readout)

// FirstMouseView: the ruler overlay is presented without activating the app
// (keyable: false), so without this the first drag to measure is eaten by
// AppKit's click-to-key handling. Same root cause as the selector's first drag;
// see FirstMouseView in PanelPresentation.swift.
class RulerMeasureView: FirstMouseView {
    var scale: CGFloat = 2
    var onMeasure: ((RulerEngine.Measurement?) -> Void)?
    var onCursor: ((NSPoint) -> Void)?

    private var anchor: NSPoint?
    private var current: NSPoint?
    private var trackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }

    private func setupTracking() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        setupTracking()
        window?.makeFirstResponder(self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        setupTracking()
    }

    override func mouseMoved(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        onCursor?(current ?? .zero)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        anchor = convert(event.locationInWindow, from: nil)
        current = anchor
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        onCursor?(current ?? .zero)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let anchor, let point = Optional(convert(event.locationInWindow, from: nil)) else {
            onMeasure?(nil)
            return
        }
        let w = abs(point.x - anchor.x)
        let h = abs(point.y - anchor.y)
        guard w > 4 || h > 4 else {
            // Click without drag: cancel (a 0x0 "measurement" is noise).
            onMeasure?(nil)
            return
        }
        onMeasure?(RulerEngine.measure(start: anchor, end: point, scale: scale))
    }

    override func rightMouseDown(with event: NSEvent) {
        onMeasure?(nil)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onMeasure?(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let current else { return }
        // Crosshair across the whole surface.
        NSColor.white.withAlphaComponent(0.7).setStroke()
        let cross = NSBezierPath()
        cross.lineWidth = 1
        cross.move(to: NSPoint(x: current.x, y: 0))
        cross.line(to: NSPoint(x: current.x, y: bounds.height))
        cross.move(to: NSPoint(x: 0, y: current.y))
        cross.line(to: NSPoint(x: bounds.width, y: current.y))
        cross.stroke()

        // Drag rect + readout. Ember accent (the measurement IS the
        // selection moment). NSColor literal matches UXColors.ember
        // (#FF6363) — AppKit drawing can't use the SwiftUI token.
        if let anchor {
            let rect = NSRect(x: min(anchor.x, current.x), y: min(anchor.y, current.y),
                              width: abs(current.x - anchor.x), height: abs(current.y - anchor.y))
            NSColor(red: 1.0, green: 0.388, blue: 0.388, alpha: 1).setStroke()
            let outline = NSBezierPath(rect: rect)
            outline.lineWidth = 1.5
            outline.stroke()
            let m = RulerEngine.measure(start: anchor, end: current, scale: scale)
            let label = RulerEngine.label(m, scale: scale) as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor.white,
            ]
            let size = label.size(withAttributes: attrs)
            var labelOrigin = CGPoint(x: current.x + 12, y: current.y - 30)
            labelOrigin.x = min(max(labelOrigin.x, 8), bounds.width - size.width - 16)
            labelOrigin.y = min(max(labelOrigin.y, 8), bounds.height - size.height - 8)
            NSColor.black.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: NSRect(x: labelOrigin.x - 6, y: labelOrigin.y - 4,
                                            width: size.width + 12, height: size.height + 8),
                         xRadius: 6, yRadius: 6).fill()
            label.draw(at: labelOrigin, withAttributes: attrs)
        }
    }
}
