import AppKit

// MARK: - Services Provider (system Services menu)
// Exposes Utilix actions to every app's Services menu + Finder context menu
// (no daemon, no sandbox change, same-binary provider registered via
// Info.plist NSServices). Handlers are thin: they extract pasteboard data
// and forward to closures wired by AppDelegate onto existing flows
// (TranslateSession, sendToTempNote, compressFile). Helpers must IPC back
// here, never run headless copies: AX trust + TCC belong to this process.

final class ServicesProvider: NSObject {
    /// Selected text → translate flow.
    var onTranslateSelection: ((String) -> Void)?
    /// Selected text → append to Temp Note.
    var onAddSelectionToNote: ((String) -> Void)?
    /// Finder URLs → compress flow.
    var onCompressFiles: (([URL]) -> Void)?
    /// Finder URLs → newline-joined POSIX paths (copied by AppDelegate).
    var onCopyPOSIXPaths: ((String) -> Void)?
    /// First Finder URL → open Terminal there (file → its parent).
    var onOpenInTerminal: ((URL) -> Void)?
    /// First Finder URL → create a unique empty file there.
    var onNewFileHere: ((URL) -> Void)?
    /// No input (payload ignored) → flip Finder's hidden-files flag.
    var onToggleHiddenFiles: (() -> Void)?

    private func selectedText(from pboard: NSPasteboard,
                              error: AutoreleasingUnsafeMutablePointer<NSString?>) -> String? {
        guard let raw = pboard.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty else {
            error.pointee = "No text selected." as NSString
            return nil
        }
        return raw
    }

    /// Info.plist NSMessage `translateSelection` (NSStringPboardType in/out).
    @objc func translateSelection(_ pboard: NSPasteboard,
                                  userData: String,
                                  error errorPointer: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = selectedText(from: pboard, error: errorPointer) else { return }
        onTranslateSelection?(text)
    }

    /// Info.plist NSMessage `addSelectionToNote`.
    @objc func addSelectionToNote(_ pboard: NSPasteboard,
                                  userData: String,
                                  error errorPointer: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = selectedText(from: pboard, error: errorPointer) else { return }
        onAddSelectionToNote?(text)
    }

    /// Info.plist NSMessage `compressFiles` (file URLs from Finder).
    @objc func compressFiles(_ pboard: NSPasteboard,
                             userData: String,
                             error errorPointer: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = Self.fileURLs(from: pboard)
        guard !urls.isEmpty else {
            errorPointer.pointee = "No files selected." as NSString
            return
        }
        onCompressFiles?(urls)
    }

    // MARK: - Finder Quick Actions (pure helpers + thin handlers)
    //
    // Sources (adapted, not copied): Apple's Services Implementation Guide
    // (NSServices plist contract: NSMenuItem/NSMessage/NSPortName +
    // NSSendTypes/NSSendFileTypes/NSRequiredContext), Itsuki's 2026
    // NSServices walkthrough (folders-only via public.folder,
    // readObjects(forClasses:[NSURL.self]) extraction, stale-registration
    // gotchas), SO 31404026 (the @objc(pboard:userData:error:) selector
    // shape). Handlers extract + validate only; AppDelegate closures own
    // every side effect (clipboard, Terminal, file creation, defaults).

    /// Shared file-URL extractor (NSURL objects from Finder/Services).
    static func fileURLs(from pboard: NSPasteboard) -> [URL] {
        (pboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
    }

    /// Newline-joined POSIX paths. Nil when empty (caller sets the error).
    static func posixPathsText(for urls: [URL]) -> String? {
        guard !urls.isEmpty else { return nil }
        return urls.map(\.path).joined(separator: "\n")
    }

    /// Directory to act in: the URL itself when it is a folder, otherwise
    /// its parent (selecting a file still means "here").
    static func containingDirectory(for url: URL) -> URL {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
           isDir.boolValue {
            return url
        }
        return url.deletingLastPathComponent()
    }

    /// Unique sibling name: "Untitled", "Untitled 2", … (extension carried
    /// when given). Pure over the taken set (unit-tested, hermetic).
    static func uniqueFileName(base: String, ext: String?,
                               taken: Set<String>) -> String {
        let full = ext.map { "\(base).\($0)" } ?? base
        guard taken.contains(full) else { return full }
        var i = 2
        while true {
            let candidate = ext.map { "\(base) \(i).\($0)" } ?? "\(base) \(i)"
            if !taken.contains(candidate) { return candidate }
            i += 1
        }
    }

    /// Parses `/usr/bin/defaults read com.apple.finder AppleShowAllFiles`
    /// output: "1" means shown, anything else (0/missing/garbage) means
    /// hidden. Fail-closed toward hidden (toggling then shows).
    static func hiddenFilesShown(from defaultsReadOutput: String?) -> Bool {
        defaultsReadOutput?.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    /// `defaults write` argv for the flip (unit-tested; execution lives in
    /// AppDelegate via MonitorProcess, never here).
    static func hiddenFilesWriteArgv(shown: Bool) -> [String] {
        ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", shown ? "YES" : "NO"]
    }

    private func urlsOrError(_ pboard: NSPasteboard,
                             error errorPointer: AutoreleasingUnsafeMutablePointer<NSString?>) -> [URL]? {
        let urls = Self.fileURLs(from: pboard)
        guard !urls.isEmpty else {
            errorPointer.pointee = "No files selected." as NSString
            return nil
        }
        return urls
    }

    /// Info.plist NSMessage `copyPOSIXPaths` (files + folders).
    @objc func copyPOSIXPaths(_ pboard: NSPasteboard,
                              userData: String,
                              error errorPointer: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let urls = urlsOrError(pboard, error: errorPointer),
              let text = Self.posixPathsText(for: urls) else { return }
        onCopyPOSIXPaths?(text)
    }

    /// Info.plist NSMessage `openInTerminal` (folders; files → parent).
    @objc func openInTerminal(_ pboard: NSPasteboard,
                              userData: String,
                              error errorPointer: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let urls = urlsOrError(pboard, error: errorPointer),
              let first = urls.first else { return }
        onOpenInTerminal?(Self.containingDirectory(for: first))
    }

    /// Info.plist NSMessage `newFileHere` (folders; files → parent).
    @objc func newFileHere(_ pboard: NSPasteboard,
                           userData: String,
                           error errorPointer: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let urls = urlsOrError(pboard, error: errorPointer),
              let first = urls.first else { return }
        onNewFileHere?(Self.containingDirectory(for: first))
    }

    /// Info.plist NSMessage `toggleHiddenFiles` (payload ignored: the flag
    /// is global, there is nothing to act on in the selection).
    @objc func toggleHiddenFiles(_ pboard: NSPasteboard,
                                 userData: String,
                                 error errorPointer: AutoreleasingUnsafeMutablePointer<NSString?>) {
        onToggleHiddenFiles?()
    }
}
