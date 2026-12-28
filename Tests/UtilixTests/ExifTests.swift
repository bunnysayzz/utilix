import Foundation
import ImageIO
import UniformTypeIdentifiers
#if DEBUG
@testable import UtilixCore

// EXIF inspector engine: curated rows, GPS coordinate, lossless strip.
// Fixtures are generated (JPEG with EXIF+GPS via CGImageDestination), so no
// binary fixtures ship.
func runExifTests() {

    func jpegWithMetadata() -> URL {
        let w = 32, h = 24
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let cg = ctx.makeImage()!
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("utilix-exif-\(UUID().uuidString).jpg")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        let exif: [CFString: Any] = [
            kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05",
            kCGImagePropertyExifISOSpeedRatings: [400],
        ]
        let gps: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: 48.8584,
            kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 2.2945,
            kCGImagePropertyGPSLongitudeRef: "E",
        ]
        let tiff: [CFString: Any] = [kCGImagePropertyTIFFMake: "TestCam"]
        CGImageDestinationAddImage(dest, cg, [
            kCGImagePropertyExifDictionary: exif,
            kCGImagePropertyGPSDictionary: gps,
            kCGImagePropertyTIFFDictionary: tiff,
        ] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return url
    }

    T.run("read curates rows and parses GPS") {
        let url = jpegWithMetadata()
        defer { try? FileManager.default.removeItem(at: url) }
        let info = try! ExifEngine.read(url: url)
        T.expect(info.rows.contains { $0.key == "Dimensions" && $0.value == "32 × 24" })
        T.expect(info.rows.contains { $0.key == "Make" && $0.value == "TestCam" })
        T.expect(info.rows.contains { $0.key == "ISO" && $0.value == "400" })
        T.expect(info.hasGPS)
        let coord = try! T.unwrap(info.coordinate)
        T.expect(abs(coord.latitude - 48.8584) < 0.0001 && abs(coord.longitude - 2.2945) < 0.0001)
        T.expect(ExifEngine.mapsURL(for: coord)?.absoluteString.contains("maps.apple.com") == true)
    }

    T.run("strip is lossless on pixels, fatal to metadata") {
        let url = jpegWithMetadata()
        defer { try? FileManager.default.removeItem(at: url) }
        let stripped = try! ExifEngine.strip(url: url)
        T.expect(!stripped.isEmpty)
        // Re-read the stripped bytes: pixels survive, metadata doesn't.
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("utilix-exif-stripped-\(UUID().uuidString).jpg")
        try! stripped.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let again = try! ExifEngine.read(url: tmp)
        T.expect(again.rows.contains { $0.key == "Dimensions" }, "pixels survive")
        T.expectFalse(again.hasGPS, "GPS gone")
        T.expectFalse(again.rows.contains { $0.key == "Make" }, "EXIF gone")
    }

    T.run("garbage and non-images refuse honestly") {
        let txt = FileManager.default.temporaryDirectory
            .appendingPathComponent("utilix-exif-\(UUID().uuidString).txt")
        try! "not an image".write(to: txt, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: txt) }
        do {
            _ = try ExifEngine.read(url: txt)
            T.expect(false, "text must throw")
        } catch {
            T.expect(true)
        }
        do {
            _ = try ExifEngine.strip(url: txt)
            T.expect(false, "strip must throw")
        } catch {
            T.expect(true)
        }
    }
}
#endif
