import Foundation
#if DEBUG
@testable import UtilixCore

func runOcrPostprocessTests() {
    T.run("default keeps breaks, de-hyphenates") {
        let out = OcrPostprocess.process("unin-\nvasive text\nsecond line")
        T.expectEqual(out, "uninvasive text\nsecond line")
    }

    T.run("spaced hyphen lists untouched") {
        let out = OcrPostprocess.process("a - \n b")
        T.expect(out.contains("-"))
    }

    T.run("strip mode folds all breaks") {
        let out = OcrPostprocess.process("a\nb\nc", options: .init(keepLineBreaks: false))
        T.expectEqual(out, "a b c")
    }

    T.run("stitch keeps paragraphs, folds singles") {
        let out = OcrPostprocess.process("a\nb\n\nc", options: .init(stitchParagraphs: true))
        T.expectEqual(out, "a b\n\nc")
    }

    T.run("CRLF normalized") {
        let out = OcrPostprocess.process("a\r\nb")
        T.expectEqual(out, "a\nb")
    }

    T.run("blank-heavy output tidied, never blank-gated here") {
        let out = OcrPostprocess.process("  a   b  \n\n\nc  ")
        T.expectEqual(out, "a b\n\nc")
    }
}

func runSnippetFillInTests() {
    T.run("choice defaults to first, honors valid pick") {
        T.expectEqual(
            SnippetTokenResolver.resolve(content: "{choice:a|b|c}", clipboardText: nil), "a")
        T.expectEqual(
            SnippetTokenResolver.resolve(content: "{choice:a|b|c}", clipboardText: nil,
                                         values: ["choice": "c"]), "c")
        T.expectEqual(
            SnippetTokenResolver.resolve(content: "{choice:a|b|c}", clipboardText: nil,
                                         values: ["choice": "z"]), "a")
    }

    T.run("fill uses answer or default") {
        T.expectEqual(
            SnippetTokenResolver.resolve(content: "Hi {fill:name=there}", clipboardText: nil),
            "Hi there")
        T.expectEqual(
            SnippetTokenResolver.resolve(content: "Hi {fill:name=there}", clipboardText: nil,
                                         values: ["name": "Ada"]), "Hi Ada")
    }

    T.run("if branches on answered value") {
        T.expectEqual(
            SnippetTokenResolver.resolve(content: "{if:x?yes:no}", clipboardText: nil), "no")
        T.expectEqual(
            SnippetTokenResolver.resolve(content: "{if:x?yes:no}", clipboardText: nil,
                                         values: ["x": "1"]), "yes")
        T.expectEqual(
            SnippetTokenResolver.resolve(content: "{if:x?only}", clipboardText: nil,
                                         values: ["x": "1"]), "only")
    }

    T.run("random shape + uuid shape") {
        let r = SnippetTokenResolver.resolve(content: "{random:4}", clipboardText: nil)
        T.expect(r.count == 4 && r.allSatisfy(\.isNumber))
        let u = SnippetTokenResolver.resolve(content: "{uuid}", clipboardText: nil)
        T.expectEqual(u.count, 36)
    }

    T.run("unknown tokens stay verbatim, escapes intact") {
        T.expectEqual(
            SnippetTokenResolver.resolve(content: "{foo} {{date}}", clipboardText: nil),
            "{foo} {date}")
    }

    T.run("old tokens unchanged (default values param)") {
        let out = SnippetTokenResolver.resolve(content: "{date} {cursor}", clipboardText: nil)
        T.expect(out.contains("\u{E000}"))
    }
}

func runSnippetTriggerTests() {
    T.run("alias splitting") {
        T.expectEqual(SnippetExpansionMatcher.splitAliases(";;em, ;;email ,"), [";;em", ";;email"])
        T.expect(SnippetExpansionMatcher.splitAliases(" , ").isEmpty)
    }

    T.run("multi-alias matches any, longest backspace") {
        T.expect(SnippetExpansionMatcher.matchesAny(buffer: "go ;;em", abbreviationField: ";;em, ;;email"))
        T.expect(SnippetExpansionMatcher.matchesAny(buffer: "go ;;email", abbreviationField: ";;em, ;;email"))
        T.expectEqual(
            SnippetExpansionMatcher.matchedLength(buffer: "go ;;email", abbreviationField: ";;em, ;;email"), 7)
        T.expectEqual(
            SnippetExpansionMatcher.matchedLength(buffer: "go ;;em", abbreviationField: ";;em, ;;email"), 4)
    }

    T.run("single behaves like legacy matches") {
        T.expect(SnippetExpansionMatcher.matchesAny(buffer: "hi ;;email", abbreviationField: ";;email"))
        T.expectFalse(SnippetExpansionMatcher.matchesAny(buffer: "hi ;;emai", abbreviationField: ";;email"))
    }

    T.run("regex field matches tail only") {
        T.expect(SnippetExpansionMatcher.matchesAny(buffer: "due 2026-09-12", abbreviationField: "/\\d{4}-\\d{2}-\\d{2}/"))
        T.expectFalse(SnippetExpansionMatcher.matchesAny(buffer: "2026-09-12 due", abbreviationField: "/\\d{4}-\\d{2}-\\d{2}/"))
        T.expect(SnippetExpansionMatcher.matchesRegex(buffer: "abc123", pattern: "\\d+"))
        T.expectFalse(SnippetExpansionMatcher.matchesRegex(buffer: "abc", pattern: "\\d+"))
        T.expectFalse(SnippetExpansionMatcher.matchesRegex(buffer: "abc", pattern: "(["))
    }

    T.run("bestMatchAny longest field wins") {
        let best = SnippetExpansionMatcher.bestMatchAny(
            buffer: "go ;;email", fields: [";;em", ";;em, ;;email"])
        T.expectEqual(best, ";;em, ;;email")
    }
}
#endif
