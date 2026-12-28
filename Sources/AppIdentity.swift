import AppKit
import Foundation

// MARK: - AppIdentity
//
// Audit C6/S3: the clipboard's app filter and the snippet-expansion exclusion
// list showed raw bundle identifiers ("com.apple.Safari"), which reads as a bug
// rather than as a filter. The name is already on disk in the app's own
// Info.plist; this resolves it once per identifier and keeps it.
//
// Resolution is a main-thread NSWorkspace call, so results are cached: the
// clipboard filter menu is rebuilt on every palette repaint, and looking up
// ten identifiers per repaint would be ten file system hits per keystroke.

enum AppIdentity {

    private static var cache: [String: String] = [:]

    /// User-visible app name for a bundle identifier.
    ///
    /// Falls back to the identifier's last component, capitalized, rather than
    /// to the raw reverse-DNS string: a filter that says "Unknown Helper" is
    /// more useful than one that says "com.vendor.helper.agent". Applications
    /// that are not installed anymore take this path, which is exactly what the
    /// clipboard history of a removed app looks like.
    static func displayName(forBundleID identifier: String) -> String {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Unknown app" }
        if let cached = cache[trimmed] { return cached }

        var resolved: String?
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmed),
           let bundle = Bundle(url: url) {
            // CFBundleName is what Finder and the Dock show; CFBundleDisplayName
            // wins when an app sets one ("Visual Studio Code" for "Code").
            resolved = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
        }
        let name = (resolved?.isEmpty == false ? resolved! : shortName(fromBundleID: trimmed))
        cache[trimmed] = name
        return name
    }

    /// Last component of a bundle identifier, humanized. Pure, so the fallback
    /// rule is unit-tested without touching the file system.
    ///
    /// "com.apple.Safari" → "Safari", "com.tinyspeck.slackmacgap" →
    /// "Slackmacgap" (ugly but recognizable), "-" → "Unknown app".
    static func shortName(fromBundleID identifier: String) -> String {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.split(separator: ".").last.map(String.init), !last.isEmpty else {
            return "Unknown app"
        }
        // A component that is already mixed case is a product name; an all-lower
        // one is a slug, so capitalize its first letter.
        if last.contains(where: { $0.isUppercase }) { return last }
        return last.prefix(1).uppercased() + last.dropFirst()
    }

    /// Test hook: clears the resolved-name cache.
    static func resetCache() { cache.removeAll() }
}
