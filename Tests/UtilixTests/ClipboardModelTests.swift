import Foundation
#if DEBUG
@testable import UtilixCore

func runClipboardModelTests() {
    T.run("old archives decode as text payload") {
        let json = """
        [{"id":"\(UUID().uuidString)","text":"hello","isPinned":false,"createdAt":718000000,"lastUsed":718000000}]
        """.data(using: .utf8)!
        let items = try! JSONDecoder().decode([ClipboardItem].self, from: json)
        T.expectEqual(items.count, 1)
        T.expectEqual(items[0].payload, .text)
        T.expectNil(items[0].fileRef)
    }

    T.run("rich round-trip preserves payload + ref") {
        let item = ClipboardItem(text: "Image 800×600", payload: .image, fileRef: "abc.png", sourceApp: "com.apple.Preview")
        let data = try! JSONEncoder().encode([item])
        let back = try! JSONDecoder().decode([ClipboardItem].self, from: data)
        T.expectEqual(back[0].payload, .image)
        T.expectEqual(back[0].fileRef, "abc.png")
        T.expectEqual(back[0].sourceApp, "com.apple.Preview")
    }

    T.run("file payload splits paths + summary") {
        let item = ClipboardItem(text: "/tmp/a.png\n/tmp/b.pdf", payload: .file)
        T.expectEqual(item.filePaths, ["/tmp/a.png", "/tmp/b.pdf"])
        T.expectEqual(item.richSummary, "2 files")
        T.expectEqual(item.kindIcon, "doc.on.doc")
        let single = ClipboardItem(text: "/tmp/a.png", payload: .file)
        T.expectEqual(single.richSummary, "a.png")
    }

    T.run("legacy strings migrate to text items") {
        let data = try! JSONEncoder().encode(["a", "b"])
        let decoded = MemoryManager.shared.decodeClipboardHistory(data)
        T.expect(decoded != nil)
        T.expectEqual(decoded?.count, 2)
        T.expect(decoded?.allSatisfy { $0.payload == .text } ?? false)
    }

    T.run("rich capture caps are sane") {
        T.expectEqual(Utilities.maxClipboardFiles, 10)
        T.expect(Utilities.maxClipboardImageBytes >= 1024 * 1024)
    }

    T.run("rtf + image icons differ from text") {
        let img = ClipboardItem(text: "Image 10×10", payload: .image)
        let rtf = ClipboardItem(text: "hello", payload: .rtf)
        let txt = ClipboardItem(text: "hello", payload: .text)
        T.expect(img.isRich)
        T.expect(rtf.isRich)
        T.expectFalse(txt.isRich)
        T.expectNotEqual(img.kindIcon, txt.kindIcon)
    }

    T.run("preview collapses whitespace + caps length") {
        let item = ClipboardItem(text: "a\n\nb\t\tc   d")
        T.expectEqual(item.preview, "a b c d")
        let long = ClipboardItem(text: String(repeating: "x", count: 500))
        T.expect(long.preview.count <= ClipboardItem.maxPreviewChars + 1, "preview must be capped")
        T.expect(long.preview.hasSuffix("…"))
        let short = ClipboardItem(text: "rly")
        T.expectEqual(short.preview, "rly")
        let image = ClipboardItem(text: "", payload: .image)
        T.expectEqual(image.richSummary, "Image")
    }

    T.run("row subtitle names kind + age + pin") {        let now = Date(timeIntervalSince1970: 1_000_000)
        let text = ClipboardItem(text: "rly", lastUsed: now.addingTimeInterval(-90))
        T.expectEqual(text.kindLabel, "Text")
        T.expectEqual(text.rowSubtitle(now: now), "Text · 1m ago")
        let pinned = ClipboardItem(text: "x", isPinned: true, lastUsed: now.addingTimeInterval(-5))
        T.expect(pinned.rowSubtitle(now: now).contains("Pinned"))
        let link = ClipboardItem(text: "https://example.com", lastUsed: now)
        T.expectEqual(link.kindLabel, "Link")
        let files = ClipboardItem(text: "/tmp/a.png\n/tmp/b.pdf", isPinned: false, createdAt: now, lastUsed: now, payload: .file)
        T.expectEqual(files.kindLabel, "2 files")
        T.expectEqual(ClipboardItem.timeAgo(now.addingTimeInterval(-4000), now: now), "1h ago")
        T.expectEqual(ClipboardItem.timeAgo(now.addingTimeInterval(-90000), now: now), "1d ago")
    }

    T.run("rowDisplay matches legacy rendering across shapes") {
        // The palette row renders EXCLUSIVELY from RowDisplay: every field
        // must equal what the old per-accessor reads produced.
        func check(_ item: ClipboardItem, preview: String, icon: String,
                   isLink: Bool, hasSwatch: Bool, meta: String) {
            let d = ClipboardItem.rowDisplay(for: item)
            T.expectEqual(d.preview, preview)
            T.expectEqual(d.icon, icon)
            T.expectEqual(d.isLink, isLink)
            T.expectEqual(d.swatch != nil, hasSwatch)
            T.expectEqual(d.meta, meta)
        }
        check(ClipboardItem(text: "rly"), preview: "rly", icon: "doc.plaintext",
              isLink: false, hasSwatch: false, meta: "3 chars")
        check(ClipboardItem(text: "a\n\nb\t\tc   d"), preview: "a b c d", icon: "doc.plaintext",
              isLink: false, hasSwatch: false, meta: "11 chars")
        check(ClipboardItem(text: "https://example.com"), preview: "https://example.com", icon: "link",
              isLink: true, hasSwatch: false, meta: "19 chars")
        check(ClipboardItem(text: "a@b.co"), preview: "a@b.co", icon: "envelope",
              isLink: false, hasSwatch: false, meta: "6 chars")
        check(ClipboardItem(text: "#ff0000"), preview: "#ff0000", icon: "paintpalette",
              isLink: false, hasSwatch: true, meta: "7 chars")
        check(ClipboardItem(text: "42"), preview: "42", icon: "number",
              isLink: false, hasSwatch: false, meta: "2 chars")
        check(ClipboardItem(text: "Image 800×600", payload: .image), preview: "Image 800×600", icon: "photo",
              isLink: false, hasSwatch: false, meta: "Image 800×600")
        check(ClipboardItem(text: "", payload: .image), preview: "Image", icon: "photo",
              isLink: false, hasSwatch: false, meta: "Image")
        check(ClipboardItem(text: "/tmp/a.png\n/tmp/b.pdf", payload: .file), preview: "2 files", icon: "doc.on.doc",
              isLink: false, hasSwatch: false, meta: "2 files")
        check(ClipboardItem(text: "hello", payload: .rtf), preview: "hello", icon: "doc.richtext",
              isLink: false, hasSwatch: false, meta: "hello")
        // Cross-check against the legacy accessors themselves (not just
        // literals), so a future accessor change fails here, not in prod.
        let legacy = ClipboardItem(text: "  https://example.com/x  ")
        let d = ClipboardItem.rowDisplay(for: legacy)
        T.expectEqual(d.preview, legacy.preview)
        T.expectEqual(d.icon, legacy.kindIcon)
        T.expectEqual(d.isLink, legacy.kind == .link)
        T.expectEqual(d.swatch != nil, legacy.colorSwatch != nil)
    }

    T.run("rowDisplay bounds long inputs, identical output") {
        // 300KB body: preview must equal the legacy full-processing
        // result exactly (the 120-char window provably fits the head).
        let huge = ClipboardItem(text: String(repeating: "x", count: 300_000))
        let d = ClipboardItem.rowDisplay(for: huge)
        T.expectEqual(d.preview, huge.preview)
        T.expectEqual(d.icon, "doc.plaintext")
        T.expectEqual(d.meta, "300000 chars")
        // Pathological whitespace-heavy head: collapses short, takes the
        // exact fallback — still identical.
        let airy = ClipboardItem(text: String(repeating: "  \n", count: 1000) + "hello there")
        T.expectEqual(ClipboardItem.rowDisplay(for: airy).preview, airy.preview)
        // Long link: scheme+host live in the head, icon survives the cap.
        let longLink = ClipboardItem(text: "https://example.com/" + String(repeating: "p/", count: 5000))
        T.expectEqual(ClipboardItem.rowDisplay(for: longLink).icon, "link")
        T.expect(ClipboardItem.rowDisplay(for: longLink).isLink)
    }

    T.run("perf: 100 row displays over 2KB items") {
        let items = (0..<100).map { i in
            ClipboardItem(text: "clipboard item \(i) " + String(repeating: "y", count: 2000))
        }
        let t0 = Date()
        var count = 0
        for _ in 0..<20 {
            for item in items { count += ClipboardItem.rowDisplay(for: item).preview.count }
        }
        let ms = Date().timeIntervalSince(t0) * 1000
        print("    [perf] rowDisplay100x20=\(Int(ms))ms")
        T.expect(count > 0)
        T.expect(ms < 5000, "rowDisplay took \(Int(ms))ms")
    }

    T.run("trimmedToLimit passes under-limit histories through untouched") {
        let items = (0..<50).map { ClipboardItem(text: "t\($0)") }
        let (kept, refs, removed) = Utilities.trimmedToLimit(items, limit: 100)
        T.expectEqual(kept.map(\.id), items.map(\.id))
        T.expectEqual(removed, 0)
        T.expect(refs.isEmpty)
    }

    T.run("trimmedToLimit caps over-limit histories, input order kept") {
        // Trim preserves input order (recency sort is a separate,
        // subsequent step): keeps the first 100, reports the cut tail.
        let base = Date(timeIntervalSince1970: 1_000_000)
        let items = (0..<150).map { i in
            ClipboardItem(text: "t\(i)", lastUsed: base.addingTimeInterval(Double(i)))
        }
        let (kept, refs, removed) = Utilities.trimmedToLimit(items, limit: 100)
        T.expectEqual(kept.count, 100)
        T.expectEqual(removed, 50)
        T.expect(refs.isEmpty)
        T.expectEqual(kept.map(\.text), (0..<100).map { "t\($0)" })
    }

    T.run("trimmedToLimit never drops pins, reports evicted refs") {
        let base = Date(timeIntervalSince1970: 1_000_000)
        var items: [ClipboardItem] = []
        for i in 0..<30 {
            // Pinned but ANCIENT: must survive ahead of fresh unpinned.
            items.append(ClipboardItem(text: "pin\(i)", isPinned: true,
                                       lastUsed: base.addingTimeInterval(-10_000),
                                       fileRef: "keep\(i).png"))
        }
        for i in 0..<100 {
            // Tail carries the refs: trim cuts the tail, head survives.
            items.append(ClipboardItem(text: "u\(i)", lastUsed: base.addingTimeInterval(Double(i)),
                                       fileRef: i >= 95 ? "drop\(i).png" : nil))
        }
        let (kept, refs, removed) = Utilities.trimmedToLimit(items, limit: 100)
        T.expectEqual(kept.count, 100)
        T.expectEqual(removed, 30)
        T.expectEqual(kept.filter(\.isPinned).count, 30, "all pins survive")
        T.expectFalse(kept.contains(where: { $0.text == "u99" }), "tail unpinned evicted")
        T.expect(refs.contains("drop95.png"), "evicted refs reported for sweep")
        T.expectFalse(refs.contains("keep0.png"), "kept refs never reported")
    }

    T.run("sortedByRecency pins first, then newest") {
        let base = Date(timeIntervalSince1970: 1_000_000)
        let a = ClipboardItem(text: "a", lastUsed: base)
        let b = ClipboardItem(text: "b", isPinned: true, lastUsed: base.addingTimeInterval(-5000))
        let c = ClipboardItem(text: "c", lastUsed: base.addingTimeInterval(10))
        T.expectEqual(Utilities.sortedByRecency([a, b, c]).map(\.text), ["b", "c", "a"])
        T.expectEqual(Utilities.sortedByRecency([]).map(\.text), [])
    }

    T.run("matches precheck keeps exact semantics (head/tail/miss)") {
        T.expect(ClipboardItem(text: "Hello World").matches("world"))
        T.expect(ClipboardItem(text: "Hello World").matches(""))
        T.expectFalse(ClipboardItem(text: "Hello World").matches("xyz"))
        // Tail-only hit on a long body: precheck misses, full scan finds.
        let tail = ClipboardItem(text: String(repeating: "q", count: 20_000) + "needle")
        T.expect(tail.matches("needle"))
        T.expectFalse(tail.matches("absent"))
        // Case-insensitivity preserved through both paths.
        T.expectFalse(ClipboardItem(text: String(repeating: "Q", count: 20_000) + "x").matches("needle"))
        T.expect(ClipboardItem(text: "NEEDLE" + String(repeating: "q", count: 20_000)).matches("needle"))
        T.expectEqual(ClipboardItem.matchScanCap, 8192)
    }
}
#endif
