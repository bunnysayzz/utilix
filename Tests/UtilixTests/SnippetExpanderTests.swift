import Foundation
#if DEBUG
@testable import UtilixCore

func runSnippetExpanderTests() {

    // MARK: Matcher, prefix-style triggers (;;x)

    T.run("expansion: prefix trigger matches anywhere") {
        T.expect(SnippetExpansionMatcher.matches(buffer: ";;email", abbreviation: ";;email"))
        T.expect(SnippetExpansionMatcher.matches(buffer: "hi there ;;email", abbreviation: ";;email"))
        T.expect(SnippetExpansionMatcher.matches(buffer: "x;;email", abbreviation: ";;email"))
    }

    T.run("expansion: prefix trigger requires the full abbreviation") {
        T.expectFalse(SnippetExpansionMatcher.matches(buffer: ";;emai", abbreviation: ";;email"))
        T.expectFalse(SnippetExpansionMatcher.matches(buffer: ";;", abbreviation: ";;email"))
        T.expectFalse(SnippetExpansionMatcher.matches(buffer: ";;emailextra", abbreviation: ";;email"))
    }

    // MARK: Matcher, plain-word triggers need word boundaries

    T.run("expansion: plain word matches at start and after whitespace") {
        T.expect(SnippetExpansionMatcher.matches(buffer: "addr", abbreviation: "addr"))
        T.expect(SnippetExpansionMatcher.matches(buffer: "my addr", abbreviation: "addr"))
        T.expect(SnippetExpansionMatcher.matches(buffer: "(addr", abbreviation: "addr"))
    }

    T.run("expansion: plain word never matches mid-word") {
        T.expectFalse(SnippetExpansionMatcher.matches(buffer: "addressing", abbreviation: "addr"))
        T.expectFalse(SnippetExpansionMatcher.matches(buffer: "myaddressing", abbreviation: "addr"))
        T.expectFalse(SnippetExpansionMatcher.matches(buffer: "myaddr", abbreviation: "addr"))
    }

    T.run("expansion: matching is case-insensitive") {
        T.expect(SnippetExpansionMatcher.matches(buffer: "HELLO ;;EMAIL", abbreviation: ";;email"))
        T.expect(SnippetExpansionMatcher.matches(buffer: "My Addr", abbreviation: "addr"))
    }

    T.run("expansion: longest abbreviation wins") {
        T.expectEqual(SnippetExpansionMatcher.bestMatch(
            buffer: "hello ;;sig",
            abbreviations: [";;s", ";;si", ";;sig", ";;sigx"]
        ), ";;sig")
        T.expectNil(SnippetExpansionMatcher.bestMatch(buffer: "hello", abbreviations: [";;sig"]))
    }

    // MARK: Snippet model, abbreviation field and legacy decode

    T.run("expansion: snippet init trims and nils empty abbreviations") {
        let plain = Snippet(title: "T", content: "C")
        T.expectNil(plain.abbreviation)
        let empty = Snippet(title: "T", content: "C", abbreviation: "   ")
        T.expectNil(empty.abbreviation)
        let real = Snippet(title: "T", content: "C", abbreviation: "  ;;email  ")
        T.expectEqual(real.abbreviation, ";;email")
    }

    T.run("expansion: legacy snippet JSON without abbreviation still decodes") {
        let legacy = """
        {"id":"\(UUID().uuidString)","title":"Old","type":"text","content":"Hi","createdAt":0,"lastUsed":null,"metadata":{}}
        """
        let snippet = try! T.unwrap(try JSONDecoder().decode(Snippet.self, from: Data(legacy.utf8)))
        T.expectEqual(snippet.title, "Old")
        T.expectNil(snippet.abbreviation)
    }

    T.run("expansion: snippet JSON round-trips the abbreviation") {
        let snippet = Snippet(title: "T", content: "C", abbreviation: ";;sig")
        let data = try! T.unwrap(try JSONEncoder().encode(snippet))
        let decoded = try! T.unwrap(try JSONDecoder().decode(Snippet.self, from: data))
        T.expectEqual(decoded.abbreviation, ";;sig")
    }
}
#endif