import AppKit
import ApplicationServices

// MARK: - Accessibility Permission (single truth, no windows)
//
// Replaces the "Welcome to Utilix" 3-step wizard and both AX modals (stale-
// grant refresh alert + "Permission Refreshed!" success alert). Pro Mac apps
// never gate launch on custom permission windows; the OS owns prompting and
// the app owns silent checks + inline status + deep links. Pattern sources
// (named per repo rules):
//   - halfFull (taresky/halffull, AccessibilityHelper.swift): fresh reads via
//     AXIsProcessTrustedWithOptions(nil) — plain AXIsProcessTrusted() returns
//     a STALE cache after the user flips the toggle while we run — one-shot
//     per-process system prompt via kAXTrustedCheckOptionPrompt, sticky
//     granted-before bit separating fresh-need from stale-grant.
//   - Clipy PR #614: three-step check kills spurious prompts on ad-hoc-signed
//     builds — formal trust w/o prompt, then a practical fallback
//     (AXUIElementCopyAttributeValue on the system-wide element: .success OR
//     .noValue both prove trust), prompt only when both fail.
//   - zot-sidekick 54addb8: prompt only when missing, never nag the granted.
//   - PrivateTranscriber (0Itsuki0, AccessibilityService.swift): single
//     Settings deep link, lazy request helper.
//
// Contract:
//   - Pure reads NEVER prompt (isTrusted / isFunctionallyTrusted).
//   - ensureTrustedPrompt() fires the OS sheet at most once per process, and
//     only when effectively untrusted. Launch never calls it; gated features
//     call it lazily on first real use.
//   - No timers, no modals, no restarts owned here. Grants apply live; views
//     re-read on appear / didBecomeActive.
enum AccessibilityPermission {

    /// Sticky bit: separates a never-granted install (freshNeed) from a
    /// lost-grant-after-update (staleGrant). Set the first time trust is
    /// observed; never cleared by us (reset-permissions.sh is the support
    /// path for true wipes). Registered Tier-3 in PersistenceService.
    nonisolated static let grantedBeforeKey = "utilix_ax_granted_before"

    /// The three states the app reacts to. Settings rows and gated-feature
    /// refusal paths key off this; nobody re-derives the rule.
    enum TrustState: Equatable {
        /// AX trust is live.
        case granted
        /// Trusted before, TCC lost it (typical after a re-signed update
        /// gives the app a new CDHash). Inline row says toggle OFF/ON.
        case staleGrant
        /// Never granted — first-time user, limited app.
        case freshNeed

        /// Pure derivation (unit-tested).
        static func derive(isTrusted: Bool, hasGrantedBefore: Bool) -> TrustState {
            if isTrusted { return .granted }
            return hasGrantedBefore ? .staleGrant : .freshNeed
        }
    }

    /// Fresh silent check — never prompts. Uses WithOptions(nil) so it talks
    /// to tccd instead of returning the cached AXIsProcessTrusted() value
    /// (the classic "I granted it but the app still says no" bug).
    nonisolated static func isTrusted() -> Bool {
        AXIsProcessTrustedWithOptions(nil)
    }

    /// Practical fallback (Clipy #614): on ad-hoc-signed builds the formal
    /// check can read false while the API actually works. A-copy on the
    /// system-wide element returning .success (an app has focus) or .noValue
    /// (no focus, but the call was ACCEPTED) both prove trust. Any real
    /// error (.failure family) means untrusted.
    nonisolated static func isFunctionallyTrusted() -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            systemWide, kAXFocusedUIElementAttribute as CFString, &value)
        return result == .success || result == .noValue
    }

    /// Effective trust: formal OR functional. The single predicate gated
    /// features check (snippet expansion, window snap, global hotkeys).
    nonisolated static func isEffectivelyTrusted() -> Bool {
        isTrusted() || isFunctionallyTrusted()
    }

    /// Process-local guard: the OS sheet appears at most once per process.
    /// After the first attempt later calls only re-check silently, so rapid
    /// gated-feature use never re-pops the sheet. Internal (not private) so
    /// tests can reset it; production never resets.
    static var didRequestPromptThisProcess = false
    static func resetPromptGuardForTests() {
        didRequestPromptThisProcess = false
    }

    /// Pure gate for the prompt (unit-tested): prompt only when effectively
    /// untrusted AND this process hasn't asked yet.
    nonisolated static func shouldPrompt(effectivelyTrusted: Bool,
                                         alreadyPrompted: Bool) -> Bool {
        !effectivelyTrusted && !alreadyPrompted
    }

    /// Row-badge rule (unit-tested): the Permissions badge shows the formal
    /// TCC grant; features gate on effective trust. A functional-only grant
    /// (API works, toggle OFF) surfaces as a footnote, never a green badge
    /// that contradicts System Settings.
    nonisolated static func isFunctionalFallback(formallyTrusted: Bool,
                                                 effectivelyTrusted: Bool) -> Bool {
        effectivelyTrusted && !formallyTrusted
    }

    /// Prompting check — shows the system "would like to control this
    /// computer" sheet at most once per process, only when missing. Returns
    /// the post-call trust value. Call lazily from gated features, never at
    /// launch.
    @discardableResult
    static func ensureTrustedPrompt() -> Bool {
        if isEffectivelyTrusted() {
            noteGrantedBefore()
            return true
        }
        guard shouldPrompt(effectivelyTrusted: false,
                           alreadyPrompted: didRequestPromptThisProcess) else {
            return isEffectivelyTrusted()
        }
        didRequestPromptThisProcess = true
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let trusted = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if trusted { noteGrantedBefore() }
        return trusted
    }

    /// Read live trust, maintain the sticky bit, return the derived state.
    /// The single call Settings rows use — nobody re-derives the rule.
    @discardableResult
    static func refreshTrustState() -> TrustState {
        let trusted = isEffectivelyTrusted()
        if trusted { noteGrantedBefore() }
        return TrustState.derive(isTrusted: trusted, hasGrantedBefore: hasGrantedBefore())
    }

    /// Sticky-bit read (UserDefaults; false on fresh installs).
    nonisolated static func hasGrantedBefore(
        defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: grantedBeforeKey)
    }

    /// Sticky-bit write. Called only when trust is observed live, never
    /// speculatively (a prompt attempt is not a grant).
    nonisolated static func noteGrantedBefore(
        defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: grantedBeforeKey)
    }

    /// Deep-link target (pure, unit-tested): System Settings → Privacy &
    /// Security → Accessibility.
    nonisolated static var settingsURLString: String {
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    }

    /// Opens the Accessibility pane. Call synchronously from the user action
    /// (button/Menu row); no trigger pokes needed — the AX row exists as
    /// soon as the app has ever checked trust.
    static func openSettings() {
        if let url = URL(string: settingsURLString) {
            NSWorkspace.shared.open(url)
        }
    }
}
