import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - Image Convert (native ImageIO, zero bundled binaries)
//
// Converts / resizes / EXIF-strips images with CGImageDestination. Deliberate
// alternative to bundling mozjpeg/pngquant/gifski: no GPL contamination, no
// universal binaries to sign under the stable identity, no notarization or
// Sparkle-delta cost. Accepts slightly larger PNGs, this is a utility, not
// a compression benchmark.

/// Output formats (v1 matrix).
enum ImageTargetFormat: String, CaseIterable, Identifiable {
    case jpeg, png, tiff, heic, webp

    var id: String { rawValue }

    var title: String {
        switch self {
        case .jpeg: return "JPEG"
        case .png: return "PNG"
        case .tiff: return "TIFF"
        case .heic: return "HEIC"
        case .webp: return "WebP"
        }
    }

    var fileExtension: String { rawValue == "jpeg" ? "jpg" : rawValue }

    var uti: CFString {
        switch self {
        case .jpeg: return UTType.jpeg.identifier as CFString
        case .png: return UTType.png.identifier as CFString
        case .tiff: return UTType.tiff.identifier as CFString
        case .heic: return "public.heic" as CFString
        case .webp: return "org.webmproject.webp" as CFString
        }
    }

    /// Gated at runtime: HEIC/WebP writers depend on hardware/OS and VMs.
    /// Callers hide or honestly disable formats missing here.
    static func writeAvailable(_ format: ImageTargetFormat) -> Bool {
        guard let ids = CGImageDestinationCopyTypeIdentifiers() as? [String] else { return false }
        return ids.contains(format.uti as String)
    }
}

struct ImageConvertOptions: Equatable {
    var format: ImageTargetFormat = .jpeg
    /// 1-100 (JPEG/WebP/HEIC lossy; ignored for PNG/TIFF).
    var quality: Int = 80
    /// Long-edge cap in pixels; nil = keep dimensions.
    var maxLongEdge: Int? = nil
    /// Drop EXIF/GPS/TIFF metadata (location + camera info). Default on.
    var stripEXIF: Bool = true
}

enum ImageConvert {

    /// Full pipeline: decode (orientation-normalized) → resize → encode.
    /// All CGContext work is main-thread-safe to run on a background queue.
    static func convert(url: URL, options: ImageConvertOptions) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              var cg = normalizedCGImage(from: source) else { return nil }
        if let cap = options.maxLongEdge {
            cg = resize(cg, maxLongEdge: cap)
        }
        return encode(cg, options: options)
    }

    /// Decode with EXIF orientation applied (phone photos or output rotates).
    /// Prefers full-resolution CGImage over NSImage's cached variants.
    static func normalizedCGImage(from source: CGImageSource) -> CGImage? {
        guard let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let orientation = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyOrientation] as? UInt32 ?? 1
        guard orientation != 1 else { return cg }
        return transformed(cg, orientation: orientation)
    }

    /// Aspect-fit resize (no upscale). Returns the input when already inside.
    static func resize(_ cg: CGImage, maxLongEdge: Int) -> CGImage {
        let w = cg.width, h = cg.height
        let long = max(w, h)
        guard long > maxLongEdge, maxLongEdge > 0 else { return cg }
        let scale = CGFloat(maxLongEdge) / CGFloat(long)
        let nw = max(1, Int((CGFloat(w) * scale).rounded()))
        let nh = max(1, Int((CGFloat(h) * scale).rounded()))
        return drawScaled(cg, width: nw, height: nh) ?? cg
    }

    /// Encode one frame. Metadata omitted entirely when stripping (GPS and
    /// camera info never reach the file); otherwise minimal DPI fields only.
    static func encode(_ cg: CGImage, options: ImageConvertOptions) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, options.format.uti, 1, nil) else { return nil }
        var props: [CFString: Any] = [:]
        switch options.format {
        case .jpeg, .webp, .heic:
            props[kCGImageDestinationLossyCompressionQuality] =
                min(max(Double(options.quality) / 100.0, 0.01), 1.0)
        case .png, .tiff:
            break
        }
        if !options.stripEXIF {
            props[kCGImagePropertyDPIWidth] = 72
            props[kCGImagePropertyDPIHeight] = 72
        }
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    // MARK: - Internals

    private static func drawScaled(_ cg: CGImage, width: Int, height: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    /// Applies the 8 EXIF orientations by drawing through the matching
    /// transform (mirrors ImageIO's own thumbnail-transform math).
    static func transformed(_ cg: CGImage, orientation: UInt32) -> CGImage? {
        let w = cg.width, h = cg.height
        let swap = orientation >= 5 && orientation <= 8
        let nw = swap ? h : w, nh = swap ? w : h
        guard let ctx = CGContext(data: nil, width: nw, height: nh,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        var t = CGAffineTransform.identity
        switch orientation {
        case 2: t = t.translatedBy(x: CGFloat(w), y: 0).scaledBy(x: -1, y: 1)
        case 3: t = t.translatedBy(x: CGFloat(w), y: CGFloat(h)).rotated(by: .pi)
        case 4: t = t.translatedBy(x: 0, y: CGFloat(h)).scaledBy(x: 1, y: -1)
        case 5: t = t.translatedBy(x: CGFloat(h), y: 0).rotated(by: .pi / 2).scaledBy(x: -1, y: 1)
        case 6: t = t.translatedBy(x: CGFloat(nh), y: 0).rotated(by: .pi / 2)
        case 7: t = t.translatedBy(x: 0, y: CGFloat(nw)).rotated(by: -.pi / 2).scaledBy(x: -1, y: 1)
        case 8: t = t.translatedBy(x: 0, y: CGFloat(nw)).rotated(by: -.pi / 2)
        default: break
        }
        ctx.concatenate(t)
        // Draw in source dimensions; orientations 5-8 transpose via the
        // context size set above.
        if swap {
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: h, height: w))
        } else {
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return ctx.makeImage()
    }
}
