import Foundation

// MARK: - On-demand network diagnostics (Network pane tabs)
//
// Moved out of Utilities.swift unchanged (architecture stage 1): the same type,
// the same methods, one cohesive concern per file. Nothing here changed
// behaviour, and the move is mechanical: `runNetDiag` is the only member the UI
// calls, and every `diag*` helper is used from inside this block only.
//
// One tool at a time (single output + running flag): port check, traceroute, DNS
// lookup, WHOIS, subnet math. Subprocesses reuse the monitor-queue + timeout +
// main-hop discipline (never main, honest output or an honest reason, never
// zeros). Host input is validated by NetDiagEngine before any spawn; subnet is
// pure local math.

extension Utilities {
    // MARK: - On-demand network diagnostics (Network pane tabs)
    //
    // One tool at a time (single output + running flag): port check,
    // traceroute, DNS lookup, WHOIS, subnet math. Subprocesses reuse the
    // monitor-queue + timeout + main-hop discipline (never main, honest
    // output or an honest reason, never zeros). Host input is validated by
    // NetDiagEngine before any spawn; subnet is pure local math.

    enum NetDiagTool: String, CaseIterable {
        case port, trace, dns, whois, subnet
        var label: String {
            switch self {
            case .port: return "Port"
            case .trace: return "Trace"
            case .dns: return "DNS"
            case .whois: return "WHOIS"
            case .subnet: return "Subnet"
            }
        }
    }


    /// Runs one diagnostic leg. Call on main (sets running state first);
    /// everything heavy happens on networkMonitorQueue.
    func runNetDiag(tool: NetDiagTool, host: String, port: Int? = nil) {
        guard !diagRunning else { return }
        diagRunning = true
        diagOutput = nil
        networkMonitorQueue.async { [weak self] in
            guard let self else { return }
            let output: String
            switch tool {
            case .subnet:
                output = Self.diagSubnet(host)
            case .port:
                output = self.diagPort(host: host, port: port)
            case .trace:
                output = self.diagTrace(host: host)
            case .dns:
                output = self.diagDNS(host: host)
            case .whois:
                output = self.diagWHOIS(host: host)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.diagOutput != output { self.diagOutput = output }
                self.diagRunning = false
            }
        }
    }

    private static func diagSubnet(_ input: String) -> String {
        guard let info = NetDiagEngine.subnetCalc(input) else {
            return "Enter IPv4 + bits (192.168.1.10/24) or IPv4 + mask."
        }
        return """
            Network: \(info.network)/\(info.maskBits)
            Usable: \(info.firstUsable) – \(info.lastUsable) (\(info.usableHosts) hosts)
            Broadcast: \(info.broadcast)
            """
    }

    private func diagPort(host: String, port: Int?) -> String {
        let (cleanHost, embeddedPort) = NetDiagEngine.splitHostPort(host)
        guard let target = NetDiagEngine.cleanDiagHost(cleanHost) else {
            return "Enter a host to check."
        }
        let targetPort = port ?? embeddedPort ?? 443
        let proc = Process()
        proc.launchPath = "/usr/bin/nc"
        proc.arguments = ["-z", "-w", "5", target, "\(targetPort)"]
        proc.standardOutput = Pipe()
        proc.standardError = FileHandle.nullDevice
        do {
            // nc signals open/closed by EXIT CODE (not output): read the
            // status off the reaped process (runMonitorProcess only throws
            // on launch/timeout, never on nonzero exit).
            try runMonitorProcess(proc, timeout: 10)
            return diagPortVerdict(host: target, port: targetPort, exitCode: proc.terminationStatus)
        } catch {
            return "Couldn't run the check (offline?)."
        }
    }

    private func diagPortVerdict(host: String, port: Int, exitCode: Int32) -> String {
        NetDiagEngine.portOpen(exitCode: exitCode)
            ? "\(host):\(port) is open." : "\(host):\(port) is closed."
    }

    private func diagTrace(host: String) -> String {
        guard let target = NetDiagEngine.cleanDiagHost(host) else {
            return "Enter a host to trace."
        }
        let proc = Process()
        proc.launchPath = "/usr/sbin/traceroute"
        proc.arguments = ["-m", "16", "-q", "1", "-w", "2", target]
        proc.standardOutput = Pipe()
        proc.standardError = FileHandle.nullDevice
        guard let data = try? runMonitorProcess(proc, timeout: 45),
              !data.isEmpty else {
            return "No route (offline or blocked?)."
        }
        let hops = NetDiagEngine.parseTraceroute(String(data: data, encoding: .utf8) ?? "")
        guard !hops.isEmpty else { return "No route (offline or blocked?)." }
        return hops.map { hop in
            if let ms = hop.avgMs {
                return "\(hop.index)  \(hop.label)  \(String(format: "%.1f", ms)) ms"
            }
            return "\(hop.index)  \(hop.label)"
        }.joined(separator: "\n")
    }

    private func diagDNS(host: String) -> String {
        guard let target = NetDiagEngine.cleanDiagHost(host) else {
            return "Enter a host to look up."
        }
        let proc = Process()
        proc.launchPath = "/usr/bin/dig"
        proc.arguments = ["+short", "+time=5", target]
        proc.standardOutput = Pipe()
        proc.standardError = FileHandle.nullDevice
        guard let data = try? runMonitorProcess(proc, timeout: 15) else {
            return "Couldn't run the lookup (offline?)."
        }
        let records = NetDiagEngine.parseDNSLookup(String(data: data, encoding: .utf8) ?? "")
        guard !records.isEmpty else { return "No records for \(target)." }
        return records.joined(separator: "\n")
    }

    private func diagWHOIS(host: String) -> String {
        // Strip URL clutter first (people paste links): host + optional
        // path collapse to the registrable domain, best-effort.
        var target = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if target.contains("://"), let url = URL(string: target), let h = url.host {
            target = h
        } else {
            target = target.components(separatedBy: "/").first ?? target
        }
        guard let clean = NetDiagEngine.cleanDiagHost(target) else {
            return "Enter a domain to inspect."
        }
        let proc = Process()
        proc.launchPath = "/usr/bin/whois"
        proc.arguments = [clean]
        proc.standardOutput = Pipe()
        proc.standardError = FileHandle.nullDevice
        guard let data = try? runMonitorProcess(proc, timeout: 20),
              !data.isEmpty else {
            return "Couldn't reach WHOIS (offline?)."
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        let fields = NetDiagEngine.parseWHOIS(text)
        guard !fields.isEmpty else {
            // Honest fallback: unparseable registrar output shows raw
            // (capped), never an empty card.
            return String(text.prefix(3000)) + (text.count > 3000 ? "\n…truncated" : "")
        }
        return fields.map { "\($0.key.capitalized) \($0.value)" }.joined(separator: "\n")
    }
}
