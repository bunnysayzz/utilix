import Foundation
#if DEBUG
@testable import UtilixCore

// Archive engine: format detection, tar argv, entry-path safety, and a REAL
// ZIP round-trip through the library (create -> list -> extract -> compare
// bytes) in a temp directory. The zip path moved off the command line in the
// depth-audit phase 3, and these are the checks that used to be impossible:
// the old code could only assert that `ditto` was invoked with the right argv,
// never that a damaged archive leaves nothing behind.
func runArchiveTests() {

    T.run("format detection reads multi-suffix first") {
        T.expectEqual(ArchiveEngine.detect(URL(fileURLWithPath: "/a/b.zip")), .zip)
        T.expectEqual(ArchiveEngine.detect(URL(fileURLWithPath: "/a/b.tar.gz")), .tarGz)
        T.expectEqual(ArchiveEngine.detect(URL(fileURLWithPath: "/a/b.tgz")), .tarGz)
        T.expectEqual(ArchiveEngine.detect(URL(fileURLWithPath: "/a/b.tar.bz2")), .tarBz2)
        T.expectEqual(ArchiveEngine.detect(URL(fileURLWithPath: "/a/b.tar")), .tar)
        T.expectEqual(ArchiveEngine.detect(URL(fileURLWithPath: "/a/b.rar")), .unsupported)
        T.expectEqual(ArchiveEngine.detect(URL(fileURLWithPath: "/a/b.7z")), .unsupported)
        T.expectFalse(ArchiveEngine.isArchive(URL(fileURLWithPath: "/a/b.rar")))
    }

    T.run("tar argv keeps the Apple CLI shapes") {
        T.expectEqual(ArchiveEngine.createTarArgv(sources: ["a.txt"], baseDir: "/tmp", dest: "/tmp/o.tar.gz", gzip: true),
                      ["-czf", "/tmp/o.tar.gz", "-C", "/tmp", "a.txt"])
        T.expectEqual(ArchiveEngine.extractTarArgv(archive: "/tmp/o.tar.gz", destDir: "/tmp/d"),
                      ["-xf", "/tmp/o.tar.gz", "-C", "/tmp/d"])
        T.expectEqual(ArchiveEngine.parseTarList("a.txt\ndir/b.txt\n\n"), ["a.txt", "dir/b.txt"])
    }

    T.run("entry paths that could escape the destination are refused") {
        // zip slip: the classic way an archive writes outside its own folder.
        T.expectFalse(ArchiveZip.isSafeEntryPath("../../evil"))
        T.expectFalse(ArchiveZip.isSafeEntryPath("dir/../../evil"))
        T.expectFalse(ArchiveZip.isSafeEntryPath("/etc/passwd"))
        T.expectFalse(ArchiveZip.isSafeEntryPath(""))
        T.expectFalse(ArchiveZip.isSafeEntryPath("a\u{0}b"))
        T.expect(ArchiveZip.isSafeEntryPath("dir/b.txt"))
        T.expect(ArchiveZip.isSafeEntryPath("a.txt"))
        // A dot-directory is not a traversal.
        T.expect(ArchiveZip.isSafeEntryPath(".config/app.json"))
    }

    T.run("unique sibling never overwrites") {
        let dir = FileManager.default.temporaryDirectory
        let first = ArchiveEngine.uniqueSibling(near: dir, name: "utilix-arch-test.zip")
        T.expectEqual(first.lastPathComponent, "utilix-arch-test.zip")
        try! Data("x".utf8).write(to: first)
        defer { try? FileManager.default.removeItem(at: first) }
        let second = ArchiveEngine.uniqueSibling(near: dir, name: "utilix-arch-test.zip")
        T.expect(second.lastPathComponent.contains(" 2."))
    }

    T.run("extract destinations never collide with an existing folder") {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("utilix-extract-" + UUID().uuidString)
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let archive = dir.appendingPathComponent("Photos.zip")
        let first = ArchiveEngine.uniqueExtractDir(for: archive)
        T.expectEqual(first.lastPathComponent, "Photos extracted")
        try! fm.createDirectory(at: first, withIntermediateDirectories: true)
        let second = ArchiveEngine.uniqueExtractDir(for: archive)
        T.expectEqual(second.lastPathComponent, "Photos extracted 2")
        // Nothing is created by asking: the zip path makes its own temp, and the
        // tar path creates what it is handed.
        T.expectFalse(fm.fileExists(atPath: second.path))
    }

    T.run("live zip round-trip: create, list with sizes, extract, compare bytes") {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("utilix-zip-" + UUID().uuidString)
        let src = root.appendingPathComponent("src")
        try! fm.createDirectory(at: src.appendingPathComponent("nested"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // Three files with content that any encoding mistake would damage, one of
        // them inside a directory so the tree walk is exercised.
        let body = "hello archive\nsecond line\n"
        try! body.write(to: src.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let payload = Data((0..<4096).map { UInt8($0 % 251) })
        try! payload.write(to: src.appendingPathComponent("nested/b.bin"))
        try! "c".write(to: src.appendingPathComponent("nested/c.txt"), atomically: true, encoding: .utf8)

        let dest = root.appendingPathComponent("out.zip")
        let sources = [src.appendingPathComponent("a.txt"), src.appendingPathComponent("nested")]
        var fractions: [Double] = []
        let count = try! ArchiveZip.create(sources: sources, baseDir: src, dest: dest,
                                          progress: { fraction, _ in fractions.append(fraction) })
        T.expect(fm.fileExists(atPath: dest.path), "the archive must exist after a successful create")
        T.expect(count >= 4, "a.txt, nested/, nested/b.bin and nested/c.txt are at least four entries")
        T.expectEqual(fractions.count, count, "one progress report per entry")
        T.expect(fractions.last.map { $0 > 0.99 } == true, "progress must reach the end")
        T.expect(fractions == fractions.sorted(), "progress must never go backwards")

        let members = try! ArchiveZip.list(dest)
        let paths = members.map { $0.path }
        T.expect(paths.contains("a.txt"), "listing lost a.txt: " + paths.joined(separator: ","))
        T.expect(paths.contains("nested/b.bin"), "listing lost a nested file: " + paths.joined(separator: ","))
        let binMember = try! T.unwrap(members.first { $0.path == "nested/b.bin" })
        T.expectEqual(binMember.uncompressedSize, Int64(payload.count), "a listed size must be the real size")
        T.expectFalse(binMember.isDirectory)
        T.expect(members.contains { $0.isDirectory }, "directories must be listed as directories")
        T.expect(members.first { $0.path == "nested/b.bin" }?.displayLine.contains("nested/b.bin") == true)

        let out = root.appendingPathComponent("extracted")
        try! ArchiveZip.extract(dest, into: out, progress: { _, _ in })
        T.expectEqual(try! String(contentsOf: out.appendingPathComponent("a.txt"), encoding: .utf8), body)
        T.expectEqual(try! Data(contentsOf: out.appendingPathComponent("nested/b.bin")), payload,
                      "extracted bytes must match the source exactly")
        T.expectEqual(try! String(contentsOf: out.appendingPathComponent("nested/c.txt"), encoding: .utf8), "c")
        // The temp directory is gone: the only thing left is the real output.
        let leftovers = (try! fm.contentsOfDirectory(atPath: root.path))
            .filter { $0.hasPrefix(ArchiveZip.tempPrefix) }
        T.expect(leftovers.isEmpty, "extraction left temp directories behind: " + leftovers.joined(separator: ","))
    }

    T.run("a damaged archive changes nothing on disk") {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("utilix-badzip-" + UUID().uuidString)
        try! fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let fake = root.appendingPathComponent("broken.zip")
        try! Data(repeating: 0x41, count: 2048).write(to: fake)

        do {
            _ = try ArchiveZip.list(fake)
            T.fail("listing a non-archive must refuse")
        } catch let error as ArchiveZipError {
            let reason = error.errorDescription ?? ""
            T.expect(error == .damaged("broken.zip"), "expected a damaged refusal, got " + String(describing: error))
            T.expect(reason.contains("broken.zip"), "the refusal must name the file, got: " + reason)
        } catch {
            T.fail("unexpected error type: " + String(describing: error))
        }

        let out = root.appendingPathComponent("extracted")
        do {
            _ = try ArchiveZip.extract(fake, into: out)
            T.fail("extracting a non-archive must refuse")
        } catch let error as ArchiveZipError {
            T.expect(error == .damaged("broken.zip"))
        } catch {
            T.fail("unexpected error type: " + String(describing: error))
        }
        T.expectFalse(fm.fileExists(atPath: out.path), "a failed extract must not create the destination")
        let leftovers = (try! fm.contentsOfDirectory(atPath: root.path))
            .filter { $0.hasPrefix(ArchiveZip.tempPrefix) }
        T.expect(leftovers.isEmpty, "a failed extract must clean up its temp directory: " + leftovers.joined(separator: ","))
    }

    T.run("a cancelled create removes its partial archive") {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("utilix-cancelzip-" + UUID().uuidString)
        let src = root.appendingPathComponent("src")
        try! fm.createDirectory(at: src, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for index in 0..<4 {
            let name = "f" + String(index) + ".txt"
            try! ("file " + String(index)).write(to: src.appendingPathComponent(name),
                                                 atomically: true, encoding: .utf8)
        }
        // Setup check first: a cancel test that fails to cancel is meaningless if
        // the files it stages were never written.
        let firstFile = src.appendingPathComponent("f0.txt")
        T.expect(fm.fileExists(atPath: firstFile.path), "setup: f0.txt must exist at " + firstFile.path)

        let dest = root.appendingPathComponent("out.zip")
        var seen = 0
        do {
            _ = try ArchiveZip.create(sources: [firstFile, src.appendingPathComponent("f1.txt")],
                                      baseDir: src,
                                      dest: dest,
                                      progress: { _, _ in seen += 1 },
                                      shouldCancel: { seen >= 1 })
            T.fail("a cancelled create must throw")
        } catch let error as ArchiveZipError {
            T.expectEqual(error, .cancelled)
        } catch {
            T.fail("unexpected error type: " + String(describing: error))
        }
        T.expectFalse(fm.fileExists(atPath: dest.path),
                      "a cancelled create must not leave a partial .zip that looks complete")
    }

    T.run("extract refuses to merge into a folder that already has content") {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("utilix-merge-" + UUID().uuidString)
        let src = root.appendingPathComponent("src")
        try! fm.createDirectory(at: src, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try! "x".write(to: src.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let dest = root.appendingPathComponent("out.zip")
        _ = try! ArchiveZip.create(sources: [src.appendingPathComponent("a.txt")], baseDir: src, dest: dest)

        let occupied = root.appendingPathComponent("occupied")
        try! fm.createDirectory(at: occupied, withIntermediateDirectories: true)
        try! "keep me".write(to: occupied.appendingPathComponent("existing.txt"),
                             atomically: true, encoding: .utf8)
        do {
            _ = try ArchiveZip.extract(dest, into: occupied)
            T.fail("extracting into a non-empty folder must refuse rather than blend the two")
        } catch let error as ArchiveZipError {
            T.expectEqual(error, .destinationExists("occupied"))
        } catch {
            T.fail("unexpected error type: " + String(describing: error))
        }
        // The refusal must not have touched what was already there.
        T.expectEqual(try! String(contentsOf: occupied.appendingPathComponent("existing.txt"), encoding: .utf8),
                      "keep me")
    }

    T.run("live tar round-trip through the Apple CLI") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("utilix-tar-" + UUID().uuidString)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try! "hello".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let tarDest = dir.appendingPathComponent("o.tar.gz").path
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ArchiveEngine.createTarArgv(sources: ["a.txt"], baseDir: dir.path, dest: tarDest, gzip: true)
        tar.standardOutput = Pipe()
        tar.standardError = FileHandle.nullDevice
        try! MonitorProcess.run(tar, timeout: 20)
        let tarOut = dir.appendingPathComponent("tout")
        try! FileManager.default.createDirectory(at: tarOut, withIntermediateDirectories: true)
        let untar = Process()
        untar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        untar.arguments = ArchiveEngine.extractTarArgv(archive: tarDest, destDir: tarOut.path)
        untar.standardOutput = Pipe()
        untar.standardError = FileHandle.nullDevice
        try! MonitorProcess.run(untar, timeout: 20)
        T.expectEqual(try! String(contentsOf: tarOut.appendingPathComponent("a.txt"), encoding: .utf8), "hello")
    }
}
#endif
