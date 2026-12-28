import Foundation

// MARK: - Archive engine (tar via Apple CLIs; zip moved to ArchiveZip)
//
// ZIP now runs through ArchiveZip (weichsel/ZIPFoundation): the CLI could report
// no progress and its failures left half-written output on disk, which is not
// acceptable for the operation that touches the user's files. What stays here is
// the tar family, which has no equivalent library in the dependency set:
// `/usr/bin/tar` handles .tar, .tar.gz and .tar.bz2 in one argv shape, and it is
// an Apple-shipped tool that has not changed in decades.
//
// RAR/7Z stay out on purpose (no-bundled-binaries rule): they refuse honestly
// with the Keka pointer instead of a broken half-extract. Pure argv builders +
// parsers (unit-tested); execution lives in the pane via MonitorProcess.
enum ArchiveEngine {
    enum Format {
        case zip, tarGz, tarBz2, tar, unsupported
    }

    /// Detects by extension (multi-suffix first: .tar.gz before .gz).
    static func detect(_ url: URL) -> Format {
        let name = url.lastPathComponent.lowercased()
        if name.hasSuffix(".zip") { return .zip }
        if name.hasSuffix(".tar.gz") || name.hasSuffix(".tgz") { return .tarGz }
        if name.hasSuffix(".tar.bz2") || name.hasSuffix(".tbz") { return .tarBz2 }
        if name.hasSuffix(".tar") { return .tar }
        return .unsupported
    }

    static func isArchive(_ url: URL) -> Bool {
        detect(url) != .unsupported
    }

    /// tar create argv (gzip when asked; -C keeps names relative).
    static func createTarArgv(sources: [String], baseDir: String, dest: String, gzip: Bool) -> [String] {
        (gzip ? ["-czf", dest] : ["-cf", dest]) + ["-C", baseDir] + sources
    }

    /// tar extract argv (auto-detects compression, -x alone suffices).
    static func extractTarArgv(archive: String, destDir: String) -> [String] {
        ["-xf", archive, "-C", destDir]
    }

    /// `tar -tf` listing: one path per line, verbatim.
    static func parseTarList(_ output: String) -> [String] {
        output.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Sibling output that never overwrites: "Photos.zip", "Photos 2.zip".
    static func uniqueSibling(near dir: URL, name: String) -> URL {
        let candidate = dir.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var i = 2
        while true {
            let next = dir.appendingPathComponent("\(stem) \(i).\(ext)")
            if !FileManager.default.fileExists(atPath: next.path) { return next }
            i += 1
        }
    }

    /// Extract destination: "<archive-stem> extracted" beside the archive, and
    /// " 2", " 3"… when that already exists. Returning a fresh path instead of
    /// merging into an old folder is the difference between "extract again" and
    /// "silently blend two archives" (ArchiveZip refuses a non-empty target, so
    /// this has to hand it one that is free).
    ///
    /// Not created here: ArchiveZip creates its own temp directory and moves it
    /// into place, and the tar path makes the directory it is handed.
    static func uniqueExtractDir(for archive: URL) -> URL {
        let dir = archive.deletingLastPathComponent()
        let stem = archive.deletingPathExtension().lastPathComponent
        var candidate = dir.appendingPathComponent("\(stem) extracted")
        var i = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(stem) extracted \(i)")
            i += 1
        }
        return candidate
    }
}
