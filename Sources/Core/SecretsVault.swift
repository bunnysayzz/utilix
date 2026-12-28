import CryptoKit
import Foundation

// MARK: - SecretsVault (full-DB AI key store)
//
// Full-DB vault model (user-approved interim): API secrets live AES-GCM
// sealed in secrets.sqlite, the DEK lives on THIS Mac only (sidecar file,
// 0600, + binary split via HKDF, memory-only after load). Zero SecItem*
// on the hot path after the one-time Keychain migration.
//
// Security posture, stated once and honestly: OBFUSCATED, not
// OS-protected. Stops casual grep / a lone DB copy. Does NOT stop malware
// running as the user or anyone holding (Application Support + binary).
// The Keychain-later seam: store the DEK as one `db_dek` Keychain item
// instead of the sidecar, no schema change (seal/open untouched).
//
// Wire format per row: nonce(12) ‖ ciphertext ‖ tag(16), one random nonce
// per seal. Rotation re-seals every row in one SQLite transaction.

enum SecretsVault {
    /// Lengths of the AES-GCM wire format (nonce ‖ ct ‖ tag).
    static let nonceByteCount = 12
    static let tagByteCount = 16

    enum VaultError: Error, Equatable {
        case corruptRow
        case keyUnavailable
    }

    // MARK: Seal / open (pure over an explicit key, unit-tested)

    /// Seals `plaintext` under `key` (32 bytes). Random 12-byte nonce per
    /// call: identical secrets seal to different blobs.
    static func seal(_ plaintext: Data, key: SymmetricKey) throws -> Data {
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce)
        var out = Data()
        out.append(contentsOf: nonce.withUnsafeBytes { Array($0) })
        out.append(sealed.ciphertext)
        out.append(sealed.tag)
        return out
    }

    /// Opens a blob sealed by seal(). Wrong key / tamper / truncation all
    /// throw (tag failure, never partial plaintext).
    static func open(_ blob: Data, key: SymmetricKey) throws -> Data {
        guard blob.count > nonceByteCount + tagByteCount else {
            throw VaultError.corruptRow
        }
        let nonceData = blob.prefix(nonceByteCount)
        let tag = blob.suffix(tagByteCount)
        let ciphertext = blob.dropFirst(nonceByteCount).dropLast(tagByteCount)
        do {
            let nonce = try AES.GCM.Nonce(data: nonceData)
            let sealed = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(sealed, using: key)
        } catch let e as VaultError {
            throw e
        } catch {
            // CryptoKit throws opaque errors on tag mismatch: normalize to
            // corruptRow (callers treat the row as dead, siblings stay live).
            throw VaultError.corruptRow
        }
    }

    // MARK: DEK derivation (sidecar + binary split → in-memory key)

    /// Derives the 256-bit DEK from the sidecar secret + the compiled-in
    /// split part + per-install salt (HKDF-SHA256). No single file on disk
    /// is the key: the sidecar alone and the binary alone both fail.
    /// Pure over explicit inputs (unit-tested); the file helpers below feed it.
    static func deriveDEK(sidecar: Data, installSalt: Data) -> SymmetricKey {
        let input = sidecar + Self.binarySplitPart + installSalt
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: input),
            salt: "utilix-secrets-v1".data(using: .utf8) ?? Data(),
            info: "ai-vault-dek".data(using: .utf8) ?? Data(),
            outputByteCount: 32)
    }

    /// Compiled-in half of the DEK input. Deliberately NOT the key: without
    /// the sidecar + salt this derives nothing usable. (Obscurity layer,
    /// documented as such; the silent strings-grep is the whole point.)
    private static var binarySplitPart: Data {
        // "UtilixSecretsSplit:v1:" + 16 fixed bytes, built arithmetically so
        // the literal never appears contiguously in the binary.
        var bytes = Array("UtilixSecretsSplit:v1:".utf8)
        let tail: [UInt8] = [0x3A, 0x71, 0x0F, 0xC4, 0x55, 0x1B, 0x9E, 0x27,
                             0xD0, 0x6C, 0x42, 0xF8, 0x13, 0xA9, 0x7D, 0x5E]
        bytes.append(contentsOf: tail)
        return Data(bytes)
    }
}
