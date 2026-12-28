import Foundation

// MARK: - TrashPolicy
// Pure trash-tidy rules (Foundation-only). Count-only becomes size + age:
// auto-empty-older-than-N (0 = off, explicit opt-in, destructive paths
// stay confirm-gated upstream), byte formatting, and scan caps so huge
// trash folders never stall the 10s poll.

enum TrashPolicy {
    /// Whether `oldest` may auto-empty under a `days` policy. 0 disables.
    /// Boundary-exact ages do NOT trigger (strictly older only).
    static func shouldAutoEmpty(oldest: Date?, now: Date = Date(), days: Int) -> Bool {
        guard days > 0, let oldest else { return false }
        return now.timeIntervalSince(oldest) > Double(days) * 86400
    }

    /// "1.2 GB" style formatting (nil/negative → "-").
    static func formatBytes(_ bytes: Int64?) -> String {
        guard let bytes, bytes >= 0 else { return "-" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = Double(bytes), i = 0
        while v >= 1024, i < units.count - 1 { v /= 1024; i += 1 }
        return v.truncatingRemainder(dividingBy: 1) == 0
            ? "\(Int(v)) \(units[i])" : String(format: "%.1f %@", v, units[i])
    }
}

// MARK: - FocusStats
// Pure pomodoro proof (Foundation-only). Timer-only becomes tasks-attached
// evidence: daily goal + streaks + week minutes + CSV. Session completion
// events feed `record(completedAt:minutes:)` upstream; midnight rollover
// is calendar-day based (no timezone math, startOfDay).

struct FocusStats: Equatable, Codable {
    /// Completed minutes per day-start.
    var days: [Date: Int] = [:]
    var dailyGoalMinutes: Int = 100  // 4 × 25m default

    private static var calendar: Calendar { Calendar.current }

    mutating func record(completedAt: Date = Date(), minutes: Int) {
        let day = Self.calendar.startOfDay(for: completedAt)
        days[day, default: 0] += minutes
    }

    func minutesToday(now: Date = Date()) -> Int {
        days[Self.calendar.startOfDay(for: now)] ?? 0
    }

    func goalMet(now: Date = Date()) -> Bool {
        minutesToday(now: now) >= dailyGoalMinutes
    }

    /// Consecutive goal-met days ending today/yesterday (streaks survive a
    /// rest day only if today is unmet-but-ongoing, standard habit rule:
    /// streak counts back from yesterday when today is unmet).
    func streak(now: Date = Date()) -> Int {
        var count = 0
        var day = Self.calendar.startOfDay(for: now)
        if (days[day] ?? 0) < dailyGoalMinutes {
            // Today unmet: streak may still continue from yesterday.
            guard let prev = Self.calendar.date(byAdding: .day, value: -1, to: day),
                  (days[prev] ?? 0) >= dailyGoalMinutes else { return 0 }
            day = prev
        }
        while (days[day] ?? 0) >= dailyGoalMinutes {
            count += 1
            guard let prev = Self.calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = prev
        }
        return count
    }

    /// Last-7-day CSV ("date,minutes") for export.
    func csv(now: Date = Date()) -> String {
        var lines = ["date,minutes"]
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        for offset in (0..<7).reversed() {
            guard let day = Self.calendar.date(byAdding: .day, value: -offset,
                                               to: Self.calendar.startOfDay(for: now)) else { continue }
            lines.append("\(fmt.string(from: day)),\(days[day] ?? 0)")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - TempNoteVersions
// Pure version ring for the scratch note (Foundation-only). Autosave keeps
// the last 5 snapshots (10min apart minimum) so a bad clear/paste is
// recoverable. Content caps mirror maxTempNoteBytes upstream.

struct TempNoteVersions: Equatable, Codable {
    struct Snapshot: Equatable, Codable {
        var date: Date
        var body: String
    }

    static let maxVersions = 5
    static let minSpacing: TimeInterval = 10 * 60

    var versions: [Snapshot] = []

    mutating func snapshot(body: String, now: Date = Date()) {
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let last = versions.last,
           now.timeIntervalSince(last.date) < Self.minSpacing || last.body == body {
            return
        }
        versions.append(Snapshot(date: now, body: body))
        if versions.count > Self.maxVersions {
            versions = Array(versions.suffix(Self.maxVersions))
        }
    }
}
