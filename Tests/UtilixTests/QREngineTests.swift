import AppKit
import CoreImage
import Foundation

#if DEBUG
@testable import UtilixCore

// QR engine (audit phase 6). The three constants that used to be hard-wired
// (level H, 8x scale, PNG only) are now inputs, so what needs pinning is the
// geometry that keeps a code crisp and scannable, and the outputs that a user
// actually receives. The generator itself is CoreImage; the round trip through
// CIDetector below is what proves the rendered PNG is still a readable symbol
// after padding, whole-module scaling and PNG encoding.
func runQREngineTests() {

    let payload = "https://utilix.app/download?ref=audit"

    T.run("a generated matrix is a valid symbol shape with a finder pattern") {
        let matrix = try! T.unwrap(QREngine.matrix(for: payload, level: .quartile))
        // QR versions are 21 + 4n modules a side, and the generator's own
        // one-module border must be gone: the matrix is the symbol itself.
        T.expect(matrix.isWellFormed, "size \(matrix.size)")
        T.expect(matrix.hasLightOuterRing == false, "symbol edges are not padding")
        T.expectEqual(matrix.modules.count, matrix.size * matrix.size)
        // Finder pattern: dark ring, light separator, 3x3 dark core.
        // 7x7 finder: dark border, light ring, 3x3 dark core.
        T.expect(matrix.isDark(0, 0) && matrix.isDark(0, 6) && matrix.isDark(6, 0) && matrix.isDark(6, 6))
        T.expectFalse(matrix.isDark(1, 1))
        T.expect(matrix.isDark(2, 2) && matrix.isDark(2, 4) && matrix.isDark(4, 2))
        T.expect(matrix.isDark(3, 3))
        T.expectFalse(matrix.isDark(5, 5) || matrix.isDark(5, 3))
        // The separator that lets a reader find the symbol is a light row and
        // column at index 7 next to that finder.
        T.expect((0..<8).allSatisfy { !matrix.isDark(7, $0) }, "row 7 must be clear")
        T.expect((0..<8).allSatisfy { !matrix.isDark($0, 7) }, "column 7 must be clear")
        // Out-of-range reads stay false instead of trapping.
        T.expectFalse(matrix.isDark(-1, 0))
        T.expectFalse(matrix.isDark(0, matrix.size))
    }

    T.run("empty input and over-capacity input refuse instead of guessing") {
        T.expectNil(QREngine.matrix(for: "", level: .medium))
        T.expectNil(QREngine.matrix(for: "   \n ", level: .medium))
        // Level H tops out at 1,273 bytes; 5,000 characters cannot fit in any
        // version, and the UI has to hear about it rather than show a blank.
        T.expectNil(QREngine.matrix(for: String(repeating: "a", count: 5000), level: .high))
    }

    T.run("higher correction levels spend modules on recovery") {
        let long = String(repeating: "utilix ", count: 40)
        let low = try! T.unwrap(QREngine.matrix(for: long, level: .low))
        let high = try! T.unwrap(QREngine.matrix(for: long, level: .high))
        T.expect(high.size > low.size,
                 "H must be denser than L (\(high.size) vs \(low.size))")
        // Levels are real inputs, not decoration: same content, different symbol.
        T.expectNotEqual(low.modules, high.modules)
    }

    T.run("padding adds the quiet zone and leaves the symbol untouched") {
        let matrix = try! T.unwrap(QREngine.matrix(for: payload, level: .low))
        let padded = matrix.padded(quietZone: 4)
        T.expectEqual(padded.size, matrix.size + 8)
        T.expectEqual(matrix.padded(quietZone: 0), matrix)
        // The symbol sits inside the border, bit for bit.
        for row in 0..<matrix.size {
            for column in 0..<matrix.size {
                T.expectEqual(padded.isDark(row + 4, column + 4), matrix.isDark(row, column))
            }
        }
        // The border itself is white: every edge cell of the padded matrix.
        T.expectFalse((0..<padded.size).contains { padded.isDark(0, $0) || padded.isDark(padded.size - 1, $0) })
    }

    T.run("scaling uses whole modules so a code never renders blurry") {
        let matrix = QRMatrix(size: 25, modules: [Bool](repeating: false, count: 625))
        // 25 modules + 4+4 quiet = 33: 256/33 = 7 modules of 7px = 231px.
        T.expectEqual(matrix.moduleScale(fitting: 256, quietZone: 4), 7)
        T.expectEqual(matrix.pixelSize(moduleScale: 7, quietZone: 4), 231)
        // Without the quiet zone the same budget buys a bigger module.
        T.expectEqual(matrix.moduleScale(fitting: 256, quietZone: 0), 10)
        // A target smaller than the symbol still yields one pixel per module.
        T.expectEqual(matrix.moduleScale(fitting: 10, quietZone: 4), 1)
        T.expectEqual(matrix.moduleScale(fitting: 0, quietZone: 4), 1)
    }

    T.run("PNG export is a real image of the requested size") {
        let matrix = try! T.unwrap(QREngine.matrix(for: payload, level: .medium))
        let data = try! T.unwrap(matrix.pngData(fitting: 512, quietZone: 4))
        guard let rep = NSBitmapImageRep(data: data) else {
            T.fail("PNG did not decode")
            return
        }
        let scale = matrix.moduleScale(fitting: 512, quietZone: 4)
        let expected = matrix.pixelSize(moduleScale: scale, quietZone: 4)
        T.expectEqual(rep.pixelsWide, expected)
        T.expectEqual(rep.pixelsHigh, expected)
        T.expect(expected <= 512, "the export must fit the requested size: \(expected)")
        T.expect(expected > 256, "and must not fall far short of it: \(expected)")
    }

    T.run("the rendered PNG still decodes back to the same payload") {
        let matrix = try! T.unwrap(QREngine.matrix(for: payload, level: .quartile))
        let data = try! T.unwrap(matrix.pngData(fitting: 400, quietZone: 4))
        guard let image = CIImage(data: data) else {
            T.fail("PNG did not load as a CIImage")
            return
        }
        let detector = CIDetector(ofType: CIDetectorTypeQRCode,
                                  context: CIContext(),
                                  options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        let features = detector?.features(in: image) ?? []
        let payloads = features.compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        T.expectEqual(payloads.first, payload)
    }

    T.run("a symbol without its quiet zone loses the border but not the code") {
        let matrix = try! T.unwrap(QREngine.matrix(for: payload, level: .medium))
        let bare = try! T.unwrap(matrix.pngData(fitting: 256, quietZone: 0))
        let paddedData = try! T.unwrap(matrix.pngData(fitting: 256, quietZone: 4))
        T.expect(bare != paddedData)
        let bareEdge = NSBitmapImageRep(data: bare)?.pixelsWide ?? 0
        let paddedEdge = NSBitmapImageRep(data: paddedData)?.pixelsWide ?? 0
        // Both fit the budget; the margin is spent out of it, not added on top.
        T.expect(bareEdge <= 256 && paddedEdge <= 256, "\(bareEdge) / \(paddedEdge)")
        T.expect(bareEdge > 0 && paddedEdge > 0)
        // Whole modules either way, so neither is a fractional resize of the other.
        T.expectEqual(bareEdge % matrix.size, 0)
        T.expectEqual(paddedEdge % (matrix.size + 8), 0)
    }

    T.run("SVG export is vector, sized in modules, and covers every dark module") {
        let matrix = try! T.unwrap(QREngine.matrix(for: payload, level: .low))
        let svg = matrix.svgString(quietZone: 4, moduleScale: 10)
        T.expect(svg.hasPrefix("<svg"))
        T.expect(svg.hasSuffix("</svg>"))
        let edge = (matrix.size + 8) * 10
        T.expect(svg.contains("viewBox=\"0 0 \(edge) \(edge)\""))
        T.expect(svg.contains("shape-rendering=\"crispEdges\""))
        // One subpath per dark module, in both the matrix and the file.
        let subpaths = svg.components(separatedBy: "M").count - 1
        T.expectEqual(subpaths, matrix.darkCount)
        // Vector, not a rasterised embed.
        T.expectFalse(svg.contains("base64"))
        // Quiet zone honoured: the first subpath starts at or past 4 modules.
        if let first = svg.range(of: "<path d=\"M") {
            let rest = svg[first.upperBound...]
            let x = Int(rest.prefix(while: { $0.isNumber })) ?? -1
            T.expect(x >= 40, "the code must start after the quiet zone, saw \(x)")
        }
    }

    T.run("style controls what the export actually uses") {
        let bare = QRStyle(level: .low, exportSize: .small, keepsQuietZone: false)
        T.expectEqual(bare.quietZoneModules, 0)
        let margined = QRStyle(level: .high, exportSize: .large, keepsQuietZone: true)
        T.expectEqual(margined.quietZoneModules, QRStyle.quietZoneModules)
        let small = try! T.unwrap(QREngine.pngData(for: payload, style: bare))
        let large = try! T.unwrap(QREngine.pngData(for: payload, style: margined))
        let smallEdge = NSBitmapImageRep(data: small)?.pixelsWide ?? 0
        let largeEdge = NSBitmapImageRep(data: large)?.pixelsWide ?? 0
        T.expect(largeEdge > smallEdge, "\(largeEdge) should exceed \(smallEdge)")
        T.expect(smallEdge <= QRExportSize.small.rawValue)
        T.expect(largeEdge <= QRExportSize.large.rawValue)
        T.expectNil(QREngine.svgString(for: "", style: margined))
    }

    T.run("export names are filesystem-safe, distinctive and never empty") {
        let style = QRStyle(level: .quartile, exportSize: .medium, keepsQuietZone: true)
        let stem = QREngine.filenameStem(title: "Wi-Fi / Guest: 5th \"floor\"", content: "x", style: style)
        T.expectFalse(stem.contains("/"))
        T.expectFalse(stem.contains(":"))
        T.expectFalse(stem.contains("\""))
        T.expect(stem.contains("Q"), "the level is part of the name: \(stem)")
        // No title and no content still produces a usable name.
        T.expectEqual(QREngine.filenameStem(title: "  ", content: "", style: style), "qr-code-QR-Q")
        // A title too long for a name field is cut, never emitted whole.
        let long = QREngine.filenameStem(title: String(repeating: "t", count: 200), content: "x", style: style)
        T.expect(long.count < 70, "\(long.count) chars")
        // Different levels cannot collide on the same filename.
        let low = QREngine.filenameStem(title: "code", content: "x",
                                        style: QRStyle(level: .low, exportSize: .medium, keepsQuietZone: true))
        let high = QREngine.filenameStem(title: "code", content: "x",
                                         style: QRStyle(level: .high, exportSize: .medium, keepsQuietZone: true))
        T.expectNotEqual(low, high)
    }

    T.run("previews and exports come from the same matrix") {
        let style = QRStyle(level: .medium, exportSize: .small, keepsQuietZone: true)
        let image = try! T.unwrap(QREngine.image(for: payload, style: style))
        let png = try! T.unwrap(QREngine.pngData(for: payload, style: style))
        T.expectEqual(Int(image.size.width), NSBitmapImageRep(data: png)?.pixelsWide ?? -1)
    }

    /// A solid image stands in for a user's logo file.
    func solid(_ width: Int, _ height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height,
                                bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    T.run("logo plate is budgeted by the level and always centres exactly") {
        // Higher correction recovers more damage, so it may carry a bigger mark.
        T.expect(QRLogo.budgetPercent(level: .high) > QRLogo.budgetPercent(level: .low))
        T.expect(QRLogo.budgetPercent(level: .quartile) > QRLogo.budgetPercent(level: .medium))

        let matrix = try! T.unwrap(QREngine.matrix(for: payload, level: .quartile))

        for level in QRCorrectionLevel.allCases {
            let plate = QRLogo.plateModules(matrixSize: matrix.size, level: level)
            // Odd, because the symbol and the padded width are both odd: an odd
            // plate divides by two exactly, which is what puts it dead centre.
            T.expectEqual(plate % 2, 1, "plate for \(level.rawValue) was \(plate)")
            // Never wider than the level's own budget.
            let coverage = Double(plate * plate) / Double(matrix.size * matrix.size)
            T.expect(coverage <= Double(QRLogo.budgetPercent(level: level)) / 100 + 0.0001,
                     "\(level.rawValue) covers \(coverage)")
        }

        // The budget scales with the symbol: a version-40 code carries a bigger
        // mark than a version-1 one at the same level.
        T.expect(QRLogo.plateModules(matrixSize: 177, level: .high)
                 > QRLogo.plateModules(matrixSize: 21, level: .high))

        // Smallest symbol at the weakest level: nothing useful fits, and the
        // caller is told that rather than handed a 1-module dot.
        T.expectEqual(QRLogo.fit(matrixSize: 21, level: .low), .tooSmall)
        T.expectEqual(QRLogo.fit(matrixSize: matrix.size, level: .high), .comfortable)
        T.expectEqual(QRLogo.fit(matrixSize: 0, level: .high), .tooSmall)
    }

    T.run("logo geometry is centred and aspect-preserving") {
        // A wide logo fits by width, a tall one by height, both centred.
        let square = CGRect(x: 0, y: 0, width: 100, height: 100)
        let wide = QRLogoLayout.aspectFit(size: CGSize(width: 200, height: 50), into: square)
        T.expectEqual(wide.width, 100)
        T.expectEqual(wide.height, 25)
        T.expectEqual(wide.minY, 37.5)
        let tall = QRLogoLayout.aspectFit(size: CGSize(width: 50, height: 200), into: square)
        T.expectEqual(tall.height, 100)
        T.expectEqual(tall.width, 25)
        T.expectEqual(tall.minX, 37.5)
        // Degenerate input falls back to the rect instead of dividing by zero.
        T.expectEqual(QRLogoLayout.aspectFit(size: .zero, into: square), square)

        // Plate centring: symbol 25, margin 4 modules each side, plate 7, scale 4.
        let layout = QRLogoLayout.plate(matrixSize: 25, quietZone: 4, plateModules: 7, scale: 4)
        T.expectEqual(layout.edge, 132)
        T.expectEqual(layout.plate.width, 28)
        T.expectEqual(layout.plate.minX, 52)
        T.expectEqual(layout.plate.minX, layout.plate.minY)
        // One module of white between the plate edge and the artwork.
        T.expectEqual(layout.artwork.width, 20)
        T.expectEqual(layout.artwork.minX, 56)
    }

    T.run("a logo reaches both the PNG and the SVG, and nothing leaks without one") {
        let style = QRStyle(level: .high, exportSize: .medium, keepsQuietZone: true)
        let logo = QRLogo(image: solid(64, 64), fileData: Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]))

        let plain = try! T.unwrap(QREngine.pngData(for: payload, style: style))
        let withLogo = try! T.unwrap(QREngine.pngData(for: payload, style: style, logo: logo))
        T.expectNotEqual(plain, withLogo)
        // Same canvas size: a logo changes pixels, not the export size.
        T.expectEqual(NSBitmapImageRep(data: plain)?.pixelsWide, NSBitmapImageRep(data: withLogo)?.pixelsWide)

        let svg = try! T.unwrap(QREngine.svgString(for: payload, style: style, logo: logo))
        T.expect(svg.contains("<image"), "the vector export must carry the artwork")
        T.expect(svg.contains("data:image/png;base64,"))
        T.expect(svg.contains("preserveAspectRatio=\"xMidYMid meet\""))
        T.expect(svg.contains("fill=\"#ffffff\""), "the plate keeps modules off the artwork")

        // A logo with no file bytes (dropped image, unreadable path) still
        // renders as a plate, just without an embedded copy.
        let bare = QRLogo(image: solid(32, 32), fileData: nil)
        let bareSVG = try! T.unwrap(QREngine.svgString(for: payload, style: style, logo: bare))
        T.expectFalse(bareSVG.contains("<image"))
        T.expectFalse(bareSVG.contains("base64"))

        // Level L on a small symbol is sized out, so no logo layer is emitted at
        // all rather than a dot that would just damage the code.
        let tiny = QRStyle(level: .low, exportSize: .small, keepsQuietZone: true)
        let tinySVG = try! T.unwrap(QREngine.svgString(for: "hi", style: tiny, logo: logo))
        T.expectFalse(tinySVG.contains("<image"))
    }

    T.run("logo type sniffing names the data URI correctly") {
        T.expectEqual(QRLogoLayout.mimeType(for: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])), "image/png")
        T.expectEqual(QRLogoLayout.mimeType(for: Data([0xFF, 0xD8, 0xFF, 0xE0])), "image/jpeg")
        T.expectEqual(QRLogoLayout.mimeType(for: Data([0x47, 0x49, 0x46, 0x38])), "image/gif")
        T.expectEqual(QRLogoLayout.mimeType(for: Data([0x49, 0x49, 0x2A, 0x00])), "image/tiff")
        T.expectEqual(QRLogoLayout.mimeType(for: Data([0x00, 0x01])), "image/png")
        T.expectEqual(QRLogoLayout.mimeType(for: Data()), "image/png")
    }

    T.run("a whole-list export never overwrites a code with another code") {
        // Two codes titled the same, plus one whose name already carries a
        // suffix, plus a case variant: APFS compares names case-insensitively.
        let names = QREngine.uniqueFilenames(stems: ["Wi-Fi-QR-H", "Wi-Fi-QR-H", "wi-fi-qr-h", "Wi-Fi-QR-H-2"],
                                             fileExtension: "png")
        T.expectEqual(names.count, 4)
        T.expectEqual(Set(names.map { $0.lowercased() }).count, 4, "names collided: \(names)")
        T.expectEqual(names[0], "Wi-Fi-QR-H.png")
        T.expectEqual(names[1], "Wi-Fi-QR-H-2.png")
        T.expectEqual(names[2], "wi-fi-qr-h-3.png")
        T.expectEqual(names[3], "Wi-Fi-QR-H-2-2.png")
        // Distinct stems are untouched, and the extension is applied to each.
        let distinct = QREngine.uniqueFilenames(stems: ["a", "b"], fileExtension: "svg")
        T.expectEqual(distinct, ["a.svg", "b.svg"])
        T.expectEqual(QREngine.uniqueFilenames(stems: [], fileExtension: "png"), [])
    }

    T.run("the folder a panel leaves behind depends on what it chose") {
        let file = URL(fileURLWithPath: "/tmp/utilix-test/code.png")
        let folder = URL(fileURLWithPath: "/tmp/utilix-test")
        // A save panel names a file: the folder is the file's parent.
        T.expectEqual(UtilixPanelPresenter.directoryToRemember(chosen: file, isFolderPicker: false)?.path,
                      "/tmp/utilix-test")
        // A folder picker names the folder itself: remembering its parent would
        // open the next panel one level too high.
        T.expectEqual(UtilixPanelPresenter.directoryToRemember(chosen: folder, isFolderPicker: true)?.path,
                      "/tmp/utilix-test")
        // A cancelled panel changes nothing.
        T.expectNil(UtilixPanelPresenter.directoryToRemember(chosen: nil, isFolderPicker: true))

        // The classification behind it: folders only, never a mixed picker.
        // Booleans rather than panels on purpose: creating a real NSSavePanel
        // in the headless test host wakes the AppKit app object, and a later
        // test (data export) depends on it staying asleep.
        T.expect(UtilixPanelPresenter.isFolderPicker(canChooseDirectories: true, canChooseFiles: false))
        T.expectFalse(UtilixPanelPresenter.isFolderPicker(canChooseDirectories: true, canChooseFiles: true))
        T.expectFalse(UtilixPanelPresenter.isFolderPicker(canChooseDirectories: false, canChooseFiles: true))
    }
}
#endif
