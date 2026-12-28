import AppKit
import Foundation

// MARK: - ClipboardImageCodec (Phase 4a: clipboard image work off-main)
//
// Why this exists: `Utilities.addImageToHistory` did the whole image path
// on main, NSImage downscale (lockFocus), TIFF→PNG encode, a SECOND PNG
// encode just to decide the extension, AND the atomic file write. A burst
// of screenshots froze the palette/popover for seconds.
//
// Shape: pure static pipeline, snapshot bytes in, payload file out.
// Nil = honestly skipped (oversize), never a silent partial write.
// NSImage work still needs care (AppKit is main-affine for *display*), but
// bitmap encode/write is safe off-main; the caller hops back to main only
// to mutate @Published history.
//
// (Architecture: modular monolith, App → Features → Core; Core owns the
// mechanics so the future ClipboardStore calls this instead of Utilities.)

enum ClipboardImageCodec {
    /// Long edge after downscale (matches historic 1600px behavior).
    static let maxLongEdge: CGFloat = 1600
    /// Rejects above this (historic 5MB behavior, test-pinned).
    static let maxBytes = 5 * 1024 * 1024

    struct EncodedPayload {
        /// Final bytes (PNG, or JPEG fallback when PNG is over cap).
        var data: Data
        /// "png" or "jpg", decided from byte counts, no double-encode.
        var fileExtension: String
        var pixelWidth: Int
        var pixelHeight: Int
    }

    /// Downscales + encodes. Pure CPU, safe on any background queue.
    /// Returns nil when the image can't encode or stays over cap.
    static func encode(_ image: NSImage) -> EncodedPayload? {
        let size = image.size
        let long = max(size.width, size.height)
        let scaled: NSImage
        if long > maxLongEdge, long > 0 {
            let scale = maxLongEdge / long
            let ns = NSSize(width: (size.width * scale).rounded(),
                            height: (size.height * scale).rounded())
            let img = NSImage(size: ns)
            img.lockFocus()
            image.draw(in: NSRect(origin: .zero, size: ns))
            img.unlockFocus()
            scaled = img
        } else {
            scaled = image
        }
        guard let tiff = scaled.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        let png = rep.representation(using: .png, properties: [:])
        let pngSize = png?.count ?? Int.max
        var data = png
        var ext = "png"
        // Single fallback encode (the old code encoded PNG up to 3 times:
        // size check, write, then AGAIN to pick the extension).
        if data == nil || pngSize > maxBytes {
            data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
            ext = "jpg"
        }
        guard let final = data, final.count <= maxBytes else { return nil }
        return EncodedPayload(data: final, fileExtension: ext,
                              pixelWidth: rep.pixelsWide, pixelHeight: rep.pixelsHigh)
    }

    /// Writes payload bytes atomically under `dir`, returning the filename
    /// (`clip-XXXXXXXX.png/jpg`, same scheme as before). Nil on I/O error
    /// (reason kept in diagnostics, debug-only).
    static func write(_ payload: EncodedPayload, to dir: URL) -> String? {
        let name = "clip-\(UUID().uuidString.prefix(8)).\(payload.fileExtension)"
        do {
            try payload.data.write(to: dir.appendingPathComponent(name), options: .atomic)
            return name
        } catch {
            print("📋 Image payload write failed (\(name)): \(error.localizedDescription)")
            return nil
        }
    }
}
