import Foundation

// MARK: - World Clock engine
//
// Saved-zone clocks beside the agenda (ItsyCal pairing model: clocks live
// with meetings, not as a 25th utility) + the palette time converter.
// Pure Foundation (TimeZone/Calendar/DateFormatter), zero permissions.
//
// Zone identity is always an Olson identifier ("Asia/Tokyo"). The alias
// table maps what humans type (abbreviations + a curated city list) to
// identifiers. Ambiguous abbreviations pick the most populous interpretation
// and say so in code: IST = Asia/Kolkata, CST = America/Chicago,
// BST = Europe/London. Fiat codes (EUR/GBP/JPY) are deliberately NOT
// aliases — they belong to the currency converter.
enum WorldClockEngine {
    // MARK: Persistence (Tier-3 zone list)

    static let zonesKey = "utilix.worldClockZones"
    static let defaultZones = ["America/New_York", "Europe/London", "Asia/Tokyo"]

    static func loadZones(defaults: UserDefaults = .standard) -> [String] {
        guard let stored = defaults.stringArray(forKey: zonesKey),
              !stored.isEmpty else {
            return defaultZones
        }
        return stored.filter { TimeZone(identifier: $0) != nil }
    }

    static func saveZones(_ zones: [String], defaults: UserDefaults = .standard) {
        defaults.set(zones.filter { TimeZone(identifier: $0) != nil }, forKey: zonesKey)
    }

    // MARK: Alias table (lowercased input -> Olson identifier)

    static let aliases: [String: String] = [
        // UTC family
        "utc": "UTC", "gmt": "GMT",
        // North America
        "pt": "America/Los_Angeles", "pst": "America/Los_Angeles",
        "pdt": "America/Los_Angeles", "la": "America/Los_Angeles",
        "sf": "America/Los_Angeles", "seattle": "America/Los_Angeles",
        "mt": "America/Denver", "mst": "America/Denver",
        "ct": "America/Chicago", "cst": "America/Chicago",
        "chicago": "America/Chicago",
        "et": "America/New_York", "est": "America/New_York",
        "edt": "America/New_York", "nyc": "America/New_York",
        "newyork": "America/New_York", "new york": "America/New_York",
        "toronto": "America/Toronto",
        // Latin America
        "mexico city": "America/Mexico_City", "mexico": "America/Mexico_City",
        "sao paulo": "America/Sao_Paulo",
        // Europe
        "gmt0": "GMT", "bst": "Europe/London", "london": "Europe/London",
        "cet": "CET", "cest": "CET", "paris": "Europe/Paris",
        "berlin": "Europe/Berlin", "madrid": "Europe/Madrid",
        "rome": "Europe/Rome", "amsterdam": "Europe/Amsterdam",
        "eet": "Europe/Athens", "athens": "Europe/Athens",
        "msk": "Europe/Moscow", "moscow": "Europe/Moscow",
        // Africa / Middle East
        "cairo": "Africa/Cairo", "nairobi": "Africa/Nairobi",
        "gst": "Asia/Dubai", "dubai": "Asia/Dubai",
        // Asia
        "ist": "Asia/Kolkata", "mumbai": "Asia/Kolkata",
        "delhi": "Asia/Kolkata", "kolkata": "Asia/Kolkata",
        "ict": "Asia/Bangkok", "bangkok": "Asia/Bangkok",
        "sgt": "Asia/Singapore", "singapore": "Asia/Singapore",
        "hkt": "Asia/Hong_Kong", "hongkong": "Asia/Hong_Kong",
        "hong kong": "Asia/Hong_Kong",
        "cst-asia": "Asia/Shanghai", "beijing": "Asia/Shanghai",
        "shanghai": "Asia/Shanghai",
        "jst": "Asia/Tokyo", "tokyo": "Asia/Tokyo",
        "kst": "Asia/Seoul", "seoul": "Asia/Seoul",
        // Oceania
        "aest": "Australia/Sydney", "sydney": "Australia/Sydney",
        "nzst": "Pacific/Auckland", "auckland": "Pacific/Auckland",
        // Pacific
        "hst": "Pacific/Honolulu", "honolulu": "Pacific/Honolulu",
    ]

    /// Identifier first (full Olson names pass through), then the alias
    /// table, then the system abbreviation table as a last resort.
    static func resolveZone(_ token: String) -> TimeZone? {
        let key = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        if let direct = TimeZone(identifier: token.trimmingCharacters(in: .whitespacesAndNewlines)),
           direct.identifier.contains("/") || direct.identifier == "UTC" || direct.identifier == "GMT" {
            return direct
        }
        if let mapped = aliases[key], let zone = TimeZone(identifier: mapped) {
            return zone
        }
        // Last resort: system abbreviations ("PST" etc.). Never force-unwrap
        // locale behavior: a miss returns nil and the query stays quiet.
        return TimeZone(abbreviation: token.uppercased())
    }

    /// Curated add-list (identifier + city label), stable order.
    static let curatedZones: [(id: String, city: String)] = [
        ("Pacific/Honolulu", "Honolulu"), ("America/Los_Angeles", "Los Angeles"),
        ("America/Denver", "Denver"), ("America/Chicago", "Chicago"),
        ("America/New_York", "New York"), ("America/Toronto", "Toronto"),
        ("America/Sao_Paulo", "São Paulo"), ("GMT", "Reykjavik"),
        ("Europe/London", "London"), ("Europe/Paris", "Paris"),
        ("Europe/Berlin", "Berlin"), ("Europe/Athens", "Athens"),
        ("Europe/Moscow", "Moscow"), ("Africa/Cairo", "Cairo"),
        ("Asia/Dubai", "Dubai"), ("Asia/Kolkata", "Mumbai"),
        ("Asia/Bangkok", "Bangkok"), ("Asia/Singapore", "Singapore"),
        ("Asia/Hong_Kong", "Hong Kong"), ("Asia/Shanghai", "Shanghai"),
        ("Asia/Tokyo", "Tokyo"), ("Asia/Seoul", "Seoul"),
        ("Australia/Sydney", "Sydney"), ("Pacific/Auckland", "Auckland"),
    ]

    // MARK: Formatting (en_US_POSIX: stable across user locales, tested)

    static func timeFormatter(in zone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "h:mm a"
        return f
    }

    static func shortLabel(for identifier: String) -> String {
        curatedZones.first(where: { $0.id == identifier })?.city
            ?? identifier.split(separator: "/").last.map(String.init)
            ?? identifier
    }

    /// "UTC+5:30" style offset for a zone at a date (DST-aware).
    static func offsetLabel(for zone: TimeZone, at date: Date) -> String {
        let seconds = zone.secondsFromGMT(for: date)
        let sign = seconds >= 0 ? "+" : "-"
        let abs = abs(seconds)
        return String(format: "UTC%@%d:%02d", sign, abs / 3600, (abs % 3600) / 60)
    }

    // MARK: Conversion core (pure, DST-safe via Calendar in-zone math)

    /// Interprets hour/minute on the calendar day of `reference` IN
    /// `zone`, returning the instant. Calendar does the DST work: nonexistent
    /// wall times resolve forward, ambiguous ones take the earlier offset.
    static func instant(hour: Int, minute: Int, in zone: TimeZone,
                        reference: Date) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        var parts = cal.dateComponents([.year, .month, .day], from: reference)
        parts.hour = hour
        parts.minute = minute
        return cal.date(from: parts)
    }

    // MARK: Query parsing (palette shapes)

    struct TimeQuery {
        let hour: Int
        let minute: Int
        let fromZone: TimeZone
        let toZone: TimeZone
        let fromLabel: String
        let toLabel: String
    }

    /// Time tokens REQUIRE am/pm or a colon ("3pm", "15:30"): bare hours
    /// ("2") stay out so number queries never hijack into time.
    static func parseTimeToken(_ token: String) -> (hour: Int, minute: Int)? {
        let t = token.lowercased()
        var meridiem: String? = nil
        var core = t
        if t.hasSuffix("am") || t.hasSuffix("pm") {
            meridiem = String(t.suffix(2))
            core = String(t.dropLast(2))
        }
        let parts = core.split(separator: ":")
        guard parts.count <= 2,
              let hourRaw = Int(parts[0]),
              parts.allSatisfy({ Int($0) != nil }) else { return nil }
        let minute = parts.count == 2 ? Int(parts[1])! : 0
        guard minute >= 0 && minute < 60 else { return nil }
        if let meridiem {
            guard hourRaw >= 1 && hourRaw <= 12 else { return nil }
            var hour = hourRaw % 12
            if meridiem == "pm" { hour += 12 }
            return (hour, minute)
        }
        guard hourRaw >= 0 && hourRaw <= 23, parts.count == 2 else { return nil }
        return (hourRaw, minute)
    }

    /// Shapes (already-lowercased words): "3pm cet in jst" (from→to),
    /// "3pm in jst" (local→to), "jst" (now there). Returns nil for
    /// anything else — the query stays quiet, never a wrong answer.
    static func parseQuery(_ words: [String], localZone: TimeZone) -> TimeQuery? {
        guard !words.isEmpty else { return nil }
        // Shape 3: bare zone.
        if words.count == 1, let zone = resolveZone(words[0]) {
            let now = Date()
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = localZone
            let parts = cal.dateComponents([.hour, .minute], from: now)
            return TimeQuery(hour: parts.hour ?? 0, minute: parts.minute ?? 0,
                             fromZone: localZone, toZone: zone,
                             fromLabel: "local", toLabel: words[0])
        }
        guard let time = parseTimeToken(words[0]) else { return nil }
        // Shape 1: "<time> <from> in|to <to>".
        if words.count >= 4,
           ["in", "to"].contains(words[words.count - 2]),
           let from = resolveZone(words[1..<words.count - 2].joined(separator: " ")),
           let to = resolveZone(words[words.count - 1]) {
            return TimeQuery(hour: time.hour, minute: time.minute,
                             fromZone: from, toZone: to,
                             fromLabel: words[1..<words.count - 2].joined(separator: " "),
                             toLabel: words[words.count - 1])
        }
        // Shape 2: "<time> in|to <to>" (from local).
        if words.count >= 3, ["in", "to"].contains(words[1]),
           let to = resolveZone(words[2...].joined(separator: " ")) {
            return TimeQuery(hour: time.hour, minute: time.minute,
                             fromZone: localZone, toZone: to,
                             fromLabel: "local", toLabel: words[2...].joined(separator: " "))
        }
        return nil
    }

    /// Builds the palette ConverterResult for a raw query. Nil when quiet.
    /// Reference date injectable (unit-tested, hermetic).
    static func convertQuery(_ rawQuery: String, localZone: TimeZone = .current,
                             now: Date = Date()) -> ConverterResult? {
        let normalized = rawQuery.lowercased()
            .replacingOccurrences(of: "->", with: " to ")
            .replacingOccurrences(of: "→", with: " to ")
            .replacingOccurrences(of: "=", with: " to ")
        let words = normalized.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let query = parseQuery(words, localZone: localZone) else { return nil }
        guard let instant = instant(hour: query.hour, minute: query.minute,
                                    in: query.fromZone, reference: now) else { return nil }
        let out = timeFormatter(in: query.toZone).string(from: instant)
        let fromShown = timeFormatter(in: query.fromZone).string(from: instant)
        return ConverterResult(
            query: rawQuery,
            icon: "globe",
            title: "\(fromShown) \(query.fromLabel) in \(query.toLabel)",
            detail: "\(fromShown) \(offsetLabel(for: query.fromZone, at: now)) → \(offsetLabel(for: query.toZone, at: now))",
            answer: out,
            answerSuffix: query.toLabel.uppercased(),
            copyText: "\(out) \(query.toLabel.uppercased())",
            isApproximate: false)
    }
}
