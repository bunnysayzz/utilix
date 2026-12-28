import Foundation
#if DEBUG
@testable import UtilixCore

// World Clock: zone resolution, DST-safe conversion, palette query shapes,
// and the zone-list store. The converter hook must stay quiet on every
// non-time query (currencies, units, prose, bare numbers).
func runWorldClockTests() {

    T.run("zone resolution covers aliases, identifiers, and misses") {
        T.expectEqual(WorldClockEngine.resolveZone("cet")?.identifier, "CET")
        T.expectEqual(WorldClockEngine.resolveZone("IST")?.identifier, "Asia/Kolkata")
        T.expectEqual(WorldClockEngine.resolveZone("tokyo")?.identifier, "Asia/Tokyo")
        T.expectEqual(WorldClockEngine.resolveZone("Asia/Tokyo")?.identifier, "Asia/Tokyo")
        T.expectEqual(WorldClockEngine.resolveZone("nyc")?.identifier, "America/New_York")
        T.expectNil(WorldClockEngine.resolveZone("eur"), "fiat is not a zone")
        T.expectNil(WorldClockEngine.resolveZone("usd"), "fiat is not a zone")
        T.expectNil(WorldClockEngine.resolveZone("atlantis"))
        T.expectNil(WorldClockEngine.resolveZone(""))
    }

    T.run("time tokens require am/pm or a colon") {
        T.expectEqual(WorldClockEngine.parseTimeToken("3pm")?.hour, 15)
        T.expectEqual(WorldClockEngine.parseTimeToken("3pm")?.minute, 0)
        T.expectEqual(WorldClockEngine.parseTimeToken("12am")?.hour, 0)
        T.expectEqual(WorldClockEngine.parseTimeToken("12pm")?.hour, 12)
        T.expectEqual(WorldClockEngine.parseTimeToken("15:30")?.hour, 15)
        T.expectEqual(WorldClockEngine.parseTimeToken("15:30")?.minute, 30)
        T.expectNil(WorldClockEngine.parseTimeToken("2"), "bare hours never hijack numbers")
        T.expectNil(WorldClockEngine.parseTimeToken("25:00"))
        T.expectNil(WorldClockEngine.parseTimeToken("3:70"))
        T.expectNil(WorldClockEngine.parseTimeToken("13pm"))
    }

    T.run("conversion is DST-safe and exact") {
        // 2026-01-15 (northern winter): CET = UTC+1, EST = UTC-5, JST = UTC+9.
        let winter = Date(timeIntervalSince1970: 1768478400) // 2026-01-15T12:00Z
        let cet = TimeZone(identifier: "CET")!
        let instant = WorldClockEngine.instant(hour: 15, minute: 0, in: cet, reference: winter)
        T.expectEqual(instant?.timeIntervalSince1970, 1768478400 + 2 * 3600)
        let r = WorldClockEngine.convertQuery("3pm cet in jst", localZone: TimeZone(identifier: "UTC")!,
                                              now: winter)
        let result = try! T.unwrap(r)
        T.expectEqual(result.answer, "11:00 PM")
        T.expectEqual(result.answerSuffix, "JST")
        T.expectEqual(result.copyText, "11:00 PM JST")
        // DST flip: New York is -5 in January, -4 in July.
        let ny = TimeZone(identifier: "America/New_York")!
        T.expectEqual(WorldClockEngine.offsetLabel(for: ny, at: winter), "UTC-5:00")
        T.expectEqual(WorldClockEngine.offsetLabel(
            for: ny, at: Date(timeIntervalSince1970: 1784116800)), "UTC-4:00") // 2026-07-15T12:00Z
    }

    T.run("query shapes resolve, local form works, bare zone shows now") {
        let utc = TimeZone(identifier: "UTC")!
        let winter = Date(timeIntervalSince1970: 1768478400)
        // Local 3pm UTC in Tokyo = midnight.
        let local = WorldClockEngine.convertQuery("3pm in tokyo", localZone: utc, now: winter)
        T.expectEqual(try! T.unwrap(local).answer, "12:00 AM")
        // Multi-word zones.
        let multi = WorldClockEngine.convertQuery("9am new york in london", localZone: utc, now: winter)
        T.expectEqual(try! T.unwrap(multi).answer, "2:00 PM") // EST -5 -> GMT +0
        // Bare zone never fails (current time there).
        T.expect(WorldClockEngine.convertQuery("jst", localZone: utc, now: winter) != nil)
    }

    T.run("converter hook stays quiet on non-time queries") {
        T.expectNil(ConverterEngine.convert("100 usd in miles"))
        // Unit queries still convert — via the unit parser, never the
        // timezone hook (globe icon would mean a hijack).
        for q in ["512 mb in gb", "90 min in h"] {
            let r = try! T.unwrap(ConverterEngine.convert(q), q)
            T.expect(r.icon != "globe", "\(q) hijacked by timezone hook")
        }
        T.expectNil(ConverterEngine.convert("hello world"))
        T.expectNil(ConverterEngine.convert("2 cet in jst"), "bare hour is not a time")
        T.expectNil(ConverterEngine.convert(""))
    }

    T.run("zone list round-trips, filters garbage, defaults sanely") {
        let suite = UserDefaults(suiteName: "UtilixTestWorldClock")!
        suite.removePersistentDomain(forName: "UtilixTestWorldClock")
        T.expectEqual(WorldClockEngine.loadZones(defaults: suite), WorldClockEngine.defaultZones)
        WorldClockEngine.saveZones(["Asia/Tokyo", "Bogus/Zone", "UTC"], defaults: suite)
        T.expectEqual(WorldClockEngine.loadZones(defaults: suite), ["Asia/Tokyo", "UTC"])
        T.expect(PersistenceService.userDefaultsAllowlist.contains(WorldClockEngine.zonesKey))
        T.expect(PersistenceService.resettableEphemeralKeys.contains(WorldClockEngine.zonesKey))
        suite.removePersistentDomain(forName: "UtilixTestWorldClock")
    }
}
#endif
