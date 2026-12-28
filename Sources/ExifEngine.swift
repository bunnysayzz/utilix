import Foundation
import ImageIO
import CoreLocation

// MARK: - EXIF inspector engine
//
// Read view over CGImageSourceCopyPropertiesAtIndex: curated rows (file,
// camera, GPS, color) plus a lossless metadata strip (re-mux the image
// data through CGImageDestination with NO properties — pixels untouched,
// bytes identical modulo metadata). Pure + fixture-tested; the pane owns
// picking, panels, and saving.
enum ExifEngine {
    struct Row: Equatable {
        let group: String
        let key: String
        let value: String
    }

    /// Curated EXIF/TIFF/GPS rows in display order. Unknown/empty fields
    /// are skipped (the card shows what exists, never blank rows).
    static func read(url: URL) throws -> (rows: [Row], size: CGSize, hasGPS: Bool, coordinate: CLLocationCoordinate2D?) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw DevToolsError.message("\(url.lastPathComponent) is not a readable image")
        }
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            throw DevToolsError.message("No metadata found")
        }
        var rows: [Row] = []
        func pretty(_ value: Any) -> String {
            if let array = value as? [Any] {
                return array.map { "\($0)" }.joined(separator: ", ")
            }
            return "\(value)"
        }
        func add(_ group: String, _ key: String, _ value: Any?) {
            guard let value else { return }
            let text = pretty(value).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            rows.append(Row(group: group, key: key, value: text))
        }
        let width = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let height = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
        if width > 0, height > 0 {
            rows.append(Row(group: "File", key: "Dimensions", value: "\(width) × \(height)"))
        }
        rows.append(Row(group: "File", key: "Type", value: url.pathExtension.uppercased()))
        if let size = props[kCGImagePropertyFileSize] as? Int {
            rows.append(Row(group: "File", key: "Size", value: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)))
        }
        add("File", "Color model", props[kCGImagePropertyColorModel] as? String)
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            add("Camera", "Make", (props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake] as? String)
            add("Camera", "Model", (props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String)
            add("Camera", "Taken", exif[kCGImagePropertyExifDateTimeOriginal] as? String)
            add("Camera", "Exposure", exif[kCGImagePropertyExifExposureTime] as? Double)
            add("Camera", "F-number", exif[kCGImagePropertyExifFNumber] as? Double)
            add("Camera", "ISO", exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])
            add("Camera", "Focal length", exif[kCGImagePropertyExifFocalLength] as? Double)
            add("Camera", "Flash", (exif[kCGImagePropertyExifFlash] as? Int).map { $0 == 1 ? "Fired" : "Did not fire" })
        }
        var coordinate: CLLocationCoordinate2D? = nil
        if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
           let lat = gps[kCGImagePropertyGPSLatitude] as? Double,
           let lon = gps[kCGImagePropertyGPSLongitude] as? Double {
            let latRef = (gps[kCGImagePropertyGPSLatitudeRef] as? String) ?? "N"
            let lonRef = (gps[kCGImagePropertyGPSLongitudeRef] as? String) ?? "E"
            let signedLat = latRef.uppercased() == "S" ? -lat : lat
            let signedLon = lonRef.uppercased() == "W" ? -lon : lon
            coordinate = CLLocationCoordinate2D(latitude: signedLat, longitude: signedLon)
            rows.append(Row(group: "Location", key: "GPS",
                            value: String(format: "%.5f, %.5f", signedLat, signedLon)))
        }
        return (rows, CGSize(width: width, height: height), coordinate != nil, coordinate)
    }

    /// Apple Maps link for a coordinate (the pane's "Open in Maps" row).
    static func mapsURL(for coordinate: CLLocationCoordinate2D) -> URL? {
        URL(string: "https://maps.apple.com/?ll=\(coordinate.latitude),\(coordinate.longitude)")
    }

    /// Lossless strip: re-mux image data with zero properties (pixels
    /// untouched). Throws honestly on unreadable input or failed finalize.
    static func strip(url: URL) throws -> Data {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let uti = CGImageSourceGetType(source),
              CGImageSourceGetCount(source) > 0 else {
            throw DevToolsError.message("\(url.lastPathComponent) is not a readable image")
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, uti, CGImageSourceGetCount(source), nil) else {
            throw DevToolsError.message("Couldn't prepare the stripped file")
        }
        for i in 0..<CGImageSourceGetCount(source) {
            guard let cg = CGImageSourceCreateImageAtIndex(source, i, nil) else {
                throw DevToolsError.message("Couldn't read frame \(i + 1)")
            }
            CGImageDestinationAddImage(dest, cg, nil)
        }
        guard CGImageDestinationFinalize(dest) else {
            throw DevToolsError.message("Couldn't finalize the stripped file")
        }
        return data as Data
    }
}
