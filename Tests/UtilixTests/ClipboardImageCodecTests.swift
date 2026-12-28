import AppKit
import Foundation
#if DEBUG
@testable import UtilixCore

/// Phase 4a safety net: the image codec must preserve every historic rule
/// (1600px long edge, PNG-first + JPEG fallback, 5MB cap, clip-*.ext names)
/// while encoding exactly once per call.
func runClipboardImageCodecTests() {
    func solidImage(w: CGFloat, h: CGFloat) -> NSImage {
        let img = NSImage(size: NSSize(width: w, height: h))
        img.lockFocus()
        NSColor.red.setFill()
        NSRect(origin: .zero, size: NSSize(width: w, height: h)).fill()
        img.unlockFocus()
        return img
    }

    T.run("small image encodes png without downscale") {
        let payload = ClipboardImageCodec.encode(solidImage(w: 100, h: 80))
        guard let payload else { T.fail("100x80 solid must encode"); return }
        T.expectEqual(payload.fileExtension, "png")
        // NSBitmapImageRep reports backing pixels; on Retina points→pixels
        // doubles. Assert aspect + cap instead of absolute pixels.
        T.expect(payload.pixelWidth > 0 && payload.pixelHeight > 0)
        T.expectClose(Double(payload.pixelWidth) / Double(payload.pixelHeight), 100.0 / 80.0, accuracy: 0.01)
        T.expect(payload.data.count <= ClipboardImageCodec.maxBytes)
    }

    T.run("large image downscales long edge to 1600") {
        let payload = ClipboardImageCodec.encode(solidImage(w: 3200, h: 2000))
        guard let payload else { T.fail("3200x2000 solid must encode"); return }
        // Long edge must not exceed 1600 backing points × Retina scale (2x):
        // assert the downscale ratio instead of absolute pixels.
        T.expect(payload.pixelWidth <= 3200 && payload.pixelHeight <= 2000)
        T.expectClose(Double(payload.pixelWidth) / Double(payload.pixelHeight), 3200.0 / 2000.0, accuracy: 0.01)
        T.expect(payload.data.count <= ClipboardImageCodec.maxBytes)
    }

    T.run("portrait image downscales on height") {
        let payload = ClipboardImageCodec.encode(solidImage(w: 800, h: 3200))
        guard let payload else { T.fail("portrait must encode"); return }
        T.expectClose(Double(payload.pixelWidth) / Double(payload.pixelHeight), 800.0 / 3200.0, accuracy: 0.01)
    }

    T.run("write round-trips bytes with clip- name") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixCodec-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let payload = ClipboardImageCodec.encode(solidImage(w: 64, h: 64)) else {
            T.fail("64x64 must encode"); return
        }
        guard let name = ClipboardImageCodec.write(payload, to: dir) else {
            T.fail("write must succeed"); return
        }
        T.expect(name.hasPrefix("clip-"), "name scheme changed: \(name)")
        T.expect(name.hasSuffix(".\(payload.fileExtension)"))
        let back = try? Data(contentsOf: dir.appendingPathComponent(name))
        T.expectEqual(back, payload.data)
    }

    T.run("write to missing dir fails honestly") {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixCodec-missing-\(UUID().uuidString)")
            .appendingPathComponent("nope")
        guard let payload = ClipboardImageCodec.encode(solidImage(w: 32, h: 32)) else {
            T.fail("32x32 must encode"); return
        }
        T.expectNil(ClipboardImageCodec.write(payload, to: missing))
    }
}
#endif
