import CoreGraphics
import Foundation

// MARK: - GifEditEngine
// Pure GIF export math (Foundation/CoreGraphics-only). Trims and edits
// sample-time lists without re-recording (Kap trim / Gifox timeline pattern,
// math edition). The frame policy lives in ONE place:
// `min(fps * seconds, maxFrameCeiling)`, so capture, trim, crop and speed can
// never disagree about how many frames a take may hold. The old fps preset
// table that used to live here is gone: it had no caller (audit G2).

enum GifEditEngine {
    /// Default take length in seconds. The pane offers 15 and 30.
    static let defaultMaxSeconds = 15.0
    /// Hard frame ceiling for every export path (30s at 10fps). The capture
    /// fps is 12, so the ceiling is reachable only at the lower export rates,
    /// which is the point: a longer take stays affordable.
    static let maxFrameCeiling = 300
    /// Minimum crop side as a fraction of the take. Below this the export
    /// would be a sliver, not a crop, so the gesture refuses it.
    static let minCropSide = 0.1

    /// Frames for `duration` at `fps`, clamped by the ceiling. Zero for a
    /// nonsense duration or rate, callers treat that as "nothing to export".
    static func frameCount(duration: Double, fps: Double,
                           maxFrames: Int = maxFrameCeiling) -> Int {
        guard duration > 0, fps > 0, maxFrames > 0 else { return 0 }
        return min(Int((duration * fps).rounded(.down)), maxFrames)
    }

    /// Frame timestamps for a capture of `duration` seconds.
    static func sampleTimes(duration: Double, fps: Double,
                            maxFrames: Int = maxFrameCeiling) -> [Double] {
        let count = frameCount(duration: duration, fps: fps, maxFrames: maxFrames)
        guard count > 0 else { return [] }
        return (0..<count).map { Double($0) / fps }
    }

    /// Trims [0, duration] sample times to [in,out]. Nil when the range is
    /// nonsense (in >= out, out of bounds), callers keep the full take.
    /// Output frame count re-applies the ceiling (trim never exceeds it).
    static func trimSampleTimes(duration: Double, fps: Double, in start: Double, out end: Double,
                                maxFrames: Int = maxFrameCeiling) -> [Double]? {
        guard duration > 0, fps > 0, start >= 0, end > start, end <= duration + 1e-9 else { return nil }
        let step = 1.0 / fps
        // Index math (not FP accumulation): 1/10Hz grids drift by +/-1 frame
        // when summed repeatedly (2.0...4.9 came out as 31 frames).
        let eps = 1e-9
        let first = Int(ceil(start / step - eps))
        let count = min(Int(floor((end - start) / step + eps)), maxFrames)
        guard count > 0 else { return nil }
        return (0..<count).map { Double(first + $0) * step }
    }

    /// Speed edit over sampled times. 2x keeps every other frame (same frame
    /// delay, so the GIF plays faster) and 0.5x duplicates each frame (plays
    /// slower); 1x returns the list unchanged. The result is clamped by the
    /// ceiling: a clamped tail is still a valid GIF and the pane's readout
    /// shows the real frame count before the user commits.
    static func speedSampleTimes(_ times: [Double], speed: Double,
                                 maxFrames: Int = maxFrameCeiling) -> [Double]? {
        guard !times.isEmpty, speed > 0, maxFrames > 0 else { return nil }
        if abs(speed - 1.0) < 1e-9 { return Array(times.prefix(maxFrames)) }
        if speed >= 2.0 {
            let step = max(1, Int(speed.rounded()))
            let out = stride(from: 0, to: times.count, by: step).map { times[$0] }
            return Array(out.prefix(maxFrames))
        }
        let repeats = max(2, Int((1.0 / speed).rounded()))
        var out: [Double] = []
        out.reserveCapacity(min(times.count * repeats, maxFrames))
        for t in times {
            for _ in 0..<repeats {
                out.append(t)
                if out.count >= maxFrames { return out }
            }
        }
        return out
    }

    // MARK: - Crop

    /// Normalized crop rect (0...1 fractions of the take). Origin is top-left,
    /// matching the preview gesture and `CGImage.cropping(to:)`.
    struct CropRect: Equatable {
        var x, y, width, height: Double

        /// Big enough to be a crop, and inside the take.
        var isValid: Bool {
            width >= GifEditEngine.minCropSide && height >= GifEditEngine.minCropSide
                && x >= -1e-9 && y >= -1e-9
                && x + width <= 1.0 + 1e-9 && y + height <= 1.0 + 1e-9
        }

        /// Clamped into range, shifting rather than squashing when the rect
        /// pokes out of the take.
        func clamped() -> CropRect {
            let w = min(max(width, 0), 1)
            let h = min(max(height, 0), 1)
            return CropRect(x: min(max(x, 0), 1 - w),
                            y: min(max(y, 0), 1 - h),
                            width: w, height: h)
        }

        /// Pixel rect for a frame of `size`. Nil when the crop is unusable or
        /// the frame is too small to hold it; callers must fail the export
        /// rather than silently write uncropped frames.
        func pixelRect(in size: CGSize) -> CGRect? {
            guard isValid, size.width >= 1, size.height >= 1 else { return nil }
            let rect = CGRect(x: x * size.width, y: y * size.height,
                              width: width * size.width, height: height * size.height).integral
            guard rect.width >= 8, rect.height >= 8,
                  rect.maxX <= size.width, rect.maxY <= size.height else { return nil }
            return rect
        }
    }

    /// Builds a crop from a drag rect (normalized, whatever the gesture unit).
    /// Nil when the drag is too small to be a crop.
    static func cropRect(from rect: CGRect) -> CropRect? {
        let clamped = CropRect(x: rect.minX, y: rect.minY,
                               width: rect.width, height: rect.height).clamped()
        return clamped.isValid ? clamped : nil
    }

    // MARK: - Size estimate

    /// Rough size estimate (bytes) for an export: frames x pixels x
    /// bytes-per-pixel heuristic (0.35bpp measured-ish for UI GIFs), labeled
    /// "~" in UI, never exact. Feeds the pane's before-you-record ceiling and
    /// the editor's live estimate.
    static func estimatedBytes(frames: Int, width: Int, height: Int) -> Int {
        max(1, Int(Double(frames * width * height) * 0.35 / 8))
    }

    /// Same estimate for a take whose aspect is known (height from width).
    static func estimatedBytes(frames: Int, width: Int, aspect: Double) -> Int {
        estimatedBytes(frames: frames, width: width,
                       height: max(1, Int((Double(width) * aspect).rounded())))
    }

    /// Human form for the estimates above ("~1.2MB" / "~340KB").
    static func sizeText(_ bytes: Int) -> String {
        if bytes >= 1024 * 1024 { return "~\\(bytes / 1024 / 1024)MB" }
        return "~\\(max(1, bytes / 1024))KB"
    }
}
