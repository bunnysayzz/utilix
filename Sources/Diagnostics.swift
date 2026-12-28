import AppKit
import Foundation
import MetricKit

// MARK: - Local diagnostics
//
// Audit S10: when the app crashed, hung, or lost a permission, the user had
// nothing they could hand back. Feedback can be filed in-app, which carries a
// fixed diagnostics block, but nothing existed for "I do not want to file a
// bug, I just want the facts", and MetricKit (which is where crashes and hangs
// are reported on modern macOS) was unused.
//
// Doctrine, unchanged from the feedback path: everything here is local. Nothing
// is sent anywhere, nothing is scheduled, and the report carries version facts,
// permission states, counts and the same scrubbed log tail the feedback block
// uses. No clipboard text, no snippet content, no chat, no file paths outside
// the app's own log folder (AppLogScrub strips the home directory and IDs).

/// Receives MetricKit's daily metrics and its crash/hang diagnostics and keeps
/// them as files in the app's log folder, newest first, capped.
///
/// MetricKit delivers on a background queue and only when the system has
/// something to give (typically one metric payload a day, diagnostics after a
/// crash), so there is no polling here and nothing runs when the app is idle.
final class DiagnosticsCollector: NSObject, MXMetricManagerSubscriber {
    static let shared = DiagnosticsCollector()

    /// Newest-first cap. The folder is meant to be handed to someone, not kept
    /// forever; a dozen payloads covers the useful window.
    static let maxFiles = 12
    static let folderName = "diagnostics"

    private let queue = DispatchQueue(label: "com.utilix.menubar.diagnostics", qos: .utility)
    private let lock = NSLock()
    private var storedCount = 0
    private var storedLastAt: Date?

    /// Payloads written this launch. Read from the UI, written from MetricKit's
    /// queue, so both sides take the lock.
    var payloadCount: Int {
        lock.lock(); defer { lock.unlock() }
        return storedCount
    }

    var lastPayloadAt: Date? {
        lock.lock(); defer { lock.unlock() }
        return storedLastAt
    }

    /// Registering twice would double every payload; the manager deduplicates
    /// but this keeps it honest.
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        MXMetricManager.shared.add(self)
    }

    func stop() {
        guard started else { return }
        started = false
        MXMetricManager.shared.remove(self)
    }

    // MARK: MXMetricManagerSubscriber

    func didReceive(_ payloads: [MXMetricPayload]) {
        write(payloads.map { ("metric", $0.jsonRepresentation()) })
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        write(payloads.map { ("diagnostic", $0.jsonRepresentation()) })
    }

    // MARK: Writing (off-main, capped)

    private func write(_ items: [(kind: String, data: Data)]) {
        guard !items.isEmpty, let folder = Self.folderURL() else { return }
        let now = Date()
        queue.async { [weak self] in
            guard let self else { return }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                AppLog.append("diagnostics folder unavailable: \(error.localizedDescription)")
                return
            }
            for (index, item) in items.enumerated() {
                let url = folder.appendingPathComponent(Self.fileName(kind: item.kind, date: now, index: index))
                do {
                    try item.data.write(to: url, options: .atomic)
                } catch {
                    AppLog.append("diagnostics write failed (\(item.kind))")
                    continue
                }
                self.lock.lock()
                self.storedCount += 1
                self.storedLastAt = now
                self.lock.unlock()
            }
            Self.prune(in: folder)
            AppLog.append("diagnostics payload stored (\(items.count))")
        }
    }

    /// Deletes the oldest payloads once the cap is exceeded. Failures are
    /// ignored: a full disk must not break diagnostics collection.
    private static func prune(in folder: URL) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        let files = names.filter { $0.hasSuffix(".json") }.map { folder.appendingPathComponent($0) }
        for url in expired(files) { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Pure rules (unit-tested)

    static func folderURL() -> URL? {
        guard let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else {
            return nil
        }
        return logs.appendingPathComponent("Logs/Utilix/\(folderName)")
    }

    /// Sortable, colon-free, UTC. Colons are illegal in Finder paths and make
    /// the name unreadable in a shell; the format keeps a plain directory
    /// listing in chronological order.
    static func fileName(kind: String, date: Date, index: Int = 0) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss'Z'"
        let suffix = index == 0 ? "" : "-\(index)"
        return "\(kind)-\(formatter.string(from: date))\(suffix).json"
    }

    /// The subset of `files` to delete to keep only the `keeping` newest. Ties
    /// on modification date fall back to the name so the result is stable
    /// (deleting a different file each launch would be its own bug).
    static func expired(_ files: [URL], keeping: Int = DiagnosticsCollector.maxFiles) -> [URL] {
        guard keeping >= 0, files.count > keeping else { return [] }
        let sorted = files.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? nil
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? nil
            if lDate != rDate { return (lDate ?? .distantPast) > (rDate ?? .distantPast) }
            return lhs.lastPathComponent > rhs.lastPathComponent
        }
        return Array(sorted.dropFirst(keeping))
    }
}

/// The report a user can copy and paste anywhere, and the folder it points at.
enum DiagnosticsReport {

    /// Local, human-readable report: the same version facts the feedback block
    /// carries, plus how many MetricKit payloads are on disk and the scrubbed
    /// log tail. Never a network call.
    static func local(collector: DiagnosticsCollector = .shared, now: Date = Date()) -> String {
        var sections = [FeedbackReporter.liveDiagnostics()]
        sections.append("Diagnostics payloads: \(collector.payloadCount)")
        if let last = collector.lastPayloadAt {
            let formatter = ISO8601DateFormatter()
            sections.append("Last payload: \(formatter.string(from: last))")
        } else {
            sections.append("Last payload: none yet (MetricKit reports on the system's schedule)")
        }
        if let folder = DiagnosticsCollector.folderURL() {
            sections.append("Folder: \(AppLogScrub.scrub(folder.path))")
        }
        let tail = AppLog.tailForReport(maxChars: 1_500)
        if !tail.isEmpty {
            sections.append("Recent log:")
            sections.append(tail)
        }
        return sections.joined(separator: "\n")
    }

    /// Copies the report. Returns false only when the pasteboard refuses, so the
    /// caller can say so instead of showing a silent button.
    static func copyToClipboard(_ text: String? = nil) -> Bool {
        let payload = text ?? local()
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(payload, forType: .string)
    }

    /// Reveals the diagnostics folder in Finder (created on demand, so the
    /// button never opens nothing).
    @discardableResult
    static func revealFolder() -> Bool {
        guard let folder = DiagnosticsCollector.folderURL() else { return false }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([folder])
        return true
    }
}
