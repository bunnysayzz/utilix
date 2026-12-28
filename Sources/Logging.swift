import Foundation
import os

/// Module-scope shadow of `Swift.print` so the app's diagnostic logging
/// compiles down to a no-op in release builds. Call sites are unchanged;
/// anything that must always reach the console should call `Swift.print`.
@inline(__always)
func print(_ items: Any..., separator: String = " ", terminator: String = "\n") {
    #if DEBUG
    Swift.print(items.map { String(describing: $0) }.joined(separator: separator), terminator: terminator)
    #endif
}

/// Always-on operational log (release-visible): post-update snapshot +
/// verify lines. Everything else stays on the debug-only print channel
/// above. One logger, one subsystem, one category: filter Console on
/// "Utilix/updates" to audit an update end to end.
enum UpdateLog {
    private static let logger = Logger(subsystem: "com.utilix.menubar", category: "updates")

    static func snapshot(_ message: String) {
        logger.info("\(message, privacy: .public)")
    }

    static func verify(_ message: String) {
        logger.notice("\(message, privacy: .public)")
    }
}

/// WebChat load-path trace (LOAD-ONLY, no URL contents, no page text, no
/// hosts beyond the navigation decision itself). Debug builds only (same
/// no-op-in-release contract as print above): enable from the command line
/// with UTILIX_WEBCHAT_TRACE=1. Release builds compile the call sites away
/// (see WebLog.trace), so the hot navigation path costs one boolean.
/// Filter Console on "Utilix/webchat" (subsystem com.utilix.menubar).
enum WebLog {
    private static let logger = Logger(subsystem: "com.utilix.menubar", category: "webchat")

    /// True only in DEBUG builds launched with UTILIX_WEBCHAT_TRACE=1.
    /// Checked once per call site; cheap enough for decidePolicyFor.
    static var isTracing: Bool {
#if DEBUG
        ProcessInfo.processInfo.environment["UTILIX_WEBCHAT_TRACE"] == "1"
#else
        false
#endif
    }

    /// One trace line (raw pane key + event class + decision). Debug-only:
    /// Uses the module print shadow (DEBUG real print; release no-op), so
    /// call sites vanish in release at zero cost. NOTE: call as `print`
    /// (not `Swift.print`) — the shadow is what compiles away in release.
    /// Capture: GUI-launched apps detach stdout, so ALSO mirror to a
    /// rotating file (~/Library/Logs/Utilix/webchat-trace.log) whenever
    /// tracing is on — the file is the reliable channel (verified
    /// 2026-09-17: stdout redirect captured nothing from `open -n`).
    static func trace(_ message: String) {
#if DEBUG
        if isTracing {
            print("[webchat] \(message)")
            WebTraceFile.append("[webchat] \(message)")
        }
#endif
    }
}

/// Release-visible lifecycle log file (always on, app-local).
///
/// Facts ONLY: launches, update check outcomes, report send outcomes,
/// error domain+codes. NEVER user content — call sites pass
/// constant-vocabulary strings only (no titles, bodies, paths, queries,
/// keys, notes). Capped (~128KB, oldest dropped), written off-main on a
/// serial queue, created lazily. The bug-report form attaches the
/// scrubbed tail (see tailForReport + FeedbackReporter.requestBody).
/// Not Unified Log: this file is readable back by the app without
/// spawning `log show` (slow, TCC-fragile).
enum AppLog {
    nonisolated static let fileName = "app.log"
    nonisolated static let capBytes = 128 * 1024
    /// Test hook: redirect the log directory in unit tests (reset after).
    static var directoryOverride: URL?

    private static let queue = DispatchQueue(label: "com.utilix.menubar.applog")

    nonisolated static func fileURL() -> URL? {
        if let override = directoryOverride { return override.appendingPathComponent(fileName) }
        // Redirect hook for the artifact smoke sweep (scripts/smoke_test_app.sh):
        // the check reads THIS process's lines only, and a smoke run never
        // appends to the user's real log.
        if let dir = ProcessInfo.processInfo.environment[logDirectoryKey], !dir.isEmpty {
            return URL(fileURLWithPath: dir).appendingPathComponent(fileName)
        }
        guard let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else { return nil }
        return logs.appendingPathComponent("Logs/Utilix/\(fileName)")
    }

    /// Env key that redirects the log directory (see fileURL).
    nonisolated static let logDirectoryKey = "UTILIX_LOG_DIR"

    /// Timestamped append, off-main. Fire-and-forget: logging never throws,
    /// never blocks the caller, never breaks the app.
    static func append(_ event: String) {
        queue.async {
            guard let url = fileURL() else { return }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                   let size = attrs[.size] as? Int, size > capBytes {
                    try? FileManager.default.removeItem(at: url)
                }
                let stamp = ISO8601DateFormatter().string(from: Date())
                let entry = "\(stamp) \(event)\n"
                if FileManager.default.fileExists(atPath: url.path) {
                    let handle = try FileHandle(forWritingTo: url)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    if let data = entry.data(using: .utf8) { try handle.write(contentsOf: data) }
                } else {
                    try entry.write(to: url, atomically: true, encoding: .utf8)
                }
            } catch {
                // Logging must never break the app.
            }
        }
    }

    /// Last lines of the log, scrubbed, capped at maxChars (kept from the
    /// end on line boundaries). Synchronous small read (file ≤ cap);
    /// called on the explicit report-send path only, never on hot paths.
    /// Empty when there is no log yet (fresh installs send facts only).
    nonisolated static func tailForReport(maxChars: Int) -> String {
        guard maxChars > 0, let url = fileURL(),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8), !text.isEmpty else { return "" }
        var kept: [String] = []
        var count = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).reversed() {
            guard count + line.count + 1 <= maxChars else { break }
            kept.append(String(line))
            count += line.count + 1
        }
        return AppLogScrub.scrub(kept.reversed().joined(separator: "\n"))
    }
}

/// Closed-vocabulary scrub for log tails (pure, unit-tested). Both rules
/// strictly shrink, so scrubbing after truncation never breaks the budget.
enum AppLogScrub {
    /// Home dir → ~, UUID-shaped tokens → <id>.
    static func scrub(_ text: String, home: String = NSHomeDirectory()) -> String {
        var out = text
        if !home.isEmpty {
            out = out.replacingOccurrences(of: home, with: "~")
        }
        let pattern = "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"
        if let re = try? NSRegularExpression(pattern: pattern) {
            out = re.stringByReplacingMatches(in: out,
                                              range: NSRange(out.startIndex..., in: out),
                                              withTemplate: "<id>")
        }
        return out
    }
}

/// Append-only trace file mirror (debug tracing only). One file, capped
/// (~256KB, oldest dropped), created lazily on first traced line. Never
/// read by the app — diagnostics only.
enum WebTraceFile {
    nonisolated static let fileName = "webchat-trace.log"

    nonisolated static func fileURL() -> URL? {
        // Same redirect hook as AppLog: a measurement or smoke run reads this
        // process's lines only, and never appends to the user's log.
        if let dir = ProcessInfo.processInfo.environment[AppLog.logDirectoryKey], !dir.isEmpty {
            return URL(fileURLWithPath: dir).appendingPathComponent(fileName)
        }
        guard let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else { return nil }
        return logs.appendingPathComponent("Logs/Utilix/\(fileName)")
    }

    /// Seconds since boot with millisecond resolution, prefixed to every line.
    ///
    /// A trace of load events without a clock cannot answer the only question
    /// that matters for "the web chat is not smooth": how long between asking
    /// for a pane and it being usable. Deltas between these stamps are that
    /// answer, which is why the stamp is monotonic (uptime) rather than
    /// wall-clock (immune to clock changes and NTP steps mid-session).
    nonisolated static func stamp() -> String {
        String(format: "%9.3f", ProcessInfo.processInfo.systemUptime)
    }

    static func append(_ line: String) {
        guard let url = fileURL() else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            // Cap: truncate past 256KB (trace sessions are short; the file
            // must never grow unbounded across launches).
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? Int, size > 256 * 1024 {
                try? FileManager.default.removeItem(at: url)
            }
            let entry = "\(stamp()) \(line)\n"
            if FileManager.default.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                if let data = entry.data(using: .utf8) { try handle.write(contentsOf: data) }
            } else {
                try entry.write(to: url, atomically: true, encoding: .utf8)
            }
        } catch {
            // Tracing must never break the app.
        }
    }
}
