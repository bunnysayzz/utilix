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
                            condition: nil)
        }
        return nil
    }

    /// Health fields from the `AppleSmartBattery` registry node. Merged into a
    /// snapshot; nil values stay nil so a missing key never becomes a zero.
    static func health() -> (cycleCount: Int?, maximumCapacityPercent: Int?, condition: String?) {
        guard let service = matchingSmartBattery() else { return (nil, nil, nil) }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dictionary = properties?.takeRetainedValue() as? [String: Any] else {
            return (nil, nil, nil)
        }
        let cycles = (dictionary["CycleCount"] as? NSNumber)?.intValue
        let design = (dictionary["DesignCapacity"] as? NSNumber)?.doubleValue ?? 0
        let maxCapacity = (dictionary["MaxCapacity"] as? NSNumber)?.doubleValue ?? 0
        var percent: Int?
        let reportedCapacity = (dictionary["AppleRawMaxCapacity"] as? NSNumber)?.doubleValue
            ?? (dictionary["NominalChargeCapacity"] as? NSNumber)?.doubleValue
        if design > 0, let raw = reportedCapacity {
            percent = Int((raw / design * 100).rounded())
        } else if let health = (dictionary["BatteryHealth"] as? NSNumber)?.intValue, health > 0 {
            // Some firmware reports the health as a percentage directly.
            percent = health
        }
        return (cycles, percent, condition(fromRegistryHealth: healthWord(dictionary)))
    }

    /// Full snapshot: power sources always, health only when asked.
    static func snapshot(includeHealth: Bool) -> Snapshot? {
        guard var power = powerSource() else { return nil }
        if includeHealth {
            let health = health()
            power.cycleCount = health.cycleCount
            power.maximumCapacityPercent = health.maximumCapacityPercent
            power.condition = health.condition
        }
        return power
    }

    /// Pure mapping (unit-tested): the registry's health word onto the copy the
    /// pane already shows, so the vocabulary does not change under the user.
    static func condition(fromRegistryHealth health: String?) -> String? {
        switch health?.lowercased() {
        case "good": return "Normal"
        case "fair": return "Check Battery"
        case "poor": return "Service Battery"
        default: return health
        }
    }

    private static func matchingSmartBattery() -> io_service_t? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault,
                                                 IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        return service
    }

    private static func healthWord(_ dictionary: [String: Any]) -> String? {
        if let word = dictionary["BatteryHealth"] as? String { return word }
        // Permanent failure / service flags are separate keys on some models.
        if let failure = (dictionary["PermanentFailureStatus"] as? NSNumber)?.intValue, failure == 1 {
            return "Service Battery"
        }
        return nil
    }
}
