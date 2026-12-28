import CryptoKit
import Foundation

// MARK: - File hash engine
//
// Input is a pasted file path (plain, quoted, or file:// URI). Streams the
// file in 1MB chunks through SHA-256 + SHA-1 + MD5 in one pass, so large
// files never blow memory. Directories refuse honestly; missing files say
// so; files over the cap refuse instead of churning for minutes.
enum FileHashEngine {
    static let chunkSize = 1 << 20
    static let maxBytes: UInt64 = 2 << 30 // 2GB: beyond this, use Terminal

    /// Accepts plain paths, "quoted paths", ~/tilde, and file:// URIs.
    static func resolvePath(_ input: String) -> String {
        var path = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if (path.hasPrefix("\"") && path.hasSuffix("\"")) ||
           (path.hasPrefix("'") && path.hasSuffix("'")) {
            path = String(path.dropFirst().dropLast())
        }
        if path.lowercased().hasPrefix("file://"),
           let url = URL(string: path), url.isFileURL {
            return url.path
        }
        if path.hasPrefix("~/"),
           let home = ProcessInfo.processInfo.environment["HOME"] {
            return home + String(path.dropFirst(1))
        }
        return (path as NSString).expandingTildeInPath
    }

    /// Pure formatter (unit-tested): hex lines for the three digests.
    static func render(sha256: String, sha1: String, md5: String) -> String {
        "SHA-256: \(sha256)\nSHA-1:   \(sha1)\nMD5:     \(md5)"
    }

    static func hashFile(atPath path: String) throws -> String {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
            throw DevToolsError.message("No file at that path")
        }
        guard !isDir.boolValue else {
            throw DevToolsError.message("That's a folder, not a file")
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attrs?[.size] as? UInt64) ?? 0
        guard size <= maxBytes else {
            throw DevToolsError.message("File is over 2GB, hash it in Terminal instead")
        }
        guard let handle = FileHandle(forReadingAtPath: path) else {
            throw DevToolsError.message("Couldn't open the file (permissions?)")
        }
        defer { try? handle.close() }
        var h256 = SHA256()
        var h1 = Insecure.SHA1()
        var hmd5 = Insecure.MD5()
        while true {
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            h256.update(data: chunk)
            h1.update(data: chunk)
            hmd5.update(data: chunk)
        }
        return render(
            sha256: h256.finalize().map { String(format: "%02x", $0) }.joined(),
            sha1: h1.finalize().map { String(format: "%02x", $0) }.joined(),
            md5: hmd5.finalize().map { String(format: "%02x", $0) }.joined())
    }

    /// Registry entry point: resolve, then stream.
    static func renderPath(_ input: String) throws -> String {
        let path = resolvePath(input)
        guard !path.isEmpty else {
            throw DevToolsError.message("Paste a file path")
        }
        return try hashFile(atPath: path)
    }
}
