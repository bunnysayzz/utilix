import Foundation
import EventKit

// MARK: - Calendar Meetings (next-event glance + one-click join)
//
// MeetingBar-pattern, scoped: upcoming events with join links, countdown,
// and Join buttons. Not a calendar app (no create/edit, no month grid).
// Reference: leits/MeetingBar (Apache), EventKit fetch + join-link regexes.
// Adapted concepts, original code.

/// One joinable/upcoming event. Decodes old archives: the five Phase-1
/// fields (location/attendees/tentative/calendarID/calendarColorHex) were
/// added later and default via decodeIfPresent, so persisted meetings from
/// earlier builds still decode.
struct CachedMeeting: Codable, Equatable, Identifiable {
    var id: String { eventID }
    let eventID: String
    let title: String
    let start: Date
    let end: Date
    let joinURL: URL?
    let calendarTitle: String
    let calendarID: String
    let calendarColorHex: String?
    let location: String?
    let attendeeNames: [String]
    let isTentative: Bool
    let isAllDay: Bool
    /// The event's own time zone identifier, when the calendar carried one.
    /// Nil for local-time events and for archives written before this field.
    /// Audit batch 8: the row formatted in the local zone with nothing saying
    /// why an invite from another zone read at an odd hour.
    let timeZoneIdentifier: String?

    enum CodingKeys: String, CodingKey {
        case eventID, title, start, end, joinURL, calendarTitle, calendarID
        case calendarColorHex, location, attendeeNames, isTentative, isAllDay
        case timeZoneIdentifier
    }

    init(eventID: String, title: String, start: Date, end: Date,
         joinURL: URL?, calendarTitle: String, calendarID: String = "",
         calendarColorHex: String? = nil, location: String? = nil,
         attendeeNames: [String] = [], isTentative: Bool = false,
         isAllDay: Bool, timeZoneIdentifier: String? = nil) {
        self.eventID = eventID
        self.title = title
        self.start = start
        self.end = end
        self.joinURL = joinURL
        self.calendarTitle = calendarTitle
        self.calendarID = calendarID
        self.calendarColorHex = calendarColorHex
        self.location = location
        self.attendeeNames = attendeeNames
        self.isTentative = isTentative
        self.isAllDay = isAllDay
        self.timeZoneIdentifier = timeZoneIdentifier
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        eventID = try c.decode(String.self, forKey: .eventID)
        title = try c.decode(String.self, forKey: .title)
        start = try c.decode(Date.self, forKey: .start)
        end = try c.decode(Date.self, forKey: .end)
        joinURL = try c.decodeIfPresent(URL.self, forKey: .joinURL)
        calendarTitle = try c.decode(String.self, forKey: .calendarTitle)
        calendarID = try c.decodeIfPresent(String.self, forKey: .calendarID) ?? ""
        calendarColorHex = try c.decodeIfPresent(String.self, forKey: .calendarColorHex)
        location = try c.decodeIfPresent(String.self, forKey: .location)
        attendeeNames = try c.decodeIfPresent([String].self, forKey: .attendeeNames) ?? []
        isTentative = try c.decodeIfPresent(Bool.self, forKey: .isTentative) ?? false
        isAllDay = try c.decode(Bool.self, forKey: .isAllDay)
        timeZoneIdentifier = try c.decodeIfPresent(String.self, forKey: .timeZoneIdentifier)
    }

    var isLive: Bool {
        let now = Date()
        return start <= now && now <= end
    }

    var startsWithinMinutes: Int {
        max(0, Int(start.timeIntervalSinceNow / 60))
    }
}

enum CalendarMeetings {

    /// Extracts a join link from event fields. Order matters: conferencing
    /// data first (most reliable), then location/notes/URL regexes.
    /// Pure, unit-tested.
    static func joinLink(location: String?, notes: String?, url: URL?) -> URL? {
        if let url, isJoinURL(url) { return url }
        for text in [location, notes].compactMap({ $0 }) {
            if let found = firstJoinLink(in: text) { return found }
        }
        return nil
    }

    static func isJoinURL(_ url: URL) -> Bool {
        firstJoinLink(in: url.absoluteString) != nil
    }

    /// Scans free text for the first known meeting link. Service coverage
    /// follows leits/MeetingBar's 50+ list (adapted regexes, original code):
    /// the big five first, then the long tail. Anything else (docs, agendas)
    /// must NOT parse, junk-ignored is a tested contract.
    static func firstJoinLink(in text: String) -> URL? {
        let patterns = [
            // Big five.
            #"https?://[\w.-]*zoom\.us/j/\d[\d?&=%.-]*"#,
            #"https?://[\w.-]*zoom\.us/s/\d[\d?&=%.-]*"#,
            #"https?://[\w.-]*zoom\.us/my/[\w?&=%.-]+"#,
            #"https?://meet\.google\.com/[a-z-]+(?:\?[^\s]*)?"#,
            #"https?://teams\.(?:microsoft|live)\.com[^\s]*"#,
            #"https?://[\w.-]*webex\.com[^\s]*"#,
            // Long tail.
            #"https?://[\w.-]*gotomeeting\.com[^\s]*"#,
            #"https?://[\w.-]*goto\.com[^\s]*"#,
            #"https?://join\.skype\.com[^\s]*"#,
            #"https?://[\w.-]*discord\.(?:com|gg)[^\s]*"#,
            #"https?://meet\.jit\.si[^\s]*"#,
            #"https?://[\w.-]*ringcentral\.com[^\s]*"#,
            #"https?://[\w.-]*bluejeans\.com[^\s]*"#,
            #"https?://[\w.-]*whereby\.com[^\s]*"#,
            #"https?://[\w.-]*chime\.aws[^\s]*"#,
            #"https?://[\w.-]*streamyard\.com[^\s]*"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range, in: text),
                  let url = URL(string: String(text[range])) else { continue }
            return url
        }
        return nil
    }

    /// Short service label for the row subtitle ("Zoom", "Meet", "Teams"…).
    /// Unknown join hosts fall back to their bare host so the row still says
    /// something honest. Pure, unit-tested.
    static func serviceLabel(for url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        if host.contains("zoom.us") { return "Zoom" }
        if host == "meet.google.com" { return "Meet" }
        if host.contains("teams.microsoft.com") || host.contains("teams.live.com") { return "Teams" }
        if host.contains("webex.com") { return "Webex" }
        if host.contains("gotomeeting.com") || host.contains("goto.com") { return "GoTo" }
        if host.contains("skype.com") { return "Skype" }
        if host.contains("discord.com") || host == "discord.gg" || host.hasSuffix(".discord.gg") { return "Discord" }
        if host.contains("jit.si") { return "Jitsi" }
        if host.contains("ringcentral.com") { return "RingCentral" }
        if host.contains("bluejeans.com") { return "BlueJeans" }
        if host.contains("whereby.com") { return "Whereby" }
        if host.contains("chime.aws") { return "Chime" }
        if host.contains("streamyard.com") { return "StreamYard" }
        return url.host ?? "Link"
    }

    /// SF Symbol for the service badge. Monochrome by DESIGN.md, identity
    /// comes from the label, never a brand color.
    static func serviceIcon(for url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        if host.contains("zoom.us") || host.contains("whereby.com") || host.contains("jit.si") {
            return "video.fill"
        }
        if host == "meet.google.com" { return "video.badge.ellipsis" }
        if host.contains("teams.") { return "person.2.fill" }
        if host.contains("webex.com") || host.contains("gotomeeting.com") || host.contains("goto.com")
            || host.contains("ringcentral.com") || host.contains("bluejeans.com") || host.contains("chime.aws") {
            return "phone.fill"
        }
        if host.contains("skype.com") { return "phone.badge.waveform.fill" }
        if host.contains("discord") { return "gamecontroller.fill" }
        if host.contains("streamyard.com") { return "radio.fill" }
        return "link"
    }

    /// Human countdown ("now", "in 5 min", "in 3 h", "Tomorrow", "Fri").
    /// Stays relative through the whole 7-day window: the old version fell
    /// off a cliff at 5h into a bare clock time ("3:30 PM") with no day, so
    /// tomorrow's meetings read as if they were today. Pure, unit-tested,
    /// injectable `now` + `calendar` (DST-safe day math via startOfDay).
    static func countdownText(for meeting: CachedMeeting, now: Date = Date(),
                              calendar: Calendar = .current) -> String {
        if meeting.isAllDay { return "all day" }
        if meeting.start <= now { return "now" }
        let mins = Int(meeting.start.timeIntervalSince(now) / 60)
        if mins < 1 { return "now" }
        if mins < 60 { return "in \(mins) min" }
        let hours = mins / 60
        if hours < 24 {
            // Same clock day → hours; a later day → day name, never a
            // day-less clock time.
            if calendar.isDate(meeting.start, inSameDayAs: now) {
                return "in \(hours) h"
            }
            return dayName(for: meeting.start, now: now, calendar: calendar)
        }
        return dayName(for: meeting.start, now: now, calendar: calendar)
    }

    /// Day-relative name: "Tomorrow", else the weekday ("Friday").
    /// Same-day callers never reach here (hours branch above owns them).
    static func dayName(for date: Date, now: Date = Date(),
                        calendar: Calendar = .current) -> String {
        let startOfNow = calendar.startOfDay(for: now)
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfNow),
           calendar.isDate(date, inSameDayAs: tomorrow) {
            return "Tomorrow"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.dateFormat = "EEEE"
        return formatter.string(from: date)
    }

    /// Clock range ("2:00–2:30 PM"): one formatter pass, shared suffix.
    /// Collapses "2:00 PM – 2:30 PM" into the glanceable form. Pure.
    static func rangeText(for meeting: CachedMeeting) -> String {
        if meeting.isAllDay { return "all day" }
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.timeStyle = .short
        let startText = formatter.string(from: meeting.start)
        let endText = formatter.string(from: meeting.end)
        // Strip a duplicated day-period suffix ("2:00 PM" + "2:30 PM" →
        // "2:00–2:30 PM") when both ends share it.
        let suffixes = [formatter.amSymbol, formatter.pmSymbol].filter { !$0.isEmpty }
        for suffix in suffixes {
            // The separator before AM/PM is not always a plain space
            // (macOS 26 uses a narrow no-break space), so match the
            // suffix itself and trim whatever whitespace precedes it.
            if startText.hasSuffix(suffix), endText.hasSuffix(suffix) {
                var bare = String(startText.dropLast(suffix.count))
                while let last = bare.last, last.isWhitespace { bare.removeLast() }
                if !bare.isEmpty { return "\(bare)–\(endText)" }
            }
        }
        return "\(startText)–\(endText)"
    }

    /// Section header for a day: "Today", "Tomorrow", else "Friday, Sep 19".
    /// Pure, injectable now/calendar.
    static func sectionTitle(for day: Date, now: Date = Date(),
                             calendar: Calendar = .current) -> String {
        let startOfNow = calendar.startOfDay(for: now)
        if calendar.isDate(day, inSameDayAs: startOfNow) { return "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfNow),
           calendar.isDate(day, inSameDayAs: tomorrow) { return "Tomorrow" }
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.dateFormat = "EEEE, MMM d"
        return formatter.string(from: day)
    }

    /// Absolute start time ("3:30 PM") shown next to the countdown so rows
    /// carry both relative and clock time (MeetingBar-style glance).
    static func timeText(for meeting: CachedMeeting) -> String {
        if meeting.isAllDay { return "all day" }
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter.string(from: meeting.start)
    }

    /// Zone badge for a row whose event carries a zone other than the user's
    /// ("PST", "GMT+5:30"), or nil when there is nothing to explain.
    ///
    /// Audit batch 8: the row formatted `timeText`/`rangeText` in the local
    /// zone, so an invite sent from another zone read at a strange hour with
    /// no indication why. Only surfaces when the clock actually differs:
    /// a zone with the same current offset is the same wall time, and a badge
    /// there would be noise. All-day entries have no meaningful zone. Pure,
    /// unit-tested, injectable local zone + `now`.
    static func zoneBadge(for meeting: CachedMeeting,
                          local: TimeZone = .current,
                          now: Date = Date()) -> String? {
        if meeting.isAllDay { return nil }
        guard let identifier = meeting.timeZoneIdentifier,
              let zone = TimeZone(identifier: identifier) else { return nil }
        guard zone.secondsFromGMT(for: meeting.start) != local.secondsFromGMT(for: meeting.start)
        else { return nil }
        return shortZoneLabel(zone, at: meeting.start)
    }

    /// Compact zone label: the abbreviation when the zone has one, else a
    /// GMT offset ("GMT+5:30"). Prefers the abbreviation because that is what
    /// the invite itself showed the sender. Pure.
    static func shortZoneLabel(_ zone: TimeZone, at date: Date) -> String {
        if let abbreviation = zone.abbreviation(for: date), !abbreviation.isEmpty {
            return abbreviation
        }
        let seconds = zone.secondsFromGMT(for: date)
        let sign = seconds < 0 ? "-" : "+"
        let magnitude = abs(seconds)
        let hours = magnitude / 3600
        let minutes = (magnitude % 3600) / 60
        return minutes == 0
            ? "GMT\(sign)\(hours)"
            : String(format: "GMT%@%d:%02d", sign, hours, minutes)
    }

    /// "Updated 4 min ago" line for the agenda, so a stale cache is not
    /// indistinguishable from a genuinely empty day (audit batch 8). Nil
    /// before the first successful fetch. Pure, unit-tested.
    static func freshnessText(since date: Date?, now: Date = Date()) -> String? {
        guard let date else { return nil }
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "Updated just now" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "Updated \(minutes) min ago" }
        let hours = minutes / 60
        if hours < 24 { return "Updated \(hours) h ago" }
        let days = hours / 24
        return days == 1 ? "Updated yesterday" : "Updated \(days) days ago"
    }
}
