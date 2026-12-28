import Foundation
import SwiftUI
#if DEBUG
@testable import UtilixCore

// Settings → Utilities, rendered for real.
//
// The restructure moved every utility's settings into a page of its own
// (audit/12-settings-restructure.md). Unit tests can prove the routing and the
// ordering rules, but not that a page actually builds: a section that renders
// nothing, or a page whose body throws on a nil store, would only show up when
// someone opened Settings. So this hosts the real views offscreen and measures
// them — the trick the recorder's tests already use.
func runUtilityPageRenderTests() {

    /// Settings' content width. No forced height: an empty page has to measure
    /// empty for these checks to mean anything.
    let width: CGFloat = 520

    func measured(_ view: some View) -> NSSize {
        let host = NSHostingView(rootView: view.frame(width: width))
        host.frame = NSRect(x: 0, y: 0, width: width, height: 10)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    T.run("the utilities grid lays out") {
        let utilities = Utilities()
        let fitted = measured(UtilitiesTab(utilities: utilities))
        T.expect(fitted.width > 0 && fitted.height > 0,
                 "the grid laid out empty (\(fitted))")
    }

    T.run("every utility page lays out, on and off") {
        let utilities = Utilities()
        for section in UtilitySection.allCases {
            // Both states: a page that only works while its utility is on is a
            // page half the users meet in the other state.
            let on = measured(UtilityDetailPage(section: section, utilities: utilities))
            T.expect(on.width > 0 && on.height > 0,
                     "\(section) page laid out empty while on (\(on))")
            utilities.toggleUtility(section)
            let off = measured(UtilityDetailPage(section: section, utilities: utilities))
            T.expect(off.width > 0 && off.height > 0,
                     "\(section) page laid out empty while off (\(off))")
            utilities.toggleUtility(section)
        }
    }

    T.run("the pages that own settings really carry them") {
        // A cheap honesty check on the content move: the eight pages whose
        // settings used to sit stacked under the grid must be taller than a
        // utility that has no settings of its own.
        let utilities = Utilities()
        let bare = measured(UtilityDetailPage(section: .emoji, utilities: utilities)).height
        T.expect(bare > 0, "the baseline page measured nothing")
        for section in [UtilitySection.screenshot, .clipboardHistory, .pomodoro,
                        .calendar, .windowSnap, .tempNote, .snippets, .edgeGlow] {
            let fitted = measured(UtilityDetailPage(section: section, utilities: utilities)).height
            T.expect(fitted > bare,
                     "\(section)'s page carries no more than a utility with no settings")
        }
    }

    T.run("the live-pane hand-off lays out at both text scales") {
        let utilities = Utilities()
        for scale in [CGFloat(1), CGFloat(utilsScale(utilities))] {
            let fitted = measured(UtilitySettingsLink(section: .screenshot,
                                                      utilities: utilities,
                                                      scale: scale))
            T.expect(fitted.width > 0 && fitted.height > 0,
                     "the settings link laid out empty at scale \(scale)")
        }
    }
}

/// The text scale the appearance tab can set, clamped the same way the popover
/// reads it, so the hand-off is measured at both ends of the range.
private func utilsScale(_ utilities: Utilities) -> Double {
    max(1, Double(utilities.textScaleFactor))
}
#endif
