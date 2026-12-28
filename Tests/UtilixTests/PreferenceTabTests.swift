import Foundation
import ServiceManagement
#if DEBUG
@testable import UtilixCore

// Settings tab routing: deep links address tabs by raw index, so the indices
// are a contract (AI "Add Key…" banner → 5, default → 0). The selection itself
// lives on Utilities (not @State in the hosted view) so setSelectedTab drives
// the visible content instead of a dead struct copy.
func runPreferenceTabTests() {

    T.run("deep-link tab indices never change") {
        T.expectEqual(PreferenceTab.general.rawValue, 0)
        T.expectEqual(PreferenceTab.aiSettings.rawValue, 5)
        // About is appended LAST so existing indices never shift.
        T.expectEqual(PreferenceTab.about.rawValue, 8)
        T.expectEqual(PreferenceTab.allCases.count, 9)
    }

    T.run("unknown tab index falls back to General") {
        T.expectEqual(PreferenceTab(rawValue: 99) ?? .general, .general)
    }

    T.run("sidebar groups cover every tab once, About last, no duplicate doors") {
        // The regroup (App / Surfaces / Features / System) is layout only:
        // raw values stay the deep-link contract, so the groups must be a
        // lossless partition of the tabs the sidebar actually lists, with About
        // anchoring the end. Desktop Switch is the one exception: its controls
        // moved inside its utility page (audit/12-settings-restructure.md), so
        // it is deliberately absent from the sidebar and must not appear twice.
        let flat = PreferenceTab.groupedTabs.flatMap { $0 }
        T.expectEqual(flat.count, Set(flat).count, "no tab may be listed twice")
        // Two tabs are deliberately absent: Desktop Switch (its controls live
        // inside its utility page, audit/12) and Shortcuts, deleted by audit/14
        // because a key belongs on the page that owns it. Both keep their raw
        // values and route somewhere real.
        T.expectEqual(Set(flat),
                      Set(PreferenceTab.allCases).subtracting([.desktopSwitch, .shortcuts]))
        T.expectFalse(flat.contains(.desktopSwitch))
        T.expectFalse(flat.contains(.shortcuts))
        T.expectEqual(PreferenceTab.groupedTabs.last?.last, .about)
        T.expectEqual(PreferenceTab.groupedTabs.first?.first, .general)
    }

    T.run("the retired Shortcuts deep link lands on General") {
        // Raw 3 is a published deep link (and two LaunchSmoke call sites use
        // it). The tab is gone; the index must still land somewhere real.
        T.expectEqual(PreferenceTab.shortcuts.routedTab, .general)
        T.expectEqual(PreferenceTab.general.routedTab, nil)
        T.expectEqual(PreferenceTab.shortcuts.rawValue, 3, "the deep-link contract cannot move")
    }

    T.run("the Desktop Switch deep link still resolves, into its utility page") {
        // Raw 6 is a published deep link. The pane is gone from the sidebar but
        // the index must keep working: it routes to Utilities with the Desktop
        // Switch utility page open.
        T.expectEqual(PreferenceTab(rawValue: 6), .desktopSwitch)
        T.expectEqual(PreferenceTab.desktopSwitch.routedUtilityDetail, .edgeGlow)
        // Every other tab keeps its own pane, so it routes nowhere.
        for tab in PreferenceTab.allCases where tab != .desktopSwitch {
            T.expectNil(tab.routedUtilityDetail, "\(tab) must not redirect")
        }
    }

    T.run("settings size clamps into the visible frame") {
        // The singleton is resizable up to 980×900, which covers a 13" Air
        // edge-to-edge ("opens fullscreen"). Every summon re-fits, never
        // grows: fitting sizes pass through, oversized axes clamp.
        T.expectEqual(PreferencesWindow.clampedSize(
            current: NSSize(width: 700, height: 600),
            visible: NSSize(width: 1280, height: 832)),
            NSSize(width: 700, height: 600))
        T.expectEqual(PreferencesWindow.clampedSize(
            current: NSSize(width: 980, height: 900),
            visible: NSSize(width: 1280, height: 832)),
            NSSize(width: 980, height: 832))
        T.expectEqual(PreferencesWindow.clampedSize(
            current: NSSize(width: 1400, height: 1000),
            visible: NSSize(width: 1280, height: 832)),
            NSSize(width: 1280, height: 832))
    }

    T.run("selection defaults to General and is settable") {
        let utilities = Utilities()
        T.expectEqual(utilities.selectedPreferenceTab, .general)
        utilities.selectedPreferenceTab = .aiSettings
        T.expectEqual(utilities.selectedPreferenceTab, .aiSettings)
    }

    T.run("Escape leaves a utility page before it closes Settings") {
        // One level deep, the first Escape must not take the window away.
        T.expectEqual(PreferencesWindow.escapeOutcome(hasOpenUtility: true), .backToGrid)
        T.expectEqual(PreferencesWindow.escapeOutcome(hasOpenUtility: false), .close)
    }

    T.run("a utility page is never what a re-summoned Settings opens on") {
        // The window is a singleton that is only ordered out, so the route is
        // cleared when it goes away: reopen = the on/off grid (owner's rule).
        let utilities = Utilities()
        T.expectNil(utilities.selectedUtilityDetail, "starts on the grid")
        utilities.selectedUtilityDetail = .screenshot
        T.expectEqual(utilities.selectedUtilityDetail, .screenshot)
        utilities.selectedUtilityDetail = nil
        T.expectNil(utilities.selectedUtilityDetail, "and folds away cleanly")
    }

    T.run("login force-register: fresh real installs only, never test builds") {
        // First install, real build, not yet enabled → attempt.
        T.expect(LaunchAtLoginManager.shouldForceRegister(
            isFreshInstall: true, isTestBuild: false, status: .notRegistered))
        T.expect(LaunchAtLoginManager.shouldForceRegister(
            isFreshInstall: true, isTestBuild: false, status: .requiresApproval))
        // Test builds must never pollute real login items.
        T.expectFalse(LaunchAtLoginManager.shouldForceRegister(
            isFreshInstall: true, isTestBuild: true, status: .notRegistered))
        // Already enabled → nothing to do.
        T.expectFalse(LaunchAtLoginManager.shouldForceRegister(
            isFreshInstall: true, isTestBuild: false, status: .enabled))
        // Existing installs get the badge nag, not a force attempt.
        T.expectFalse(LaunchAtLoginManager.shouldForceRegister(
            isFreshInstall: false, isTestBuild: false, status: .notRegistered))
    }
}
#endif
