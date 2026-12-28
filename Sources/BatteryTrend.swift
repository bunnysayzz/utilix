import Foundation

// MARK: - BatteryTrend
// Pure battery-history math (Foundation-only). coconutBattery pattern:
// ring of dated samples → drain/charge rate → time-remaining estimate +
// capacity health band. Samples come from the existing 30s pmset poll
// upstream; this file never touches I/O. Desktops (no battery) short-
// circuit via empty samples (caller shows the Hide path, not zeros).

struct BatterySample: Equatable, Codable {
    var date: Date
    var percent: Double   // 0...100
    var charging: Bool
}

enum BatteryHealthBand: String {
    case good = "Good"
    case fair = "Fair"
    case service = "Service"
}

enum BatteryTrend {
    /// 7-day ring cap (one sample per poll would explode; callers decimate
    /// to ~15min before appending, enforced here by minimum spacing).
    static let maxSamples = 672
    static let minSpacing: TimeInterval = 15 * 60

    static func append(_ samples: [BatterySample], _ sample: BatterySample) -> [BatterySample] {
        var out = samples
        if let last = out.last, sample.date.timeIntervalSince(last.date) < minSpacing {
            return out
        }
        out.append(sample)
        if out.count > maxSamples {
            out = Array(out.suffix(maxSamples))
        }
        return out
    }

    /// Minutes to empty (discharging) or full (charging) from a linear fit
    /// over the last 2h of same-direction samples. Nil when unknowable
    /// (too few samples, direction flip, flat line).
    static func timeRemaining(samples: [BatterySample], now: Date = Date()) -> Int? {
        let window = samples.filter { now.timeIntervalSince($0.date) <= 2 * 3600 }
        guard window.count >= 2 else { return nil }
        let charging = window.last!.charging
        let same = window.filter { $0.charging == charging }
        guard same.count >= 2,
              let first = same.first, let last = same.last,
              last.date > first.date else { return nil }
        let dtHours = last.date.timeIntervalSince(first.date) / 3600
        guard dtHours > 0 else { return nil }
        let rate = (last.percent - first.percent) / dtHours  // %/h
        if charging {
            guard rate > 0.5 else { return nil }
            return Int(((100 - last.percent) / rate * 60).rounded())
        } else {
            guard rate < -0.5 else { return nil }
            return Int(((last.percent) / -rate * 60).rounded())
        }
    }

    /// Capacity health band from max-capacity % (system_profiler value).
    static func healthBand(maxCapacityPercent: Double?) -> BatteryHealthBand? {
        guard let v = maxCapacityPercent else { return nil }
        if v >= 80 { return .good }
        if v >= 65 { return .fair }
        return .service
    }

    static func formatRemaining(minutes: Int?) -> String {
        guard let minutes, minutes >= 0 else { return "-" }
        if minutes < 60 { return "\(minutes)m left" }
        return "\(minutes / 60)h \(minutes % 60)m left"
    }
}
