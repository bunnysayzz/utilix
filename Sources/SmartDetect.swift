import Foundation

// MARK: - SmartDetect
// Pure input classifier (Foundation-only). Inspects a string and suggests
// which utility/tool should handle it, ranked by confidence.
//
// Pattern adapted from DevUtils auto-detect (clipboard content preselects
// the compatible tool) + Alfred Universal Actions / Raycast Fallback
// Commands (selection-aware suggested action). Routing is a suggestion
// only: Enter on a row never performs a destructive action.

// Tool IDs here are stable string keys understood by the palette/devtools.
// They intentionally mirror DevTools registry ids + utility route ids.
struct DetectedTool: Equatable {
    var toolID: String
    var confidence: Double  // 0...1, higher = stronger match
    var label: String
}

enum SmartDetectRouter {
    /// Max bytes inspected. Longer inputs are prefix-scanned so per-keystroke
    /// classification stays cheap (same bug family as ConverterEngine regexes).
    static let maxScanBytes = 4 * 1024

    private static let base64Regex = try? NSRegularExpression(pattern: "^[A-Za-z0-9+/=_\\s]+$")
    private static let uuidRegex = try? NSRegularExpression(
        pattern: "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
    private static let jwtRegex = try? NSRegularExpression(
        pattern: "^[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]*$")
    private static let hexDigitsRegex = try? NSRegularExpression(pattern: "^[0-9a-fA-F]+$")
    private static let emailRegex = try? NSRegularExpression(
        pattern: "^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$")

    private static func matches(_ regex: NSRegularExpression?, _ s: String) -> Bool {
        guard let regex else { return false }
        return regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// Classifies `input`, returning suggestions sorted by confidence
    /// descending. Empty input yields no suggestions. Plain prose yields at
    /// most a low-confidence generic entry so the UI can stay quiet.
    static func detect(_ input: String) -> [DetectedTool] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let scanned: String
        if trimmed.utf8.count > maxScanBytes {
            // Prefix-scan: take a character-boundary-safe prefix.
            var prefix = trimmed.prefix(maxScanBytes)
            while prefix.utf8.count > maxScanBytes { prefix = prefix.dropLast() }
            scanned = String(prefix)
        } else {
            scanned = trimmed
        }

        var out: [DetectedTool] = []

        // Hex color (highest specificity: # + exact digit counts).
        if scanned.hasPrefix("#") {
            let digits = String(scanned.dropFirst())
            if [3, 4, 6, 8].contains(digits.count) && matches(hexDigitsRegex, digits) {
                out.append(DetectedTool(toolID: "colorPicker", confidence: 0.95, label: "Pick color"))
            }
        }
        // URL / link.
        if let url = URL(string: scanned), let scheme = url.scheme?.lowercased(),
           ["http", "https", "ftp"].contains(scheme), url.host != nil, !scanned.contains(" ") {
            out.append(DetectedTool(toolID: "qrURL", confidence: 0.9, label: "Make QR code"))
        }
        // Email.
        if !scanned.contains(" "), !scanned.contains("://"), matches(emailRegex, scanned) {
            out.append(DetectedTool(toolID: "qrEmail", confidence: 0.85, label: "Make QR code"))
        }
        // JWT (three base64url segments), checked before generic base64.
        if matches(jwtRegex, scanned), scanned.count >= 20 {
            out.append(DetectedTool(toolID: "jwt_decode", confidence: 0.9, label: "Decode JWT"))
        }
        // UUID.
        if matches(uuidRegex, scanned) {
            out.append(DetectedTool(toolID: "uuid", confidence: 0.9, label: "Inspect UUID"))
        }
        // JSON object/array.
        let looksJSON = (scanned.hasPrefix("{") && scanned.hasSuffix("}"))
            || (scanned.hasPrefix("[") && scanned.hasSuffix("]"))
        if looksJSON, let data = scanned.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) != nil {
            out.append(DetectedTool(toolID: "json_format", confidence: 0.92, label: "Format JSON"))
        }
        // Unix timestamp (9-13 digits, plausible range 2001-09-09 .. 2286).
        if scanned.range(of: "^[0-9]{9,13}$", options: .regularExpression) != nil,
           let value = Double(scanned) {
            let seconds = scanned.count > 10 ? value / 1000 : value
            if seconds >= 1_000_000_000, seconds <= 10_000_000_000 {
                out.append(DetectedTool(toolID: "timestamp", confidence: 0.88, label: "Convert timestamp"))
            }
        }
        // Base64 (long, valid alphabet, decodes). Low bar on purpose but
        // requires length so plain words never match.
        if scanned.count >= 16, !scanned.contains(" "),
           matches(base64Regex, scanned),
           Data(base64Encoded: scanned.filter { !$0.isWhitespace }) != nil {
            // Avoid claiming short numeric/word strings.
            if scanned.count >= 24 || scanned.hasSuffix("=") {
                out.append(DetectedTool(toolID: "base64_decode", confidence: 0.7, label: "Decode Base64"))
            }
        }
        // Hex number with 0x prefix.
        if scanned.lowercased().hasPrefix("0x"), scanned.count > 2 {
            let digits = String(scanned.dropFirst(2))
            if !digits.isEmpty, matches(hexDigitsRegex, digits) {
                out.append(DetectedTool(toolID: "baseConvert", confidence: 0.85, label: "Convert base"))
            }
        }

        // Deterministic ranking: confidence desc, then toolID asc.
        return out.sorted {
            if $0.confidence != $1.confidence { return $0.confidence > $1.confidence }
            return $0.toolID < $1.toolID
        }
    }
}
