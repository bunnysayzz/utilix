import Foundation
#if DEBUG
@testable import UtilixCore

// Audit 09 follow-up P2: retrieval memory behind the `recall` tool.

func runRetrievalMemoryTests() {

    let documents = [
        RetrievalDocument(id: "1", source: .snippet, title: "Work email", text: "mdazhar@example.com"),
        RetrievalDocument(id: "2", source: .snippet, title: "Deploy note", text: "The staging server is at 10.0.0.4"),
        RetrievalDocument(id: "3", source: .clipboard, title: "", text: "hey can you check the deploy tomorrow"),
    ]

    T.run("tokens drop single characters and duplicates") {
        T.expectEqual(RetrievalMemory.tokenize("A b c deploy deploy!"), ["deploy"])
        T.expectEqual(RetrievalMemory.tokenize(""), [])
    }

    T.run("search matches titles and text, ranked and limited") {
        let email = RetrievalMemory.search("email address", in: documents)
        guard let first = email.first else {
            T.fail("expected the email snippet to match")
            return
        }
        T.expectEqual(first.document.id, "1")

        let deploy = RetrievalMemory.search("deploy", in: documents)
        T.expectEqual(deploy.count, 2, "snippet title and clipboard text both match")
        T.expectEqual(deploy.first?.document.id, "2", "a title match outranks a body match")

        let limited = RetrievalMemory.search("deploy", in: documents, limit: 1)
        T.expectEqual(limited.count, 1)
    }

    T.run("an empty or noise-only query matches nothing") {
        T.expect(RetrievalMemory.search("", in: documents).isEmpty)
        T.expect(RetrievalMemory.search("a ?", in: documents).isEmpty)
        T.expectEqual(
            RetrievalMemory.report(query: "zzz", documents: documents),
            "No saved snippets or clipboard entries match \"zzz\"."
        )
    }

    T.run("the excerpt windows around the hit and marks clipping") {
        let text = String(repeating: "start ", count: 30) + "NEEDLE" + String(repeating: " end", count: 30)
        let excerpt = RetrievalMemory.excerpt(in: text, matching: "needle")
        T.expect(excerpt.contains("NEEDLE"), "case-insensitive hit")
        T.expect(excerpt.hasPrefix("..."))
        T.expect(excerpt.hasSuffix("..."))
        T.expect(excerpt.count <= 167, "window plus the two ellipses")

        T.expectEqual(RetrievalMemory.excerpt(in: "short text", matching: "short"), "short text")
    }

    T.run("the report names source, title and excerpt") {
        let report = RetrievalMemory.report(query: "email", documents: documents)
        T.expect(report.contains("1. Snippet Work email:"))
        T.expect(report.contains("mdazhar@example.com"))
        T.expectFalse(report.contains("Clipboard"), "non-matching documents are not listed")
    }
}
#endif
