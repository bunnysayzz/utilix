import Foundation

// MARK: - SpeedHistory
// Pure speed-test history (Foundation-only). Point-in-time Mbps becomes a
// trend: last-30 runs, best/average, CSV export for provable speeds.
// Cancelled runs never record (callers only append completed results).

struct SpeedRun: Equatable, Codable {
    var date: Date
    var downMbps: Double
    var upMbps: Double
    var pingMs: Double?
}

enum SpeedHistory {
    static let maxRuns = 30

    static func append(_ runs: [SpeedRun], _ run: SpeedRun) -> [SpeedRun] {
        var out = runs
        out.append(run)
        if out.count > maxRuns { out = Array(out.suffix(maxRuns)) }
        return out
    }

    static func average(_ runs: [SpeedRun]) -> (down: Double, up: Double)? {
        guard !runs.isEmpty else { return nil }
        let down = runs.map(\.downMbps).reduce(0, +) / Double(runs.count)
        let up = runs.map(\.upMbps).reduce(0, +) / Double(runs.count)
        return (down, up)
    }

    static func best(_ runs: [SpeedRun]) -> SpeedRun? {
        runs.max { $0.downMbps < $1.downMbps }
    }

    /// "2026-09-13T10:00:00Z,152.3,21.1,9" lines + header. Empty → header
    /// only (importers stay happy, UI shows "Not tested" separately).
    static func csv(_ runs: [SpeedRun]) -> String {
        let fmt = ISO8601DateFormatter()
        var lines = ["timestamp,down_mbps,up_mbps,ping_ms"]
        for r in runs {
            let ping = r.pingMs.map { String($0) } ?? ""
            lines.append("\(fmt.string(from: r.date)),\(r.downMbps),\(r.upMbps),\(ping)")
        }
        return lines.joined(separator: "\n")
    }

    /// Copy-paste report ("Best 152 ↓ / 21 ↑ · Avg 140 ↓ / 19 ↑ · 12 runs").
    static func report(_ runs: [SpeedRun]) -> String? {
        guard let avg = average(runs), let best = best(runs) else { return nil }
        func f(_ v: Double) -> String {
            v.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(v))" : String(format: "%.1f", v)
        }
        return "Best \(f(best.downMbps)) ↓ / \(f(best.upMbps)) ↑ · Avg \(f(avg.down)) ↓ / \(f(avg.up)) ↑ · \(runs.count) runs"
    }

    /// Short run stamp ("Sep 20, 14:05") for history rows. Static formatter
    /// (creation is the expensive part, not formatting).
    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d, HH:mm"
        return f
    }()

    static func shortDate(_ date: Date) -> String {
        shortDateFormatter.string(from: date)
    }
}
