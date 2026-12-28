import Foundation

// MARK: - JwtDecodeEngine
// Pure JWT decoder (Foundation-only). Offline like DevUtils: splits the
// three base64url segments, pretty-prints header + payload, flags expiry.
// Never verifies the signature, the output says so explicitly, so an
// unverified token is never mistaken for a trusted one.

struct JwtDecoded: Equatable {
    var headerJSON: String
    var payloadJSON: String
    var hasSignature: Bool
    /// True when `exp` exists and lies in the past; nil when no exp claim.
    var expired: Bool?
    var expiresDescription: String?
}

enum JwtDecodeEngine {
    static func decode(_ token: String) throws -> JwtDecoded {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = t.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else {
            throw JwtDecodeError.message("Enter a JWT (header.payload.signature)")
        }
        let headerData = try b64url(parts[0], what: "header")
        let payloadData = try b64url(parts[1], what: "payload")
        guard let headerObj = try? JSONSerialization.jsonObject(with: headerData),
              let payloadObj = try? JSONSerialization.jsonObject(with: payloadData),
              let payload = payloadObj as? [String: Any] else {
            throw JwtDecodeError.message("JWT header/payload are not JSON")
        }
        let headerJSON = pretty(headerObj)
        let payloadJSON = pretty(payloadObj)
        var expired: Bool? = nil
        var expiresDescription: String? = nil
        if let exp = (payload["exp"] as? NSNumber)?.doubleValue {
            let date = Date(timeIntervalSince1970: exp)
            expired = date < Date()
            let fmt = ISO8601DateFormatter()
            expiresDescription = fmt.string(from: date)
        }
        return JwtDecoded(headerJSON: headerJSON, payloadJSON: payloadJSON,
                          hasSignature: !parts[2].isEmpty,
                          expired: expired, expiresDescription: expiresDescription)
    }

    static func render(_ d: JwtDecoded) -> String {
        var out = "Header\n\(d.headerJSON)\n\nPayload\n\(d.payloadJSON)"
        if let expired = d.expired {
            out += "\n\nExpires: \(d.expiresDescription ?? "?") (\(expired ? "EXPIRED" : "valid"))"
        }
        out += d.hasSignature
            ? "\nSignature present, NOT verified locally."
            : "\nNo signature segment."
        return out
    }

    private static func b64url(_ s: String, what: String) throws -> Data {
        var base = s.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let pad = base.count % 4
        if pad > 0 { base += String(repeating: "=", count: 4 - pad) }
        guard let data = Data(base64Encoded: base) else {
            throw JwtDecodeError.message("JWT \(what) is not valid base64url")
        }
        return data
    }

    private static func pretty(_ obj: Any) -> String {
        // Fragments allowed: a crafted token could carry a top-level array
        // or scalar, which plain dataWithJSONObject rejects via exception.
        if let b = obj as? Bool { return b ? "true" : "false" }
        if let n = obj as? NSNumber { return "\(n)" }
        if let s = obj as? String { return s }
        guard let data = try? JSONSerialization.data(
            withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]),
              let s = String(data: data, encoding: .utf8) else {
            return String(describing: obj)
        }
        return s
    }
}

enum JwtDecodeError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let m) = self { return m }
        return nil
    }
}
