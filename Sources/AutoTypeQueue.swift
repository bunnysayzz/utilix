import Foundation

// MARK: - AutoTypeQueue
// Pure auto-type job queue (Foundation-only). Queues multi-block typing so
// long jobs run in order with per-app key delays (Espanso app-specific
// configs pattern): browsers need slower gaps than native apps, VMs slower
// still. The AX engine (AutoTypingManager) drains one job at a time;
// retryFrom(line:) resumes a failed job at a line boundary instead of
// retyping from the top.

struct AutoTypeJob: Equatable, Identifiable {
    var id: UUID = UUID()
    var text: String
    /// Target app bundle ID (for per-app delay lookup + focus restore).
    var bundleID: String?
    /// Override key delay for this job (nil = resolve from app/default).
    var keyDelayMs: Int?

    init(text: String, bundleID: String? = nil, keyDelayMs: Int? = nil) {
        self.text = text
        self.bundleID = bundleID
        self.keyDelayMs = keyDelayMs
    }
}

enum AutoTypeQueue {
    /// Default key delay floor (matches the engine's ≥5ms gap rule).
    static let defaultKeyDelayMs = 7
    /// Slower presets for hostile targets (browsers, VMs, remote desktop).
    static let browserKeyDelayMs = 12
    static let vmKeyDelayMs = 20

    /// Resolves the key delay: job override → per-app map → default.
    static func keyDelay(for job: AutoTypeJob, perApp: [String: Int]) -> Int {
        if let override = job.keyDelayMs { return max(override, 5) }
        if let bundle = job.bundleID, let saved = perApp[bundle] { return max(saved, 5) }
        return defaultKeyDelayMs
    }

    /// Remaining text from 1-based `line` (retry-from-line). Nil when the
    /// line is out of range. Line splitting preserves all other content
    /// exactly (no normalization, the engine owns that).
    static func retryFrom(text: String, line: Int) -> String? {
        guard line >= 1 else { return nil }
        let lines = text.components(separatedBy: "\n")
        guard line <= lines.count else { return nil }
        return lines[(line - 1)...].joined(separator: "\n")
    }

    /// Splits a job list into (done, pending) around a queue position.
    /// Pure bookkeeping for the queue UI (job 2 of 5, …).
    static func progress(total: Int, index: Int) -> (done: Int, pending: Int) {
        let clamped = min(max(index, 0), total)
        return (clamped, total - clamped)
    }

    /// Built-in slow-target floor (no user map needed): browsers and VMs /
    /// remote desktops drop synthetic keys at full speed, so queued and
    /// direct runs floor at these presets. Prefix-matched, case-insensitive.
    static func defaultDelayMs(forBundleID bundleID: String?) -> Int {
        guard let id = bundleID?.lowercased(), !id.isEmpty else { return defaultKeyDelayMs }
        if vmBundlePrefixes.contains(where: { id.hasPrefix($0) }) { return vmKeyDelayMs }
        if browserBundlePrefixes.contains(where: { id.hasPrefix($0) }) { return browserKeyDelayMs }
        return defaultKeyDelayMs
    }

    private static let browserBundlePrefixes = [
        "com.google.chrome", "com.apple.safari", "org.mozilla.firefox",
        "com.microsoft.edgemac", "com.brave.browser", "company.thebrowser",
        "app.zen-browser.zen", "com.opera.", "com.vivaldi.",
    ]

    private static let vmBundlePrefixes = [
        "com.vmware.", "com.parallels.", "org.virtualbox.",
        "com.citrix.", "com.microsoft.rdc", "com.teamviewer.",
        "com.anydesk.", "com.rustdesk.", "com.amazon.workspaces",
    ]
}
