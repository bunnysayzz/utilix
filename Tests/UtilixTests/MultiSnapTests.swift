import CoreGraphics
import Foundation
#if DEBUG
@testable import UtilixCore

func runMultiSnapTests() {

    func solid(_ width: Int, _ height: Int, _ color: (CGFloat, CGFloat, CGFloat)) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height,
                                bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: color.0, green: color.1, blue: color.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    /// Samples by image row from the TOP (row 0 is the first row), which is how
    /// a user reads "the top half", rather than CoreGraphics' bottom-left origin.
    func topPixel(_ image: CGImage, x: Int, rowFromTop: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        let data = image.dataProvider!.data! as Data
        let offset = rowFromTop * image.bytesPerRow + x * 4
        return (data[offset], data[offset + 1], data[offset + 2])
    }

    let red: (CGFloat, CGFloat, CGFloat) = (1, 0, 0)
    let blue: (CGFloat, CGFloat, CGFloat) = (0, 0, 1)

    T.run("a shot added below lands below, not above") {
        // The placement engine speaks TOP-LEFT pixel space (the editor's shape
        // space) and CoreGraphics draws from the bottom-left, so this is where a
        // missing flip pastes the second shot above the first. Pinned by pixels.
        let base = solid(4, 2, red)
        let shot = solid(4, 2, blue)
        guard let merged = MultiSnapComposer.merge(base: base, shot: shot, axis: .below) else {
            T.expect(false, "merge returned nil")
            return
        }
        T.expectEqual(merged.width, 4)
        T.expectEqual(merged.height, 4, "the canvas grows downward")
        let top = topPixel(merged, x: 2, rowFromTop: 0)
        T.expect(top.r > 200 && top.b < 60, "the first shot stays on top: \(top)")
        let bottom = topPixel(merged, x: 2, rowFromTop: 3)
        T.expect(bottom.b > 200 && bottom.r < 60, "the added shot is at the bottom: \(bottom)")
    }

    T.run("shots are edge to edge, so the seam is not a visible band") {
        let base = solid(4, 2, red)
        let shot = solid(4, 2, blue)
        guard let merged = MultiSnapComposer.merge(base: base, shot: shot, axis: .below) else {
            T.expect(false, "merge returned nil")
            return
        }
        // Last row of the first shot, first row of the second: adjacent, with no
        // background row between them.
        let lastBaseRow = topPixel(merged, x: 2, rowFromTop: 1)
        T.expect(lastBaseRow.r > 200, "the last base row is base: \(lastBaseRow)")
        let firstShotRow = topPixel(merged, x: 2, rowFromTop: 2)
        T.expect(firstShotRow.b > 200, "the first added row is the shot: \(firstShotRow)")
    }

    T.run("the right axis stacks sideways and keeps both shots") {
        let base = solid(2, 4, red)
        let shot = solid(2, 4, blue)
        guard let merged = MultiSnapComposer.merge(base: base, shot: shot, axis: .right) else {
            T.expect(false, "merge returned nil")
            return
        }
        T.expectEqual(merged.width, 4)
        T.expectEqual(merged.height, 4)
        let left = topPixel(merged, x: 0, rowFromTop: 2)
        T.expect(left.r > 200 && left.b < 60, "the base stays on the left: \(left)")
        let right = topPixel(merged, x: 3, rowFromTop: 2)
        T.expect(right.b > 200 && right.r < 60, "the added shot is on the right: \(right)")
    }

    T.run("different shot sizes do not clip either image") {
        let base = solid(6, 3, red)
        let shot = solid(2, 5, blue)
        guard let merged = MultiSnapComposer.merge(base: base, shot: shot, axis: .below) else {
            T.expect(false, "merge returned nil")
            return
        }
        // Wider of the two on the horizontal axis, both heights added on the
        // vertical one: nothing is cut off.
        T.expectEqual(merged.width, 6)
        T.expectEqual(merged.height, 8)
        let baseRow = topPixel(merged, x: 5, rowFromTop: 0)
        T.expect(baseRow.r > 200, "the base keeps its full width: \(baseRow)")
        let shotRow = topPixel(merged, x: 1, rowFromTop: 7)
        T.expect(shotRow.b > 200, "the shot keeps its full height: \(shotRow)")
    }

    T.run("the loop is bounded, and a click is not a shot") {
        // Every shot is held as a full-resolution bitmap until the merge, so an
        // unbounded loop is an unbounded allocation.
        T.expect(MultiSnapPlan.canAddShot(existing: 0))
        T.expect(MultiSnapPlan.canAddShot(existing: 11))
        T.expectFalse(MultiSnapPlan.canAddShot(existing: 12))
        T.expectFalse(MultiSnapPlan.canAddShot(existing: 99))
        T.expectEqual(MultiSnapPlan.maxShots, 12)
        // A sliver or a click is refused before it is captured at all.
        T.expect(MultiSnapPlan.accepts(side: 200))
        T.expect(MultiSnapPlan.accepts(side: MultiSnapPlan.minShotSide))
        T.expectFalse(MultiSnapPlan.accepts(side: 3))
        T.expectFalse(MultiSnapPlan.accepts(side: 0))
    }

    T.run("the hint carries the whole contract, because the overlay is all there is") {
        // No window opens mid-loop, so the selector's own line has to say how
        // many shots are in, how to add another, and how to leave.
        let first = MultiSnapPlan.hint(shots: 0)
        T.expect(first.lowercased().contains("drag"), first)
        T.expect(first.lowercased().contains("first"), first)
        let second = MultiSnapPlan.hint(shots: 1)
        T.expect(second.contains("1 shot"), second)
        T.expect(second.contains("⏎"), "must name the finish key: \(second)")
        T.expect(second.contains("⎋"), "must name the discard key: \(second)")
        let many = MultiSnapPlan.hint(shots: 7)
        T.expect(many.contains("7 shots"), many)
        // It must never tell the user to open a window: the whole point is that
        // the editor only appears at the end.
        for shots in [0, 1, 5] {
            let s = MultiSnapPlan.hint(shots: shots).lowercased()
            T.expectFalse(s.contains("editor"), s)
            T.expectFalse(s.contains("add capture"), s)
        }
    }

    T.run("the HUD says how much is in and what the two buttons do") {
        // The loop's controls live on the HUD between shots, so its line is
        // short (the buttons carry the actions) and counts what is in.
        T.expectEqual(MultiSnapPlan.hudLine(shots: 0), "No shots yet")
        T.expectEqual(MultiSnapPlan.hudLine(shots: 1), "1 shot")
        T.expectEqual(MultiSnapPlan.hudLine(shots: 4), "4 shots")
        // Both actions are named, and neither is "Add Capture" (the editor-era
        // button this flow exists to replace).
        T.expectEqual(MultiSnapPlan.addButtonTitle, "Add Area")
        T.expectEqual(MultiSnapPlan.doneButtonTitle, "Done")
        for label in [MultiSnapPlan.addButtonHint, MultiSnapPlan.doneButtonHint] {
            T.expectFalse(label.lowercased().contains("add capture"), label)
        }
        T.expect(MultiSnapPlan.thumbnailLabel(shots: 3).contains("3"),
                 MultiSnapPlan.thumbnailLabel(shots: 3))
        T.expect(MultiSnapPlan.thumbnailLabel(shots: 0).lowercased().contains("no shot"),
                 MultiSnapPlan.thumbnailLabel(shots: 0))
    }

    T.run("the HUD sits at the bottom of the screen it belongs to") {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = MultiSnapPlan.hudSize
        let origin = MultiSnapPlan.hudOrigin(hudSize: size, screenFrame: screen)
        T.expectEqual(origin.x, screen.midX - size.width / 2, "centered")
        T.expect(origin.y > screen.minY, "off the very bottom edge")
        T.expect(origin.y + size.height <= screen.maxY)

        // A screen narrower than the HUD: pinned inside it rather than hanging
        // off one side, so no button is out of reach.
        let narrow = CGRect(x: 0, y: 0, width: 200, height: 300)
        let tiny = MultiSnapPlan.hudOrigin(hudSize: size, screenFrame: narrow)
        T.expect(tiny.x >= narrow.minX, "clamped: \(tiny)")
        T.expect(tiny.y >= narrow.minY)
        T.expect(tiny.y + size.height <= narrow.maxY)

        // A secondary display placed ABOVE the primary has a negative origin: the
        // panel still lands on that display, not on the primary.
        let above = CGRect(x: -400, y: 900, width: 1440, height: 900)
        let onAbove = MultiSnapPlan.hudOrigin(hudSize: size, screenFrame: above)
        T.expect(onAbove.y > above.minY && onAbove.y < above.midY,
                 "the HUD belongs on the display it was summoned from: \(onAbove)")
        T.expect(onAbove.x > above.midX - size.width, onAbove.x.description)
    }

    T.run("the HUD preview is a small copy, never a second bitmap") {
        let shot = solid(400, 300, red)
        guard let thumb = MultiSnapPlan.thumbnail(shot) else {
            T.expect(false, "thumbnail returned nil")
            return
        }
        T.expectEqual(Int(thumb.size.height), Int(MultiSnapPlan.thumbnailHeight))
        // Aspect kept: a 400x300 shot previews at 1.33:1.
        T.expect(abs(thumb.size.width / thumb.size.height - 400.0 / 300.0) < 0.05,
                 "aspect changed: \(thumb.size.width)x\(thumb.size.height)")
        // A shot already smaller than the cap is not scaled UP.
        let small = solid(20, 10, blue)
        if let smallThumb = MultiSnapPlan.thumbnail(small) {
            T.expect(smallThumb.size.height <= MultiSnapPlan.thumbnailHeight)
            T.expect(smallThumb.size.width <= 20.0001, "never upscaled")
        }
        T.expectNil(MultiSnapPlan.thumbnail(shot, maxHeight: 0),
                    "a zero cap must not divide by zero")
    }

    T.run("the finish copy counts what was combined") {
        T.expect(MultiSnapPlan.finished(shots: 3, height: 4200).contains("3 shots combined"),
                 MultiSnapPlan.finished(shots: 3, height: 4200))
        T.expect(MultiSnapPlan.finished(shots: 3, height: 4200).contains("4200"),
                 MultiSnapPlan.finished(shots: 3, height: 4200))
        T.expect(MultiSnapPlan.finished(shots: 1, height: 900).contains("1 shot"),
                 MultiSnapPlan.finished(shots: 1, height: 900))
        T.expect(MultiSnapPlan.nothingCaptured.lowercased().contains("nothing captured"),
                 MultiSnapPlan.nothingCaptured)
        T.expectEqual(MultiSnapPlan.doneButtonTitle, "Done")
        T.expect(MultiSnapPlan.limitReached.contains("12"), MultiSnapPlan.limitReached)
    }
}
#endif
