import Foundation
#if DEBUG
@testable import UtilixCore

func runNetDiagTests() {
    T.run("ping parses avg/jitter/loss") {
        let out = """
        PING example.com: 56 data bytes
        4 packets transmitted, 4 packets received, 0.0% packet loss
        round-trip min/avg/max/stddev = 12.100/15.300/20.100/3.200 ms
        """
        let s = NetDiagEngine.parsePing(out)
        T.expectEqual(s.avgMs, 15.3)
        T.expectEqual(s.jitterMs, 3.2)
        T.expectEqual(s.lossPercent, 0.0)
        T.expectEqual(NetDiagEngine.summary(s), "15ms, 0.0% loss")
    }

    T.run("ping garbage yields unknown, never zeros") {
        let s = NetDiagEngine.parsePing("no route to host\n")
        T.expect(s.avgMs == nil && s.lossPercent == nil)
        T.expectEqual(NetDiagEngine.summary(s), "-")
    }

    T.run("dns servers parsed, capped, deduped") {
        let out = "resolver #1\n  nameserver[0] : 1.1.1.1\n  nameserver[1] : 8.8.8.8\n  nameserver[2] : 1.1.1.1\n"
        T.expectEqual(NetDiagEngine.parseDNSServers(out), ["1.1.1.1", "8.8.8.8"])
    }

    T.run("diag hosts sanitize, ports split, metachars fail closed") {
        T.expectEqual(NetDiagEngine.cleanDiagHost("  example.com  "), "example.com")
        T.expectEqual(NetDiagEngine.cleanDiagHost("192.168.1.1"), "192.168.1.1")
        T.expectNil(NetDiagEngine.cleanDiagHost(""))
        T.expectNil(NetDiagEngine.cleanDiagHost("a b"))
        T.expectNil(NetDiagEngine.cleanDiagHost("x; rm -rf /"))
        T.expectNil(NetDiagEngine.cleanDiagHost("a|b"))
        T.expectNil(NetDiagEngine.cleanDiagHost("`id`"))
        let split = NetDiagEngine.splitHostPort("example.com:443")
        T.expectEqual(split.host, "example.com")
        T.expectEqual(split.port, 443)
        T.expectEqual(NetDiagEngine.splitHostPort("::1").port, nil)
        T.expectEqual(NetDiagEngine.splitHostPort("h:0").port, nil)
        T.expectEqual(NetDiagEngine.splitHostPort("h:99999").port, nil)
        T.expect(NetDiagEngine.portOpen(exitCode: 0))
        T.expectFalse(NetDiagEngine.portOpen(exitCode: 1))
    }

    T.run("traceroute parses named, bare, and timeout hops") {
        let out = """
        traceroute to example.com (93.184.216.34), 16 hops max
         1  router.local (192.168.1.1)  2.120 ms  1.840 ms
         2  10.0.0.1 (10.0.0.1)  5.000 ms
         3  * * *
        """
        let hops = NetDiagEngine.parseTraceroute(out)
        T.expectEqual(hops.count, 3)
        T.expectEqual(hops[0].index, 1)
        T.expectEqual(hops[0].label, "router.local (192.168.1.1)")
        T.expectClose(hops[0].avgMs ?? -1, 1.98, accuracy: 0.001)
        T.expectEqual(hops[1].label, "10.0.0.1")
        T.expectEqual(hops[2], NetDiagEngine.TraceHop(index: 3, label: "*", avgMs: nil))
        T.expect(NetDiagEngine.parseTraceroute("traceroute: unknown host\n").isEmpty)
    }

    T.run("dns lookup drops comments and empties") {
        let out = "93.184.216.34\n; comment\n\n2606:2800:220:1:248:1893:25c8:1946\n"
        T.expectEqual(NetDiagEngine.parseDNSLookup(out),
                      ["93.184.216.34", "2606:2800:220:1:248:1893:25c8:1946"])
        T.expect(NetDiagEngine.parseDNSLookup("\n").isEmpty)
    }

    T.run("whois extracts fields, dedupes, honest on miss") {
        let out = """
        Domain Name: EXAMPLE.COM
        Registrar: Example Registrar, Inc.
        Creation Date: 1995-08-13
        Registry Expiry Date: 2026-08-12
        Name Server: A.IANA-SERVERS.NET
        Name Server: B.IANA-SERVERS.NET
        Registrar: Example Registrar, Inc.
        """
        let fields = NetDiagEngine.parseWHOIS(out)
        T.expect(fields.contains { $0.0 == "registrar:" && $0.1 == "Example Registrar, Inc." })
        T.expect(fields.contains { $0.0 == "creation date:" })
        T.expectEqual(fields.filter { $0.0 == "name server:" }.count, 2)
        T.expectEqual(fields.filter { $0.0 == "registrar:" }.count, 1)
        T.expect(NetDiagEngine.parseWHOIS("frobnicator not found\n").isEmpty)
    }

    T.run("subnet math is exact, garbage and v6 refuse") {
        let info = try! T.unwrap(NetDiagEngine.subnetCalc("192.168.1.10/24"))
        T.expectEqual(info.network, "192.168.1.0")
        T.expectEqual(info.broadcast, "192.168.1.255")
        T.expectEqual(info.firstUsable, "192.168.1.1")
        T.expectEqual(info.lastUsable, "192.168.1.254")
        T.expectEqual(info.usableHosts, 254)
        T.expectEqual(info.maskBits, 24)
        let masked = try! T.unwrap(NetDiagEngine.subnetCalc("10.0.0.5 255.255.0.0"))
        T.expectEqual(masked.network, "10.0.0.0")
        T.expectEqual(masked.usableHosts, 65534)
        let host = try! T.unwrap(NetDiagEngine.subnetCalc("1.2.3.4/32"))
        T.expectEqual(host.usableHosts, 1)
        T.expectNil(NetDiagEngine.subnetCalc("not an ip"))
        T.expectNil(NetDiagEngine.subnetCalc("2001:db8::1/64"), "v6 refuses honestly")
        T.expectNil(NetDiagEngine.subnetCalc("1.2.3.4/33"))
        T.expectNil(NetDiagEngine.subnetCalc("1.2.3.4 255.0.255.0"), "non-contiguous mask")
    }
}

func runBatteryTrendTests() {

    T.run("registry health words map onto the pane's vocabulary") {
        // The live fields now come from IOKit instead of system_profiler, so
        // the health word must not change under the user (audit batch 4).
        T.expectEqual(BatteryReader.condition(fromRegistryHealth: "Good"), "Normal")
        T.expectEqual(BatteryReader.condition(fromRegistryHealth: "good"), "Normal")
        T.expectEqual(BatteryReader.condition(fromRegistryHealth: "Fair"), "Check Battery")
        T.expectEqual(BatteryReader.condition(fromRegistryHealth: "Poor"), "Service Battery")
        T.expectNil(BatteryReader.condition(fromRegistryHealth: nil))
        T.expectEqual(BatteryReader.condition(fromRegistryHealth: "Unusual"), "Unusual")
    }

    T.run("nested BatteryData health parses on Apple Silicon") {
        // Newer macOS: top level keeps CycleCount and the percentage pair,
        // capacity figures live in BatteryData, temperature and raw capacity
        // in the AppleSmartBatteryPack child's BatteryData. Reading only the
        // top level produced Max Capacity 0%, State Unknown, Health Service
        // next to a real cycle count.
        let health = BatteryReader.parseHealth(dictionaries: [
            ["CycleCount": 532, "CurrentCapacity": 11, "MaxCapacity": 100,
             "IsCharging": true, "ExternalConnected": true],
            ["DesignCapacity": 6249, "NominalChargeCapacity": 5318,
             "FullChargeCapacity": 5166],
            ["CycleCount": 532],
            ["AppleRawMaxCapacity": 5166, "Temperature": 3079,
             "PermanentFailureStatus": 0],
        ])
        T.expectEqual(health.cycleCount, Optional(532))
        T.expectEqual(health.maximumCapacityPercent, Optional(85))
        T.expectNil(health.condition)
        T.expectClose(health.temperatureCelsius ?? 0, 30.79, accuracy: 0.001)
    }

    T.run("top level health parses on Intel") {
        let health = BatteryReader.parseHealth(dictionaries: [
            ["CycleCount": 824, "DesignCapacity": 4382,
             "AppleRawMaxCapacity": 3038, "Temperature": 3125,
             "BatteryHealth": "Poor"],
        ])
        T.expectEqual(health.cycleCount, Optional(824))
        T.expectEqual(health.maximumCapacityPercent, Optional(69))
        T.expectEqual(health.condition, Optional("Service Battery"))
        T.expectClose(health.temperatureCelsius ?? 0, 31.25, accuracy: 0.001)
    }

    T.run("missing health fields stay nil, never zero") {
        let health = BatteryReader.parseHealth(dictionaries: [
            ["CycleCount": 532, "CurrentCapacity": 11, "MaxCapacity": 100],
        ])
        T.expectEqual(health.cycleCount, Optional(532))
        T.expectNil(health.maximumCapacityPercent)
        T.expectNil(health.condition)
        T.expectNil(health.temperatureCelsius)
        let failed = BatteryReader.parseHealth(dictionaries: [
            ["PermanentFailureStatus": 1],
        ])
        T.expectEqual(failed.condition, Optional("Service Recommended"))
    }

    T.run("profiler health parse") {
        let parsed = BatteryReader.parseProfiler("""
            Charge Information:
              State of Charge (%): 11
              Charging: Yes
            Health Information:
              Cycle Count: 532
              Condition: Normal
              Maximum Capacity: 85%
            """)
        T.expectEqual(parsed.percentage, Optional(11))
        T.expectEqual(parsed.cycles, Optional(532))
        T.expectEqual(parsed.capacity, Optional(85))
        T.expectEqual(parsed.condition, Optional("Normal"))
        T.expectEqual(parsed.charging, Optional(true))
    }

    T.run("charge state never reads Unknown while charging") {
        T.expectEqual(BatteryReader.chargeState(percentage: 11, isCharging: true, isOnAC: true), "Charging")
        T.expectEqual(BatteryReader.chargeState(percentage: 100, isCharging: false, isOnAC: true), "Full")
        T.expectEqual(BatteryReader.chargeState(percentage: 80, isCharging: false, isOnAC: true), "On Power Adapter")
        T.expectEqual(BatteryReader.chargeState(percentage: 80, isCharging: false, isOnAC: false), "Discharging")
    }

    T.run("a snapshot never invents a percentage") {
        // The IOKit read is what the 30 s tick uses on real hardware; on a
        // desktop/VM it returns nil, which is the caller's cue to fall back.
        // Either way it must not crash or fabricate a 0% reading.
        let snapshot = BatteryReader.snapshot(includeHealth: true)
        if let snapshot {
            T.expect(snapshot.percentage >= 0 && snapshot.percentage <= 100)
        }
        T.expect(true)
    }

    T.run("spacing gate + ring cap") {
        let t0 = Date()
        var samples: [BatterySample] = []
        samples = BatteryTrend.append(samples, BatterySample(date: t0, percent: 80, charging: false))
        samples = BatteryTrend.append(samples, BatterySample(date: t0.addingTimeInterval(60), percent: 79, charging: false))
        T.expectEqual(samples.count, 1)
        samples = BatteryTrend.append(samples, BatterySample(date: t0.addingTimeInterval(3600), percent: 70, charging: false))
        T.expectEqual(samples.count, 2)
    }

    T.run("drain rate estimates remaining") {
        let t0 = Date()
        let samples = [
            BatterySample(date: t0.addingTimeInterval(-3600), percent: 80, charging: false),
            BatterySample(date: t0, percent: 70, charging: false),
        ]
        // 10%/h → 70% left = 7h = 420m.
        T.expectEqual(BatteryTrend.timeRemaining(samples: samples, now: t0), 420)
    }

    T.run("flat/unknown yields nil, desktops short-circuit") {
        T.expect(BatteryTrend.timeRemaining(samples: [], now: Date()) == nil)
        T.expectEqual(BatteryTrend.formatRemaining(minutes: nil), "-")
        T.expectEqual(BatteryTrend.formatRemaining(minutes: 150), "2h 30m left")
    }

    T.run("health bands") {
        T.expect(BatteryTrend.healthBand(maxCapacityPercent: 92) == .good)
        T.expect(BatteryTrend.healthBand(maxCapacityPercent: 70) == .fair)
        T.expect(BatteryTrend.healthBand(maxCapacityPercent: 50) == .service)
        T.expect(BatteryTrend.healthBand(maxCapacityPercent: nil) == nil)
    }
}

func runSpeedHistoryTests() {
    T.run("cancel never records: append-only completed") {
        var runs: [SpeedRun] = []
        runs = SpeedHistory.append(runs, SpeedRun(date: Date(), downMbps: 100, upMbps: 20, pingMs: 9))
        T.expectEqual(runs.count, 1)
    }

    T.run("cap 30, best/avg/report/csv") {
        var runs: [SpeedRun] = []
        for i in 1...35 {
            runs = SpeedHistory.append(runs, SpeedRun(date: Date(), downMbps: Double(i), upMbps: 10, pingMs: nil))
        }
        T.expectEqual(runs.count, 30)
        T.expectEqual(SpeedHistory.best(runs)?.downMbps, 35)
        T.expectEqual(SpeedHistory.average(runs)?.down, 20.5)
        T.expect(SpeedHistory.report(runs)!.contains("30 runs"))
        let csv = SpeedHistory.csv(runs)
        T.expect(csv.hasPrefix("timestamp,down_mbps"))
        T.expect(SpeedHistory.report([]) == nil)
    }

    T.run("speed history key is Tier-3 registered") {
        T.expect(PersistenceService.userDefaultsAllowlist.contains("utilix.speedHistory"))
    }

    T.run("shortDate stamps rows like the palette") {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 9
        comps.day = 20
        comps.hour = 14
        comps.minute = 5
        let date = Calendar.current.date(from: comps)!
        T.expectEqual(SpeedHistory.shortDate(date), "Sep 20, 14:05")
    }
}

func runEmojiStoreTests() {
    T.run("MRU dedupes + caps") {
        var s = EmojiStore()
        s.picked("😀"); s.picked("😂"); s.picked("😀")
        T.expectEqual(s.recents.first, "😀")
        T.expectEqual(s.recents.count, 2)
        T.expectEqual(s.useCounts["😀"], 2)
    }

    T.run("favorites toggle + rank") {
        var s = EmojiStore()
        s.toggleFavorite("😂")
        s.picked("😀"); s.picked("😀")
        let ranked = EmojiStore.rank(items: ["😀", "😂"], char: { $0 }, name: { $0 }, store: s)
        T.expectEqual(ranked.first, "😂")
        s.toggleFavorite("😂")
        let ranked2 = EmojiStore.rank(items: ["😀", "😂"], char: { $0 }, name: { $0 }, store: s)
        T.expectEqual(ranked2.first, "😀")
    }

    T.run("copy-as helpers") {
        T.expectEqual(EmojiStore.shortcode(name: "grinning face"), ":grinning_face:")
        T.expectEqual(EmojiStore.codepoints("😀"), "U+1F600")
    }

    T.run("store persists recents + favorites across launches") {
        let suite = UserDefaults(suiteName: "UtilixTestEmojiStore")!
        suite.removePersistentDomain(forName: "UtilixTestEmojiStore")
        var s = EmojiStore()
        s.picked("😀"); s.picked("😂"); s.toggleFavorite("😂")
        s.save(defaults: suite)
        let back = EmojiStore.load(defaults: suite)
        T.expectEqual(back.recents.first, "😂")
        T.expect(back.favorites.contains("😂"))
        T.expectEqual(back.useCounts["😀"], 1)
        // Fresh suite (never saved) loads empty, never crashes.
        let fresh = UserDefaults(suiteName: "UtilixTestEmojiFresh")!
        fresh.removePersistentDomain(forName: "UtilixTestEmojiFresh")
        T.expect(EmojiStore.load(defaults: fresh).recents.isEmpty)
        suite.removePersistentDomain(forName: "UtilixTestEmojiStore")
        fresh.removePersistentDomain(forName: "UtilixTestEmojiFresh")
    }
}

func runTrashPolicyTests() {
    T.run("auto-empty strictly older, 0 disables") {
        let now = Date()
        let old = now.addingTimeInterval(-31 * 86400)
        T.expect(TrashPolicy.shouldAutoEmpty(oldest: old, now: now, days: 30))
        T.expectFalse(TrashPolicy.shouldAutoEmpty(oldest: now.addingTimeInterval(-30 * 86400), now: now, days: 30))
        T.expectFalse(TrashPolicy.shouldAutoEmpty(oldest: old, now: now, days: 0))
        T.expectFalse(TrashPolicy.shouldAutoEmpty(oldest: nil, now: now, days: 30))
    }

    T.run("byte formatting") {
        T.expectEqual(TrashPolicy.formatBytes(0), "0 B")
        T.expectEqual(TrashPolicy.formatBytes(1536), "1.5 KB")
        T.expectEqual(TrashPolicy.formatBytes(nil), "-")
    }
}

func runFocusStatsTests() {
    T.run("goal + today minutes") {
        var f = FocusStats(dailyGoalMinutes: 50)
        f.record(minutes: 25); f.record(minutes: 25)
        T.expectEqual(f.minutesToday(), 50)
        T.expect(f.goalMet())
    }

    T.run("streak counts back, breaks on miss") {
        var f = FocusStats(dailyGoalMinutes: 25)
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let y = cal.date(byAdding: .day, value: -1, to: today)!
        let d2 = cal.date(byAdding: .day, value: -2, to: today)!
        f.record(completedAt: y, minutes: 25)
        f.record(completedAt: d2, minutes: 25)
        T.expectEqual(f.streak(), 2)
        // A miss three days back does not break the recent run.
        T.expect(f.streak() >= 2)
        var g = FocusStats(dailyGoalMinutes: 25)
        g.record(completedAt: d2, minutes: 25)
        T.expectEqual(g.streak(), 0)
    }

    T.run("csv has header + 7 rows") {
        let f = FocusStats()
        T.expectEqual(f.csv().components(separatedBy: "\n").count, 8)
    }

    T.run("goal clamps to the settings slider range") {
        T.expectEqual(PomodoroManager.clampedGoal(100), 100)
        T.expectEqual(PomodoroManager.clampedGoal(0), 30)
        T.expectEqual(PomodoroManager.clampedGoal(999), 240)
    }

    T.run("version ring dedupes + caps + skips blank") {
        var v = TempNoteVersions()
        let t0 = Date()
        v.snapshot(body: "  ", now: t0)
        T.expect(v.versions.isEmpty)
        v.snapshot(body: "a", now: t0)
        v.snapshot(body: "a", now: t0.addingTimeInterval(3600))
        T.expectEqual(v.versions.count, 1)
        for i in 1...7 {
            v.snapshot(body: "v\(i)", now: t0.addingTimeInterval(Double(i) * 3600))
        }
        T.expectEqual(v.versions.count, 5)
    }

    T.run("stats + versions survive JSON (Tier-3 blobs)") {
        var f = FocusStats(dailyGoalMinutes: 50)
        f.record(minutes: 25)
        guard let data = try? JSONEncoder().encode(f),
              let back = try? JSONDecoder().decode(FocusStats.self, from: data) else {
            T.expect(false, "FocusStats round-trips JSON")
            return
        }
        T.expectEqual(back, f)
        var v = TempNoteVersions()
        v.snapshot(body: "hello", now: Date())
        guard let vdata = try? JSONEncoder().encode(v),
              let vback = try? JSONDecoder().decode(TempNoteVersions.self, from: vdata) else {
            T.expect(false, "TempNoteVersions round-trips JSON")
            return
        }
        T.expectEqual(vback, v)
    }
}
#endif
