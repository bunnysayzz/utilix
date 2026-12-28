import Foundation

// MARK: - MeetingAgenda
// Pure meeting-list intelligence (Foundation-only, works on CachedMeeting).
// MeetingBar pattern: live/next grouping for one-key join, auto-copy-once
// rule (copy the link when a meeting goes live, never twice), and agenda
// text for copy-today. No EventKit here, the fetch stays in Utilities.
// Sources (adapted concepts, original code): leits/MeetingBar (Apache) ,
// filter all-day/declined/tentative/linkless; Apple TN3153 (EventKit
// calendar types: .subscription/.birthday vs regular CalDAV/Exchange).

/// Where a fetched event belongs: a meeting row, the collapsed all-day
/// hint line, or dropped entirely.
enum MeetingVisibility: Equatable {
    case row
    case allDayHint
    case hidden
}

/// Filter knobs for `visibility`. Defaults encode the glance contract:
/// declined/cancelled never render, all-day entries (own OOO days and
/// subscribed-holiday spam alike) collapse into one hint line instead of
/// meeting rows, and user-unchecked calendars contribute nothing.
struct MeetingFilterOptions: Equatable {
    var hideDeclined = true
    var excludedCalendarIDs: Set<String> = []
}

/// One day's slice of the glance: timed rows + that day's all-day lines.
/// Days sort ascending; empty days are never emitted (Itsycal shows them
/// only behind a pref, the glance hides them).
struct DaySection: Equatable {
    /// Start-of-day in the current calendar.
    let day: Date
    var meetings: [CachedMeeting]
    var allDay: [CachedMeeting]
}

/// One EventKit calendar for the Calendars picker. Rebuilt on every fetch
/// (identifiers are stable; checked state lives in the filter options).
struct CalendarChoice: Identifiable, Equatable {
    enum Kind: String, Equatable {
        case regular
        case subscribed
        case birthday
        case holiday
    }
    let id: String
    let title: String
    let kind: Kind

    var isHolidayOrBirthday: Bool { kind != .regular }

    var kindLabel: String? {
        switch kind {
        case .regular: return nil
        case .subscribed: return "Subscribed"
        case .birthday: return "Birthdays"
        case .holiday: return "Holidays"
        }
    }
}

enum MeetingAgenda {
    /// Pure visibility decision. All-day events never become rows, that is
    /// the holiday-spam fix (a subscribed Holidays entry used to render as
    /// a meeting with an "all day" countdown and poison the menu-bar title).
    /// Timed events always render as rows (even on subscribed calendars ,
    /// e.g. game times), subject only to declined/cancelled/excluded.
    static func visibility(isAllDay: Bool, isDeclined: Bool, isCancelled: Bool,
                           calendarID: String,
                           options: MeetingFilterOptions = .init()) -> MeetingVisibility {
        if isCancelled { return .hidden }
        if isDeclined && options.hideDeclined { return .hidden }
        if options.excludedCalendarIDs.contains(calendarID) { return .hidden }
        if isAllDay { return .allDayHint }
        return .row
    }

    /// Live meetings first (by start), then upcoming (by start). All-day
    /// events sink to the end (glance order, not alpha).
    static func ordered(_ meetings: [CachedMeeting], now: Date = Date()) -> [CachedMeeting] {
        meetings.sorted {
            let lLive = $0.start <= now && now <= $0.end
            let rLive = $1.start <= now && now <= $1.end
            if lLive != rLive { return lLive }
            if $0.isAllDay != $1.isAllDay { return !$0.isAllDay }
            return $0.start < $1.start
        }
    }

    /// Buckets timed rows + all-day lines by start-of-day, days ascending.
    /// Multi-day timed events file under their start day (Itsycal spans
    /// them across days; the glance keeps start-day only, noted). Empty
    /// days are never emitted. Pure, injectable now/calendar, unit-tested.
    static func groupByDay(meetings: [CachedMeeting], allDay: [CachedMeeting],
                           now: Date = Date(),
                           calendar: Calendar = .current) -> [DaySection] {
        var buckets: [Date: (rows: [CachedMeeting], hints: [CachedMeeting])] = [:]
        for m in meetings {
            let day = calendar.startOfDay(for: m.start)
            buckets[day, default: ([], [])].rows.append(m)
        }
        for h in allDay {
            let day = calendar.startOfDay(for: h.start)
            buckets[day, default: ([], [])].hints.append(h)
        }
        return buckets.keys.sorted().map { day in
            let bucket = buckets[day]!
            return DaySection(
                day: day,
                meetings: ordered(bucket.rows, now: now),
                allDay: bucket.hints.sorted { $0.start < $1.start })
        }
    }

    /// Cross-calendar duplicates (Dato rule): same external id, or same
    /// title + start + end when neither side carries one. Keeps the first
    /// (fetch order = calendar sort order), drops the rest. Pure,
    /// unit-tested. External ids ride alongside (never inside the model,
    /// which stays Codable-stable).
    static func deduplicated(_ meetings: [CachedMeeting],
                             externalIDs: [String: String] = [:]) -> [CachedMeeting] {
        var seenExternal = Set<String>()
        var seenFallback = Set<String>()
        var out: [CachedMeeting] = []
        out.reserveCapacity(meetings.count)
        for m in meetings {
            if let ext = externalIDs[m.eventID], !ext.isEmpty {
                guard seenExternal.insert(ext).inserted else { continue }
                out.append(m)
                continue
            }
            let key = "\(m.title.lowercased())|\(m.start.timeIntervalSince1970)|\(m.end.timeIntervalSince1970)"
            guard seenFallback.insert(key).inserted else { continue }
            out.append(m)
        }
        return out
    }

    /// The join target: first live meeting with a link, else the next
    /// upcoming meeting with a link. Nil when nothing is joinable.
    /// Linkless variants (used by the menu-bar title and status lines, which
    /// must reflect what's happening even when there's no Join button).
    static func nextLiveOrUpcoming(_ meetings: [CachedMeeting], now: Date = Date()) -> CachedMeeting? {
        let sorted = ordered(meetings, now: now)
        if let live = sorted.first(where: { $0.start <= now && now <= $0.end }) {
            return live
        }
        return sorted.first { $0.start > now }
    }

    /// The join target: first live meeting with a link, else the next
    /// upcoming meeting with a link. Nil when nothing is joinable.
    static func joinTarget(_ meetings: [CachedMeeting], now: Date = Date()) -> CachedMeeting? {
        let sorted = ordered(meetings, now: now)
        if let live = sorted.first(where: { $0.start <= now && now <= $0.end && $0.joinURL != nil }) {
            return live
        }
        return sorted.first { $0.start > now && $0.joinURL != nil }
    }

    /// Whether the pre-meeting nudge should fire for this meeting.
    ///
    /// Audit batch 6 first recorded "nothing tells the user a meeting is
    /// starting". Checking again, the nudge does exist, but the window was
    /// hardcoded to five minutes and the notification carried no category, so
    /// tapping it did nothing at all. These two rules make the window the
    /// user's and the wording testable.
    static func shouldRemind(minutesUntilStart: Int,
                             leadMinutes: Int,
                             alreadyNotified: Bool) -> Bool {
        guard !alreadyNotified, leadMinutes > 0 else { return false }
        return minutesUntilStart <= leadMinutes
    }

    /// Message for the nudge. "starting now" for a meeting that is due or late,
    /// otherwise the remaining minutes, so the notification never says
    /// "in 0 min".
    static func reminderBody(minutesUntilStart: Int) -> String {
        minutesUntilStart <= 0 ? "Starting now." : "Starting in \(minutesUntilStart) min."
    }

    /// Auto-copy rule: copy only when `meeting` is live, has a link, and
    /// its id is not in `alreadyNotified`. Returns the URL to copy or nil.
    /// Callers insert the id on copy (once ever per meeting).
    /// Wired into the 5-min tick in Utilities.fetchMeetings with a DEDICATED
    /// ledger (`meetingLinkCopiedIDs`, not the nudge set): a T-5min warning
    /// must not mark the live-copy done, or warned meetings never auto-copy.
    static func autoCopyURL(for meeting: CachedMeeting, now: Date = Date(),
                            alreadyNotified: Set<String>) -> URL? {
        guard meeting.start <= now, now <= meeting.end,
              let url = meeting.joinURL,
              !alreadyNotified.contains(meeting.eventID) else { return nil }
        return url
    }

    /// Copy-today text: "9:00 AM - Standup" lines, live marked.
    static func agendaText(_ meetings: [CachedMeeting], now: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.timeStyle = .short
        return ordered(meetings, now: now).map { m in
            let live = (m.start <= now && now <= m.end) ? " ● live" : ""
            return "\(fmt.string(from: m.start)) - \(m.title)\(live)"
        }.joined(separator: "\n")
    }
}

// MARK: - Public holidays (Google holiday ICS, India + world)
//
// The app never had holiday data of its own: it only mirrored subscribed
// EventKit calendars (absent → nothing to enable; present → seeded
// hidden). This provider fetches Google's public holiday ICS feeds (no
// key, no login; verified live 2026-09-18: en.indian#holiday@… serves
// 565 multi-year all-day instances) per selected country, caches per year
// on disk, and converts into ordinary CachedMeetings (calendarID
// HolidayICS.calendarID, all-day) — grouping, caps, dedup, and the
// Calendars picker all work unchanged. Nager.Date was evaluated first and
// rejected: it answers 204 No Content for India (IN not covered).
// Sources: RFC 5545 §3.1 (line unfolding) + §3.8 (VEVENT properties).

/// One public holiday (day is start-of-day in the current calendar).
struct HolidayDay: Equatable {
    let day: Date
    let name: String
}

/// Per-day dots for the week strip.
struct HolidayStripDots: Equatable {
    var hasEvents = false
    var hasHoliday = false
}

/// Holiday fetch state for the Calendars picker row.
enum HolidayState: Equatable {
    case idle
    case loading
    case ready(count: Int)
    case failed(message: String)
}

enum HolidayICS {
    /// Virtual calendar id: toggled through the same excluded-IDs set as
    /// EventKit calendars, so the existing picker + filter just work.
    /// Never seeded-excluded (holidays default ON, unlike subs).
    static let calendarID = "utilix.holidays.api"
    /// Bump to invalidate on-disk caches (parser changes).
    static let cacheVersion = 1

    struct Country: Equatable {
        let code: String
        let name: String
        /// Google public-holiday calendar id (the …#holiday@… part).
        let googleID: String
    }

    /// Every entry verified live (HTTP 200) 2026-09-18. Additions must be
    /// curled first: Google 404s unknown ids and the picker must never
    /// offer a dead country.
    static let countries: [Country] = [
        Country(code: "IN", name: "India", googleID: "en.indian#holiday@group.v.calendar.google.com"),
        Country(code: "US", name: "United States", googleID: "en.usa#holiday@group.v.calendar.google.com"),
        Country(code: "GB", name: "United Kingdom", googleID: "en.uk#holiday@group.v.calendar.google.com"),
        Country(code: "CA", name: "Canada", googleID: "en.canadian#holiday@group.v.calendar.google.com"),
        Country(code: "AU", name: "Australia", googleID: "en.australian#holiday@group.v.calendar.google.com"),
        Country(code: "DE", name: "Germany", googleID: "de.german#holiday@group.v.calendar.google.com"),
        Country(code: "FR", name: "France", googleID: "fr.french#holiday@group.v.calendar.google.com"),
        Country(code: "AE", name: "UAE", googleID: "en.ae#holiday@group.v.calendar.google.com"),
        Country(code: "SG", name: "Singapore", googleID: "en.singapore#holiday@group.v.calendar.google.com"),
        Country(code: "JP", name: "Japan", googleID: "ja.japanese#holiday@group.v.calendar.google.com"),
    ]

    static func country(code: String) -> Country? {
        countries.first { $0.code == code.uppercased() }
    }

    /// Device region when covered, else US. Pure (unit-tested).
    static func defaultCountryCode(regionCode: String?) -> String {
        if let regionCode, country(code: regionCode) != nil { return regionCode.uppercased() }
        return "US"
    }

    static func feedURL(countryCode: String) -> URL? {
        guard let id = country(code: countryCode)?.googleID,
              let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "https://calendar.google.com/calendar/ical/\(encoded)/public/basic.ics")
    }

    static func cacheFileName(countryCode: String, year: Int) -> String {
        "holidays-\(countryCode.uppercased())-\(year)-v\(cacheVersion).ics"
    }

    /// Minimal ICS parser: unfolding + VEVENT DTSTART/SUMMARY only.
    /// Accepts DATE (Google's all-day form) and DATE-TIME (date part).
    /// Skips RRULE/recurrence-ids (Google expands instances), multi-day
    /// spans file under their start day, dupes collapse. Pure.
    static func parse(_ ics: String, calendar: Calendar = .current) -> [HolidayDay] {
        // Unfold: continuation lines begin with space/tab (RFC 5545 §3.1).
        var lines: [String] = []
        lines.reserveCapacity(1024)
        for raw in ics.components(separatedBy: "\n") {
            var line = raw
            if line.hasSuffix("\r") { line = String(line.dropLast()) }
            if (line.hasPrefix(" ") || line.hasPrefix("\t")), !lines.isEmpty {
                lines[lines.count - 1] += line.dropFirst()
            } else {
                lines.append(line)
            }
        }
        var out: [HolidayDay] = []
        var inEvent = false
        var dtstart: String?
        var summary: String?
        for line in lines {
            if line == "BEGIN:VEVENT" {
                inEvent = true
                dtstart = nil
                summary = nil
            } else if line == "END:VEVENT" {
                if inEvent, let d = dtstart, let s = summary,
                   !s.isEmpty, let day = parseDate(d, calendar: calendar) {
                    out.append(HolidayDay(day: day, name: unescape(s)))
                }
                inEvent = false
                dtstart = nil
                summary = nil
            } else if inEvent {
                if line.hasPrefix("DTSTART") { dtstart = propertyValue(line) }
                else if line.hasPrefix("SUMMARY") { summary = propertyValue(line) }
            }
        }
        // Dedupe same day+name (overlapping feeds), sort ascending.
        var seen = Set<String>()
        return out
            .filter { seen.insert("\($0.day.timeIntervalSince1970)|\($0.name)").inserted }
            .sorted { $0.day < $1.day }
    }

    /// Value after the first colon (property may carry ;PARAM=…).
    static func propertyValue(_ line: String) -> String? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        return String(line[line.index(after: colon)...])
    }

    /// "20260319" (or the date half of "20260319T…") → start-of-day.
    static func parseDate(_ value: String, calendar: Calendar = .current) -> Date? {
        let digits = String(value.prefix(8))
        guard digits.count == 8, digits.allSatisfy(\.isNumber),
              let y = Int(digits.prefix(4)), let m = Int(digits.dropFirst(4).prefix(2)),
              let d = Int(digits.dropFirst(6)) else { return nil }
        var comps = DateComponents()
        comps.year = y
        comps.month = m
        comps.day = d
        return calendar.date(from: comps)
    }

    /// ICS text escapes (RFC 5545 §3.3.11): \\ \; \, \n \N.
    static func unescape(_ text: String) -> String {
        var out = text
        out = out.replacingOccurrences(of: "\\N", with: " ")
        out = out.replacingOccurrences(of: "\\n", with: " ")
        out = out.replacingOccurrences(of: "\\,", with: ",")
        out = out.replacingOccurrences(of: "\\;", with: ";")
        out = out.replacingOccurrences(of: "\\\\", with: "\\")
        return out
    }

    /// Days → all-day CachedMeetings inside [from, to), stable ids across
    /// refetches (guarded publish stays quiet when nothing changed).
    static func meetings(_ days: [HolidayDay], countryCode: String, countryName: String,
                         from: Date, to: Date) -> [CachedMeeting] {
        days.filter { $0.day >= from && $0.day < to }.map { h in
            CachedMeeting(
                eventID: "\(calendarID)-\(countryCode.uppercased())-\(Int(h.day.timeIntervalSince1970))-\(h.name)",
                title: h.name,
                start: h.day, end: h.day.addingTimeInterval(86400),
                joinURL: nil,
                calendarTitle: "Holidays · \(countryName)",
                calendarID: calendarID,
                calendarColorHex: nil, location: nil,
                attendeeNames: [], isTentative: false,
                isAllDay: true)
        }
    }

    /// Drops API holidays already present as system-holiday hints (same
    /// title + day — the user enabled both feeds). EK side wins.
    static func dropDuplicates(_ api: [CachedMeeting], against existing: [CachedMeeting]) -> [CachedMeeting] {
        let keys = Set(existing.map { "\($0.title.lowercased())|\(Int($0.start.timeIntervalSince1970))" })
        return api.filter { !keys.contains("\($0.title.lowercased())|\(Int($0.start.timeIntervalSince1970))") }
    }

    /// One dot-pair per strip day: events (timed rows or non-holiday
    /// all-day) + ember holiday dot. Pure, injectable now/calendar.
    static func stripDots(days: [Date], meetings: [CachedMeeting], allDay: [CachedMeeting],
                          calendar: Calendar = .current) -> [Date: HolidayStripDots] {
        var buckets: [Date: HolidayStripDots] = [:]
        for day in days { buckets[calendar.startOfDay(for: day)] = HolidayStripDots() }
        for m in meetings {
            let day = calendar.startOfDay(for: m.start)
            if buckets[day] != nil { buckets[day]?.hasEvents = true }
        }
        for h in allDay {
            let day = calendar.startOfDay(for: h.start)
            guard buckets[day] != nil else { continue }
            if h.calendarID == calendarID { buckets[day]?.hasHoliday = true }
            else { buckets[day]?.hasEvents = true }
        }
        return buckets
    }
}
