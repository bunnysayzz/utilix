import Foundation
import PDFKit

// MARK: - PDF Toolkit engine
//
// Merge, split, rotate, reorder, and images-to-PDF over PDFKit. Pure file
// ops (throw honest errors, never partial writes): every op builds the
// result in memory and writes once at the end. Encrypted/locked PDFs
// refuse with a named reason instead of silently dropping pages.
enum PDFEngine {
    /// Opens + validates: parses, has pages, not locked.
    static func open(_ url: URL) throws -> PDFDocument {
        guard let doc = PDFDocument(url: url) else {
            throw DevToolsError.message("\(url.lastPathComponent) is not a readable PDF")
        }
        guard !doc.isLocked else {
            throw DevToolsError.message("\(url.lastPathComponent) is locked (encrypted)")
        }
        guard doc.pageCount > 0 else {
            throw DevToolsError.message("\(url.lastPathComponent) has no pages")
        }
        return doc
    }

    /// Concatenates inputs in order. Needs 2+ PDFs.
    static func merge(urls: [URL]) throws -> PDFDocument {
        guard urls.count >= 2 else {
            throw DevToolsError.message("Stage at least two PDFs to merge")
        }
        let out = PDFDocument()
        for url in urls {
            let doc = try open(url)
            for i in 0..<doc.pageCount {
                guard let page = doc.page(at: i) else { continue }
                out.insert(page, at: out.pageCount)
            }
        }
        guard out.pageCount > 0 else {
            throw DevToolsError.message("Nothing to merge (no pages found)")
        }
        return out
    }

    /// Rotates every page by 90/180/270 degrees clockwise.
    static func rotate(url: URL, degrees: Int) throws -> PDFDocument {
        guard [90, 180, 270].contains(degrees) else {
            throw DevToolsError.message("Rotation must be 90, 180, or 270 degrees")
        }
        let doc = try open(url)
        for i in 0..<doc.pageCount {
            doc.page(at: i)?.rotation += degrees
        }
        return doc
    }

    /// Reorders pages by 0-based permutation. The permutation must name
    /// every page exactly once (validated, never a silent drop).
    static func reorder(url: URL, order: [Int]) throws -> PDFDocument {
        let doc = try open(url)
        guard order.count == doc.pageCount,
              Set(order) == Set(0..<doc.pageCount) else {
            throw DevToolsError.message("Order must list every page exactly once")
        }
        let out = PDFDocument()
        for index in order {
            guard let page = doc.page(at: index) else { continue }
            out.insert(page, at: out.pageCount)
        }
        return out
    }

    /// Parses "1-3,5" (1-based, user-facing) into 0-based indices, clamped
    /// to pageCount, duplicates dropped, order kept.
    static func parsePageRanges(_ input: String, pageCount: Int) throws -> [Int] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DevToolsError.message("Enter pages like 1-3,5")
        }
        var picked: [Int] = []
        for chunk in trimmed.split(separator: ",") {
            let part = chunk.trimmingCharacters(in: .whitespaces)
            if part.contains("-") {
                let bounds = part.split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces) }
                guard bounds.count == 2, let lo = Int(bounds[0]), let hi = Int(bounds[1]),
                      lo >= 1, hi >= lo, hi <= pageCount else {
                    throw DevToolsError.message("Bad range '\(part)' (pages are 1-\(pageCount))")
                }
                picked += (lo...hi).map { $0 - 1 }
            } else {
                guard let page = Int(part), page >= 1, page <= pageCount else {
                    throw DevToolsError.message("Bad page '\(part)' (pages are 1-\(pageCount))")
                }
                picked.append(page - 1)
            }
        }
        var seen = Set<Int>()
        return picked.filter { seen.insert($0).inserted }
    }

    /// Extracts the picked pages into one document.
    static func split(url: URL, ranges: String) throws -> PDFDocument {
        let doc = try open(url)
        let picked = try parsePageRanges(ranges, pageCount: doc.pageCount)
        guard !picked.isEmpty else {
            throw DevToolsError.message("No pages picked")
        }
        let out = PDFDocument()
        for index in picked {
            guard let page = doc.page(at: index) else { continue }
            out.insert(page, at: out.pageCount)
        }
        return out
    }

    /// One image per page, sized to the image. Needs 1+ readable images.
    static func imagesToPDF(urls: [URL]) throws -> PDFDocument {
        guard !urls.isEmpty else {
            throw DevToolsError.message("Stage at least one image")
        }
        let out = PDFDocument()
        for url in urls {
            guard let image = NSImage(contentsOf: url),
                  let page = PDFPage(image: image) else {
                throw DevToolsError.message("\(url.lastPathComponent) is not a readable image")
            }
            out.insert(page, at: out.pageCount)
        }
        return out
    }

    /// Writes once (never a partial file): data first, then atomic write.
    /// Returns the written URL.
    static func write(_ doc: PDFDocument, to url: URL) throws -> URL {
        guard let data = doc.dataRepresentation(), !data.isEmpty else {
            throw DevToolsError.message("Couldn't render the PDF (empty result)")
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw DevToolsError.message("Couldn't save (folder may not be writable)")
        }
        return url
    }

    /// Sibling output name that never overwrites: "Report merged.pdf",
    /// "Report merged 2.pdf", …
    static func uniqueOutputURL(near source: URL, stem: String) -> URL {
        let dir = source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent
        let candidate = dir.appendingPathComponent("\(base) \(stem).pdf")
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }
        var i = 2
        while true {
            let next = dir.appendingPathComponent("\(base) \(stem) \(i).pdf")
            if !FileManager.default.fileExists(atPath: next.path) { return next }
            i += 1
        }
    }
}
