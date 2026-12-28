import Foundation
#if DEBUG
@testable import UtilixCore

/// Phase 0 performance baselines: headless before-numbers for the audit's
/// hottest paths. These print wall-clock timings (visible in test output)
/// and assert only generous upper bounds, they are regression tripwires,
/// not micro-benchmarks (CI hardware varies). Re-run after each phase and
/// compare the printed numbers.
func runPerfBaselineTests() {
    /// Synthetic history: 500 text items ~2KB each (≈1MB JSON).
    func makeHistory(_ n: Int) -> [ClipboardItem] {
        (0..<n).map { i in
            ClipboardItem(text: "clipboard item \(i) " + String(repeating: "x", count: 2000),
                          lastUsed: Date().addingTimeInterval(Double(-i)))
        }
    }

    T.run("perf: 500-item history JSON encode+decode") {
        let history = makeHistory(500)
        let t0 = Date()
        let data = try? JSONEncoder().encode(history)
        let encodeMs = Date().timeIntervalSince(t0) * 1000
        T.expect(data != nil, "encode must succeed")
        let t1 = Date()
        let back = (try? JSONDecoder().decode([ClipboardItem].self, from: data ?? Data())) ?? []
        let decodeMs = Date().timeIntervalSince(t1) * 1000
        print("    [perf] encode500=\(Int(encodeMs))ms (\(data?.count ?? 0) bytes) decode500=\(Int(decodeMs))ms")
        T.expectEqual(back.count, 500)
        T.expect(encodeMs < 5000, "encode500 took \(Int(encodeMs))ms")
        T.expect(decodeMs < 5000, "decode500 took \(Int(decodeMs))ms")
    }

    T.run("perf: command ranking 30 targets x 200 keystrokes") {
        let targets = (0..<30).map { "utility command number \($0) clipboard snippet translate" }
        let t0 = Date()
        var hits = 0
        for _ in 0..<200 {
            for t in targets {
                if SearchMatching.score("clip", in: t) != nil { hits += 1 }
            }
        }
        let ms = Date().timeIntervalSince(t0) * 1000
        print("    [perf] rank30x200=\(Int(ms))ms hits=\(hits)")
        T.expect(ms < 5000, "ranking took \(Int(ms))ms")
    }

    T.run("perf: clipboard filter over 500 items") {
        let history = makeHistory(500)
        let t0 = Date()
        var total = 0
        for _ in 0..<50 {
            total += history.filter { $0.matches("clipboard item 42") }.count
        }
        let ms = Date().timeIntervalSince(t0) * 1000
        print("    [perf] filter500x50=\(Int(ms))ms")
        T.expect(total > 0)
        T.expect(ms < 5000, "filter took \(Int(ms))ms")
    }

    T.run("perf: insert-at-0 + recency sort at 500 items") {
        var history = makeHistory(500)
        let t0 = Date()
        for i in 0..<20 {
            history.insert(ClipboardItem(text: "new \(i)"), at: 0)
            history.sort { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                return lhs.lastUsed > rhs.lastUsed
            }
        }
        let ms = Date().timeIntervalSince(t0) * 1000
        print("    [perf] insertSort500x20=\(Int(ms))ms count=\(history.count)")
        T.expectEqual(history.count, 520)
        T.expect(ms < 5000, "insert+sort took \(Int(ms))ms")
    }

    T.run("perf: store save (backup+atomic) for 1MB history") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixPerf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let memory = MemoryManager(baseDirectory: dir)
        let history = makeHistory(500)
        memory.saveClipboardHistory(history) // cold: no backup yet
        let t0 = Date()
        memory.saveClipboardHistory(history) // warm: full backup+copy+write
        let ms = Date().timeIntervalSince(t0) * 1000
        print("    [perf] saveClipboard1MB=\(Int(ms))ms")
        T.expect(ms < 10000, "save took \(Int(ms))ms")
    }

    T.run("perf: FX-style JSON parse x1000 (per-keystroke cost)") {
        let payload: [String: Any] = ["fetchedAt": Date().timeIntervalSince1970,
                                      "rates": ["usd": 1.0, "eur": 0.9, "jpy": 150.0]]
        let data = try? JSONSerialization.data(withJSONObject: payload)
        let t0 = Date()
        for _ in 0..<1000 {
            _ = try? JSONSerialization.jsonObject(with: data ?? Data()) as? [String: Any]
        }
        let ms = Date().timeIntervalSince(t0) * 1000
        print("    [perf] fxParsex1000=\(Int(ms))ms")
        T.expect(ms < 5000, "fx parse took \(Int(ms))ms")
    }
}
#endif
