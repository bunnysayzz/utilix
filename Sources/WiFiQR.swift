import Foundation

// MARK: - Wi-Fi QR Payload (pure logic)
// Builds/parses `WIFI:T:...;S:...;P:...;H:...;;` strings (de-facto
// ZXing-style format scanners understand). Keeps the QR composer honest:
// the "Wi-Fi config" hint now fills real structured content instead of
// free text the user must hand-format.

enum WiFiAuth: String, CaseIterable, Identifiable {
    case wpa = "WPA"
    case wep = "WEP"
    case nopass = "nopass"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .wpa: return "WPA/WPA2"
        case .wep: return "WEP"
        case .nopass: return "Open"
        }
    }
}

struct WiFiQR: Equatable {
    var ssid: String
    var password: String
    var auth: WiFiAuth
    var hidden: Bool

    /// ZXing escaping: `\ ; , : " '` become `\\ \;` etc.
    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "\\", ";", ",", ":", "\"", "'":
                out.append("\\")
                out.append(ch)
            default:
                out.append(ch)
            }
        }
        return out
    }

    /// Inverse of `escape`. Returns nil only on a dangling trailing `\`.
    static func unescape(_ s: String) -> String? {
        var out = ""
        out.reserveCapacity(s.count)
        var escaped = false
        for ch in s {
            if escaped {
                out.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else {
                out.append(ch)
            }
        }
        guard !escaped else { return nil }
        return out
    }

    /// Splits on unescaped `;` (field separator).
    static func splitFields(_ s: String) -> [String]? {
        var fields: [String] = []
        var current = ""
        var escaped = false
        for ch in s {
            if escaped {
                current.append("\\")
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == ";" {
                fields.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        guard !escaped else { return nil }
        fields.append(current)
        return fields
    }

    func build() -> String {
        var s = "WIFI:T:\(auth.rawValue);S:\(Self.escape(ssid));"
        if auth != .nopass {
            s += "P:\(Self.escape(password));"
        }
        if hidden {
            s += "H:true;"
        }
        s += ";"
        return s
    }

    /// Parses a `WIFI:...` payload. Unknown keys are ignored; missing S
    /// or malformed escapes yield nil (never a half-filled struct).
    static func parse(_ s: String) -> WiFiQR? {
        guard s.hasPrefix("WIFI:") else { return nil }
        var body = String(s.dropFirst(5))
        // Trailing terminator is `;;`, drop one empty tail if present.
        if body.hasSuffix(";") { body = String(body.dropLast()) }
        guard let fields = splitFields(body) else { return nil }
        var map: [String: String] = [:]
        for field in fields {
            guard !field.isEmpty else { continue }
            // Split on the first unescaped `:`.
            var key = "", value = ""
            var found = false
            var escaped = false
            for ch in field {
                if escaped {
                    if found { value.append("\\"); value.append(ch) }
                    else { key.append("\\"); key.append(ch) }
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == ":" && !found {
                    found = true
                } else if found {
                    value.append(ch)
                } else {
                    key.append(ch)
                }
            }
            guard found, !escaped else { return nil }
            guard let k = unescape(key), let v = unescape(value) else { return nil }
            map[k] = v
        }
        guard let ssid = map["S"], !ssid.isEmpty else { return nil }
        let auth = WiFiAuth(rawValue: map["T"] ?? "WPA") ?? .wpa
        let hidden = (map["H"]?.lowercased() == "true")
        let password = map["P"] ?? ""
        if auth != .nopass && password.isEmpty { return nil }
        return WiFiQR(ssid: ssid, password: password, auth: auth, hidden: hidden)
    }

    /// Display-safe rendering of a parsed payload: the PSK is masked with a
    /// reveal affordance owned by the view (S7, scanned Wi-Fi codes used to
    /// print the password in cleartext on screen).
    func maskedPayload(revealed: Bool) -> String {
        guard !revealed else { return build() }
        var s = "WIFI:T:\(auth.rawValue);S:\(Self.escape(ssid));"
        if auth != .nopass {
            s += "P:••••••••;"
        }
        if hidden {
            s += "H:true;"
        }
        s += ";"
        return s
    }
}
