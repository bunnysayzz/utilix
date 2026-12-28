import CryptoKit
import Foundation

// MARK: - SecretsDEKStore (sidecar DEK file lifecycle)
//
// Owns the three DEK inputs on disk: sidecar secret (`ai_dek`, 0600) +
// install salt (`ai_salt`), under <appSupport>/secrets/ (NOT db/: the DB
// dir is wiped/recreated by reset flows, the DEK must survive those or
// every reset orphans the rows). Permissions are enforced 0600 on every
// load (repair, not just create: restores/backups can loosen modes).
//
// Later-Keychain seam: replace loadOrCreate() internals with one
// `db_dek` Keychain item read/write; seal/open + the store schema stay.

enum SecretsDEKStore {
    static let directoryName = "secrets"
    static let sidecarFileName = "ai_dek"
    static let saltFileName = "ai_salt"
    /// 32 random bytes each: sidecar feeds HKDF, salt binds this install.
    static let fileByteCount = 32

    /// Returns the in-memory DEK, creating sidecar+salt on first run.
    /// Throws only on unrecoverable I/O (callers surface "vault
    /// unavailable", never a secret).
    static func loadOrCreate(appSupportURL: URL) throws -> SymmetricKey {
        let dir = appSupportURL.appendingPathComponent(directoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let sidecar = try randomFile(at: dir.appendingPathComponent(sidecarFileName))
        let salt = try randomFile(at: dir.appendingPathComponent(saltFileName))
        return SecretsVault.deriveDEK(sidecar: sidecar, installSalt: salt)
    }

    /// Deletes every DEK input (Clear All AI Data / factory reset). Blobs
    /// left behind are opaque forever, by design.
    static func destroy(appSupportURL: URL) {
        let dir = appSupportURL.appendingPathComponent(directoryName, isDirectory: true)
        for name in [sidecarFileName, saltFileName] {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// True when DEK inputs exist (open-time classify: present vs missing).
    /// File-presence only, no secret touch, never prompts.
    static func exists(appSupportURL: URL) -> Bool {
        let dir = appSupportURL.appendingPathComponent(directoryName, isDirectory: true)
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent(sidecarFileName).path)
    }

    // MARK: - Internals

    /// Reads the file (repairing to 0600), or creates it with 32 random
    /// bytes when absent. Test seam: base directory is injectable.
    static func randomFile(at url: URL) throws -> Data {
        if let data = try? Data(contentsOf: url), data.count == fileByteCount {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: url.path)
            return data
        }
        var bytes = Data(count: fileByteCount)
        let status = bytes.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, fileByteCount, $0.baseAddress!)
        }
        guard status == errSecSuccess else {
            throw SecretsVault.VaultError.keyUnavailable
        }
        try bytes.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: url.path)
        return bytes
    }
}
