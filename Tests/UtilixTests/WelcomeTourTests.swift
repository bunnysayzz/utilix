import Foundation
#if DEBUG
@testable import UtilixCore

// Welcome tour: first-run gate, skip/finish marker, page order.
// Live TCC and windows are never touched here.
func runWelcomeTourTests() {

    T.run("tour shows once, then never again") {
        let name = "utilix-test-tour-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        defer { suite.removePersistentDomain(forName: name) }

        // Fresh install: show.
        T.expect(WelcomeTourGate.shouldShow(isTestBuild: false,
                                            defaults: suite))
        // Test builds never show, even fresh.
        T.expectFalse(WelcomeTourGate.shouldShow(isTestBuild: true,
                                                 defaults: suite))
        // Skip and Finish both land on markSeen: after it, silent.
        WelcomeTourGate.markSeen(defaults: suite)
        T.expectFalse(WelcomeTourGate.shouldShow(isTestBuild: false,
                                                 defaults: suite))
        // Marking again is harmless.
        WelcomeTourGate.markSeen(defaults: suite)
        T.expectFalse(WelcomeTourGate.shouldShow(isTestBuild: false,
                                                 defaults: suite))
    }

    T.run("tour marker survives a settings reset") {
        // The reset clears resettableEphemeralKeys only. The tour
        // marker is a one-time install marker and must not be there,
        // or Reset Settings would bring the tour back.
        T.expectFalse(PersistenceService.resettableEphemeralKeys
            .contains(WelcomeTourGate.seenKey))
        T.expectFalse(PersistenceService.retiredKeys
            .contains(WelcomeTourGate.seenKey))
    }

    T.run("tour pages run welcome to done, copy present") {
        T.expectEqual(WelcomeTourPage.allCases,
                      [.welcome, .paste, .capture, .permissions, .done])
        for page in WelcomeTourPage.allCases {
            T.expectFalse(page.title.isEmpty)
            T.expectFalse(page.body.isEmpty)
            T.expectFalse(page.icon.isEmpty)
        }
        // Permissions page names both grants and says neither is forced.
        T.expect(WelcomeTourPage.permissions.body.contains("Accessibility"))
        T.expect(WelcomeTourPage.permissions.body.contains("Screen Recording"))
    }
}
#endif
