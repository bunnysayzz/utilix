import Foundation
#if DEBUG
@testable import UtilixCore

func runSnapLayoutTests() {
    T.run("new rect actions tile inside frame") {
        let vf = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let win = CGRect(x: 100, y: 100, width: 400, height: 300)
        T.expectEqual(WindowSnapMath.rect(for: .almostMaximize, in: vf, window: win),
                      CGRect(x: 12, y: 12, width: 976, height: 776))
        let big = WindowSnapMath.rect(for: .larger, in: vf, window: win)!
        T.expect(big.width > win.width && vf.contains(big))
        let small = WindowSnapMath.rect(for: .smaller, in: vf, window: win)!
        T.expect(small.width < win.width && small.width >= 200)
        // Clamped at edges: oversize window never escapes the frame.
        let edge = CGRect(x: 900, y: 700, width: 400, height: 300)
        T.expect(vf.contains(WindowSnapMath.rect(for: .larger, in: vf, window: edge)!))
    }

    T.run("maximize repeat toggles margin") {
        T.expect(WindowSnapManager.cycled(.maximize, after: .maximize) == .almostMaximize)
        T.expect(WindowSnapManager.cycled(.almostMaximize, after: .almostMaximize) == .maximize)
        T.expect(WindowSnapManager.cycled(.maximize, after: .leftHalf) == .maximize)
        T.expect(WindowSnapManager.cycled(.leftHalf, after: .leftHalf) == .leftHalf)
    }

    T.run("drag zones hit edges/corners, not center") {
        let vf = CGRect(x: 0, y: 0, width: 1000, height: 800)
        T.expect(SnapLayoutEngine.zone(at: CGPoint(x: 2, y: 400), in: vf) == .leftHalf)
        T.expect(SnapLayoutEngine.zone(at: CGPoint(x: 998, y: 400), in: vf) == .rightHalf)
        T.expect(SnapLayoutEngine.zone(at: CGPoint(x: 500, y: 798), in: vf) == .topMaximize)
        T.expect(SnapLayoutEngine.zone(at: CGPoint(x: 500, y: 2), in: vf) == .bottomThirds)
        T.expect(SnapLayoutEngine.zone(at: CGPoint(x: 2, y: 2), in: vf) == .bottomLeft)
        T.expect(SnapLayoutEngine.zone(at: CGPoint(x: 500, y: 400), in: vf) == nil)
        T.expect(SnapLayoutEngine.zone(at: CGPoint(x: 5000, y: 400), in: vf) == nil)
        T.expectEqual(SnapLayoutEngine.action(for: .topMaximize), .maximize)
    }

    T.run("custom rect normalizes + rejects") {
        let vf = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let r = SnapLayoutEngine.CustomRect(x: 0, y: 0, width: 0.5, height: 0.5).rect(in: vf)!
        T.expectEqual(r, CGRect(x: 0, y: 0, width: 500, height: 400))
        T.expect(SnapLayoutEngine.CustomRect(x: 0, y: 0, width: 0, height: 0.5).rect(in: vf) == nil)
    }

    T.run("automation URL round-trips, rejects junk") {
        let url = SnapLayoutEngine.automationURL(for: .leftHalf)!
        T.expectEqual(SnapLayoutEngine.parseAutomationURL(url), .leftHalf)
        T.expect(SnapLayoutEngine.parseAutomationURL(URL(string: "https://example.com")!) == nil)
        T.expect(SnapLayoutEngine.parseAutomationURL(URL(string: "utilix://snap?action=nope")!) == nil)
    }
}

func runColorIntelTests() {
    T.run("parses hex/rgb/named, rejects junk") {
        T.expectEqual(ColorIntel.parse("#ff0000"), RGBColor(r: 1, g: 0, b: 0))
        T.expectEqual(ColorIntel.parse("#f00"), RGBColor(r: 1, g: 0, b: 0))
        T.expect(ColorIntel.parse("rgb(0, 0, 255)") == RGBColor(r: 0, g: 0, b: 1))
        T.expect(ColorIntel.parse("notacolor") == nil)
        T.expect(ColorIntel.parse("#gggggg") == nil)
    }

    T.run("black/white contrast is 21, self is 1") {
        let black = RGBColor(r: 0, g: 0, b: 0), white = RGBColor(r: 1, g: 1, b: 1)
        T.expect(abs(ColorIntel.contrastRatio(black, white) - 21) < 0.01)
        T.expectEqual(ColorIntel.contrastRatio(black, black), 1)
        let v = ColorIntel.contrast(black, white)
        T.expect(v.aaNormal && v.aaLarge && v.aaaNormal)
    }

    T.run("best text color picks readable side") {
        T.expectEqual(ColorIntel.bestTextColor(on: RGBColor(r: 0, g: 0, b: 0)),
                      RGBColor(r: 1, g: 1, b: 1))
        T.expectEqual(ColorIntel.bestTextColor(on: RGBColor(r: 1, g: 1, b: 1)),
                      RGBColor(r: 0, g: 0, b: 0))
    }

    T.run("blindness sim preserves gray, shifts red") {
        let gray = RGBColor(r: 0.5, g: 0.5, b: 0.5)
        let sim = ColorIntel.simulate(gray, .protanopia)
        T.expect(abs(sim.r - 0.5) < 0.02 && abs(sim.g - 0.5) < 0.02)
        let red = RGBColor(r: 1, g: 0, b: 0)
        T.expect(ColorIntel.simulate(red, .protanopia) != red)
    }

    T.run("palette dedupes + exports css") {
        var p = ColorPalette(name: "Brand")
        T.expect(p.add("#ff0000"))
        T.expectFalse(p.add("#FF0000"))
        T.expectFalse(p.add("junk"))
        T.expect(p.cssVariables().contains("--utilix-0: #FF0000"))
    }
}

func runGifEditTests() {
    T.run("trim slices sample times under ceiling") {
        let times = GifEditEngine.trimSampleTimes(duration: 10, fps: 10, in: 2, out: 5)!
        T.expectEqual(times.count, 30)
        T.expect(times.first! >= 2 && times.last! < 5)
    }

    T.run("trim nonsense returns nil") {
        T.expect(GifEditEngine.trimSampleTimes(duration: 10, fps: 10, in: 5, out: 5) == nil)
        T.expect(GifEditEngine.trimSampleTimes(duration: 10, fps: 10, in: -1, out: 5) == nil)
        T.expect(GifEditEngine.trimSampleTimes(duration: 10, fps: 10, in: 2, out: 99) == nil)
    }

    T.run("frame count respects 150 ceiling") {
        T.expectEqual(GifEditEngine.frameCount(duration: 15, fps: 10), 150)
        T.expectEqual(GifEditEngine.frameCount(duration: 5, fps: 10), 50)
    }

    T.run("estimate grows with pixels") {
        let small = GifEditEngine.estimatedBytes(frames: 50, width: 480, height: 270)
        let big = GifEditEngine.estimatedBytes(frames: 100, width: 640, height: 360)
        T.expect(big > small && small > 0)
    }
}

func runMeetingAgendaTests() {
    let now = Date()
    func meeting(_ id: String, _ title: String, start: Date, end: Date, link: Bool) -> CachedMeeting {
        CachedMeeting(eventID: id, title: title, start: start, end: end,
                      joinURL: link ? URL(string: "https://meet.google.com/abc-defg-hij") : nil,
                      calendarTitle: "Work", isAllDay: false)
    }
    let live = meeting("1", "Live", start: now.addingTimeInterval(-300), end: now.addingTimeInterval(1500), link: true)
    let next = meeting("2", "Next", start: now.addingTimeInterval(600), end: now.addingTimeInterval(2400), link: true)
    let nolink = meeting("3", "NoLink", start: now.addingTimeInterval(60), end: now.addingTimeInterval(900), link: false)

    T.run("live first, then by start") {
        let ordered = MeetingAgenda.ordered([next, nolink, live], now: now)
        T.expectEqual(ordered.map(\.eventID), ["1", "3", "2"])
    }

    T.run("join target prefers live link") {
        T.expectEqual(MeetingAgenda.joinTarget([next, nolink, live], now: now)?.eventID, "1")
        T.expectEqual(MeetingAgenda.joinTarget([next, nolink], now: now)?.eventID, "2")
        T.expect(MeetingAgenda.joinTarget([nolink], now: now) == nil)
    }

    T.run("auto-copy once per meeting") {
        T.expect(MeetingAgenda.autoCopyURL(for: live, now: now, alreadyNotified: []) != nil)
        T.expect(MeetingAgenda.autoCopyURL(for: live, now: now, alreadyNotified: ["1"]) == nil)
        T.expect(MeetingAgenda.autoCopyURL(for: next, now: now, alreadyNotified: []) == nil)
    }

    T.run("agenda text marks live") {
        let text = MeetingAgenda.agendaText([live, next], now: now)
        T.expect(text.contains("Live") && text.contains("live"))
    }

    // Audit batch 6: the nudge window was hardcoded to five minutes and the
    // notification carried no category, so the one control the user might want
    // did not exist and the one action it offered did nothing.
    T.run("meeting nudge respects the lead time") {
        T.expect(MeetingAgenda.shouldRemind(minutesUntilStart: 3, leadMinutes: 5, alreadyNotified: false))
        T.expect(!MeetingAgenda.shouldRemind(minutesUntilStart: 7, leadMinutes: 5, alreadyNotified: false))
        T.expect(MeetingAgenda.shouldRemind(minutesUntilStart: 7, leadMinutes: 10, alreadyNotified: false))
        T.expect(MeetingAgenda.shouldRemind(minutesUntilStart: -1, leadMinutes: 5, alreadyNotified: false),
                 "a meeting already due must still be announced")
    }

    T.run("meeting nudge fires once, and not at all when switched off") {
        T.expect(!MeetingAgenda.shouldRemind(minutesUntilStart: 1, leadMinutes: 5, alreadyNotified: true),
                 "the per-launch ledger must survive the wider window")
        T.expect(!MeetingAgenda.shouldRemind(minutesUntilStart: 1, leadMinutes: 0, alreadyNotified: false),
                 "0 is the off switch, not an immediate nudge")
        T.expect(!MeetingAgenda.shouldRemind(minutesUntilStart: 0, leadMinutes: -5, alreadyNotified: false),
                 "a negative setting cannot arm the nudge")
    }

    T.run("meeting nudge wording has no zero-minute case") {
        T.expectEqual(MeetingAgenda.reminderBody(minutesUntilStart: 0), "Starting now.")
        T.expectEqual(MeetingAgenda.reminderBody(minutesUntilStart: -3), "Starting now.")
        T.expectEqual(MeetingAgenda.reminderBody(minutesUntilStart: 1), "Starting in 1 min.")
        T.expectEqual(MeetingAgenda.reminderBody(minutesUntilStart: 10), "Starting in 10 min.")
    }
}
#endif
