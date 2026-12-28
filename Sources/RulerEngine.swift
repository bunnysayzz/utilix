import Foundation

// MARK: - Screen Ruler engine (pure measure math)
//
// Points in, points + pixels out. The overlay appeals here for rect math,
// label copy, and magnifier crop clamping; AppKit/CGFloat screen work stays
// in RulerMeasureView. No permissions, no processes, fully unit-tested.
enum RulerEngine {
    struct Measurement: Equatable {
        let widthPt: CGFloat
        let heightPt: CGFloat
        let widthPx: Int
        let heightPx: Int
    }

    /// Axis-aligned size of the drag rect at the screen's backing scale.
    /// Negative drags normalize (dragging up-left still measures positive).
    static func measure(start: CGPoint, end: CGPoint, scale: CGFloat) -> Measurement {
        let wPt = abs(end.x - start.x)
        let hPt = abs(end.y - start.y)
        let safeScale = max(1, scale)
        return Measurement(
            widthPt: wPt, heightPt: hPt,
            widthPx: Int((wPt * safeScale).rounded()),
            heightPx: Int((hPt * safeScale).rounded()))
    }

    /// "320 × 200 pt (640 × 400 px)" — pixel suffix omitted at 1x where
    /// points ARE pixels (stating both would read as a bug).
    static func label(_ m: Measurement, scale: CGFloat) -> String {
        let wPt = Int(m.widthPt.rounded())
        let hPt = Int(m.heightPt.rounded())
        if scale <= 1 {
            return "\(wPt) × \(hPt) px"
        }
        return "\(wPt) × \(hPt) pt (\(m.widthPx) × \(m.heightPx) px)"
    }

    /// Copy text (what lands on the clipboard): the same label.
    static func copyText(_ m: Measurement, scale: CGFloat) -> String {
        label(m, scale: scale)
    }

    /// Newest-first measurement history (audit R3). Each measurement used to
    /// overwrite the last one, so measuring a second element destroyed the
    /// first with no way to re-read or re-copy it. Duplicates collapse, so
    /// re-measuring the same element does not fill the list.
    static let historyCap = 5

    static func pushing(_ label: String, into history: [String],
                        cap: Int = historyCap) -> [String] {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return history }
        var next = history.filter { $0 != trimmed }
        next.insert(trimmed, at: 0)
        if next.count > max(1, cap) { next = Array(next.prefix(max(1, cap))) }
        return next
    }

    /// Magnifier source crop around the cursor, clamped inside the screen
    /// frame. Returns nil when the screen has no area (defensive only).
    static func magnifierCrop(cursor: CGPoint, size: CGFloat,
                              in screen: CGRect) -> CGRect? {
        guard size > 0, !screen.isNull, !screen.isEmpty else { return nil }
        let half = size / 2
        var x = cursor.x - half
        var y = cursor.y - half
        x = min(max(x, screen.minX), screen.maxX - size)
        y = min(max(y, screen.minY), screen.maxY - size)
        return CGRect(x: x, y: y, width: size, height: size)
    }
}
