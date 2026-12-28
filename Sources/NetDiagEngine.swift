import Foundation

// MARK: - NetDiagEngine
// Pure network-diagnostics parsing (Foundation-only). `ping`, `ifconfig`,
// and `scutil --dns` run on monitorQueue with timeouts upstream; this file
// turns their stdout into numbers so panes show latency/jitter/loss +
// gateway/DNS instead of a bare IP. Fixture-tested, never runs processes.

struct PingStats: Equatable {
    var avgMs: Double?
    var jitterMs: Double?
    var lossPercent: Double?
}

enum NetDiagEngine {
    /// Parses `ping -c4` stdout (macOS format: `round-trip min/avg/max/stddev`
    /// + `N packets transmitted, M received, L% loss`). Nil fields = parse
    /// miss (caller shows "-", never 0-disguised-as-data).
    static func parsePing(_ output: String) -> PingStats {
        var stats = PingStats()
        for line in output.components(separatedBy: .newlines) {
            if line.contains("round-trip") || line.contains("rtt ") {
                // "... = 12.1/15.3/20.1/3.2 ms" → min/avg/max/stddev.
                let group = line.components(separatedBy: .whitespaces)
                    .first { $0.contains("/") && $0.first?.isNumber == true }?
                    .components(separatedBy: "/").compactMap(Double.init)
                if let group, group.count >= 4 {
                    stats.avgMs = group[1]
                    stats.jitterMs = group[3]
                }
            }
            if line.contains("packet loss") || line.contains("% loss") {
                // "4 packets transmitted, 4 received, 0.0% packet loss"
                for word in line.components(separatedBy: .whitespaces) {
                    let clean = word.trimmingCharacters(in: CharacterSet(charactersIn: "%,"))
                    if word.contains("%"), let pct = Double(clean) {
                        stats.lossPercent = pct
                        break
                    }
                }
            }
        }
        return stats
    }

    /// Parses `scutil --dns` resolver lines into nameserver IPs (first 3).
    static func parseDNSServers(_ output: String) -> [String] {
        var out: [String] = []
        for line in output.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("nameserver[") {
                let ip = t.components(separatedBy: ":").last?
                    .trimmingCharacters(in: .whitespaces) ?? ""
                if !ip.isEmpty, out.count < 3, !out.contains(ip) {
                    out.append(ip)
                }
            }
        }
        return out
    }

    /// Human one-liner for panes ("15ms · 0% loss" / "-" when unknown).
    static func summary(_ stats: PingStats) -> String {
        guard let avg = stats.avgMs else { return "-" }
        let loss = stats.lossPercent.map { ", \($0)% loss" } ?? ""
        return "\(Int(avg))ms\(loss)"
    }

    // MARK: - On-demand diagnostics (traceroute / port / DNS / WHOIS / subnet)
    //
    // Same contract as the ping parsers: pure stdout in, honest values out,
    // misses surface as nil/empty (panes show "-", never invented data).
    // Subprocesses run on networkMonitorQueue with per-leg timeouts
    // upstream (see Utilities.runNetDiag); this file never spawns.

    /// Sanitizes a user-typed host for shell-free Process argv (no shell is
    /// ever involved, but metachars still fail closed). Allows hostnames,
    /// IPv4/IPv6 literals, and a trailing :port (split by the caller).
    /// Returns nil for empty, whitespace-bearing, or metachar input.
    static func cleanDiagHost(_ raw: String) -> String? {
        let host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, host.count <= 253 else { return nil }
        let bad = CharacterSet(charactersIn: " \t\n;&|$`\\\"'(){}[]<>!#%^*?,=")
        guard host.rangeOfCharacter(from: bad) == nil else { return nil }
        return host
    }

    /// Splits an optional trailing :port ("example.com:443" -> host + 443).
    /// Bare IPv6 ("::1") keeps colons: only a single-colon suffix counts.
    /// Port must be 1...65535; anything else leaves the whole string host.
    static func splitHostPort(_ raw: String) -> (host: String, port: Int?) {
        let parts = raw.split(separator: ":")
        guard parts.count == 2, let port = Int(parts[1]), (1...65535).contains(port) else {
            return (raw, nil)
        }
        return (String(parts[0]), port)
    }

    /// `nc -z` verdict by exit code: 0 = open, anything else = closed.
    /// Trivial but pinned (exit-code semantics are the whole tool).
    static func portOpen(exitCode: Int32) -> Bool { exitCode == 0 }

    struct TraceHop: Equatable {
        let index: Int
        let label: String   // hostname when shown, else IP, else "*"
        let avgMs: Double?  // mean of the samples that answered
    }

    /// Parses macOS `traceroute` stdout. Sample line:
    /// ` 3  router.local (192.168.1.1)  2.120 ms  1.840 ms`
    /// Timeout hops (` 4  * * *`) keep label "*" and nil ms.
    static func parseTraceroute(_ output: String) -> [TraceHop] {
        var hops: [TraceHop] = []
        for line in output.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard let first = t.split(separator: " ", maxSplits: 1).first,
                  let index = Int(first) else { continue }
            if t.contains("*") && !t.contains("ms") {
                hops.append(TraceHop(index: index, label: "*", avgMs: nil))
                continue
            }
            // Hostname form: "name (ip) 1.2 ms ..."; bare form: "ip 1.2 ms".
            var label = "*"
            if let open = t.firstIndex(of: "("),
               let close = t[open...].firstIndex(of: ")") {
                let name = t[t.index(after: t.startIndex)..<open]
                    .trimmingCharacters(in: .whitespaces)
                    .components(separatedBy: .whitespaces).last ?? ""
                let ip = String(t[t.index(after: open)..<close])
                label = name.isEmpty || name == ip ? ip : "\(name) (\(ip))"
            } else {
                // Fall back to the first IPv4-looking token after the index.
                let tokens = t.components(separatedBy: .whitespaces).dropFirst()
                if let ip = tokens.first(where: { $0.filter({ $0 == "." }).count == 3 }) {
                    label = ip
                }
            }
            var samples: [Double] = []
            let tokens = t.components(separatedBy: .whitespaces)
            for (i, token) in tokens.enumerated() where token == "ms" {
                if i > 0, let ms = Double(tokens[i - 1]) { samples.append(ms) }
            }
            let avg = samples.isEmpty ? nil : samples.reduce(0, +) / Double(samples.count)
            hops.append(TraceHop(index: index, label: label, avgMs: avg))
        }
        return hops
    }

    /// `dig +short` lines: IPs, CNAMEs, one per line. Comments/empties
    /// dropped; callers show "-" on empty.
    static func parseDNSLookup(_ output: String) -> [String] {
        output.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix(";") && !$0.hasPrefix("#") }
    }

    /// WHOIS field extraction (registrar, dates, name servers, org).
    /// Registrar output varies wildly, so this matches case-insensitive
    /// prefixes and returns what matched; zero matches means the caller
    /// shows the raw output instead (honest fallback, never an empty card).
    static func parseWHOIS(_ output: String) -> [(key: String, value: String)] {
        let wanted = ["registrar:", "creation date:", "registry expiry date:",
                      "expiry date:", "updated date:", "name server:",
                      "registrant organization:", "registrant country:"]
        var out: [(String, String)] = []
        for line in output.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            let lower = t.lowercased()
            for key in wanted where lower.hasPrefix(key) {
                let value = t.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { out.append((key, value)) }
                break
            }
        }
        // Name servers deserve their multiples; everything else first wins.
        var seen = Set<String>()
        return out.filter { pair in
            if pair.0 == "name server:" { return true }
            return seen.insert(pair.0).inserted
        }
    }

    struct SubnetInfo: Equatable {
        let network: String
        let broadcast: String
        let firstUsable: String
        let lastUsable: String
        let usableHosts: UInt64
        let maskBits: Int
    }

    /// IPv4 subnet math for "192.168.1.10/24" or "192.168.1.10
    /// 255.255.255.0". Nil for IPv6, garbage, or out-of-range bits (the
    /// caller says why, never zeros).
    static func subnetCalc(_ input: String) -> SubnetInfo? {
        let parts = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        guard parts.count == 1 || parts.count == 2 else { return nil }
        // Split an inline /bits suffix BEFORE parsing the address.
        var ipPart = parts[0]
        var slashBits: Int? = nil
        if let slash = ipPart.firstIndex(of: "/") {
            slashBits = Int(ipPart[ipPart.index(after: slash)...])
            ipPart = String(ipPart[..<slash])
        }
        guard let ip = parseIPv4(ipPart) else { return nil }
        let bits: Int
        if parts.count == 2, parts[1].contains(".") {
            guard let mask = parseIPv4(parts[1]) else { return nil }
            guard let b = maskBits(from: mask), contiguousMask(mask, bits: b) else { return nil }
            bits = b
        } else if parts.count == 2 {
            guard let b = Int(parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "/"))),
                  (0...32).contains(b) else { return nil }
            bits = b
        } else {
            guard let b = slashBits, (0...32).contains(b) else { return nil }
            bits = b
        }
        let mask: UInt32 = bits == 0 ? 0 : (~UInt32(0) << (32 - bits))
        let network = ip & mask
        let broadcast = network | ~mask
        let first = bits >= 31 ? network : network + 1
        let last = bits >= 31 ? broadcast : broadcast - 1
        let usable: UInt64 = bits >= 31 ? UInt64(broadcast - network + 1) : UInt64(1) << (32 - bits) - 2
        func dotted(_ v: UInt32) -> String {
            "\((v >> 24) & 0xFF).\((v >> 16) & 0xFF).\((v >> 8) & 0xFF).\(v & 0xFF)"
        }
        return SubnetInfo(network: dotted(network), broadcast: dotted(broadcast),
                          firstUsable: dotted(first), lastUsable: dotted(last),
                          usableHosts: usable, maskBits: bits)
    }

    private static func parseIPv4(_ s: String) -> UInt32? {
        let clean = s.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let octets = clean.split(separator: ".")
        guard octets.count == 4 else { return nil }
        var value: UInt32 = 0
        for octet in octets {
            guard let byte = UInt8(octet) else { return nil }
            value = (value << 8) | UInt32(byte)
        }
        return value
    }

    private static func maskBits(from mask: UInt32) -> Int? {
        // Count leading ones; nil when non-contiguous (checked by caller).
        var bits = 0
        var m = mask
        while m & 0x8000_0000 != 0 { bits += 1; m <<= 1 }
        return bits
    }

    private static func contiguousMask(_ mask: UInt32, bits: Int) -> Bool {
        let rebuilt: UInt32 = bits == 0 ? 0 : (~UInt32(0) << (32 - bits))
        return rebuilt == mask
    }
}
