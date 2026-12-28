import Foundation
#if DEBUG
@testable import UtilixCore

func runDragAllowTests() {
    T.run("every kind names two manual steps honestly") {
        for kind in [DragAllowKind.accessibility, .fullDiskAccess, .screenRecording] {
            let copy = DragAllowCopy(kind: kind)
            T.expect(copy.headline.contains("toggle ON"), "\(kind) names the toggle step")
            T.expect(copy.headline.contains("Drag"), "\(kind) names the drag step")
            T.expect(copy.settingsURLString.hasPrefix("x-apple.systempreferences:"),
                      "\(kind) deep-links Settings")
        }
    }

    T.run("deep links route to distinct panes") {
        let urls = [DragAllowKind.accessibility, .fullDiskAccess, .screenRecording]
            .map { DragAllowCopy(kind: $0).settingsURLString }
        T.expectEqual(Set(urls).count, 3, "one pane per kind")
        T.expect(urls[0].contains("Privacy_Accessibility"))
        T.expect(urls[1].contains("Privacy_AllFiles"))
        T.expect(urls[2].contains("Privacy_ScreenCapture"))
    }

    T.run("footnotes disclose known traps") {
        // Locked list (AX) and settle beat (Screen Recording) are called out;
        // FDA names the +-fallback. No silent-failure copy ships.
        T.expect(DragAllowCopy(kind: .accessibility).footnote.contains("🔒"))
        T.expect(DragAllowCopy(kind: .screenRecording).footnote.contains("beat"))
        T.expect(DragAllowCopy(kind: .fullDiskAccess).footnote.contains("+"))
    }
}
#endif
