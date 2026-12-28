import Foundation
#if DEBUG
@testable import UtilixCore

// Screen Ruler engine: rect math, labels, magnifier crop clamping. The
// overlay/window work is AppKit (runtime-verified); what is pinned here is
// every number the overlay displays.
func runRulerTests() {

    T.run("measurement history keeps the newest, drops repeats, caps out") {
        // Audit R3: each measurement used to overwrite the last one.
        var history: [String] = []
        history = RulerEngine.pushing("10 × 10 pt", into: history)
        history = RulerEngine.pushing("20 × 20 pt", into: history)
        T.expectEqual(history, ["20 × 20 pt", "10 × 10 pt"])
        history = RulerEngine.pushing("10 × 10 pt", into: history)
        T.expectEqual(history, ["10 × 10 pt", "20 × 20 pt"])
        history = RulerEngine.pushing("   ", into: history)
        T.expectEqual(history.count, 2, "a blank label is not a measurement")
        for i in 0..<8 { history = RulerEngine.pushing("m\(i)", into: history) }
        T.expectEqual(history.count, RulerEngine.historyCap)
        T.expectEqual(history.first, "m7")
    }


    T.run("measure normalizes drags, scales to pixels") {
        let m = RulerEngine.measure(start: CGPoint(x: 10, y: 10),
                                    end: CGPoint(x: 330, y: 210), scale: 2)
        T.expectEqual(m.widthPt, 320)
        T.expectEqual(m.heightPt, 200)
        T.expectEqual(m.widthPx, 640)
        T.expectEqual(m.heightPx, 400)
        // Up-left drag measures positive too.
        let rev = RulerEngine.measure(start: CGPoint(x: 330, y: 210),
                                      end: CGPoint(x: 10, y: 10), scale: 2)
        T.expectEqual(rev, m)
        // Degenerate scale never divides by zero.
        let flat = RulerEngine.measure(start: CGPoint(x: 0, y: 0),
                                       end: CGPoint(x: 10, y: 10), scale: 0)
        T.expectEqual(flat.widthPx, 10)
    }

    T.run("labels read naturally, 1x omits the pixel echo") {
        let m = RulerEngine.Measurement(widthPt: 320, heightPt: 200, widthPx: 640, heightPx: 400)
        T.expectEqual(RulerEngine.label(m, scale: 2), "320 × 200 pt (640 × 400 px)")
        T.expectEqual(RulerEngine.label(m, scale: 1), "320 × 200 px")
        T.expectEqual(RulerEngine.copyText(m, scale: 2), RulerEngine.label(m, scale: 2))
    }

    T.run("magnifier crop clamps inside the screen") {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let mid = RulerEngine.magnifierCrop(cursor: CGPoint(x: 500, y: 500), size: 48, in: screen)
        T.expectEqual(mid, CGRect(x: 476, y: 476, width: 48, height: 48))
        // Corner cursor clamps instead of spilling off-screen.
        let corner = try! T.unwrap(RulerEngine.magnifierCrop(cursor: CGPoint(x: 5, y: 5), size: 48, in: screen))
        T.expect(corner.minX >= 0 && corner.minY >= 0)
        T.expectEqual(corner.width, 48)
        T.expectNil(RulerEngine.magnifierCrop(cursor: CGPoint(x: 5, y: 5), size: 0, in: screen))
        T.expectNil(RulerEngine.magnifierCrop(cursor: CGPoint(x: 5, y: 5), size: 48, in: .null))
    }

    T.run("ruler catalog entries are wired") {
        T.expectEqual(UtilitySection.screenRuler.displayName, "Screen Ruler")
        T.expectEqual(UtilitySection.screenRuler.symbolName, "ruler")
        T.expectEqual(UtilitySection.screenRuler.paletteUtilityID, "screen_ruler")
        T.expect(UtilitySection.screenRuler.searchKeywords.contains("measure"))
        let ids = UtilitySection.displayOrder.map(\.paletteUtilityID)
        T.expectEqual(ids.filter { $0 == "screen_ruler" }.count, 1)
        T.expectEqual(Set(ids).count, ids.count)
    }
}
#endif
