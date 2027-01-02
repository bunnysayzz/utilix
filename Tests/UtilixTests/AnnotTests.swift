import AppKit
import Carbon.HIToolbox
import Foundation
import SwiftUI
#if DEBUG
@testable import UtilixCore

// Screenshot annotation engine: normalized geometry, crop math, render
// smoke. The editor window/panels are AppKit (runtime-verified); what is
// pinned here is every number the canvas computes.
func runAnnotTests() {

    func blankBase(width: Int = 64, height: Int = 48) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height,
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    T.run("normalized rects reject clicks, keep drags") {
        T.expectNil(AnnotShape.normalizedRect(CGRect(x: 10, y: 10, width: 0, height: 0),
                                              in: CGSize(width: 100, height: 100)))
        let rect = try! T.unwrap(AnnotShape.normalizedRect(
            CGRect(x: 10, y: 10, width: 20, height: 20), in: CGSize(width: 100, height: 100)))
        T.expectEqual(rect, CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2))
        // Denormalize round-trips.
        T.expectEqual(AnnotShape.denormalizedRect(rect, in: CGSize(width: 100, height: 100)),
                      CGRect(x: 10, y: 10, width: 20, height: 20))
        T.expectNil(AnnotShape.normalizedRect(CGRect(x: 0, y: 0, width: 5, height: 5),
                                              in: CGSize(width: 0, height: 0)))
    }

    T.run("render draws every shape without crashing") {
        let base = blankBase()
        let shapes: [AnnotShape] = [
            .arrow(from: CGPoint(x: 0.1, y: 0.1), to: CGPoint(x: 0.9, y: 0.9), width: 4),
            .line(from: CGPoint(x: 0.1, y: 0.9), to: CGPoint(x: 0.9, y: 0.1), width: 4),
            .box(rect: CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3), width: 3),
            .ellipse(rect: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.3), width: 3),
            .highlight(rect: CGRect(x: 0.3, y: 0.3, width: 0.3, height: 0.2)),
            .text(at: CGPoint(x: 0.5, y: 0.5), string: "hi", size: 20),
            .stepNumber(at: CGPoint(x: 0.25, y: 0.25), index: 1),
            .blur(rect: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)),
        ]
        let out = try! T.unwrap(AnnotEngine.render(base: base, shapes: shapes))
        T.expectEqual(out.width, 64)
        T.expectEqual(out.height, 48)
        // Empty shape list renders the base untouched.
        let plain = try! T.unwrap(AnnotEngine.render(base: base, shapes: []))
        T.expectEqual(plain.width, 64)
    }

    T.run("crop math is exact, slivers refuse") {
        let base = blankBase()
        let cropped = try! T.unwrap(AnnotEngine.crop(
            base: base, to: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)))
        T.expectEqual(cropped.width, 32)
        T.expectEqual(cropped.height, 24)
        T.expectNil(AnnotEngine.crop(base: base, to: CGRect(x: 0, y: 0, width: 0.001, height: 0.001)))
    }

    T.run("screenshot catalog entries are wired") {
        T.expectEqual(UtilitySection.screenshot.displayName, "Screenshot")
        T.expectEqual(UtilitySection.screenshot.symbolName, "camera.viewfinder")
        T.expectEqual(UtilitySection.screenshot.paletteUtilityID, "screenshot")
        T.expect(UtilitySection.screenshot.searchKeywords.contains("annotate"))
        let ids = UtilitySection.displayOrder.map(\.paletteUtilityID)
        T.expectEqual(ids.filter { $0 == "screenshot" }.count, 1)
        T.expectEqual(Set(ids).count, ids.count)
    }
    T.run("region encode/decode round-trips, garbage refuses") {
        let rect = CGRect(x: 10, y: 20, width: 300, height: 200)
        let encoded = Utilities.encodeRegion(rect: rect, displayID: 42)
        let decoded = try! T.unwrap(Utilities.decodeRegion(encoded))
        T.expectEqual(decoded.rect, rect)
        T.expectEqual(decoded.displayID, CGDirectDisplayID(42))
        T.expectNil(Utilities.decodeRegion([0, 0, 10, 10]))
        T.expectNil(Utilities.decodeRegion([0, 0, 10, 10, -1]))
        T.expectNil(Utilities.decodeRegion([0, 0, 5, 5, 1]), "sliver rect refuses")
        T.expectNil(Utilities.decodeRegion([]))
    }

    T.run("capture commands registered once with distinct ids") {
        let commands = PaletteCommand.allCommands(from: Utilities())
        for id in ["capture_region", "capture_window", "capture_full",
                   "scroll_capture", "annotate_last", "copy_last_shot"] {
            T.expectEqual(commands.filter { $0.id == id }.count, 1, "\(id) registered exactly once")
        }
        T.expectEqual(Set(commands.map(\.id)).count, commands.count, "command ids stay unique")
    }

    T.run("copy-last with no shot fails honestly") {
        // Fresh engine has no image: false, and the pasteboard is never
        // touched on the false path (nothing to paste).
        T.expectFalse(Utilities().copyLastScreenshot())
    }

    T.run("screenshot defaults are conservative and round-trip") {
        let suite = UserDefaults(suiteName: "UtilixTestShotDefaults")!
        suite.removePersistentDomain(forName: "UtilixTestShotDefaults")
        // Editor on, copy-only default, arrow first tool. (The destination
        // folder has its own suite of tests: ScreenshotDestinationTests.)
        T.expectEqual(Utilities.screenshotSaveAction(defaults: suite), .copy)
        T.expect(Utilities.screenshotEditorOnCapture(defaults: suite))
        suite.set("both", forKey: Utilities.screenshotSaveActionKey)
        suite.set(false, forKey: Utilities.screenshotEditorOnCaptureKey)
        suite.set("blur", forKey: Utilities.screenshotDefaultToolKey)
        T.expectEqual(Utilities.screenshotSaveAction(defaults: suite), .both)
        T.expectFalse(Utilities.screenshotEditorOnCapture(defaults: suite))
        T.expectEqual(Utilities.screenshotDefaultTool(defaults: suite), .blur)
        // Garbage values fall back, never crash the pane bindings.
        suite.set("nonsense", forKey: Utilities.screenshotSaveActionKey)
        suite.set("nonsense", forKey: Utilities.screenshotDefaultToolKey)
        T.expectEqual(Utilities.screenshotSaveAction(defaults: suite), .copy)
        T.expectEqual(Utilities.screenshotDefaultTool(), .arrow)
        // Filename shape: no colons, sorts chronologically.
        let name = Utilities.screenshotFileName(now: Date(timeIntervalSince1970: 0))
        T.expect(name.hasPrefix("Screenshot 1970-01-01 at "), "shape: \(name)")
        T.expect(name.hasSuffix(".png"))
        T.expectFalse(name.contains(":"))
        suite.removePersistentDomain(forName: "UtilixTestShotDefaults")
    }

    T.run("screenshot hotkey ships armed, and stays registered in lists") {
        // Armed by default now (audit/13-dynamic-shortcuts.md, X3): macOS owns
        // ⇧⌘3/4/5 and ⌃⌥S never shadows them, and the row names the collision.
        // Checked against the registry definition rather than this process's
        // store, which other suites write overrides into.
        let definition = ShortcutRegistry.definitions(utilities: Utilities())
            .first { $0.id == ShortcutRegistry.screenshotID }
        T.expectEqual(definition?.defaultCombo?.keyCode, Int(kVK_ANSI_S))
        T.expectEqual(definition?.defaultCombo?.modifiers, UInt32(controlKey | optionKey))
        T.expect(PersistenceService.userDefaultsAllowlist.contains("screenshotShortcutEnabled"))
        T.expect(PersistenceService.resettableEphemeralKeys.contains("screenshotShortcutEnabled"))
        // Palette warns before eating the combo (snap-family precedent).
        T.expect(PaletteHotkey.reservedConflict(keyCode: 1, modifiers: 4096 | 2048) != nil,
                 "⌃⌥S must warn")
    }

    // MARK: Editor canvas geometry (zoom, selection, moving)

    T.run("fit keeps the aspect ratio and centers the image") {
        let wide = AnnotEngine.fitRect(imageSize: CGSize(width: 1000, height: 500),
                                       in: CGRect(x: 0, y: 0, width: 500, height: 500))
        T.expectEqual(wide, CGRect(x: 0, y: 125, width: 500, height: 250))
        let tall = AnnotEngine.fitRect(imageSize: CGSize(width: 1000, height: 500),
                                       in: CGRect(x: 0, y: 0, width: 200, height: 400))
        T.expectEqual(tall, CGRect(x: 0, y: 150, width: 200, height: 100))
        // Nothing to fit: zero rather than a division by zero.
        T.expectEqual(AnnotEngine.fitRect(imageSize: .zero,
                                          in: CGRect(x: 0, y: 0, width: 100, height: 100)),
                      .zero)
    }

    T.run("the canvas fits the shot to the window and never magnifies it") {
        // A capture bigger than the window scales down to fit, aspect kept and
        // centered (2880x1800 in 720x400 is 640x400, so 40pt of side margin).
        T.expectEqual(AnnotEngine.canvasFit(imageSize: CGSize(width: 2880, height: 1800),
                                            in: CGRect(x: 0, y: 0, width: 720, height: 400)),
                      CGRect(x: 40, y: 0, width: 640, height: 400))
        // A crop smaller than the window keeps its own pixels, centered: the
        // 100%/200% control that used to blow it up needed a toolbar row the
        // window never had room for.
        T.expectEqual(AnnotEngine.canvasFit(imageSize: CGSize(width: 300, height: 200),
                                            in: CGRect(x: 0, y: 0, width: 700, height: 500)),
                      CGRect(x: 200, y: 150, width: 300, height: 200))
        // Nothing to fit, nothing to draw.
        T.expectEqual(AnnotEngine.canvasFit(imageSize: .zero,
                                            in: CGRect(x: 0, y: 0, width: 100, height: 100)),
                      .zero)
    }

    T.run("a drag maps through the image, not through the letterboxed view") {
        // 1000x500 image in a 600x500 view: drawn 600x300, centered 100pt down.
        let fit = CGRect(x: 0, y: 100, width: 600, height: 300)
        T.expectEqual(AnnotEngine.normalizedPoint(CGPoint(x: 0, y: 100), inFit: fit) ?? .zero,
                      CGPoint(x: 0, y: 0))
        T.expectEqual(AnnotEngine.normalizedPoint(CGPoint(x: 300, y: 250), inFit: fit) ?? .zero,
                      CGPoint(x: 0.5, y: 0.5))
        // The point of the fix: a rect dragged over the image must come back as
        // the same rect. Normalizing by the view (600x500) instead of by the
        // image rect read that same drag as y 0.26 instead of 0.1, so the shape
        // appeared lower and shorter than the drag, and the saved file kept it.
        let drawn = CGRect(x: 60, y: 130, width: 120, height: 60)
        let normalized = try! T.unwrap(AnnotEngine.normalizedRect(drawn, inFit: fit))
        T.expectEqual(normalized, CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2))
        let pixels = AnnotShape.denormalizedRect(normalized, in: fit.size)
        T.expectClose(pixels.minX, drawn.minX, accuracy: 0.001, "round trip x")
        T.expectClose(pixels.minY, drawn.minY - fit.minY, accuracy: 0.001, "round trip y")
        T.expectClose(pixels.width, drawn.width, accuracy: 0.001, "round trip width")
        T.expectClose(pixels.height, drawn.height, accuracy: 0.001, "round trip height")
        // Nothing to map: no image, no coordinates.
        T.expectNil(AnnotEngine.normalizedPoint(CGPoint(x: 1, y: 1), inFit: .zero))
        T.expectNil(AnnotEngine.normalizedRect(drawn, inFit: .zero))
    }

    T.run("the editor toolbar fits the window the editor is given") {
        func measure(canReadText: Bool) -> CGFloat {
            let toolbar = AnnotateToolbar(tool: .constant(.arrow),
                                          canUndo: true, canRedo: true,
                                          isReadingText: false, canReadText: canReadText,
                                          onUndo: {}, onRedo: {}, onCopy: {}, onSave: {},
                                          onPin: {}, onReadText: {}, onDone: {})
            return NSHostingView(rootView: toolbar).fittingSize.width
        }
        // A row that does not fit gets compressed by AppKit: truncated labels and
        // squashed pills, which is exactly what the owner saw. Measured, not
        // guessed, because SwiftUI's ideal width is the only honest answer.
        for readable in [true, false] {
            let width = measure(canReadText: readable)
            T.expect(width <= AnnotateToolbar.minimumWindowWidth,
                     "toolbar wants \(Int(width.rounded()))pt, editor allows " +
                     "\(Int(AnnotateToolbar.minimumWindowWidth))pt (ocr=\(readable))")
        }
    }

    T.run("the screenshot pane fits the palette detail area") {
        // Restructured Jan 2 into capture + defaults cards. The detail area
        // is not scrollable: palette 700x520, sidebar 200, search and footer
        // and the settings link take the rest, so the pane gets about
        // 468x400. A taller pane would clip its last row, a wider one would
        // squash its controls, so both are measured, not guessed.
        let utilities = Utilities()
        let pane = ScreenshotPane(utilities: utilities,
                                  controller: CommandPaletteController(utilities: utilities))
            .frame(width: 468)
        let fitted = NSHostingView(rootView: pane).fittingSize
        T.expect(fitted.width <= 468,
                 "screenshot pane wants \(Int(fitted.width.rounded()))pt wide, detail allows 468pt")
        T.expect(fitted.height > 0 && fitted.height <= 400,
                 "screenshot pane wants \(Int(fitted.height.rounded()))pt tall, detail allows 400pt")
    }

    T.run("a click grabs the shape it is on, topmost first") {
        let fit = CGRect(x: 0, y: 0, width: 1000, height: 500)
        let box = AnnotShape.box(rect: CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.2), width: 3)
        T.expectEqual(AnnotEngine.hitTest(shapes: [box], at: CGPoint(x: 150, y: 150), fit: fit,
                                          imageSize: CGSize(width: 1000, height: 500)), 0)
        T.expectNil(AnnotEngine.hitTest(shapes: [box], at: CGPoint(x: 700, y: 400), fit: fit,
                                        imageSize: CGSize(width: 1000, height: 500)))
        // Overlapping shapes: the one drawn last is the one on top, so a click
        // inside both must return it.
        let overlap = AnnotShape.box(rect: CGRect(x: 0.15, y: 0.25, width: 0.2, height: 0.2), width: 3)
        T.expectEqual(AnnotEngine.hitTest(shapes: [box, overlap], at: CGPoint(x: 250, y: 150),
                                          fit: fit, imageSize: CGSize(width: 1000, height: 500)), 1)
    }

    T.run("a thin arrow is grabbable along its length, not by its bounding box") {
        let fit = CGRect(x: 0, y: 0, width: 100, height: 100)
        let arrow = AnnotShape.arrow(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 1, y: 0), width: 4)
        T.expectEqual(AnnotEngine.hitTest(shapes: [arrow], at: CGPoint(x: 50, y: 4), fit: fit,
                                          imageSize: CGSize(width: 100, height: 100)), 0)
        // Inside the arrow's box but far from the shaft: not a hit, so a box
        // drawn near an arrow does not become unselectable.
        T.expectNil(AnnotEngine.hitTest(shapes: [arrow], at: CGPoint(x: 50, y: 60), fit: fit,
                                        imageSize: CGSize(width: 100, height: 100)))
    }

    T.run("text is grabbable where it is drawn") {
        let fit = CGRect(x: 0, y: 0, width: 300, height: 200)
        let image = CGSize(width: 900, height: 600)
        // 45px text in a 600px image shown 200pt tall is 15pt on screen.
        let label = AnnotShape.text(at: CGPoint(x: 0.5, y: 0.5), string: "Hi", size: 45)
        let box = AnnotEngine.bounds(of: label, in: fit, imageSize: image)
        T.expectEqual(box.origin, CGPoint(x: 150, y: 100))
        T.expectEqual(box.height, 18.75)
        T.expectEqual(AnnotEngine.hitTest(shapes: [label], at: CGPoint(x: 155, y: 105),
                                          fit: fit, imageSize: image), 0)
        T.expectNil(AnnotEngine.hitTest(shapes: [label], at: CGPoint(x: 250, y: 180),
                                        fit: fit, imageSize: image))
    }

    T.run("moving a shape keeps it on the image and keeps its size") {
        let box = AnnotShape.box(rect: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2), width: 3)
        // Normalized units, so compare numerically (0.2 + 0.1 is 0.30000000004).
        if case .box(let movedRect, _) = AnnotEngine.moved(box, by: CGPoint(x: 0.1, y: 0.05)) {
            T.expectClose(Double(movedRect.minX), 0.3, accuracy: 1e-9, "x")
            T.expectClose(Double(movedRect.minY), 0.25, accuracy: 1e-9, "y")
            T.expectClose(Double(movedRect.width), 0.2, accuracy: 1e-9, "width must not change")
        } else {
            T.fail("moving a box must stay a box")
        }
        // Pushed past the edge: it parks against it instead of disappearing.
        T.expectEqual(AnnotEngine.moved(box, by: CGPoint(x: 5, y: 0)),
                      AnnotShape.box(rect: CGRect(x: 0.8, y: 0.2, width: 0.2, height: 0.2), width: 3))
        T.expectEqual(AnnotEngine.moved(box, by: CGPoint(x: -5, y: -5)),
                      AnnotShape.box(rect: CGRect(x: 0, y: 0, width: 0.2, height: 0.2), width: 3))
        // An arrow's translation is clamped as a whole, so its length never
        // changes (clamping each end would squash it).
        let arrow = AnnotShape.arrow(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0.2, y: 0.2), width: 4)
        T.expectEqual(AnnotEngine.moved(arrow, by: CGPoint(x: 0.5, y: 0)),
                      AnnotShape.arrow(from: CGPoint(x: 0.5, y: 0), to: CGPoint(x: 0.7, y: 0.2), width: 4))
        T.expectEqual(AnnotEngine.moved(arrow, by: CGPoint(x: 0, y: -1)), arrow)
        // Text moves but stays anchored inside the image.
        let label = AnnotShape.text(at: CGPoint(x: 0.9, y: 0.9), string: "x", size: 20)
        T.expectEqual(AnnotEngine.moved(label, by: CGPoint(x: 0.5, y: 0.5)),
                      AnnotShape.text(at: CGPoint(x: 1, y: 1), string: "x", size: 20))
    }

    // MARK: Multi-Snap (add a capture to the image being edited)

    T.run("a new shot stacks below or beside, growing the canvas to fit") {
        let canvas = CGSize(width: 800, height: 600)
        let shot = CGSize(width: 900, height: 300)
        let below = MultiSnapPlacement.place(canvas: canvas, shot: shot, axis: .below, gap: 20)
        T.expectEqual(below.rect, CGRect(x: 0, y: 620, width: 900, height: 300))
        // Wider than the canvas: it grows sideways so nothing is cut off.
        T.expectEqual(below.canvas, CGSize(width: 900, height: 920))
        let right = MultiSnapPlacement.place(canvas: canvas,
                                             shot: CGSize(width: 200, height: 100),
                                             axis: .right, gap: 20)
        T.expectEqual(right.rect, CGRect(x: 820, y: 0, width: 200, height: 100))
        // Taller than the canvas: same rule on the other axis.
        T.expectEqual(right.canvas, CGSize(width: 1020, height: 600))
        // The first shot on an empty canvas lands at the origin with no gap.
        let first = MultiSnapPlacement.place(canvas: .zero, shot: shot, axis: .below, gap: 20)
        T.expectEqual(first.rect, CGRect(x: 0, y: 0, width: 900, height: 300))
        T.expectEqual(first.canvas, CGSize(width: 900, height: 300))
        T.expectEqual(MultiSnapPlacement.Axis.allCases.map { $0.label }, ["Below", "Right"])
    }

    T.run("the gap scales with the canvas, inside its bounds") {
        T.expectEqual(MultiSnapPlacement.gap(canvas: CGSize(width: 200, height: 200),
                                             shot: CGSize(width: 200, height: 200)), 12)
        let big = MultiSnapPlacement.gap(canvas: CGSize(width: 2880, height: 1800),
                                         shot: CGSize(width: 2880, height: 1800))
        T.expect(big > 12 && big <= 64, "a Retina shot gets a visible seam, not a hairline")
        T.expectEqual(MultiSnapPlacement.gap(canvas: .zero, shot: .zero), 16)
    }

    T.run("growing the canvas does not move the markup already on it") {
        let old = CGSize(width: 400, height: 300)
        let box = AnnotShape.box(rect: CGRect(x: 0.5, y: 0.5, width: 0.25, height: 0.25), width: 3)
        let moved = AnnotEngine.renormalized([box], from: old, to: CGSize(width: 400, height: 700))
        guard case .box(let r, _) = moved[0] else {
            T.fail("a box must stay a box when the canvas grows")
            return
        }
        // Same pixels: 200, 150 sized 100x75 inside a 400x700 canvas.
        T.expectClose(Double(r.minX), 0.5, accuracy: 1e-9, "x keeps its pixels")
        T.expectClose(Double(r.minY), 150.0 / 700.0, accuracy: 1e-9, "y keeps its pixels")
        T.expectClose(Double(r.width), 0.25, accuracy: 1e-9, "width unchanged")
        T.expectClose(Double(r.height), 75.0 / 700.0, accuracy: 1e-9, "height rescales")
        // Resizing to the same size is a no-op, not a rounding pass.
        T.expectEqual(AnnotEngine.renormalized([box], from: old, to: old), [box])
    }

    T.run("the grown canvas keeps the original pixels at the origin") {
        let base = blankBase(width: 40, height: 30)
        let grown = try! T.unwrap(AnnotEngine.enlarged(base, to: CGSize(width: 40, height: 70)))
        T.expectEqual(grown.width, 40)
        T.expectEqual(grown.height, 70)
        T.expectNil(AnnotEngine.enlarged(base, to: .zero), "a nonsense size must refuse")
    }

    T.run("a shot layer selects, moves and renders like any other object") {
        let shot = blankBase(width: 100, height: 100)
        let layer = AnnotShape.image(rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), image: shot)
        let fit = CGRect(x: 0, y: 0, width: 200, height: 200)
        let image = CGSize(width: 100, height: 100)
        T.expectEqual(AnnotEngine.hitTest(shapes: [layer], at: CGPoint(x: 20, y: 20),
                                          fit: fit, imageSize: image), 0)
        T.expectNil(AnnotEngine.hitTest(shapes: [layer], at: CGPoint(x: 150, y: 150),
                                        fit: fit, imageSize: image))
        T.expectEqual(AnnotEngine.moved(layer, by: CGPoint(x: 0.25, y: 0)),
                      AnnotShape.image(rect: CGRect(x: 0.25, y: 0, width: 0.5, height: 0.5),
                                       image: shot))
        T.expectEqual(AnnotEngine.moved(layer, by: CGPoint(x: 5, y: 0)),
                      AnnotShape.image(rect: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5),
                                       image: shot), "dragged past the edge it parks there")
        // Render includes the layer (the editor flattens through this path).
        let out = try! T.unwrap(AnnotEngine.render(base: blankBase(), shapes: [layer]))
        T.expectEqual(out.width, 64)
        // Equality: same rect + same capture is the same layer; a different
        // capture is not, and a different kind never is.
        let twin = AnnotShape.image(rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), image: shot)
        T.expect(layer == twin)
        T.expect(layer != AnnotShape.image(rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5),
                                           image: blankBase(width: 100, height: 100)))
        T.expect(layer != AnnotShape.blur(rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5)))
    }

    T.run("macOS duplicate modes hide from the list but keep their ids") {
        let all = PaletteCommand.allCommands(from: Utilities())
        // Registered, so a hotkey or alias already bound still resolves...
        for id in ["capture_window", "capture_full"] {
            T.expect(all.contains { $0.id == id }, "\(id) must stay registered")
        }
        // ...and hidden, so the palette is not a second copy of ⌘⇧4/⌘⇧5.
        T.expectEqual(Set(all.filter { $0.hidden }.map { $0.id }),
                      ["capture_window", "capture_full"])
        T.expectFalse(PaletteCommand.visibleCommands(from: Utilities()).contains { $0.hidden })
        // The multi-shot path is what the palette offers, under the id an
        // existing "capture region" hotkey already points at.
        let multi = try! T.unwrap(all.first { $0.id == "capture_region" })
        T.expectEqual(multi.title, "Multi-Snap")
        T.expect(multi.keywords.contains("combine"))
        T.expectFalse(multi.hidden)
    }

    T.run("the add-shot axis is remembered, and junk falls back") {
        let suite = UserDefaults(suiteName: "UtilixTestMultiSnapAxis")!
        suite.removePersistentDomain(forName: "UtilixTestMultiSnapAxis")
        T.expectEqual(AnnotateEditorView.multiSnapAxis(defaults: suite), .below)
        AnnotateEditorView.setMultiSnapAxis(.right, defaults: suite)
        T.expectEqual(AnnotateEditorView.multiSnapAxis(defaults: suite), .right)
        suite.set("diagonal", forKey: AnnotateEditorView.multiSnapAxisKey)
        T.expectEqual(AnnotateEditorView.multiSnapAxis(defaults: suite), .below)
        T.expect(PersistenceService.userDefaultsAllowlist.contains(AnnotateEditorView.multiSnapAxisKey))
        T.expect(PersistenceService.resettableEphemeralKeys.contains(AnnotateEditorView.multiSnapAxisKey))
        suite.removePersistentDomain(forName: "UtilixTestMultiSnapAxis")
    }

    T.run("text exports upright (the flipped context used to mirror it)") {
        let out = try! T.unwrap(AnnotEngine.render(
            base: blankBase(width: 40, height: 40),
            shapes: [.text(at: CGPoint(x: 0.15, y: 0.2), string: "L", size: 20)]))
        var data = [UInt8](repeating: 0, count: 40 * 40 * 4)
        guard let ctx = CGContext(data: &data, width: 40, height: 40,
                                  bitsPerComponent: 8, bytesPerRow: 40 * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            T.fail("could not read the render back")
            return
        }
        ctx.draw(out, in: CGRect(x: 0, y: 0, width: 40, height: 40))
        var rowInk: [Int] = []
        for y in 0..<40 {
            var count = 0
            for x in 0..<40 where data[(y * 40 + x) * 4 + 3] > 90 { count += 1 }
            rowInk.append(count)
        }
        guard let first = rowInk.firstIndex(where: { $0 > 0 }),
              let last = rowInk.lastIndex(where: { $0 > 0 }) else {
            T.fail("the text render produced no ink")
            return
        }
        // "L" is a narrow stem above a wide foot. Mirrored (the old bug) the
        // wide bar came first, which is exactly what this pins. The canvas is
        // flipped for image drawing, so an unadjusted CTLineDraw was the bug.
        T.expect(rowInk[first] < rowInk[last],
                 "text must export upright; first ink row had \(rowInk[first]) px, last \(rowInk[last])")
        // Ink lands below the click point (row 8 for y=0.2), like the preview.
        T.expect(first >= 7, "ink starts at row \(first), the click point maps to row 8")
    }

    T.run("line, ellipse, highlight and step draw, grab and move") {
        let fit = CGRect(x: 0, y: 0, width: 200, height: 200)
        let image = CGSize(width: 200, height: 200)
        let line = AnnotShape.line(from: CGPoint(x: 0.1, y: 0.1), to: CGPoint(x: 0.9, y: 0.9), width: 4)
        T.expectEqual(AnnotEngine.hitTest(shapes: [line], at: CGPoint(x: 100, y: 100),
                                          fit: fit, imageSize: image), 0)
        T.expectNil(AnnotEngine.hitTest(shapes: [line], at: CGPoint(x: 20, y: 180),
                                        fit: fit, imageSize: image))
        let ellipse = AnnotShape.ellipse(rect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), width: 3)
        T.expectEqual(AnnotEngine.hitTest(shapes: [ellipse], at: CGPoint(x: 100, y: 100),
                                          fit: fit, imageSize: image), 0)
        T.expectNil(AnnotEngine.hitTest(shapes: [ellipse], at: CGPoint(x: 10, y: 10),
                                        fit: fit, imageSize: image))
        let highlight = AnnotShape.highlight(rect: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.2))
        T.expectEqual(AnnotEngine.hitTest(shapes: [highlight], at: CGPoint(x: 50, y: 50),
                                          fit: fit, imageSize: image), 0)
        let step = AnnotShape.stepNumber(at: CGPoint(x: 0.5, y: 0.5), index: 3)
        T.expectEqual(AnnotEngine.hitTest(shapes: [step], at: CGPoint(x: 100, y: 100),
                                          fit: fit, imageSize: image), 0)
        T.expectNil(AnnotEngine.hitTest(shapes: [step], at: CGPoint(x: 160, y: 100),
                                        fit: fit, imageSize: image))
        // Move keeps the shape and the badge number, and clamps at the edge.
        if case .line(let a, let b, let width) = AnnotEngine.moved(line, by: CGPoint(x: 0.05, y: 0)) {
            T.expectClose(Double(a.x), 0.15, accuracy: 1e-9, "line start moves")
            T.expectClose(Double(a.y), 0.1, accuracy: 1e-9, "line start y")
            T.expectClose(Double(b.x), 0.95, accuracy: 1e-9, "line end moves")
            T.expectClose(Double(b.y), 0.9, accuracy: 1e-9, "line end y")
            T.expectEqual(width, 4)
        } else {
            T.fail("a line must stay a line when moved")
        }
        T.expectEqual(AnnotEngine.moved(highlight, by: CGPoint(x: 0.1, y: 0.1)),
                      AnnotShape.highlight(rect: CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.2)))
        T.expectEqual(AnnotEngine.moved(step, by: CGPoint(x: 1, y: 1)),
                      AnnotShape.stepNumber(at: CGPoint(x: 1, y: 1), index: 3))
        // Render and canvas-growth round-trips keep the new kinds intact.
        let out = try! T.unwrap(AnnotEngine.render(base: blankBase(),
                                                   shapes: [line, ellipse, highlight, step]))
        T.expectEqual(out.width, 64)
        let grown = AnnotEngine.renormalized([step], from: CGSize(width: 200, height: 200),
                                             to: CGSize(width: 400, height: 200))
        T.expectEqual(grown, [AnnotShape.stepNumber(at: CGPoint(x: 0.25, y: 0.5), index: 3)])
    }

    T.run("every tool either creates a shape or is a documented gesture") {
        // Every tool appears in exactly one toolbar row...
        let all = Set(AnnotTool.allCases)
        T.expectEqual(Set(AnnotTool.markTools + AnnotTool.canvasTools), all)
        T.expectEqual(AnnotTool.markTools.count + AnnotTool.canvasTools.count, all.count)
        // ...every mark tool actually draws...
        T.expect(AnnotTool.markTools.allSatisfy { $0.createsShape })
        // ...and the only tools that draw nothing are the two gestures.
        T.expectEqual(Set(AnnotTool.allCases.filter { !$0.createsShape }), [.select, .crop])
    }

    T.run("one pasteboard payload carries PNG and TIFF") {
        // The item is what both the Copy button and a drag out of the canvas
        // hand to the other app; a PNG-only payload pastes into nothing in some
        // native destinations.
        let size = CGSize(width: 40, height: 30)
        let ctx = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let image = ctx?.makeImage() else {
            T.fail("could not build a test image")
            return
        }
        let item = AnnotPasteboard.item(for: image)
        T.expect(item != nil, "an encodable image must produce an item")
        T.expect(item?.data(forType: .png) != nil, "PNG missing")
        T.expect(item?.data(forType: .tiff) != nil, "TIFF missing")
        T.expect(AnnotPasteboard.pngData(image) != nil)
        _ = size
    }
}
#endif
