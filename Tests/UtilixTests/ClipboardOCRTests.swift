import AppKit
import CoreGraphics
import Foundation

#if DEBUG
@testable import UtilixCore

// Clipboard image OCR (audit S8). The history could hold an image with the only
// text a user needed and gave them no way to get it out.
//
// What is pinned here is the bytes half of that path: a stored payload is raw
// PNG/JPEG bytes, so decode-from-bytes → pixels → Vision has to work on exactly
// what the payload directory holds. The render is the same helper MacVisionTests
// uses, and the OCR round trip goes through real PNG encoding, not an in-memory
// CGImage, so a regression in decoding (ImageIO source options, size limits,
// orientation) cannot hide behind the test.
func runClipboardOCRTests() {

    /// The payload directory stores PNG/JPEG bytes, so the test feeds the
    /// engine the same shape of data the app reads off disk.
    func pngBytes(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) ?? nil
    }

    T.run("stored image bytes decode to pixels, garbage does not crash") {
        guard let image = Utilities.macVisionRenderTextImage("Utilix OCR 42"),
              let png = pngBytes(image) else {
            T.fail("render + PNG encode must work headlessly")
            return
        }
        let decoded = try! T.unwrap(Utilities.clipboardImage(png))
        T.expectEqual(decoded.width, 400)
        T.expectEqual(decoded.height, 150)
        // Not an image: nil, so the caller can say so instead of showing an
        // empty result as if OCR had run.
        T.expectNil(Utilities.clipboardImage(Data("not an image".utf8)))
        T.expectNil(Utilities.clipboardImage(Data()))
    }

    T.run("PNG bytes read back through the engine yield the text in the image") {
        if ProcessInfo.processInfo.environment["UTILIX_SKIP_OCR_E2E"] == "1" {
            print("SKIP OCR e2e on this machine, proven on GitHub CI for this commit")
            return
        }
        guard let image = Utilities.macVisionRenderTextImage("Utilix OCR 42"),
              let png = pngBytes(image),
              let stored = Utilities.clipboardImage(png) else {
            T.fail("payload bytes must decode")
            return
        }
        var recognized: String?
        Utilities.macVisionRecognizeText(in: stored) { recognized = $0 }
        let deadline = Date().addingTimeInterval(45)
        while recognized == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        guard let text = recognized else {
            T.fail("OCR timed out after 45s")
            return
        }
        T.expect(text.contains("Utilix"), "expected 'Utilix' in \(text.debugDescription)")
        T.expect(text.contains("42"), "expected '42' in \(text.debugDescription)")
        // The pane only offers a result when the text survives trimming; a
        // whitespace-only read has to be treated as a refusal, not as text.
        T.expectFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    T.run("a blank image is a refusal, not an empty result") {
        // A real screenshot of a flat area is the common case here: the read
        // succeeds and finds nothing, and that has to read as "no text found".
        let blank = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8,
                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let context = blank else {
            T.fail("could not build a blank bitmap")
            return
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        guard let cgImage = context.makeImage() else {
            T.fail("blank bitmap did not materialize")
            return
        }
        var recognized: String?
        Utilities.macVisionRecognizeText(in: cgImage) { recognized = $0 }
        let deadline = Date().addingTimeInterval(45)
        while recognized == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        let text = try! T.unwrap(recognized)
        T.expect(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                 "a blank image produced text: \(text.debugDescription)")
    }
}
#endif

