import Darwin
import Foundation

// MARK: - SystemSampler
//
// The System pane used to read `top -l 1 -n 0` for CPU and memory, `df -k /`
// for the disk, and `ps -Ao pcpu,comm -r` for the process list. That is three
// subprocesses per sample on an 8-second ticker, and `top` is one of the most
// expensive CLIs on the system to spawn: the cost belongs to `top` starting up,
// not to the machine being measured. Audit batch 4 already removed it from the
// battery leg for exactly that reason; this does the same for the rest.
//
// Sources, all in-process and all documented:
//   CPU        host_statistics64(HOST_CPU_LOAD_INFO) ticks, deltas between reads
//   Memory     host_statistics64(HOST_VM_INFO64) page counts + physicalMemory
//   Disk       statfs("/")
//   Processes  libproc: proc_listallpids + proc_pidinfo(PROC_PIDTASKINFO) +
//              proc_name (per-process CPU is a delta of pti_total_user/system)
//
// CPU cannot be read as a single number: it is the change between two reads of
// the same counters. The sampler keeps its own baseline and, when that baseline
// is stale (first use, or after a long pause since the pane was open), takes a
// second read 200 ms later so a freshly opened pane shows a real number instead
// of a dash.

/// Absolute CPU tick counters (user/system/idle/nice), the input to a delta.
struct CPUTicks: Equatable {
    var user: UInt64
    var system: UInt64
    var idle: UInt64
    var nice: UInt64

    var total: UInt64 { user &+ system &+ idle &+ nice }
}

/// One process as the kernel reports it, before ranking.
struct ProcessSample: Equatable {
    var pid: pid_t
    var totalTimeNs: UInt64
    var residentBytes: Int64
}

/// One full pass, ready for the pane.
struct SystemSample: Equatable {
    var cpuPercent: Double?
    var memoryUsedGB: Double
    var memoryTotalGB: Double
    var diskUsedPercent: Int?
    var diskAvailableBytes: Int64?
    var topProcesses: [SysMonitorEngine.TopProcess]
}

final class SystemSampler {
    static let shared = SystemSampler()

    /// Re-read the baseline after this long without a sample, so the first pass
    /// of a freshly opened pane measures a fresh interval instead of the gap
    /// since the pane was last open.
    static let staleAfter: TimeInterval = 20
    /// The second read used to build a fresh baseline. One short sleep on a
    /// utility queue, only when the baseline is stale.
    static let warmUpMicros: UInt32 = 200_000

    private let lock = NSLock()
    private var cpuBaseline: CPUTicks?
    private var cpuBaselineAt = Date.distantPast
    private var processBaseline: [pid_t: ProcessSample] = [:]

    /// One sampling pass. Never called on main.
    func sample(topCount: Int = 5) -> SystemSample {
        lock.lock()
        defer { lock.unlock() }

        if cpuBaseline == nil || Date().timeIntervalSince(cpuBaselineAt) > Self.staleAfter {
            primeBaseline()
        }

        let ticks = Self.readCPUTicks()
        let processes = Self.readProcesses()
        let elapsed = Date().timeIntervalSince(cpuBaselineAt)
        let memory = Self.memoryUsage()
        let disk = Self.diskUsage()

        let cpu = Self.cpuPercent(from: cpuBaseline, to: ticks)
        let ranked = Self.rankProcesses(previous: processBaseline,
                                        current: processes,
                                        elapsed: elapsed,
                                        limit: topCount)

        if let ticks {
            cpuBaseline = ticks
            cpuBaselineAt = Date()
        }
        if !processes.isEmpty {
            processBaseline = Dictionary(uniqueKeysWithValues: processes.map { ($0.pid, $0) })
        }

        return SystemSample(cpuPercent: cpu,
                            memoryUsedGB: memory.usedGB,
                            memoryTotalGB: memory.totalGB,
                            diskUsedPercent: disk.percent,
                            diskAvailableBytes: disk.availableBytes,
                            topProcesses: ranked.map { entry in
                                SysMonitorEngine.TopProcess(
                                    cpuPercent: entry.cpuPercent,
                                    name: Self.name(for: entry.sample.pid),
                                    memoryBytes: entry.sample.residentBytes)
                            })
    }

    /// Records both baselines, then waits out the measurement interval. Only the
    /// CPU/system-delta pair needs this; everything else is a single read.
    private func primeBaseline() {
        cpuBaseline = Self.readCPUTicks()
        cpuBaselineAt = Date()
        let processes = Self.readProcesses()
        if !processes.isEmpty {
            processBaseline = Dictionary(uniqueKeysWithValues: processes.map { ($0.pid, $0) })
        }
        usleep(Self.warmUpMicros)
    }

    // MARK: Pure rules (unit-tested)

    /// Busy fraction of all cores since the baseline, 0...100. Nil when either
    /// read failed or no time passed, so the pane shows a dash rather than zero.
    static func cpuPercent(from previous: CPUTicks?, to current: CPUTicks?) -> Double? {
        guard let previous, let current else { return nil }
        let totalDelta = current.total &- previous.total
        guard totalDelta > 0 else { return nil }
        let busy = (current.user &- previous.user) &+ (current.system &- previous.system) &+ (current.nice &- previous.nice)
        let percent = Double(busy) / Double(totalDelta) * 100
        guard percent.isFinite else { return nil }
        return min(100, max(0, percent))
    }

    /// Memory in use, matching how the Activity Monitor "Memory Used" number is
    /// built: active + wired + compressed, less the purgeable part of active that
    /// the system can reclaim on demand.
    static func memoryBytes(activePages: UInt64,
                            wirePages: UInt64,
                            compressedPages: UInt64,
                            purgeablePages: UInt64,
                            pageSize: UInt64) -> UInt64 {
        let active = activePages > purgeablePages ? activePages - purgeablePages : 0
        return (active &+ wirePages &+ compressedPages) &* pageSize
    }

    /// Percent of the volume in use (nil when the numbers make no sense).
    static func diskPercent(totalBytes: UInt64, availableBytes: UInt64) -> Int? {
        guard totalBytes > 0, availableBytes <= totalBytes else { return nil }
        let used = Double(totalBytes - availableBytes) / Double(totalBytes) * 100
        return min(100, max(0, Int(used.rounded())))
    }

    /// Rank by CPU for the interval, dropping anything that used nothing. Ties
    /// and a flat interval fall back to resident memory, so the list is never
    /// arbitrary.
    static func rankProcesses(previous: [pid_t: ProcessSample],
                              current: [ProcessSample],
                              elapsed: TimeInterval,
                              limit: Int) -> [(sample: ProcessSample, cpuPercent: Double)] {
        guard limit > 0 else { return [] }
        var ranked: [(ProcessSample, Double)] = []
        for sample in current {
            var percent = 0.0
            if let before = previous[sample.pid], elapsed > 0, sample.totalTimeNs >= before.totalTimeNs {
                let delta = sample.totalTimeNs - before.totalTimeNs
                // Percent of one core, the same scale `ps` uses, so the numbers
                // are comparable with what the user knows.
                percent = Double(delta) / 1_000_000_000 / elapsed * 100
                if !percent.isFinite { percent = 0 }
            }
            guard percent > 0 || sample.residentBytes > 0 else { continue }
            ranked.append((sample, min(percent, 99_999)))
        }
        ranked.sort { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.residentBytes > rhs.0.residentBytes
        }
        return ranked.prefix(limit).map { (sample: $0.0, cpuPercent: ($0.1 * 10).rounded() / 10) }
    }

    // MARK: Kernel reads (thin, untestable edge)

    private static func readCPUTicks() -> CPUTicks? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        // CPU_STATE_USER, SYSTEM, IDLE, NICE in that order.
        return CPUTicks(user: UInt64(info.cpu_ticks.0),
                        system: UInt64(info.cpu_ticks.1),
                        idle: UInt64(info.cpu_ticks.2),
                        nice: UInt64(info.cpu_ticks.3))
    }

    private static func memoryUsage() -> (usedGB: Double, totalGB: Double) {
        let total = ProcessInfo.processInfo.physicalMemory
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, Double(total) / 1_000_000_000) }
        let used = memoryBytes(activePages: UInt64(stats.active_count),
                               wirePages: UInt64(stats.wire_count),
                               compressedPages: UInt64(stats.compressor_page_count),
                               purgeablePages: UInt64(stats.purgeable_count),
                               pageSize: UInt64(vm_kernel_page_size))
        return (Double(used) / 1_000_000_000, Double(total) / 1_000_000_000)
    }

    private static func diskUsage() -> (percent: Int?, availableBytes: Int64?) {
        // Foundation's volume keys, not statfs: `volumeAvailableCapacityForImportantUsage`
        // is the number macOS wants apps to use, because it counts the purgeable
        // space the system will free on demand. `df` never did, which is why its
        // "available" could read lower than what the user actually had.
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity,
              let available = values.volumeAvailableCapacityForImportantUsage,
              total > 0, available >= 0 else {
            return (nil, nil)
        }
        return (diskPercent(totalBytes: UInt64(total), availableBytes: UInt64(available)),
                available)
    }

    private static func readProcesses() -> [ProcessSample] {
        // A zero-size query returns what is needed; the buffers are sized with
        // slack because processes can appear between the two calls.
        let needed = Int(proc_listallpids(nil, 0))
        guard needed > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: needed + 64)
        let stride = MemoryLayout<pid_t>.stride
        let written = Int(proc_listallpids(&pids, Int32(pids.count * stride)))
        guard written > 0 else { return [] }
        // Depending on the OS version this return is a pid count or a byte
        // count; both readings are handled.
        let count = written > pids.count ? written / stride : written
        var samples: [ProcessSample] = []
        samples.reserveCapacity(count)
        // pid 0 is the kernel: it reports no CPU time of its own and would only
        // ever take a slot in the list.
        for pid in pids.prefix(count) where pid > 0 {
            var task = proc_taskinfo()
            let size = MemoryLayout<proc_taskinfo>.stride
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, Int32(size)) == Int32(size) else { continue }
            samples.append(ProcessSample(pid: pid,
                                         totalTimeNs: task.pti_total_user &+ task.pti_total_system,
                                         residentBytes: Int64(clamping: task.pti_resident_size)))
        }
        return samples
    }

    /// Short display name from the kernel (no path building, no `ps`).
    private static func name(for pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        let written = proc_name(pid, &buffer, UInt32(buffer.count))
        guard written > 0 else { return "pid \(pid)" }
        let name = String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "pid \(pid)" : String(name.prefix(40))
    }
}
