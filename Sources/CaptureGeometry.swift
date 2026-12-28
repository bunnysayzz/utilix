import CoreGraphics
import Foundation

// MARK: - Capture geometry
//
// ScreenCaptureKit takes a one-shot capture's output size from
// `SCStreamConfiguration.width/height`, in PIXELS. The content filter already
// knows the content's rect in points and its point-to-pixel scale, so the
// correct size is that product and nothing else. The window path used to send a
// hardcoded 2560x1440 for every window, which resamples any window that is not
// 16:9 into a distorted image that the editor then annotates against.
//
// Same product Snapzy derives in its ScreenCaptureManager
// (`config.width = max(1, Int((captureFrame.width * nativeScaleFactor).rounded()))`),
// which also logs the configured size next to the returned size so a mismatch
// is diagnosable rather than silent.

enum CaptureGeometry {

    /// Output pixel size for a capture of `contentRect` at `pointPixelScale`.
    /// Never zero and never NaN: a capture API asked for a 0-pixel frame
    /// returns nothing at all, which reads as a permission failure.
    static func outputPixelSize(contentRect: CGRect,
                                pointPixelScale: CGFloat) -> (width: Int, height: Int) {
        let scale = pointPixelScale.isFinite && pointPixelScale > 0 ? pointPixelScale : 1
        let width = contentRect.width.isFinite ? contentRect.width : 0
        let height = contentRect.height.isFinite ? contentRect.height : 0
        return (max(1, Int((width * scale).rounded())),
                max(1, Int((height * scale).rounded())))
    }

    /// Pixel size of a screenshot for an AppKit screen (points × backing
    /// scale), used when the capture is driven by NSScreen rather than by a
    /// filter. The actual returned image is what callers trust for crop math;
    /// this is only the size to ask for.
    static func outputPixelSize(screenFrame: CGRect, scale: CGFloat) -> (width: Int, height: Int) {
        outputPixelSize(contentRect: screenFrame, pointPixelScale: scale)
    }
}

// MARK: - Selection overlay geometry and copy
//
// The region selector is the one surface the user meets with a pointer already
// down and no way to read documentation, so its numbers and its wording are
// part of the contract, not decoration. Everything geometric here is pure so
// it can be pinned by tests: placement that keeps the size badge on screen,
// placement that keeps the pointer badge next to the cursor, the point→pixel
// mapping both read, and the instruction line for each display.
//
// Benchmarks: Flameshot draws the live drag geometry in a badge next to the
// selection; Shottr and CleanShot both show live dimensions during the drag;
// TextSniper's capture mode is a crosshair over a dimmed screen with no
// magnifier, which is the readout shape the owner asked for here (the loupe was
// there only because macOS ⌘⇧4 draws one).

enum SelectionOverlayGeometry {

    /// Gap kept between a badge and the pointer or the selection edge.
    static let gap: CGFloat = 10

    // MARK: Readout

    /// Pixel dimensions of a drag: what the capture will actually contain.
    /// Never zero (an empty selection is never drawn) and never NaN.
    static func pixelSizeText(width: CGFloat, height: CGFloat, pointPixelScale: CGFloat) -> String {
        let scale = pointPixelScale.isFinite && pointPixelScale > 0 ? pointPixelScale : 1
        let w = max(1, Int((max(0, width.isFinite ? width : 0) * scale).rounded()))
        let h = max(1, Int((max(0, height.isFinite ? height : 0) * scale).rounded()))
        return "\(w) × \(h) px"
    }

    static func pointSizeText(width: CGFloat, height: CGFloat) -> String {
        let w = max(1, Int((max(0, width.isFinite ? width : 0)).rounded()))
        let h = max(1, Int((max(0, height.isFinite ? height : 0)).rounded()))
        return "\(w) × \(h) pt"
    }

    /// The badge's line: pixels, plus points when the display is scaled. On a
    /// Retina display "1284 × 822 px" alone leaves the user guessing whether
    /// they cropped what they meant, so the point size rides along.
    static func selectionReadout(rect: CGRect, pointPixelScale: CGFloat) -> String {
        let pixels = pixelSizeText(width: rect.width, height: rect.height,
                                   pointPixelScale: pointPixelScale)
        guard pointPixelScale.isFinite, pointPixelScale > 1.01 else { return pixels }
        return "\(pixels)  ·  \(pointSizeText(width: rect.width, height: rect.height))"
    }

    /// Bottom-left corner of the readout badge: centered under the selection
    /// when there is room, just inside its bottom edge when there is not, and
    /// always fully inside the display with `gap` to spare. A badge that
    /// escapes the display is a number nobody can read.
    static func readoutOrigin(selectionRect: CGRect, bounds: CGRect,
                              readoutSize: CGSize, gap: CGFloat = SelectionOverlayGeometry.gap) -> CGPoint {
        guard readoutSize.width <= bounds.width - gap * 2 else {
            // Wider than the display (long readout on a narrow screen): pin to
            // the left edge rather than centering off both sides.
            return CGPoint(x: min(bounds.maxX - gap, max(bounds.minX + gap, selectionRect.minX)),
                           y: clampedY(selectionRect: selectionRect, bounds: bounds,
                                       height: readoutSize.height, gap: gap))
        }
        let centered = selectionRect.midX - readoutSize.width / 2
        let x = min(max(bounds.minX + gap, centered), bounds.maxX - readoutSize.width - gap)
        return CGPoint(x: x, y: clampedY(selectionRect: selectionRect, bounds: bounds,
                                         height: readoutSize.height, gap: gap))
    }

    private static func clampedY(selectionRect: CGRect, bounds: CGRect,
                                 height: CGFloat, gap: CGFloat) -> CGFloat {
        var y = selectionRect.minY - height - gap          // under the box
        if y < bounds.minY + gap { y = selectionRect.minY + gap }  // inside the box
        return min(max(bounds.minY + gap, y), bounds.maxY - height - gap)
    }

    // MARK: Cursor readout (the magnifier's replacement)

    /// Where the pointer is, in the display's own pixels, counted from the
    /// top-left the way macOS counts (and the way the captured image is laid
    /// out). The view is bottom-left based, hence the flip through
    /// `displayHeight` — a wrong flip reads as "the badge is lying", which is
    /// worse than not showing it, so the mapping is pure and unit-tested.
    static func cursorReadout(point: CGPoint, displayHeight: CGFloat,
                              pointPixelScale: CGFloat) -> String {
        let scale = pointPixelScale.isFinite && pointPixelScale > 0 ? pointPixelScale : 1
        let height = displayHeight.isFinite ? max(0, displayHeight) : 0
        let x = point.x.isFinite ? Int((point.x * scale).rounded()) : 0
        let y = point.y.isFinite ? Int(((height - point.y) * scale).rounded()) : 0
        return "\(x), \(y)"
    }

    /// Badge origin for that readout: just right of the pointer and below it,
    /// flipped to the other side when that would leave the display, then clamped
    /// so it is always fully on screen.
    static func cursorBadgeOrigin(cursor: CGPoint, badgeSize: CGSize, bounds: CGRect,
                                  gap: CGFloat = SelectionOverlayGeometry.gap) -> CGPoint {
        let cursorX = cursor.x.isFinite ? cursor.x : bounds.midX
        let cursorY = cursor.y.isFinite ? cursor.y : bounds.midY
        var x = cursorX + gap
        if x + badgeSize.width > bounds.maxX - gap { x = cursorX - gap - badgeSize.width }
        var y = cursorY - gap - badgeSize.height
        if y < bounds.minY + gap { y = cursorY + gap }
        // Degenerate case (badge wider than the display): pinned to the left.
        let maxX = max(bounds.minX + gap, bounds.maxX - badgeSize.width - gap)
        let maxY = max(bounds.minY + gap, bounds.maxY - badgeSize.height - gap)
        return CGPoint(x: min(max(bounds.minX + gap, x), maxX),
                       y: min(max(bounds.minY + gap, y), maxY))
    }

    // MARK: Copy

    /// Instruction line on the display being selected on. With more than one
    /// display the line names it, because "drag to select" on a three-display
    /// desk does not say which screen the pixels will come from.
    static func selectionHint(base: String, activeDisplayName: String, displayCount: Int) -> String {
        displayCount > 1 ? "\(base) · \(activeDisplayName)" : base
    }

    /// Copy for the dim panels covering the *other* displays. They swallow the
    /// click (and cancel, as a click outside the selection does in the system
    /// screenshot UI) instead of letting it land in whatever app sits behind,
    /// so they have to say where the selection actually happens.
    static func inactiveDisplayHint(activeDisplayName: String) -> String {
        "Select on \(activeDisplayName) — click here to cancel"
    }
}
