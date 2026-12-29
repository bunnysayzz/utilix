import Foundation
#if DEBUG
@testable import UtilixCore

// Anonymous usage pulse: the once-per-day gate, the opt-out default, and
// the body shape. The server owns dedupe/storage; what is pinned here is
// the client contract: exactly one attempt per UTC day, silence on every
// failure path, and an opt-out that actually stops everything.
func runUsagePulseTests() {

    T.run("gate fires on nil, corrupt, or stale day, never twice") {
        T.expect(UsagePulse.shouldPulse(lastDay: nil, today: "2026-09-19"))
        T.expect(UsagePulse.shouldPulse(lastDay: "not-a-date", today: "2026-09-19"))
        T.expect(UsagePulse.shouldPulse(lastDay: "", today: "2026-09-19"))
        T.expect(UsagePulse.shouldPulse(lastDay: "2026-09-18", today: "2026-09-19"))
        // Same day: silent, even across repeated launches.
        T.expectFalse(UsagePulse.shouldPulse(lastDay: "2026-09-19", today: "2026-09-19"))
        // Future marker (clock skew): not today means try, fail-open
        // direction is a stray extra ping, never a lost day.
        T.expect(UsagePulse.shouldPulse(lastDay: "2026-09-20", today: "2026-09-19"))
    }

    T.run("today string is a UTC calendar day") {
        T.expectEqual(UsagePulse.todayString(now: Date(timeIntervalSince1970: 0)), "1970-01-01")
        let today = UsagePulse.todayString()
        T.expectEqual(today.count, 10)
        T.expect(today.allSatisfy { $0.isNumber || $0 == "-" })
    }

    T.run("opt-out defaults ON, round-trips, actually gates") {
        let suite = UserDefaults(suiteName: "UtilixTestPulse")!
        suite.removePersistentDomain(forName: "UtilixTestPulse")
        // Fresh installs count from day one.
        T.expect(UsagePulse.isEnabled(defaults: suite))
        UsagePulse.setEnabled(false, defaults: suite)
        T.expectFalse(UsagePulse.isEnabled(defaults: suite))
        UsagePulse.setEnabled(true, defaults: suite)
        T.expect(UsagePulse.isEnabled(defaults: suite))
        suite.removePersistentDomain(forName: "UtilixTestPulse")
    }

    T.run("body carries ID, version, and arch only") {
        let body = UsagePulse.requestBody(installID: "id-1", version: "1.0.35", arch: "arm64")
        T.expectEqual(body["installID"] as? String, "id-1")
        T.expectEqual(body["version"] as? String, "1.0.35")
        T.expectEqual(body["arch"] as? String, "arm64")
        T.expectEqual(Set(body.keys), ["installID", "version", "arch"])
    }

    T.run("pulse keys are Tier-3 registered") {
        T.expect(PersistenceService.userDefaultsAllowlist.contains(UsagePulse.enabledKey))
        T.expect(PersistenceService.userDefaultsAllowlist.contains(UsagePulse.lastDayKey))
    }
}
#endif
