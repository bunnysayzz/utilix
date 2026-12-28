import CoreGraphics
import Foundation

// MARK: - Scrolling-capture stitch engine
//
// Manual mode: the user scrolls between captures; each new frame is matched
// against the committed strip by row-luminance profiles and composited
// below the overlap. Adapted shape (not copied) from Brkgng/ScrollSnap
// (StitchingManager overlap detection) and Snapzy's guided row-match with
// confidence margins. Pure Core Graphics + Accelerate-free math (plain
// loops over tiny profiles — no vDSP dependency for 64-wide rows).
// Headless-safe, unit-tested with synthetic fixtures.
enum ScrollStitchEngine {
    /// Profile width (columns collapse to one luminance each).
    static let profileWidth = 64
    /// Max rows of overlap to search (bounds the match cost).
    static let maxSearchRows = 400
    /// Longest strip we'll assemble (memory bound; the session reads a
    /// configurable cap on top of this, see Utilities.scrollMaxHeight).
    static let maxHeight = 16000
    /// Two grabs this similar count as the same frame. Tighter than the
    /// session's stillness epsilon on purpose: this one decides whether a frame
    /// is safe to compare at all (MacShot polls until two consecutive grabs are
    /// byte-identical before it compares), while stillness decides whether the
    /// user stopped scrolling.
    static let settleEpsilon = 0.002

    /// Grayscale row profile: each row becomes its mean luminance 0...1.
    /// Downsamples to profileWidth columns first (cheap + denoise).
    /// Index 0 is the VISUAL top row (the draw is flipped once here, so
    /// every consumer reasons top-down and never about context orientation).
    static func rowProfile(_ image: CGImage, width: Int = profileWidth) -> [Float] {
        let srcW = image.width
        let srcH = image.height
        guard srcW > 0, srcH > 0, width > 0 else { return [] }
        let scale = CGFloat(width) / CGFloat(srcW)
        let dstH = max(1, Int((CGFloat(srcH) * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: width, height: dstH,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = ctx.data else { return [] }
        ctx.interpolationQuality = .medium
        ctx.translateBy(x: 0, y: CGFloat(dstH))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: dstH))
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * dstH)
        var rows: [Float] = []
        rows.reserveCapacity(dstH)
        for y in 0..<dstH {
            var sum = 0
            for x in 0..<width {
                sum += Int(bytes[y * width + x])
            }
            rows.append(Float(sum) / Float(width * 255))
        }
        return rows
    }

    struct Match {
        /// Pixels of genuinely NEW content (frame's visual tail).
        let newRows: Int
        /// 0...1 separation between best and runner-up (higher = surer).
        let confidence: Double
    }

    /// Profile rows needed to see a scroll of `pixels` image pixels. The floor
    /// used to be a flat 8 rows, which on a typical selection meant ~70-130px:
    /// anything the user scrolled more slowly than that aligned nowhere and got
    /// counted as "no movement", so slow readers lost the session (MacShot's
    /// inverse rule is to let sub-threshold shifts accumulate instead).
    static func minShiftRows(forPixels pixels: Double,
                             imageHeight: Int,
                             profileCount: Int) -> Int {
        let perRow = pixelsPerProfileRow(imageHeight: imageHeight, profileCount: profileCount)
        guard perRow > 0, pixels > 0 else { return 1 }
        return max(1, Int((pixels / perRow).rounded(.up)))
    }

    /// Scroll-down model in top-first profiles: shifting content down by S
    /// rows means frame[0..H-S) ≈ base[S..H). The winner must beat the
    /// runner-up by a margin (flat/colorless regions refuse instead of
    /// guessing). Returns nil when nothing aligns.
    /// `minShiftRows` bounds how small a scroll can be detected; the caller
    /// derives it from a pixel budget (see minShiftRows) rather than a fixed
    /// row count, so profile downsampling cannot silently raise the floor.
    static func matchOffset(base: [Float], frame: [Float],
                            minShiftRows: Int = 8,
                            maxSearchRows: Int = maxSearchRows) -> Match? {
        let h = min(base.count, frame.count)
        guard h >= 16 else { return nil }
        let maxShift = min(maxSearchRows, h - 8)
        guard maxShift >= 8 else { return nil }
        let floor = min(max(1, minShiftRows), maxShift)
        var best = (shift: 0, score: Double.greatestFiniteMagnitude)
        var runnerUp = Double.greatestFiniteMagnitude
        for shift in floor...maxShift {
            let n = h - shift
            var total = 0.0
            for i in 0..<n {
                total += abs(Double(frame[i]) - Double(base[i + shift]))
            }
            let score = total / Double(n)
            if score < best.score {
                runnerUp = best.score
                best = (shift, score)
            } else if score < runnerUp {
                runnerUp = score
            }
        }
        // Absolute quality gate (near-identical rows required) + margin.
        guard best.score < 0.08 else { return nil }
        let margin = runnerUp.isInfinite ? 1.0 : (runnerUp - best.score) / max(runnerUp, 1e-6)
        guard margin > 0.15 else { return nil }
        return Match(newRows: best.shift, confidence: min(1, margin))
    }

    /// Stillness pre-check (the session calls this BEFORE matching):
    /// near-identical frames mean no scroll happened, full stop. This is
    /// what stops periodic content from aliasing into false moves — the
    /// matcher alone can't tell "same screen" from "period repeat".
    static func frameStill(_ a: [Float], _ b: [Float], epsilon: Double = 0.01) -> Bool {
        guard !a.isEmpty, a.count == b.count else { return false }
        var total = 0.0
        for i in 0..<a.count {
            total += abs(Double(a[i]) - Double(b[i]))
        }
        return total / Double(a.count) < epsilon
    }

    /// Appends the frame's fresh tail below the committed strip.
    /// newPixels is IMAGE pixels (callers scale profile rows back up:
    /// newPx = shift * frame.height / frameProfile.count). Nil when the
    /// result would exceed maxHeight or contexts fail.
    /// `excludeRightPixels` keeps the right-most band (the scrollbar strip) out
    /// of the appended tail: the scrollbar slides on every frame, so copying it
    /// with each band is the choppy repeated-scrollbar artifact, while leaving
    /// the first frame's copy leaves one clean scrollbar at the top.
    static func composite(base: CGImage, frame: CGImage, newPixels: Int,
                          maxHeight: Int = maxHeight,
                          excludeRightPixels: Int = 0) -> CGImage? {
        guard newPixels > 0 else { return nil }
        // Normalize width (captures share a region, but backing scales can
        // drift between ticks — normalize, never assume).
        guard base.width > 0, frame.width > 0 else { return nil }
        let scale = Double(base.width) / Double(frame.width)
        let freshH = Int((Double(newPixels) * scale).rounded())
        guard freshH > 0 else { return nil }
        let outH = base.height + freshH
        guard outH <= maxHeight else { return nil }
        guard let ctx = CGContext(data: nil, width: base.width, height: outH,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        // Canvas is y-up: base occupies the top, the fresh tail the bottom.
        ctx.draw(base, in: CGRect(x: 0, y: freshH, width: base.width, height: base.height))
        // Tail = the frame's visual bottom rows = image data bottom rows
        // (source pixels, then drawn scaled into base pixels).
        let srcTakeH = max(1, Int((Double(freshH) / scale).rounded()))
        guard srcTakeH <= frame.height,
              let tail = frame.cropping(to: CGRect(
                  x: 0, y: frame.height - srcTakeH, width: frame.width, height: srcTakeH)) else {
            return nil
        }
        let rightBand = min(max(0, excludeRightPixels), base.width / 4)
        let keepW = max(1, base.width - rightBand)
        ctx.draw(tail, in: CGRect(x: 0, y: 0, width: keepW, height: freshH))
        return ctx.makeImage()
    }

    // MARK: - Chrome masks (sticky header, scrollbar)
    //
    // Two things in a real page are not part of the scrolling content: a pinned
    // header that repeats in every frame, and the scrollbar strip at the right
    // edge. MacShot's ScrollFrameAnalyzer exists for exactly these ("a pinned
    // header that must not be stitched in again with every strip", "the
    // scrollbar, which must be excluded from matching or it drags the alignment
    // with it"). These are the same rules over this engine's profiles: cheap,
    // allocation-free, and unit-testable with synthetic fixtures.

    /// Column profile: mean luminance per column, index 0 leftmost. Used to find
    /// the changing strip at the right edge.
    static func columnProfile(_ image: CGImage, height: Int = 48) -> [Float] {
        let srcW = image.width
        let srcH = image.height
        guard srcW > 0, srcH > 0, height > 0 else { return [] }
        let scale = CGFloat(height) / CGFloat(srcH)
        let dstW = max(1, Int((CGFloat(srcW) * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: dstW, height: height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = ctx.data else { return [] }
        ctx.interpolationQuality = .medium
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: dstW, height: height))
        let bytes = data.bindMemory(to: UInt8.self, capacity: dstW * height)
        var columns = [Float](repeating: 0, count: dstW)
        for x in 0..<dstW {
            var sum = 0
            for y in 0..<height {
                sum += Int(bytes[y * dstW + x])
            }
            columns[x] = Float(sum) / Float(height * 255)
        }
        return columns
    }

    /// Rows at the top that did not change between the two frames: pinned
    /// chrome. Returns 0 when nothing is frozen, and never more than
    /// `maxFraction` of the frame (a fully static frame means the user has not
    /// scrolled, which is the session's stillness case, not a mask).
    static func frozenTopRows(previous: [Float], current: [Float],
                              epsilon: Double = 0.02,
                              maxFraction: Double = 0.5) -> Int {
        let count = min(previous.count, current.count)
        guard count >= 8 else { return 0 }
        var frozen = 0
        for row in 0..<count {
            if abs(Double(previous[row]) - Double(current[row])) > epsilon { break }
            frozen += 1
        }
        return min(frozen, Int(Double(count) * maxFraction))
    }

    /// Contiguous columns at the right edge that changed between the frames:
    /// the scrollbar strip. Stops at the inner edge of the changing band
    /// (MacShot's rule) and never claims more than `maxFraction` of the width.
    static func changingRightColumns(previous: [Float], current: [Float],
                                     epsilon: Double = 0.02,
                                     maxFraction: Double = 0.25) -> Int {
        let count = min(previous.count, current.count)
        guard count >= 8 else { return 0 }
        var changed = 0
        var index = count - 1
        while index >= 0 {
            if abs(Double(previous[index]) - Double(current[index])) > epsilon {
                changed += 1
                index -= 1
            } else {
                break
            }
        }
        return min(changed, Int(Double(count) * maxFraction))
    }

    /// Profile columns converted to image pixels (a mask width).
    static func pixelsForColumns(_ columns: Int, profileWidth: Int, pixelWidth: Int) -> Int {
        guard profileWidth > 0, columns > 0, pixelWidth > 0 else { return 0 }
        return max(0, min(pixelWidth / 4, columns * pixelWidth / profileWidth))
    }

    /// Profile rows back to image pixels (same scale the profile used).
    static func pixelsPerProfileRow(imageHeight: Int, profileCount: Int) -> Double {
        guard profileCount > 0 else { return 1 }
        return Double(imageHeight) / Double(profileCount)
    }

    // MARK: - Duplication guard
    //
    // A correct match always leaves the previous frame's overlap behind it: the
    // new content can never be most of the frame, because the old content is
    // still on screen. A match that claims almost the whole frame as new has
    // matched the pinned chrome band against itself, and appending it adds a
    // copy of rows the strip already has. That is the "ladder" artifact users
    // report as duplicated sections with no explanation; catching it at the
    // seam is cheaper and more honest than teaching the user to read it.

    /// Most of a match's profile that may count as new content at once.
    static let maxNewFraction = 0.92

    static func plausibleAppend(newRows: Int, profileCount: Int,
                                maxFraction: Double = maxNewFraction) -> Bool {
        // A profile too short to have an overlap at all proves nothing.
        guard profileCount > 16, newRows > 0 else { return false }
        return Double(newRows) <= Double(profileCount) * maxFraction
    }
}
