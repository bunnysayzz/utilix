import Foundation
import CoreGraphics
import ImageIO
#if DEBUG
@testable import UtilixCore

// Native convert pipeline tests on synthesized images (no fixtures, no
// filesystem beyond tmp URLs for the convert() entry point).
func runImageConvertTests() {

    func solidImage(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height,
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Speckle so JPEG has something to spend bits on.
        ctx.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1))
        var seed: UInt64 = 42
        for _ in 0..<200 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let x = Int(seed % UInt64(width)), y = Int((seed >> 16) % UInt64(height))
            ctx.fill(CGRect(x: x, y: y, width: 3, height: 3))
        }
        return ctx.makeImage()!
    }

    func decodedSize(_ data: Data) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    T.run("jpeg quality is monotonic in bytes") {
        let cg = solidImage(width: 200, height: 200)
        let lo = ImageConvert.encode(cg, options: ImageConvertOptions(format: .jpeg, quality: 20))!
        let hi = ImageConvert.encode(cg, options: ImageConvertOptions(format: .jpeg, quality: 95))!
        T.expect(lo.count < hi.count, "q20 (\(lo.count)) < q95 (\(hi.count))")
        let size = decodedSize(hi)
        T.expectEqual(size?.0, 200)
        T.expectEqual(size?.1, 200)
    }

    T.run("resize keeps aspect, caps long edge, never upscales") {
        let cg = solidImage(width: 400, height: 100)
        let small = ImageConvert.resize(cg, maxLongEdge: 200)
        T.expectEqual(small.width, 200)
        T.expectEqual(small.height, 50)
        let same = ImageConvert.resize(cg, maxLongEdge: 800)
        T.expectEqual(same.width, 400)
        T.expectEqual(same.height, 100)
    }

    T.run("orientation 6 transposes dimensions") {
        let cg = solidImage(width: 100, height: 50)
        let rotated = ImageConvert.transformed(cg, orientation: 6)!
        T.expectEqual(rotated.width, 50)
        T.expectEqual(rotated.height, 100)
        let plain = ImageConvert.transformed(cg, orientation: 1)!
        T.expectEqual(plain.width, 100)
        T.expectEqual(plain.height, 50)
    }

    T.run("stripped output carries no EXIF/GPS keys") {
        let cg = solidImage(width: 64, height: 64)
        let data = ImageConvert.encode(cg, options: ImageConvertOptions(format: .jpeg, quality: 80, stripEXIF: true))!
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        // ImageIO always stamps pixel dimensions; privacy-relevant keys
        // (timestamps, camera, location) must be absent.
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        T.expectNil(exif[kCGImagePropertyExifDateTimeOriginal] as? String)
        T.expectNil(props[kCGImagePropertyGPSDictionary] as? [CFString: Any])
        T.expectNil(props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
    }

    T.run("core writers are available headlessly") {
        T.expect(ImageTargetFormat.writeAvailable(.jpeg))
        T.expect(ImageTargetFormat.writeAvailable(.png))
        T.expect(ImageTargetFormat.writeAvailable(.tiff))
    }

    T.run("convert entry round-trips a tmp PNG") {
        let cg = solidImage(width: 120, height: 90)
        guard let png = ImageConvert.encode(cg, options: ImageConvertOptions(format: .png)) else {
            T.expect(false, "png encode must succeed")
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("utilix-convert-test-\(UUID().uuidString).png")
        try! png.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let out = ImageConvert.convert(
            url: url,
            options: ImageConvertOptions(format: .jpeg, quality: 80, maxLongEdge: 60, stripEXIF: true))!
        let outSize = decodedSize(out)
        T.expectEqual(outSize?.0, 60)
        T.expectEqual(outSize?.1, 45)
    }

    T.run("preset matcher reads sliders, hand-tuning reads custom") {
        T.expectEqual(CompressorEngine.matchPreset(quality: 80, format: "jpeg",
                                                   maxLongEdge: 1920, stripEXIF: true), "web-photo")
        T.expectEqual(CompressorEngine.matchPreset(quality: 92, format: "jpeg",
                                                   maxLongEdge: nil, stripEXIF: true), "keep-original")
        T.expectEqual(CompressorEngine.matchPreset(quality: 77, format: "jpeg",
                                                   maxLongEdge: 1920, stripEXIF: true), "custom")
        T.expectEqual(CompressorEngine.matchPreset(quality: 80, format: "jpeg",
                                                   maxLongEdge: 1920, stripEXIF: false), "custom")
    }
}
#endif
