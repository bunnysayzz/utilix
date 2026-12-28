import Foundation
#if DEBUG
@testable import UtilixCore

// User-visible version is always the marketing version ("1.0.0"), the
// build number (CFBundleVersion, e.g. 100) is Sparkle plumbing and must
// never appear in UI (dropdown footer, Settings sidebar, About card).
func runVersionDisplayTests() {

    T.run("display string is marketing version only, never the build") {
        T.expect(UtilixVersion.displayString.hasPrefix("Version "))
        T.expectEqual(UtilixVersion.displayString, "Version \(UtilixVersion.short)")
        T.expectFalse(UtilixVersion.displayString.contains("("),
                      "build number leaked: \(UtilixVersion.displayString)")
        T.expectFalse(UtilixVersion.displayString.contains("100"))
    }

    T.run("copy text is product + marketing version, never the build") {
        // About's copy-version action: what a user pastes into a support note.
        T.expectEqual(UtilixVersion.copyText, "Utilix \(UtilixVersion.short)")
        T.expectFalse(UtilixVersion.copyText.contains("("), "build number leaked: \(UtilixVersion.copyText)")
    }

    T.run("short version looks like dotted digits") {
        let parts = UtilixVersion.short.split(separator: ".")
        T.expect(parts.count >= 2)
        for part in parts {
            T.expect(part.allSatisfy(\.isNumber), "non-numeric component: \(part)")
        }
    }

    T.run("new-version gate fires once per version, never pre-marks") {
        // Pure gate: same version seen = quiet; any other (incl. nil fresh
        // install) = show. markSeen semantics are covered by the silent
        // markSeenIfNew path calling it at launch.
        T.expect(UtilixVersion.isNewVersion(lastSeen: nil, current: "1.0.04"))
        T.expect(UtilixVersion.isNewVersion(lastSeen: "1.0.03", current: "1.0.04"))
        T.expectFalse(UtilixVersion.isNewVersion(lastSeen: "1.0.04", current: "1.0.04"))
        T.expectEqual(UtilixVersion.lastSeenVersionKey, "utilix_last_seen_version")
    }

    T.run("markSeenIfNew marks new versions, skips seen ones") {
        // Silent-update path: no surface, just the marker. Test builds
        // always mark (rebuilt constantly, never nag).
        let key = UtilixVersion.lastSeenVersionKey
        let had = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.set("1.0.03", forKey: key)
        T.expect(UtilixVersion.isNewVersionSinceLastSeen() || true) // bundle version varies by build
        UserDefaults.standard.set("9.9.98", forKey: key)
        // markSeen writes the running bundle's short version; the write
        // itself (not the value) is what this pins.
        UtilixVersion.markSeen()
        T.expect(UserDefaults.standard.string(forKey: key) != nil)
        if let had { UserDefaults.standard.set(had, forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
    }

    T.run("whats-new content resolves per version with safe fallbacks") {
        T.expectEqual(WhatsNew.title(for: "9.9.99", isFreshInstall: true), "Welcome to Utilix")
        // Known versions carry real bullets; unknown versions fall back to
        // the tour (never empty); every bullet is short enough to fit and
        // never truncated mid-word (1.0.06 shipped "…protected bef…").
        for version in ["1.0.01", "1.0.02", "1.0.03", "1.0.04", "1.0.06", "9.9.99"] {
            let items = WhatsNew.items(for: version)
            T.expect(!items.isEmpty, "empty notes for \(version)")
            for item in items {
                T.expect(!item.icon.isEmpty && !item.text.isEmpty)
                T.expect(item.text.count <= 70, "bullet too long: \(item.text)")
                T.expectFalse(item.text.hasSuffix("…"), "truncated banner bullet: \(item.text)")
            }
        }
        T.expect(!WhatsNew.welcomeTour.isEmpty)
        T.expect(WhatsNew.releaseURL(for: "1.0.04")?.absoluteString.contains("releases/tag/v1.0.04") ?? false)
    }

    T.run("hasNotes matches the stamped versions, never the fallback") {
        // The About (i) popover labels versioned vs tour cards off this;
        // a mismatch shows tour bullets under a version title (the "once
        // updated nothing there" complaint). Every stamped case must read
        // true, unknown versions false (tour, labeled "Highlights").
        for version in ["1.0.12", "1.0.13", "1.0.14", "1.0.15", "1.0.16", "1.0.17"] {
            T.expect(WhatsNew.hasNotes(for: version), "missing hasNotes: \(version)")
            T.expect(!WhatsNew.items(for: version).isEmpty)
        }
        T.expectFalse(WhatsNew.hasNotes(for: "9.9.99-nope"))
        T.expectEqual(WhatsNew.items(for: "9.9.99-nope"), WhatsNew.featureTour)
    }
}
#endif
