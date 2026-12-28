import Foundation

// MARK: - System Monitor engine
//
// Network throughput + thermal label + the shapes the pane reads. CPU, memory,
// disk and the process list used to be parsed here out of `top`/`ps`/`df`
// stdout; they come from the kernel now (see SystemSampler), so the parsers for
// them are gone rather than left dangling. Network stays on getifaddrs counters
// (the kernel's own API for it) and thermal stays on NSProcessInfo.thermalState
// (documented, coarse by design: no SMC reads, no implied temperature).
// Pure + fixture-tested; this file never spawns.
enum SysMonitorEngine {
    struct MemoryInfo: Equatable {
        let usedGB: Double
        let totalGB: Double
        var pressurePercent: Double {
            guard totalGB > 0 else { return 0 }
            return min(100, max(0, usedGB / totalGB * 100))
        }
    }

    struct TopProcess: Equatable {
        let cpuPercent: Double
        let name: String
        /// Resident size, from the same kernel read as the CPU sample. Shown
        /// when it is known, so a process that is small in CPU but large in
        /// memory is not invisible.
        var memoryBytes: Int64 = 0
    }

    /// Byte count in the pane's format ("123.4 GB"). One rule, so the disk row
    /// and a process's memory column cannot disagree about units.
    static func byteText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        formatter.allowedUnits = [.useMB, .useGB, .useTB]
        return formatter.string(fromByteCount: bytes)
    }

    /// getifaddrs byte counters in, per-second rates out. Pure delta math
    /// (unit-tested); the libc walk lives in Utilities (impure, thin).
    static func throughput(prevBytes: (up: UInt64, down: UInt64), prevAt: Date,
                           curBytes: (up: UInt64, down: UInt64), curAt: Date) -> (up: Double, down: Double)? {
        let dt = curAt.timeIntervalSince(prevAt)
        guard dt > 0 else { return nil }
        // Counter reset (reboot/interface flap) reads as a spike: clamp by
        // treating a backwards counter as a fresh baseline (returns zeros,
        // next tick resumes honestly).
        guard curBytes.up >= prevBytes.up, curBytes.down >= prevBytes.down else {
            return (0, 0)
        }
        return (Double(curBytes.up - prevBytes.up) / dt,
                Double(curBytes.down - prevBytes.down) / dt)
    }

    /// "1.2 MB/s" style rates. B/s under 1KB shows as bytes (never "0 KB/s"
    /// for a live trickle).
    static func rateString(_ bytesPerSecond: Double) -> String {
        let units = ["B/s", "KB/s", "MB/s", "GB/s"]
        var value = max(0, bytesPerSecond)
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        return unit == 0 ? "\(Int(value)) \(units[unit])" : String(format: "%.1f %@", value, units[unit])
    }

    /// Thermal proxy label (NSProcessInfo.thermalState — documented, coarse
    /// by design; NOT a temperature, and the UI must never imply one).
    static func thermalLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Normal"
        case .fair: return "Fair"
        case .serious: return "High"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }
}
