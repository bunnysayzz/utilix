import Foundation
#if DEBUG
@testable import UtilixCore

func runSnippetTokenTests() {
    let now = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14 22:13 UTC

    T.run("date/time/datetime expand to fixed shapes") {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let d = f.string(from: now)
        f.dateFormat = "HH:mm"
        let t = f.string(from: now)
        let out = SnippetTokenResolver.resolve(content: "{date} {time} {datetime}", clipboardText: nil, now: now)
        T.expectEqual(out, "\(d) \(t) \(d) \(t)")
        // Shape check independent of timezone.
        T.expect(out.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2} \d{4}-\d{2}-\d{2} \d{2}:\d{2}$"#, options: .regularExpression) != nil, "fixed shapes, got \(out)")
    }

    T.run("clipboard substitutes, empty stays empty") {
        T.expectEqual(
            SnippetTokenResolver.resolve(content: "Hi {clipboard}!", clipboardText: "Sam", now: now),
            "Hi Sam!"
        )
        T.expectEqual(
            SnippetTokenResolver.resolve(content: "Hi {clipboard}!", clipboardText: nil, now: now),
            "Hi !"
        )
    }

    T.run("nested clipboard content is never re-scanned") {
        let out = SnippetTokenResolver.resolve(content: "A {clipboard} B", clipboardText: "{date}", now: now)
        T.expectEqual(out, "A {date} B")
    }

    T.run("unknown tokens and lone braces stay verbatim") {
        T.expectEqual(
            SnippetTokenResolver.resolve(content: "if (x) {foo();}", clipboardText: nil, now: now),
            "if (x) {foo();}"
        )
        T.expectEqual(
            SnippetTokenResolver.resolve(content: "100% {sure", clipboardText: nil, now: now),
            "100% {sure"
        )
    }

    T.run("double braces escape to literal") {
        T.expectEqual(
            SnippetTokenResolver.resolve(content: "{{date}}", clipboardText: nil, now: now),
            "{date}"
        )
    }

    T.run("first cursor wins as sentinel, extras dropped") {
        let out = SnippetTokenResolver.resolve(content: "a{cursor}b{cursor}c", clipboardText: nil, now: now)
        T.expectEqual(out, "a\(SnippetTokenResolver.cursorSentinel)bc")
    }

    T.run("clipboard fragment is capped") {
        let big = String(repeating: "x", count: SnippetTokenResolver.maxClipboardChars + 100)
        let out = SnippetTokenResolver.resolve(content: "{clipboard}", clipboardText: big, now: now)
        T.expectEqual(out.count, SnippetTokenResolver.maxClipboardChars)
    }

    T.run("plain text passes through untouched") {
        T.expectEqual(
            SnippetTokenResolver.resolve(content: "just text", clipboardText: "X", now: now),
            "just text"
        )
    }

    T.run("sentinel strip counts suffix across lines") {
        let m = SnippetTokenResolver.cursorSentinel
        // "ab|cd\nef" → 2 in-line + 2 next-line chars + 1 crossing = 5.
        let (lines, back) = AutoTypingManager.stripCursorSentinel(["ab\(m)cd", "ef"])
        T.expectEqual(lines, ["abcd", "ef"])
        T.expectEqual(back, 5)
    }

    T.run("sentinel strip with no marker is identity") {
        let (lines, back) = AutoTypingManager.stripCursorSentinel(["ab", "cd"])
        T.expectEqual(lines, ["ab", "cd"])
        T.expectEqual(back, 0)
    }

    T.run("sentinel at end needs no arrows") {
        let m = SnippetTokenResolver.cursorSentinel
        let (lines, back) = AutoTypingManager.stripCursorSentinel(["abc\(m)"])
        T.expectEqual(lines, ["abc"])
        T.expectEqual(back, 0)
    }
}
#endif
