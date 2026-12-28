import Foundation
#if DEBUG
@testable import UtilixCore

// UpdateCenter: the single update engine + state. Pure parts only, no live
// Sparkle in tests (the driver needs a real bundle + feed). Covers:
// notes HTML parsing, error copy, state equality, and the About tab index.
func runUpdateCenterTests() {

    T.run("feed notes parse to plain bullets, header dropped, capped") {
        let html = "## What's new in 1.0.08<br/>\n<br/>\n- First thing<br/>\n- Second &amp; third<br/>\n- Fourth<br/>\n- Fifth<br/>\n- Sixth"
        let notes = UpdateCenter.notes(fromHTML: html)
        T.expectEqual(notes.count, 4)
        T.expectEqual(notes[0], "First thing")
        T.expectEqual(notes[1], "Second & third")
        T.expectFalse(notes.contains { $0.hasPrefix("#") })
    }

    T.run("feed notes handle entities, tags, and empties") {
        T.expectEqual(UpdateCenter.notes(fromHTML: nil), [])
        T.expectEqual(UpdateCenter.notes(fromHTML: "   "), [])
        T.expectEqual(UpdateCenter.notes(fromHTML: "<p>Hi &lt;there&gt;</p>"), ["Hi <there>"])
        T.expectEqual(UpdateCenter.notes(fromHTML: "No bullets, just prose"), ["No bullets, just prose"])
    }

    T.run("update errors read plainly, never empty") {
        let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet,
                              userInfo: [NSLocalizedDescriptionKey: "The operation couldn’t be completed."])
        T.expect(UpdateCenter.friendlyError(offline).contains("update server"))
        let blank = NSError(domain: "X", code: 1, userInfo: [NSLocalizedDescriptionKey: ""])
        T.expectFalse(UpdateCenter.friendlyError(blank).isEmpty)
        let long = NSError(domain: "X", code: 1, userInfo: [NSLocalizedDescriptionKey: String(repeating: "x", count: 200)])
        T.expect(UpdateCenter.friendlyError(long).count <= 140)
    }

    T.run("update states compare by value for About rendering") {
        T.expectEqual(UpdateCenter.State.idle, UpdateCenter.State.idle)
        T.expectEqual(UpdateCenter.State.downloading(progress: 0.5), UpdateCenter.State.downloading(progress: 0.5))
        T.expect(UpdateCenter.State.available(version: "1.0.08", notes: []) != UpdateCenter.State.upToDate)
    }

    T.run("diagnostics last-check line reads the result, never empty") {        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let when = date.formatted(date: .omitted, time: .shortened)
        T.expectEqual(UpdateCenter.lastCheckSummaryLine(lastCheckDate: date, foundUpdate: false, version: nil),
                      "checked \(when), nothing new")
        T.expectEqual(UpdateCenter.lastCheckSummaryLine(lastCheckDate: date, foundUpdate: true, version: "1.0.25"),
                      "checked \(when), found 1.0.25")
        // Found without a version still reads honestly (never "found ").
        T.expectEqual(UpdateCenter.lastCheckSummaryLine(lastCheckDate: date, foundUpdate: true, version: nil),
                      "checked \(when), nothing new")
        T.expectNil(UpdateCenter.lastCheckSummaryLine(lastCheckDate: nil, foundUpdate: false, version: nil))
    }

    T.run("About tab index is pinned last, existing indices untouched") {
        T.expectEqual(PreferenceTab.about.rawValue, 8)
        T.expectEqual(PreferenceTab.general.rawValue, 0)
        T.expectEqual(PreferenceTab.aiSettings.rawValue, 5)
    }

    T.run("retired opt-out keys are cleared, forced ON for everyone") {
        // No toggles exist anymore: even a years-old stored OFF must die
        // at launch (user decision: nobody can disable updates).
        let suite = UserDefaults(suiteName: "UtilixTestForcedUpdates")!
        suite.removePersistentDomain(forName: "UtilixTestForcedUpdates")
        defer { suite.removePersistentDomain(forName: "UtilixTestForcedUpdates") }
        suite.set(false, forKey: UpdateCenter.autoCheckKey)
        suite.set(false, forKey: UpdateCenter.autoInstallKey)
        UpdateCenter.clearForcedUpdateKeys(defaults: suite)
        T.expectNil(suite.object(forKey: UpdateCenter.autoCheckKey))
        T.expectNil(suite.object(forKey: UpdateCenter.autoInstallKey))
        // Idempotent: clearing absent keys is a safe no-op.
        UpdateCenter.clearForcedUpdateKeys(defaults: suite)
        T.expectNil(suite.object(forKey: UpdateCenter.autoInstallKey))
    }

    T.run("staging rule: stage whenever detection runs") {
        // Silent staging is what makes the popover one-click button
        // possible (it only shows for a fully staged payload). Install
        // still always needs the explicit tap; staging never installs.
        T.expect(UpdateCenter.shouldStageDownload(autoCheck: true, autoInstall: false))
        T.expect(UpdateCenter.shouldStageDownload(autoCheck: true, autoInstall: true))
        T.expect(UpdateCenter.shouldStageDownload(autoCheck: false, autoInstall: true))
        T.expectFalse(UpdateCenter.shouldStageDownload(autoCheck: false, autoInstall: false))
    }

    T.run("unseen flag rises only for background finds") {
        // Manual check: user is looking at About, no badge/notification.
        T.expectFalse(UpdateCenter.shouldRaiseUnseen(manual: true, autoInstall: false, alreadyUnseen: false))
        // Auto-install: the relaunch is the surfacing, no reminder needed.
        T.expectFalse(UpdateCenter.shouldRaiseUnseen(manual: false, autoInstall: true, alreadyUnseen: false))
        // One notification max: already-unseen stays quiet.
        T.expectFalse(UpdateCenter.shouldRaiseUnseen(manual: false, autoInstall: false, alreadyUnseen: true))
        // The real case: background find, nothing pending → surface once.
        T.expect(UpdateCenter.shouldRaiseUnseen(manual: false, autoInstall: false, alreadyUnseen: false))
    }

    T.run("only SUNoUpdateError counts as up to date") {
        // 1.0.11 postmortem: an error-bearing notFound (stale CDN, captive
        // portal, proxy) must surface Retry, never a sticky "up to date".
        let genuine = NSError(domain: "SUSparkleErrorDomain", code: 1001,
                              userInfo: [NSLocalizedDescriptionKey: "You’re up to date!"])
        T.expect(UpdateCenter.isGenuineNoUpdate(genuine))
        let network = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
                              userInfo: [NSLocalizedDescriptionKey: "The request timed out."])
        T.expectFalse(UpdateCenter.isGenuineNoUpdate(network))
        let otherSparkle = NSError(domain: "SUSparkleErrorDomain", code: 1000,
                                   userInfo: [NSLocalizedDescriptionKey: "Something else."])
        T.expectFalse(UpdateCenter.isGenuineNoUpdate(otherSparkle))
    }

    T.run("restored-row tap re-checks instead of no-op'ing") {
        // B1: continuations don't survive relaunch, so Update Now on a
        // restored row parks the tap + re-checks. Only when idle and able:
        // never stacks a second check, never parks an orphan intent.
        T.expect(UpdateCenter.shouldParkInstallIntent(isChecking: false, canCheck: true))
        T.expectFalse(UpdateCenter.shouldParkInstallIntent(isChecking: true, canCheck: true))
        T.expectFalse(UpdateCenter.shouldParkInstallIntent(isChecking: false, canCheck: false))
        T.expectFalse(UpdateCenter.shouldParkInstallIntent(isChecking: true, canCheck: false))
    }

    T.run("only the tap's own manual find honors the intent") {
        // The parked tap proceeds on its own manual find; a background find
        // must never observe or clear it (or a later tap could auto-install
        // without asking).
        T.expect(UpdateCenter.shouldHonorInstallIntent(pendingIntent: true, isChecking: true))
        T.expectFalse(UpdateCenter.shouldHonorInstallIntent(pendingIntent: true, isChecking: false))
        T.expectFalse(UpdateCenter.shouldHonorInstallIntent(pendingIntent: false, isChecking: true))
        T.expectFalse(UpdateCenter.shouldHonorInstallIntent(pendingIntent: false, isChecking: false))
    }

    T.run("cancel is a pure state gate") {
        // M1: cancelDownload answers the parked cancellation only while a
        // manual download is in flight; every other state is a no-op (in
        // particular readyToInstall, whose staged session must survive).
        T.expect(UpdateCenter.shouldCancelDownload(state: .downloading(progress: 0.3), hasCancellation: true))
        T.expectFalse(UpdateCenter.shouldCancelDownload(state: .downloading(progress: 0.3), hasCancellation: false))
        T.expectFalse(UpdateCenter.shouldCancelDownload(state: .readyToInstall(version: "1.0.12"), hasCancellation: true))
        T.expectFalse(UpdateCenter.shouldCancelDownload(state: .available(version: "1.0.12", notes: []), hasCancellation: true))
        T.expectFalse(UpdateCenter.shouldCancelDownload(state: .idle, hasCancellation: true))
        T.expectFalse(UpdateCenter.shouldCancelDownload(state: .failed(message: "x"), hasCancellation: true))
    }

    T.run("single-press consent: manual find installs, background parks") {
        // One Update Now tap must flow download → ready → install with no
        // second press; a background find with no consent must park at the
        // readyToInstall row (the only place Install Now ever appears).
        T.expect(UpdateCenter.shouldConsumeSinglePressConsent(consent: true, isChecking: true))
        T.expectFalse(UpdateCenter.shouldConsumeSinglePressConsent(consent: false, isChecking: true))
        T.expectFalse(UpdateCenter.shouldConsumeSinglePressConsent(consent: true, isChecking: false))
        T.expectFalse(UpdateCenter.shouldConsumeSinglePressConsent(consent: false, isChecking: false))
    }

    T.run("restored notes prefer hand-written bullets, never empty") {
        // Known versions name their highlights; unknown versions fall back
        // to the tour so the Updated row always has notes behind (i).
        let known = UpdateCenter.restoredNotes(for: "1.0.12")
        T.expect(!known.isEmpty)
        T.expect(known.count <= 4)
        T.expectEqual(UpdateCenter.restoredNotes(for: "9.9.99-nope"),
                      Array(WhatsNew.featureTour.map(\.text).prefix(4)))
    }

    T.run("background outcome: found clears, no-update records, error retries") {
        // The 1.0.16-miss classifier: a find leaves no attempt record (it
        // surfaces via unseen/notification/auto-install) and never retries;
        // a genuine SUNoUpdateError records "no-update" with no retry (the
        // engine is healthy, nothing to re-probe); anything else records
        // "failed" and is retryable.
        let found = UpdateCenter.backgroundOutcome(found: true, genuineNoUpdate: false)
        T.expectNil(found.record)
        T.expectFalse(found.retryable)
        let clean = UpdateCenter.backgroundOutcome(found: false, genuineNoUpdate: true)
        T.expectEqual(clean.record, "no-update")
        T.expectFalse(clean.retryable)
        let failed = UpdateCenter.backgroundOutcome(found: false, genuineNoUpdate: false)
        T.expectEqual(failed.record, "failed")
        T.expect(failed.retryable)
    }

    T.run("background retry: error-bearing only, capped, engine must be free") {
        // Retryable under the cap with a free engine: the only true cell.
        T.expect(UpdateCenter.shouldScheduleBackgroundRetry(retryable: true, attempts: 0, canCheck: true))
        T.expect(UpdateCenter.shouldScheduleBackgroundRetry(retryable: true, attempts: 2, canCheck: true))
        // At the cap: yield to the 12h schedule (no infinite backoff loop).
        T.expectFalse(UpdateCenter.shouldScheduleBackgroundRetry(retryable: true, attempts: 3, canCheck: true))
        T.expectFalse(UpdateCenter.shouldScheduleBackgroundRetry(retryable: true, attempts: 9, canCheck: true))
        // Genuine no-update never retries (healthy engine, nothing wrong).
        T.expectFalse(UpdateCenter.shouldScheduleBackgroundRetry(retryable: false, attempts: 0, canCheck: true))
        // Engine busy (session in flight / staged install running): never
        // stack a second check on top of Sparkle's session.
        T.expectFalse(UpdateCenter.shouldScheduleBackgroundRetry(retryable: true, attempts: 0, canCheck: false))
        // Cadence + cap sanity: a bounded escape hatch, not a poll loop.
        T.expect(UpdateCenter.backgroundRetryDelay >= 10 * 60 && UpdateCenter.backgroundRetryDelay <= 60 * 60)
        T.expectEqual(UpdateCenter.backgroundRetryMaxAttempts, 3)
    }

    T.run("background keys are registered Tier-3 (allowlist, survive reset)") {        // The attempt record outlives a settings reset (honesty, same rule
        // as the manual last-check row) but stays inside the allowlist so
        // the drift audit never flags engine keys.
        for key in [UpdateCenter.lastBackgroundAttemptDateKey,
                    UpdateCenter.lastBackgroundAttemptOutcomeKey,
                    UpdateCenter.backgroundRetryCountKey] {
            T.expect(PersistenceService.userDefaultsAllowlist.contains(key),
                      "allowlist misses: \(key)")
            T.expectFalse(PersistenceService.resettableEphemeralKeys.contains(key),
                          "resettable must NOT clear: \(key)")
        }
    }

    T.run("silent takeover: only auto-install ON + real bundle") {
        // The only YES cell: opt-in on + release bundle. Everything else
        // keeps Sparkle's install-on-next-quit (including dev/test builds,
        // which rebuild constantly — a self-relaunch would fight the dev).
        T.expect(UpdateCenter.shouldTakeOverSilentInstall(autoInstall: true, isRealBundle: true))
        T.expectFalse(UpdateCenter.shouldTakeOverSilentInstall(autoInstall: false, isRealBundle: true))
        T.expectFalse(UpdateCenter.shouldTakeOverSilentInstall(autoInstall: true, isRealBundle: false))
        T.expectFalse(UpdateCenter.shouldTakeOverSilentInstall(autoInstall: false, isRealBundle: false))
    }

    T.run("silent busy predicate: typing or user install blocks, nothing else") {
        // Idle: no reason (invoke now).
        T.expectNil(UpdateCenter.autoInstallBusyReason(isTyping: false, userInstallInFlight: false))
        // Typing live blocks (keystrokes landing in another app).
        T.expectEqual(UpdateCenter.autoInstallBusyReason(isTyping: true, userInstallInFlight: false),
                      "auto-typing run in flight")
        // A user-driven install already owning the engine blocks
        // (double-install). Typing wins the reason when both hold.
        T.expectEqual(UpdateCenter.autoInstallBusyReason(isTyping: false, userInstallInFlight: true),
                      "user-initiated install in flight")
        T.expectEqual(UpdateCenter.autoInstallBusyReason(isTyping: true, userInstallInFlight: true),
                      "auto-typing run in flight")
        // Palette open / pomodoro / popover deliberately absent: relaunch
        // restores them, and a broad busy list risks never installing.
        T.expect(UpdateCenter.shouldDeferAutoInstall(busyReason: "auto-typing run in flight"))
        T.expectFalse(UpdateCenter.shouldDeferAutoInstall(busyReason: nil))
    }

    T.run("silent takeover bounds: grace, poll, cap sane") {
        // Grace is a settle beat (seconds, not minutes); the poll is
        // infrequent (no spin); the cap guarantees must-invoke (a YES
        // without invoke stalls all future Sparkle cycles — the cap is
        // the backstop, bounded so it can't hold forever).
        T.expect(UpdateCenter.autoInstallGraceDelay >= 5 && UpdateCenter.autoInstallGraceDelay <= 60)
        T.expect(UpdateCenter.autoInstallDeferPollInterval >= 15 && UpdateCenter.autoInstallDeferPollInterval <= 120)
        T.expect(UpdateCenter.autoInstallDeferMaxWait >= 10 * 60 && UpdateCenter.autoInstallDeferMaxWait <= 60 * 60)
    }

    T.run("clean recheck keeps a live Updated confirmation") {
        // Check Again on "Updated to X · Installed" with nothing newer
        // must not destroy the confirmation (it read as broken). Only
        // the RUNNING version's row survives; everything else decays.
        let live = UpdateCenter.State.updated(version: "1.0.25")
        T.expectEqual(UpdateCenter.upToDateState(preserving: live, runningVersion: "1.0.25"), live)
        T.expectEqual(UpdateCenter.upToDateState(preserving: live, runningVersion: "1.0.26"),
                      UpdateCenter.State.upToDate, "stale confirmation decays")
        T.expectEqual(UpdateCenter.upToDateState(preserving: .idle, runningVersion: "1.0.25"),
                      UpdateCenter.State.upToDate)
        T.expectEqual(UpdateCenter.upToDateState(preserving: .upToDate, runningVersion: "1.0.25"),
                      UpdateCenter.State.upToDate)
        T.expectEqual(UpdateCenter.upToDateState(
            preserving: .available(version: "1.0.26", notes: []), runningVersion: "1.0.25"),
            UpdateCenter.State.upToDate, "pending rows never morph into confirmations")
    }

    T.run("updated row owns current notes, hiding the duplicate card") {
        // Strict single-ⓘ: the Updated row's popover and the "What's new"
        // card show the SAME version's notes — the card hides then.
        T.expect(UpdateCenter.updatedRowCoversNotes(state: .updated(version: "1.0.25"),
                                                    runningVersion: "1.0.25"))
        T.expectFalse(UpdateCenter.updatedRowCoversNotes(state: .updated(version: "1.0.24"),
                                                         runningVersion: "1.0.25"),
                      "mismatched versions never hide the card")
        for state in [UpdateCenter.State.idle, .upToDate,
                      .available(version: "1.0.26", notes: []),
                      .failed(message: "x")] as [UpdateCenter.State] {
            T.expectFalse(UpdateCenter.updatedRowCoversNotes(state: state, runningVersion: "1.0.25"),
                          "only the live updated row covers: \(state)")
        }
    }
}
#endif
