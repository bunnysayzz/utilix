import Foundation

// MARK: - Screenshot naming
//
// One formatter for every save path. It used to live in Utilities and was used
// only by the editor-off delivery: the editor's Save panel wrote a literal
// "Screenshot.png" while delivery wrote a timestamped name, and neither checked
// whether the name was taken. The delivery path overwrote in place, so two
// shots in the same second silently lost the first.
//
// Shape: "Screenshot 2026-09-21 at 14.03.07.png". Sortable, no colons (legal but
// ugly in Finder), and dots read the same as colons in a 24-hour stamp.

enum ScreenshotNaming {

    /// Timestamped stem, no extension: "Screenshot 2026-09-21 at 14.03.07".
    static func stem(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "'Screenshot' yyyy-MM-dd 'at' HH.mm.ss"
        return formatter.string(from: now)
    }

    /// Stem plus extension, as suggested to a save panel.
    static func fileName(now: Date = Date(), fileExtension: String = "png") -> String {
        "\(stem(now: now)).\(fileExtension)"
    }

    /// A URL in `directory` that does not exist yet: the base name, then
    /// "… 2", "… 3". Nothing is ever overwritten by a save the user did not
    /// consent to in a save panel (which is the only place an overwrite is
    /// asked about).
    static func uniqueURL(in directory: URL,
                          stem: String,
                          fileExtension: String = "png",
                          fileManager: FileManager = .default) -> URL {
        let base = directory.appendingPathComponent("\(stem).\(fileExtension)")
        if !fileManager.fileExists(atPath: base.path) { return base }
        for index in 2...999 {
            let candidate = directory.appendingPathComponent("\(stem) \(index).\(fileExtension)")
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
        }
        // A folder with 999 collisions is a mistake; the name still has to be
        // unique, so the last resort is to make it so.
        let suffix = UUID().uuidString.prefix(6)
        return directory.appendingPathComponent("\(stem) \(suffix).\(fileExtension)")
    }
}

// MARK: - Screenshot delivery
//
// Editor-off delivery has two independent channels (clipboard, file) and one
// status line. The old code reported `copied || saved` as success and built the
// toast from whichever parts happened to succeed, so "Both" with a failed save
// told the user "Screenshot copied" and never mentioned the missing file.
// An Outcome keeps the channels separate and names every failure.

enum ScreenshotDelivery {

    struct Outcome: Equatable {
        var copied: Bool = false
        var savedURL: URL? = nil
        /// Plain-language clauses, one per failed channel.
        var failures: [String] = []

        var succeeded: Bool { copied || savedURL != nil }

        /// What the toast and the status line say. Success parts first, then
        /// every failure, so a half-done delivery can never read as done.
        var summary: String {
            var parts: [String] = []
            if copied { parts.append("copied") }
            if let savedURL { parts.append("saved as \(savedURL.lastPathComponent)") }
            guard !parts.isEmpty else {
                return failures.isEmpty
                    ? "Couldn't deliver the shot."
                    : "Couldn't deliver the shot: \(failures.joined(separator: "; "))."
            }
            return failures.isEmpty
                ? parts.joined(separator: " + ")
                : parts.joined(separator: " + ") + " · " + failures.joined(separator: "; ")
        }

        /// The failure clauses alone, for a body line under a successful title.
        var failureNote: String? {
            failures.isEmpty ? nil : failures.joined(separator: "; ")
        }
    }

    /// Clause for a clipboard that refused the write.
    static let clipboardRefused = "the clipboard refused it"

    /// Clause for a save that threw (permissions, disk full, read-only target).
    static func saveFailed(folder: String, reason: String) -> String {
        "couldn't save to \(folder) (\(reason))"
    }

    /// Clause for a destination folder the system cannot resolve (for example
    /// an unmounted volume, or Desktop missing for a managed account).
    static func folderUnavailable(_ label: String) -> String {
        "the \(label) folder isn't available"
    }
}
