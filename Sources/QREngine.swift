import AppKit
import CoreImage
import Foundation
import ImageIO

// MARK: - QREngine
//
// QR generation used to be five lines inside Utilities with three constants
// baked in: error correction always H, scale always 8x, PNG only, and no quiet
// zone (audit S5). Everything here is derived from one thing, the module
// matrix, so the preview, the PNG and the SVG cannot disagree.
//
// The matrix comes from CoreImage's CIQRCodeGenerator rendered at one pixel per
// module. That render is the only impure step; padding, pixel-exact scaling,
// PNG encoding and SVG output are pure functions of the matrix and are unit
// tested.
//
// Error-correction levels and the quiet zone are UTS #51 (QR Code) rules:
// levels L/M/Q/H recover roughly 7/15/25/30% of the symbol, and a symbol needs
// the surrounding quiet zone for readers to find it.

/// UTS #51 error-correction level.
enum QRCorrectionLevel: String, CaseIterable, Identifiable {
    case low = "L"
    case medium = "M"
    case quartile = "Q"
    case high = "H"

    var id: String { rawValue }
    var label: String { rawValue }

    /// What the level costs and buys, in the user's terms.
    var detail: String {
        switch self {
        case .low: return "Smallest code, recovers ~7% damage"
        case .medium: return "Recovers ~15% damage"
        case .quartile: return "Recovers ~25% damage"
        case .high: return "Recovers ~30% damage, largest code"
        }
    }

    static let defaultsKey = "utilix_qr_level"

    /// One persisted value shared by every surface (composer, palette command,
    /// Settings).
    static var selected: QRCorrectionLevel {
        get {
            guard let raw = UserDefaults.standard.string(forKey: defaultsKey),
                  let level = QRCorrectionLevel(rawValue: raw) else { return .quartile }
            return level
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}

/// Export edge length in pixels. Exports are scaled by whole modules, so the
/// final image is never blurry and never off by a pixel.
enum QRExportSize: Int, CaseIterable, Identifiable {
    case small = 256
    case medium = 512
    case large = 1024

    var id: Int { rawValue }
    var label: String { "\(rawValue)px" }

    static let defaultsKey = "utilix_qr_size"

    static var selected: QRExportSize {
        get {
            guard let raw = UserDefaults.standard.object(forKey: defaultsKey) as? Int,
                  let size = QRExportSize(rawValue: raw) else { return .medium }
            return size
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}

/// Everything a generated code carries. Read at generation and at export time,
/// so a code saved later is exported with the settings shown in the pane.
struct QRStyle: Equatable {
    var level: QRCorrectionLevel
    var exportSize: QRExportSize
    var keepsQuietZone: Bool

    /// UTS #51 requires four modules of quiet zone; without it many readers
    /// simply will not see the symbol, which is why the toggle says so.
    static let quietZoneModules = 4

    static let marginKey = "utilix_qr_margin"

    static var keptQuietZoneByDefault: Bool {
        get {
            guard UserDefaults.standard.object(forKey: marginKey) != nil else { return true }
            return UserDefaults.standard.bool(forKey: marginKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: marginKey) }
    }

    /// The settings as they stand right now.
    init(level: QRCorrectionLevel = .selected,
         exportSize: QRExportSize = .selected,
         keepsQuietZone: Bool = QRStyle.keptQuietZoneByDefault) {
        self.level = level
        self.exportSize = exportSize
        self.keepsQuietZone = keepsQuietZone
    }

    var quietZoneModules: Int { keepsQuietZone ? Self.quietZoneModules : 0 }
}

// MARK: - QRLogo
//
// A centred logo is the other half of the error-correction control (audit
// batch 8, QR P2): the symbol survives losing the modules the plate covers.
// Two rules keep it honest rather than decorative:
//
// * The plate is sized from the level's recovery budget, halved. A logo is
//   deliberate damage, and the other half of the budget belongs to the print,
//   the smudge and the camera angle.
// * The plate is an odd number of modules, so it lands dead centre. A symbol is
//   always an odd number of modules wide (21 + 4 per version) and the quiet
//   zone is an even 0 or 4, so the padded width is odd too and an odd plate
//   divides by two exactly. That is why no offset maths is needed below.
//
// Under five modules the plate is a dot rather than a mark, and the pane says so
// instead of drawing one.

enum QRLogoFit: Equatable {
    /// Sized out: at this level a logo would have to be too small to read.
    case tooSmall
    /// A few modules across: fine at small print, not from a distance.
    case tight
    case comfortable
}

/// Aspect-preserving fit of one size inside a rect, centred. Shared by the
/// raster and the vector path so both put the artwork in the same place.
enum QRLogoLayout {
    static func aspectFit(size: CGSize, into rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0,
              rect.width > 0, rect.height > 0 else { return rect }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let width = size.width * scale
        let height = size.height * scale
        return CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2,
                      width: width, height: height)
    }

    /// The white plate at its scale, and the rectangle the artwork sits in
    /// (one module of white on every side so modules never touch the image).
    static func plate(matrixSize: Int, quietZone: Int, plateModules: Int,
                      scale: Int) -> (plate: CGRect, artwork: CGRect, edge: CGFloat) {
        let padded = matrixSize + max(0, quietZone) * 2
        let edge = CGFloat(padded * max(1, scale))
        let plateEdge = CGFloat(max(0, plateModules) * max(1, scale))
        let origin = (edge - plateEdge) / 2
        let plate = CGRect(x: origin, y: origin, width: plateEdge, height: plateEdge)
        let inset = CGFloat(max(1, scale))
        return (plate, plate.insetBy(dx: inset, dy: inset), edge)
    }

    /// PNG/JPEG/GIF/TIFF sniffing for the SVG data URI. Anything else is
    /// declared PNG, which is what every reader will be handed by the app.
    static func mimeType(for data: Data) -> String {
        let bytes = [UInt8](data.prefix(8))
        if bytes.count >= 8, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E { return "image/png" }
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8 { return "image/jpeg" }
        if bytes.count >= 3, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46 { return "image/gif" }
        if bytes.count >= 4, bytes[0] == 0x49, bytes[1] == 0x49, bytes[2] == 0x2A { return "image/tiff" }
        if bytes.count >= 4, bytes[0] == 0x4D, bytes[1] == 0x4D, bytes[2] == 0x00 { return "image/tiff" }
        return "image/png"
    }
}

/// What a whole-list export wrote, so the pane can report it honestly instead
/// of claiming success over a folder it could not write to.
struct QRBatchExportReport: Equatable {
    var folderPath: String
    var fileCount: Int
    var failures: [String]
}

/// A logo already decoded, with the plate it needs on a given symbol.
struct QRLogo {
    /// UserDefaults key for the chosen logo file. One value shared by the pane,
    /// the palette and the next launch.
    static let defaultsKey = "utilix_qr_logo_path"

    let image: CGImage
    /// Raw file bytes, kept for the SVG data URI (empty when the logo came
    /// from somewhere that has no file behind it).
    var fileData: Data?

    init(image: CGImage, fileData: Data? = nil) {
        self.image = image
        self.fileData = fileData
    }

    /// Half of what the level recovers, in percent of the symbol's area.
    /// L/M/Q/H recover about 7/15/25/30, so the plate gets 3/7/12/15.
    static func budgetPercent(level: QRCorrectionLevel) -> Int {
        switch level {
        case .low: return 3
        case .medium: return 7
        case .quartile: return 12
        case .high: return 15
        }
    }

    /// Plate side in modules for a symbol, forced odd so it centres exactly.
    static func plateModules(matrixSize: Int, level: QRCorrectionLevel) -> Int {
        guard matrixSize > 0 else { return 0 }
        let budget = Double(budgetPercent(level: level)) / 100
        let maxArea = Double(matrixSize * matrixSize) * budget
        var side = Int(maxArea.squareRoot())
        if side % 2 == 0 { side -= 1 }
        return max(0, side)
    }

    /// Five modules is the smallest plate that still reads as an image (one
    /// module of that is the white gap, leaving four for the artwork).
    static let minimumPlateModules = 5
    static let comfortablePlateModules = 9

    static func fit(matrixSize: Int, level: QRCorrectionLevel) -> QRLogoFit {
        let plate = plateModules(matrixSize: matrixSize, level: level)
        if plate < minimumPlateModules { return .tooSmall }
        if plate < comfortablePlateModules { return .tight }
        return .comfortable
    }
}

/// One generated symbol as modules: row-major, `size` per side, one Bool each.
struct QRMatrix: Equatable {
    let size: Int
    let modules: [Bool]

    var darkCount: Int { modules.lazy.filter { $0 }.count }

    func isDark(_ row: Int, _ column: Int) -> Bool {
        guard row >= 0, column >= 0, row < size, column < size else { return false }
        return modules[row * size + column]
    }

    /// A real QR symbol is 21 modules a side and grows by 4 per version. This
    /// is the invariant that tells a symbol from a generator's padded output.
    var isWellFormed: Bool { size >= 21 && (size - 21) % 4 == 0 }

    /// True when every module on the outermost ring is light, i.e. the ring is
    /// padding rather than part of the symbol.
    var hasLightOuterRing: Bool {
        guard size > 2 else { return false }
        for index in 0..<size {
            if isDark(0, index) || isDark(size - 1, index)
                || isDark(index, 0) || isDark(index, size - 1) {
                return false
            }
        }
        return true
    }

    /// The symbol without its outermost module ring.
    func trimmedByOneModule() -> QRMatrix {
        guard size > 2 else { return self }
        let inner = size - 2
        var trimmed = [Bool](repeating: false, count: inner * inner)
        for row in 0..<inner {
            for column in 0..<inner {
                trimmed[row * inner + column] = isDark(row + 1, column + 1)
            }
        }
        return QRMatrix(size: inner, modules: trimmed)
    }

    /// Same symbol with a white quiet zone of `quietZone` modules around it.
    func padded(quietZone: Int) -> QRMatrix {
        let border = max(0, quietZone)
        guard border > 0 else { return self }
        let total = size + border * 2
        var padded = [Bool](repeating: false, count: total * total)
        for row in 0..<size {
            for column in 0..<size where isDark(row, column) {
                padded[(row + border) * total + (column + border)] = true
            }
        }
        return QRMatrix(size: total, modules: padded)
    }

    /// Whole-module scale that fits `targetEdge`: fractional scaling is what
    /// produces a soft, hard-to-scan code.
    func moduleScale(fitting targetEdge: Int, quietZone: Int = QRStyle.quietZoneModules) -> Int {
        let total = size + max(0, quietZone) * 2
        guard total > 0 else { return 1 }
        return max(1, targetEdge / total)
    }

    /// Final edge length for a scale, so callers can print what they got.
    func pixelSize(moduleScale scale: Int, quietZone: Int = QRStyle.quietZoneModules) -> Int {
        (size + max(0, quietZone) * 2) * max(1, scale)
    }

    /// PNG bytes: white background, one filled rect per dark module, drawn with
    /// no interpolation, plus the centred logo plate when one is given. Nil only
    /// when CoreGraphics refuses the bitmap.
    func pngData(fitting targetEdge: Int, quietZone: Int = QRStyle.quietZoneModules,
                 logo: QRLogo? = nil, level: QRCorrectionLevel = .quartile) -> Data? {
        let padded = padded(quietZone: quietZone)
        let scale = moduleScale(fitting: targetEdge, quietZone: quietZone)
        let edge = padded.size * scale
        guard edge > 0, scale > 0 else { return nil }
        guard let context = CGContext(data: nil,
                                      width: edge,
                                      height: edge,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            return nil
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: edge, height: edge))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for row in 0..<padded.size {
            for column in 0..<padded.size where padded.isDark(row, column) {
                // CoreGraphics' origin is bottom-left; flip the row so the
                // symbol is not upside down.
                context.fill(CGRect(x: column * scale,
                                    y: (padded.size - 1 - row) * scale,
                                    width: scale,
                                    height: scale))
            }
        }
        if let logo {
            let plateModules = QRLogo.plateModules(matrixSize: size, level: level)
            if plateModules >= 3 {
                let layout = QRLogoLayout.plate(matrixSize: size, quietZone: quietZone,
                                                plateModules: plateModules, scale: scale)
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(layout.plate)
                let artwork = QRLogoLayout.aspectFit(
                    size: CGSize(width: logo.image.width, height: logo.image.height),
                    into: layout.artwork)
                context.draw(logo.image, in: artwork)
            }
        }
        guard let image = context.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        // 1 point per pixel: without this the PNG would claim 2x on Retina and
        // open at half the pixels the user asked for.
        rep.size = NSSize(width: edge, height: edge)
        return rep.representation(using: .png, properties: [:])
    }

    /// Vector output: one path of square subpaths, which is a fraction of the
    /// size of thousands of `<rect>` elements and scales to any print size.
    func svgString(quietZone: Int = QRStyle.quietZoneModules, moduleScale scale: Int = 8,
                   logo: QRLogo? = nil, level: QRCorrectionLevel = .quartile) -> String {
        let padded = padded(quietZone: quietZone)
        let unit = max(1, scale)
        let edge = padded.size * unit
        var path = ""
        for row in 0..<padded.size {
            for column in 0..<padded.size where padded.isDark(row, column) {
                let x = column * unit
                let y = row * unit
                path += "M\(x) \(y)h\(unit)v\(unit)h-\(unit)z"
            }
        }
        // The logo travels inside the file as a data URI, so the SVG stays one
        // self-contained document that prints anywhere (an href to a local file
        // would break the moment the SVG is mailed or moved).
        var logoLayer = ""
        if let logo, let data = logo.fileData, !data.isEmpty,
           QRLogo.fit(matrixSize: size, level: level) != .tooSmall {
            let plateModules = QRLogo.plateModules(matrixSize: size, level: level)
            let layout = QRLogoLayout.plate(matrixSize: size, quietZone: quietZone,
                                            plateModules: plateModules, scale: unit)
            let plateX = layout.plate.minX, plateY = layout.plate.minY
            let plateSize = layout.plate.width
            logoLayer = """
            <rect x="\(plateX)" y="\(plateY)" width="\(plateSize)" height="\(plateSize)" fill="#ffffff"/>\
            <image x="\(plateX)" y="\(plateY)" width="\(plateSize)" height="\(plateSize)" \
            preserveAspectRatio="xMidYMid meet" href="data:\(QRLogoLayout.mimeType(for: data));base64,\(data.base64EncodedString())"/>\

            """
        }
        return """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" \
        width="\(edge)" height="\(edge)" viewBox="0 0 \(edge) \(edge)" shape-rendering="crispEdges">\
        <rect width="\(edge)" height="\(edge)" fill="#ffffff"/>\
        <path d="\(path)" fill="#000000"/>\
        \(logoLayer)</svg>
        """
    }
}

enum QREngine {

    /// The module matrix for `text`. Nil for empty input or when the generator
    /// refuses (too much data for the chosen level is the real case).
    static func matrix(for text: String, level: QRCorrectionLevel = .selected) -> QRMatrix? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue(level.rawValue, forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }

        let extent = output.extent.integral
        let size = Int(extent.width)
        guard size > 0, size == Int(extent.height) else { return nil }

        // One pixel per module: the generator's own output, not a resampled
        // guess. Anything larger would have to be sampled back down, which is
        // how a QR gets rounded corners and stops scanning.
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let context = CIContext(options: [.useSoftwareRenderer: false])
        context.render(output,
                       toBitmap: &pixels,
                       rowBytes: size * 4,
                       bounds: extent,
                       format: .RGBA8,
                       colorSpace: CGColorSpaceCreateDeviceRGB())

        var modules = [Bool](repeating: false, count: size * size)
        for index in 0..<(size * size) where pixels[index * 4] < 128 {
            modules[index] = true
        }

        // CIQRCodeGenerator renders a one-module white border into its output
        // (a 33-module symbol comes back as 35, with the finder pattern at
        // row 1). Strip it so the matrix is the symbol itself: the quiet zone
        // is the caller's decision, and leaving the generator's border in would
        // silently double it and misreport the module count.
        var matrix = QRMatrix(size: size, modules: modules)
        while !matrix.isWellFormed, matrix.hasLightOuterRing, matrix.size > 21 {
            matrix = matrix.trimmedByOneModule()
        }
        return matrix
    }

    /// Pre-composed image for the pane's preview and clipboard.
    static func image(for text: String, style: QRStyle = QRStyle(), logo: QRLogo? = nil) -> NSImage? {
        guard let data = pngData(for: text, style: style, logo: logo) else { return nil }
        return NSImage(data: data)
    }

    static func pngData(for text: String, style: QRStyle = QRStyle(), logo: QRLogo? = nil) -> Data? {
        guard let matrix = matrix(for: text, level: style.level) else { return nil }
        return matrix.pngData(fitting: style.exportSize.rawValue,
                              quietZone: style.quietZoneModules,
                              logo: logo,
                              level: style.level)
    }

    static func svgString(for text: String, style: QRStyle = QRStyle(), logo: QRLogo? = nil) -> String? {
        guard let matrix = matrix(for: text, level: style.level) else { return nil }
        return matrix.svgString(quietZone: style.quietZoneModules, logo: logo, level: style.level)
    }

    /// Decodes a logo file at a bounded size (512 px on the long edge). A logo
    /// is drawn into a plate a few dozen pixels wide, so decoding a 6000 px
    /// photo in full only costs memory.
    static func logo(fromFileAt url: URL, maxPixel: Int = 512) -> QRLogo? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        // Bound the bytes that go into the SVG data URI too: past 2 MB the
        // document stops being something a reader wants to open.
        let data = try? Data(contentsOf: url, options: [.mappedIfSafe])
        let bounded = data.flatMap { $0.count <= 2 * 1024 * 1024 ? $0 : nil }
        return QRLogo(image: image, fileData: bounded)
    }

    /// Filenames for a whole-list export, de-duplicated the way Finder and APFS
    /// compare names (case-insensitively), so two codes titled "Wi-Fi" cannot
    /// silently overwrite each other in the chosen folder.
    static func uniqueFilenames(stems: [String], fileExtension ext: String) -> [String] {
        var used = Set<String>()
        var out: [String] = []
        for stem in stems {
            var candidate = "\(stem).\(ext)"
            var suffix = 2
            while used.contains(candidate.lowercased()) {
                candidate = "\(stem)-\(suffix).\(ext)"
                suffix += 1
            }
            used.insert(candidate.lowercased())
            out.append(candidate)
        }
        return out
    }

    /// Filename stem for an export: the user's title, cleaned for the
    /// filesystem, never empty, with the level and pixel size so two exports of
    /// the same code at different settings do not silently collide.
    static func filenameStem(title: String, content: String,
                             style: QRStyle, matrix: QRMatrix? = nil) -> String {
        var stem = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if stem.isEmpty {
            stem = content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Same rule as the rest of the app's file naming: nothing that Finder
        // or a shell has to escape.
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        stem = stem.components(separatedBy: illegal).joined(separator: "-")
        stem = stem.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if stem.count > 40 { stem = String(stem.prefix(40)) }
        if stem.isEmpty { stem = "qr-code" }
        let modules = matrix?.size
        return "\(stem)-QR-\(style.level.rawValue)\(modules.map { "-\($0)mod" } ?? "")"
    }
}
