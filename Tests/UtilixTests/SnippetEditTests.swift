import Foundation
#if DEBUG
@testable import UtilixCore

func runSnippetEditTests() {

    // MARK: Editing initializer preserves identity and history

    T.run("snippet edit init preserves id/type/metadata/history") {
        let id = UUID()
        let created = Date(timeIntervalSince1970: 1_000_000)
        let meta = SnippetMetadata(fileName: "a.txt", language: "swift")
        let edited = Snippet(id: id, title: "New", type: .text, content: "body",
                             abbreviation: ";;n", metadata: meta,
                             createdAt: created, lastUsed: created)
        T.expectEqual(edited.id, id)
        T.expectEqual(edited.title, "New")
        T.expectEqual(edited.type, .text)
        T.expectEqual(edited.content, "body")
        T.expectEqual(edited.abbreviation, ";;n")
        T.expectEqual(edited.createdAt, created)
        T.expectEqual(edited.lastUsed, created)
        T.expectEqual(edited.metadata.fileName, "a.txt")
        T.expectEqual(edited.metadata.language, "swift")
    }

    T.run("snippet edit init trims/empties the abbreviation like creation") {
        let created = Date()
        let blank = Snippet(id: UUID(), title: "T", type: .text, content: "C",
                            abbreviation: "   ", metadata: SnippetMetadata(),
                            createdAt: created, lastUsed: nil)
        T.expectNil(blank.abbreviation)
        T.expectNil(blank.lastUsed)
    }

    T.run("creation bar rejects blanks and duplicate abbreviations") {
        let existing = Snippet(title: "Mail", type: .text, content: "a@b.c",
                               abbreviation: ";;email")
        T.expectFalse(Snippet.isValidNew(title: "  ", content: "x", abbreviation: nil, against: []))
        T.expectFalse(Snippet.isValidNew(title: "T", content: "   ", abbreviation: nil, against: []))
        T.expect(Snippet.isValidNew(title: " T ", content: " C ", abbreviation: nil, against: []))
        T.expectFalse(Snippet.isValidNew(title: "Other", content: "z", abbreviation: ";;EMAIL", against: [existing]))
        T.expect(Snippet.isValidNew(title: "Other", content: "z", abbreviation: ";;other", against: [existing]))
        T.expect(Snippet.isValidNew(title: "Other", content: "z", abbreviation: nil, against: [existing]))
    }

    T.run("oversized content is rejected, not stored truncated") {
        let big = String(repeating: "x", count: Utilities.maxSnippetContentBytes + 1)
        T.expectFalse(Snippet.isValidNew(title: "Big", content: big, abbreviation: nil, against: []))
        let ok = String(repeating: "x", count: Utilities.maxSnippetContentBytes)
        T.expect(Snippet.isValidNew(title: "Big", content: ok, abbreviation: nil, against: []))
    }
}
#endif
