import Foundation
#if DEBUG
@testable import UtilixCore

// Audit batch 1 regressions, clipboard and snippets.
//
// The clipboard pane had four copies of its row rule (display, arrow keys,
// Enter, delete) and three of them omitted the app and date filters, so with a
// filter active Enter copied a row the user could not see. Everything now goes
// through ClipFilter.rows, and these cases pin that it is one list.

func runClipboardPipelineTests() {
    let now = Date()
    let clips = [
        FilterableClip(text: "https://example.com/docs", payload: "text",
                       sourceApp: "com.apple.Safari", createdAt: now, isLink: true),
        FilterableClip(text: "secret note", payload: "text",
                       sourceApp: "com.example.editor", createdAt: now, isLink: false),
        FilterableClip(text: "shot.png", payload: "image",
                       sourceApp: "com.apple.Safari", createdAt: now),
    ]

    T.run("row pipeline applies query, type, app and date together") {
        let rows = ClipFilter.rows(clips, query: "", type: .all,
                                   sourceApp: "com.apple.Safari",
                                   since: now.addingTimeInterval(-3600))
        T.expectEqual(rows.count, 2)
        T.expectEqual(rows.map(\.text).first, "https://example.com/docs")
    }

    T.run("the app filter is what the three inline copies used to drop") {
        // Same inputs through the type-only rule: two rows, in a different
        // order and set. That difference is the wrong-row bug.
        let pipeline = ClipFilter.rows(clips, query: "", type: .text,
                                       sourceApp: "com.example.editor", since: nil)
        let typeOnly = clips.filter { ClipTypeFilter.text.matches($0) }
        T.expectEqual(pipeline.count, 1)
        T.expectEqual(pipeline.first?.text, "secret note")
        T.expect(typeOnly.count != pipeline.count)
    }

    T.run("Links needs the detected kind, not the payload") {
        let links = ClipFilter.rows(clips, query: "", type: .links)
        T.expectEqual(links.count, 1)
        T.expectEqual(links.first?.text, "https://example.com/docs")
    }

    T.run("type filter maps payloads the way the chips claim") {
        T.expect(ClipTypeFilter.all.matches(clips[2]))
        T.expect(ClipTypeFilter.images.matches(clips[2]))
        T.expect(!ClipTypeFilter.images.matches(clips[0]))
        T.expect(ClipTypeFilter.files.matches(FilterableClip(text: "a.txt", payload: "file")))
        T.expect(ClipTypeFilter.text.matches(FilterableClip(text: "x", payload: "rtf")))
        T.expectEqual(ClipTypeFilter.allCases.count, 5)
    }

    T.run("order is preserved so the selected index stays honest") {
        let rows = ClipFilter.rows(clips, query: "", type: .all)
        T.expectEqual(rows.map(\.text), clips.map(\.text))
    }
}

// Snippets: the utility switch is the master switch for expansion (audit C2).
func runSnippetExpansionGateTests() {
    T.run("expansion runs only when utility, preference and permission agree") {
        T.expect(SnippetExpander.shouldRun(utilityEnabled: true, expansionEnabled: true, trusted: true))
        T.expect(!SnippetExpander.shouldRun(utilityEnabled: false, expansionEnabled: true, trusted: true))
        T.expect(!SnippetExpander.shouldRun(utilityEnabled: true, expansionEnabled: false, trusted: true))
        T.expect(!SnippetExpander.shouldRun(utilityEnabled: true, expansionEnabled: true, trusted: false))
    }
}

// Clipboard pause: a pause that cannot say when it ends, or that expires
// without republishing, is a privacy claim the app cannot back (audit C3).
func runClipboardPauseTests() {
    let now = Date()

    T.run("live recording has no pause label") {
        T.expect(ClipboardPause.label(until: nil, now: now) == nil)
        T.expect(ClipboardPause.remainingMinutes(until: now.addingTimeInterval(-1), now: now) == nil)
    }

    T.run("remaining minutes round up and never read zero") {
        T.expectEqual(ClipboardPause.remainingMinutes(until: now.addingTimeInterval(20), now: now), 1)
        T.expectEqual(ClipboardPause.remainingMinutes(until: now.addingTimeInterval(60 * 12), now: now), 12)
        // A deadline 12 min and 1 s away is still 13 whole minutes of pause.
        T.expectEqual(ClipboardPause.remainingMinutes(until: now.addingTimeInterval(60 * 12 + 1), now: now), 13)
    }

    T.run("label names the time left, singular at one minute") {
        T.expectEqual(ClipboardPause.label(until: now.addingTimeInterval(30), now: now),
                      "Paused · 1 min left")
        T.expectEqual(ClipboardPause.label(until: now.addingTimeInterval(60 * 15), now: now),
                      "Paused · 15 min left")
    }

    T.run("default pause is the duration every surface offers") {
        T.expectEqual(ClipboardPause.defaultMinutes, 15)
    }
}
#endif
