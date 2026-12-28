import CryptoKit
import Foundation

// MARK: - TOTP engine (RFC 6238, session-only)
//
// Input: a Base32 secret (spaces tolerated) or an otpauth:// URI (secret
// + optional algorithm/digits/period params). Output: the current code +
// seconds remaining. Secrets are session-only: parsed, used, dropped —
// never stored, never logged.
//
// Adapted shape (not copied) from the Apple Dev Forums CryptoKit thread:
// HMAC over the big-endian counter, dynamic truncation, mod 10^digits.
enum TotpEngine {
    enum Algorithm {
        case sha1, sha256, sha512
    }

    /// RFC 4648 Base32 decode (own implementation: zero dependencies).
    /// Tolerates missing padding and stray spaces.
    static func base32Decode(_ input: String) -> Data? {
        let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
        var table: [Character: UInt8] = [:]
        for (i, c) in alphabet.enumerated() { table[c] = UInt8(i) }
        let clean = input.uppercased()
            .filter { $0 != " " && $0 != "\n" && $0 != "\t" && $0 != "=" }
        guard !clean.isEmpty else { return nil }
        var bits = 0
        var accumulator = 0
        var out = Data()
        for c in clean {
            guard let v = table[c] else { return nil }
            accumulator = (accumulator << 5) | Int(v)
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((accumulator >> bits) & 0xFF))
            }
        }
        return out.isEmpty ? nil : out
    }

    struct ParsedSecret {
        let secret: Data
        let algorithm: Algorithm
        let digits: Int
        let period: Double
    }

    /// Accepts a bare secret or otpauth://totp/...?secret=...&algorithm=...&digits=...&period=...
    static func parse(_ input: String) throws -> ParsedSecret {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DevToolsError.message("Paste a Base32 secret or otpauth:// URI")
        }
        if trimmed.lowercased().hasPrefix("otpauth://") {
            guard let comps = URLComponents(string: trimmed),
                  let secretParam = comps.queryItems?.first(where: { $0.name.lowercased() == "secret" })?.value,
                  let secret = base32Decode(secretParam), !secret.isEmpty else {
                throw DevToolsError.message("otpauth URI has no usable secret parameter")
            }
            let items = comps.queryItems ?? []
            let algoRaw = items.first(where: { $0.name.lowercased() == "algorithm" })?.value?.uppercased()
            let algorithm: Algorithm = algoRaw == "SHA256" ? .sha256 : algoRaw == "SHA512" ? .sha512 : .sha1
            let digits = items.first(where: { $0.name.lowercased() == "digits" })?.value.flatMap(Int.init)
                .flatMap { (6...8).contains($0) ? $0 : nil } ?? 6
            let period = items.first(where: { $0.name.lowercased() == "period" })?.value.flatMap(Double.init)
                .flatMap { $0 >= 10 && $0 <= 120 ? $0 : nil } ?? 30
            return ParsedSecret(secret: secret, algorithm: algorithm, digits: digits, period: period)
        }
        guard let secret = base32Decode(trimmed), !secret.isEmpty else {
            throw DevToolsError.message("Not a valid Base32 secret (A-Z, 2-7 only)")
        }
        return ParsedSecret(secret: secret, algorithm: .sha1, digits: 6, period: 30)
    }

    /// Pure over the injected date (unit-tested against RFC 6238 vectors).
    static func code(secret: Data, date: Date, digits: Int = 6,
                     period: Double = 30, algorithm: Algorithm = .sha1) -> String {
        let counter = UInt64(date.timeIntervalSince1970 / period)
        let counterBytes = (0..<8).reversed().map { UInt8(counter >> (8 * $0) & 0xFF) }
        let key = SymmetricKey(data: secret)
        let digest: [UInt8]
        switch algorithm {
        case .sha1:
            digest = Array(HMAC<Insecure.SHA1>.authenticationCode(for: counterBytes, using: key))
        case .sha256:
            digest = Array(HMAC<SHA256>.authenticationCode(for: counterBytes, using: key))
        case .sha512:
            digest = Array(HMAC<SHA512>.authenticationCode(for: counterBytes, using: key))
        }
        let offset = Int(digest.last ?? 0) & 0x0F
        let hash32 = digest.dropFirst(offset).prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let code = (hash32 & 0x7FFF_FFFF) % UInt32(pow(10, Double(digits)))
        let pad = String(repeating: "0", count: digits)
        return String((pad + String(code)).suffix(digits))
    }

    static func secondsRemaining(date: Date, period: Double = 30) -> Int {
        let elapsed = date.timeIntervalSince1970.truncatingRemainder(dividingBy: period)
        return max(1, Int((period - elapsed).rounded(.up)))
    }

    /// Registry entry point: current code + countdown, one line.
    static func renderCurrent(_ input: String, now: Date = Date()) throws -> String {
        let parsed = try parse(input)
        let current = code(secret: parsed.secret, date: now, digits: parsed.digits,
                           period: parsed.period, algorithm: parsed.algorithm)
        return "\(current) (\(secondsRemaining(date: now, period: parsed.period))s left)"
    }
}
