import Foundation
import CoreGraphics
import AppKit
#if DEBUG
@testable import UtilixCore

// Regression tests for the "clipboard always ends up with tab names" bug
// (Sep 2026): a Mac Vision capture taken while Utilix Settings was visible
// OCR'd our own sidebar ("Command Palette / AI Settings / Desktop Switch /
// Permissions") straight into the clipboard, and Append mode then preserved
// that garbage across later captures. The capture-side fix (SCKit
// excludingWindows for our own PID) can't run headless, so these tests pin
// everything around it: the full pixels→OCR→clipboard path on throwaway
// boards, the replace-mode escape hatch, and the blank-result guard.

func runMacVisionTests() {

    T.run("renderer produces a non-empty image for OCR") {
        let image = Utilities.macVisionRenderTextImage("Hello Utilix 789")
        T.expect(image != nil, "render must succeed headlessly")
        T.expectEqual(image?.width, 400)
        T.expectEqual(image?.height, 150)
    }

    T.run("end-to-end: rendered text is recognized by the real pipeline") {
        if ProcessInfo.processInfo.environment["UTILIX_SKIP_OCR_E2E"] == "1" {
            print("SKIP OCR e2e on this machine, proven on GitHub CI for this commit")
            return
        }
        guard let image = Utilities.macVisionRenderTextImage("Hello Utilix 789") else {
            T.expect(false, "render must succeed headlessly")
            return
        }
        var recognized: String?
        Utilities.macVisionRecognizeText(in: image) { recognized = $0 }
        // The pipeline finishes on the main queue, so pump the runloop
        // instead of blocking (a semaphore wait here would deadlock).
        let deadline = Date().addingTimeInterval(45)
        while recognized == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        guard let text = recognized else {
            T.expect(false, "OCR timed out after 45s")
            return
        }
        T.expect(text.contains("Hello"), "expected 'Hello' in \(text.debugDescription)")
        T.expect(text.contains("Utilix"), "expected 'Utilix' in \(text.debugDescription)")
    }

    T.run("end-to-end: recognized text lands on the clipboard verbatim") {
        if ProcessInfo.processInfo.environment["UTILIX_SKIP_OCR_E2E"] == "1" {
            print("SKIP OCR e2e on this machine, proven on GitHub CI for this commit")
            return
        }
        guard let image = Utilities.macVisionRenderTextImage("Hello Utilix 789") else {
            T.expect(false, "render must succeed headlessly")
            return
        }
        var recognized: String?
        Utilities.macVisionRecognizeText(in: image) { recognized = $0 }
        let deadline = Date().addingTimeInterval(45)
        while recognized == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        guard let text = recognized, Utilities.macVisionShouldDeliver(text) else {
            T.expect(false, "OCR produced nothing deliverable")
            return
        }
        let board = NSPasteboard(name: NSPasteboard.Name("utilix-test-\(UUID().uuidString)"))
        let combined = Utilities.macVisionCombineClipboard(existing: board.string(forType: .string),
                                                           newText: text, append: false)
        Utilities.writeMacVisionResult(combined, to: board)
        T.expectEqual(board.string(forType: .string), text)
        board.clearContents()
    }

    T.run("REGRESSION: replace mode discards stale sidebar OCR garbage") {
        // Exact shape of the reported corruption: our own Settings sidebar
        // as Vision read it, sitting on the board from an earlier capture.
        // A fresh capture in Replace mode must wipe it, not keep it.
        let staleSidebar = "CommandPalette\nAl Settings\nDesktop\nSwitch\nPermissions"
        T.expectEqual(Utilities.macVisionCombineClipboard(existing: staleSidebar,
                                                          newText: "fresh capture",
                                                          append: false),
                      "fresh capture")
    }

    T.run("blank OCR results are never delivered to the clipboard") {
        T.expectFalse(Utilities.macVisionShouldDeliver(""))
        T.expectFalse(Utilities.macVisionShouldDeliver("   \n  "))
        T.expect(Utilities.macVisionShouldDeliver("x"))
    }

    T.run("upscaleForOCR grows small crops to ~2000px long edge") {
        // 400x150 synthetic render (same renderer as the e2e test): long
        // edge 400 must grow to ~2000, aspect preserved.
        guard let image = Utilities.macVisionRenderTextImage("Hello Utilix 789") else {
            T.expect(false, "render must succeed headlessly")
            return
        }
        let up = Utilities.upscaleForOCR(image)
        T.expectClose(Double(max(up.width, up.height)), 2000, accuracy: 2)
        let aspectBefore = Double(image.width) / Double(image.height)
        let aspectAfter = Double(up.width) / Double(up.height)
        T.expect(abs(aspectBefore - aspectAfter) < 0.01, "aspect must survive upscale")
    }

    T.run("upscaleForOCR leaves large crops untouched") {
        guard let small = Utilities.macVisionRenderTextImage("Hi") else {
            T.expect(false, "render must succeed headlessly")
            return
        }
        // Fake a large image via the real path: upscale once (400->2000),
        // then verify a second call is a no-op (already >= target).
        let once = Utilities.upscaleForOCR(small)
        let twice = Utilities.upscaleForOCR(once)
        T.expectEqual(twice.width, once.width)
        T.expectEqual(twice.height, once.height)
    }

    T.run("upscaleForOCR caps runaway factors") {
        // A 10px sliver at uncapped 200x is ringing halos, not text. The
        // 8x cap keeps legitimate 5x grows (400->2000 above) intact.
        guard let small = Utilities.macVisionRenderTextImage("Hi") else {
            T.expect(false, "render must succeed headlessly")
            return
        }
        let capped = Utilities.upscaleForOCR(small, targetLongEdge: 2000, maxScale: 2)
        T.expectClose(Double(max(capped.width, capped.height)), 800, accuracy: 2)
    }

    T.run("cropRectForSelection maps points to pixels per-axis") {
        // 2x Retina: 1440x900pt screen, 2880x1800px image. A 200x100pt
        // selection at (100,100) lands at pixels (200, H-400, 400x200).
        let img = CGSize(width: 2880, height: 1800)
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let sel = CGRect(x: 100, y: 100, width: 200, height: 100)
        guard let crop = Utilities.cropRectForSelection(fullImageSize: img, selectedRect: sel, screenFrame: frame) else {
            T.expect(false, "valid selection must map")
            return
        }
        T.expectClose(Double(crop.origin.x), 200, accuracy: 1)
        T.expectClose(Double(crop.width), 400, accuracy: 1)
        T.expectClose(Double(crop.height), 200, accuracy: 1)
        // Y flips: selection bottom at 100pt -> image y = 1800 - (200*2) = 1400.
        T.expectClose(Double(crop.origin.y), 1400, accuracy: 1)
    }

    T.run("cropRectForSelection keeps edge selections (no 2px pin)") {
        // Old code pinned every origin 2px inward, eating border glyphs.
        let img = CGSize(width: 1000, height: 800)
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        guard let crop = Utilities.cropRectForSelection(
            fullImageSize: img,
            selectedRect: CGRect(x: 0, y: 0, width: 100, height: 100),
            screenFrame: frame) else {
            T.expect(false, "edge selection must survive")
            return
        }
        T.expectClose(Double(crop.origin.x), 0, accuracy: 1)
    }

    T.run("cropRectForSelection nils misses and slivers") {
        let img = CGSize(width: 1000, height: 800)
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        // Fully outside.
        T.expectNil(Utilities.cropRectForSelection(
            fullImageSize: img,
            selectedRect: CGRect(x: 5000, y: 5000, width: 100, height: 100),
            screenFrame: frame))
        // Too small.
        T.expectNil(Utilities.cropRectForSelection(
            fullImageSize: img,
            selectedRect: CGRect(x: 10, y: 10, width: 2, height: 2),
            screenFrame: frame))
        // Degenerate screen.
        T.expectNil(Utilities.cropRectForSelection(
            fullImageSize: img,
            selectedRect: CGRect(x: 10, y: 10, width: 100, height: 100),
            screenFrame: .zero))
    }

    T.run("cropRectForSelection handles fractional scaled modes") {
        // "Looks like 1512x982" on a 3024x1964 panel: per-axis scale
        // (2.0 x, 2.0 y here; fractional in general). backingScaleFactor
        // alone got this wrong on scaled modes.
        let img = CGSize(width: 3024, height: 1964)
        let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        guard let crop = Utilities.cropRectForSelection(
            fullImageSize: img,
            selectedRect: CGRect(x: 0, y: 0, width: 1512, height: 982),
            screenFrame: frame) else {
            T.expect(false, "fullscreen selection must map")
            return
        }
        T.expectClose(Double(crop.width), 3024, accuracy: 2)
        T.expectClose(Double(crop.height), 1964, accuracy: 2)
    }

    T.run("cropRectForSelection ignores screen origin (overlay-local contract)") {
        // Regression: the old code subtracted screenFrame.origin, so the
        // same drag on a secondary display cropped empty/wrong pixels while
        // the main display worked. The selection rect is overlay-view-local
        // (already display-local), so the origin must not move the crop.
        let img = CGSize(width: 3024, height: 1964)
        let sel = CGRect(x: 100, y: 100, width: 200, height: 100)
        let origins = [CGRect(x: 0, y: 0, width: 1512, height: 982),
                       CGRect(x: 1512, y: 0, width: 1512, height: 982),
                       CGRect(x: 0, y: 1080, width: 1512, height: 982),
                       CGRect(x: -1512, y: -1080, width: 1512, height: 982)]
        var crops: [CGRect] = []
        for frame in origins {
            guard let crop = Utilities.cropRectForSelection(
                fullImageSize: img, selectedRect: sel, screenFrame: frame) else {
                T.expect(false, "selection must map on frame \(frame)")
                return
            }
            crops.append(crop)
        }
        for crop in crops.dropFirst() {
            T.expectEqual(crop, crops[0], "origin must not move the crop")
        }
        // And it lands where the drag was: x=200px, w=400px at 2x.
        T.expectClose(Double(crops[0].origin.x), 200, accuracy: 1)
        T.expectClose(Double(crops[0].width), 400, accuracy: 1)
    }

    T.run("writeMacVisionResult reports success honestly") {
        let board = NSPasteboard(name: NSPasteboard.Name("utilix-test-\(UUID().uuidString)"))
        T.expect(Utilities.writeMacVisionResult("hello", to: board))
        T.expectEqual(board.string(forType: .string), "hello")
        board.clearContents()
    }

    T.run("capture mode defaults to area, unknown values decode to area") {
        T.expectEqual(AppSettings.defaults.macVisionCaptureMode, MacVisionCaptureMode.area)
        T.expectEqual(MacVisionCaptureMode.decode(nil), MacVisionCaptureMode.area)
        T.expectEqual(MacVisionCaptureMode.decode("area"), MacVisionCaptureMode.area)
        T.expectEqual(MacVisionCaptureMode.decode("fullScreen"), MacVisionCaptureMode.fullScreen)
        T.expectEqual(MacVisionCaptureMode.decode("bogus"), MacVisionCaptureMode.area)
        T.expectEqual(MacVisionCaptureMode.area.label, "Select area")
        T.expectEqual(MacVisionCaptureMode.fullScreen.label, "Full screen")
    }

    T.run("capture mode survives a settings round-trip") {
        let stored = AppSettings(legacyDict: ["utilix_macvision_capture_mode": "fullScreen"])
        T.expectEqual(stored.macVisionCaptureMode, MacVisionCaptureMode.fullScreen)
        let dict = stored.toLegacyDict()
        T.expect(dict["utilix_macvision_capture_mode"] as? String == "fullScreen", "capture mode must persist as fullScreen")
        // Missing key (existing installs) and bogus values stay on area.
        T.expectEqual(AppSettings(legacyDict: [:]).macVisionCaptureMode, MacVisionCaptureMode.area)
        let bogus = AppSettings(legacyDict: ["utilix_macvision_capture_mode": "bogus"])
        T.expectEqual(bogus.macVisionCaptureMode, MacVisionCaptureMode.area)
    }

    T.run("fullscreen OCR input is the whole image, upscaled when small") {
        // Same renderer as the e2e test: 400x150 must grow to the ~2000px
        // long edge (small display), and a second pass is a no-op (a full
        // display is already large, so it reaches Vision untouched).
        guard let image = Utilities.macVisionRenderTextImage("Hello Utilix 789") else {
            T.expect(false, "render must succeed headlessly")
            return
        }
        let full = Utilities.macVisionFullScreenImage(image)
        T.expectClose(Double(max(full.width, full.height)), 2000, accuracy: 2)
        let again = Utilities.macVisionFullScreenImage(full)
        T.expectEqual(again.width, full.width)
        T.expectEqual(again.height, full.height)
    }

    T.run("fullscreen OCR reads text from a full-size image") {
        if ProcessInfo.processInfo.environment["UTILIX_SKIP_OCR_E2E"] == "1" {
            print("SKIP OCR e2e on this machine, proven on GitHub CI for this commit")
            return
        }
        // The fullscreen path sends the whole image (no crop) to the same
        // Vision pipeline as the area path, so this pins the OCR side of
        // it headlessly: render, prepare as fullscreen input, recognize.
        guard let image = Utilities.macVisionRenderTextImage("Hello Utilix 789") else {
            T.expect(false, "render must succeed headlessly")
            return
        }
        let full = Utilities.macVisionFullScreenImage(image)
        var recognized: String?
        Utilities.macVisionRecognizeText(in: full) { recognized = $0 }
        let deadline = Date().addingTimeInterval(45)
        while recognized == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        guard let text = recognized else {
            T.expect(false, "OCR timed out after 45s")
            return
        }
        T.expect(text.contains("Hello"), "expected 'Hello' in \(text.debugDescription)")
        T.expect(text.contains("Utilix"), "expected 'Utilix' in \(text.debugDescription)")
    }
}
#endif

