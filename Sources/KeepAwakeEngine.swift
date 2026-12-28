import Foundation
import IOKit.pwr_mgt

// MARK: - KeepAwakeEngine
//
// Native sleep prevention. The app used to spawn `/usr/bin/caffeinate` and then
// pay for that choice with an orphan sweep: a killed session left a child
// parented to launchd holding the Mac awake, so the code matched our own argv
// fingerprint through `pgrep` + `ps` at every launch and SIGTERMed it
// (`Utilities.staleCaffeinatePIDs`). A power assertion is the API for this job:
// the kernel owns it, `pmset -g assertions` lists it under our name, and the
// system releases it the moment the process dies. No child, no orphan, no sweep.
//
// Split follows the rest of the codebase (`NetDiagEngine`, `ArchiveEngine`): the
// press/expiry rules are pure and unit-tested here, and the IOKit call is the
// thin untestable edge.

enum KeepAwakePlan {
    enum Action: Equatable {
        case start
        case stop
        case restart
    }

    /// What a press means given what is already held. Pressing the duration that
    /// is already running turns it off (the toggle contract the UI has always
    /// had); any other press replaces the hold, so a session is never left with
    /// two holds or with the old duration's expiry.
    static func action(for duration: KeepAwakeDuration,
                       current: KeepAwakeDuration?,
                       active: Bool) -> Action {
        guard active else { return .start }
        return current == duration ? .stop : .restart
    }

    /// When to drop a timed hold, in seconds. Nil for Forever, which is capped
    /// and re-armed instead (`rearmDelay`). Pure: the release timer is set from
    /// this, so a wrong value shows up as a hold that never ends.
    static func expiryInterval(for duration: KeepAwakeDuration) -> TimeInterval? {
        guard let timeout = duration.timeoutSeconds, duration != .forever else { return nil }
        return timeout
    }

    /// Forever is capped at 24h and renewed an hour before that, so a live
    /// session never lapses. The cap still matters: it bounds how long a
    /// session can run without the user seeing it again.
    static func rearmDelay(for duration: KeepAwakeDuration) -> TimeInterval? {
        guard duration == .forever, let cap = duration.timeoutSeconds else { return nil }
        return cap - 3600
    }
}

/// One power assertion, held until released or until the process dies.
///
/// `IOPMAssertionCreateWithName` is the documented API for this
/// (developer.apple.com/documentation/iokit/1557134-iopmassertioncreatewithname):
/// describing the assertion lets the user see WHY the Mac is awake in Activity
/// Monitor's energy pane and in `pmset -g assertions`, which a `caffeinate`
/// child could never do.
final class KeepAwakeAssertion {
    /// Shown to the user in `pmset -g assertions`. Keep it a sentence: the
    /// system surfaces it verbatim.
    static let reason = "Utilix: keeping the Mac awake"

    /// PreventUserIdleDisplaySleep also prevents idle system sleep (see the
    /// header: the display may still sleep for a lid close or an explicit sleep,
    /// but idle activity will not put the machine or the display down), which is
    /// what the old `caffeinate -d -i -s` meant to express.
    private static let type = kIOPMAssertionTypePreventUserIdleDisplaySleep

    private var id: IOPMAssertionID = 0

    var isHeld: Bool { id != 0 }

    /// Takes the assertion, replacing any hold this object already has.
    /// False means the kernel refused (rare); the caller says so instead of
    /// showing an active session that does not exist.
    @discardableResult
    func acquire() -> Bool {
        release()
        var newID: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(Self.type as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 Self.reason as CFString,
                                                 &newID)
        guard result == kIOReturnSuccess, newID != 0 else { return false }
        id = newID
        return true
    }

    func release() {
        guard id != 0 else { return }
        IOPMAssertionRelease(id)
        id = 0
    }

    deinit { release() }
}
