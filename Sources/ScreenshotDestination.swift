import AppKit
import Foundation

// MARK: - ScreenshotDestination
//
// Where an editor-off capture saves.
//
// The old model was a four-item enum (desktop / downloads / pictures / ask),
// which cannot express the folder the user actually wants. The brief is direct:
// save to a Screenshots folder by default, let the user pick ANY folder once
// from the palette, and respect that choice afterwards.
//
// So the destination is a folder URL with a real default:
//
// 1. the folder the user chose, while it still exists;
// 2. otherwise the first usable folder from `candidates`, in order:
//    ~/Pictures/Screenshots (created on demand), ~/Downloads, ~/Desktop, home.
//
// "Ask each time" survives as an explicit toggle (the old `ask` value), which
// is the only way a user gets a save panel per capture.
//
// The resolution rules are pure and unit-tested; only the live accessors touch
// the filesystem, and nothing creates a folder that the resolver does not
// actually choose.

enum ScreenshotDestination {

    /// Persisted folder the user chose. Absent means "use the default".
    static let folderPathKey = "utilix.screenshot.saveFolder"
    /// Persisted "ask each time" toggle (the old `.ask` mode).
    static let askEachTimeKey = "utilix.screenshot.askEachTime"
    /// Pre-this-version destination enum, read once to migrate a user's choice.
    static let legacyDirKey = "utilix.screenshot.saveDir"

    // MARK: - Pure resolution

    /// The first candidate that can be made usable, or nil when none can.
    /// `ensure` is expected to create the folder if it is missing.
    static func firstUsable(candidates: [URL], ensure: (URL) -> Bool) -> URL? {
        candidates.first(where: ensure)
    }

    /// The folder a save should use, plus whether it is the user's own choice.
    /// A stored path is honoured only while it still exists: a folder the user
    /// deleted (or unplugged) must fall back instead of failing every capture
    /// with a message about a folder they can no longer see.
    static func resolution(stored: String?,
                           candidates: [URL],
                           ensure: (URL) -> Bool,
                           exists: (URL) -> Bool) -> (url: URL?, isChosen: Bool) {
        if let stored, !stored.isEmpty {
            let url = URL(fileURLWithPath: stored, isDirectory: true)
            if exists(url) { return (url, true) }
        }
        return (firstUsable(candidates: candidates, ensure: ensure), false)
    }

    /// Legacy enum value -> standard folder, applied once. Unknown values
    /// (including the old "nonsense" fallback case) resolve to nothing, i.e.
    /// the new default.
    static func legacyFolder(for value: String) -> URL? {
        switch value {
        case "desktop": return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        case "downloads": return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        case "pictures": return FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        default: return nil
        }
    }

    // MARK: - Live accessors

    /// Default candidates, in preference order. Screenshots first: it is the
    /// folder macOS itself offers for this job, and the app creates it when the
    /// account does not have one yet.
    static func candidates(fileManager: FileManager = .default) -> [URL] {
        var out: [URL] = []
        if let pictures = fileManager.urls(for: .picturesDirectory, in: .userDomainMask).first {
            out.append(pictures.appendingPathComponent("Screenshots", isDirectory: true))
        }
        if let downloads = fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            out.append(downloads)
        }
        if let desktop = fileManager.urls(for: .desktopDirectory, in: .userDomainMask).first {
            out.append(desktop)
        }
        out.append(fileManager.homeDirectoryForCurrentUser)
        return out
    }

    static func ensureFolder(_ url: URL, fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            return isDirectory.boolValue
        }
        return (try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)) != nil
    }

    static func folderExists(_ url: URL, fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// The persisted path, migrating the legacy enum value once. The old
    /// `.ask` value becomes the ask toggle (and leaves the folder unset, so the
    /// default still applies when the toggle is turned off).
    static func storedPath(defaults: UserDefaults = .standard) -> String? {
        if let path = defaults.string(forKey: folderPathKey), !path.isEmpty { return path }
        guard let legacy = defaults.string(forKey: legacyDirKey) else { return nil }
        // Read once: the value is migrated into the new keys and removed, so a
        // later change of mind is not undone by the old value on next launch.
        defaults.removeObject(forKey: legacyDirKey)
        if legacy == "ask" {
            defaults.set(true, forKey: askEachTimeKey)
            return nil
        }
        guard let folder = legacyFolder(for: legacy) else { return nil }
        defaults.set(folder.path, forKey: folderPathKey)
        return folder.path
    }

    /// The folder saves land in right now, and whether it is the user's pick.
    static func resolved(defaults: UserDefaults = .standard) -> (url: URL?, isChosen: Bool) {
        resolution(stored: storedPath(defaults: defaults),
                   candidates: candidates(),
                   ensure: { ensureFolder($0) },
                   exists: { folderExists($0) })
    }

    static func askEachTime(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: askEachTimeKey)
    }

    static func setAskEachTime(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: askEachTimeKey)
    }

    /// Remembers the user's folder (nil clears back to the default).
    static func setChosenFolder(_ url: URL?, defaults: UserDefaults = .standard) {
        if let url {
            defaults.set(url.path, forKey: folderPathKey)
        } else {
            defaults.removeObject(forKey: folderPathKey)
        }
    }

    // MARK: - Display

    /// Short name for a folder row: the last path component, home as "~".
    static func displayName(for url: URL) -> String {
        let name = url.lastPathComponent
        return name.isEmpty ? url.path : name
    }

    /// Full path with the home directory shortened, for a subtitle or tooltip.
    static func displayPath(for url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: - Choosing

    /// Opens the system folder picker on the folder in use and remembers the
    /// choice. Presented through UtilixPanelPresenter, so from the palette it
    /// attaches as a sheet to the palette the user is looking at instead of
    /// opening behind it.
    static func chooseFolder(current: URL?,
                             completion: @escaping (URL?) -> Void,
                             defaults: UserDefaults = .standard) {
        if requestFolderPicker == nil {
            presentSystemPicker(current: current, completion: completion, defaults: defaults)
        } else {
            requestFolderPicker?(current) { url in
                if let url { setChosenFolder(url, defaults: defaults) }
                completion(url)
            }
        }
    }

    /// Test seam: the suite cannot open a real panel in the headless host, and
    /// the folder-picker plumbing is the part worth exercising (it is what the
    /// palette row calls).
    static var requestFolderPicker: ((URL?, @escaping (URL?) -> Void) -> Void)?

    private static func presentSystemPicker(current: URL?,
                                            completion: @escaping (URL?) -> Void,
                                            defaults: UserDefaults) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.message = "Where should saved screenshots go?"
        panel.directoryURL = current ?? UtilixPanelPresenter.rememberedDirectory()
        UtilixPanelPresenter.present(panel) { response in
            guard response == .OK, let url = panel.url else {
                completion(nil)
                return
            }
            setChosenFolder(url, defaults: defaults)
            completion(url)
        }
    }
}
