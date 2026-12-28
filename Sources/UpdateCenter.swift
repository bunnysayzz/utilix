import AppKit
import Combine
import Sparkle

/// Single source of truth for update state. Owns the Sparkle `SPUUpdater`
/// with a custom `SPUUserDriver` that never presents windows, every driver
/// callback lands here as `@Published` state, and Settings → About is the
/// only surface that renders it.
///
/// Two-repo layout: SUFeedURL points at the PUBLIC community repo
/// (bunnysayzz/utilix root) because Sparkle fetches anonymously and the
/// private utilix-v2 404s. scripts/release.sh mirrors appcast.xml there on
/// every release, no tokens in the app, no Actions minutes spent.
///
/// Design rules:
/// - Forced updates, no toggles: background checks (12h schedule + one
///   silent launch check) surface `available`, and the update proceeds
///   download → install → relaunch with zero prompts. Retired per-user
///   opt-out keys are cleared at launch (clearForcedUpdateKeys), so even
///   years-old OFF choices come back ON.
/// - Auto-install ON additionally takes over Sparkle's silent on-quit
///   staging (`willInstallUpdateOnQuit` → YES + invoke): the staged update
///   installs + relaunches by itself when idle, instead of waiting for a
///   manual quit. OFF keeps pure install-on-next-quit.
/// - Single-press install: one Update Now tap consents through the whole
///   run (download → verify → install → relaunch). The `readyToInstall`
///   row + its Install Now button appear ONLY for background-staged
///   payloads the user never tapped, never mid-tap.
/// - State survives Settings closing (singleton, view-independent). Quit
///   mid-download resets to `idle`; the schedule redetects next launch.
/// - Dev/test bundles have no updater (`isRealAppBundle()` gate), About
///   binds honest disabled copy instead of silently no-op'ing.
/// - `willInstallUpdate` (UpdateSafety snapshot) is preserved from the old
///   controller; background failures stay silent (gentle reminders).
@MainActor
final class UpdateCenter: NSObject, ObservableObject {
    static let shared = UpdateCenter()

    // MARK: - State

    /// Every state About can render. Linear happy path:
    /// idle → checking → available → downloading → extracting →
    /// readyToInstall → installing → (relaunch). Failures park in
    /// `failed` with a retry; success lands in `updated`.
    enum State: Equatable {
        case idle
        case checking(manual: Bool)
        case upToDate
        case available(version: String, notes: [String])
        case infoAvailable(version: String, notes: [String])
        case downloading(progress: Double)
        case extracting
        case readyToInstall(version: String)
        case installing
        case updated(version: String)
        case failed(message: String)
    }

    @Published private(set) var state: State = .idle
    /// True while a user-initiated check is in flight (About shows a
    /// spinner + disables Check). Background checks never set this.
    @Published private(set) var isChecking = false
    /// Last manual-check result, shown until the next check replaces it.
    /// Lets About keep "You're up to date" visible instead of decaying to
    /// idle the moment Sparkle dismisses its session.
    @Published private(set) var lastCheckDate: Date? = nil
    @Published private(set) var lastCheckFoundUpdate: Bool = false
    /// When the last manual check ran (sticky About copy). Background
    /// attempts feed only the attempt record below, never these two lines.
    /// Read by the About subtitle; @Published so the suffix appears live.
    @Published private(set) var lastBackgroundAttemptDate: Date? = nil
    /// Outcome class of the last background attempt: "no-update" (genuine
    /// SUNoUpdateError) or "failed" (anything else that resolved to
    /// notFound/error without a find). Finds don't write this: they surface
    /// via unseen/notification/auto-install instead, and attempts reset.
    @Published private(set) var lastBackgroundAttemptOutcome: String? = nil
    /// Version string of the last found update (nil when the last check
    /// found nothing). Lets About name the version after a relaunch.
    @Published private(set) var lastCheckVersion: String? = nil

    /// One-line last-check summary for the diagnostics block (read-only,
    /// never triggers a check): "checked 9:41 PM, nothing new" or
    /// "checked 9:41 PM, found 1.0.25" or nil when no manual check has
    /// ever run. Same sentence as About's row subtitle, minus the
    /// background-attempt suffix (triage needs the result, not the retry
    /// history). Pure over injected values (unit-tested).
    nonisolated static func lastCheckSummaryLine(lastCheckDate: Date?,
                                                 foundUpdate: Bool,
                                                 version: String?) -> String? {
        guard let lastCheckDate else { return nil }
        let when = lastCheckDate.formatted(date: .omitted, time: .shortened)
        if foundUpdate, let version, !version.isEmpty {
            return "checked \(when), found \(version)"
        }
        return "checked \(when), nothing new"
    }

    /// Live one-liner for in-app readers on the main thread (About row
    /// subtitle uses its own copy; FeedbackReporter reads the persisted
    /// row directly to avoid the actor hop — see lastCheckSummaryFromDefaults).
    func lastCheckSummaryLine() -> String? {
        Self.lastCheckSummaryLine(lastCheckDate: lastCheckDate,
                                  foundUpdate: lastCheckFoundUpdate,
                                  version: lastCheckVersion)
    }
    /// True when a BACKGROUND (scheduled/launch) check found or staged an
    /// update the user hasn't seen yet. Manual checks never set this (the
    /// user is already looking at About). Cleared when About appears, when
    /// an install starts, or on dismiss. Persisted so a relaunch keeps the
    /// reminder instead of decaying to idle. Drives the popover one-click
    /// button (with readyToInstall), the About row, and one notification.
    @Published private(set) var hasUnseenUpdate = false

    /// Auto-install state (always true: updates are forced ON, no toggles,
    /// no stored keys). Read by the engine's found/download/ready branches
    /// (see `start`). Persisted key retired — see clearForcedUpdateKeys.
    @Published var autoInstallUpdates = true

    /// Notes behind the About info icon. Empty → the icon hides (row stays
    /// "Update Available, Version X" + Update Now).
    @Published private(set) var availableNotes: [String] = []
    @Published private(set) var availableVersion: String? = nil
    /// Info-only items carry a web link instead of a payload (no Install).
    /// Nil for regular updates.
    @Published private(set) var availableInfoURL: URL? = nil

    // MARK: - Gates

    /// Whether update machinery can do anything. The dev/test bundle has no
    /// updater, About binds this to disabled + help instead of silently
    /// no-op'ing. Nonisolated so menu builders read it with zero hops.
    nonisolated static func canCheckForUpdates() -> Bool { isRealAppBundle() }

    nonisolated private static func isRealAppBundle() -> Bool {
        Bundle.main.bundleIdentifier == "com.utilix.menubar"
    }

    // MARK: - Sparkle ownership

    /// Continuations held while Sparkle waits on us. Calling exactly one of
    /// these drives the engine forward; dropping all of them stalls the
    /// update, every driver callback resolves exactly one, by construction.
    private var pendingFoundReply: ((SPUUserUpdateChoice) -> Void)?
    private var pendingInstallReply: ((SPUUserUpdateChoice) -> Void)?
    /// Set when the user taps Update/Install Now with no held reply (the
    /// restored-after-relaunch row: continuations don't survive a quit).
    /// The re-check this triggers honors the tap on find (B1). Fires only
    /// for the manual check that set it, never for a background find.
    /// Not persisted: a tap doesn't survive a quit; the row restores and
    /// the user taps again.
    /// Distinct from userInitiatedInstall below (consent for the CURRENT
    /// run): this one parks a tap for a FUTURE find.
    private var pendingInstallIntent = false
    /// Explicit install consent for the CURRENT run: set when the user taps
    /// Update Now on a live `available` row (or a parked tap drives a find),
    /// consumed by driverShowReadyToInstall so one tap flows download →
    /// install with no second Install Now press. Cleared on every terminal
    /// path (error, dismiss, cancel, retry, not-found fail, installed) and
    /// in checkForUpdates, so a stale flag can never auto-install a later
    /// background find. In-memory only, like the replies. Consumed exactly
    /// once (see consumeSinglePressConsent).
    private var userInitiatedInstall = false
    private var pendingNotFoundAck: (() -> Void)?
    private var pendingErrorAck: (() -> Void)?
    private var pendingDownloadCancellation: (() -> Void)?
    private var downloadExpectedBytes: UInt64 = 0
    private var downloadReceivedBytes: UInt64 = 0

    /// Lazy so `self` is fully initialised before Sparkle captures it as
    /// driver + delegate. Nil in dev/test (bundle-id gate).
    private lazy var updater: SPUUpdater? = {
        guard Self.isRealAppBundle() else { return nil }
        let driver = AboutUserDriver(center: self)
        let updater = SPUUpdater(
            hostBundle: Bundle.main,
            applicationBundle: Bundle.main,
            userDriver: driver,
            delegate: self
        )
        // Staging policy must be live from the first cycle: Sparkle may
        // auto-download the moment the schedule fires, before start() runs
        // any policy call. Updates are forced ON (no toggles, no stored
        // keys — see clearForcedUpdateKeys): always stage.
        updater.automaticallyDownloadsUpdates = true
        return updater
    }()

    /// One-time migration for the retired per-user opt-out: stored OFF
    /// values would otherwise keep winning (readers used to honor them).
    /// Deletes both keys so every install — new or years old — runs
    /// forced-ON. Idempotent; safe to run every launch. Injectable
    /// defaults (unit-tested, hermetic).
    nonisolated static func clearForcedUpdateKeys(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: Self.autoCheckKey)
        defaults.removeObject(forKey: Self.autoInstallKey)
    }

    var automaticallyChecksForUpdates: Bool {
        get { updater?.automaticallyChecksForUpdates ?? false }
        set { updater?.automaticallyChecksForUpdates = newValue }
    }

    /// Called once at launch from AppDelegate. Starts Sparkle, forces
    /// updates ON (no toggles, no stored keys), then issues ONE silent
    /// background check (the documented SPUUpdater exception:
    /// `checkForUpdatesInBackground` immediately after start is blessed;
    /// calling it later would disturb the scheduler).
    ///
    /// Preference-write discipline (Sparkle programmatic-setup docs): Sparkle
    /// persists `automaticallyChecksForUpdates` itself, and every write
    /// resets the update cycle after a short delay. So this applies ON only
    /// when Sparkle has something else; steady state writes nothing and
    /// the 12h schedule is never disturbed.
    func start() {
        guard let updater else { return }
        autoInstallUpdates = true
        restoreLastCheck()
        do {
            try updater.start()
            if !updater.automaticallyChecksForUpdates {
                updater.automaticallyChecksForUpdates = true
            }
            applyDownloadPolicy()
            updater.checkForUpdatesInBackground()
        } catch {
            // Start failure (misconfigured bundle): stay idle; About shows
            // the honest disabled state via canCheckForUpdates().
        }
    }

    /// Silent staging policy: the popover one-click button only exists when
    /// the payload is fully staged (readyToInstall), so staging must happen
    /// without the user watching. Always on (updates are forced): stage.
    private func applyDownloadPolicy() {
        updater?.automaticallyDownloadsUpdates = true
    }

    /// Background self-retry (the "tap manually" fix): one re-check ~20min
    /// after an error-bearing background attempt, at most 3 consecutive
    /// retries, then yield to the 12h schedule. Timer only, never touches
    /// Sparkle preferences (writing them would reset the update cycle per
    /// Sparkle's programmatic-setup contract). Fires a normal background
    /// check through the engine (throttled like any other: upgrade-bound
    /// sessions stay quiet, finds surface, successes reset the count).
    /// Own serial: max attempts, delay, timer lifecycle for the unit tests.
    nonisolated static let backgroundRetryDelay: TimeInterval = 20 * 60
    nonisolated static let backgroundRetryMaxAttempts = 3
    private var backgroundRetryTimer: Timer?
    private var backgroundRetryCount: Int {
        get { UserDefaults.standard.integer(forKey: Self.backgroundRetryCountKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.backgroundRetryCountKey) }
    }

    /// Pure gate for the self-retry (unit-tested). Only error-bearing
    /// background outcomes (`retryable` true) reschedule, only below the cap,
    /// only when the engine can actually check. Genuine no-update, finds,
    /// manual checks, and active sessions never retry.
    nonisolated static func shouldScheduleBackgroundRetry(retryable: Bool, attempts: Int,
                                                          canCheck: Bool) -> Bool {
        retryable && attempts < backgroundRetryMaxAttempts && canCheck
    }

    /// Pure outcome classifier for background attempts (unit-tested). A find
    /// is success (no attempt record, attempts reset); a genuine
    /// SUNoUpdateError is silence-with-record (attempts reset); anything
    /// else that resolved to notFound/error is retryable (record + retry).
    /// `genuineNoUpdate` is the isGenuineNoUpdate verdict on the error.
    nonisolated static func backgroundOutcome(found: Bool, genuineNoUpdate: Bool) -> (record: String?, retryable: Bool) {
        if found { return (nil, false) }
        if genuineNoUpdate { return ("no-update", false) }
        return ("failed", true)
    }

    // MARK: - Last-check persistence (honest About after relaunch)

    nonisolated static let autoInstallKey = "autoInstallUpdates"
    nonisolated static let autoCheckKey = "autoCheckForUpdates"
    nonisolated static let lastCheckDateKey = "utilix.update.lastCheckDate"
    nonisolated static let lastCheckFoundKey = "utilix.update.lastCheckFound"
    nonisolated static let lastCheckVersionKey = "utilix.update.lastCheckVersion"
    nonisolated static let lastCheckInfoOnlyKey = "utilix.update.lastCheckInfoOnly"
    nonisolated static let lastCheckInfoURLKey = "utilix.update.lastCheckInfoURL"
    nonisolated static let unseenUpdateKey = "utilix.update.unseen"
    /// Last background attempt record (observability for the silent path:
    /// background outcomes never render About rows, so without this they
    /// are indistinguishable from "never ran" — exactly the 1.0.16 miss).
    /// Date + outcome class only ("no-update" | "failed"), no error
    /// internals, no PII. Restored at launch like the manual row; survives
    /// resets (honesty, same rule as the last-check row).
    nonisolated static let lastBackgroundAttemptDateKey = "utilix.update.lastBackgroundAttemptDate"
    nonisolated static let lastBackgroundAttemptOutcomeKey = "utilix.update.lastBackgroundAttemptOutcome"
    /// Consecutive error-bearing background attempts (cap for the retry:
    /// resets on any find / genuine no-update / manual check / success).
    /// In-memory + persisted (quit mid-backoff must not reset the cap).
    nonisolated static let backgroundRetryCountKey = "utilix.update.backgroundRetryCount"
    /// Version the running app was updated FROM (nil on fresh installs and
    /// ordinary launches). Set by recordInstalledUpdate at install time,
    /// cleared after About restores the Updated row once. Lets the
    /// post-update launch show "Updated to X + notes" instead of the stale
    /// pre-update `available` snapshot restore.
    nonisolated static let installedFromVersionKey = "utilix.update.installedFromVersion"

    /// Restores the persisted last-check row at launch. Post-update first:
    /// when the previous run installed an update (installedFrom marker set
    /// by the willInstallUpdate hook), About restores `updated(version +
    /// notes)` — the confirmation the user tapped Update Now for — instead
    /// of the stale pre-update `available` row. The marker clears after one
    /// restore, so the NEXT launch returns to normal idle/upToDate decay.
    /// Never fabricates a state otherwise: a found update restores
    /// `available` (or `infoAvailable` when the persisted record says
    /// info-only); a clean check restores sticky `upToDate`. Replies are
    /// in-memory continuations, so the restored row carries no reply:
    /// Update Now re-checks to re-hold it and honors the tap on find (see
    /// installAvailableUpdate + pendingInstallIntent).
    private func restoreLastCheck() {
        let store = UserDefaults.standard
        // Post-update path first: one-shot Updated confirmation.
        if let installedFrom = store.string(forKey: Self.installedFromVersionKey) {
            store.removeObject(forKey: Self.installedFromVersionKey)
            let version = UtilixVersion.short
            let notes = Self.restoredNotes(for: version)
            availableVersion = version
            availableNotes = notes
            lastCheckDate = Date()
            lastCheckFoundUpdate = false
            lastCheckVersion = version
            hasUnseenUpdate = false
            state = .updated(version: version)
            persistLastCheck(found: false, version: version, infoOnly: false, infoURL: nil)
            UpdateLog.verify("Update installed: \(installedFrom) → \(version), showing Updated confirmation")
            return
        }
        guard let date = store.object(forKey: Self.lastCheckDateKey) as? Date else {
            restoreBackgroundAttempt(from: store)
            return
        }
        lastCheckDate = date
        lastCheckFoundUpdate = store.bool(forKey: Self.lastCheckFoundKey)
        lastCheckVersion = store.string(forKey: Self.lastCheckVersionKey)
        hasUnseenUpdate = store.bool(forKey: Self.unseenUpdateKey) && lastCheckFoundUpdate
        restoreBackgroundAttempt(from: store)
        guard lastCheckFoundUpdate, let version = lastCheckVersion else {
            if !lastCheckFoundUpdate { state = .upToDate }
            return
        }
        // Notes rehydrate lazily: feed notes need the item; fall back to
        // the hand-written bullets so the row still names things.
        let notes = Self.restoredNotes(for: version)
        availableVersion = version
        availableNotes = notes
        if store.bool(forKey: Self.lastCheckInfoOnlyKey) {
            if let urlString = store.string(forKey: Self.lastCheckInfoURLKey),
               let url = URL(string: urlString) {
                availableInfoURL = url
            }
            state = .infoAvailable(version: version, notes: notes)
        } else {
            state = .available(version: version, notes: notes)
        }
    }

    /// Restores the persisted background-attempt record (date + class only).
    /// Separate from the manual row: an attempt is not a check result, it
    /// only feeds the About subtitle suffix ("· background retry 9:35 PM").
    private func restoreBackgroundAttempt(from store: UserDefaults = .standard) {
        lastBackgroundAttemptDate = store.object(forKey: Self.lastBackgroundAttemptDateKey) as? Date
        lastBackgroundAttemptOutcome = store.string(forKey: Self.lastBackgroundAttemptOutcomeKey)
    }

    /// Records one background attempt: persists date + outcome class, logs
    /// to the updates channel (the silent path's only trace), and arms or
    /// clears the self-retry timer. Finds clear the record (they surface
    /// through unseen/notification/auto-install, not the subtitle).
    private func recordBackgroundAttempt(outcome: String?, retryable: Bool) {
        let store = UserDefaults.standard
        if let outcome {
            let now = Date()
            lastBackgroundAttemptDate = now
            lastBackgroundAttemptOutcome = outcome
            store.set(now, forKey: Self.lastBackgroundAttemptDateKey)
            store.set(outcome, forKey: Self.lastBackgroundAttemptOutcomeKey)
        } else {
            lastBackgroundAttemptDate = nil
            lastBackgroundAttemptOutcome = nil
            store.removeObject(forKey: Self.lastBackgroundAttemptDateKey)
            store.removeObject(forKey: Self.lastBackgroundAttemptOutcomeKey)
        }
        if retryable {
            backgroundRetryCount += 1
            scheduleBackgroundRetry()
        } else {
            backgroundRetryCount = 0
            cancelBackgroundRetry()
        }
    }

    /// Arms one retry ~20min out (existing timer replaced, never stacked).
    /// The fire path issues a plain background check through the engine —
    /// same code path as launch/schedule finds, so throttling, staging, and
    /// surfacing rules all apply unchanged.
    private func scheduleBackgroundRetry() {
        guard Self.shouldScheduleBackgroundRetry(retryable: true, attempts: backgroundRetryCount,
                                                 canCheck: updater?.canCheckForUpdates == true) else {
            UpdateLog.snapshot("Background retry not armed (attempts=\(backgroundRetryCount), canCheck=\(updater?.canCheckForUpdates == true))")
            return
        }
        cancelBackgroundRetry()
        UpdateLog.snapshot("Background update check failed, retrying in 20 min (attempt \(backgroundRetryCount)/\(Self.backgroundRetryMaxAttempts))")
        backgroundRetryTimer = Timer.scheduledTimer(withTimeInterval: Self.backgroundRetryDelay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, let updater = self.updater, updater.canCheckForUpdates else { return }
                UpdateLog.snapshot("Background retry check starting (attempt \(self.backgroundRetryCount)/\(Self.backgroundRetryMaxAttempts))")
                updater.checkForUpdatesInBackground()
            }
        }
    }

    private func cancelBackgroundRetry() {
        backgroundRetryTimer?.invalidate()
        backgroundRetryTimer = nil
    }

    // MARK: - Silent auto-install takeover (install + relaunch, no quit)

    /// Grace between taking over a staged update and invoking the install
    /// (lets the current run settle; the updater agent holds the payload).
    /// Own constant so tests pin the band, not the value.
    nonisolated static let autoInstallGraceDelay: TimeInterval = 10
    /// Busy poll cadence while a staged auto-install waits for idle.
    nonisolated static let autoInstallDeferPollInterval: TimeInterval = 30
    /// Must-invoke cap: returning YES stalls all future Sparkle cycles, so a
    /// deferred takeover can never hold the block forever. Reaching the cap
    /// invokes anyway (idle or not); quitting cleanly stays preferable to a
    /// stalled engine.
    nonisolated static let autoInstallDeferMaxWait: TimeInterval = 30 * 60

    /// Live auto-install session state. In-memory only (a staged payload
    /// does not survive process death anyway; Sparkle re-stages next run).
    /// Nil when no silent takeover is pending.
    private struct PendingAutoInstall {
        var version: String
        var installNow: () -> Void
        var deferredAt: Date
        var invoked: Bool = false
    }
    private var pendingAutoInstall: PendingAutoInstall?
    private var autoInstallDeferTimer: Timer?

    /// Pure busy predicate (unit-tested). Minimal by design: an auto-typing
    /// run mid-flight (keystrokes landing in another app) and a
    /// user-initiated install/download already in flight both block the
    /// self-relaunch. Everything else — palette open, popover, pomodoro —
    /// does NOT block: relaunch restores them, and a broad busy list risks
    /// never installing (the must-invoke cap is the backstop, not the plan).
    /// Own function so the reason is loggable per deferral.
    nonisolated static func autoInstallBusyReason(isTyping: Bool,
                                                  userInstallInFlight: Bool) -> String? {
        if isTyping { return "auto-typing run in flight" }
        if userInstallInFlight { return "user-initiated install in flight" }
        return nil
    }

    /// Pure takeover decision (unit-tested). Takes over (YES) only when the
    /// opt-in is on AND this is a real app bundle: dev/test builds keep
    /// pure install-on-quit (they rebuild constantly; a self-relaunch would
    /// fight the developer). Everything else returns NO = Sparkle's
    /// scheduler keeps managing (install on next quit, impatient re-show).
    nonisolated static func shouldTakeOverSilentInstall(autoInstall: Bool,
                                                        isRealBundle: Bool) -> Bool {
        autoInstall && isRealBundle
    }

    /// Pure deferral decision (unit-tested): invoke now when idle, stash +
    /// poll when busy.
    nonisolated static func shouldDeferAutoInstall(busyReason: String?) -> Bool {
        busyReason != nil
    }

    /// Notes for a version with zero I/O: the hand-written bullets first
    /// (what shipped), then the feature tour (never empty when an update
    /// exists). The feed description isn't re-fetchable at restore time.
    /// Pure over the version string (unit-tested).
    nonisolated static func restoredNotes(for version: String) -> [String] {
        let handwritten = WhatsNew.items(for: version).map(\.text)
        if !handwritten.isEmpty { return Array(handwritten.prefix(4)) }
        return Array(WhatsNew.featureTour.map(\.text).prefix(4))
    }

    private func persistLastCheck(found: Bool, version: String?, infoOnly: Bool, infoURL: URL?) {
        let store = UserDefaults.standard
        store.set(lastCheckDate, forKey: Self.lastCheckDateKey)
        store.set(found, forKey: Self.lastCheckFoundKey)
        if let version { store.set(version, forKey: Self.lastCheckVersionKey) }
        else { store.removeObject(forKey: Self.lastCheckVersionKey) }
        store.set(infoOnly, forKey: Self.lastCheckInfoOnlyKey)
        if let infoURL { store.set(infoURL.absoluteString, forKey: Self.lastCheckInfoURLKey) }
        else { store.removeObject(forKey: Self.lastCheckInfoURLKey) }
        store.set(hasUnseenUpdate, forKey: Self.unseenUpdateKey)
    }

    /// About appeared: the user has now seen whatever was pending. Clears
    /// the badge/notification state but keeps the underlying update state.
    func markUpdateSeen() {
        guard hasUnseenUpdate else { return }
        hasUnseenUpdate = false
        UserDefaults.standard.set(false, forKey: Self.unseenUpdateKey)
    }

    // MARK: - The two user actions (About, popover, status menu)

    /// Check Now. Manual and automatic detection share this engine, the
    /// `manual` flag only changes About copy (spinner vs silent refresh).
    /// Never clears a parked install intent or single-press consent: the
    /// fallback in installAvailableUpdate sets both and then starts the
    /// check through here, and Retry must preserve the original tap too.
    /// Fresh user taps on Check Now / Check Again carry no consent (the
    /// flag defaults false per run), so detect stays detect.
    /// A manual tap is authoritative: it clears the background attempt
    /// record + retry count (the user just took over; a pending backoff
    /// timer is cancelled so it can't fire mid-tap).
    func checkForUpdates() {
        guard let updater else { return }
        guard updater.canCheckForUpdates else { return }
        backgroundRetryCount = 0
        cancelBackgroundRetry()
        lastBackgroundAttemptDate = nil
        lastBackgroundAttemptOutcome = nil
        let store = UserDefaults.standard
        store.removeObject(forKey: Self.lastBackgroundAttemptDateKey)
        store.removeObject(forKey: Self.lastBackgroundAttemptOutcomeKey)
        isChecking = true
        state = .checking(manual: true)
        AppLog.append("update check started manual")
        updater.checkForUpdates()
    }

    /// Update Now. One click → download → verify → install → relaunch,
    /// zero further presses. Answers the held `showUpdateFound` reply with
    /// Install (or the held ready-to-install reply when the payload is
    /// staged) and carries the consent through the ready stage, so no
    /// second Install Now press is ever needed mid-tap.
    /// No-op for info-only items (About shows Learn More instead).
    /// When no reply is held (restored row after relaunch: the reply is an
    /// in-memory continuation), re-runs the check to re-hold it and honors
    /// this tap on find, instead of silently no-op'ing (B1).
    func installAvailableUpdate() {
        if case .infoAvailable = state { return }
        markUpdateSeen()
        // Silent takeover pending (deferred auto-install): the user's tap
        // is authoritative — invoke the stashed block now instead of
        // starting a second install underneath it (double-install) or
        // leaving Install Now dead while the cycle is stalled.
        if pendingAutoInstall != nil {
            invokePendingAutoInstall(reason: "user tapped Install Now")
            return
        }
        if let reply = pendingInstallReply {
            pendingInstallReply = nil
            state = .installing
            reply(.install)
            return
        }
        guard let reply = pendingFoundReply else {
            // A check already in flight, or no updater (dev build), will
            // resolve on its own: don't stack a second check or park an
            // intent no check can consume (a stale intent must never
            // auto-install a later background find).
            guard Self.shouldParkInstallIntent(isChecking: isChecking,
                                               canCheck: updater?.canCheckForUpdates == true) else { return }
            pendingInstallIntent = true
            // Consent the re-check's find up front: the check below must
            // not clear it (checkForUpdates never touches either flag).
            userInitiatedInstall = true
            checkForUpdates()
            return
        }
        pendingFoundReply = nil
        // Explicit tap on the live row: consent carries through the ready
        // stage (driverShowReadyToInstall consumes it once).
        userInitiatedInstall = true
        state = .downloading(progress: 0)
        reply(.install)
    }

    /// Cancel an in-flight manual download. Answers Sparkle's parked
    /// cancellation (M1): without this the downloading row is progress-only
    /// with no way out short of quitting. No-op when nothing is
    /// downloading; never touches a staged readyToInstall session. The
    /// driver answers the cancellation by dismissing, which lands in
    /// driverDismissInstallation → idle (cancelled downloads don't error).
    /// Backing out also drops the single-press consent (the ready stage
    /// this run would have auto-passed never comes).
    func cancelDownload() {
        guard Self.shouldCancelDownload(state: state,
                                        hasCancellation: pendingDownloadCancellation != nil),
              let cancel = pendingDownloadCancellation else { return }
        pendingDownloadCancellation = nil
        userInitiatedInstall = false
        isChecking = false
        cancel()
    }

    /// Pure gate for cancelDownload (unit-tested). Only a live downloading
    /// state with a parked Sparkle cancellation proceeds; staged
    /// readyToInstall, available rows, and terminal states never cancel.
    nonisolated static func shouldCancelDownload(state: State, hasCancellation: Bool) -> Bool {
        guard hasCancellation else { return false }
        if case .downloading = state { return true }
        return false
    }

    /// Retry after `failed`. Re-enters cleanly: parked replies are already
    /// resolved, so this is a fresh user-initiated check. Fresh detect,
    /// never a carried install (single-press consent dies here).
    func retry() {
        userInitiatedInstall = false
        dismissParkedReplies()
        checkForUpdates()
    }

    /// Dismiss a found update for now (parks at idle; the 12h schedule or
    /// the next manual check resurfaces it). Sparkle keeps any staged
    /// download; a later Update Now resumes it. Drops the parked install
    /// intent AND the single-press consent: the user explicitly walked
    /// away from the tap. Also drops a pending silent takeover (same
    /// contract: not now means not now; stalling dies with this process
    /// and the next launch re-stages cleanly).
    func dismissAvailableUpdate() {
        pendingInstallIntent = false
        userInitiatedInstall = false
        cancelPendingAutoInstall(reason: "user dismissed")
        if let reply = pendingFoundReply {
            pendingFoundReply = nil
            reply(.dismiss)
        }
        if let reply = pendingInstallReply {
            pendingInstallReply = nil
            reply(.dismiss)
        }
        availableNotes = []
        availableVersion = nil
        availableInfoURL = nil
        isChecking = false
        markUpdateSeen()
        state = .idle
    }

    // MARK: - Driver callbacks (main thread by Sparkle contract)

    fileprivate func driverShowPermissionRequest(reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // SUEnableAutomaticChecks=true in the plist suppresses this prompt
        // permanently; default-deny if it ever fires (About owns consent).
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false,
                                         sendSystemProfile: false))
    }

    fileprivate func driverShowChecking(cancellation: @escaping () -> Void) {
        pendingDownloadCancellation = nil
        // Manual path already set .checking + isChecking in checkForUpdates;
        // background path stays silent (About keeps its current row).
        if isChecking, !isCheckingState {
            state = .checking(manual: true)
        }
    }

    private var isCheckingState: Bool {
        if case .checking = state { return true }
        return false
    }

    fileprivate func driverShowFound(item: SUAppcastItem, state updateState: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        ackNotFound(); ackError()
        let version = item.displayVersionString.isEmpty ? item.versionString : item.displayVersionString
        let notes = Self.notes(from: item)
        // Manual iff the user started a check (isChecking set in
        // checkForUpdates); background finds (launch check, 12h schedule)
        // arrive with isChecking false. Captured BEFORE any branch clears it.
        let manual = isChecking
        // Information-only items have no payload, never offer Install.
        // About renders a Learn More link (infoURL) instead of Update Now.
        guard !item.isInformationOnlyUpdate else {
            recordFound(version: version, notes: notes, infoURL: item.infoURL, manual: manual, infoOnly: true)
            self.state = .infoAvailable(version: version, notes: notes)
            reply(.dismiss)
            return
        }
        if updateState.stage == .installing {
            // Resumed mid-install (e.g. staged payload from a previous run).
            recordFound(version: version, notes: notes, infoURL: nil, manual: manual, infoOnly: false)
            pendingInstallReply = reply
            pendingFoundReply = nil
            if autoInstallUpdates {
                pendingInstallReply = nil
                consumeInstallIntent()
                userInitiatedInstall = false
                self.state = .installing
                reply(.install)
            } else if consumeInstallIntent() {
                // The user tapped Update/Install Now on a restored row and
                // Sparkle re-found an install-ready session: honor the tap.
                pendingInstallReply = nil
                userInitiatedInstall = false
                self.state = .installing
                reply(.install)
            } else {
                // Stale consent (quit mid-run, flag died with the process
                // anyway) can never stall here: no tap, no install.
                userInitiatedInstall = false
                self.state = .readyToInstall(version: version)
            }
            return
        }
        if updateState.stage == .downloaded {
            // Payload staged (auto-downloaded or kept after dismiss).
            recordFound(version: version, notes: notes, infoURL: nil, manual: manual, infoOnly: false)
            pendingFoundReply = nil
            pendingInstallReply = reply
            if autoInstallUpdates {
                pendingInstallReply = nil
                consumeInstallIntent()
                userInitiatedInstall = false
                self.state = .installing
                reply(.install)
            } else if consumeInstallIntent() {
                // Staged payload + pending tap = straight to install, no
                // extra Update Now press needed.
                pendingInstallReply = nil
                userInitiatedInstall = false
                self.state = .installing
                reply(.install)
            } else {
                // A parked tap for a FUTURE find only fires through the
                // fresh-find branch below; staged-but-untapped stays parked.
                // Single-press consent is for the CURRENT run (the tap is
                // already installing or dismissed by now), never set here.
                self.state = .readyToInstall(version: version)
            }
            return
        }
        recordFound(version: version, notes: notes, infoURL: nil, manual: manual, infoOnly: false)
        if autoInstallUpdates {
            // Opt-in: proceed with zero prompts.
            pendingFoundReply = nil
            consumeInstallIntent()
            userInitiatedInstall = false
            self.state = .downloading(progress: 0)
            reply(.install)
        } else if consumeInstallIntent() {
            // Fresh find answering the tap's re-check: proceed directly.
            // Consent (set alongside the intent in installAvailableUpdate)
            // carries through download → ready, still one tap.
            pendingFoundReply = nil
            self.state = .downloading(progress: 0)
            reply(.install)
        } else {
            // Fresh find with no parked tap: the live Update Now tap (its
            // reply was answered Install in installAvailableUpdate) lands
            // here only when the tap itself drove this find — installNow's
            // re-check path is the intent branch above. Park as available;
            // consent is already false here, so nothing auto-installs.
            pendingFoundReply = reply
            pendingInstallReply = nil
            userInitiatedInstall = false
            self.state = .available(version: version, notes: notes)
        }
    }

    /// Consumes the parked install intent, honoring it only for a manual
    /// find on the same user action. Returns true when an intent was parked.
    /// Called from driverShowFound branches (not from recordFound, which a
    /// background find also reaches): a background find must never observe
    /// or clear a user's pending tap.
    @discardableResult
    private func consumeInstallIntent() -> Bool {
        guard Self.shouldHonorInstallIntent(pendingIntent: pendingInstallIntent,
                                            isChecking: isChecking) else {
            pendingInstallIntent = false
            return false
        }
        pendingInstallIntent = false
        return true
    }

    /// Consumes the single-press consent exactly once (unit-tested via the
    /// pure gate below). True only when the CURRENT run's tap is still live
    /// AND this find belongs to a manual check: a background find with a
    /// stale flag parked can never ride it (the checker, not the flag,
    /// decides). Clears either way, so one tap installs at most once.
    private func consumeSinglePressConsent() -> Bool {
        defer { userInitiatedInstall = false }
        return Self.shouldConsumeSinglePressConsent(consent: userInitiatedInstall,
                                                    isChecking: isChecking)
    }

    /// Pure gate for the single-press consent (unit-tested). Consent +
    /// manual-check find = install at once; any other combination (no
    /// consent, or a background find) parks at readyToInstall instead.
    nonisolated static func shouldConsumeSinglePressConsent(consent: Bool, isChecking: Bool) -> Bool {
        consent && isChecking
    }

    /// Pure gate for the install-intent fallback in installAvailableUpdate
    /// (unit-tested). Parks the tap + re-checks only when no check is in
    /// flight and the updater can actually check.
    nonisolated static func shouldParkInstallIntent(isChecking: Bool, canCheck: Bool) -> Bool {
        !isChecking && canCheck
    }

    /// Pure gate for honoring the parked tap in driverShowFound branches
    /// (unit-tested). Only a manual find on the same user action consumes:
    /// a background find (isChecking false) must never observe or clear it,
    /// or a later tap could auto-install without asking.
    nonisolated static func shouldHonorInstallIntent(pendingIntent: Bool, isChecking: Bool) -> Bool {
        pendingIntent && isChecking
    }

    /// Pure staging rule (unit-tested): stage when detection runs or when
    /// auto-install needs the payload anyway.
    nonisolated static func shouldStageDownload(autoCheck: Bool, autoInstall: Bool) -> Bool {
        autoCheck || autoInstall
    }

    /// Shared found-update bookkeeping for every driverShowFound branch.
    /// Manual checks just update the row (the user is looking at About).
    /// Background finds also raise the unseen flag + ONE notification, so a
    /// dockless app the user never re-activates still surfaces the update
    /// (Sparkle gentle-reminders pattern: notify, never steal focus).
    /// Auto-install skips both: the install + relaunch is the surfacing.
    private func recordFound(version: String, notes: [String], infoURL: URL?, manual: Bool, infoOnly: Bool) {
        availableVersion = version
        availableNotes = notes
        availableInfoURL = infoURL
        isChecking = false
        lastCheckDate = Date()
        lastCheckFoundUpdate = true
        lastCheckVersion = version
        if Self.shouldRaiseUnseen(manual: manual, autoInstall: autoInstallUpdates, alreadyUnseen: hasUnseenUpdate) {
            hasUnseenUpdate = true
            AppNotifications.send(
                title: "Utilix \(version) is available",
                body: infoOnly ? "See what's new in Settings, About."
                    : "Open Settings, About to install, or use the menu-bar update button when it's ready.",
                category: .updates)
        }
        persistLastCheck(found: true, version: version, infoOnly: infoOnly, infoURL: infoURL)
        AppLog.append("update check finished found \(version)\(manual ? " manual" : "")")
        // A find resolves any background uncertainty: clear the attempt
        // record + reset the retry count (a later failure starts fresh).
        // Manual finds clear too (the row is the surfacing, not the suffix).
        let wasBackground = !manual
        recordBackgroundAttempt(outcome: nil, retryable: false)
        UpdateLog.snapshot("Background update check found \(version)\(infoOnly ? " (info-only)" : "")"
                           + (wasBackground ? "" : " (manual)"))
    }

    /// Pure gate for the unseen flag + notification (unit-tested).
    nonisolated static func shouldRaiseUnseen(manual: Bool, autoInstall: Bool, alreadyUnseen: Bool) -> Bool {
        !manual && !autoInstall && !alreadyUnseen
    }

    fileprivate func driverShowNotFound(error: NSError, acknowledgement: @escaping () -> Void) {
        pendingNotFoundAck = acknowledgement
        // Gentle-reminders contract: background finds-nothing stay silent.
        // Only a manual check surfaces "up to date" (sticky until the next
        // check replaces it). Background silence also never overwrites a
        // persisted found-update record (a staged update stays pending).
        //
        // Honesty rule (1.0.11 "up to date on 1.0.10" postmortem): an
        // error-bearing notFound is NOT a clean verdict. Sparkle routes
        // non-SUSparkleErrorDomain failures here when the feed could not be
        // trusted (stale CDN edge, captive portal, proxy), and stamping
        // those as .upToDate tells the user a lie that sticks until the
        // 12h schedule refires. Genuine SUNoUpdateError (code 1001,
        // SUErrors.h — verified against the vendored Sparkle 2.9.6 source:
        // SPUUIBasedUpdateDriver routes ONLY error.code == SUNoUpdateError
        // here; everything else goes to showUpdaterError) keeps the quiet
        // up-to-date path; everything else surfaces the failed row with
        // Retry. SULastCheckTime advanced either way, so the About
        // "Last checked" line stays truthful.
        //
        // Background observability (1.0.16-miss postmortem): a background
        // attempt that lands here previously vanished without a trace
        // (isChecking false skips the whole block — no log, no record, no
        // retry). Now every background attempt records date + outcome class
        // to UserDefaults (About subtitle suffix), logs to the updates
        // channel, and error-bearing ones arm the capped self-retry. The
        // About ROW still never changes on background attempts (silence
        // kept), and a manual tap still owns isChecking/rows/Retry.
        let manual = isChecking
        let genuine = Self.isGenuineNoUpdate(error)
        logNotFound(error: error, manual: manual, genuine: genuine)
        if manual {
            isChecking = false
            userInitiatedInstall = false
            if genuine {
                pendingInstallIntent = false
                lastCheckDate = Date()
                lastCheckFoundUpdate = false
                lastCheckVersion = nil
                // A clean recheck keeps a live Updated confirmation (see
                // upToDateState): Check Again must not destroy the
                // "Updated to X · Installed" row it was tapped from.
                state = Self.upToDateState(preserving: state,
                                           runningVersion: UtilixVersion.short)
                persistLastCheck(found: false, version: nil, infoOnly: false, infoURL: nil)
            } else {
                // Don't touch lastCheckDate: the failed row keeps showing
                // the previous honest check, not this untrusted one. The
                // tap's re-check failed too, so the intent dies here and
                // Retry starts a fresh user action.
                pendingInstallIntent = false
                state = .failed(message: Self.friendlyError(error))
            }
        } else {
            // Background: record + maybe retry, never touch rows/flags.
            // A genuine no-update resets the retry count (healthy engine);
            // an error-bearing one counts toward the cap.
            let outcome = Self.backgroundOutcome(found: false, genuineNoUpdate: genuine)
            recordBackgroundAttempt(outcome: outcome.record, retryable: outcome.retryable)
        }
        ackNotFound()
    }

    /// One-line outcome log for every notFound (the silent path's trace).
    /// Manual taps already surface via rows; background attempts only here.
    private func logNotFound(error: NSError, manual: Bool, genuine: Bool) {
        let origin = manual ? "manual" : "background"
        if genuine {
            UpdateLog.snapshot("Update check (\(origin)): no update found (SUNoUpdateError)")
            AppLog.append("update check (\(origin)) no-update")
        } else {
            UpdateLog.snapshot("Update check (\(origin)) inconclusive: \(error.domain) \(error.code) — \(Self.friendlyError(error))")
            AppLog.append("update check (\(origin)) inconclusive \(error.domain) \(error.code)")
        }
    }

    /// Pure verdict classifier (unit-tested). Only SUNoUpdateError from the
    /// Sparkle domain means "feed read fine, nothing newer". Any other
    /// domain/code means the check itself is suspect (network, parse, CDN),
    /// and About must say so instead of claiming up-to-date.
    nonisolated static func isGenuineNoUpdate(_ error: NSError) -> Bool {
        error.domain == "SUSparkleErrorDomain" && error.code == 1001
    }

    /// Clean-recheck landing state (unit-tested): a genuine nothing-new
    /// result keeps a live Updated confirmation instead of destroying it.
    /// Tapping Check Again on the "Updated to X · Installed" row and
    /// landing on a barer "You're up to date" row read as broken (the
    /// confirmation vanished for checking). Fresh installs and idle rows
    /// still land in plain .upToDate — nothing installed, nothing claimed.
    /// Version-gated: only the RUNNING version's confirmation survives (a
    /// stale .updated for any other version decays normally).
    nonisolated static func upToDateState(preserving state: State,
                                          runningVersion: String) -> State {
        if case .updated(let version) = state, version == runningVersion {
            return state
        }
        return .upToDate
    }

    /// True when the update row already surfaces `runningVersion`'s notes
    /// (unit-tested): About's "What's new" card hides then, so the tab
    /// never shows two ⓘ popovers for the same release notes (strict
    /// single-ⓘ: the card owns current-version notes, rows own pending
    /// versions via inline links, the updated row owns its own ⓘ).
    nonisolated static func updatedRowCoversNotes(state: State,
                                                  runningVersion: String) -> Bool {
        if case .updated(let version) = state {
            return version == runningVersion
        }
        return false
    }

    fileprivate func driverShowError(_ error: NSError, acknowledgement: @escaping () -> Void) {
        pendingErrorAck = acknowledgement
        // Manual vs background split (same contract as driverShowNotFound):
        // manual taps own the failed row + Retry; background attempts only
        // record + arm the retry (a background hard error must never paint
        // a failed row over a calm About, and must never disturb a staged
        // readyToInstall session or a live user run). Log either way: the
        // updates channel is the background path's only trace.
        let manual = isChecking
        if manual {
            pendingInstallIntent = false
            userInitiatedInstall = false
            isChecking = false
            dismissParkedReplies(silently: true)
            state = .failed(message: Self.friendlyError(error))
            UpdateLog.snapshot("Update check (manual) failed: \(error.domain) \(error.code) — \(Self.friendlyError(error))")
            AppLog.append("update check manual failed \(error.domain) \(error.code)")
        } else {
            UpdateLog.snapshot("Update check (background) failed: \(error.domain) \(error.code) — \(Self.friendlyError(error))")
            AppLog.append("update check background failed \(error.domain) \(error.code)")
            recordBackgroundAttempt(outcome: "failed", retryable: true)
        }
        ackError()
    }

    fileprivate func driverDownloadInitiated(cancellation: @escaping () -> Void) {
        pendingDownloadCancellation = cancellation
        downloadExpectedBytes = 0
        downloadReceivedBytes = 0
        if case .downloading = state {} else { state = .downloading(progress: 0) }
    }

    fileprivate func driverDownloadExpectedLength(_ length: UInt64) {
        downloadExpectedBytes = length
    }

    fileprivate func driverDownloadData(length: UInt64) {
        downloadReceivedBytes += length
        guard downloadExpectedBytes > 0 else { return }
        let progress = min(1, Double(downloadReceivedBytes) / Double(downloadExpectedBytes))
        state = .downloading(progress: progress)
    }

    fileprivate func driverDownloadDidStartExtracting() {
        state = .extracting
    }

    fileprivate func driverExtractionProgress(_ progress: Double) {
        // Extraction bar stays indeterminate in About ("Verifying…");
        // the value is intentionally not rendered.
        if case .extracting = state {} else { state = .extracting }
    }

    fileprivate func driverShowReadyToInstall(reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if autoInstallUpdates {
            consumeInstallIntent()
            state = .installing
            reply(.install)
        } else if consumeSinglePressConsent() {
            // The tap that started this run is still live: install at once,
            // no second Install Now press. Consumed once, never re-fires.
            pendingFoundReply = nil
            pendingInstallReply = nil
            isChecking = false
            state = .installing
            reply(.install)
        } else if consumeInstallIntent() {
            // The tap's re-check staged and is now ready: install at once,
            // the user already asked for exactly this.
            pendingFoundReply = nil
            pendingInstallReply = nil
            isChecking = false
            state = .installing
            reply(.install)
        } else {
            // Background-staged payload, user never tapped: park at the row
            // with Install Now (the only place Install Now ever appears).
            pendingFoundReply = nil
            pendingInstallReply = reply
            isChecking = false
            let version = availableVersion ?? ""
            state = .readyToInstall(version: version)
        }
    }

    fileprivate func driverShowInstalling(terminated: Bool, retry: @escaping () -> Void) {
        // A UI-driver install now owns the engine (manual tap or resumed
        // session): any stashed silent block is stale — drop it so a later
        // poll can't fire a second install underneath this one. Our own
        // silent invoke already nil'd the session, so this only fires for
        // paths we don't own.
        cancelPendingAutoInstall(reason: "UI-driver install took over")
        state = .installing
    }

    fileprivate func driverShowInstalled(relaunched: Bool, acknowledgement: @escaping () -> Void) {
        // Rarely reached (installer usually outlives us); acknowledge and
        // let the post-relaunch verify path own the confirmation. Single
        // press fully delivered: consent dies here, never carried past.
        acknowledgement()
        isChecking = false
        userInitiatedInstall = false
        if let version = availableVersion {
            state = .updated(version: version)
        } else {
            state = .idle
        }
    }

    fileprivate func driverDismissInstallation() {
        dismissParkedReplies(silently: true)
        pendingDownloadCancellation = nil
        pendingInstallIntent = false
        userInitiatedInstall = false
        // A dismiss after a terminal or parked state is a no-op (don't
        // clobber updated/failed/available/infoAvailable/upToDate rows);
        // otherwise settle back to idle, the schedule or the next manual
        // check resumes.
        switch state {
        case .updated, .failed, .available, .infoAvailable, .readyToInstall, .upToDate: break
        default:
            isChecking = false
            state = .idle
        }
    }

    // MARK: - Helpers

    private func ackNotFound() {
        pendingNotFoundAck?()
        pendingNotFoundAck = nil
    }

    private func ackError() {
        pendingErrorAck?()
        pendingErrorAck = nil
    }

    /// Resolve held choice replies without driving the engine (used when an
    /// error supersedes them or a retry starts fresh).
    private func dismissParkedReplies(silently: Bool = false) {
        _ = silently
        if let reply = pendingFoundReply {
            pendingFoundReply = nil
            reply(.dismiss)
        }
        if let reply = pendingInstallReply {
            pendingInstallReply = nil
            reply(.dismiss)
        }
        pendingDownloadCancellation = nil
    }

    /// Feed `<description>` HTML → plain bullets. Drops the `## What's new`
    /// header, unescapes entities, caps at 4 (About shows notes behind the
    /// info icon; the full page is one click away). Pure + unit-tested.
    nonisolated static func notes(fromHTML html: String?) -> [String] {
        guard var html, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        html = html.replacingOccurrences(of: "<br>", with: "\n")
            .replacingOccurrences(of: "<br/>", with: "\n")
            .replacingOccurrences(of: "<br />", with: "\n")
            .replacingOccurrences(of: "</p>", with: "\n")
            .replacingOccurrences(of: "</li>", with: "\n")
        // Strip remaining tags without regex (linear, no catastrophic input).
        var plain = ""
        plain.reserveCapacity(html.count)
        var inTag = false
        for ch in html {
            if ch == "<" { inTag = true; continue }
            if ch == ">" { inTag = false; continue }
            if !inTag { plain.append(ch) }
        }
        let lines = plain.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).removingHTMLEntities }
            .filter { !$0.isEmpty }
            .filter { !$0.hasPrefix("##") && !$0.hasPrefix("#") }
            .map { $0.hasPrefix("- ") ? String($0.dropFirst(2)) : $0 }
            .filter { !$0.isEmpty }
        return Array(lines.prefix(4))
    }

    /// Feed item → display notes. Prefers the item's embedded description;
    /// falls back to the hand-written per-version bullets (offline-safe),
    /// then the feature tour (never empty when an update exists).
    static func notes(from item: SUAppcastItem) -> [String] {
        let feed = notes(fromHTML: item.itemDescription)
        if !feed.isEmpty { return feed }
        let version = item.displayVersionString.isEmpty ? item.versionString : item.displayVersionString
        let handwritten = WhatsNew.items(for: version).map(\.text)
        if !handwritten.isEmpty { return Array(handwritten.prefix(4)) }
        return Array(WhatsNew.featureTour.map(\.text).prefix(4))
    }

    /// Sparkle errors carry alert-ready strings, but About needs one quiet
    /// line (no modal copy like "would you like to try again?").
    nonisolated static func friendlyError(_ error: NSError) -> String {
        let code = (error.domain as NSString).isEqual(to: "SUSparkleErrorDomain")
            ? error.code : -1
        _ = code
        if error.domain == NSURLErrorDomain {
            return "Couldn't reach the update server. Check your connection and try again."
        }
        let detail = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if detail.isEmpty || detail == "The operation couldn’t be completed." {
            return "The update check failed. Try again in a bit."
        }
        return detail.count > 140 ? String(detail.prefix(137)).trimmingCharacters(in: .whitespaces) + "…" : detail
    }
}

// MARK: - SPUUpdaterDelegate (pre-install snapshot + silent-install hooks)

extension UpdateCenter: SPUUpdaterDelegate {
    /// Phase A of UpdateSafety: Sparkle calls this immediately before
    /// installing a downloaded update (main thread). Records the version we
    /// are updating FROM (one-shot post-update Updated confirmation) + posts
    /// the snapshot request (whose handler parks WebKit first — stop loads
    /// so in-flight cookie/storage writes settle before the bundle is
    /// swapped — then flushes and snapshots). Never blocks install, a
    /// snapshot/park failure must not veto the update.
    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        UserDefaults.standard.set(UtilixVersion.short, forKey: Self.installedFromVersionKey)
        UpdateSafetySnapshotRequest.post()
    }

    /// Silent auto-install takeover (Sparkle 2.x sanctioned immediate path).
    /// The automatic driver calls this on the main thread after it has
    /// silently downloaded + prepared an update: returning YES takes over
    /// (install + relaunch via the block, no UI), returning NO leaves
    /// Sparkle's scheduler managing (install on next quit).
    ///
    /// Sources (named per repo rules): Omi (BasedHardware/omi,
    /// UpdaterViewModel.swift — invoke-now-or-defer-on-activity, return
    /// YES); Resonant (tohmsc/resonant-community — stash block, return
    /// YES, invoke from a restart action); Sparkle #2130 (maintainer: the
    /// block only works when returning YES; NO == not implementing);
    /// Sparkle #2820 (silent path and user-driver path are orthogonal).
    ///
    /// Behavior:
    /// - autoInstall OFF or non-real bundle → NO (unchanged: install on
    ///   next quit). This is the default path and the dev/test path.
    /// - autoInstall ON + idle → YES + invoke after a short grace (flush
    ///   first: the debounced in-memory state must hit disk; willInstallUpdate
    ///   still snapshots at install time, but the flush closes the debounce
    ///   window the snapshot reads).
    /// - autoInstall ON + busy (typing live / user install in flight) →
    ///   YES + stash the block, poll for idle, invoke on first idle, cap
    ///   forces invoke anyway. YES stalls future cycles, so the cap is a
    ///   must-invoke guarantee, never an indefinite hold.
    /// No notification: the relaunch IS the surfacing (same rule as the
    /// UI-driver auto-install path; the Updated row confirms post-relaunch).
    nonisolated func updater(_ updater: SPUUpdater,
                             willInstallUpdateOnQuit item: SUAppcastItem,
                             immediateInstallationBlock installNow: @escaping () -> Void) -> Bool {
        let version = item.displayVersionString.isEmpty ? item.versionString : item.displayVersionString
        // Forced ON (no stored keys): a real bundle always takes over the
        // silent install. Dev/test bundles still decline (isRealBundle).
        let takeOver = Self.shouldTakeOverSilentInstall(autoInstall: true,
                                                        isRealBundle: Self.isRealAppBundle())
        guard takeOver else {
            UpdateLog.snapshot("Silent update \(version) staged, install on next quit (auto-install off or non-release bundle)")
            return false
        }
        Task { @MainActor in
            UpdateCenter.shared.takeOverSilentInstall(version: version, installNow: installNow)
        }
        return true
    }
}

/// Busy source for the silent auto-install idle gate. AppDelegate conforms
/// (it owns Utilities → autoTypingManager); UpdateCenter must not retain
/// Utilities (the UpdateSafety snapshot bus exists for exactly this
/// decoupling). Absent (tests) reads idle.
protocol AutoInstallBusySource: AnyObject {
    var isAutoTypingLive: Bool { get }
}

// MARK: - Silent auto-install takeover internals (UpdateCenter)

extension UpdateCenter {

    /// Takeover entry (main actor): idle → invoke after grace; busy →
    /// stash + poll. Exactly one pending session: a second staging while
    /// one is pending replaces the block (same payload generation wins).
    private func takeOverSilentInstall(version: String, installNow: @escaping () -> Void) {
        cancelAutoInstallDefer()
        pendingAutoInstall = PendingAutoInstall(version: version,
                                                installNow: installNow,
                                                deferredAt: Date())
        if let reason = Self.autoInstallBusyReason(isTyping: Self.isAutoTypingLive(),
                                                   userInstallInFlight: isUserInstallInFlight()) {
            UpdateLog.snapshot("Silent update \(version) staged with auto-install on, deferred (\(reason)), will install when idle")
            state = .readyToInstall(version: version)
            armAutoInstallDeferPoll()
        } else {
            UpdateLog.snapshot("Silent update \(version) staged with auto-install on, installing in \(Int(Self.autoInstallGraceDelay))s")
            state = .installing
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.autoInstallGraceDelay) { [weak self] in
                self?.invokePendingAutoInstall(reason: "grace elapsed")
            }
        }
    }

    /// True while a user-driven install/download owns the engine (manual
    /// Update/Install Now tap, or the UI-driver auto-install branches).
    /// A silent takeover must never fire underneath one (double-install).
    private func isUserInstallInFlight() -> Bool {
        if case .installing = state { return true }
        if case .downloading = state { return true }
        return pendingFoundReply != nil || pendingInstallReply != nil
    }

    /// Live auto-typing read, injected seam for tests (production reads the
    /// manager; tests set the override). Plain static var (NOT nonisolated:
    /// mutable statics can't be nonisolated; tests run single-threaded).
    static var autoTypingLiveOverride: Bool? = nil
    private static func isAutoTypingLive() -> Bool {
        if let override = autoTypingLiveOverride { return override }
        return MainActor.assumeIsolated {
            UpdateCenter.shared.autoTypingLiveFromApp()
        }
    }

    /// Production live-typing read. NotificationCenter-free: AppDelegate owns
    /// Utilities, UpdateCenter must not retain it (snapshot bus exists for
    /// exactly this decoupling). Resolved via the delegate chain at call
    /// time; absent delegate (tests) reads false.
    private func autoTypingLiveFromApp() -> Bool {
        (NSApp.delegate as? AutoInstallBusySource)?.isAutoTypingLive ?? false
    }

    /// Polls for idle while deferred (replaces, never stacks). Each tick:
    /// idle → invoke; cap reached → invoke anyway (must-invoke guarantee).
    private func armAutoInstallDeferPoll() {
        cancelAutoInstallDefer()
        autoInstallDeferTimer = Timer.scheduledTimer(withTimeInterval: Self.autoInstallDeferPollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let pending = self.pendingAutoInstall, !pending.invoked else {
                    self?.cancelAutoInstallDefer()
                    return
                }
                let waited = Date().timeIntervalSince(pending.deferredAt)
                if waited >= Self.autoInstallDeferMaxWait {
                    self.invokePendingAutoInstall(reason: "max wait reached")
                    return
                }
                if Self.autoInstallBusyReason(isTyping: Self.isAutoTypingLive(),
                                              userInstallInFlight: self.isUserInstallInFlight()) == nil {
                    self.invokePendingAutoInstall(reason: "idle")
                }
            }
        }
    }

    private func cancelAutoInstallDefer() {
        autoInstallDeferTimer?.invalidate()
        autoInstallDeferTimer = nil
    }

    /// Drops a pending silent takeover WITHOUT invoking (user walked away
    /// via Dismiss, or a UI-driver install took over). The stashed Sparkle
    /// block dies with us: the staged payload stays on disk and the next
    /// quit installs it (default Sparkle contract for untaken blocks), the
    /// next launch re-stages a fresh session. Never touches rows: callers
    /// own their state transitions.
    private func cancelPendingAutoInstall(reason: String) {
        guard pendingAutoInstall != nil else { return }
        let version = pendingAutoInstall?.version ?? ""
        pendingAutoInstall = nil
        cancelAutoInstallDefer()
        UpdateLog.snapshot("Silent auto-install \(version.isEmpty ? "session" : version) dropped (\(reason)), staged payload installs on next quit")
    }

    /// Single invoke funnel: flush, clear timers/session FIRST (re-entrant:
    /// the block terminates us; a termination-cancel retry re-enters via
    /// Sparkle 2.3+ multi-invoke, which re-stages through this same funnel),
    /// then hand to Sparkle (install + relaunch, no UI).
    private func invokePendingAutoInstall(reason: String) {
        guard var pending = pendingAutoInstall, !pending.invoked else { return }
        pending.invoked = true
        pendingAutoInstall = pending
        cancelAutoInstallDefer()
        cancelBackgroundRetry()
        UpdateLog.snapshot("Auto-installing silent update \(pending.version) (\(reason)), relaunching")
        UpdateSafetySnapshotRequest.post()
        state = .installing
        pending.installNow()
        pendingAutoInstall = nil
    }
}

// MARK: - Custom user driver (About owns presentation)

/// `SPUUserDriver` that renders nothing: every callback forwards into
/// `UpdateCenter` state on the main actor. No windows, no alerts, no
/// sheets, Settings → About is the only surface.
///
/// Acknowledgement contract (strict, an unanswered callback stalls the
/// engine): every method either answers Sparkle immediately or stashes the
/// continuation in the center, which resolves exactly one per callback.
private final class AboutUserDriver: NSObject, SPUUserDriver {
    private weak var center: UpdateCenter?

    init(center: UpdateCenter) {
        self.center = center
    }

    private func onMain(_ work: @escaping (UpdateCenter) -> Void) {
        guard let center else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { work(center) }
        } else {
            DispatchQueue.main.async { work(center) }
        }
    }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        onMain { $0.driverShowPermissionRequest(reply: reply) }
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        // Note: the ObjC selector is `showUserInitiatedUpdateCheckWithCancellation:`;
        // Swift imports it as below. Cancellation is parked for parity.
        onMain { $0.driverShowChecking(cancellation: cancellation) }
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        onMain { $0.driverShowFound(item: appcastItem, state: state, reply: reply) }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        // Embedded descriptions need no fetch; linked notes open via the
        // About "Release Notes" link instead. Nothing to render.
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {
        // Silent by design, notes are enhancement, not state.
    }

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        onMain { $0.driverShowNotFound(error: error as NSError, acknowledgement: acknowledgement) }
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        onMain { $0.driverShowError(error as NSError, acknowledgement: acknowledgement) }
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        onMain { $0.driverDownloadInitiated(cancellation: cancellation) }
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        onMain { $0.driverDownloadExpectedLength(expectedContentLength) }
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        onMain { $0.driverDownloadData(length: length) }
    }

    func showDownloadDidStartExtractingUpdate() {
        onMain { $0.driverDownloadDidStartExtracting() }
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        onMain { $0.driverExtractionProgress(progress) }
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        onMain { $0.driverShowReadyToInstall(reply: reply) }
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication retry: @escaping () -> Void) {
        onMain { $0.driverShowInstalling(terminated: applicationTerminated, retry: retry) }
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        onMain { $0.driverShowInstalled(relaunched: relaunched, acknowledgement: acknowledgement) }
    }

    func dismissUpdateInstallation() {
        onMain { $0.driverDismissInstallation() }
    }
}

// MARK: - HTML entity decoding (no WebKit, no regex)

private extension String {
    var removingHTMLEntities: String {
        var s = self
        for (entity, char) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'"] {
            s = s.replacingOccurrences(of: entity, with: char)
        }
        // Numeric entities (&#123;), small linear scan.
        var out = ""
        out.reserveCapacity(s.count)
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", s[i...].hasPrefix("&#") {
                if let semi = s[i...].firstIndex(of: ";") {
                    let body = String(s[s.index(i, offsetBy: 2)..<semi])
                    if let code = Int(body), let scalar = UnicodeScalar(code) {
                        out.append(Character(scalar))
                        i = s.index(after: semi)
                        continue
                    }
                }
            }
            out.append(s[i])
            i = s.index(after: i)
        }
        return out
    }
}
