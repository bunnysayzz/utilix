import Foundation

// MARK: - QRTypedBuilders
// Pure typed QR payload builders (Foundation-only). Raw text makes codes
// that scan to the wrong action; each builder emits the canonical scheme
// WiFi/vCard/SMS/geo/iCal so phones do the right thing (Motifuse/Tembrica
// pattern: type first, raw text last resort). Wi-Fi delegates to WiFiQR
// (single source of escaping truth).

enum QRKind: String, CaseIterable, Identifiable {
    case url, text, wifi, vCard, email, sms, phone, location, event

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .url: return "URL"
        case .text: return "Text"
        case .wifi: return "Wi-Fi"
        case .vCard: return "Contact (vCard)"
        case .email: return "Email"
        case .sms: return "SMS"
        case .phone: return "Phone"
        case .location: return "Location"
        case .event: return "Event"
        }
    }
}

struct QRContact: Equatable {
    var name: String
    var phone: String = ""
    var email: String = ""
}

struct QREvent: Equatable {
    /// "YYYYMMDDTHHMMSSZ" UTC stamps (iCal basic format, no line folding
    /// needed for short fields).
    var title: String
    var startUTC: String
    var endUTC: String = ""
    var location: String = ""
}

enum QRTypedBuilders {
    static func url(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        // Bare domains get https:// (phones reject scheme-less URLs).
        if t.contains("."), !t.contains(" "), URL(string: t)?.scheme == nil {
            return "https://" + t
        }
        return t
    }

    static func text(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    static func wifi(_ w: WiFiQR) -> String? {
        guard !w.ssid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return w.build()
    }

    /// vCard 3.0 (broader scanner compat than 4.0). Newlines escaped as \n.
    static func vCard(_ c: QRContact) -> String? {
        let name = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: ";", with: "\\;")
                .replacingOccurrences(of: ",", with: "\\,")
        }
        var out = "BEGIN:VCARD\nVERSION:3.0\nFN:\(esc(name))\n"
        if !c.phone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out += "TEL:\(esc(c.phone))\n"
        }
        if !c.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out += "EMAIL:\(esc(c.email))\n"
        }
        out += "END:VCARD"
        return out
    }

    static func email(to: String, subject: String = "", body: String = "") -> String? {
        let addr = to.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !addr.isEmpty else { return nil }
        var s = "mailto:" + addr
        var query: [String] = []
        if !subject.isEmpty, let e = subject.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            query.append("subject=" + e)
        }
        if !body.isEmpty, let e = body.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            query.append("body=" + e)
        }
        if !query.isEmpty { s += "?" + query.joined(separator: "&") }
        return s
    }

    static func sms(number: String, body: String = "") -> String? {
        let n = number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return nil }
        if body.isEmpty { return "sms:" + n }
        guard let e = body.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
        return "sms:\(n)?body=\(e)"
    }

    static func phone(_ number: String) -> String? {
        let n = number.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? nil : "tel:" + n
    }

    static func location(lat: Double, lon: Double) -> String? {
        guard lat >= -90, lat <= 90, lon >= -180, lon <= 180 else { return nil }
        return "geo:\(lat),\(lon)"
    }

    static func event(_ e: QREvent) -> String? {
        let title = e.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !e.startUTC.isEmpty else { return nil }
        var out = "BEGIN:VEVENT\nSUMMARY:\(title)\nDTSTART:\(e.startUTC)\n"
        if !e.endUTC.isEmpty { out += "DTEND:\(e.endUTC)\n" }
        if !e.location.isEmpty { out += "LOCATION:\(e.location)\n" }
        out += "END:VEVENT"
        return out
    }
}

// MARK: - QRReadiness
// Scan-readiness checks (Motifuse 100-point pattern, content side only:
// length vs capacity, error-correction suggestion, print-size guidance).
// Styling checks (contrast/quiet-zone/logo) belong to the future style
// editor, which will own live pixels.

struct QRReadinessIssue: Equatable {
    enum Level: String { case warn, block }
    var level: Level
    var message: String
}

enum QRReadiness {
    /// Binary-mode capacity of the largest version (40) at ECC L.
    /// Conservative by design: over-capacity blocks (unscannable code is
    /// worse than no code).
    static let maxPayloadChars = 2953

    static func check(_ payload: String) -> [QRReadinessIssue] {
        var out: [QRReadinessIssue] = []
        if payload.count > maxPayloadChars {
            out.append(QRReadinessIssue(
                level: .block,
                message: "Too long (\(payload.count) chars > \(maxPayloadChars)), shorten or lower the error level."))
        } else if payload.count > 500 {
            // Past ~500 chars modules get dense enough that cheap prints
            // and distance scans fail (Motifuse density-vs-distance rule).
            out.append(QRReadinessIssue(
                level: .warn,
                message: "Long payload (\(payload.count) chars), dense codes need close, well-lit scans. Prefer ECC H for print."))
        }
        return out
    }

    /// Suggested error-correction level for a payload length.
    /// M for screens, H for handled print (Motifuse guidance).
    static func suggestedECC(payloadChars: Int, forPrint: Bool) -> String {
        if forPrint || payloadChars > 500 { return "H" }
        return "M"
    }
}
