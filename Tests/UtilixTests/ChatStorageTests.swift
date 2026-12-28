import Foundation
import AppKit
#if DEBUG
@testable import UtilixCore

/// Headless image bytes: solid 64px PNG (no photo needed, the persist
/// path re-encodes to JPEG anyway). Mirrors attachImage's downscale input.
private func testPNGData(size: CGFloat = 64) -> Data {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    NSColor.red.setFill()
    NSRect(origin: .zero, size: NSSize(width: size, height: size)).fill()
    image.unlockFocus()
    let tiff = image.tiffRepresentation!
    let bitmap = NSBitmapImageRep(data: tiff)!
    return bitmap.representation(using: .png, properties: [:])!
}

private func withTempChatManager(_ body: (MemoryManager) throws -> Void) rethrows {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("UtilixChatTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try body(MemoryManager(baseDirectory: dir))
}

func runChatStorageTests() {
    T.run("text bytes sum contents") {
        T.expectEqual(ChatStorageMeter.textBytes(messageContents: ["hi", "yo"], apiContents: ["ok"]), 6)
        T.expectEqual(ChatStorageMeter.textBytes(messageContents: [], apiContents: []), 0)
    }

    T.run("caps are sane") {
        T.expectEqual(ChatStorageMeter.storeCapBytes, 25 * 1024 * 1024)
        T.expectEqual(ChatStorageMeter.sessionTextCapBytes, 2 * 1024 * 1024)
        T.expectEqual(ChatStorageMeter.maxImageBytes, 512 * 1024)
        T.expectEqual(ChatStorageMeter.maxSessions, 20)
    }

    T.run("eviction drops oldest first until under cap") {        let ids = ["old", "mid", "new"]
        let sizes = ["old": 10, "mid": 10, "new": 10]
        T.expect(ChatStorageMeter.evictionOrder(byAgeOldestFirst: ids, sizes: sizes, totalBytes: 30, capBytes: 25).isEmpty == false)
        T.expectEqual(
            ChatStorageMeter.evictionOrder(byAgeOldestFirst: ids, sizes: sizes, totalBytes: 30, capBytes: 25),
            ["old"])
        T.expectEqual(
            ChatStorageMeter.evictionOrder(byAgeOldestFirst: ids, sizes: sizes, totalBytes: 30, capBytes: 5),
            ["old", "mid", "new"])
        T.expect(
            ChatStorageMeter.evictionOrder(byAgeOldestFirst: ids, sizes: sizes, totalBytes: 20, capBytes: 25).isEmpty)
    }

    T.run("single delete restores via Undo bundle") {
        MainActor.assumeIsolated {
            let vm = AIChatViewModel()
            var saved: [[ChatSession]] = []
            vm.persistSessions = { saved.append($0) }
            let other = ChatSession(title: "Keep")
            let doomed = ChatSession(title: "Drop")
            vm.sessions = [other, doomed]
            vm.currentSession = doomed
            vm.messages = [AIChatMessage(role: .user, content: "hi")]
            guard let removed = vm.deleteSession(doomed.id) else {
                T.expect(false, "delete must return a bundle")
                return
            }
            T.expectEqual(vm.sessions.map(\.id), [other.id])
            T.expect(vm.currentSession == nil)
            T.expectEqual(saved.last?.count, 1)
            vm.restoreDeleted(removed)
            T.expectEqual(Set(vm.sessions.map(\.id)), Set([other.id, doomed.id]))
            T.expectEqual(vm.currentSession?.id, doomed.id)
            T.expectEqual(vm.messages.map(\.content), ["hi"])
            T.expectEqual(saved.last?.count, 2)
        }
    }

    T.run("delete of unknown id returns nil, restore dedupes") {
        MainActor.assumeIsolated {
            let vm = AIChatViewModel()
            vm.persistSessions = { _ in }
            T.expect(vm.deleteSession("nope") == nil)
            let s = ChatSession(title: "One")
            vm.sessions = [s]
            vm.restoreDeleted(AIChatViewModel.DeletedChat(session: s, wasCurrent: false, messages: [], chatHistory: []))
            T.expectEqual(vm.sessions.count, 1)
        }
    }

    T.run("export markdown carries headers in order") {
        let md = ChatExporter.markdown(title: "T", date: Date(timeIntervalSince1970: 0), turns: [
            ExportableTurn(role: .user, text: "q"),
            ExportableTurn(role: .assistant, text: "a"),
        ])
        T.expect(md.contains("## User") && md.contains("## Assistant"))
        T.expect(md.range(of: "## User")!.lowerBound < md.range(of: "## Assistant")!.lowerBound)
    }

    T.run("image persist round-trips and is idempotent") {
        withTempChatManager { manager in
            let png = testPNGData()
            guard let saved = manager.persistChatImage(sessionID: "s1", data: png) else {
                T.expect(false, "persist must succeed")
                return
            }
            T.expect(saved.ref.hasPrefix("s1/") && saved.ref.hasSuffix(".jpg"))
            T.expect(saved.bytes <= ChatStorageMeter.maxImageBytes, "persisted under per-image cap")
            guard let loaded = manager.loadChatImage(named: saved.ref) else {
                T.expect(false, "load must succeed")
                return
            }
            T.expect(NSImage(data: loaded) != nil, "loaded bytes decode as an image")
            // Same bytes → same hash file (no duplicate).
            T.expectEqual(manager.persistChatImage(sessionID: "s1", data: png)?.ref, saved.ref)
            T.expectEqual(manager.sessionImageBytes(sessionID: "s1"), loaded.count)
            T.expect(manager.chatImageNames(sessionID: "s1").contains(URL(fileURLWithPath: saved.ref).lastPathComponent))
        }
    }

    T.run("image persist rejects garbage, load rejects escapes") {
        withTempChatManager { manager in
            T.expect(manager.persistChatImage(sessionID: "s1", data: Data("not an image".utf8)) == nil)
            T.expect(manager.loadChatImage(named: "../secret") == nil)
            T.expect(manager.loadChatImage(named: "a/b/c") == nil)
            T.expect(manager.loadChatImage(named: "") == nil)
            T.expect(manager.loadChatImage(named: "s1/missing.jpg") == nil)
        }
    }

    T.run("orphan sweep keeps referenced, deletes the rest") {
        withTempChatManager { manager in
            let png = testPNGData()
            let kept = manager.persistChatImage(sessionID: "s1", data: png)!.ref
            // Same session, different bytes → second file.
            var other = png
            other[100] = other[100] ^ 0xFF
            let orphan = manager.persistChatImage(sessionID: "s1", data: other)!.ref
            T.expect(kept != orphan)
            manager.sweepChatImageOrphans(referencedNames: [kept])
            T.expect(manager.loadChatImage(named: kept) != nil)
            T.expect(manager.loadChatImage(named: orphan) == nil)
        }
    }

    T.run("image refs collect across sessions, old archives decode") {        var m1 = SerializableChatMessage(role: "user", content: "hi")
        m1.images = ["s1/a.jpg"]
        let sessions = [ChatSession(title: "A", messages: [m1], apiHistory: []),
                        ChatSession(title: "B")]
        T.expectEqual(MemoryManager.chatImageRefs(sessions: sessions), ["s1/a.jpg"])
        // Pre-image archive (no "images" key) still decodes.
        let legacy = #"{"id":"x","title":"Old","createdAt":0,"updatedAt":0,"messages":[{"role":"user","content":"hi"}],"apiHistory":[]}"#.data(using: .utf8)!
        let decoded = try? JSONDecoder().decode(ChatSession.self, from: legacy)
        T.expectEqual(decoded?.messages.first?.images, nil)
    }

    T.run("eviction never drops the protected live session") {
        let ids = ["old", "live", "mid"]
        let sizes = ["old": 10, "live": 10, "mid": 10]
        T.expectEqual(
            ChatStorageMeter.evictionOrder(byAgeOldestFirst: ids, sizes: sizes,
                                           totalBytes: 30, capBytes: 15, protectedID: "live"),
            ["old", "mid"])
    }

    T.run("keptIndices keeps newest suffix under cap") {
        T.expectEqual(ChatStorageMeter.keptIndices(sizes: [5, 5, 5], capBytes: 10), [1, 2])
        T.expectEqual(ChatStorageMeter.keptIndices(sizes: [5, 5, 5], capBytes: 100), [0, 1, 2])
        T.expect(ChatStorageMeter.keptIndices(sizes: [], capBytes: 10).isEmpty)
    }

    T.run("keptIndices always keeps the system prompt") {
        // System (10) + two turns (5 each) under a 15 cap: system + newest.
        T.expectEqual(ChatStorageMeter.keptIndices(sizes: [10, 5, 5], capBytes: 15, keepFirst: true), [0, 2])
    }

    T.run("storage subtitle stays short from empty to full") {
        T.expectEqual(ChatStorageMeter.storageSubtitle(jsonBytes: 0, imageBytes: 0), "0 B of 25 MB · text only")
        let full = ChatStorageMeter.storageSubtitle(jsonBytes: 20 * 1024 * 1024, imageBytes: 5 * 1024 * 1024)
        T.expect(full.contains("incl. images"))
        T.expect(full.count < 40, "got: \(full)")
        // GB-scale units never blow the budget either.
        let big = ChatStorageMeter.storageSubtitle(jsonBytes: 2 * 1024 * 1024 * 1024, imageBytes: 0)
        T.expect(big.count < 40, "got: \(big)")
    }
}
#endif
