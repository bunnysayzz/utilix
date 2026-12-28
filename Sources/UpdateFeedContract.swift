import Foundation

// MARK: - Update feed contract (pure delivery-surface validation)
//
// Update *decisions* are pure Sparkle (no custom compare code to rot), so
// the whole break-updates-forever risk lives in three artifacts: the
// appcast entry shape, the enclosure liveness, and the bundle config.
// This validator pins their shapes hermetically; release.sh checks the
// LIVE values (feed XML, asset HEAD, built-app plist) before anything
// ships. Split is deliberate: secrets and paths never enter tests.
//
// Shapes (verified against the live feed + bundle 2026-09-20):
// - Ed25519 signature: 64 bytes = 88 base64 chars; pubkey: 32 bytes = 44.
// - Enclosure: https URL, numeric build, dotted version, positive length.
// - Feed URL: https raw.githubusercontent URL ending in appcast.xml.
enum UpdateFeedContract {
    struct Enclosure: Equatable {
        let url: String
        let build: String
        let version: String
        let signature: String
        let length: String
    }

    private static let base64 = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")

    static func isBase64(_ s: String, length: Int) -> Bool {
        s.count == length
            && s.unicodeScalars.allSatisfy { base64.contains($0) }
            && Data(base64Encoded: s) != nil
    }

    static func isValidSignature(_ s: String) -> Bool {
        isBase64(s, length: 88)
    }

    static func isValidPubKey(_ s: String) -> Bool {
        isBase64(s, length: 44)
    }

    static func isValidVersion(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 32 else { return false }
        let parts = s.split(separator: ".")
        guard (2...4).contains(parts.count) else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    static func isValidBuild(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 20, s.allSatisfy(\.isNumber) else { return false }
        return (Int(s) ?? 0) > 0
    }

    static func isValidFeedURL(_ s: String) -> Bool {
        guard let url = URL(string: s),
              url.scheme == "https",
              let host = url.host, !host.isEmpty else { return false }
        return url.path.hasSuffix("appcast.xml")
    }

    static func isValidEnclosureURL(_ s: String) -> Bool {
        guard let url = URL(string: s),
              url.scheme == "https",
              let host = url.host, host == "github.com" else { return false }
        return url.pathExtension == "dmg"
    }

    /// Full entry verdict: every field present AND well-formed. A single
    /// false here means Sparkle rejects or misroutes the update — the
    /// release script treats it as fail-closed (die, ship nothing).
    static func isValidEnclosure(_ e: Enclosure) -> Bool {
        isValidEnclosureURL(e.url)
            && isValidBuild(e.build)
            && isValidVersion(e.version)
            && isValidSignature(e.signature)
            && (Int(e.length) ?? 0) > 0
    }

    /// Numeric dot-segment compare (Sparkle semantics): "1.0.10" beats
    /// "1.0.9" (string compare gets this WRONG — the trap this pins).
    /// Nil when either side isn't a valid version.
    static func compareVersions(_ a: String, _ b: String) -> ComparisonResult? {
        guard isValidVersion(a), isValidVersion(b) else { return nil }
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for (x, y) in zip(pa, pb) {
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        if pa.count == pb.count { return .orderedSame }
        // Longer wins only when its extra segments are nonzero ("1.0" vs
        // "1.0.0" are the same release, not an upgrade).
        let longer = pa.count > pb.count ? pa : pb
        let extra = longer.dropFirst(min(pa.count, pb.count))
        guard extra.contains(where: { $0 != 0 }) else { return .orderedSame }
        return pa.count > pb.count ? .orderedDescending : .orderedAscending
    }

    /// Build compare: strictly numeric (Sparkle stays silent unless the
    /// build rises — date-stamped builds rise by construction).
    static func compareBuilds(_ a: String, _ b: String) -> ComparisonResult? {
        guard isValidBuild(a), isValidBuild(b),
              let x = Int(a), let y = Int(b) else { return nil }
        if x == y { return .orderedSame }
        return x < y ? .orderedAscending : .orderedDescending
    }

    /// Minimal appcast parse: first <item>'s <enclosure> attributes.
    /// Namespace-agnostic on purpose (sparkle: prefix varies by writer;
    /// update-appcast.py emits sparkle: attrs, the parser reads local
    /// names). Nil on malformed XML or a missing enclosure.
    static func parseFirstEnclosure(xml: String) -> Enclosure? {
        guard let data = xml.data(using: .utf8) else { return nil }
        let parser = EnclosureParser(data: data)
        return parser.result
    }
}

/// Foundation XMLParser delegate (event-based, works headless/CLI —
/// XMLDocument needs a different entitlement story on some toolchains).
private final class EnclosureParser: NSObject, XMLParserDelegate {
    private(set) var result: UpdateFeedContract.Enclosure?
    private var inItem = false
    private var done = false

    init(data: Data) {
        super.init()
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldResolveExternalEntities = false
        parser.parse()
    }

    func parser(_ parser: XMLParser, didStartElement name: String,
                namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        guard !done else { return }
        if name == "item" { inItem = true; return }
        guard inItem, name == "enclosure" else { return }
        func attr(_ local: String) -> String? {
            attributes[local] ?? attributes.first(where: { $0.key.hasSuffix(":" + local) })?.value
        }
        guard let url = attr("url"),
              let build = attr("version"),
              let version = attr("shortVersionString"),
              let signature = attr("edSignature"),
              let length = attr("length") else { return }
        result = UpdateFeedContract.Enclosure(url: url, build: build,
                                              version: version,
                                              signature: signature,
                                              length: length)
        done = true
    }
}
