import Foundation
#if DEBUG
@testable import UtilixCore

// Calendar join-link parsing + countdown. No EventKit in tests (TCC prompt);
// fetch mapping is a straight struct lift, verified by review.
func runCalendarTests() {

    func meeting(startOffset: TimeInterval, endOffset: TimeInterval,
                 title: String = "Standup") -> CachedMeeting {
        let now = Date()
        return CachedMeeting(eventID: UUID().uuidString, title: title,
                             start: now.addingTimeInterval(startOffset),
                             end: now.addingTimeInterval(endOffset),
                             joinURL: nil, calendarTitle: "Work", isAllDay: false)
    }

    T.run("join links recognized per service, junk ignored") {
        T.expectEqual(
            CalendarMeetings.firstJoinLink(in: "Join: https://zoom.us/j/123456789?pwd=abc")?.host,
            "zoom.us")
        T.expectEqual(
            CalendarMeetings.firstJoinLink(in: "meet at https://meet.google.com/abc-defg-hij today")?.host,
            "meet.google.com")
        T.expectEqual(
            CalendarMeetings.firstJoinLink(in: "https://teams.microsoft.com/l/meetup-join/19%3ameeting")?.host,
            "teams.microsoft.com")
        T.expectEqual(
            CalendarMeetings.firstJoinLink(in: "https://example.webex.com/meet/jdoe")?.host,
            "example.webex.com")
        T.expectNil(CalendarMeetings.firstJoinLink(in: "No link here, just lunch"))
        T.expectNil(CalendarMeetings.firstJoinLink(in: "https://example.com/page"))
    }

    T.run("long-tail services parse, agenda links still ignored") {
        // Adapted coverage from leits/MeetingBar's 50+ service list.
        let cases: [(String, String)] = [
            ("https://acme.zoom.us/my/jdoe", "acme.zoom.us"),
            ("x https://teams.live.com/l/community/abc", "teams.live.com"),
            ("https://global.gotomeeting.com/join/123", "global.gotomeeting.com"),
            ("https://join.skype.com/abc123", "join.skype.com"),
            ("https://discord.com/channels/1/2", "discord.com"),
            ("huddle https://meet.jit.si/standup", "meet.jit.si"),
            ("https://meetings.ringcentral.com/j/1", "meetings.ringcentral.com"),
            ("https://acme.bluejeans.com/123", "acme.bluejeans.com"),
            ("room https://acme.whereby.com/lobby", "acme.whereby.com"),
            ("https://chime.aws/1234", "chime.aws"),
            ("https://streamyard.com/abcd", "streamyard.com"),
        ]
        for (text, host) in cases {
            T.expectEqual(CalendarMeetings.firstJoinLink(in: text)?.host, host, text)
        }
        T.expectNil(CalendarMeetings.firstJoinLink(in: "https://docs.google.com/document/d/1"))
        T.expectNil(CalendarMeetings.firstJoinLink(in: "https://github.com/leits/MeetingBar"))
    }

    T.run("service labels and icons stay monochrome-honest") {
        T.expectEqual(CalendarMeetings.serviceLabel(for: URL(string: "https://zoom.us/j/1")!), "Zoom")
        T.expectEqual(CalendarMeetings.serviceLabel(for: URL(string: "https://meet.google.com/a-b-c")!), "Meet")
        T.expectEqual(CalendarMeetings.serviceLabel(for: URL(string: "https://teams.live.com/x")!), "Teams")
        T.expectEqual(CalendarMeetings.serviceLabel(for: URL(string: "https://meet.jit.si/x")!), "Jitsi")
        T.expectEqual(CalendarMeetings.serviceLabel(for: URL(string: "https://discord.com/x")!), "Discord")
        T.expectEqual(CalendarMeetings.serviceIcon(for: URL(string: "https://zoom.us/j/1")!), "video.fill")
        T.expectEqual(CalendarMeetings.serviceIcon(for: URL(string: "https://teams.live.com/x")!), "person.2.fill")
    }

    T.run("direct event URL passes through when joinable") {
        let zoom = URL(string: "https://zoom.us/j/999")!
        T.expectEqual(CalendarMeetings.joinLink(location: nil, notes: nil, url: zoom), zoom)
        let plain = URL(string: "https://example.com/agenda")!
        T.expectNil(CalendarMeetings.joinLink(location: nil, notes: nil, url: plain))
    }

    T.run("location beats notes, notes beat nothing") {
        let notes = "Notes https://meet.google.com/aaa-bbbb-ccc"
        let loc = "Room https://zoom.us/j/111"
        // Location is the canonical join field (agenda links in notes aren't
        // the meeting), so it wins when both parse.
        T.expectEqual(
            CalendarMeetings.joinLink(location: loc, notes: notes, url: nil)?.host,
            "zoom.us")
        T.expectEqual(
            CalendarMeetings.joinLink(location: "Room 4B", notes: notes, url: nil)?.host,
            "meet.google.com")
    }

    T.run("countdown reads naturally across ranges") {
        // Fixed clock (Mon 2026-09-14 09:00 UTC): the 2 h case must stay
        // same-day. The old relative-offset version flaked after 22:00
        // local — start crossed midnight so the day-aware rule correctly
        // returned "Tomorrow", failing the "in 2 h" expectation. Pinning
        // the clock (same pattern as "stays relative across the 7-day
        // window" below) makes every range deterministic.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let monday = cal.date(from: DateComponents(year: 2026, month: 9, day: 14, hour: 9))!
        func at(_ startOffset: TimeInterval, _ endOffset: TimeInterval) -> CachedMeeting {
            CachedMeeting(eventID: UUID().uuidString, title: "Standup",
                          start: monday.addingTimeInterval(startOffset),
                          end: monday.addingTimeInterval(endOffset),
                          joinURL: nil, calendarTitle: "Work", isAllDay: false)
        }
        T.expectEqual(CalendarMeetings.countdownText(for: at(-60, 600), now: monday, calendar: cal), "now")
        T.expectEqual(CalendarMeetings.countdownText(for: at(300, 900), now: monday, calendar: cal), "in 5 min")
        T.expectEqual(CalendarMeetings.countdownText(for: at(7200, 9000), now: monday, calendar: cal), "in 2 h")
        let allDay = CachedMeeting(eventID: "x", title: "Holiday", start: monday,
                                   end: monday.addingTimeInterval(3600),
                                   joinURL: nil, calendarTitle: "C", isAllDay: true)
        T.expectEqual(CalendarMeetings.countdownText(for: allDay, now: monday, calendar: cal), "all day")
    }

    T.run("liveness and starts-within math") {
        let live = meeting(startOffset: -300, endOffset: 300)
        T.expect(live.isLive)
        T.expectEqual(live.startsWithinMinutes, 0)
        let future = meeting(startOffset: 600, endOffset: 1200)
        T.expect(!future.isLive)
        T.expect(future.startsWithinMinutes >= 9 && future.startsWithinMinutes <= 10)
    }

    T.run("visibility: only timed meetings become rows") {
        // The reported bug: a subscribed-Holidays all-day entry rendered as
        // a meeting row with an "all day" countdown. Now no all-day event
        // ever becomes a row, and timed events from subscribed calendars
        // (game times) still do.
        T.expectEqual(MeetingAgenda.visibility(isAllDay: true, isDeclined: false, isCancelled: false, calendarID: "hol"), .allDayHint)
        T.expectEqual(MeetingAgenda.visibility(isAllDay: false, isDeclined: false, isCancelled: false, calendarID: "hol"), .row)
        T.expectEqual(MeetingAgenda.visibility(isAllDay: false, isDeclined: false, isCancelled: false, calendarID: "work"), .row)
        T.expectEqual(MeetingAgenda.visibility(isAllDay: true, isDeclined: false, isCancelled: false, calendarID: "work"), .allDayHint)
        // Declined and cancelled never render, even timed.
        T.expectEqual(MeetingAgenda.visibility(isAllDay: false, isDeclined: true, isCancelled: false, calendarID: "work"), .hidden)
        T.expectEqual(MeetingAgenda.visibility(isAllDay: false, isDeclined: false, isCancelled: true, calendarID: "work"), .hidden)
        // User-unchecked calendars contribute nothing.
        T.expectEqual(
            MeetingAgenda.visibility(isAllDay: false, isDeclined: false, isCancelled: false, calendarID: "spam",
                                     options: MeetingFilterOptions(excludedCalendarIDs: ["spam"])),
            .hidden)
        T.expectEqual(
            MeetingAgenda.visibility(isAllDay: true, isDeclined: false, isCancelled: false, calendarID: "spam",
                                     options: MeetingFilterOptions(excludedCalendarIDs: ["spam"])),
            .hidden)
        // Hiding declined is the default but stays opt-out.
        T.expectEqual(
            MeetingAgenda.visibility(isAllDay: false, isDeclined: true, isCancelled: false, calendarID: "work",
                                     options: MeetingFilterOptions(hideDeclined: false)),
            .row)
    }

    T.run("glance order keeps live first past holiday rows") {
        let now = Date()
        func row(_ id: String, _ start: TimeInterval, _ end: TimeInterval) -> CachedMeeting {
            CachedMeeting(eventID: id, title: id, start: now.addingTimeInterval(start),
                          end: now.addingTimeInterval(end), joinURL: nil,
                          calendarTitle: "W", isAllDay: false)
        }
        let live = row("live", -300, 1500)
        let next = row("next", 600, 2400)
        T.expectEqual(MeetingAgenda.ordered([next, live], now: now).map(\.eventID), ["live", "next"])
        // joinTarget needs links; nextLiveOrUpcoming drives the title/status
        // lines which reflect reality even when nothing is joinable.
        T.expectEqual(MeetingAgenda.nextLiveOrUpcoming([next, live], now: now)?.eventID, "live")
        let linked = [next, live].map { m in
            CachedMeeting(eventID: m.eventID, title: m.title, start: m.start, end: m.end,
                          joinURL: URL(string: "https://zoom.us/j/1"), calendarTitle: "W", isAllDay: false)
        }
        T.expectEqual(MeetingAgenda.joinTarget(linked, now: now)?.eventID, "live")
    }

    T.run("calendar choices flag subscribed and birthday kinds") {
        T.expect(CalendarChoice(id: "a", title: "Holidays", kind: .subscribed).isHolidayOrBirthday)
        T.expect(CalendarChoice(id: "b", title: "Birthdays", kind: .birthday).isHolidayOrBirthday)
        T.expect(!CalendarChoice(id: "c", title: "Work", kind: .regular).isHolidayOrBirthday)
        T.expectEqual(CalendarChoice(id: "a", title: "Holidays", kind: .subscribed).kindLabel, "Subscribed")
        T.expectNil(CalendarChoice(id: "c", title: "Work", kind: .regular).kindLabel)
    }

    T.run("next-or-join target ignores sort order, prefers live") {
        // Cross-check regression: the pane jump card, palette Enter, and the
        // title/status lines must agree on the SAME meeting. joinTarget is
        // the single source, raw `.first` used to disagree past holiday
        // rows and an unordered fetch.
        let now = Date()
        func linked(_ id: String, _ start: TimeInterval, _ end: TimeInterval) -> CachedMeeting {
            CachedMeeting(eventID: id, title: id, start: now.addingTimeInterval(start),
                          end: now.addingTimeInterval(end),
                          joinURL: URL(string: "https://zoom.us/j/1"),
                          calendarTitle: "W", isAllDay: false)
        }
        let live = linked("live", -300, 1500)
        let next = linked("next", 600, 2400)
        T.expectEqual(MeetingAgenda.joinTarget([next, live], now: now)?.eventID, "live")
        T.expectEqual(MeetingAgenda.nextLiveOrUpcoming([next, live], now: now)?.eventID, "live")
        T.expectEqual(MeetingAgenda.joinTarget([next], now: now)?.eventID, "next")
        // Linkless meetings count for the title line, never for join.
        let plain = CachedMeeting(eventID: "plain", title: "plain", start: now.addingTimeInterval(60),
                                  end: now.addingTimeInterval(900), joinURL: nil,
                                  calendarTitle: "W", isAllDay: false)
        T.expectNil(MeetingAgenda.joinTarget([plain], now: now))
        T.expectEqual(MeetingAgenda.nextLiveOrUpcoming([plain], now: now)?.eventID, "plain")
    }

    T.run("countdown stays relative across the 7-day window") {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        // Fixed Monday 2026-09-14 09:00 UTC, DST-free math.
        let monday = cal.date(from: DateComponents(year: 2026, month: 9, day: 14, hour: 9))!
        func at(_ dayOffset: Int, hour: Int, minute: Int = 0, title: String = "M") -> CachedMeeting {
            let day = cal.date(byAdding: .day, value: dayOffset, to: monday)!
            let start = cal.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
            return CachedMeeting(eventID: UUID().uuidString, title: title,
                                 start: start, end: start.addingTimeInterval(1800),
                                 joinURL: nil, calendarTitle: "W", isAllDay: false)
        }
        T.expectEqual(CalendarMeetings.countdownText(for: at(0, hour: 9, minute: 5), now: monday, calendar: cal), "in 5 min")
        T.expectEqual(CalendarMeetings.countdownText(for: at(0, hour: 12), now: monday, calendar: cal), "in 3 h")
        // Same-day late evening still hours, never a day-less clock time.
        T.expectEqual(CalendarMeetings.countdownText(for: at(0, hour: 23), now: monday, calendar: cal), "in 14 h")
        // Next day names the day, never a bare clock time (the old cliff).
        T.expectEqual(CalendarMeetings.countdownText(for: at(1, hour: 10), now: monday, calendar: cal), "Tomorrow")
        T.expectEqual(CalendarMeetings.countdownText(for: at(3, hour: 10), now: monday, calendar: cal), "Thursday")
        T.expectEqual(CalendarMeetings.countdownText(for: at(6, hour: 10), now: monday, calendar: cal), "Sunday")
    }

    T.run("section titles read Today, Tomorrow, weekday") {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let monday = cal.date(from: DateComponents(year: 2026, month: 9, day: 14, hour: 9))!
        let tuesday = cal.date(byAdding: .day, value: 1, to: monday)!
        let friday = cal.date(byAdding: .day, value: 4, to: monday)!
        T.expectEqual(CalendarMeetings.sectionTitle(for: cal.startOfDay(for: monday), now: monday, calendar: cal), "Today")
        T.expectEqual(CalendarMeetings.sectionTitle(for: cal.startOfDay(for: tuesday), now: monday, calendar: cal), "Tomorrow")
        T.expect(CalendarMeetings.sectionTitle(for: cal.startOfDay(for: friday), now: monday, calendar: cal).contains("Friday"))
    }

    T.run("range text collapses the shared suffix") {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = cal.date(from: DateComponents(year: 2026, month: 9, day: 14, hour: 14))!
        let meeting = CachedMeeting(eventID: "r", title: "R",
                                    start: day, end: day.addingTimeInterval(1800),
                                    joinURL: nil, calendarTitle: "W", isAllDay: false)
        let range = CalendarMeetings.rangeText(for: meeting)
        // One clock reading, not "2:00 PM–2:30 PM" twice over.
        T.expect(range.contains("–"))
        T.expectFalse(range.contains("PM–2"))
    }

    T.run("groupByDay buckets days ascending, all-day lands in its day") {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let monday = cal.date(from: DateComponents(year: 2026, month: 9, day: 14, hour: 9))!
        func timed(_ id: String, dayOffset: Int, hour: Int) -> CachedMeeting {
            let day = cal.date(byAdding: .day, value: dayOffset, to: monday)!
            let start = cal.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
            return CachedMeeting(eventID: id, title: id, start: start,
                                 end: start.addingTimeInterval(1800),
                                 joinURL: nil, calendarTitle: "W", isAllDay: false)
        }
        func hint(_ id: String, dayOffset: Int) -> CachedMeeting {
            let day = cal.date(byAdding: .day, value: dayOffset, to: monday)!
            return CachedMeeting(eventID: id, title: id, start: day,
                                 end: day.addingTimeInterval(3600),
                                 joinURL: nil, calendarTitle: "H", isAllDay: true)
        }
        let sections = MeetingAgenda.groupByDay(
            meetings: [timed("wed", dayOffset: 2, hour: 10), timed("mon", dayOffset: 0, hour: 14)],
            allDay: [hint("hol", dayOffset: 2)],
            now: monday, calendar: cal)
        T.expectEqual(sections.count, 2)
        T.expectEqual(sections[0].meetings.map(\.eventID), ["mon"])
        T.expect(sections[0].allDay.isEmpty)
        T.expectEqual(sections[1].meetings.map(\.eventID), ["wed"])
        T.expectEqual(sections[1].allDay.map(\.eventID), ["hol"])
        // Live-first order holds inside a day.
        let liveDay = MeetingAgenda.groupByDay(
            meetings: [timed("later", dayOffset: 0, hour: 12),
                       CachedMeeting(eventID: "live", title: "live",
                                     start: monday.addingTimeInterval(-300),
                                     end: monday.addingTimeInterval(1500),
                                     joinURL: nil, calendarTitle: "W", isAllDay: false)],
            allDay: [], now: monday, calendar: cal)
        T.expectEqual(liveDay.first?.meetings.map(\.eventID), ["live", "later"])
        // Empty input emits no days (glance hides empty days).
        T.expect(MeetingAgenda.groupByDay(meetings: [], allDay: [], now: monday, calendar: cal).isEmpty)
    }

    T.run("dedup collapses cross-calendar duplicates") {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = cal.date(from: DateComponents(year: 2026, month: 9, day: 14, hour: 10))!
        let end = start.addingTimeInterval(1800)
        func row(_ id: String, title: String, calID: String) -> CachedMeeting {
            CachedMeeting(eventID: id, title: title, start: start, end: end,
                          joinURL: nil, calendarTitle: "C", calendarID: calID, isAllDay: false)
        }
        // Same external id on two calendars → one survives.
        let dupes = MeetingAgenda.deduplicated(
            [row("a1", title: "Standup", calID: "work"), row("a2", title: "Standup", calID: "gmail")],
            externalIDs: ["a1": "ext-1", "a2": "ext-1"])
        T.expectEqual(dupes.map(\.eventID), ["a1"])
        // No external ids: same title+start+end still collapses.
        let dupes2 = MeetingAgenda.deduplicated(
            [row("b1", title: "Standup", calID: "work"), row("b2", title: "STANDUP", calID: "gmail")])
        T.expectEqual(dupes2.map(\.eventID), ["b1"])
        // Distinct meetings survive.
        let kept = MeetingAgenda.deduplicated(
            [row("c1", title: "Standup", calID: "work"), row("c2", title: "Review", calID: "work")])
        T.expectEqual(kept.count, 2)
    }

    T.run("tentative meetings carry the flag through the model") {
        let m = CachedMeeting(eventID: "t", title: "Maybe", start: Date(), end: Date().addingTimeInterval(600),
                              joinURL: nil, calendarTitle: "W", calendarID: "w",
                              location: "Room 4B", attendeeNames: ["Ana", "Bo"],
                              isTentative: true, isAllDay: false)
        T.expect(m.isTentative)
        T.expectEqual(m.location, "Room 4B")
        T.expectEqual(m.attendeeNames, ["Ana", "Bo"])
        // Old archives without the new keys still decode.
        let legacyJSON = """
        {"eventID":"x","title":"Old","start":\(Date().timeIntervalSince1970),"end":\(Date().timeIntervalSince1970 + 600),"calendarTitle":"W","isAllDay":false}
        """.data(using: .utf8)!
        let decoded = try! JSONDecoder().decode(CachedMeeting.self, from: legacyJSON)
        T.expectEqual(decoded.calendarID, "")
        T.expectFalse(decoded.isTentative)
        T.expect(decoded.attendeeNames.isEmpty)
    }

    T.run("midnight interval lands on the next boundary") {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        // 23:30 Monday → 1800s to Tuesday 00:00, never 0, never negative.
        let late = cal.date(from: DateComponents(year: 2026, month: 9, day: 14, hour: 23, minute: 30))!
        T.expectClose(Utilities.secondsUntilNextMidnight(from: late, calendar: cal), 1800, accuracy: 1)
        let noon = cal.date(from: DateComponents(year: 2026, month: 9, day: 14, hour: 12))!
        T.expectClose(Utilities.secondsUntilNextMidnight(from: noon, calendar: cal), 12 * 3600, accuracy: 1)
    }

    T.run("holiday country map covers India + world, defaults sanely") {
        // India is the point (Nager.Date 204s it — the reason for ICS).
        T.expectEqual(HolidayICS.country(code: "IN")?.name, "India")
        T.expect(HolidayICS.countries.count >= 10, "world coverage, not just India")
        for c in HolidayICS.countries {
            T.expectFalse(c.googleID.isEmpty, c.code)
            T.expect(c.googleID.contains("#holiday@group.v.calendar.google.com"), c.code)
        }
        T.expectEqual(HolidayICS.defaultCountryCode(regionCode: "IN"), "IN")
        T.expectEqual(HolidayICS.defaultCountryCode(regionCode: "in"), "IN")
        T.expectEqual(HolidayICS.defaultCountryCode(regionCode: "XX"), "US")
        T.expectEqual(HolidayICS.defaultCountryCode(regionCode: nil), "US")
        T.expectNil(HolidayICS.feedURL(countryCode: "XX"))
        T.expect(HolidayICS.feedURL(countryCode: "IN")?.absoluteString.contains("calendar.google.com") == true)
        T.expectEqual(HolidayICS.cacheFileName(countryCode: "IN", year: 2026), "holidays-IN-2026-v1.ics")
    }

    T.run("holiday ICS parses DATE instances, unfolds, unescapes") {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let ics = """
        BEGIN:VCALENDAR\r
        BEGIN:VEVENT\r
        DTSTART;VALUE=DATE:20260319\r
        DTEND;VALUE=DATE:20260320\r
        SUMMARY:Diwali/Deepavali\r
        END:VEVENT\r
        BEGIN:VEVENT\r
        DTSTART;VALUE=DATE:20260126\r
        DTEND;VALUE=DATE:20260127\r
        SUMMARY:Republic Day\r
        END:VEVENT\r
        BEGIN:VEVENT\r
        DTSTART;VALUE=DATE:20260126\r
        DTEND;VALUE=DATE:20260127\r
        SUMMARY:Folded\\, continued\r
         title here\r
        END:VEVENT\r
        BEGIN:VEVENT\r
        DTSTART;VALUE=DATE:20260126\r
        DTEND;VALUE=DATE:20260127\r
        SUMMARY:Republic Day\r
        END:VEVENT\r
        END:VCALENDAR\r
        """
        let days = HolidayICS.parse(ics, calendar: cal)
        // Duplicate Republic Day collapses; folded summary unfolds (the
        // leading space is the continuation marker, not content) + unescapes.
        T.expectEqual(days.map(\.name), ["Republic Day", "Folded, continuedtitle here", "Diwali/Deepavali"])
        T.expectEqual(days.count, 3)
        let fmt = DateFormatter()
        fmt.calendar = cal
        fmt.timeZone = cal.timeZone
        fmt.dateFormat = "yyyy-MM-dd"
        T.expectEqual(fmt.string(from: days[0].day), "2026-01-26")
        T.expectEqual(fmt.string(from: days[2].day), "2026-03-19")
        // Junk never parses.
        T.expect(HolidayICS.parse("BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n", calendar: cal).isEmpty)
        T.expect(HolidayICS.parse("BEGIN:VEVENT\r\nSUMMARY:No date\r\nEND:VEVENT\r\n", calendar: cal).isEmpty)
    }

    T.run("holiday meetings window, title, and stable ids") {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let d26 = cal.date(from: DateComponents(year: 2026, month: 1, day: 26))!
        let d27 = cal.date(from: DateComponents(year: 2026, month: 1, day: 27))!
        let days = [HolidayDay(day: d26, name: "Republic Day"), HolidayDay(day: d27, name: "Other")]
        let meetings = HolidayICS.meetings(days, countryCode: "IN", countryName: "India", from: d26, to: d27)
        T.expectEqual(meetings.count, 1, "window clips to [from, to)")
        let m = meetings[0]
        T.expectEqual(m.title, "Republic Day")
        T.expect(m.isAllDay)
        T.expectEqual(m.calendarID, HolidayICS.calendarID)
        T.expectEqual(m.calendarTitle, "Holidays · India")
        T.expectNil(m.joinURL)
        // Stable ids: a refetch with identical data publishes nothing new.
        let again = HolidayICS.meetings(days, countryCode: "IN", countryName: "India", from: d26, to: d27)
        T.expectEqual(again.map(\.eventID), meetings.map(\.eventID))
        // System-holiday dupes drop (EK side wins), distinct days survive.
        let ek = CachedMeeting(eventID: "ek", title: "Republic Day", start: d26,
                               end: d26.addingTimeInterval(86400), joinURL: nil,
                               calendarTitle: "Indian Holidays", calendarID: "ek-id", isAllDay: true)
        T.expect(HolidayICS.dropDuplicates(meetings, against: [ek]).isEmpty)
        let other = HolidayICS.meetings(days, countryCode: "IN", countryName: "India",
                                        from: d27, to: d27.addingTimeInterval(86400))
        T.expectEqual(HolidayICS.dropDuplicates(other, against: [ek]).count, 1)
    }

    T.run("week strip dots mark events vs holidays per day") {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let mon = cal.date(from: DateComponents(year: 2026, month: 9, day: 14))!
        let tue = cal.date(from: DateComponents(year: 2026, month: 9, day: 15))!
        let wed = cal.date(from: DateComponents(year: 2026, month: 9, day: 16))!
        let timed = CachedMeeting(eventID: "s", title: "Standup",
                                  start: mon.addingTimeInterval(36000), end: mon.addingTimeInterval(37800),
                                  joinURL: nil, calendarTitle: "W", calendarID: "w", isAllDay: false)
        let hol = CachedMeeting(eventID: "h", title: "Diwali", start: tue,
                                end: tue.addingTimeInterval(86400), joinURL: nil,
                                calendarTitle: "Holidays · India",
                                calendarID: HolidayICS.calendarID, isAllDay: true)
        let dots = HolidayICS.stripDots(days: [mon, tue, wed], meetings: [timed], allDay: [hol], calendar: cal)
        T.expectEqual(dots[mon], HolidayStripDots(hasEvents: true, hasHoliday: false))
        T.expectEqual(dots[tue], HolidayStripDots(hasEvents: false, hasHoliday: true))
        T.expectEqual(dots[wed], HolidayStripDots())
    }

    T.run("holiday picker kind reads correctly") {
        let choice = CalendarChoice(id: HolidayICS.calendarID, title: "Holidays · India", kind: .holiday)
        T.expect(choice.isHolidayOrBirthday)
        T.expectEqual(choice.kindLabel, "Holidays")
    }

    T.run("calendar access requests only on explicit intent") {
        // Background ticks (5-min, midnight, wake, store-change) and passive
        // appears must never fire the OS Calendars prompt: only an explicit
        // Refresh tap, picker toggle-ON, or deliberate pane open may ask.
        T.expect(Utilities.shouldRequestCalendarAccess(status: .notDetermined, explicitIntent: true))
        T.expectFalse(Utilities.shouldRequestCalendarAccess(status: .notDetermined, explicitIntent: false))
        T.expectFalse(Utilities.shouldRequestCalendarAccess(status: .authorized, explicitIntent: true))
        T.expectFalse(Utilities.shouldRequestCalendarAccess(status: .denied, explicitIntent: true))
        // .fullAccess (14+) behaves as .authorized by construction
        // (anything but .notDetermined never requests).
    }

    T.run("zone badge only when the invite's clock actually differs") {
        let zone = TimeZone(secondsFromGMT: 3600)!
        let other = TimeZone(secondsFromGMT: 9 * 3600)!
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        let event = CachedMeeting(eventID: "z", title: "Sync", start: start,
                                  end: start.addingTimeInterval(1800), joinURL: nil,
                                  calendarTitle: "Work", isAllDay: false,
                                  timeZoneIdentifier: other.identifier)
        // Different offset → badge with the event's own label.
        T.expect(CalendarMeetings.zoneBadge(for: event, local: zone, now: start) != nil,
                 "a differing zone earns a badge")
        // Same offset under a different name → same wall clock, no badge.
        let sameOffset = TimeZone(secondsFromGMT: 9 * 3600)!
        T.expectNil(CalendarMeetings.zoneBadge(for: event, local: sameOffset, now: start))
        // No stored zone (pre-migration archive) → nothing to explain.
        let localOnly = CachedMeeting(eventID: "z2", title: "Local", start: start,
                                      end: start.addingTimeInterval(1800), joinURL: nil,
                                      calendarTitle: "Work", isAllDay: false)
        T.expectNil(CalendarMeetings.zoneBadge(for: localOnly, local: zone, now: start))
        // All-day entries carry no meaningful zone.
        let allDay = CachedMeeting(eventID: "z3", title: "OOO", start: start,
                                   end: start.addingTimeInterval(86400), joinURL: nil,
                                   calendarTitle: "Work", isAllDay: true,
                                   timeZoneIdentifier: other.identifier)
        T.expectNil(CalendarMeetings.zoneBadge(for: allDay, local: zone, now: start))
    }

    T.run("zone label falls back to a GMT offset without an abbreviation") {
        let odd = TimeZone(secondsFromGMT: 5 * 3600 + 1800)!
        T.expectEqual(CalendarMeetings.shortZoneLabel(odd, at: Date()), "GMT+5:30")
        let whole = TimeZone(secondsFromGMT: -7 * 3600)!
        T.expectEqual(CalendarMeetings.shortZoneLabel(whole, at: Date()), "GMT-7")
    }

    T.run("agenda freshness reads as a sentence") {
        let now = Date()
        T.expectNil(CalendarMeetings.freshnessText(since: nil, now: now))
        T.expectEqual(CalendarMeetings.freshnessText(since: now.addingTimeInterval(-5), now: now),
                      "Updated just now")
        T.expectEqual(CalendarMeetings.freshnessText(since: now.addingTimeInterval(-120), now: now),
                      "Updated 2 min ago")
        T.expectEqual(CalendarMeetings.freshnessText(since: now.addingTimeInterval(-3 * 3600), now: now),
                      "Updated 3 h ago")
        T.expectEqual(CalendarMeetings.freshnessText(since: now.addingTimeInterval(-30 * 3600), now: now),
                      "Updated yesterday")
        T.expectEqual(CalendarMeetings.freshnessText(since: now.addingTimeInterval(-5 * 86400), now: now),
                      "Updated 5 days ago")
    }

    T.run("older archives decode without a stored zone") {
        // The field was added after shipping archives existed; decodeIfPresent
        // must keep them loading (never a nil-crash on launch). The other
        // always-present keys stay in the fixture, so the test pins the new
        // field's optionality and nothing else.
        let json = """
        {"eventID":"e1","title":"Old","start":0,"end":900,"calendarTitle":"Work","isAllDay":false}
        """.data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decoded = try? decoder.decode(CachedMeeting.self, from: json)
        T.expect(decoded != nil, "archives written before this field still decode")
        T.expectNil(decoded?.timeZoneIdentifier)
    }
}
#endif
