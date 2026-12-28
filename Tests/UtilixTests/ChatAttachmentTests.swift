import Foundation
#if DEBUG
@testable import UtilixCore

func runChatAttachmentTests() {
    T.run("classifier maps extensions") {
        T.expectEqual(ChatAttachmentClassifier.kind(for: URL(fileURLWithPath: "a.png")), .image)
        T.expectEqual(ChatAttachmentClassifier.kind(for: URL(fileURLWithPath: "a.JPG")), .image)
        T.expectEqual(ChatAttachmentClassifier.kind(for: URL(fileURLWithPath: "a.pdf")), .pdf)
        T.expectEqual(ChatAttachmentClassifier.kind(for: URL(fileURLWithPath: "a.swift")), .text)
        T.expectEqual(ChatAttachmentClassifier.kind(for: URL(fileURLWithPath: "a.rtf")), .rtf)
        T.expectEqual(ChatAttachmentClassifier.kind(for: URL(fileURLWithPath: "a.docx")), .officeDocx)
        T.expectEqual(ChatAttachmentClassifier.kind(for: URL(fileURLWithPath: "a.pptx")), .officePptx)
        T.expectEqual(ChatAttachmentClassifier.kind(for: URL(fileURLWithPath: "a.xlsx")), .officeXlsx)
        T.expectEqual(ChatAttachmentClassifier.kind(for: URL(fileURLWithPath: "a.mp4")), .unsupported)
        T.expectEqual(ChatAttachmentClassifier.kind(for: URL(fileURLWithPath: "a.doc")), .unsupported)
        T.expectEqual(ChatAttachmentClassifier.kind(for: URL(fileURLWithPath: "a.zip")), .unsupported)
    }

    T.run("picker types resolve non-empty") {
        // docx/xlsx/pptx resolve via filenameExtension on stock macOS; the
        // picker must never be empty even if one fails to resolve.
        T.expect(ChatAttachmentClassifier.pickerContentTypes.count >= 10)
    }

    T.run("fenced blocks carry name + detail, escape fences") {
        let block = ChatAttachmentPrompt.fileBlock(name: "a.pdf", detail: "2 pages", text: "hello")
        T.expect(block.contains("[File: a.pdf · 2 pages]") && block.contains("hello"))
        let nested = ChatAttachmentPrompt.fileBlock(name: "a.md", detail: "x", text: "```code```")
        T.expectEqual(nested, "[File: a.md · x]\n```\n````code````\n```")
    }

    T.run("assemble puts message first, files after") {
        let out = ChatAttachmentPrompt.assemble(
            message: "Summarize", files: [(name: "a.txt", detail: "d", text: "body")])
        T.expect(out.hasPrefix("Summarize\n\n[File: a.txt"))
        T.expectEqual(ChatAttachmentPrompt.assemble(message: "  ", files: []), "")
        T.expectEqual(ChatAttachmentPrompt.assemble(message: "hi", files: []), "hi")
    }

    T.run("docx delegate: runs join, paragraphs break") {
        let xml = """
        <w:document xmlns:w="x"><w:body><w:p><w:r><w:t>Hello</w:t></w:r><w:r><w:t> world</w:t></w:r></w:p><w:p><w:r><w:t>Next</w:t></w:r></w:p></w:body></w:document>
        """
        T.expectEqual(
            OfficeTextExtractor.DocxDelegate().parse(xml.data(using: .utf8)!),
            "Hello world\nNext\n")
    }

    T.run("pptx delegate: runs join, paragraphs break") {
        let xml = """
        <p:sld xmlns:a="x" xmlns:p="x"><p:txBody><a:p><a:r><a:t>Title</a:t></a:r></a:p><a:p><a:r><a:t>Body</a:t></a:r></a:p></p:txBody></p:sld>
        """
        T.expectEqual(
            OfficeTextExtractor.PptxSlideDelegate().parse(xml.data(using: .utf8)!),
            "Title\nBody\n")
    }

    T.run("xlsx pool + sheet resolve shared strings") {
        let pool = """
        <sst xmlns="x"><si><t>Name</t></si><si><t>Ada</t></si></sst>
        """
        let shared = OfficeTextExtractor.SharedStringsDelegate().parse(pool.data(using: .utf8)!)
        T.expectEqual(shared, ["Name", "Ada"])
        let sheet = """
        <worksheet xmlns="x"><sheetData><row><c t="s"><v>0</v></c><c t="s"><v>1</v></c></row><row><c><v>42</v></c></row></sheetData></worksheet>
        """
        T.expectEqual(
            OfficeTextExtractor.XlsxSheetDelegate(sharedStrings: shared).parse(sheet.data(using: .utf8)!),
            "Name\tAda\n42\n")
    }

    T.run("malformed xml yields empty, never crashes") {
        T.expect(OfficeTextExtractor.DocxDelegate().parse(Data("<<<".utf8)).isEmpty)
        T.expect(OfficeTextExtractor.PptxSlideDelegate().parse(Data()) .isEmpty)
    }

    T.run("text file round-trips, missing is unreadable, video unsupported") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixAttachTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("notes.md")
        try? "hello file".write(to: file, atomically: true, encoding: .utf8)
        switch ChatAttachmentPipeline.load(url: file) {
        case .success(.fileText(let name, let text, _)):
            T.expectEqual(name, "notes.md")
            T.expectEqual(text, "hello file")
        default:
            T.expect(false, "text file must load")
        }
        if case .failure(let reason) = ChatAttachmentPipeline.load(
            url: dir.appendingPathComponent("missing.txt")) {
            T.expectEqual(reason, .unreadable)
        } else {
            T.expect(false, "missing file must fail")
        }
        if case .failure(let reason) = ChatAttachmentPipeline.load(
            url: dir.appendingPathComponent("clip.mp4")) {
            // Missing mp4: unreadable wins before the kind check (no stat).
            T.expect(reason == .unreadable || reason == .unsupportedKind)
        } else {
            T.expect(false, "mp4 must fail")
        }
    }

    T.run("drop notices name the file and reason") {
        T.expect(ChatAttachmentPipeline.dropNotice(name: "a.mp4", reason: .unsupportedKind).contains("a.mp4"))
        T.expect(ChatAttachmentPipeline.dropNotice(name: "a.pdf", reason: .tooLarge).contains("10MB"))
        T.expect(ChatAttachmentPipeline.dropNotice(name: "a.pdf", reason: .unreadable).contains("couldn't be read"))
    }
    T.run("attachment identities + display meta") {
        T.expect(ChatAttachment.image(Data([1, 2])).isImage)
        T.expectFalse(ChatAttachment.fileText(name: "a", text: "b", detail: "c").isImage)
        T.expectEqual(ChatAttachment.fileText(name: "a.pdf", text: "b", detail: "c").icon, "doc.richtext")
        T.expectEqual(ChatAttachment.fileText(name: "a.txt", text: "b", detail: "c").displayName, "a.txt")
    }

    T.run("paste intercept steals only exact Cmd+V with payload in composer") {
        func steal(keyCode: UInt16 = PasteIntercept.vKeyCode, exact: Bool = true,
                   isRepeat: Bool = false, ready: Bool = true, front: Bool = true,
                   editing: Bool = true, payload: Bool = true) -> Bool {
            PasteIntercept.shouldSteal(keyCode: keyCode, exactCommandV: exact, isRepeat: isRepeat,
                                       composerReady: ready, paletteFront: front,
                                       editingText: editing, hasPayload: payload)
        }
        T.expect(steal())
        // Every single condition gates; drop any one and it passes through.
        T.expectFalse(steal(keyCode: 0x00))
        T.expectFalse(steal(exact: false))
        T.expectFalse(steal(isRepeat: true))
        T.expectFalse(steal(ready: false))
        T.expectFalse(steal(front: false))
        T.expectFalse(steal(editing: false))
        T.expectFalse(steal(payload: false))
    }
}
#endif
