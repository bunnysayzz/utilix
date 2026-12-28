import Foundation
import Cocoa
import CryptoKit

class MemoryManager: ObservableObject {
    static let shared = MemoryManager()

    /// SQLite backend (S2 strangler): when non-nil, every save/load/clear
    /// routes to the per-domain SQLite stores and the JSON paths below are
    /// dead. Set by attachSQLiteDatabase (called once at startup AFTER the
    /// first-boot wipe). Tests inject isolated DBs the same way.
    private var sqlite: SQLiteDatabase?

    let appSupportURL: URL
    private let clipboardHistoryFile: URL
    private let snippetsFile: URL
    private let qrCodesFile: URL
    private let compressedFilesFile: URL
    private let settingsFile: URL
    private let chatSessionsFile: URL
    private let renameBatchesFile: URL
    private let backupDirectory: URL
    /// Persisted chat images (Phase C): `<sessionID>/<hash>.jpg`, referenced
    /// from SerializableChatMessage, never base64-in-JSON.
    let chatImagesDirectory: URL

    // Backup file paths for corruption recovery
    private let clipboardHistoryBackup: URL
    private let snippetsBackup: URL
    private let qrCodesBackup: URL
    private let compressedFilesBackup: URL
    private let settingsBackup: URL
    private let chatSessionsBackup: URL
    private let renameBatchesBackup: URL

    /// Stores that failed integrity (primary+backup unreadable, excluding
    /// missing-file fresh installs). Utilities suppresses the first-run
    /// auto-save when non-empty so defaults never overwrite corrupt data.
    private(set) var corruptStores: Set<String> = []
    
    /// App code must use `MemoryManager.shared`; the injectable directory
    /// exists so tests can run against an isolated temporary location.
    /// Test builds (UtilixTestBuild) redirect to ~/Library/Application
    /// Support/UtilixTest via UTILIX_APPDATA_DIR (set by test/run_test.sh),
    /// so manual testing can never mutate production data (R8).
    init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            appSupportURL = baseDirectory
        } else if let override = ProcessInfo.processInfo.environment["UTILIX_APPDATA_DIR"],
                  !override.isEmpty {
            appSupportURL = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            // Get Application Support directory for Utilix
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            appSupportURL = appSupport.appendingPathComponent("Utilix")
        }
        backupDirectory = appSupportURL.appendingPathComponent("Backups")
        
        // Define file paths
        clipboardHistoryFile = appSupportURL.appendingPathComponent("clipboard_history.json")
        snippetsFile = appSupportURL.appendingPathComponent("snippets.json")
        qrCodesFile = appSupportURL.appendingPathComponent("qr_codes.json")
        compressedFilesFile = appSupportURL.appendingPathComponent("compressed_files.json")
        settingsFile = appSupportURL.appendingPathComponent("settings.json")
        chatSessionsFile = appSupportURL.appendingPathComponent("chat_sessions.json")
        renameBatchesFile = appSupportURL.appendingPathComponent("rename_batches.json")
        chatImagesDirectory = appSupportURL.appendingPathComponent("chat_images")
        
        // Define backup file paths
        clipboardHistoryBackup = backupDirectory.appendingPathComponent("clipboard_history_backup.json")
        snippetsBackup = backupDirectory.appendingPathComponent("snippets_backup.json")
        qrCodesBackup = backupDirectory.appendingPathComponent("qr_codes_backup.json")
        compressedFilesBackup = backupDirectory.appendingPathComponent("compressed_files_backup.json")
        settingsBackup = backupDirectory.appendingPathComponent("settings_backup.json")
        chatSessionsBackup = backupDirectory.appendingPathComponent("chat_sessions_backup.json")
        renameBatchesBackup = backupDirectory.appendingPathComponent("rename_batches_backup.json")
        
        // Create directories and initialize
        createAppSupportDirectory()
        createBackupDirectory()
        // S2 strangler: first boot with legacy JSON and no db/ wipes the old
        // world (Downloads backup first, see SQLiteFirstBootWipe), then the
        // SQLite backend attaches and JSON is never read again.
        if SQLiteFirstBootWipe.needsWipe(appSupportURL: appSupportURL) {
            SQLiteFirstBootWipe.run(appSupportURL: appSupportURL)
        }
        attachSQLiteDatabase()
        if sqlite == nil {
            performDataIntegrityCheck()
        }
    }

    /// Attaches the SQLite backend (db/ dir, 10 files, per-file integrity).
    /// Public for tests (isolated dirs). On failure the backend stays nil
    /// and the JSON paths below remain live (loud print, never silent).
    func attachSQLiteDatabase() {
        let db = SQLiteDatabase(baseDirectory: appSupportURL)
        do {
            try db.openAll()
            sqlite = db
            if !db.recreatedStores.isEmpty {
                corruptStores = db.recreatedStores
            }
        } catch {
            print("❌ SQLite backend failed to open (\(error)), staying on JSON")
            sqlite = nil
        }
    }

    /// Test seam: is the SQLite backend live?
    var usesSQLiteBackend: Bool { sqlite != nil }
    
    // MARK: - Directory Management
    private func createAppSupportDirectory() {
        do {
            try FileManager.default.createDirectory(at: appSupportURL, withIntermediateDirectories: true, attributes: nil)
            print("📁 Created Application Support directory: \(appSupportURL.path)")
        } catch {
            print("❌ Failed to create Application Support directory: \(error)")
            // Try to create with different permissions
            try? FileManager.default.createDirectory(at: appSupportURL, withIntermediateDirectories: true, attributes: [FileAttributeKey.posixPermissions: 0o755])
        }
    }
    
    private func createBackupDirectory() {
        do {
            try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true, attributes: nil)
            print("📁 Created backup directory: \(backupDirectory.path)")
        } catch {
            print("❌ Failed to create backup directory: \(error)")
        }
    }
    
    // MARK: - Data Integrity and Recovery
    private func performDataIntegrityCheck() {
        print("🔍 Performing data integrity check...")
        
        // Check clipboard history
        if !isFileValid(clipboardHistoryFile) {
            print("⚠️ Clipboard history file corrupted, attempting recovery...")
            recoverClipboardHistory()
        }
        
        // Check snippets
        if !isFileValid(snippetsFile) {
            print("⚠️ Snippets file corrupted, attempting recovery...")
            recoverSnippets()
        }
        
        // Check QR codes
        if !isFileValid(qrCodesFile) {
            print("⚠️ QR codes file corrupted, attempting recovery...")
            recoverQRCodes()
        }
        
        // Check compressed files
        if !isFileValid(compressedFilesFile) {
            print("⚠️ Compressed files corrupted, attempting recovery...")
            recoverCompressedFiles()
        }
        
        // Check settings
        if !isFileValid(settingsFile) {
            print("⚠️ Settings file corrupted, attempting recovery...")
            recoverSettings()
        }

        // Check rename batches
        if !isFileValid(renameBatchesFile) {
            print("⚠️ Rename batches corrupted, attempting recovery...")
            recoverRenameBatches()
        }

        print("✅ Data integrity check completed")
    }
    
    private func isFileValid(_ fileURL: URL) -> Bool {
        // Missing file = fresh install, not corruption (the old code logged
        // "corrupted, attempting recovery" on every first launch).
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return true }
        
        do {
            let data = try Data(contentsOf: fileURL)
            if fileURL.lastPathComponent.contains("clipboard") {
                // Accept both the current rich format and the legacy [String]
                // archive so a pre-upgrade file is not flagged as corrupt.
                guard decodeClipboardHistory(data) != nil else {
                    throw NSError(domain: "MemoryManager", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Clipboard history is not valid in either format"])
                }
            } else if fileURL.lastPathComponent.contains("snippets") {
                // Use backward-compatible validation for snippets. An empty
                // store (`[]`, 2 bytes) is valid, it used to log "corrupted"
                // on every launch for users with zero snippets.
                let snippets = loadSnippetsBackwardCompatible()
                return !snippets.isEmpty || isEmptyJSONArray(data)
            } else if fileURL.lastPathComponent.contains("qr_codes") {                // Use backward-compatible validation for QR codes (same
                // empty-store rule as snippets).
                let qrCodes = loadQRCodesBackwardCompatible()
                return !qrCodes.isEmpty || isEmptyJSONArray(data)
            } else if fileURL.lastPathComponent.contains("compressed") {
                // Previously fell through to `return true`, real corruption
                // never even warned at startup.
                guard (try? JSONDecoder().decode([CompressedFile].self, from: data)) != nil
                        || isEmptyJSONArray(data) else {
                    throw NSError(domain: "MemoryManager", code: 3,
                                  userInfo: [NSLocalizedDescriptionKey: "Compressed files list is not decodable"])
                }
            } else if fileURL.lastPathComponent.contains("rename_batches") {
                guard (try? JSONDecoder().decode([RenameBatch].self, from: data)) != nil
                        || isEmptyJSONArray(data) else {
                    throw NSError(domain: "MemoryManager", code: 4,
                                  userInfo: [NSLocalizedDescriptionKey: "Rename batches list is not decodable"])
                }
            } else if fileURL.lastPathComponent.contains("settings") {
                // Wrong-shaped JSON (`[]`, `"str"`) must fail loudly: the old
                // `as?` cast swallowed it as nil-without-throw, the loader
                // reset to defaults, and the backup was overwritten with them.
                guard (try JSONSerialization.jsonObject(with: data)) is [String: Any] else {
                    throw NSError(domain: "MemoryManager", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "Settings is valid JSON of the wrong shape"])
                }
            }
            return true
        } catch {
            print("❌ File validation failed for \(fileURL.lastPathComponent): \(error)")
            return false
        }
    }

    /// True for an empty JSON array (`[]`, whitespace tolerated), a
    /// legitimate empty store, not corruption.
    private func isEmptyJSONArray(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return text == "[]"
    }
    
    private func recoverClipboardHistory() {
        if let data = try? Data(contentsOf: clipboardHistoryBackup),
           let recovered = decodeClipboardHistory(data) {
            saveClipboardHistory(recovered)
            print("✅ Recovered clipboard history from backup")
        } else if FileManager.default.fileExists(atPath: clipboardHistoryFile.path) {
            // Primary exists but unreadable + no backup: quarantine so the
            // first-run auto-save doesn't persist empty defaults over it.
            corruptStores.insert("clipboardHistory")
            print("❌ No valid backup found for clipboard history")
        }
    }
    
    private func recoverSnippets() {
        if let recovered = loadSnippetsFromBackup() {
            saveSnippets(recovered)
            print("✅ Recovered snippets from backup")
        } else if FileManager.default.fileExists(atPath: snippetsFile.path) {
            corruptStores.insert("snippets")
            print("❌ No valid backup found for snippets")
        }
    }
    
    private func recoverQRCodes() {
        if let recovered = loadQRCodesFromBackup() {
            saveQRCodes(recovered)
            print("✅ Recovered QR codes from backup")
        } else if FileManager.default.fileExists(atPath: qrCodesFile.path) {
            corruptStores.insert("qrCodes")
            print("❌ No valid backup found for QR codes")
        }
    }
    
    private func recoverCompressedFiles() {
        if let recovered = loadCompressedFilesFromBackup() {
            saveCompressedFiles(recovered)
            print("✅ Recovered compressed files from backup")
        } else if FileManager.default.fileExists(atPath: compressedFilesFile.path) {
            corruptStores.insert("compressedFiles")
            print("❌ No valid backup found for compressed files")
        }
    }

    private func recoverRenameBatches() {
        if let data = try? Data(contentsOf: renameBatchesBackup),
           let recovered = try? JSONDecoder().decode([RenameBatch].self, from: data) {
            saveRenameBatches(recovered)
            print("✅ Recovered rename batches from backup")
        } else if FileManager.default.fileExists(atPath: renameBatchesFile.path) {
            corruptStores.insert("renameBatches")
            print("❌ No valid backup found for rename batches")
        }
    }
    
    private func recoverSettings() {
        if let recovered = loadFromBackup(settingsBackup) as? [String: Any] {
            saveSettings(recovered)
            print("✅ Recovered settings from backup")
        } else if FileManager.default.fileExists(atPath: settingsFile.path) {
            corruptStores.insert("settings")
            print("❌ No valid backup found for settings")
        }
    }
    
    private func loadFromBackup(_ backupURL: URL) -> Any? {
        do {
            let data = try Data(contentsOf: backupURL)
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            // R7: keep the reason in diagnostics (callers already report
            // which store failed); debug-only, release no-op.
            print("⚠️ Backup unreadable (\(backupURL.lastPathComponent)): \(error.localizedDescription)")
            return nil
        }
    }

    /// Restores backup over primary after a failed save. Copies to a temp
    /// sibling then atomically swaps (never deletes-then-copies: a crash in
    /// that window used to lose both primary and backup).
    private func restoreBackupFile(from backup: URL, to primary: URL) {
        let tmp = primary.deletingLastPathComponent()
            .appendingPathComponent(primary.lastPathComponent + ".restore-tmp")
        do {
            if FileManager.default.fileExists(atPath: tmp.path) {
                try FileManager.default.removeItem(at: tmp)
            }
            try FileManager.default.copyItem(at: backup, to: tmp)
            if FileManager.default.fileExists(atPath: primary.path) {
                try FileManager.default.removeItem(at: primary)
            }
            try FileManager.default.moveItem(at: tmp, to: primary)
            print("🔄 Recovered from backup after save failure")
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            print("❌ Backup restore also failed: \(error)")
        }
    }

    /// Removes a store file and its backup together. Clearing only the
    /// primary used to let the next corrupt-primary event resurrect data
    /// the user explicitly deleted.
    private func removeFileAndBackup(_ file: URL, backup: URL, label: String) {
        do {
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
            if FileManager.default.fileExists(atPath: backup.path) {
                try FileManager.default.removeItem(at: backup)
            }
            print("\(label) cleared from Application Support")
        } catch {
            print("❌ Failed to clear \(label): \(error)")
        }
    }
    
    private func loadSnippetsFromBackup() -> [Snippet]? {
        do {
            let data = try Data(contentsOf: snippetsBackup)
            let decoder = JSONDecoder()
            return try decoder.decode([Snippet].self, from: data)
        } catch {
            return nil
        }
    }
    
    private func loadQRCodesFromBackup() -> [QRCode]? {
        do {
            let data = try Data(contentsOf: qrCodesBackup)
            let decoder = JSONDecoder()
            return try decoder.decode([QRCode].self, from: data)
        } catch {
            return nil
        }
    }
    
    private func loadCompressedFilesFromBackup() -> [CompressedFile]? {
        do {
            let data = try Data(contentsOf: compressedFilesBackup)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            return try decoder.decode([CompressedFile].self, from: data)
        } catch {
            return nil
        }
    }
    
    // MARK: - Backward Compatible Snippet Loading
    private func loadSnippetsBackwardCompatible() -> [Snippet] {
        do {
            let data = try Data(contentsOf: snippetsFile)
            
            // First, try to decode as new format
            do {
                let decoder = JSONDecoder()
                let snippets = try decoder.decode([Snippet].self, from: data)
                print("📝 Loaded \(snippets.count) snippets using new format")
                return snippets
            } catch {
                print("📝 New format failed, trying old format: \(error)")
                
                // Try to decode as old format (without type field)
                if let jsonArray = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                    var snippets: [Snippet] = []
                    for snippetData in jsonArray {
                        if let title = snippetData["title"] as? String,
                           let content = snippetData["content"] as? String {
                            // Create new snippet with default type
                            let snippet = Snippet(title: title, type: .text, content: content)
                            snippets.append(snippet)
                        }
                    }
                    print("📝 Migrated \(snippets.count) snippets from old format")
                    
                    // Save the migrated data in new format
                    if !snippets.isEmpty {
                        saveSnippets(snippets)
                        print("📝 Saved migrated snippets in new format")
                    }
                    
                    return snippets
                }
            }
        } catch {
            print("📝 Failed to load snippets: \(error)")
        }
        
        return []
    }
    
    // MARK: - Backward Compatible QR Code Loading
    private func loadQRCodesBackwardCompatible() -> [QRCode] {
        do {
            let data = try Data(contentsOf: qrCodesFile)
            
            // First, try to decode as new format
            do {
                let decoder = JSONDecoder()
                let qrCodes = try decoder.decode([QRCode].self, from: data)
                print("📱 Loaded \(qrCodes.count) QR codes using new format")
                return qrCodes
            } catch {
                print("📱 New format failed, trying old format: \(error)")
                
                // Try to decode as old format (with potential invalid UUIDs)
                if let jsonArray = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                    var qrCodes: [QRCode] = []
                    for qrCodeData in jsonArray {
                        if let title = qrCodeData["title"] as? String,
                           let content = qrCodeData["content"] as? String {
                            
                            // Create new QR code with valid UUID
                            var qrCode = QRCode(title: title, content: content)
                            
                            // Copy over existing data if available
                            if let qrImageData = qrCodeData["qrImageData"] as? String,
                               let imageData = Data(base64Encoded: qrImageData) {
                                qrCode.qrImageData = imageData
                            }
                            
                            // Note: We can't copy createdAt since it's let in the QRCode struct
                            // The new QR code will have a new creation date, which is fine
                            
                            qrCodes.append(qrCode)
                        }
                    }
                    print("📱 Migrated \(qrCodes.count) QR codes from old format")
                    
                    // Save the migrated data in new format
                    if !qrCodes.isEmpty {
                        saveQRCodes(qrCodes)
                        print("📱 Saved migrated QR codes in new format")
                    }
                    
                    return qrCodes
                }
            }
        } catch {
            print("📱 Failed to load QR codes: \(error)")
        }
        
        return []
    }
    
    // MARK: - Clipboard History Management
    func saveClipboardHistory(_ history: [ClipboardItem]) {
        if let sqlite {
            do {
                try sqlite.clipboard.replaceAll(history)
                print("📋 Saved \(history.count) clipboard items to SQLite")
            } catch {
                print("❌ Failed to save clipboard history to SQLite: \(error)")
            }
            return
        }
        do {
            // Create backup before saving
            if FileManager.default.fileExists(atPath: clipboardHistoryFile.path) {
                // Remove existing backup first, copyItem throws if the destination exists
                if FileManager.default.fileExists(atPath: clipboardHistoryBackup.path) {
                    try FileManager.default.removeItem(at: clipboardHistoryBackup)
                }
                try FileManager.default.copyItem(at: clipboardHistoryFile, to: clipboardHistoryBackup)
            }
            
            let data = try JSONEncoder().encode(history)
            try data.write(to: clipboardHistoryFile, options: .atomic)
            print("📋 Saved \(history.count) clipboard items to Application Support")
        } catch {
            print("❌ Failed to save clipboard history: \(error)")
            // Try to recover from backup if save failed
            if FileManager.default.fileExists(atPath: clipboardHistoryBackup.path) {
                restoreBackupFile(from: clipboardHistoryBackup, to: clipboardHistoryFile)
            }
        }
    }

    /// Decodes a clipboard history file in either the current [ClipboardItem]
    /// format or the legacy plain-[String] archive.
    func decodeClipboardHistory(_ data: Data) -> [ClipboardItem]? {
        if let items = try? JSONDecoder().decode([ClipboardItem].self, from: data) {
            return items
        }
        if let legacy = try? JSONSerialization.jsonObject(with: data) as? [String] {
            return legacy.map { ClipboardItem(text: $0) }
        }
        return nil
    }
    
    func loadClipboardHistory() -> [ClipboardItem] {
        if let sqlite {
            do {
                let items = try sqlite.clipboard.loadAll()
                print("📋 Loaded \(items.count) clipboard items from SQLite")
                return items
            } catch {
                print("❌ Failed to load clipboard history from SQLite: \(error)")
                return []
            }
        }
        if let data = try? Data(contentsOf: clipboardHistoryFile),
           let items = decodeClipboardHistory(data) {
            print("📋 Loaded \(items.count) clipboard items from Application Support")
            return items
        }
        print("📋 Clipboard history missing or unreadable, attempting backup recovery...")
        if let backupData = try? Data(contentsOf: clipboardHistoryBackup),
           let items = decodeClipboardHistory(backupData) {
            print("✅ Recovered clipboard history from backup")
            return items
        }
        print("📋 Starting fresh with empty clipboard history")
        return []
    }
    
    func clearClipboardHistory() {
        if let sqlite {
            try? sqlite.clipboard.clear()
            print("📋 Cleared clipboard history (SQLite)")
            return
        }
        removeFileAndBackup(clipboardHistoryFile, backup: clipboardHistoryBackup, label: "📋 Cleared clipboard history")
    }
    
    // MARK: - Snippets Management
    func saveSnippets(_ snippets: [Snippet]) {
        if let sqlite {
            do {
                try sqlite.snippets.replaceAll(snippets)
                print("📝 Saved \(snippets.count) snippets to SQLite")
            } catch {
                print("❌ Failed to save snippets to SQLite: \(error)")
            }
            return
        }
        do {
            // Create backup before saving
            if FileManager.default.fileExists(atPath: snippetsFile.path) {
                // Remove existing backup first
                if FileManager.default.fileExists(atPath: snippetsBackup.path) {
                    try FileManager.default.removeItem(at: snippetsBackup)
                }
                try FileManager.default.copyItem(at: snippetsFile, to: snippetsBackup)
            }
            
            // Compact encoding (no .prettyPrinted): hot files are rewritten
            // on debounced background saves, so 20-30% smaller payloads
            // directly cut encode + write time. Still valid JSON on load.
            let encoder = JSONEncoder()
            let data = try encoder.encode(snippets)
            try data.write(to: snippetsFile, options: .atomic)
            print("📝 Saved \(snippets.count) snippets to Application Support")
        } catch {
            print("❌ Failed to save snippets: \(error)")
            // Try to recover from backup if save failed
            if FileManager.default.fileExists(atPath: snippetsBackup.path) {
                restoreBackupFile(from: snippetsBackup, to: snippetsFile)
            }
        }
    }
    
    func loadSnippets() -> [Snippet] {
        if let sqlite {
            do {
                return try sqlite.snippets.loadAll()
            } catch {
                print("❌ Failed to load snippets from SQLite: \(error)")
                return []
            }
        }
        // Use backward-compatible loading
        let snippets = loadSnippetsBackwardCompatible()
        
        if snippets.isEmpty {
            print("📝 No snippets found in Application Support, attempting backup recovery...")
            // Try to load from backup
            if let backupSnippets = loadSnippetsFromBackup() {
                print("✅ Recovered snippets from backup")
                return backupSnippets
            }
            print("📝 Starting fresh with empty snippets")
        }
        
        return snippets
    }
    
    func clearSnippets() {
        if let sqlite {
            try? sqlite.snippets.clear()
            print("📝 Cleared snippets (SQLite)")
            return
        }
        removeFileAndBackup(snippetsFile, backup: snippetsBackup, label: "📝 Cleared snippets")
    }
    
    // MARK: - QR Codes Management
    func saveQRCodes(_ qrCodes: [QRCode]) {
        if let sqlite {
            do {
                try sqlite.qr.replaceAll(qrCodes)
                print("📱 Saved \(qrCodes.count) QR codes to SQLite")
            } catch {
                print("❌ Failed to save QR codes to SQLite: \(error)")
            }
            return
        }
        do {
            // Create backup before saving
            if FileManager.default.fileExists(atPath: qrCodesFile.path) {
                // Remove existing backup first
                if FileManager.default.fileExists(atPath: qrCodesBackup.path) {
                    try FileManager.default.removeItem(at: qrCodesBackup)
                }
                try FileManager.default.copyItem(at: qrCodesFile, to: qrCodesBackup)
            }
            
            // Compact encoding for hot QR saves (see snippets note).
            let encoder = JSONEncoder()
            let data = try encoder.encode(qrCodes)
            try data.write(to: qrCodesFile, options: .atomic)
            print("📱 Saved \(qrCodes.count) QR codes to Application Support")
        } catch {
            print("❌ Failed to save QR codes: \(error)")
            // Try to recover from backup if save failed
            if FileManager.default.fileExists(atPath: qrCodesBackup.path) {
                restoreBackupFile(from: qrCodesBackup, to: qrCodesFile)
            }
        }
    }
    
    func loadQRCodes() -> [QRCode] {
        if let sqlite {
            do {
                return try sqlite.qr.loadAll()
            } catch {
                print("❌ Failed to load QR codes from SQLite: \(error)")
                return []
            }
        }
        print("🔍 Loading QR codes from: \(qrCodesFile.path)")
        print("🔍 File exists: \(FileManager.default.fileExists(atPath: qrCodesFile.path))")
        
        // Use backward-compatible loading
        let qrCodes = loadQRCodesBackwardCompatible()
        
        if qrCodes.isEmpty {
            print("📱 No QR codes found in Application Support, attempting backup recovery...")
            // Try to load from backup
            if let backupQRCodes = loadQRCodesFromBackup() {
                print("✅ Recovered QR codes from backup")
                return backupQRCodes
            }
            print("📱 Starting fresh with empty QR codes")
        }
        
        return qrCodes
    }
    
    func clearQRCodes() {
        if let sqlite {
            try? sqlite.qr.clear()
            print("📱 Cleared QR codes (SQLite)")
            return
        }
        removeFileAndBackup(qrCodesFile, backup: qrCodesBackup, label: "📱 Cleared QR codes")
    }
    
    // MARK: - Compressed Files Management
    func saveCompressedFiles(_ compressedFiles: [CompressedFile]) {
        if let sqlite {
            do {
                try sqlite.compressor.replaceAll(compressedFiles)
                print("🗜️ Saved \(compressedFiles.count) compressed files to SQLite")
            } catch {
                print("❌ Failed to save compressed files to SQLite: \(error)")
            }
            return
        }
        do {
            // Create backup before saving
            if FileManager.default.fileExists(atPath: compressedFilesFile.path) {
                // Remove existing backup first
                if FileManager.default.fileExists(atPath: compressedFilesBackup.path) {
                    try FileManager.default.removeItem(at: compressedFilesBackup)
                }
                try FileManager.default.copyItem(at: compressedFilesFile, to: compressedFilesBackup)
            }
            
            // Compact encoding for hot compressed-file saves.
            let encoder = JSONEncoder()
            let data = try encoder.encode(compressedFiles)
            try data.write(to: compressedFilesFile, options: .atomic)
            print("🗜️ Saved \(compressedFiles.count) compressed files to Application Support")
        } catch {
            print("❌ Failed to save compressed files: \(error)")
            // Try to recover from backup if save failed
            if FileManager.default.fileExists(atPath: compressedFilesBackup.path) {
                restoreBackupFile(from: compressedFilesBackup, to: compressedFilesFile)
            }
        }
    }
    
    func loadCompressedFiles() -> [CompressedFile] {
        if let sqlite {
            do {
                return try sqlite.compressor.loadAll()
            } catch {
                print("❌ Failed to load compressed files from SQLite: \(error)")
                return []
            }
        }
        print("🔍 Loading compressed files from: \(compressedFilesFile.path)")
        print("🔍 File exists: \(FileManager.default.fileExists(atPath: compressedFilesFile.path))")
        
        do {
            let data = try Data(contentsOf: compressedFilesFile)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            let compressedFiles = try decoder.decode([CompressedFile].self, from: data)
            print("🗜️ Loaded \(compressedFiles.count) compressed files from Application Support")
            return compressedFiles
        } catch {
            print("🗜️ No compressed files found in Application Support, attempting backup recovery...")
            // Try to load from backup
            if let backupFiles = loadCompressedFilesFromBackup() {
                print("✅ Recovered compressed files from backup")
                return backupFiles
            }
            print("🗜️ Starting fresh with empty compressed files")
            return []
        }
    }
    
    func clearCompressedFiles() {
        if let sqlite {
            try? sqlite.compressor.clear()
            print("🗜️ Cleared compressed files (SQLite)")
            return
        }
        removeFileAndBackup(compressedFilesFile, backup: compressedFilesBackup, label: "🗜️ Cleared compressed files")
    }

    // MARK: - Rename Batches (batch-rename undo log)
    func saveRenameBatches(_ batches: [RenameBatch]) {
        if let sqlite {
            do {
                try sqlite.rename.replaceAll(batches)
            } catch {
                print("❌ Failed to save rename batches to SQLite: \(error)")
            }
            return
        }
        do {
            if FileManager.default.fileExists(atPath: renameBatchesFile.path) {
                if FileManager.default.fileExists(atPath: renameBatchesBackup.path) {
                    try FileManager.default.removeItem(at: renameBatchesBackup)
                }
                try FileManager.default.copyItem(at: renameBatchesFile, to: renameBatchesBackup)
            }
            let data = try JSONEncoder().encode(batches)
            try data.write(to: renameBatchesFile, options: .atomic)
        } catch {
            print("❌ Failed to save rename batches: \(error)")
            if FileManager.default.fileExists(atPath: renameBatchesBackup.path) {
                restoreBackupFile(from: renameBatchesBackup, to: renameBatchesFile)
            }
        }
    }

    func loadRenameBatches() -> [RenameBatch] {
        if let sqlite {
            do {
                return try sqlite.rename.loadAll()
            } catch {
                print("❌ Failed to load rename batches from SQLite: \(error)")
                return []
            }
        }
        if let data = try? Data(contentsOf: renameBatchesFile),
           let batches = try? JSONDecoder().decode([RenameBatch].self, from: data) {
            return batches
        }
        if let backupData = try? Data(contentsOf: renameBatchesBackup),
           let batches = try? JSONDecoder().decode([RenameBatch].self, from: backupData) {
            print("✅ Recovered rename batches from backup")
            return batches
        }
        return []
    }
    
    // MARK: - Settings Management
    func saveSettings(_ settings: [String: Any]) {
        if let sqlite {
            do {
                try sqlite.settings.setAll(settings)
                print("⚙️ Saved settings to SQLite")
            } catch {
                print("❌ Failed to save settings to SQLite: \(error)")
            }
            return
        }
        do {
            // Create backup before saving
            if FileManager.default.fileExists(atPath: settingsFile.path) {
                // Remove existing backup first
                if FileManager.default.fileExists(atPath: settingsBackup.path) {
                    try FileManager.default.removeItem(at: settingsBackup)
                }
                try FileManager.default.copyItem(at: settingsFile, to: settingsBackup)
            }
            
            let data = try JSONSerialization.data(withJSONObject: settings, options: .prettyPrinted)
            try data.write(to: settingsFile, options: .atomic)
            print("⚙️ Saved settings to Application Support")
        } catch {
            print("❌ Failed to save settings: \(error)")
            // Try to recover from backup if save failed
            if FileManager.default.fileExists(atPath: settingsBackup.path) {
                restoreBackupFile(from: settingsBackup, to: settingsFile)
            }
        }
    }
    
    func loadSettings() -> [String: Any] {
        if let sqlite {
            do {
                return try sqlite.settings.getAll()
            } catch {
                print("❌ Failed to load settings from SQLite: \(error)")
                return [:]
            }
        }
        do {
            let data = try Data(contentsOf: settingsFile)
            let settings = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            print("⚙️ Loaded settings from Application Support")
            return settings
        } catch {
            print("⚙️ No settings found in Application Support, attempting backup recovery...")
            // Try to load from backup
            if let backupSettings = loadFromBackup(settingsBackup) as? [String: Any] {
                print("✅ Recovered settings from backup")
                return backupSettings
            }
            print("⚙️ Using default settings")
            return [:]
        }
    }
    
    // MARK: - Migration from UserDefaults
    /// Legacy one-time migration (JSON era). SQLite era: first boot wipes
    /// via SQLiteFirstBootWipe, so this is a no-op when the SQLite backend
    /// is attached. Kept (not deleted) for the JSON fallback path.
    func migrateFromUserDefaults() {
        guard sqlite == nil else { return }
        print("🔄 Starting migration from UserDefaults to Application Support...")
        
        // Migrate clipboard history
        if let savedHistory = UserDefaults.standard.array(forKey: "utilix_clipboard_history") as? [String] {
            saveClipboardHistory(savedHistory.map { ClipboardItem(text: $0) })
            UserDefaults.standard.removeObject(forKey: "utilix_clipboard_history")
            print("✅ Migrated clipboard history")
        }
        
        // Migrate snippets
        if let snippetsData = UserDefaults.standard.data(forKey: "utilix_snippets") {
            do {
                let decoder = JSONDecoder()
                let snippets = try decoder.decode([Snippet].self, from: snippetsData)
                saveSnippets(snippets)
                UserDefaults.standard.removeObject(forKey: "utilix_snippets")
                print("✅ Migrated snippets")
            } catch {
                print("❌ Failed to migrate snippets: \(error)")
            }
        }
        
        // Migrate settings
        var settings: [String: Any] = [:]
        let settingKeys = [
            "utilix_keepAwake_enabled", "utilix_clipboard_enabled", "utilix_snippets_enabled",
            "utilix_qrgenerator_enabled", "utilix_tempnote_enabled", "utilix_battery_enabled", "utilix_network_enabled",
            "utilix_publicip_enabled", "utilix_speedtest_enabled", "utilix_defaultbrowser_enabled",
            "utilix_trash_enabled", "utilix_filecompressor_enabled", "utilix_batchrename_enabled",
            "utilix_emoji_enabled", "utilix_devtools_enabled", "utilix_colorpicker_enabled",
            "utilix_pomodoro_enabled", "utilix_autotyping_enabled", "utilix_windowsnap_enabled",
            "utilix_gifrecorder_enabled", "utilix_macvision_enabled", "utilix_translate_enabled",
            "utilix_calendar_enabled",             "utilix_clipboard_limit", "utilix_clipboard_ignored",
            "utilix_clipboard_patterns",
            "utilix_popover_width", "utilix_popover_height", "utilix_text_scale",
            "utilix_interface_mode", "utilix_macvision_last"
        ]
        
        for key in settingKeys {
            if let value = UserDefaults.standard.object(forKey: key) {
                settings[key] = value
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        
        if !settings.isEmpty {
            saveSettings(settings)
            print("✅ Migrated settings")
        }
        
        print("🔄 Migration completed!")
    }
    
    // MARK: - Data Export/Import for Ultimate Safety
    /// Result of an import: per-store imported/skipped counts, plus stores
    /// whose value was present but wrong-shaped. A rejected store is NEVER
    /// written — the existing data is kept (importing foreign/corrupt data
    /// used to save an empty array over the live library).
    struct DataImportReport {
        var imported: [String: Int] = [:]
        var skipped: [String: Int] = [:]
        var rejected: [String: String] = [:]
        /// True when the user stopped a restore partway. Whatever store finished
        /// before the stop is kept (merges are per-store and already written), so
        /// the report stays truthful about what landed instead of reading as a
        /// failure (audit FS1).
        var cancelled: Bool = false
        var ok: Bool { !imported.isEmpty }
    }

    /// JSON bridge for Codable stores (dates as epoch seconds, Data as
    /// base64) so export stays one pretty-printed JSON document.
    private static var storeEncoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }
    private static var storeDecoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }
    private func jsonValue<T: Encodable>(_ value: T) -> Any {
        guard let data = try? Self.storeEncoder.encode(value),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
        return obj
    }
    private func decodeStoreArray<T: Decodable>(_ raw: Any) -> (items: [T], skipped: Int) {
        guard let arr = raw as? [[String: Any]] else { return ([], 0) }
        var items: [T] = []
        var skipped = 0
        for dict in arr {
            guard let data = try? JSONSerialization.data(withJSONObject: dict),
                  let item = try? Self.storeDecoder.decode(T.self, from: data) else {
                skipped += 1
                continue
            }
            items.append(item)
        }
        return (items, skipped)
    }

    /// Suggested export filename. One place, so the headless fallback and the
    /// Save panel offer the same name.
    private var suggestedExportName: String {
        "Utilix_Export_\(Date().timeIntervalSince1970).json"
    }

    /// Destination chooser only. Main-thread (a Save panel is main-thread UI);
    /// split from the write so Settings can run the build+write on a utility
    /// queue without touching the panel from there (audit FS1). Returns the
    /// AppSupport path when no window can present a panel (headless/test).
    func chooseExportDestination() -> URL? {
        // S5: user-chosen destination (Save panel) instead of an AppSupport
        // file that lived forever. Falls back to AppSupport when no window
        // can present the panel (headless/test), NSApp is unreachable in
        // the headless test host, so check that first, not last.
        //
        // `isRunning`, not just `NSApp != nil`: touching AppKit from a process
        // with no UI session (the test host hosting a SwiftUI view, any helper
        // that links the core) creates an NSApplication that never runs. The
        // old check passed there and opened a modal panel nobody could answer,
        // so the export silently returned nil. A running app is the only state
        // where runModal can come back with a choice.
        guard Thread.isMainThread, NSClassFromString("NSApplication") != nil,
              let app = NSApp as NSApplication?, app.isRunning else {
            return appSupportURL.appendingPathComponent(suggestedExportName)
        }
        _ = app.keyWindow ?? app.mainWindow // presence check only (panel owns UI)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = suggestedExportName
        panel.title = "Back Up Utilix Data"
        panel.message = "Includes clipboard history, chats, notes, and settings in cleartext, store it somewhere safe."
        // Synchronous runModal (the caller gets the URL back): shared folder
        // memory + folder creation, and the band matched to the host so an
        // export from Settings inside a fullscreen Space cannot open behind
        // the window that asked for it.
        UtilixPanelPresenter.applyDefaults(panel)
        UtilixPanelPresenter.matchHostBand(panel)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        UtilixPanelPresenter.rememberDirectory(url.deletingLastPathComponent())
        return url
    }

    /// Builds the export document and writes it. Safe off-main: the reads route
    /// through the same `load*` the app uses, which the store's own connection
    /// queue already serializes. `progress` names each store as it is read and
    /// `isCancelled` is checked between them, so a cancel stops the work
    /// instead of finishing it invisibly (audit FS1). Returns false when
    /// cancelled or when the write failed; nothing partial lands either way,
    /// because the write is atomic.
    @discardableResult
    func writeExport(to url: URL,
                     progress: ((String) -> Void)? = nil,
                     isCancelled: (() -> Bool)? = nil) -> Bool {
        do {
            // SQLite era: reads route through the same load* used by the app
            // (SQLite when attached, JSON fallback otherwise), so export
            // always reflects live state. formatVersion 3 marks the SQLite
            // source; v2 files still import (rejected only when > current).
            // The note is best-effort in both eras (absent post-wipe → nil);
            // the old duplicated if/else branches read the same file.
            var tempNote: String? = nil
            if let noteData = try? Data(contentsOf: appSupportURL.appendingPathComponent("temp_note.txt")) {
                tempNote = String(data: noteData, encoding: .utf8)
            }

            // Each store is announced, then checked, then read: the progress
            // line names work that is about to happen, not work already done.
            func step(_ label: String) -> Bool {
                if isCancelled?() == true { return false }
                progress?(label)
                return true
            }

            guard step("clipboard history") else { return false }
            let clipboard = jsonValue(loadClipboardHistory())
            guard step("snippets") else { return false }
            let snippets = jsonValue(loadSnippets())
            guard step("QR codes") else { return false }
            let qrCodes = jsonValue(loadQRCodes())
            guard step("compressed files") else { return false }
            let compressed = jsonValue(loadCompressedFiles())
            guard step("rename history") else { return false }
            let renameBatches = jsonValue(loadRenameBatches())
            guard step("chats") else { return false }
            let chats = jsonValue(loadChatSessions())
            guard step("settings") else { return false }
            let settings = loadSettings()
            // The shortcut table rides the export (plan L): a key someone
            // recorded is a choice, and moving to another Mac should not mean
            // recording twelve snap keys again.
            guard step("shortcuts") else { return false }
            let shortcuts = jsonValue(ShortcutStore.load())

            let exportData: [String: Any] = [
                "exportDate": Date().timeIntervalSince1970,
                "formatVersion": 3,
                "source": sqlite != nil ? "sqlite" : "json",
                "clipboardHistory": clipboard,
                "snippets": snippets,
                "qrCodes": qrCodes,
                "compressedFiles": compressed,
                "renameBatches": renameBatches,
                "chatSessions": chats,
                "tempNote": tempNote as Any,
                "settings": settings,
                "shortcuts": shortcuts
            ]

            progress?("writing the file")
            let data = try JSONSerialization.data(withJSONObject: exportData, options: .prettyPrinted)
            try data.write(to: url, options: .atomic)
            print("📤 Exported all data to: \(url.path)")
            return true
        } catch {
            print("❌ Failed to export data: \(error)")
            return false
        }
    }

    /// Synchronous convenience wrapper: panel, then build and write inline.
    /// Kept for the headless/test path and for callers that already own a
    /// background thread; the Settings UI uses the split pair so its window
    /// never freezes (audit FS1).
    func exportAllData() -> URL? {
        guard let url = chooseExportDestination() else { return nil }
        return writeExport(to: url) ? url : nil
    }

    /// Imports an export file. Each store decodes entry-by-entry: corrupt
    /// entries are skipped and counted, never aborting the rest. Returns
    /// per-store imported/skipped counts for UI reporting.
    /// VALIDATE-THEN-WRITE: a store whose value is present but wrong-shaped
    /// (not an array of entry dicts) is recorded in report.rejected and the
    /// live store is left untouched. The old code decoded to an empty array
    /// and saved it, erasing the library with "imported 0 skipped 0".
    /// MERGE (not replace): non-empty valid imports merge into the live
    /// store by id (incoming wins per id), so importing an older partial
    /// export can never delete entries the live library already has. An
    /// EMPTY valid array still replaces (that is how "export empties, then
    /// restore" works — explicit emptiness, not undecodable noise).
    func importData(from url: URL,
                    progress: ((String) -> Void)? = nil,
                    isCancelled: (() -> Bool)? = nil) -> DataImportReport {
        var report = DataImportReport()
        // Announce and check cancellation between stores: a restore of a large
        // export is seconds of I/O, and the user must be able to stop it instead
        // of watching a frozen window (audit FS1). A stop keeps whatever merged
        // before it, and the report says so.
        func store(_ label: String) -> Bool {
            if isCancelled?() == true {
                report.cancelled = true
                return false
            }
            progress?(label)
            return true
        }
        do {
            let data = try Data(contentsOf: url)
            guard let importData = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                print("❌ Import file is not a Utilix export")
                return report
            }
            // Version gate (S13): v2 (JSON era) and v3 (SQLite era) import.
            // A MISSING formatVersion used to pass the `if let` and apply a
            // foreign JSON file as if it were an export, now rejected.
            guard let version = importData["formatVersion"] as? Int, version == 2 || version == 3 else {
                let seen = importData["formatVersion"].map { "\($0)" } ?? "absent"
                print("❌ Unsupported export version \(seen) (expected 2 or 3)")
                return report
            }

            if store("clipboard history"), let rawHistory = importData["clipboardHistory"] {
                if let arr = rawHistory as? [[String: Any]] {
                    let (items, skipped): ([ClipboardItem], Int) = decodeStoreArray(arr)
                    saveClipboardHistory(ClipboardItem.merge(items, into: loadClipboardHistory()))
                    report.imported["clipboardHistory"] = items.count
                    report.skipped["clipboardHistory"] = skipped
                } else if let legacy = rawHistory as? [String] {
                    saveClipboardHistory(ClipboardItem.merge(legacy.map { ClipboardItem(text: $0) },
                                                       into: loadClipboardHistory()))
                    report.imported["clipboardHistory"] = legacy.count
                } else {
                    report.rejected["clipboardHistory"] = "expected an array of entries"
                }
            }

            if store("snippets"), let raw = importData["snippets"] {
                if raw is [[String: Any]] {
                    let (items, skipped): ([Snippet], Int) = decodeStoreArray(raw)
                    saveSnippets(Snippet.merge(items, into: loadSnippets()))
                    report.imported["snippets"] = items.count
                    report.skipped["snippets"] = skipped
                } else {
                    report.rejected["snippets"] = "expected an array of entries"
                }
            }
            if store("QR codes"), let raw = importData["qrCodes"] {
                if raw is [[String: Any]] {
                    let (items, skipped): ([QRCode], Int) = decodeStoreArray(raw)
                    saveQRCodes(QRCode.merge(items, into: loadQRCodes()))
                    report.imported["qrCodes"] = items.count
                    report.skipped["qrCodes"] = skipped
                } else {
                    report.rejected["qrCodes"] = "expected an array of entries"
                }
            }
            if store("compressed files"), let raw = importData["compressedFiles"] {
                if raw is [[String: Any]] {
                    let (items, skipped): ([CompressedFile], Int) = decodeStoreArray(raw)
                    saveCompressedFiles(CompressedFile.merge(items, into: loadCompressedFiles()))
                    report.imported["compressedFiles"] = items.count
                    report.skipped["compressedFiles"] = skipped
                } else {
                    report.rejected["compressedFiles"] = "expected an array of entries"
                }
            }
            if store("chats"), let raw = importData["chatSessions"] {
                if raw is [[String: Any]] {
                    let (items, skipped): ([ChatSession], Int) = decodeStoreArray(raw)
                    saveChatSessions(ChatSession.merge(items, into: loadChatSessions()))
                    report.imported["chatSessions"] = items.count
                    report.skipped["chatSessions"] = skipped
                } else {
                    report.rejected["chatSessions"] = "expected an array of entries"
                }
            }
            if store("rename history"), let raw = importData["renameBatches"] {
                if raw is [[String: Any]] {
                    let (items, skipped): ([RenameBatch], Int) = decodeStoreArray(raw)
                    saveRenameBatches(RenameBatch.merge(items, into: loadRenameBatches()))
                    report.imported["renameBatches"] = items.count
                    report.skipped["renameBatches"] = skipped
                } else {
                    report.rejected["renameBatches"] = "expected an array of entries"
                }
            }
            if store("notes"), let note = importData["tempNote"] as? String {
                if sqlite != nil {
                    let db = SQLiteDatabase(baseDirectory: appSupportURL)
                    if (try? db.notes.openNotesOnly()) != nil {
                        try? db.notes.set(NotesSQLiteStore.tempNoteKey, body: note)
                        db.closeAll()
                    }
                    report.imported["tempNote"] = 1
                } else {
                    try? note.write(to: appSupportURL.appendingPathComponent("temp_note.txt"), atomically: true, encoding: .utf8)
                    report.imported["tempNote"] = 1
                }
            }

            if store("settings"), let settings = importData["settings"] as? [String: Any] {
                saveSettings(settings)
                report.imported["settings"] = settings.count
            }

            // Shortcuts merge by id (incoming wins) and re-register at once:
            // a restored table must take effect without a relaunch, and it must
            // never drop the keys the live table already holds.
            if store("shortcuts"), let raw = importData["shortcuts"] {
                if let data = try? JSONSerialization.data(withJSONObject: raw),
                   let incoming = try? JSONDecoder().decode([String: ShortcutOverride].self, from: data) {
                    var merged = ShortcutStore.load()
                    for (id, override) in incoming { merged[id] = override }
                    ShortcutStore.save(merged)
                    report.imported["shortcuts"] = incoming.count
                    FeatureRouter.post(.shortcutSettingsChanged)
                } else {
                    report.rejected["shortcuts"] = "expected a table of entries"
                }
            }

            print("📥 Data import completed: imported=\(report.imported) skipped=\(report.skipped)")
        } catch {
            print("❌ Failed to import data: \(error)")
        }
        return report
    }
    
    // MARK: - Debug Information
    func printStorageInfo() {
        print("📁 Application Support Directory: \(appSupportURL.path)")
        print("📁 Backup Directory: \(backupDirectory.path)")
        print("📋 Clipboard History File: \(clipboardHistoryFile.path)")
        print("📝 Snippets File: \(snippetsFile.path)")
        print("🗜️ Compressed Files File: \(compressedFilesFile.path)")
        print("⚙️ Settings File: \(settingsFile.path)")
        print("💬 Chat Sessions File: \(chatSessionsFile.path)")
        
        // Check file sizes and integrity
        let files = [
            ("Clipboard History", clipboardHistoryFile),
            ("Snippets", snippetsFile),
            ("Compressed Files", compressedFilesFile),
            ("Settings", settingsFile),
            ("Chat Sessions", chatSessionsFile)
        ]
        
        for (name, fileURL) in files {
            if let size = try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64 {
                let isValid = isFileValid(fileURL)
                let status = isValid ? "✅" : "❌"
                print("\(status) \(name) Size: \(size) bytes")
            } else {
                print("❌ \(name): File not found")
            }
        }
        
        // Check backup files
        let backupFiles = [
            ("Clipboard History Backup", clipboardHistoryBackup),
            ("Snippets Backup", snippetsBackup),
            ("Compressed Files Backup", compressedFilesBackup),
            ("Settings Backup", settingsBackup),
            ("Chat Sessions Backup", chatSessionsBackup)
        ]
        
        for (name, backupURL) in backupFiles {
            if FileManager.default.fileExists(atPath: backupURL.path) {
                if let size = try? FileManager.default.attributesOfItem(atPath: backupURL.path)[.size] as? Int64 {
                    print("📦 \(name): \(size) bytes")
                }
            }
        }
        
        print("🛡️ Memory Management System: BULLETPROOF")
        print("   - Automatic backups before every save")
        print("   - Data integrity checks on startup")
        print("   - Automatic recovery from backups")
        print("   - Export/Import functionality")
        print("   - Survives app deletion and reinstallation")
    }
    
    // MARK: - Chat Sessions Management
    static let maxChatSessions = 20
    
    func saveChatSessions(_ sessions: [ChatSession]) {
        // Enforce max session limit, keep newest
        let trimmed = Array(sessions.suffix(Self.maxChatSessions))

        if let sqlite {
            do {
                try sqlite.chat.replaceAll(trimmed)
                print("💬 Saved \(trimmed.count) chat sessions to SQLite")
            } catch {
                print("❌ Failed to save chat sessions to SQLite: \(error)")
            }
            return
        }

        do {
            // Create backup before saving
            if FileManager.default.fileExists(atPath: chatSessionsFile.path) {
                if FileManager.default.fileExists(atPath: chatSessionsBackup.path) {
                    try FileManager.default.removeItem(at: chatSessionsBackup)
                }
                try FileManager.default.copyItem(at: chatSessionsFile, to: chatSessionsBackup)
            }
            
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            let data = try encoder.encode(trimmed)
            try data.write(to: chatSessionsFile, options: .atomic)
            print("💬 Saved \(trimmed.count) chat sessions to Application Support")
        } catch {
            print("❌ Failed to save chat sessions: \(error)")
            if FileManager.default.fileExists(atPath: chatSessionsBackup.path) {
                restoreBackupFile(from: chatSessionsBackup, to: chatSessionsFile)
            }
        }
    }
    
    func loadChatSessions() -> [ChatSession] {
        loadChatSessionsRecovered().sessions
    }

    /// Like loadChatSessions but reports backup recovery so the UI can say
    /// so, a corrupt primary used to silently discard every conversation.
    func loadChatSessionsRecovered() -> (sessions: [ChatSession], recoveredFromBackup: Bool) {
        if let sqlite {
            do {
                let sessions = try sqlite.chat.loadAll(limitSessions: Self.maxChatSessions)
                print("💬 Loaded \(sessions.count) chat sessions from SQLite")
                return (sessions, false)
            } catch {
                print("❌ Failed to load chat sessions from SQLite: \(error)")
                return ([], false)
            }
        }
        if let data = try? Data(contentsOf: chatSessionsFile),
           let sessions = Self.decodeChatSessions(data) {
            print("💬 Loaded \(sessions.count) chat sessions from Application Support")
            return (sessions, false)
        }
        print("💬 Primary chat sessions unreadable, trying backup...")
        if let backupData = try? Data(contentsOf: chatSessionsBackup),
           let sessions = Self.decodeChatSessions(backupData) {
            print("✅ Recovered \(sessions.count) chat sessions from backup")
            return (sessions, true)
        }
        print("💬 No chat sessions found, starting fresh")
        return ([], false)
    }

    private static func decodeChatSessions(_ data: Data) -> [ChatSession]? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode([ChatSession].self, from: data)
    }
    
    func clearChatSessions() {
        if let sqlite {
            try? sqlite.chat.clear()
            try? FileManager.default.removeItem(at: chatImagesDirectory)
            print("💬 Cleared chat sessions (SQLite)")
            return
        }
        removeFileAndBackup(chatSessionsFile, backup: chatSessionsBackup, label: "💬 Cleared chat sessions")
        try? FileManager.default.removeItem(at: chatImagesDirectory)
    }

    /// Total chat-store bytes (sessions table + persisted images). Used for
    /// the Settings meter and the 25MB cap (ChatStorageMeter).
    func chatStoreSize() -> (jsonBytes: Int, imageBytes: Int) {
        if let sqlite {
            // SQLite path: estimate session bytes from row sizes (cheap
            // COUNT + SUM(LENGTH), no full decode). Titles live on
            // chat_sessions, bodies on chat_messages (a single-table SUM
            // over a nonexistent title column silently metered zero and
            // disabled the cap — never merge them).
            do {
                let msgRows = try sqlite.chat.connection.query(ChatStorageMeter.meterMessagesSQL)
                let sesRows = try sqlite.chat.connection.query(ChatStorageMeter.meterSessionsSQL)
                let bytes = (msgRows.first?.int("n") ?? 0) + (sesRows.first?.int("n") ?? 0)
                var images = 0
                if let enumerator = FileManager.default.enumerator(
                    at: chatImagesDirectory, includingPropertiesForKeys: [.fileSizeKey]) {
                    for case let url as URL in enumerator {
                        images += (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    }
                }
                return (bytes, images)
            } catch {
                return (0, 0)
            }
        }
        let json = (try? Data(contentsOf: chatSessionsFile))?.count ?? 0
        var images = 0
        if let enumerator = FileManager.default.enumerator(
            at: chatImagesDirectory, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let url as URL in enumerator {
                images += (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            }
        }
        return (json, images)
    }

    /// Deletes image files no session references anymore. Runs after saves,
    /// deletes, and evictions (same orphan-sweep pattern as clipboard).
    func sweepChatImageOrphans(referencedNames: Set<String>) {
        guard FileManager.default.fileExists(atPath: chatImagesDirectory.path) else { return }
        guard let enumerator = FileManager.default.enumerator(
            at: chatImagesDirectory, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        // Standardized base: /tmp symlinks to /private/tmp, so enumerated
        // paths may not share the raw prefix, compare canonical paths.
        let base = chatImagesDirectory.standardizedFileURL.path
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            if values?.isDirectory == true { continue }
            // Reference key: "<sessionID>/<file>" relative path.
            let full = url.standardizedFileURL.path
            let rel: String
            if full.hasPrefix(base + "/") {
                rel = String(full.dropFirst(base.count + 1))
            } else {
                rel = url.lastPathComponent
            }
            if !referencedNames.contains(rel) && !referencedNames.contains(url.lastPathComponent) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    // MARK: - Chat Images
    /// Bytes already persisted for a session (seeds the per-session cap so
    /// repeated saves can't accumulate past it one image at a time).
    func sessionImageBytes(sessionID: String) -> Int {        let dir = chatImagesDirectory.appendingPathComponent(sessionID, isDirectory: true)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return urls.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    }

    /// Filenames already persisted for a session (re-saves of identical
    /// bytes must not double-count toward the cap, content hashes collide
    /// by design, so preexisting names are skipped in accounting).
    func chatImageNames(sessionID: String) -> Set<String> {
        let dir = chatImagesDirectory.appendingPathComponent(sessionID, isDirectory: true)
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return Set(urls.map(\.lastPathComponent))
    }

    /// Persists one attached image as JPEG under `<sessionID>/<sha>.jpg`.
    /// Content-hash naming makes re-saves idempotent (same bytes rewrite
    /// the same file). Two-step step-down (1024px/q0.8 → 768px/q0.7);
    /// still-over-cap returns nil so the caller can say so honestly.
    /// Cap sources: ChatStorageMeter.maxImageBytes.
    func persistChatImage(sessionID: String, data: Data) -> (ref: String, bytes: Int)? {
        guard let jpeg = Self.chatJPEG(data, maxDimension: 1024, quality: 0.8)
                ?? Self.chatJPEG(data, maxDimension: 768, quality: 0.7),
              jpeg.count <= ChatStorageMeter.maxImageBytes else { return nil }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(16)
        let dir = chatImagesDirectory.appendingPathComponent(sessionID, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(hash).jpg")
        guard (try? jpeg.write(to: file, options: .atomic)) != nil else { return nil }
        return ("\(sessionID)/\(hash).jpg", jpeg.count)
    }

    /// Loads a persisted image by reference name (`<sessionID>/<file>.jpg`).
    func loadChatImage(named ref: String) -> Data? {        // Reject escapes: refs are always two plain path components.
        let parts = ref.components(separatedBy: "/")
        guard parts.count == 2, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        let url = chatImagesDirectory.appendingPathComponent(parts[0], isDirectory: true)
            .appendingPathComponent(parts[1])
        return try? Data(contentsOf: url)
    }

    /// All image refs across sessions (for the orphan sweep).
    static func chatImageRefs(sessions: [ChatSession]) -> Set<String> {
        Set(sessions.flatMap { $0.messages + $0.apiHistory }.flatMap { $0.images ?? [] })
    }

    private static func chatJPEG(_ data: Data, maxDimension: CGFloat, quality: CGFloat) -> Data? {
        guard let image = NSImage(data: data) else { return nil }
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1.0, maxDimension / max(size.width, size.height))
        let target = NSSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        let scaled = NSImage(size: target)
        scaled.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: target),
                   from: NSRect(origin: .zero, size: size), operation: .copy, fraction: 1.0)
        scaled.unlockFocus()
        guard let tiff = scaled.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }
}

// MARK: - Chat Session Model
struct ChatSession: Codable, Identifiable {
    let id: String
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var messages: [SerializableChatMessage]
    var apiHistory: [SerializableChatMessage]

    init(id: String = UUID().uuidString, title: String = "New Chat", messages: [SerializableChatMessage] = [], apiHistory: [SerializableChatMessage] = []) {
        self.id = id
        self.title = title
        self.createdAt = Date()
        self.updatedAt = Date()
        self.messages = messages
        self.apiHistory = apiHistory
    }

    /// Import merge: incoming wins per id, live-only entries survive.
    /// Non-empty import merges; an EMPTY array replaces (explicit
    /// emptiness restores a cleared library — see importData).
    static func merge(_ incoming: [ChatSession], into live: [ChatSession]) -> [ChatSession] {
        guard !incoming.isEmpty else { return [] }
        var byID = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })
        for item in incoming { byID[item.id] = item }
        return Array(byID.values)
    }
}

struct SerializableChatMessage: Codable {
    let role: String // "user", "assistant", "system", "tool"
    let content: String
    var toolName: String?
    /// Persisted image filenames (`<sessionID>/<sha>.jpg` under
    /// chat_images/). Nil/absent in pre-image archives, tolerant decode.
    var images: [String]?
    
    init(role: String, content: String, toolName: String? = nil) {
        self.role = role
        self.content = content
        self.toolName = toolName
    }
    
    // Convert to internal ChatMessage for API calls
    func toChatMessage() -> ChatMessage {
        let chatRole: ChatMessage.Role
        switch role {
        case "user": chatRole = .user
        case "assistant": chatRole = .assistant
        case "system": chatRole = .system
        case "tool": chatRole = .tool
        default: chatRole = .user
        }
        return ChatMessage(role: chatRole, content: content)
    }
    
    // Create from internal ChatMessage
    static func from(_ message: ChatMessage) -> SerializableChatMessage {
        let roleStr: String
        switch message.role {
        case .user: roleStr = "user"
        case .assistant: roleStr = "assistant"
        case .system: roleStr = "system"
        case .tool: roleStr = "tool"
        }
        return SerializableChatMessage(role: roleStr, content: message.content)
    }
}