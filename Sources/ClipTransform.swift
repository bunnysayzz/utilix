import Foundation

// MARK: - ClipTransform
// Pure paste-time text transforms (Foundation-only). Applied when the user
// picks a variant from the Send-to/transform menu: the transformed text is
// what lands in the focused app, so a JSON blob or encoded URL pastes clean
// without a DevTools round-trip.
//
// Pattern adapted from Pastery text transforms + Pastebot filters: small,
// composable, single-purpose string ops with honest failure (nil) instead
// of pasting garbage.

enum ClipTransform: String, CaseIterable, Identifiable {
    case upper
    case lower
    case titleCase
    case trimCollapse
    case urlDecode
    case urlEncode
    case base64Decode
    case jsonPretty

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .upper: return "UPPERCASE"
        case .lower: return "lowercase"
        case .titleCase: return "Title Case"
        case .trimCollapse: return "Trim + collapse whitespace"
        case .urlDecode: return "URL-decode"
        case .urlEncode: return "URL-encode"
        case .base64Decode: return "Base64-decode"
        case .jsonPretty: return "Pretty-print JSON"
        }
    }

    var icon: String {
        switch self {
        case .upper: return "textformat.size.larger"
        case .lower: return "textformat.size.smaller"
        case .titleCase: return "textformat"
        case .trimCollapse: return "text.alignleft"
        case .urlDecode, .urlEncode: return "link"
        case .base64Decode: return "lock.open"
        case .jsonPretty: return "curlybraces"
        }
    }

    /// Transforms `text`, or returns nil when the transform does not apply
    /// (bad base64, non-JSON, …). Callers keep the original and surface a
    /// reason instead of pasting nil/empty.
    func apply(_ text: String) -> String? {
        switch self {
        case .upper:
            return text.uppercased()
        case .lower:
            return text.lowercased()
        case .titleCase:
            return text.capitalized
        case .trimCollapse:
            let lines = text.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let collapsed = lines.joined(separator: "\n")
            return collapsed.isEmpty ? nil : collapsed
        case .urlDecode:
            return text.removingPercentEncoding
        case .urlEncode:
            return text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
        case .base64Decode:
            let compact = text.filter { !$0.isWhitespace }
            guard let data = Data(base64Encoded: compact),
                  let out = String(data: data, encoding: .utf8),
                  !out.isEmpty else { return nil }
            return out
        case .jsonPretty:
            guard let data = text.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data),
                  JSONSerialization.isValidJSONObject(obj),
                  let pretty = try? JSONSerialization.data(
                    withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
                  let out = String(data: pretty, encoding: .utf8) else { return nil }
            return out
        }
    }
}

// MARK: - PasteVariantResolver
// Decides what Enter-with-modifier means for a row (Maccy Opt+Return
// paste-plain pattern). Pure: the view reads `optionHeld` from the key
// event and asks here, so the mapping is tested, not buried in a gesture.

enum PasteVariant: Equatable {
    case copyRich
    case pastePlain
    case transform(ClipTransform)
}

enum PasteVariantResolver {
    /// Default action for a row. Text-like payloads copy rich; images/files
    /// copy their objects (callers fall back to summary when data is gone).
    static func confirmVariant(optionHeld: Bool) -> PasteVariant {
        optionHeld ? .pastePlain : .copyRich
    }
}
