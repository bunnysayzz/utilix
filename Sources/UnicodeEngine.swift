import Foundation

// MARK: - Unicode inspector engine
//
// Paste a character (or short string): code points, official names,
// UTF-8/16 bytes, NFC/NFD forms, escapes, plus a hidden-character tripwire
// (zero-width/format chars that make "identical" strings differ).
// Pure Foundation (unicodeScalars + .toUnicodeName transform + SE-0211
// properties). No dependencies. Output is plain ASCII by design.
enum UnicodeEngine {
    static let maxChars = 8

    /// Official name via the ICU transform (NSHipster pattern): \N{...}.
    static func scalarName(_ scalar: Unicode.Scalar) -> String? {
        guard var escaped = "\(scalar)".applyingTransform(.toUnicodeName, reverse: false) else {
            return nil
        }
        guard escaped.hasPrefix("\\N{"), escaped.hasSuffix("}") else { return nil }
        escaped.removeFirst(3)
        escaped.removeLast(1)
        return escaped
    }

    /// True for characters with no visible glyph (format, control, joiners,
    /// variation selectors, tags): the "but it looks the same" culprits.
    static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if scalar.properties.isWhitespace, scalar != " " { return true }
        switch v {
        case 0x00AD, // soft hyphen
             0x034F, // combining grapheme joiner
             0x061C, // arabic letter mark
             0x115F...0x1160, 0x3164, 0xFFA0, // hangul fillers
             0x17B4...0x17B5, // khmer inherent vowels
             0x180B...0x180D, 0x180F, // mongolian FVS
             0x200B...0x200F, // zero-width space/joiners/marks
             0x202A...0x202E, // bidi embeddings/overrides
             0x2060...0x2064, 0x2066...0x206F, // word joiner, isolates
             0x3164, 0xFE00...0xFE0F, // variation selectors
             0xFEFF, // zero-width no-break space
             0xFFF0...0xFFF8, // unassigned specials
             0xE0000...0xE0FFF: // tags
            return true
        default:
            return scalar.properties.generalCategory == .format
                || scalar.properties.generalCategory == .control
        }
    }

    static func hexBytes(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    static func inspect(_ input: String) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DevToolsError.message("Paste a character or word")
        }
        var lines: [String] = []
        for ch in trimmed.prefix(maxChars) {
            let str = String(ch)
            lines.append("'\(str)'")
            for scalar in str.unicodeScalars {
                let code = String(format: "U+%04X", scalar.value)
                let name = scalarName(scalar) ?? "(no name)"
                lines.append("  \(code) - \(name)")
                let utf8 = Data(str.utf8)
                let utf16 = str.data(using: .utf16LittleEndian) ?? Data()
                lines.append("  UTF-8: \(hexBytes(utf8)) - UTF-16: \(hexBytes(utf16))")
                if isHidden(scalar) {
                    lines.append("  HIDDEN: invisible character (this is why lookalikes differ)")
                }
            }
        }
        if trimmed.count > maxChars {
            lines.append("(\(trimmed.count - maxChars) more characters, showing first \(maxChars))")
        }
        // Whole-string extras: normalization + escapes for the full input.
        let nfc = trimmed.precomposedStringWithCanonicalMapping
        let nfd = trimmed.decomposedStringWithCanonicalMapping
        if nfc != trimmed || nfd != trimmed {
            lines.append("NFC: \(nfc)")
            lines.append("NFD: \(nfd)")
        }
        let urlEscaped = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        if urlEscaped != trimmed {
            lines.append("URL-encoded: \(urlEscaped)")
        }
        return lines.joined(separator: "\n")
    }
}
