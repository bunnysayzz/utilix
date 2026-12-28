import Foundation
#if DEBUG
@testable import UtilixCore

func runSendChainTests() {
    T.run("all five targets exist with display metadata") {
        T.expectEqual(SendTarget.allCases.count, 5)
        T.expectEqual(SendTarget.autoType.displayName, "Auto Type draft")
        T.expectEqual(SendTarget.translate.displayName, "Translate input")
        T.expectEqual(SendTarget.devTools.displayName, "DevTools input")
    }

    T.run("text/rtf accepted by every target") {
        for target in SendTarget.allCases {
            T.expect(target.accepts(.text), "accepts text: \(target.rawValue)")
            T.expect(target.accepts(.rtf), "accepts rtf: \(target.rawValue)")
        }
    }

    T.run("image/file hidden from all targets") {
        for target in SendTarget.allCases {
            T.expectFalse(target.accepts(.image))
            T.expectFalse(target.accepts(.file))
        }
    }

    T.run("OutputRouter rejects blank/oversize/unknown") {
        let known = SendTarget.allCases.map(\.rawValue)
        T.expect(OutputRouter.rejectionReason(text: "  ", targetID: "tempNote", knownTargets: known) != nil)
        T.expect(OutputRouter.rejectionReason(text: "ok", targetID: "nope", knownTargets: known) != nil)
        let big = String(repeating: "x", count: OutputRouter.maxChainBytes + 1)
        T.expect(OutputRouter.rejectionReason(text: big, targetID: "tempNote", knownTargets: known) != nil)
        T.expect(OutputRouter.rejectionReason(text: "ok", targetID: "tempNote", knownTargets: known) == nil)
    }

    T.run("OutputRouter eligibleTargets returns all for text") {
        let all = SendTarget.allCases.map(\.rawValue)
        T.expectEqual(Set(OutputRouter.eligibleTargets(for: .text, all: all)), Set(all))
    }

    T.run("draft targets are offered alongside note targets") {
        // B3: every text-like send surface must offer all five targets
        // (note/snippet write stores; autoType/translate/devTools write
        // shared drafts the panes consume on open + navigate). A surface
        // offering only note targets reintroduces the dead-end.
        let draftIDs: Set<String> = [.autoType, .translate, .devTools]
            .map { ($0 as SendTarget).rawValue }
            .reduce(into: Set<String>()) { $0.insert($1) }
        let eligible = Set(OutputRouter.eligibleTargets(
            for: .text, all: SendTarget.allCases.map(\.rawValue)))
        T.expect(draftIDs.isSubset(of: eligible), "draft targets missing: \(draftIDs.subtracting(eligible))")
    }

    T.run("receipt round-trips source and target") {
        let source = OutputSource(utilityID: "devtools", label: "DevTools")
        let receipt = OutputRouter.receipt(source: source, targetID: "tempNote", targetLabel: "Temp Note")
        T.expectEqual(receipt.source.utilityID, "devtools")
        T.expectEqual(receipt.targetID, "tempNote")
        T.expectEqual(receipt.targetLabel, "Temp Note")
    }
}
#endif
