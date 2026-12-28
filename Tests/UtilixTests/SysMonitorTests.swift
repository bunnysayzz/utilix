import Foundation
#if DEBUG
@testable import UtilixCore

// System Monitor: the numbers the pane displays. CPU, memory, disk and the
// process list now come from the kernel (SystemSampler) instead of top/ps/df
// stdout, so the pinned surface is the sampler's delta/ranking/formatting math
// plus the engine's network and thermal helpers. The kernel reads themselves
// (host_statistics64, libproc, URLResourceValues) are the thin untestable edge
// and are verified by executing the pane.
func runSysMonitorTests() {

    T.run("cpu percent is the busy fraction of the tick delta") {
        let previous = CPUTicks(user: 100, system: 50, idle: 850, nice: 0)
        let current = CPUTicks(user: 200, system: 70, idle: 1730, nice: 0)
        // Delta: user 100, system 20, idle 880, busy 120 of 1000.
        T.expectClose(try! T.unwrap(SystemSampler.cpuPercent(from: previous, to: current)),
                      12, accuracy: 0.001)
        // A missing read is a dash, never a zero.
        T.expectNil(SystemSampler.cpuPercent(from: nil, to: current))
        T.expectNil(SystemSampler.cpuPercent(from: previous, to: nil))
        // No time passed (same counters) is unknown, not idle.
        T.expectNil(SystemSampler.cpuPercent(from: current, to: current))
    }

    T.run("memory used is active + wired + compressed less purgeable") {
        // 1000 active, 200 of it purgeable, 500 wired, 300 compressed at 16K pages.
        let bytes = SystemSampler.memoryBytes(activePages: 1000, wirePages: 500,
                                              compressedPages: 300, purgeablePages: 200,
                                              pageSize: 16_384)
        T.expectEqual(bytes, UInt64(1600 * 16_384))
        // Purgeable larger than active must not go negative.
        let clamped = SystemSampler.memoryBytes(activePages: 10, wirePages: 5,
                                                compressedPages: 1, purgeablePages: 99,
                                                pageSize: 4096)
        T.expectEqual(clamped, UInt64(6 * 4096))
    }

    T.run("disk percent refuses nonsense, rounds honestly") {
        T.expectEqual(SystemSampler.diskPercent(totalBytes: 100, availableBytes: 26), 74)
        T.expectNil(SystemSampler.diskPercent(totalBytes: 0, availableBytes: 0))
        // Available above total is corrupt input, not a negative percentage.
        T.expectNil(SystemSampler.diskPercent(totalBytes: 100, availableBytes: 101))
        T.expectEqual(SystemSampler.diskPercent(totalBytes: 3, availableBytes: 2), 33)
    }

    T.run("process ranking is by cpu for the interval, memory breaks ties") {
        let previous = [pid_t(1): ProcessSample(pid: 1, totalTimeNs: 0, residentBytes: 0),
                        pid_t(2): ProcessSample(pid: 2, totalTimeNs: 0, residentBytes: 0)]
        let current = [ProcessSample(pid: 1, totalTimeNs: 1_000_000_000, residentBytes: 100),
                       ProcessSample(pid: 2, totalTimeNs: 500_000_000, residentBytes: 900)]
        // One second elapsed: pid 1 ran a full core-second (100% of one core),
        // pid 2 ran half of one.
        let ranked = SystemSampler.rankProcesses(previous: previous, current: current,
                                                 elapsed: 1, limit: 5)
        T.expectEqual(ranked.count, 2)
        T.expectEqual(ranked[0].sample.pid, 1)
        T.expectClose(ranked[0].cpuPercent, 100, accuracy: 0.001)
        T.expectClose(ranked[1].cpuPercent, 50, accuracy: 0.001)

        // CPU time going backwards (pid reuse after a wrap) reads no CPU rather
        // than a spike, and memory decides the order.
        let wrapped = [ProcessSample(pid: 1, totalTimeNs: 0, residentBytes: 10),
                       ProcessSample(pid: 2, totalTimeNs: 0, residentBytes: 900)]
        let fallback = SystemSampler.rankProcesses(previous: previous, current: wrapped,
                                                   elapsed: 1, limit: 5)
        T.expectEqual(fallback.count, 2)
        T.expectEqual(fallback[0].sample.pid, 2)
        T.expectEqual(fallback[0].cpuPercent, 0)

        // A hard cap is enforced and a zero cap returns nothing.
        let many = (1...10).map { ProcessSample(pid: pid_t($0), totalTimeNs: UInt64($0) * 1_000_000_000, residentBytes: 1) }
        T.expectEqual(SystemSampler.rankProcesses(previous: previous, current: many, elapsed: 1, limit: 3).count, 3)
        T.expect(SystemSampler.rankProcesses(previous: previous, current: many, elapsed: 1, limit: 0).isEmpty)
    }

    T.run("throughput divides deltas, clamps resets, nils zero time") {
        let t0 = Date(timeIntervalSince1970: 1000)
        let t1 = Date(timeIntervalSince1970: 1002)
        let rates = try! T.unwrap(SysMonitorEngine.throughput(
            prevBytes: (up: 1000, down: 2000), prevAt: t0,
            curBytes: (up: 3000, down: 6000), curAt: t1))
        T.expectEqual(rates.up, 1000)
        T.expectEqual(rates.down, 2000)
        // Counter reset (reboot/flap) reads zeros, never a spike.
        let reset = try! T.unwrap(SysMonitorEngine.throughput(
            prevBytes: (up: 9999, down: 9999), prevAt: t0,
            curBytes: (up: 10, down: 20), curAt: t1))
        T.expectEqual(reset.up, 0)
        T.expectNil(SysMonitorEngine.throughput(
            prevBytes: (up: 0, down: 0), prevAt: t0,
            curBytes: (up: 1, down: 1), curAt: t0))
    }

    T.run("rate strings stay human, never zero-disguised") {
        T.expectEqual(SysMonitorEngine.rateString(512), "512 B/s")
        T.expectEqual(SysMonitorEngine.rateString(1536), "1.5 KB/s")
        T.expectEqual(SysMonitorEngine.rateString(2.5 * 1024 * 1024), "2.5 MB/s")
    }

    T.run("thermal proxy labels honestly") {
        T.expectEqual(SysMonitorEngine.thermalLabel(.nominal), "Normal")
        T.expectEqual(SysMonitorEngine.thermalLabel(.fair), "Fair")
        T.expectEqual(SysMonitorEngine.thermalLabel(.serious), "High")
        T.expectEqual(SysMonitorEngine.thermalLabel(.critical), "Critical")
    }

    T.run("system monitor catalog entries are wired") {
        T.expectEqual(UtilitySection.systemMonitor.displayName, "System")
        T.expectEqual(UtilitySection.systemMonitor.symbolName, "cpu")
        T.expectEqual(UtilitySection.systemMonitor.paletteUtilityID, "system_monitor")
        T.expect(UtilitySection.systemMonitor.searchKeywords.contains("cpu"))
        let ids = UtilitySection.displayOrder.map(\.paletteUtilityID)
        T.expectEqual(ids.filter { $0 == "system_monitor" }.count, 1)
        T.expectEqual(Set(ids).count, ids.count)
    }
}
#endif
