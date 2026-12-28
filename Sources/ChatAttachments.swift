import AppKit
import Foundation
import PDFKit
import UniformTypeIdentifiers

// MARK: - Chat Attachments
// Unified composer attachments: images (today's PNG path) plus real files
// (PDF text, code/text, Office docs) delivered to LLMs as readable text.
//
// Design (researched: Cocoanetics/SwiftText DOCX-via-ZIP+XMLParser and the
// OfficeExtractor ZIPArchiveReader+XMLParser pattern, concepts adapted,
// original code):
// - Images ride vision parts (unchanged). Everything else becomes fenced
//   text blocks inside the user message, so even text-only models read
//   them, no per-provider native-document plumbing, no new dependency.
// - Office files unzip via /usr/bin/unzip (ships with macOS) piped
//   straight from the archive: no temp files, no ZIP library, no hand-
//   rolled inflate. Off-main, watchdog-killed, cancellable by abandonment.
// - Caps nest inside ChatStorageMeter: 10MB disk-attempt ceiling per file,
//   256KB extracted text per file, existing 2MB-session / 25MB-store caps
//   bound accumulation. Drops are typed (never silent).

/// One pending composer attachment.
enum ChatAttachment: Equatable, Identifiable {
    /// Downscaled PNG bytes (existing vision path).
    case image(Data)
    /// Extracted readable text (PDF, code/text, Office).
    case fileText(name: String, text: String, detail: String)

    var id: String {
        switch self {
        case .image(let data):
            return "img-\(data.count)-\(data.prefix(16).map { String(format: "%02x", $0) }.joined())"
        case .fileText(let name, let text, _):
            return "file-\(name)-\(text.count)"
        }
    }

    var isImage: Bool {
        if case .image = self { return true }
        return false
    }

    var imageData: Data? {
        if case .image(let data) = self { return data }
        return nil
    }

    /// SF Symbol for strip rows.
    var icon: String {
        switch self {
        case .image: return "photo"
        case .fileText(let name, _, _):
            return ChatAttachmentClassifier.icon(for: name)
        }
    }

    /// One-line meta for strip rows ("12 pages", "48 KB").
    var detail: String {
        switch self {
        case .image(let data): return ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        case .fileText(_, _, let detail): return detail
        }
    }

    var displayName: String {
        switch self {
        case .image: return "Image"
        case .fileText(let name, _, _): return name
        }
    }
}

// MARK: - Classification (pure)

enum AttachmentKind: Equatable {
    case image
    case pdf
    case text
    case rtf
    case officeDocx
    case officePptx
    case officeXlsx
    case unsupported
}

enum ChatAttachmentClassifier {
    private static let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff", "heic", "webp"]
    private static let textExts: Set<String> = [
        "txt", "md", "markdown", "json", "csv", "tsv", "log",
        "swift", "py", "js", "ts", "tsx", "jsx", "rb", "go", "rs",
        "java", "kt", "c", "h", "m", "mm", "sh", "yml", "yaml",
        "xml", "html", "css", "sql",
    ]

    static func kind(for url: URL) -> AttachmentKind {
        switch url.pathExtension.lowercased() {
        case let e where imageExts.contains(e): return .image
        case "pdf": return .pdf
        case "rtf": return .rtf
        case let e where textExts.contains(e): return .text
        case "docx": return .officeDocx
        case "pptx": return .officePptx
        case "xlsx": return .officeXlsx
        default: return .unsupported
        }
    }

    /// Picker content types: everything the pipeline reads, nothing it
    /// refuses (videos, audio, archives, legacy .doc grey out honestly).
    static var pickerContentTypes: [UTType] {
        var types: [UTType] = [.png, .jpeg, .gif, .bmp, .tiff, .heic, .webP,
                               .pdf, .rtf, .plainText, .json,
                               .commaSeparatedText, .sourceCode]
        for ext in ["docx", "pptx", "xlsx", "log", "md", "markdown"] {
            if let t = UTType(filenameExtension: ext), !types.contains(t) {
                types.append(t)
            }
        }
        return types
    }

    static func icon(for filename: String) -> String {
        switch kind(for: URL(fileURLWithPath: filename)) {
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .rtf, .text: return "doc.plaintext"
        case .officeDocx: return "doc.text"
        case .officePptx: return "presentation"
        case .officeXlsx: return "tablecells"
        case .unsupported: return "doc.questionmark"
        }
    }
}

// MARK: - Prompt assembly (pure)

enum ChatAttachmentPrompt {
    /// One fenced block. Fences from extracted text are deepened so nesting
    /// never breaks the transcript.
    static func fileBlock(name: String, detail: String, text: String) -> String {
        let safe = text.contains("```") ? text.replacingOccurrences(of: "```", with: "````") : text
        return "[File: \(name) · \(detail)]\n```\n\(safe)\n```"
    }

    /// User message + file blocks (message first, files after a blank line).
    static func assemble(message: String, files: [(name: String, detail: String, text: String)]) -> String {
        let blocks = files.map { fileBlock(name: $0.name, detail: $0.detail, text: $0.text) }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return blocks.joined(separator: "\n\n") }
        if blocks.isEmpty { return message }
        return trimmed + "\n\n" + blocks.joined(separator: "\n\n")
    }
}

// MARK: - Load pipeline

enum AttachmentDropReason: Error, Equatable {
    case tooLarge
    case unreadable
    case unsupportedKind
}

enum ChatAttachmentPipeline {
    /// Files at or above this size are refused before reading.
    static let maxSourceBytes = 10 * 1024 * 1024
    /// Extracted text per file (truncate marker appended when hit).
    static let maxExtractChars = 256 * 1024

    /// Synchronous load (caller runs off-main, as the composer does today).
    /// Returns the attachment or a typed drop reason, never nil-silence.
    static func load(url: URL) -> Result<ChatAttachment, AttachmentDropReason> {
        let name = url.lastPathComponent
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            return .failure(.unreadable)
        }
        guard size < maxSourceBytes else {
            return .failure(.tooLarge)
        }
        switch ChatAttachmentClassifier.kind(for: url) {
        case .image:
            guard let data = try? Data(contentsOf: url),
                  let image = NSImage(data: data),
                  let png = ChatAttachmentImage.downscaledPNG(from: image, maxDimension: 1024) else {
                return .failure(.unreadable)
            }
            return .success(.image(png))
        case .pdf:
            guard let text = OfficeTextExtractor.pdfText(url: url, maxChars: maxExtractChars),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure(.unreadable)
            }
            let pages = PDFDocument(url: url)?.pageCount ?? 0
            return .success(.fileText(name: name, text: text,
                                      detail: pages > 0 ? "\(pages) pages" : "\(text.count) chars"))
        case .text:
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure(.unreadable)
            }
            return .success(.fileText(name: name, text: String(text.prefix(maxExtractChars)),
                                      detail: "\(text.count) chars"))
        case .rtf:
            guard let data = try? Data(contentsOf: url),
                  let attr = try? NSAttributedString(
                    data: data,
                    options: [.documentType: NSAttributedString.DocumentType.rtf],
                    documentAttributes: nil),
                  !attr.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure(.unreadable)
            }
            return .success(.fileText(name: name, text: String(attr.string.prefix(maxExtractChars)),
                                      detail: "\(attr.string.count) chars"))
        case .officeDocx, .officePptx, .officeXlsx:
            guard let text = OfficeTextExtractor.officeText(url: url, maxChars: maxExtractChars),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure(.unreadable)
            }
            return .success(.fileText(name: name, text: text, detail: "\(text.count) chars"))
        case .unsupported:
            return .failure(.unsupportedKind)
        }
    }

    static func dropNotice(name: String, reason: AttachmentDropReason) -> String {
        switch reason {
        case .tooLarge:
            return "\(name) is over 10MB and wasn't attached."
        case .unreadable:
            return "\(name) couldn't be read (empty, protected, or corrupt) and wasn't attached."
        case .unsupportedKind:
            return "\(name) isn't a supported type (images, PDF, text/code, Word, PowerPoint, Excel) and wasn't attached."
        }
    }
}

// MARK: - Direct-paste intercept (pure decision)

// Decides whether Cmd+V becomes an attachment instead of a text paste.
// Deliberately strict: exact Command+V, no repeat, composer focused on the
// AI page of the front palette with an editable field, AND an image/file
// payload waiting. Anything else returns false and the keystroke passes
// through untouched, text pastes can never be eaten.
enum PasteIntercept {
    /// Virtual keycode for V (NSEvent.keyCode width).
    static let vKeyCode: UInt16 = 0x09

    static func shouldSteal(keyCode: UInt16, exactCommandV: Bool, isRepeat: Bool,
                            composerReady: Bool, paletteFront: Bool,
                            editingText: Bool, hasPayload: Bool) -> Bool {
        keyCode == vKeyCode && exactCommandV && !isRepeat
            && composerReady && paletteFront && editingText && hasPayload
    }
}

enum ChatAttachmentImage {
    /// Shared image path (picker, paste, screenshot): downscales to `maxDimension` on the longest edge before PNG-encoding,
    /// bounding both the Vision upload (~33% base64 bloat per turn) and the
    /// per-render `NSImage(data:)` decode cost in chat bubbles.
    static func downscaledPNG(from image: NSImage, maxDimension: CGFloat) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1.0, maxDimension / max(size.width, size.height))
        let target = NSSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        let scaled = NSImage(size: target)
        scaled.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: target), from: NSRect(origin: .zero, size: size), operation: .copy, fraction: 1.0)
        scaled.unlockFocus()
        guard let tiff = scaled.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}

// MARK: - Office + PDF text extraction

enum OfficeTextExtractor {
    /// PDFKit text, capped. Password-protected/corrupt → nil (honest drop).
    /// Scanned-image PDFs have no text layer → empty (caller drops with a
    /// notice pointing at Mac Vision OCR; see pipeline).
    static func pdfText(url: URL, maxChars: Int) -> String? {
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else { return nil }
        var out = ""
        for i in 0..<min(doc.pageCount, 100) {
            guard let page = doc.page(at: i), let s = page.string else { continue }
            out += s
            if !s.hasSuffix("\n") { out += "\n" }
            if out.count >= maxChars { break }
        }
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.count > maxChars
            ? String(trimmed.prefix(maxChars)) + "\n[…truncated]"
            : trimmed
    }

    /// docx/pptx/xlsx → text via unzip + XMLParser. Nil when the archive
    /// can't be listed, entries are missing, or nothing readable emerges.
    static func officeText(url: URL, maxChars: Int) -> String? {
        switch url.pathExtension.lowercased() {
        case "docx":
            guard let data = unzipEntry(archive: url, entry: "word/document.xml") else { return nil }
            return capped(DocxDelegate().parse(data), maxChars)
        case "pptx":
            guard let names = unzipList(archive: url) else { return nil }
            let slides = names.filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }
                .sorted(by: slideNumberLess)
            var out = ""
            for (idx, name) in slides.enumerated() {
                guard let data = unzipEntry(archive: url, entry: name) else { continue }
                let text = PptxSlideDelegate().parse(data)
                if text.isEmpty { continue }
                out += "--- Slide \(idx + 1) ---\n\(text)\n"
                if out.count >= maxChars { break }
            }
            return capped(out, maxChars)
        case "xlsx":
            var shared: [String] = []
            if let pool = unzipEntry(archive: url, entry: "xl/sharedStrings.xml") {
                shared = SharedStringsDelegate().parse(pool)
            }
            guard let names = unzipList(archive: url) else { return nil }
            let sheets = names.filter { $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }.sorted()
            var out = ""
            for name in sheets {
                guard let data = unzipEntry(archive: url, entry: name) else { continue }
                let text = XlsxSheetDelegate(sharedStrings: shared).parse(data)
                if text.isEmpty { continue }
                out += "=== \(name) ===\n\(text)\n"
                if out.count >= maxChars { break }
            }
            return capped(out, maxChars)
        default:
            return nil
        }
    }

    private static func capped(_ s: String, _ max: Int) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        return t.count > max ? String(t.prefix(max)) + "\n[…truncated]" : t
    }

    private static func slideNumberLess(_ a: String, _ b: String) -> Bool {
        // Numeric sort: slide2 before slide10 (lexical would flip them).
        func num(_ s: String) -> Int {
            let digits = s.dropFirst("ppt/slides/slide".count).prefix(while: \.isNumber)
            return Int(digits) ?? 0
        }
        return num(a) < num(b)
    }

    // MARK: unzip (system binary, no dependency, no temp files)

    /// Reads one archive entry to memory. Watchdog-killed at 20s.
    static func unzipEntry(archive: URL, entry: String) -> Data? {
        runUnzip(args: ["-p", archive.path, entry])
    }

    /// Lists archive entry names, one per line.
    static func unzipList(archive: URL) -> [String]? {
        guard let data = runUnzip(args: ["-Z1", archive.path]),
              let text = String(data: data, encoding: .utf8) else { return nil }
        let names = text.components(separatedBy: "\n").filter { !$0.isEmpty }
        return names.isEmpty ? nil : names
    }

    private static func runUnzip(args: [String]) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        // `--` before archive-supplied entry names: a crafted archive entry
        // named like `-…` must never parse as a flag (S11, low severity ,
        // no shell involved, but cheap to close).
        var argv = args
        if argv.first == "-p", argv.count >= 3 {
            argv.insert("--", at: 2)
        }
        process.arguments = argv
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            // R7: launch failure maps to .unreadable upstream; keep the
            // reason in diagnostics (debug-only).
            print("📎 unzip launch failed (\(argv.first ?? "?")): \(error.localizedDescription)")
            return nil
        }
        // Watchdog: archives can be hostile (zip bombs); kill past 20s.
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: watchdog)
        process.waitUntilExit()
        watchdog.cancel()
        guard process.terminationStatus == 0 else {
            print("📎 unzip exited status \(process.terminationStatus) (\(argv.first ?? "?"))")
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return data.isEmpty ? nil : data
    }

    // MARK: XML delegates (pure, unit-tested on inline XML)

    /// docx body: every w:t run; w:p → newline, w:tab → tab, w:br → newline.
    final class DocxDelegate: NSObject, XMLParserDelegate {
        private var output = ""
        private var inText = false
        private var current = ""

        func parse(_ data: Data) -> String {
            let parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = self
            parser.parse()
            return output
        }

        func parser(_: XMLParser, didStartElement name: String, namespaceURI _: String?,
                    qualifiedName qname: String?, attributes _: [String: String] = [:]) {
            let local = qname ?? name
            if local == "w:t" { inText = true; current = "" }
            else if local == "w:tab" { output += "\t" }
            else if local == "w:br" { output += "\n" }
        }

        func parser(_: XMLParser, foundCharacters string: String) {
            if inText { current += string }
        }

        func parser(_: XMLParser, didEndElement name: String, namespaceURI _: String?,
                    qualifiedName qname: String?) {
            let local = qname ?? name
            if local == "w:t" { output += current; inText = false }
            else if local == "w:p" { output += "\n" }
        }
    }

    /// pptx slide: every a:t run; a:p → newline.
    final class PptxSlideDelegate: NSObject, XMLParserDelegate {
        private var output = ""
        private var inText = false
        private var current = ""

        func parse(_ data: Data) -> String {
            let parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = self
            parser.parse()
            return output
        }

        func parser(_: XMLParser, didStartElement name: String, namespaceURI _: String?,
                    qualifiedName qname: String?, attributes _: [String: String] = [:]) {
            if (qname ?? name) == "a:t" { inText = true; current = "" }
        }

        func parser(_: XMLParser, foundCharacters string: String) {
            if inText { current += string }
        }

        func parser(_: XMLParser, didEndElement name: String, namespaceURI _: String?,
                    qualifiedName qname: String?) {
            let local = qname ?? name
            if local == "a:t" { output += current; inText = false }
            else if local == "a:p" { output += "\n" }
        }
    }

    /// xlsx shared-string pool: every si item.
    final class SharedStringsDelegate: NSObject, XMLParserDelegate {
        private(set) var strings: [String] = []
        private var inItem = false
        private var inText = false
        private var current = ""

        func parse(_ data: Data) -> [String] {
            let parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = self
            parser.parse()
            return strings
        }

        func parser(_: XMLParser, didStartElement name: String, namespaceURI _: String?,
                    qualifiedName qname: String?, attributes _: [String: String] = [:]) {
            let local = qname ?? name
            if local == "si" { inItem = true; current = "" }
            else if local == "t", inItem { inText = true }
        }

        func parser(_: XMLParser, foundCharacters string: String) {
            if inText { current += string }
        }

        func parser(_: XMLParser, didEndElement name: String, namespaceURI _: String?,
                    qualifiedName qname: String?) {
            let local = qname ?? name
            if local == "t" { inText = false }
            else if local == "si" { strings.append(current); inItem = false }
        }
    }

    /// xlsx sheet: cells tab-separated, rows newline-separated; t="s"
    /// cells dereference the shared-string pool, others carry values
    /// (numbers, bools); formulas are skipped in favor of cached values.
    final class XlsxSheetDelegate: NSObject, XMLParserDelegate {
        private(set) var output = ""
        private let sharedStrings: [String]
        private var rowCells: [String] = []
        private var inCell = false
        private var inValue = false
        private var inInline = false
        private var cellType = ""
        private var currentValue = ""

        init(sharedStrings: [String]) { self.sharedStrings = sharedStrings }

        func parse(_ data: Data) -> String {
            let parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = self
            parser.parse()
            return output
        }

        func parser(_: XMLParser, didStartElement name: String, namespaceURI _: String?,
                    qualifiedName qname: String?, attributes attrs: [String: String]) {
            switch qname ?? name {
            case "row": rowCells = []
            case "c":
                inCell = true; currentValue = ""
                cellType = attrs["t"] ?? ""
            case "v": if inCell { inValue = true }
            case "is": if inCell { inInline = true }
            case "t": if inInline { inValue = true }
            default: break
            }
        }

        func parser(_: XMLParser, foundCharacters string: String) {
            if inValue { currentValue += string }
        }

        func parser(_: XMLParser, didEndElement name: String, namespaceURI _: String?,
                    qualifiedName qname: String?) {
            switch qname ?? name {
            case "v", "t": inValue = false
            case "is": inInline = false
            case "c":
                let v = currentValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if cellType == "s", let idx = Int(v), sharedStrings.indices.contains(idx) {
                    rowCells.append(sharedStrings[idx])
                } else if !v.isEmpty {
                    rowCells.append(v)
                }
                inCell = false; cellType = ""; currentValue = ""
            case "row":
                if !rowCells.isEmpty { output += rowCells.joined(separator: "\t") + "\n" }
            default: break
            }
        }
    }
}
