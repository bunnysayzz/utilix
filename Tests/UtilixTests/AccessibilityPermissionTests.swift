import Foundation
#if DEBUG
@testable import UtilixCore

// AccessibilityPermission: the single AX truth (no windows anywhere).
// Covers the pure derivation (granted/stale/fresh), the once-per-process
// prompt gate, the sticky-bit read/write contract, and the Settings URL.
// Live TCC is never touched here (unit tests must not pop system sheets).
func runAccessibilityPermissionTests() {

    T.run("trust states derive from live trust + sticky bit") {
        // Granted: trust is live, sticky bit irrelevant.
        T.expectEqual(AccessibilityPermission.TrustState.derive(isTrusted: true, hasGrantedBefore: false), .granted)
        T.expectEqual(AccessibilityPermission.TrustState.derive(isTrusted: true, hasGrantedBefore: true), .granted)
        // Stale: granted before (re-signed update → new CDHash), TCC lost it.
        T.expectEqual(AccessibilityPermission.TrustState.derive(isTrusted: false, hasGrantedBefore: true), .staleGrant)
        // Fresh: never granted, first-time user.
        T.expectEqual(AccessibilityPermission.TrustState.derive(isTrusted: false, hasGrantedBefore: false), .freshNeed)
    }

    T.run("prompt fires once, only when missing") {
        // Untrusted + never asked → prompt (the only true cell).
        T.expect(AccessibilityPermission.shouldPrompt(effectivelyTrusted: false, alreadyPrompted: false))
        // Trusted → never prompt (no nagging the granted, zot-sidekick rule).
        T.expectFalse(AccessibilityPermission.shouldPrompt(effectivelyTrusted: true, alreadyPrompted: false))
        T.expectFalse(AccessibilityPermission.shouldPrompt(effectivelyTrusted: true, alreadyPrompted: true))
        // Already asked this process → silent re-check only (no sheet spam
        // from rapid gated-feature use).
        T.expectFalse(AccessibilityPermission.shouldPrompt(effectivelyTrusted: false, alreadyPrompted: true))
    }

    T.run("sticky bit writes only on observed trust, reads default false") {
        // Isolated suite (never the standard defaults: the sticky bit is
        // user state, tests must not flip it).
        let suite = UserDefaults(suiteName: "utilix-test-ax-\(UUID().uuidString)")!
        T.expectFalse(AccessibilityPermission.hasGrantedBefore(defaults: suite))
        AccessibilityPermission.noteGrantedBefore(defaults: suite)
        T.expect(AccessibilityPermission.hasGrantedBefore(defaults: suite))
        suite.removePersistentDomain(forName: "utilix-test-ax")
    }

    T.run("settings URL deep-links the Accessibility pane") {
        T.expect(AccessibilityPermission.settingsURLString.hasPrefix("x-apple.systempreferences:"))
        T.expect(AccessibilityPermission.settingsURLString.contains("Privacy_Accessibility"))
    }

    T.run("badge shows formal grant; functional-only is a footnote, never green") {
        // The row must agree with the System Settings toggle: a working
        // functional fallback with TCC off must not paint Enabled.
        T.expectFalse(AccessibilityPermission.isFunctionalFallback(formallyTrusted: true, effectivelyTrusted: true))
        T.expect(AccessibilityPermission.isFunctionalFallback(formallyTrusted: false, effectivelyTrusted: true))
        T.expectFalse(AccessibilityPermission.isFunctionalFallback(formallyTrusted: false, effectivelyTrusted: false))
        T.expectFalse(AccessibilityPermission.isFunctionalFallback(formallyTrusted: true, effectivelyTrusted: false))
    }

    T.run("AX keys are registered Tier-3 (sticky bit survives reset)") {
        // The sticky bit outlives a settings reset (a reset must not
        // re-label a stale-grant user as fresh-need) but stays inside the
        // allowlist so the drift audit never flags engine keys.
        T.expect(PersistenceService.userDefaultsAllowlist.contains(AccessibilityPermission.grantedBeforeKey))
        T.expectFalse(PersistenceService.resettableEphemeralKeys.contains(AccessibilityPermission.grantedBeforeKey))
    }
}
#endif
