import Foundation
#if DEBUG
@testable import UtilixCore

func runSendToTests() {
    T.run("text payload accepted everywhere in v1") {
        T.expect(SendTarget.tempNote.accepts(.text))
        T.expect(SendTarget.snippet.accepts(.text))
        T.expect(SendTarget.tempNote.accepts(.rtf))
        T.expect(SendTarget.snippet.accepts(.rtf))
    }

    T.run("image/file hidden from text-only targets") {
        T.expectFalse(SendTarget.tempNote.accepts(.image))
        T.expectFalse(SendTarget.snippet.accepts(.image))
        T.expectFalse(SendTarget.tempNote.accepts(.file))
        T.expectFalse(SendTarget.snippet.accepts(.file))
    }

    T.run("targets carry display metadata") {
        T.expectEqual(SendTarget.tempNote.displayName, "Temp Note")
        T.expectEqual(SendTarget.snippet.displayName, "New Snippet")
        T.expectEqual(SendTarget.allCases.count, 5)
    }
}
#endif
