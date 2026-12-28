import Foundation

// MARK: - WebCustomSite (user-added web-chat website)
//
// A provider website the user added by URL (Settings → AI Settings →
// Web Chat → +). Unlike the 7 built-in providers (AIProvider extension,
// fixed URLs + brand tiles), a custom site carries its own label, entry
// URL, and favicon bytes. Persistence lives in customsites.sqlite (own
// file, per-domain isolation); visibility rides the existing
// aiWebChatProviders dict under "custom:<id>" keys (no new Tier-3 key).
//
// Capability posture: user-asserted. Allowed hosts = [entry host] + the
// standard SSO pair (accounts.google.com, appleid.apple.com) — same shape
// as built-ins, derived not stored. Upload advertising: conservative
// (unknown → the site's own drop targets still work, we just don't
// promise anything).

struct WebCustomSite: Equatable, Identifiable {
    var id: String
    var label: String
    var url: String
    /// 52px PNG favicon bytes (nil = letter tile). Bounded at write
    /// (faviconMaxBytes): a corrupt/oversized fetch never bloats the DB.
    var iconBlob: Data?
    var createdAt: Date

    /// Max custom sites (rail grid must not grow unbounded).
    static let maxSites = 20
    /// Favicon byte cap (52px PNGs land ~5-15KB; anything larger is a
    /// bad fetch, drop to letter tile instead of storing it).
    static let faviconMaxBytes = 64 * 1024

    /// Visibility-dict key prefix (aiWebChatProviders entry).
    static func visibilityKey(for id: String) -> String { "custom:\(id)" }
}

// MARK: - URL normalize + validate (pure, unit-tested)
//
// https-only, host required. Mirrors the custom-endpoint discipline
// (normalizeCustomBaseURL): trailing slashes trimmed, bare hosts gain
// https://. Plain http rejected (a chat session over cleartext leaks
// everything to any network observer). Returns the canonical entry URL
// string, or nil with a plain-language reason.

enum WebCustomSiteURL {
    /// Normalized https entry URL, or nil + reason when unusable.
    static func normalize(_ raw: String) -> (url: String?, error: String?) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return (nil, "Enter a website URL.") }
        if s.lowercased().hasPrefix("http://") {
            return (nil, "Plain http is not allowed — use the https address.")
        }
        // Any other explicit scheme (ftp://, file://, …): reject plainly
        // instead of prepending https:// onto garbage ("https://ftp://…"
        // parses as host "ftp:" and must never become a site).
        if s.contains("://") {
            guard s.lowercased().hasPrefix("https://") else {
                return (nil, "Only https websites are supported.")
            }
        }
        if !s.lowercased().hasPrefix("https://") {
            // Bare host or host+path: assume https (same rule as the API
            // custom endpoint). Reject anything with whitespace (pasted
            // sentences, not URLs).
            if s.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
                return (nil, "That doesn't look like a URL.")
            }
            s = "https://" + s
        }
        while s.hasSuffix("/") { s.removeLast() }
        guard let url = URL(string: s),
              let scheme = url.scheme?.lowercased(), scheme == "https",
              let host = url.host, !host.isEmpty,
              !host.contains(" ") else {
            return (nil, "That doesn't look like a valid https URL.")
        }
        return (s, nil)
    }

    /// Display label from a normalized URL: host without www. (editable
    /// later — Phase B ships host-derived only).
    static func label(for normalizedURL: String) -> String {
        guard let host = URL(string: normalizedURL)?.host else { return normalizedURL }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Favicon candidates in order: /favicon.ico, then the Apple touch
    /// icon (higher-res, better tiles). The fetcher sniffs content-type
    /// (HTML error pages like grok.com's 404 body must be rejected
    /// before decoding — verified 2026-09-16 probe).
    static func faviconCandidates(for normalizedURL: String) -> [URL] {
        guard let base = URL(string: normalizedURL) else { return [] }
        return [
            base.appendingPathComponent("favicon.ico"),
            base.appendingPathComponent("apple-touch-icon.png"),
        ]
    }

    /// True when response bytes look like an image (content-type sniff).
    /// Rejects text/html error pages served with 200 (the grok.com trap).
    static func isImageContentType(_ contentType: String?) -> Bool {
        guard let ct = contentType?.lowercased() else { return false }
        return ct.hasPrefix("image/")
    }
}
