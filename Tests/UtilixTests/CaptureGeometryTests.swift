import CoreGraphics
import Foundation
#if DEBUG
@testable import UtilixCore

// Capture geometry (Sources/CaptureGeometry.swift): the output size a
// ScreenCaptureKit capture is asked for. A hardcoded size here resamples the
// capture, so the math is pinned rather than left to review.
func runCaptureGeometryTests() {

    T.run("output size is the content rect scaled by the point-to-pixel scale") {
        let size = CaptureGeometry.outputPixelSize(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 700),
            pointPixelScale: 2)
        T.expectEqual(size.width, 1800)
        T.expectEqual(size.height, 1400)
        // 1x display: points are pixels.
        let flat = CaptureGeometry.outputPixelSize(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 700),
            pointPixelScale: 1)
        T.expectEqual(flat.width, 900)
        T.expectEqual(flat.height, 700)
        // Scaled ("looks like") display mode: fractional scale rounds, never
        // truncates a row away.
        let scaled = CaptureGeometry.outputPixelSize(
            contentRect: CGRect(x: 0, y: 0, width: 1512.5, height: 982.5),
            pointPixelScale: 1.5)
        T.expectEqual(scaled.width, 2269)
        T.expectEqual(scaled.height, 1474)
    }

    T.run("degenerate inputs produce a requestable size, never zero or NaN") {
        let empty = CaptureGeometry.outputPixelSize(contentRect: .zero, pointPixelScale: 2)
        T.expectEqual(empty.width, 1)
        T.expectEqual(empty.height, 1)
        // A capture API asked for a 0-pixel frame returns nothing, which reads
        // as a permission failure, so the floor is one pixel. (CGRect's own
        // initializer normalizes a negative extent, so the contract here is
        // "requestable", never "negative or zero".)
        let negative = CaptureGeometry.outputPixelSize(
            contentRect: CGRect(x: 0, y: 0, width: -100, height: -50), pointPixelScale: 2)
        T.expect(negative.width >= 1 && negative.height >= 1, "negative extent: \(negative)")
        let nan = CaptureGeometry.outputPixelSize(
            contentRect: CGRect(x: 0, y: 0, width: CGFloat.nan, height: CGFloat.infinity),
            pointPixelScale: CGFloat.nan)
        T.expectEqual(nan.width, 1)
        T.expectEqual(nan.height, 1)
        // An unknown scale falls back to points rather than refusing to ask.
        let noScale = CaptureGeometry.outputPixelSize(
            contentRect: CGRect(x: 0, y: 0, width: 300, height: 200), pointPixelScale: 0)
        T.expectEqual(noScale.width, 300)
        T.expectEqual(noScale.height, 200)
    }

    // MARK: Selection overlay (region selector) geometry + copy

    T.run("readout states pixels, and points too on a scaled display") {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 150)
        T.expectEqual(SelectionOverlayGeometry.selectionReadout(rect: rect, pointPixelScale: 2),
                      "400 × 300 px  ·  200 × 150 pt")
        // 1×: points and pixels are the same number, so printing both is noise.
        T.expectEqual(SelectionOverlayGeometry.selectionReadout(rect: rect, pointPixelScale: 1),
                      "200 × 150 px")
        // A scaled "looks like" mode (2.28 px/pt) is not "2×": round honestly.
        T.expectEqual(SelectionOverlayGeometry.pixelSizeText(width: 1512, height: 982,
                                                             pointPixelScale: 2.28),
                      "3447 × 2239 px")
        // Degenerate input can never print "0 px" or "nan".
        T.expectEqual(SelectionOverlayGeometry.pixelSizeText(width: 0, height: CGFloat.nan,
                                                             pointPixelScale: 0),
                      "1 × 1 px")
    }

    T.run("readout badge stays on screen: below the box, inside it, then clamped") {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let badge = CGSize(width: 120, height: 30)
        // Room underneath: centered below the selection.
        T.expectEqual(SelectionOverlayGeometry.readoutOrigin(
            selectionRect: CGRect(x: 400, y: 100, width: 200, height: 150),
            bounds: bounds, readoutSize: badge),
            CGPoint(x: 440, y: 60))
        // Hugging the bottom edge: dropped inside the box instead of off screen.
        T.expectEqual(SelectionOverlayGeometry.readoutOrigin(
            selectionRect: CGRect(x: 400, y: 5, width: 200, height: 150),
            bounds: bounds, readoutSize: badge),
            CGPoint(x: 440, y: 15))
        // Hugging the left edge: clamped in, never half off the display.
        T.expectEqual(SelectionOverlayGeometry.readoutOrigin(
            selectionRect: CGRect(x: 0, y: 100, width: 40, height: 150),
            bounds: bounds, readoutSize: badge),
            CGPoint(x: 10, y: 60))
        // A readout wider than the display pins left rather than centering off
        // both edges.
        let wide = SelectionOverlayGeometry.readoutOrigin(
            selectionRect: CGRect(x: 400, y: 100, width: 200, height: 150),
            bounds: bounds, readoutSize: CGSize(width: 1200, height: 30))
        T.expectEqual(wide.x, 400)
        // Every result stays fully inside the display.
        for rect in [CGRect(x: 0, y: 0, width: 1, height: 1),
                     CGRect(x: 980, y: 780, width: 20, height: 20),
                     CGRect(x: 100, y: 700, width: 800, height: 100)] {
            let origin = SelectionOverlayGeometry.readoutOrigin(selectionRect: rect, bounds: bounds,
                                                               readoutSize: badge)
            T.expect(origin.x >= 0 && origin.x + badge.width <= bounds.width,
                     "x escapes for \(rect): \(origin)")
            T.expect(origin.y >= 0 && origin.y + badge.height <= bounds.height,
                     "y escapes for \(rect): \(origin)")
        }
    }

    T.run("the pointer readout reports the pixel under the cursor, top-left first") {
        // The view is bottom-left based and macOS counts from the top-left (as
        // does the captured image), so the y is flipped through the display
        // height. A wrong flip here reads as "the badge is lying".
        T.expectEqual(SelectionOverlayGeometry.cursorReadout(
            point: CGPoint(x: 120, y: 700), displayHeight: 800, pointPixelScale: 1), "120, 100")
        T.expectEqual(SelectionOverlayGeometry.cursorReadout(
            point: CGPoint(x: 120, y: 700), displayHeight: 800, pointPixelScale: 2), "240, 200")
        // The top-left corner of the view is the top-left pixel of the display.
        T.expectEqual(SelectionOverlayGeometry.cursorReadout(
            point: CGPoint(x: 0, y: 800), displayHeight: 800, pointPixelScale: 2), "0, 0")
        // Garbage in, a readable number out (never "nan", never a crash).
        T.expectEqual(SelectionOverlayGeometry.cursorReadout(
            point: CGPoint(x: CGFloat.nan, y: CGFloat.nan), displayHeight: CGFloat.nan,
            pointPixelScale: CGFloat.nan), "0, 0")
        T.expectEqual(SelectionOverlayGeometry.cursorReadout(
            point: CGPoint(x: 10, y: 10), displayHeight: 800, pointPixelScale: 0), "10, 790")
    }

    T.run("the pointer badge stays next to the cursor and on the display") {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let badge = CGSize(width: 64, height: 20)
        // Room to the right and below: right of the cursor, below it.
        let plain = SelectionOverlayGeometry.cursorBadgeOrigin(
            cursor: CGPoint(x: 500, y: 400), badgeSize: badge, bounds: bounds)
        T.expect(plain.x > 500, "badge belongs right of the cursor: \(plain)")
        T.expect(plain.y + badge.height < 400, "badge belongs below the cursor: \(plain)")
        // Right edge: flipped to the left of the cursor.
        let right = SelectionOverlayGeometry.cursorBadgeOrigin(
            cursor: CGPoint(x: 995, y: 400), badgeSize: badge, bounds: bounds)
        T.expect(right.x + badge.width <= bounds.maxX, "badge escapes right: \(right)")
        T.expect(right.x < 995)
        // Bottom edge: flipped above the cursor.
        let bottom = SelectionOverlayGeometry.cursorBadgeOrigin(
            cursor: CGPoint(x: 500, y: 5), badgeSize: badge, bounds: bounds)
        T.expect(bottom.y >= bounds.minY, "badge escapes bottom: \(bottom)")
        // Every corner and edge keeps it fully on the display.
        for cursor in [CGPoint(x: 0, y: 0), CGPoint(x: 1000, y: 800),
                       CGPoint(x: 0, y: 800), CGPoint(x: 999, y: 1),
                       CGPoint(x: CGFloat.nan, y: CGFloat.nan)] {
            let origin = SelectionOverlayGeometry.cursorBadgeOrigin(
                cursor: cursor, badgeSize: badge, bounds: bounds)
            T.expect(origin.x >= bounds.minX && origin.x + badge.width <= bounds.maxX,
                     "x escapes for \(cursor): \(origin)")
            T.expect(origin.y >= bounds.minY && origin.y + badge.height <= bounds.maxY,
                     "y escapes for \(cursor): \(origin)")
        }
    }

    T.run("hint copy names the display the pixels will come from") {
        // One display: naming it is noise.
        T.expectEqual(SelectionOverlayGeometry.selectionHint(
            base: "Drag to select an area", activeDisplayName: "Built-in Retina Display",
            displayCount: 1), "Drag to select an area")
        // Several: the line says which screen the capture comes from.
        T.expectEqual(SelectionOverlayGeometry.selectionHint(
            base: "Drag to select an area", activeDisplayName: "DELL U2720Q",
            displayCount: 3), "Drag to select an area · DELL U2720Q")
        T.expectEqual(SelectionOverlayGeometry.inactiveDisplayHint(activeDisplayName: "DELL U2720Q"),
                      "Select on DELL U2720Q — click here to cancel")
    }

    T.run("window captures keep their aspect ratio instead of a fixed 2560x1440") {
        // The bug this pins: a 900x700 window used to be captured into a
        // 16:9 frame, so everything the editor drew on it was misplaced.
        let size = CaptureGeometry.outputPixelSize(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 700),
            pointPixelScale: 2)
        let requested = Double(size.width) / Double(size.height)
        let actual = 900.0 / 700.0
        T.expect(abs(requested - actual) < 0.001, "aspect drifted: \(requested) vs \(actual)")
        T.expect(size.width != 2560 || size.height != 1440, "fixed frame must not survive")
        // The screen-frame variant agrees with the rect variant.
        let viaScreen = CaptureGeometry.outputPixelSize(
            screenFrame: CGRect(x: 0, y: 0, width: 900, height: 700), scale: 2)
        T.expectEqual(viaScreen.width, size.width)
        T.expectEqual(viaScreen.height, size.height)
    }
}
#endif
