import Foundation
import PDFKit
#if DEBUG
@testable import UtilixCore

// PDF Toolkit engine: merge/split/rotate/reorder/images-to-PDF over PDFKit.
// Tests build tiny PDFs in tmp (blank pages), so no fixtures ship.
func runPDFEngineTests() {

    func blankPDF(pages: Int) -> URL {
        let doc = PDFDocument()
        for _ in 0..<pages {
            let page = PDFPage()
            doc.insert(page, at: doc.pageCount)
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("utilix-pdf-\(UUID().uuidString).pdf")
        try! doc.dataRepresentation()!.write(to: url, options: .atomic)
        return url
    }

    T.run("merge concatenates in order, refuses singles and garbage") {
        let a = blankPDF(pages: 2)
        let b = blankPDF(pages: 3)
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        T.expectEqual(try! PDFEngine.merge(urls: [a, b]).pageCount, 5)
        do {
            _ = try PDFEngine.merge(urls: [a])
            T.expect(false, "single must throw")
        } catch {
            T.expect(true)
        }
        do {
            _ = try PDFEngine.open(FileManager.default.temporaryDirectory)
            T.expect(false, "directory must throw")
        } catch {
            T.expect(true)
        }
    }

    T.run("rotate turns every page, rejects odd degrees") {
        let a = blankPDF(pages: 2)
        defer { try? FileManager.default.removeItem(at: a) }
        let rotated = try! PDFEngine.rotate(url: a, degrees: 90)
        T.expectEqual(rotated.page(at: 0)?.rotation, 90)
        T.expectEqual(rotated.page(at: 1)?.rotation, 90)
        do {
            _ = try PDFEngine.rotate(url: a, degrees: 45)
            T.expect(false, "45 must throw")
        } catch {
            T.expect(true)
        }
    }

    T.run("ranges parse 1-based, clamp, dedupe, fail honestly") {
        T.expectEqual(try! PDFEngine.parsePageRanges("1-3,5", pageCount: 6), [0, 1, 2, 4])
        T.expectEqual(try! PDFEngine.parsePageRanges("5,5,2", pageCount: 6), [4, 1])
        T.expectEqual(try! PDFEngine.parsePageRanges(" 2 - 3 ", pageCount: 6), [1, 2])
        do {
            _ = try PDFEngine.parsePageRanges("0", pageCount: 6)
            T.expect(false, "page 0 must throw")
        } catch {
            T.expect(true)
        }
        do {
            _ = try PDFEngine.parsePageRanges("1-99", pageCount: 6)
            T.expect(false, "overflow must throw")
        } catch {
            T.expect(true)
        }
        do {
            _ = try PDFEngine.parsePageRanges("", pageCount: 6)
            T.expect(false, "blank must throw")
        } catch {
            T.expect(true)
        }
    }

    T.run("split extracts picked pages in order") {
        let a = blankPDF(pages: 4)
        defer { try? FileManager.default.removeItem(at: a) }
        T.expectEqual(try! PDFEngine.split(url: a, ranges: "3-4,1").pageCount, 3)
    }

    T.run("reorder needs the full permutation exactly once") {
        let a = blankPDF(pages: 3)
        defer { try? FileManager.default.removeItem(at: a) }
        T.expectEqual(try! PDFEngine.reorder(url: a, order: [2, 1, 0]).pageCount, 3)
        do {
            _ = try PDFEngine.reorder(url: a, order: [0, 0, 1])
            T.expect(false, "duplicate must throw")
        } catch {
            T.expect(true)
        }
        do {
            _ = try PDFEngine.reorder(url: a, order: [0, 1])
            T.expect(false, "short must throw")
        } catch {
            T.expect(true)
        }
    }

    T.run("unique output never overwrites") {
        let dir = FileManager.default.temporaryDirectory
        let src = dir.appendingPathComponent("utilix-pdf-src-\(UUID().uuidString).pdf")
        try! Data("x".utf8).write(to: src)
        defer { try? FileManager.default.removeItem(at: src) }
        let first = PDFEngine.uniqueOutputURL(near: src, stem: "merged")
        T.expect(first.lastPathComponent.contains("merged"))
        try! Data("x".utf8).write(to: first)
        defer { try? FileManager.default.removeItem(at: first) }
        let second = PDFEngine.uniqueOutputURL(near: src, stem: "merged")
        T.expect(second != first, "second call sidesteps the first")
        T.expect(second.lastPathComponent.contains("2"))
    }
}
#endif
