import Foundation
import ZIPFoundation

// MARK: - ArchiveZip
//
// ZIP create / list / extract on weichsel/ZIPFoundation (MIT, pure Swift over
// Apple's libcompression). It replaces the `ditto`/`unzip` CLI path, and the
// reason is not taste: a CLI child cannot report progress, and its failures left
// a half-written .zip or a half-extracted tree on disk with no way to tell the
// user what completed.
//
// Three guarantees this layer adds, none of which the CLI could give:
//   1. **Nothing is written until it works.** Extract runs into a sibling temp
//      directory and is moved into place only after every entry is out, so a
//      damaged archive leaves the destination untouched.
//   2. **Cancellation leaves no debris.** A cancelled create removes its partial
//      .zip; a cancelled extract removes its temp tree.
//   3. **The destination is never merged into silently.** A non-empty target
//      refuses instead of blending two archives into one folder.
//
// Path safety is checked by hand (`isSafeEntryPath`) rather than trusted to the
// library: `../` in an entry name is how a zip escapes its own folder.

struct ArchiveMember: Equatable {
    var path: String
    var uncompressedSize: Int64
    var isDirectory: Bool

    /// Listing line: size only where a size means something.
    var displayLine: String {
        guard !isDirectory else { return path + "/" }
        return "\(path)  (\(ArchiveZip.byteText(uncompressedSize)))"
    }
}

enum ArchiveZipError: LocalizedError, Equatable {
    case noSources
    case destinationExists(String)
    case damaged(String)
    case unsafeEntry(String)
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noSources:
            return "Stage at least one file or folder."
        case .destinationExists(let name):
            return "\(name) already exists. Choose a different name."
        case .damaged(let name):
            return "\(name) could not be read. It may be damaged."
        case .unsafeEntry(let path):
            return "That archive contains an unsafe path (\(path)) and was not extracted."
        case .cancelled:
            return "Cancelled."
        case .failed(let reason):
            return reason
        }
    }
}

enum ArchiveZip {
    /// Finder's ditto compresses .zip members by default, so a stored-only
    /// archive would be a visible regression against the old path.
    static let compression: CompressionMethod = .deflate

    /// Temp directory prefix used while extracting (also what the tests look for
    /// when they assert that a failure cleaned up after itself).
    static let tempPrefix = ".utilix-extracting-"

    // MARK: Path safety (pure)

    /// An entry may only land inside the destination: no absolute paths, no
    /// `..`, no drive-ish prefixes, no NUL. This is zip's classic escape
    /// ("zip slip") and it is three lines to check, so it is checked here rather
    /// than assumed of the extractor.
    static func isSafeEntryPath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0") else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty else { return false }
        return !components.contains { $0 == ".." }
    }

    static func byteText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    // MARK: Members (filesystem walk)

    /// Every item to archive, as (file URL, path inside the archive), with
    /// parents before children. Sorted so the same input always produces the same
    /// archive (a byte-diffable result is worth one sort).
    static func members(sources: [URL], baseDir: URL) throws -> [(url: URL, path: String)] {
        var out: [(url: URL, path: String)] = []
        func walk(_ url: URL, path: String) throws {
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey])
            } catch {
                // Name the reason: "could not be read" with no cause is the kind
                // of message that sends the user hunting for a permissions
                // problem that is not there.
                throw ArchiveZipError.failed("\(path) could not be read (\(error.localizedDescription)).")
            }
            out.append((url, path))
            // Symlinks are stored as links, never followed: following one can
            // pull in a whole tree the user did not stage.
            guard values.isDirectory == true, values.isSymbolicLink != true else { return }
            let children = (try? FileManager.default.contentsOfDirectory(at: url,
                                                                        includingPropertiesForKeys: nil)) ?? []
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                try walk(child, path: path + "/" + child.lastPathComponent)
            }
        }
        for source in sources {
            try walk(source, path: source.lastPathComponent)
        }
        return out
    }

    // MARK: Create

    /// Creates a zip at `dest` (which must not exist) from `sources`, all of
    /// which share `baseDir`. Returns the number of entries written.
    @discardableResult
    static func create(sources: [URL],
                       baseDir: URL,
                       dest: URL,
                       progress: ((Double, String) -> Void)? = nil,
                       shouldCancel: (() -> Bool)? = nil) throws -> Int {
        guard !sources.isEmpty else { throw ArchiveZipError.noSources }
        guard !FileManager.default.fileExists(atPath: dest.path) else {
            throw ArchiveZipError.destinationExists(dest.lastPathComponent)
        }
        let items = try members(sources: sources, baseDir: baseDir)

        // A cancelled or failed create must not leave a readable-looking .zip.
        func cleanupAndThrow(_ error: Error) throws -> Never {
            try? FileManager.default.removeItem(at: dest)
            throw error
        }

        let archive: Archive
        do {
            archive = try Archive(url: dest, accessMode: .create)
        } catch {
            throw ArchiveZipError.failed("\(dest.lastPathComponent) could not be created here.")
        }

        for (index, item) in items.enumerated() {
            if shouldCancel?() == true { try cleanupAndThrow(ArchiveZipError.cancelled) }
            do {
                let path = item.path
                try archive.addEntry(with: path, fileURL: item.url, compressionMethod: compression)
            } catch {
                try cleanupAndThrow(ArchiveZipError.failed("\(item.path) could not be added."))
            }
            progress?(Double(index + 1) / Double(items.count), item.path)
        }
        return items.count
    }

    // MARK: List

    /// Archive contents in stored order. A zero-entry archive reads as damaged:
    /// the CLI version showed an empty list and let the user believe the file was
    /// empty when it was actually unreadable.
    static func list(_ archiveURL: URL) throws -> [ArchiveMember] {
        let archive: Archive
        do {
            archive = try Archive(url: archiveURL, accessMode: .read)
        } catch {
            throw ArchiveZipError.damaged(archiveURL.lastPathComponent)
        }
        var members: [ArchiveMember] = []
        for entry in archive {
            guard isSafeEntryPath(entry.path) else {
                throw ArchiveZipError.unsafeEntry(entry.path)
            }
            members.append(ArchiveMember(path: entry.path,
                                         uncompressedSize: Int64(clamping: entry.uncompressedSize),
                                         isDirectory: entry.type == .directory))
        }
        guard !members.isEmpty else { throw ArchiveZipError.damaged(archiveURL.lastPathComponent) }
        return members
    }

    // MARK: Extract

    /// Extracts `archiveURL` into `destDir`, which must not exist or must be
    /// empty. Everything lands in a sibling temp directory first and is moved in
    /// one step at the end, so a damaged archive (or a cancel) leaves nothing
    /// behind. Returns the directory that now holds the contents.
    @discardableResult
    static func extract(_ archiveURL: URL,
                        into destDir: URL,
                        progress: ((Double, String) -> Void)? = nil,
                        shouldCancel: (() -> Bool)? = nil) throws -> URL {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destDir.path) {
            let existing = (try? fileManager.contentsOfDirectory(atPath: destDir.path)) ?? []
            guard existing.isEmpty else {
                throw ArchiveZipError.destinationExists(destDir.lastPathComponent)
            }
        }
        let archive: Archive
        do {
            archive = try Archive(url: archiveURL, accessMode: .read)
        } catch {
            throw ArchiveZipError.damaged(archiveURL.lastPathComponent)
        }

        let temp = destDir.deletingLastPathComponent()
            .appendingPathComponent(tempPrefix + UUID().uuidString)
        try? fileManager.createDirectory(at: temp, withIntermediateDirectories: true)
        func cleanup(_ error: Error) throws -> Never {
            try? fileManager.removeItem(at: temp)
            throw error
        }

        let entries = Array(archive)
        for (index, entry) in entries.enumerated() {
            if shouldCancel?() == true { try cleanup(ArchiveZipError.cancelled) }
            guard isSafeEntryPath(entry.path) else { try cleanup(ArchiveZipError.unsafeEntry(entry.path)) }
            let target = temp.appendingPathComponent(entry.path)
            do {
                // Uncontained symlinks refused: a link pointing outside the
                // destination is the same escape by another name.
                _ = try archive.extract(entry, to: target, allowUncontainedSymlinks: false)
            } catch {
                try cleanup(ArchiveZipError.damaged(archiveURL.lastPathComponent))
            }
            progress?(Double(index + 1) / Double(max(entries.count, 1)), entry.path)
        }

        // Move into place. The destination is empty or absent at this point, so
        // this is the only step that touches it.
        do {
            if fileManager.fileExists(atPath: destDir.path) {
                try fileManager.removeItem(at: destDir)
            }
            try fileManager.moveItem(at: temp, to: destDir)
        } catch {
            try cleanup(ArchiveZipError.failed("Couldn't move the extracted files into place."))
        }
        return destDir
    }
}
