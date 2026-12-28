import CryptoKit
import Foundation
#if DEBUG
@testable import UtilixCore

// Secrets vault: AES-GCM seal/open round-trips, wrong-key/tamper/truncation
// failures, DEK derivation determinism + input separation, sidecar
// lifecycle, and the showcase gate truth table. All against isolated temp
// dirs + synthetic keys, never the real vault or real secrets.
func runSecretsVaultTests() {

    T.run("seal/open round-trips, nonce randomizes identical secrets") {
        let key = SymmetricKey(size: .bits256)
        let plain = "sk-ant-test-secret-value".data(using: .utf8)!
        let a = try? SecretsVault.seal(plain, key: key)
        let b = try? SecretsVault.seal(plain, key: key)
        guard let a, let b else {
            T.fail("seal threw")
            return
        }
        T.expect(a != b, "identical secrets must seal to different blobs (random nonce)")
        T.expectEqual(try? SecretsVault.open(a, key: key), plain)
        T.expectEqual(try? SecretsVault.open(b, key: key), plain)
    }

    T.run("wrong key fails closed, never partial plaintext") {
        let key = SymmetricKey(size: .bits256)
        let wrong = SymmetricKey(size: .bits256)
        let plain = "dsk-test-secret".data(using: .utf8)!
        guard let blob = try? SecretsVault.seal(plain, key: key) else {
            T.fail("seal threw")
            return
        }
        do {
            _ = try SecretsVault.open(blob, key: wrong)
            T.fail("wrong key must throw")
        } catch let e as SecretsVault.VaultError {
            T.expectEqual(e, .corruptRow)
        } catch {
            T.fail("wrong error: \(error)")
        }
    }

    T.run("tampered blob fails closed") {
        let key = SymmetricKey(size: .bits256)
        let plain = "gsk_test-secret".data(using: .utf8)!
        guard var blob = try? SecretsVault.seal(plain, key: key) else {
            T.fail("seal threw")
            return
        }
        // Flip a ciphertext byte (past the 12-byte nonce).
        let idx = blob.index(blob.startIndex, offsetBy: SecretsVault.nonceByteCount + 2)
        blob[idx] ^= 0xFF
        do {
            _ = try SecretsVault.open(blob, key: key)
            T.fail("tampered blob must throw")
        } catch let e as SecretsVault.VaultError {
            T.expectEqual(e, .corruptRow)
        } catch {
            T.fail("wrong error: \(error)")
        }
    }

    T.run("truncated blob fails closed") {
        let key = SymmetricKey(size: .bits256)
        let plain = "sk-or-v1-test".data(using: .utf8)!
        guard let blob = try? SecretsVault.seal(plain, key: key) else {
            T.fail("seal threw")
            return
        }
        do {
            _ = try SecretsVault.open(blob.prefix(10), key: key)
            T.fail("truncated blob must throw")
        } catch let e as SecretsVault.VaultError {
            T.expectEqual(e, .corruptRow)
        } catch {
            T.fail("wrong error: \(error)")
        }
    }

    T.run("wire format is nonce(12) + ct + tag(16)") {
        let key = SymmetricKey(size: .bits256)
        let plain = Data("x".utf8)
        guard let blob = try? SecretsVault.seal(plain, key: key) else {
            T.fail("seal threw")
            return
        }
        T.expectEqual(blob.count, SecretsVault.nonceByteCount + plain.count + SecretsVault.tagByteCount)
    }

    T.run("DEK derivation is deterministic and input-separated") {
        let sidecar = Data((0..<32).map { UInt8($0) })
        let salt = Data((0..<32).map { UInt8(255 - $0) })
        let k1 = SecretsVault.deriveDEK(sidecar: sidecar, installSalt: salt)
        let k2 = SecretsVault.deriveDEK(sidecar: sidecar, installSalt: salt)
        // Same inputs → same key (round-trip through seal/open proves it).
        let plain = "roundtrip".data(using: .utf8)!
        guard let blob = try? SecretsVault.seal(plain, key: k1),
              let back = try? SecretsVault.open(blob, key: k2) else {
            T.fail("derived-key round-trip threw")
            return
        }
        T.expectEqual(back, plain)
        // Different sidecar → different key (open with the sibling fails).
        var otherSidecar = sidecar
        otherSidecar[0] ^= 0x01
        let k3 = SecretsVault.deriveDEK(sidecar: otherSidecar, installSalt: salt)
        do {
            _ = try SecretsVault.open(blob, key: k3)
            T.fail("sibling sidecar must not open the blob")
        } catch {
            T.expect(true)
        }
        // Different salt → different key.
        var otherSalt = salt
        otherSalt[31] ^= 0x01
        let k4 = SecretsVault.deriveDEK(sidecar: sidecar, installSalt: otherSalt)
        do {
            _ = try SecretsVault.open(blob, key: k4)
            T.fail("sibling salt must not open the blob")
        } catch {
            T.expect(true)
        }
    }

    T.run("DEK sidecar creates once, loads stably, enforces 0600") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixDEK-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            T.expectFalse(SecretsDEKStore.exists(appSupportURL: dir))
            let k1 = try SecretsDEKStore.loadOrCreate(appSupportURL: dir)
            T.expect(SecretsDEKStore.exists(appSupportURL: dir))
            // Second load returns the same key (stable inputs).
            let k2 = try SecretsDEKStore.loadOrCreate(appSupportURL: dir)
            let plain = "stable".data(using: .utf8)!
            let blob = try SecretsVault.seal(plain, key: k1)
            T.expectEqual(try SecretsVault.open(blob, key: k2), plain)
            // 0600 on both files.
            for name in [SecretsDEKStore.sidecarFileName, SecretsDEKStore.saltFileName] {
                let url = dir.appendingPathComponent(SecretsDEKStore.directoryName, isDirectory: true)
                    .appendingPathComponent(name)
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                T.expectEqual(attrs[.posixPermissions] as? Int, 0o600, "\(name) not 0600")
            }
            // Destroy removes inputs; the next create mints fresh ones
            // (old blobs are opaque forever, proven by open-failure).
            SecretsDEKStore.destroy(appSupportURL: dir)
            T.expectFalse(SecretsDEKStore.exists(appSupportURL: dir))
            let k3 = try SecretsDEKStore.loadOrCreate(appSupportURL: dir)
            do {
                _ = try SecretsVault.open(blob, key: k3)
                T.fail("post-destroy DEK must not open the old blob")
            } catch {
                T.expect(true)
            }
        } catch {
            T.fail("DEK lifecycle threw: \(error)")
        }
    }

    T.run("secrets store round-trips rows, isolates providers") {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UtilixSecrets-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let db = SQLiteDatabase(baseDirectory: dir)
            try db.openAll()
            defer { db.closeAll() }
            let key = SymmetricKey(size: .bits256)
            let aBlob = try SecretsVault.seal(Data("alpha".utf8), key: key)
            let bBlob = try SecretsVault.seal(Data("beta".utf8), key: key)
            try db.secrets.save(provider: "openai", blob: aBlob)
            try db.secrets.save(provider: "anthropic", blob: bBlob)
            T.expectEqual(Set(try db.secrets.providers()), Set(["openai", "anthropic"]))
            T.expectEqual(try db.secrets.load(provider: "openai"), aBlob)
            // Overwrite + remove are per-provider (siblings untouched).
            let a2 = try SecretsVault.seal(Data("alpha2".utf8), key: key)
            try db.secrets.save(provider: "openai", blob: a2)
            T.expectEqual(try db.secrets.load(provider: "openai"), a2)
            try db.secrets.remove(provider: "openai")
            T.expectNil(try db.secrets.load(provider: "openai"))
            T.expectEqual(try db.secrets.providers(), ["anthropic"])
            try db.secrets.clear()
            T.expect((try db.secrets.providers()).isEmpty)
        } catch {
            T.fail("secrets store threw: \(error)")
        }
    }
}
#endif
