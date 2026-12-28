import Foundation
#if DEBUG
@testable import UtilixCore

func runClipTransformTests() {
    T.run("case transforms") {
        T.expectEqual(ClipTransform.upper.apply("hello"), "HELLO")
        T.expectEqual(ClipTransform.lower.apply("HeLLo"), "hello")
        T.expectEqual(ClipTransform.titleCase.apply("hello world"), "Hello World")
    }

    T.run("trimCollapse removes blanks and edge space") {
        T.expectEqual(ClipTransform.trimCollapse.apply("  a  \n\n  b \n"), "a\nb")
        T.expect(ClipTransform.trimCollapse.apply("   \n  ") == nil)
    }

    T.run("url round-trip") {
        T.expectEqual(ClipTransform.urlDecode.apply("a%20b"), "a b")
        let enc = ClipTransform.urlEncode.apply("a b")
        T.expect(enc != nil && enc != "a b")
    }

    T.run("base64 decode valid, nil on garbage") {
        T.expectEqual(ClipTransform.base64Decode.apply("aGVsbG8="), "hello")
        T.expect(ClipTransform.base64Decode.apply("!!! not base64 !!!") == nil)
    }

    T.run("jsonPretty formats, nil on non-JSON") {
        let out = ClipTransform.jsonPretty.apply("{\"b\":2,\"a\":1}")
        T.expect(out != nil && out!.contains("\n"))
        T.expect(ClipTransform.jsonPretty.apply("just text") == nil)
    }

    T.run("variant resolver maps option key") {
        T.expect(PasteVariantResolver.confirmVariant(optionHeld: false) == .copyRich)
        T.expect(PasteVariantResolver.confirmVariant(optionHeld: true) == .pastePlain)
    }
}

func runClipFilterTests() {
    T.run("empty state names the filter, never lies about history") {
        let idle = ClipFilter.emptyState(query: "")
        T.expectEqual(idle.title, "Clipboard history is empty")
        let filtering = ClipFilter.emptyState(query: "clipboard")
        T.expectEqual(filtering.title, "No items match")
        T.expect(filtering.subtitle.contains("Clear"))
        let blank = ClipFilter.emptyState(query: "   ")
        T.expectEqual(blank.title, idle.title)
    }

    let now = Date()
    let clips = [
        FilterableClip(text: "deploy token abc", payload: "text", sourceApp: "com.example.a", createdAt: now),
        FilterableClip(text: "screenshot", payload: "image", sourceApp: "com.example.b", createdAt: now),
        FilterableClip(text: "notes.txt", payload: "file", sourceApp: "com.example.a", createdAt: now.addingTimeInterval(-86400 * 40)),
    ]

    T.run("empty criteria match all, order kept") {
        let out = ClipFilter.filter(clips, query: "")
        T.expectEqual(out.map(\.text), clips.map(\.text))
    }

    T.run("query is case-insensitive") {
        let out = ClipFilter.filter(clips, query: "TOKEN")
        T.expectEqual(out.count, 1)
    }

    T.run("payload set narrows") {
        let out = ClipFilter.filter(clips, query: "", payloads: ["image"])
        T.expectEqual(out.count, 1)
        T.expectEqual(out.first?.payload, "image")
    }

    T.run("sourceApp narrows") {
        let out = ClipFilter.filter(clips, query: "", sourceApp: "com.example.b")
        T.expectEqual(out.count, 1)
    }

    T.run("since drops old items") {
        let out = ClipFilter.filter(clips, query: "", since: now.addingTimeInterval(-86400 * 7))
        T.expectEqual(out.count, 2)
    }

    T.run("combined predicates AND") {
        let out = ClipFilter.filter(clips, query: "notes", payloads: ["text"])
        T.expect(out.isEmpty)
    }
}

func runClipAppendTests() {
    T.run("join uses blank-line separator") {
        T.expectEqual(ClipAppend.join(existing: "a", new: "b", cap: 1024), "a\n\nb")
    }

    T.run("empty existing keeps fresh only") {
        T.expectEqual(ClipAppend.join(existing: "", new: "b", cap: 1024), "b")
    }

    T.run("blank new rejected") {
        T.expect(ClipAppend.join(existing: "a", new: "  ", cap: 1024) == nil)
    }

    T.run("over-cap rejected, never truncated") {
        T.expect(ClipAppend.join(existing: "a", new: String(repeating: "x", count: 1024), cap: 16) == nil)
    }
}

func runSequentialQueueTests() {
    T.run("serves 0..n in order then exhausts") {
        var q = SequentialQueue()
        T.expectEqual(q.next(count: 3), 0)
        T.expectEqual(q.next(count: 3), 1)
        T.expectEqual(q.next(count: 3), 2)
        T.expect(q.next(count: 3) == nil)
        // After exhaustion the queue restarts from the top.
        T.expectEqual(q.next(count: 3), 0)
    }

    T.run("empty history yields nil") {
        var q = SequentialQueue()
        T.expect(q.next(count: 0) == nil)
    }

    T.run("count change resets to top") {
        var q = SequentialQueue()
        T.expectEqual(q.next(count: 3), 0)
        T.expectEqual(q.next(count: 4), 0)
    }

    T.run("expiry resets to top") {
        var q = SequentialQueue()
        T.expectEqual(q.next(count: 3), 0)
        let future = Date().addingTimeInterval(SequentialQueue.timeout + 1)
        T.expectEqual(q.next(count: 3, now: future), 0)
    }

    T.run("reset restarts") {
        var q = SequentialQueue()
        T.expectEqual(q.next(count: 2), 0)
        q.reset()
        T.expectEqual(q.next(count: 2), 0)
    }
}

// On-the-fly compression gate: animated never, small never, at-or-under
// the codec cap never (nothing to gain). Only big stills rewrite.
func runOnTheFlyCompressTests() {
    T.run("compress gate fires only for big stills") {
        T.expect(Utilities.shouldCompressOnCopy(originalBytes: 4_000_000, pointWidth: 3024,
                                                pointHeight: 1964, isAnimated: false))
        T.expectFalse(Utilities.shouldCompressOnCopy(originalBytes: 4_000_000, pointWidth: 3024,
                                                     pointHeight: 1964, isAnimated: true))
        T.expectFalse(Utilities.shouldCompressOnCopy(originalBytes: 50_000, pointWidth: 3024,
                                                     pointHeight: 1964, isAnimated: false))
        T.expectFalse(Utilities.shouldCompressOnCopy(originalBytes: 4_000_000, pointWidth: 800,
                                                     pointHeight: 600, isAnimated: false))
        T.expectFalse(Utilities.shouldCompressOnCopy(originalBytes: 199_999, pointWidth: 1601,
                                                     pointHeight: 100, isAnimated: false))
    }

    T.run("compress-on-copy defaults off, round-trips when set") {
        T.expectFalse(AppSettings().clipboard.compressOnCopy)
        T.expectFalse(AppSettings(legacyDict: [:]).clipboard.compressOnCopy)
        let on = AppSettings(legacyDict: ["utilix_clipboard_compress_on_copy": true])
        T.expect(on.clipboard.compressOnCopy)
        T.expectEqual(on.toLegacyDict()["utilix_clipboard_compress_on_copy"] as? Bool, true)
    }
}
#endif
