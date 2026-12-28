import Foundation

// MARK: - ColorIntel
// Pure color intelligence (Foundation-only). Parses web color strings,
// scores WCAG 2.1 contrast, and simulates the three common dichromacies
// (Sip/Pika pattern: contrast + blindness belong in the picker, not a
// separate audit tool). sRGB math throughout (matches the eyedropper).

struct RGBColor: Equatable {
    var r, g, b: Double  // 0...1 sRGB

    init(r: Double, g: Double, b: Double) {
        self.r = min(max(r, 0), 1)
        self.g = min(max(g, 0), 1)
        self.b = min(max(b, 0), 1)
    }

    var hex: String {
        String(format: "#%02X%02X%02X",
               Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    /// HSL (h 0...360, s/l 0...1).
    var hsl: (h: Double, s: Double, l: Double) {
        let mx = max(r, g, b), mn = min(r, g, b)
        let l = (mx + mn) / 2
        guard mx != mn else { return (0, 0, l) }
        let d = mx - mn
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        var h: Double
        if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) }
        else if mx == g { h = (b - r) / d + 2 }
        else { h = (r - g) / d + 4 }
        h *= 60
        if h < 0 { h += 360 }
        return (h, s, l)
    }
}

enum ColorIntel {
    /// Parses #RGB/#RRGGBB/#RRGGBBAA (alpha dropped), rgb(…), and a small
    /// named set. Nil = not a color (callers stay quiet).
    static func parse(_ s: String) -> RGBColor? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.hasPrefix("#") {
            let digits = String(t.dropFirst())
            guard [3, 6, 8].contains(digits.count),
                  digits.allSatisfy({ $0.isHexDigit }) else { return nil }
            let full: String
            if digits.count == 3 {
                full = digits.map { String(repeating: $0, count: 2) }.joined()
            } else {
                full = String(digits.prefix(6))
            }
            guard let v = UInt64(full, radix: 16) else { return nil }
            return RGBColor(r: Double((v >> 16) & 0xFF) / 255,
                            g: Double((v >> 8) & 0xFF) / 255,
                            b: Double(v & 0xFF) / 255)
        }
        if t.hasPrefix("rgb("), t.hasSuffix(")") {
            let inner = t.dropFirst(4).dropLast()
            let parts = inner.split(separator: ",").compactMap {
                Double($0.trimmingCharacters(in: .whitespaces))
            }
            guard parts.count == 3, parts.allSatisfy({ $0 >= 0 && $0 <= 255 }) else { return nil }
            return RGBColor(r: parts[0] / 255, g: parts[1] / 255, b: parts[2] / 255)
        }
        let named: [String: RGBColor] = [
            "black": RGBColor(r: 0, g: 0, b: 0),
            "white": RGBColor(r: 1, g: 1, b: 1),
            "red": RGBColor(r: 1, g: 0, b: 0),
            "green": RGBColor(r: 0, g: 0.5, b: 0),
            "blue": RGBColor(r: 0, g: 0, b: 1),
        ]
        return named[t]
    }

    private static func luminance(_ c: RGBColor) -> Double {
        func lin(_ v: Double) -> Double {
            v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
    }

    /// WCAG 2.1 contrast ratio (1...21). Black/white = 21.
    static func contrastRatio(_ a: RGBColor, _ b: RGBColor) -> Double {
        let l1 = luminance(a), l2 = luminance(b)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    struct ContrastVerdict: Equatable {
        var ratio: Double
        var aaNormal: Bool   // ≥ 4.5
        var aaLarge: Bool    // ≥ 3.0
        var aaaNormal: Bool  // ≥ 7.0
    }

    static func contrast(_ a: RGBColor, _ b: RGBColor) -> ContrastVerdict {
        let r = contrastRatio(a, b)
        return ContrastVerdict(ratio: r, aaNormal: r >= 4.5, aaLarge: r >= 3.0, aaaNormal: r >= 7.0)
    }

    /// One-click fix direction: returns black or white, whichever contrasts
    /// more with `background` (Sip Fix pattern, text-color edition).
    static func bestTextColor(on background: RGBColor) -> RGBColor {
        let black = RGBColor(r: 0, g: 0, b: 0), white = RGBColor(r: 1, g: 1, b: 1)
        return contrastRatio(white, background) >= contrastRatio(black, background) ? white : black
    }

    enum BlindnessKind: String, CaseIterable {
        case protanopia, deuteranopia, tritanopia

        /// Short form for the picker's three-swatch row.
        var label: String {
            switch self {
            case .protanopia: return "Protan"
            case .deuteranopia: return "Deutan"
            case .tritanopia: return "Tritan"
            }
        }
    }

    /// Machado et al. (2009) simulation matrices (sRGB, severity 1.0).
    static func simulate(_ c: RGBColor, _ kind: BlindnessKind) -> RGBColor {
        let m: [[Double]]
        switch kind {
        case .protanopia: m = [[0.567, 0.433, 0], [0.558, 0.442, 0], [0, 0.242, 0.758]]
        case .deuteranopia: m = [[0.625, 0.375, 0], [0.7, 0.3, 0], [0, 0.3, 0.7]]
        case .tritanopia: m = [[0.95, 0.05, 0], [0, 0.433, 0.567], [0, 0.475, 0.525]]
        }
        let v = [c.r, c.g, c.b]
        return RGBColor(
            r: m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2],
            g: m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2],
            b: m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2])
    }
}

// MARK: - ColorPalette
// Named palette (Sip collections pattern): Codable for persistence +
// export, dedupe on add, hex validation at the boundary.

struct ColorPalette: Equatable, Codable, Identifiable {
    var id: UUID = UUID()
    var name: String
    var hexes: [String] = []

    /// Adds a hex color. Returns false for invalid hex or duplicates.
    mutating func add(_ hex: String) -> Bool {
        let t = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard ColorIntel.parse(t) != nil,
              !hexes.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) else {
            return false
        }
        hexes.append(t)
        return true
    }

    /// CSS variables export. A real `:root { … }` block: the previous form
    /// emitted `:root --name-0: #FFF;` per line, which is not valid CSS, and
    /// the picker now hands this string straight to the clipboard (audit CP2).
    func cssVariables(prefix: String = "utilix") -> String {
        let body = hexes.enumerated()
            .map { "  --\(prefix)-\($0.offset): \($0.element);" }
            .joined(separator: "\n")
        return ":root {\n\(body)\n}"
    }
}
