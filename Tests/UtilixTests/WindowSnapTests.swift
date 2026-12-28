import Foundation
import CoreGraphics
#if DEBUG
@testable import UtilixCore

// Window-snap rect math + screen pick + catalog integrity. AX/Carbon/NSScreen
// stay out (headless); the apply path is build + manual-eyeball verified.
func runWindowSnapTests() {

    let vf = CGRect(x: 0, y: 0, width: 1200, height: 800)
    let win = CGRect(x: 100, y: 100, width: 400, height: 300)

    T.run("halves split the frame, right/bottom anchor to the far edge") {
        T.expectEqual(WindowSnapMath.rect(for: .leftHalf, in: vf, window: win),
                      CGRect(x: 0, y: 0, width: 600, height: 800))
        T.expectEqual(WindowSnapMath.rect(for: .rightHalf, in: vf, window: win),
                      CGRect(x: 600, y: 0, width: 600, height: 800))
        T.expectEqual(WindowSnapMath.rect(for: .topHalf, in: vf, window: win),
                      CGRect(x: 0, y: 400, width: 1200, height: 400))
        T.expectEqual(WindowSnapMath.rect(for: .bottomHalf, in: vf, window: win),
                      CGRect(x: 0, y: 0, width: 1200, height: 400))
    }

    T.run("odd widths floor without gaps or overlap") {
        let odd = CGRect(x: 0, y: 0, width: 1001, height: 800)
        let left = WindowSnapMath.rect(for: .leftHalf, in: odd, window: win)!
        let right = WindowSnapMath.rect(for: .rightHalf, in: odd, window: win)!
        T.expectEqual(left.width, 500)
        T.expectEqual(right.minX, 501)
        T.expectEqual(right.maxX, 1001)
    }

    T.run("thirds tile the full width, corners match quadrants") {
        let f = WindowSnapMath.rect(for: .firstThird, in: vf, window: win)!
        let c = WindowSnapMath.rect(for: .centerThird, in: vf, window: win)!
        let l = WindowSnapMath.rect(for: .lastThird, in: vf, window: win)!
        T.expectEqual(f.minX, 0)
        T.expectEqual(l.maxX, 1200)
        T.expectEqual(c.minX, 400)
        T.expect(f.maxX == c.minX && c.maxX == l.minX, "thirds tile edge-to-edge")
        let tl = WindowSnapMath.rect(for: .topLeft, in: vf, window: win)!
        T.expectEqual(tl, CGRect(x: 0, y: 400, width: 600, height: 400))
    }

    T.run("sixths and top/bottom thirds tile without overlap on odd sizes") {
        let odd = CGRect(x: 0, y: 0, width: 1001, height: 803)
        let tl = WindowSnapMath.rect(for: .topLeftSixth, in: odd, window: win)!
        let tr = WindowSnapMath.rect(for: .topRightSixth, in: odd, window: win)!
        let bl = WindowSnapMath.rect(for: .bottomLeftSixth, in: odd, window: win)!
        let br = WindowSnapMath.rect(for: .bottomRightSixth, in: odd, window: win)!
        let sixths = [tl, tr, bl, br]
        for rect in sixths {
            T.expect(odd.contains(rect), "\(rect) stays inside the frame")
        }
        for i in 0..<sixths.count {
            for j in (i + 1)..<sixths.count {
                T.expect(sixths[i].intersection(sixths[j]).isNull,
                         "sixths \(i) and \(j) overlap")
            }
        }
        // Left column starts at the edge, right column ends on it.
        T.expectEqual(tl.minX, odd.minX)
        T.expectEqual(tr.maxX, odd.maxX)
        T.expectEqual(bl.minY, odd.minY)
        T.expectEqual(tl.maxY, odd.maxY)
        T.expectEqual(tl.width, 333)
        // Top/bottom thirds: full width, no overlap, anchored to the edges.
        let top = WindowSnapMath.rect(for: .topThird, in: odd, window: win)!
        let bottom = WindowSnapMath.rect(for: .bottomThird, in: odd, window: win)!
        T.expectEqual(top.width, odd.width)
        T.expectEqual(bottom.minY, odd.minY)
        T.expectEqual(top.maxY, odd.maxY)
        T.expect(top.intersection(bottom).isNull, "thirds never overlap")
        T.expect(top.minY >= bottom.maxY, "top third sits above the bottom one")
    }

    T.run("move actions keep the size and park the named edge") {
        // Left/right/top/bottom in AppKit coordinates: y up, the top edge
        // is the far one. Size must survive every move untouched.
        T.expectEqual(WindowSnapMath.rect(for: .moveLeft, in: vf, window: win),
                      CGRect(x: 0, y: 100, width: 400, height: 300))
        T.expectEqual(WindowSnapMath.rect(for: .moveRight, in: vf, window: win),
                      CGRect(x: 800, y: 100, width: 400, height: 300))
        T.expectEqual(WindowSnapMath.rect(for: .moveUp, in: vf, window: win),
                      CGRect(x: 100, y: 500, width: 400, height: 300))
        T.expectEqual(WindowSnapMath.rect(for: .moveDown, in: vf, window: win),
                      CGRect(x: 100, y: 0, width: 400, height: 300))
        // A window off the frame comes back reachable, still its own size.
        let stray = CGRect(x: 1500, y: 900, width: 500, height: 400)
        let pulled = WindowSnapMath.rect(for: .moveLeft, in: vf, window: stray)!
        T.expectEqual(pulled.minX, vf.minX)
        T.expectEqual(pulled.width, 500)
        T.expectEqual(pulled.maxY, vf.maxY, "free axis clamps back into the frame")
        // Oversized windows: size stays, the named edge still lands.
        let big = CGRect(x: 0, y: 0, width: 2000, height: 900)
        let up = WindowSnapMath.rect(for: .moveUp, in: vf, window: big)!
        T.expectEqual(up.size, big.size)
        T.expectEqual(up.maxY, vf.maxY, "top edge parks on the visible top")
        // Idempotent: moving an already-flush window changes nothing.
        let flush = WindowSnapMath.rect(for: .moveLeft, in: vf, window: win)!
        T.expectEqual(WindowSnapMath.rect(for: .moveLeft, in: vf, window: flush), flush)
    }

    T.run("spacing 0 is the shipped math, spacing insets tiled rects only") {
        // The acceptance rule: default spacing returns byte-identical rects.
        for action in SnapAction.allCases {
            T.expectEqual(WindowSnapMath.rect(for: action, in: vf, window: win, spacing: 0),
                          WindowSnapMath.rect(for: action, in: vf, window: win),
                          "\(action) moved at spacing 0")
        }
        // 8pt spacing: every tiled edge is 8pt in, so neighbours end up 16 apart.
        let left = WindowSnapMath.rect(for: .leftHalf, in: vf, window: win, spacing: 8)!
        let right = WindowSnapMath.rect(for: .rightHalf, in: vf, window: win, spacing: 8)!
        T.expectEqual(left, CGRect(x: 8, y: 8, width: 584, height: 784))
        T.expectEqual(left.maxX + 16, right.minX)
        T.expectEqual(WindowSnapMath.rect(for: .maximize, in: vf, window: win, spacing: 8),
                      vf.insetBy(dx: 8, dy: 8))
        T.expectEqual(WindowSnapMath.rect(for: .topLeftSixth, in: vf, window: win, spacing: 8),
                      CGRect(x: 8, y: 408, width: 384, height: 384))
        // Almost-maximize keeps its 12pt chrome margin and adds the spacing.
        T.expectEqual(WindowSnapMath.rect(for: .almostMaximize, in: vf, window: win, spacing: 8),
                      vf.insetBy(dx: 20, dy: 20))
        // Size-keeping actions ignore spacing: a move never resizes, a
        // centering never shrinks.
        for action in [SnapAction.center, .larger, .smaller, .moveLeft, .moveRight, .moveUp, .moveDown] {
            T.expectEqual(WindowSnapMath.rect(for: action, in: vf, window: win, spacing: 16),
                          WindowSnapMath.rect(for: action, in: vf, window: win),
                          "\(action) took the spacing by mistake")
        }
    }

    T.run("spacing round-trips through defaults and clamps to the options") {
        let before = UserDefaults.standard.object(forKey: WindowSnapManager.snapSpacingKey) as? Double
        UserDefaults.standard.removeObject(forKey: WindowSnapManager.snapSpacingKey)
        let m = WindowSnapManager()
        T.expectEqual(m.snapSpacing, 0, "flush is the default")
        m.setSnapSpacing(8)
        T.expectEqual(m.snapSpacing, 8)
        T.expectEqual(WindowSnapManager().snapSpacing, 8, "a new manager reads it back")
        m.setSnapSpacing(7)
        T.expectEqual(m.snapSpacing, 0, "only the offered options are accepted")
        T.expectEqual(WindowSnapManager.clampedSpacing(16), 16)
        T.expectEqual(WindowSnapManager.clampedSpacing(-4), 0)
        T.expectEqual(WindowSnapManager.clampedSpacing(0.5), 0)
        // Restore: tests must not flip user prefs.
        if let before {
            UserDefaults.standard.set(before, forKey: WindowSnapManager.snapSpacingKey)
        } else {
            UserDefaults.standard.removeObject(forKey: WindowSnapManager.snapSpacingKey)
        }
    }

    T.run("the new actions ship without keys") {
        // 19 that shipped + sixths/thirds/moves: the catalog doubles as the
        // pane and automation surface, so a stray case cannot hide.
        T.expectEqual(SnapAction.allCases.count, 29)
        for action in [SnapAction.topLeftSixth, .topRightSixth, .bottomLeftSixth, .bottomRightSixth,
                       .topThird, .bottomThird, .moveLeft, .moveRight, .moveUp, .moveDown] {
            T.expectNil(action.carbonKey, "\(action) must not ship a key")
            T.expectNil(action.carbonID, "\(action) must not claim a Carbon id")
            T.expectFalse(action.title.isEmpty)
        }
    }

    T.run("maximize fills, center keeps size and centers") {
        T.expectEqual(WindowSnapMath.rect(for: .maximize, in: vf, window: win), vf)
        T.expectEqual(WindowSnapMath.rect(for: .center, in: vf, window: win),
                      CGRect(x: 400, y: 250, width: 400, height: 300))
        // Oversized windows clamp to the frame instead of centering off-edge.
        let big = CGRect(x: 0, y: 0, width: 2000, height: 2000)
        T.expectEqual(WindowSnapMath.rect(for: .center, in: vf, window: big), vf)
    }

    T.run("restore and display-cycle are manager-owned, not pure math") {
        T.expectNil(WindowSnapMath.rect(for: .restore, in: vf, window: win))
        T.expectNil(WindowSnapMath.rect(for: .nextDisplay, in: vf, window: win))
        T.expectNil(WindowSnapMath.rect(for: .previousDisplay, in: vf, window: win))
    }

    T.run("screen pick takes the largest area, ties go first") {
        let left = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let right = CGRect(x: 1200, y: 0, width: 1200, height: 800)
        T.expectEqual(WindowSnapMath.screenContaining(CGRect(x: 100, y: 100, width: 200, height: 200),
                                                      screens: [left, right]), 0)
        T.expectEqual(WindowSnapMath.screenContaining(CGRect(x: 1300, y: 100, width: 200, height: 200),
                                                      screens: [left, right]), 1)
        T.expectEqual(WindowSnapMath.screenContaining(CGRect(x: 1100, y: 100, width: 200, height: 200),
                                                      screens: [left, right]), 0)
        T.expectEqual(WindowSnapMath.screenContaining(win, screens: []), 0)
    }

    T.run("hotkey subset has unique ids and Arrow/Return/Delete codes") {
        let hot = SnapAction.allCases.compactMap { $0.carbonKey != nil ? $0 : nil }
        T.expectEqual(hot.count, 11)
        let ids = hot.compactMap(\.carbonID)
        T.expectEqual(Set(ids).count, 11)
        for id in ids {
            T.expectEqual(SnapAction.fromCarbonID(id)?.carbonID, id)
        }
        T.expectNil(SnapAction.fromCarbonID(99))
        T.expect(SnapAction.firstThird.carbonKey != nil, "thirds have hotkeys")
        T.expect(SnapAction.nextDisplay.carbonKey != nil, "display-cycle has a hotkey")
        T.expectNil(SnapAction.center.carbonKey, "center stays pane-only")
    }

    T.run("repeat-press cycles the thirds ring") {
        T.expectEqual(WindowSnapManager.cycled(.firstThird, after: .firstThird), .centerThird)
        T.expectEqual(WindowSnapManager.cycled(.centerThird, after: .centerThird), .lastThird)
        T.expectEqual(WindowSnapManager.cycled(.lastThird, after: .lastThird), .firstThird)
        T.expectEqual(WindowSnapManager.cycled(.firstThird, after: .leftHalf), .firstThird)
        T.expectEqual(WindowSnapManager.cycled(.leftHalf, after: .leftHalf), .leftHalf)
        T.expectEqual(WindowSnapManager.cycled(.maximize, after: .maximize), .almostMaximize)
        T.expectEqual(WindowSnapManager.cycled(.almostMaximize, after: .almostMaximize), .maximize)
    }

    T.run("catalog carries the new utility exactly once") {
        let ids = UtilitySection.displayOrder.map(\.paletteUtilityID)
        T.expectEqual(ids.filter { $0 == "window_snap" }.count, 1)
        T.expectEqual(Set(ids).count, ids.count)
        T.expect(UtilitySection.windowSnap.searchKeywords.contains("tile"))
    }

    T.run("refusals explain themselves in one line each") {
        for refusal in [SnapRefusal.noPermission, .noWindow, .needsTwoDisplays, .fullscreen, .minimized, .fixedSize] {
            T.expect(!refusal.rawValue.isEmpty)
            T.expect(refusal.rawValue.count < 100, "\(refusal) fits inline UI")
        }
        // Single-display Next/Previous names the real problem (B4), never
        // the generic no-window line.
        T.expect(SnapRefusal.needsTwoDisplays.rawValue.contains("second display"))
        T.expect(SnapRefusal.needsTwoDisplays != SnapRefusal.noWindow)
    }

    T.run("carbon ids 10-20 all dispatch, outside none") {
        // The AppDelegate dispatcher used to stop at 15: thirds/display
        // keys registered yet never fired. fromCarbonID covers the full
        // registered range; the dispatcher mirrors it (see AppDelegate).
        for id in 10...20 {
            T.expect(SnapAction.fromCarbonID(id) != nil, "id \(id) resolves")
        }
        T.expectNil(SnapAction.fromCarbonID(9))
        T.expectNil(SnapAction.fromCarbonID(21))
    }

    T.run("automation URL round-trips, refuses guesses") {
        for action in SnapAction.allCases {
            guard let url = SnapLayoutEngine.automationURL(for: action) else {
                T.expect(false, "\(action) builds a URL")
                continue
            }
            T.expectEqual(SnapLayoutEngine.parseAutomationURL(url), action)
        }
        // Case-insensitive scheme/host (AppDelegate lowercases first).
        T.expectEqual(SnapLayoutEngine.parseAutomationURL(URL(string: "UTILIX://SNAP?action=leftHalf")!), .leftHalf)
        // Unknown actions refuse, never guess.
        T.expect(SnapLayoutEngine.parseAutomationURL(URL(string: "utilix://snap?action=doEverything")!) == nil)
        T.expect(SnapLayoutEngine.parseAutomationURL(URL(string: "utilix://snap")!) == nil)
        T.expect(SnapLayoutEngine.parseAutomationURL(URL(string: "utilix://open?pane=clipboard")!) == nil)
    }

    T.run("drag arms past 60pt, clicks never highlight") {
        let start = CGPoint(x: 100, y: 100)
        T.expectFalse(WindowSnapManager.dragArmed(from: start, to: CGPoint(x: 110, y: 105)))
        T.expect(WindowSnapManager.dragArmed(from: start, to: CGPoint(x: 200, y: 100)))
        T.expectFalse(WindowSnapManager.dragArmed(from: start, to: start))
    }

    T.run("drag points convert from CG to AppKit, so edges are not mirrored") {
        // Tap events carry CG coordinates (top-left of the primary display);
        // NSScreen frames and the mouse-down origin are AppKit (bottom-left).
        // The tap used to feed its points straight into zone math, which
        // mirrored the vertical axis: a drag near the physical TOP previewed
        // the BOTTOM zone, and the 60pt arm gate compared points from two
        // different spaces, so it armed almost anywhere. That mix is what
        // made the red preview show up at the wrong edge on tiny drags.
        let mainHeight: CGFloat = 805
        let vf = CGRect(x: 0, y: 0, width: 1000, height: 780)
        // Physical top-left, just below the menu bar: CG y=25 -> AppKit 780.
        let topLeft = WindowSnapManager.appKitPoint(fromCG: CGPoint(x: 5, y: 25),
                                                    mainHeight: mainHeight)
        T.expectEqual(topLeft.y, 780, "25pt below the physical top is the frame's top in AppKit")
        T.expect(SnapLayoutEngine.zone(at: topLeft, in: vf) == .topLeft,
                 "a drag to the top-left must preview the top-left zone")
        // Physical bottom edge.
        let bottom = WindowSnapManager.appKitPoint(fromCG: CGPoint(x: 500, y: 805),
                                                   mainHeight: mainHeight)
        T.expect(SnapLayoutEngine.zone(at: bottom, in: vf) == .bottomThirds,
                 "a drag to the bottom edge must preview the bottom zone")
    }

    T.run("only a drag that moves its window gets the landing preview") {
        // The gate that keeps text selections, file drags, sliders and canvas
        // pans from painting the red snap preview (and from arming a snap on
        // release): the window the press landed on must MOVE with the drag.
        let win = CGRect(x: 100, y: 100, width: 600, height: 400)
        T.expectFalse(WindowSnapManager.windowDragMoved(from: win, to: win),
                      "a drag that leaves its window in place is not a window drag")
        T.expectFalse(WindowSnapManager.windowDragMoved(from: win,
                                                        to: win.offsetBy(dx: 2, dy: -2)),
                      "2pt of AX jitter must not count")
        T.expect(WindowSnapManager.windowDragMoved(from: win,
                                                   to: win.offsetBy(dx: 4, dy: 0)),
                 "a real move counts, horizontally")
        T.expect(WindowSnapManager.windowDragMoved(from: win,
                                                   to: win.offsetBy(dx: 0, dy: -120)),
                 "a real move counts, vertically")
        var resized = win
        resized.size = CGSize(width: 800, height: 400)
        T.expectFalse(WindowSnapManager.windowDragMoved(from: win, to: resized),
                      "a resize that keeps the origin is not a window being moved")
    }

    T.run("custom zones codable round-trip") {
        let zone = SnapCustomZone(name: "Chat",
                                  rect: SnapLayoutEngine.CustomRect(x: 0, y: 0, width: 0.3, height: 1))
        guard let data = try? JSONEncoder().encode([zone]),
              let back = try? JSONDecoder().decode([SnapCustomZone].self, from: data) else {
            T.expect(false, "zones survive JSON")
            return
        }
        T.expectEqual(back, [zone])
    }

    T.run("tap start/stop balances, managers dealloc cleanly") {
        // Regression for the EXC_BAD_ACCESS in startDragTap's callback
        // (unretained self + no deinit teardown): an over-release or a
        // leaked tap crashes here deterministically, a dangling callback
        // needs a real mouse event, which the weak owner box now drops.
        let m = WindowSnapManager()
        m.startDragTap()
        m.stopDragTap()
        m.startDragTap()
        m.stopDragTap()
        for _ in 0..<10 {
            _ = WindowSnapManager()
        }
        T.expect(true, "alloc/dealloc cycles with taps installed don't crash")
    }
}
#endif
