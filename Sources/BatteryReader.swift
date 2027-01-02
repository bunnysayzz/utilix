import Foundation
import IOKit.ps

// MARK: - BatteryReader
//
// In-process battery reads. The live fields (percentage, charging, time left)
// used to come from `system_profiler SPPowerDataType` every 30 seconds, which
// is the heaviest CLI on the system, spawned for values that change every few
// minutes, plus two that change weekly (audit batch 4).
//
// Two documented sources, both cheap and neither a subprocess:
//
// 1. IOKit power sources (`IOPSCopyPowerSourcesInfo` / `IOPSGetPowerSourceDescription`)
//    for percentage, charge state, AC state and time remaining. Apple's own
//    documented API for exactly this, and what a menu-bar monitor should use.
// 2. The `AppleSmartBattery` IORegistry node for the health fields that barely
//    move (cycle count, maximum capacity, design capacity, health word). Read
//    only when the caller asks, so the hot tick does no registry walk.
//
// Registry layout is not stable across macOS versions. Older systems put
// DesignCapacity / NominalChargeCapacity / AppleRawMaxCapacity / Temperature
// at the top level of AppleSmartBattery. Newer Apple Silicon systems moved
// the capacity figures into a nested `BatteryData` dictionary, and
// Temperature / AppleRawMaxCapacity into the `BatteryData` of the child
// `AppleSmartBatteryPack` entry, leaving only CycleCount and the percentage
// pair (CurrentCapacity / MaxCapacity = 100) at the top level. Reading only
// the top level is exactly how the pane showed Cycle Count 532 next to
// Max Capacity 0% and State Unknown. Health parsing therefore merges the
// top level, its BatteryData, the pack entry and the pack's BatteryData.
//
// Maximum capacity percent is NominalChargeCapacity / DesignCapacity (the
// smoothed figure, closest to the number macOS itself shows), falling back
// to AppleRawMaxCapacity, then FullChargeCapacity. Top-level MaxCapacity is
// never used for health: on Apple Silicon it is the top of the percentage
// scale (100), not milliamp-hours.
//
// Anything unreadable comes back nil rather than zero: a fabricated 0% is the
// bug the old pane had on desktops and VMs, and `snapshot` returning nil is the
// caller's signal to fall back to the subprocess path.

enum BatteryReader {

    struct Snapshot: Equatable {
        var percentage: Int
        var isCharging: Bool
        var isOnAC: Bool
        var isPresent: Bool
        /// Minutes to empty (or to full while charging) when the OS reports it.
        var minutesRemaining: Int?
        /// Health fields, present only when `includeHealth` was requested.
        var cycleCount: Int?
        var maximumCapacityPercent: Int?
        var condition: String?
        var temperatureCelsius: Double?
    }

    struct Health: Equatable {
        var cycleCount: Int?
        var maximumCapacityPercent: Int?
        var condition: String?
        var temperatureCelsius: Double?
    }

    /// Percentage, charge state, AC state and time left. Nil when no battery
    /// power source is readable (a desktop, a VM, or a sandboxed read failure).
    static func powerSource() -> Snapshot? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }

        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?
                .takeUnretainedValue() as? [String: Any] else { continue }
            guard (description[kIOPSIsPresentKey] as? Bool) ?? true else { continue }
            // Skip anything that is not the built-in pack: an attached UPS
            // reports its own power source and must not be shown as the Mac's
            // battery. A source with no transport key is treated as internal.
            if let transport = description[kIOPSTransportTypeKey] as? String,
               !transport.isEmpty,
               transport != (kIOPSInternalType as String) {
                continue
            }
            var percentage = 0
            // The percentage can arrive as a number or a string depending on
            // the source; accept both rather than showing a silent 0.
            if let value = description[kIOPSCurrentCapacityKey] as? Int {
                percentage = value
            } else if let text = description[kIOPSCurrentCapacityKey] as? String,
                      let value = Int(text) {
                percentage = value
            } else {
                continue
            }
            let state = description[kIOPSPowerSourceStateKey] as? String
            let isOnAC = state == kIOPSACPowerValue as String
            let charging = (description[kIOPSIsChargingKey] as? Bool) ?? false
            let timeKey = charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
            var minutes: Int?
            if let raw = description[timeKey] as? Int, raw > 0 { minutes = raw }
            return Snapshot(percentage: percentage,
                            isCharging: charging,
                            isOnAC: isOnAC,
                            isPresent: true,
                            minutesRemaining: minutes,
                            cycleCount: nil,
                            maximumCapacityPercent: nil,
                            condition: nil,
                            temperatureCelsius: nil)
        }
        return nil
    }

    /// Health fields from the smart-battery registry entries. Nil values stay
    /// nil so a missing key never becomes a zero.
    static func health() -> Health {
        var dictionaries: [[String: Any]] = []
        for className in ["AppleSmartBattery", "AppleSmartBatteryPack"] {
            guard let service = matchingService(className) else { continue }
            defer { IOObjectRelease(service) }
            var properties: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dictionary = properties?.takeRetainedValue() as? [String: Any] else {
                continue
            }
            dictionaries.append(dictionary)
            if let batteryData = dictionary["BatteryData"] as? [String: Any] {
                dictionaries.append(batteryData)
            }
        }
        return parseHealth(dictionaries: dictionaries)
    }

    /// Pure health parsing (unit-tested with registry fixtures). Dictionaries
    /// are searched in order; the first readable value for each key wins, so
    /// callers pass top level first, then BatteryData, then the pack entry.
    static func parseHealth(dictionaries: [[String: Any]]) -> Health {
        func number(_ key: String) -> Double? {
            for dictionary in dictionaries {
                if let value = (dictionary[key] as? NSNumber)?.doubleValue {
                    return value
                }
            }
            return nil
        }
        func word(_ key: String) -> String? {
            for dictionary in dictionaries {
                if let value = dictionary[key] as? String, !value.isEmpty {
                    return value
                }
            }
            return nil
        }

        let cycles = number("CycleCount").map { Int($0) }

        var percent: Int?
        let design = number("DesignCapacity") ?? 0
        let reported = number("NominalChargeCapacity")
            ?? number("AppleRawMaxCapacity")
            ?? number("FullChargeCapacity")
        if design > 0, let reported, reported > 0 {
            let ratio = Int((reported / design * 100).rounded())
            if ratio > 0 { percent = min(ratio, 100) }
        } else if let health = number("BatteryHealth"), health > 0, health <= 100 {
            // Some firmware reports the health as a percentage directly.
            percent = Int(health.rounded())
        }

        var condition = condition(fromRegistryHealth: word("BatteryHealth"))
            ?? condition(fromRegistryHealth: word("BatteryHealthCondition"))
        if condition == nil, let failure = number("PermanentFailureStatus"), failure != 0 {
            condition = "Service Recommended"
        }

        var temperature: Double?
        if let raw = number("Temperature") ?? number("VirtualTemperature") {
            // Registry temperature is hundredths of a degree Celsius
            // (3053 = 30.5 C). A small value is already in degrees.
            let celsius = raw > 100 ? raw / 100 : raw
            if celsius > 0, celsius < 80 { temperature = celsius }
        }

        return Health(cycleCount: cycles,
                      maximumCapacityPercent: percent,
                      condition: condition,
                      temperatureCelsius: temperature)
    }

    /// Pure parse of `system_profiler SPPowerDataType` output (unit-tested).
    /// This is the fallback for the condition word and maximum capacity when
    /// the registry does not expose them: Apple's own figures, read rarely.
    static func parseProfiler(_ output: String)
        -> (percentage: Int?, cycles: Int?, capacity: Int?, condition: String?, charging: Bool?) {
        var percentage: Int?
        var cycles: Int?
        var capacity: Int?
        var condition: String?
        var charging: Bool?
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            func value() -> String? {
                let parts = trimmed.components(separatedBy: ":")
                guard parts.count > 1 else { return nil }
                return parts.dropFirst().joined(separator: ":")
                    .trimmingCharacters(in: .whitespaces)
            }
            if trimmed.contains("State of Charge (%)") {
                percentage = value().flatMap { Int($0) }
            } else if trimmed.contains("Cycle Count:") {
                cycles = value().flatMap { Int($0) }
            } else if trimmed.contains("Maximum Capacity:") {
                capacity = value().flatMap { Int($0.replacingOccurrences(of: "%", with: "")) }
            } else if trimmed.contains("Condition:") {
                condition = value()
            } else if trimmed.lowercased().hasPrefix("charging:") {
                // "Charging: Yes/No" is the only reliable charging signal
                // here (Condition is health, never charge state).
                let text = value()?.lowercased()
                charging = (text == "yes" || text == "true")
            }
        }
        return (percentage, cycles, capacity, condition, charging)
    }

    /// Plain charge state for display (unit-tested). Derived from the live
    /// power source, never from the health condition word, so the pane can
    /// no longer read "State: Unknown" next to "Status: Charging".
    static func chargeState(percentage: Int, isCharging: Bool, isOnAC: Bool) -> String {
        if isCharging { return "Charging" }
        if percentage >= 100 { return "Full" }
        if isOnAC { return "On Power Adapter" }
        return "Discharging"
    }

    /// Full snapshot: power sources always, health only when asked.
    static func snapshot(includeHealth: Bool) -> Snapshot? {
        guard var power = powerSource() else { return nil }
        if includeHealth {
            let health = health()
            power.cycleCount = health.cycleCount
            power.maximumCapacityPercent = health.maximumCapacityPercent
            power.condition = health.condition
            power.temperatureCelsius = health.temperatureCelsius
        }
        return power
    }

    /// Pure mapping (unit-tested): the registry's health word onto the copy the
    /// pane already shows, so the vocabulary does not change under the user.
    static func condition(fromRegistryHealth health: String?) -> String? {
        switch health?.lowercased() {
        case "good", "normal": return "Normal"
        case "fair": return "Check Battery"
        case "poor": return "Service Battery"
        case "service recommended", "service required": return "Service Recommended"
        default: return health
        }
    }

    private static func matchingService(_ className: String) -> io_service_t? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault,
                                                  IOServiceMatching(className))
        guard service != 0 else { return nil }
        return service
    }
}
