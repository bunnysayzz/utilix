import AppKit
#if DEBUG
@testable import UtilixCore

func runServicesProviderTests() {
    func throwawayBoard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("utilix-test-\(UUID().uuidString)"))
    }

    T.run("translate service forwards selected text") {
        let provider = ServicesProvider()
        var got: String? = nil
        provider.onTranslateSelection = { got = $0 }
        let board = throwawayBoard()
        board.clearContents()
        board.setString("  hola mundo  ", forType: .string)
        var err: NSString? = nil
        provider.translateSelection(board, userData: "", error: &err)
        T.expectEqual(got, "hola mundo")
        T.expectNil(err)
    }

    T.run("service rejects empty selection with error") {
        let provider = ServicesProvider()
        var got: String? = "untouched"
        provider.onAddSelectionToNote = { got = $0 }
        let board = throwawayBoard()
        board.clearContents()
        board.setString("   ", forType: .string)
        var err: NSString? = nil
        provider.addSelectionToNote(board, userData: "", error: &err)
        T.expectEqual(got, "untouched")
        T.expect(err != nil, "error pointer set, got \(err ?? "nil")")
    }

    T.run("compress service forwards file URLs, rejects empty") {
        let provider = ServicesProvider()
        var got: [URL]? = nil
        provider.onCompressFiles = { got = $0 }
        let board = throwawayBoard()
        board.clearContents()
        board.writeObjects([NSURL(fileURLWithPath: "/tmp/a.png"), NSURL(fileURLWithPath: "/tmp/b.pdf")] as [NSURL])
        var err: NSString? = nil
        provider.compressFiles(board, userData: "", error: &err)
        T.expectEqual(got?.count, 2)
        T.expectNil(err)

        let empty = throwawayBoard()
        empty.clearContents()
        var err2: NSString? = nil
        provider.compressFiles(empty, userData: "", error: &err2)
        T.expect(err2 != nil, "empty board errors")
    }

    T.run("copy-paths service forwards newline-joined paths") {
        let provider = ServicesProvider()
        var got: String? = nil
        provider.onCopyPOSIXPaths = { got = $0 }
        let board = throwawayBoard()
        board.clearContents()
        board.writeObjects([NSURL(fileURLWithPath: "/tmp/a b.png"), NSURL(fileURLWithPath: "/tmp/c")] as [NSURL])
        var err: NSString? = nil
        provider.copyPOSIXPaths(board, userData: "", error: &err)
        T.expectEqual(got, "/tmp/a b.png\n/tmp/c")
        T.expectNil(err)
    }

    T.run("terminal/new-file services resolve folders, files fall to parent") {
        let provider = ServicesProvider()
        var termGot: URL? = nil
        var newGot: URL? = nil
        provider.onOpenInTerminal = { termGot = $0 }
        provider.onNewFileHere = { newGot = $0 }
        let dir = FileManager.default.temporaryDirectory
        let board = throwawayBoard()
        board.clearContents()
        board.writeObjects([dir as NSURL] as [NSURL])
        var err: NSString? = nil
        provider.openInTerminal(board, userData: "", error: &err)
        provider.newFileHere(board, userData: "", error: &err)
        T.expectEqual(termGot, dir)
        T.expectEqual(newGot, dir)
        T.expectNil(err)
        // A file means "here" = its parent.
        let file = dir.appendingPathComponent("utilix-svc-probe.txt")
        try? "x".write(to: file, atomically: true, encoding: .utf8)
        let board2 = throwawayBoard()
        board2.clearContents()
        board2.writeObjects([file as NSURL] as [NSURL])
        provider.openInTerminal(board2, userData: "", error: &err)
        T.expectEqual(termGot, dir)
        try? FileManager.default.removeItem(at: file)
    }

    T.run("hidden-files service fires with no input") {
        let provider = ServicesProvider()
        var fired = false
        provider.onToggleHiddenFiles = { fired = true }
        let board = throwawayBoard()
        board.clearContents()
        var err: NSString? = nil
        provider.toggleHiddenFiles(board, userData: "", error: &err)
        T.expect(fired)
        T.expectNil(err)
    }

    T.run("unique file name skips taken siblings") {
        T.expectEqual(ServicesProvider.uniqueFileName(base: "Untitled", ext: nil, taken: []), "Untitled")
        T.expectEqual(ServicesProvider.uniqueFileName(base: "Untitled", ext: nil, taken: ["Untitled"]), "Untitled 2")
        T.expectEqual(ServicesProvider.uniqueFileName(
            base: "Untitled", ext: nil, taken: ["Untitled", "Untitled 2"]), "Untitled 3")
        T.expectEqual(ServicesProvider.uniqueFileName(base: "Note", ext: "md", taken: ["Note.md"]), "Note 2.md")
    }

    T.run("hidden-files state parses honestly, fail-closed to hidden") {
        T.expect(ServicesProvider.hiddenFilesShown(from: "1\n"))
        T.expectFalse(ServicesProvider.hiddenFilesShown(from: "0\n"))
        T.expectFalse(ServicesProvider.hiddenFilesShown(from: nil))
        T.expectFalse(ServicesProvider.hiddenFilesShown(from: "garbage"))
        T.expectEqual(ServicesProvider.hiddenFilesWriteArgv(shown: true),
                      ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", "YES"])
        T.expectEqual(ServicesProvider.hiddenFilesWriteArgv(shown: false),
                      ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", "NO"])
    }

    T.run("posix paths join, empty is nil") {
        T.expectEqual(ServicesProvider.posixPathsText(for: [URL(fileURLWithPath: "/a")]),
                      "/a")
        T.expectNil(ServicesProvider.posixPathsText(for: []))
    }
}
#endif
