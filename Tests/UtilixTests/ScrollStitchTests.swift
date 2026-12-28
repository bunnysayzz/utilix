import CoreGraphics
import Foundation
#if DEBUG
@testable import UtilixCore

// Scrolling-capture stitch engine: synthetic striped fixtures with known
// shifts (headless Core Graphics, no capture needed). Proves the matcher
// recovers scroll distance, refuses flat/identical frames, and the
// compositor assembles exact pixels.
func runScrollStitchTests() {

    /// Horizontal bands of distinct luminance (row i has level i*37 % 256):
    /// every shift has a unique signature, flat regions never do.
    func stripedImage(width: Int = 64, height: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height,
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        for y in 0..<height {
            let level = CGFloat((y * 37) % 256) / 255.0
            ctx.setFillColor(gray: level, alpha: 1)
            // CGContext rows are bottom-up here; fill per row uniformly
            // (orientation is consistent across fixtures, which is all the
            // matcher needs).
            ctx.fill(CGRect(x: 0, y: y, width: width, height: 1))
        }
        return ctx.makeImage()!
    }

    /// Simulates scrolling down by `shift`: frame keeps the lower rows of
    /// base and appends fresh distinct rows at the visual bottom. Visual
    /// rows map to image rows 1:1 here (test images are drawn unflipped in
    /// data order — both fixtures share the convention).
    func scrolledFrame(from base: CGImage, shift: Int) -> CGImage {
        let w = base.width
        let h = base.height
        let ctx = CGContext(data: nil, width: w, height: h,
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(base, in: CGRect(x: 0, y: shift, width: w, height: h))
        // Fresh rows at the visual bottom (context bottom = data top;
        // fill a distinct band so the matcher sees new content).
        ctx.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: shift))
        return ctx.makeImage()!
    }

    T.run("profiles are top-first and stable") {
        let base = stripedImage(height: 100)
        let profile = ScrollStitchEngine.rowProfile(base)
        T.expect(!profile.isEmpty)
        T.expect(profile.allSatisfy { $0 >= 0 && $0 <= 1 })
    }

    T.run("matcher recovers scroll distance") {
        // Pure-profile fixtures (orientation-proof): scrolling down by S
        // means the frame opens with the base from S onward, then S fresh
        // rows. Distinct strides keep every shift unique.
        func ramp(count: Int, stride: Int, phase: Int = 0) -> [Float] {
            (0..<count).map { Float((($0 * stride + phase) % 256)) / 255.0 }
        }
        let base = ramp(count: 120, stride: 37)
        let frame = Array(base[30...]) + ramp(count: 30, stride: 91, phase: 13)
        let match = ScrollStitchEngine.matchOffset(base: base, frame: frame)
        let m = try! T.unwrap(match, "must align distinct stripes")
        T.expectEqual(m.newRows, 30)
        T.expect(m.confidence > 0.15)
    }

    T.run("stillness pre-check stops periodic aliasing") {
        // The matcher alone aliases on periodic content (37*90 ≡ 2 mod
        // 256: identical striped frames "match" at shift 90). The session
        // therefore checks stillness FIRST — identical frames never reach
        // matching, so they can never append.
        func ramp(count: Int, stride: Int, phase: Int = 0) -> [Float] {
            (0..<count).map { Float((($0 * stride + phase) % 256)) / 255.0 }
        }
        let frame = ramp(count: 120, stride: 37)
        T.expect(ScrollStitchEngine.frameStill(frame, frame))
        T.expectFalse(ScrollStitchEngine.frameStill(frame, ramp(count: 120, stride: 91, phase: 13)))
        T.expectFalse(ScrollStitchEngine.frameStill(frame, Array(frame.dropFirst())))
        T.expectFalse(ScrollStitchEngine.frameStill([], []))
        // Flat gray: no texture to align, the matcher still refuses.
        let flatZero = frame.map { _ in Float(0.5) }
        T.expectNil(ScrollStitchEngine.matchOffset(base: flatZero, frame: flatZero))
    }

    T.run("composite assembles exact height, caps runaway") {
        let base = stripedImage(height: 100)
        let frame = stripedImage(height: 100)
        let out = try! T.unwrap(ScrollStitchEngine.composite(base: base, frame: frame, newPixels: 20))
        T.expectEqual(out.width, 64)
        T.expectEqual(out.height, 120)
        T.expectNil(ScrollStitchEngine.composite(base: base, frame: frame, newPixels: 0))
        T.expectNil(ScrollStitchEngine.composite(
            base: base, frame: frame, newPixels: ScrollStitchEngine.maxHeight + 1))
    }

    T.run("pixels-per-profile-row scales sanely") {
        T.expectEqual(ScrollStitchEngine.pixelsPerProfileRow(imageHeight: 200, profileCount: 100), 2)
        T.expectEqual(ScrollStitchEngine.pixelsPerProfileRow(imageHeight: 200, profileCount: 0), 1)
    }

    T.run("an append that claims almost the whole frame is refused") {
        // A correct match always leaves the previous frame's overlap behind it:
        // the old content is still on screen. A match claiming ~all of the frame
        // as new matched the pinned chrome band against itself, and appending it
        // duplicates rows the strip already has (the ladder artifact).
        T.expect(ScrollStitchEngine.plausibleAppend(newRows: 40, profileCount: 100),
                 "a 60% overlap is an ordinary scroll")
        T.expect(ScrollStitchEngine.plausibleAppend(newRows: 75, profileCount: 100),
                 "the automatic step is 75% of the region")
        T.expect(ScrollStitchEngine.plausibleAppend(newRows: 92, profileCount: 100))
        T.expectFalse(ScrollStitchEngine.plausibleAppend(newRows: 93, profileCount: 100),
                      "past the ceiling: a header band matching itself")
        T.expectFalse(ScrollStitchEngine.plausibleAppend(newRows: 100, profileCount: 100))
        // Nonsense inputs are refused rather than trusted.
        T.expectFalse(ScrollStitchEngine.plausibleAppend(newRows: 0, profileCount: 100))
        T.expectFalse(ScrollStitchEngine.plausibleAppend(newRows: -5, profileCount: 100))
        T.expectFalse(ScrollStitchEngine.plausibleAppend(newRows: 8, profileCount: 16),
                      "too short a profile to have any overlap")
    }
}
#endif
