import Foundation

// MARK: - FeedbackReporter (in-app bug + feature intake, zero redirects)
//
// The user writes a report INSIDE the app (the bug popover, from the
// palette footer, Settings → About, or the status menu); this
// layer posts it anonymously to our Cloudflare Worker, which validates,
// rate-limits, and files a GitHub issue on bunnysayzz/utilix. No browser,
// no GitHub login, no redirect. Sources: GitHub create-issue REST docs
// (POST /repos/{owner}/{repo}/issues, title required, labels need push
// access — the worker's owner token has it), Cloudflare post-JSON +
// rate-limit patterns.
//
// Privacy doctrine (matches ROADMAP anti-goals: no telemetry without
// consent, no user content in logs): the ONLY auto-attached data is the
// diagnostics block (version facts + scrubbed lifecycle tail) — fixed
// vocabulary, always included, NEVER clipboard/snippets/chat/settings.
// Submission is an explicit button tap (consent by construction).
// One Tier-3 anonymous counter key (install ID, random UUID, sent only on
// Send — rate-limit identity, never login, never tracking).

/// Report kind: bug (-> `bug` label) or feature (-> `enhancement`).
enum FeedbackKind: String, CaseIterable {
    case bug
    case feature

    var title: String {
        switch self {
        case .bug: return "Report a Bug"
        case .feature: return "Request a Feature"
        }
    }

    var icon: String {
        switch self {
        case .bug: return "exclamationmark.bubble"
        case .feature: return "lightbulb"
        }
    }

    var titlePlaceholder: String {
        switch self {
        case .bug: return "Downloads land empty on ChatGPT"
        case .feature: return "Pomodoro history for the week"
        }
    }

    var detailsPlaceholder: String {
        switch self {
        case .bug: return "What you did, what you expected, what happened instead…"
        case .feature: return "The problem, who it helps, what good looks like…"
        }
    }
}

enum FeedbackReporter {
    // MARK: Payload contract (mirrors worker.js caps exactly)

    /// Worker endpoint host. The PATH is part of the contract too
    /// (POST {host}/report). Deployed 2026-09-18, verified end to end
    /// (bug -> issue + `bug` label, feature -> issue + `enhancement`,
    /// bad_kind rejected). NOTE: the subdomain half is the Cloudflare
    /// ACCOUNT's workers.dev name (dashboard: Workers & Pages; API:
    /// DELETE then PUT /accounts/{id}/workers/subdomain — PUT alone
    /// 409s with 10036 when one already exists). Re-stamp this line if
    /// it ever changes.
    /// Empty = not configured: the form explains instead of failing.
    static var endpointHost: String = "https://utilix-feedback.utilix.workers.dev"
    static var reportPath: String { "/report" }

    /// Feature ideas live on GitHub (the in-app form is bug-only by
    /// design): About's "Suggest an idea" link lands here.
    static let ideasURLString = "https://github.com/bunnysayzz/utilix/issues/new"

    static let maxTitleChars = 120
    static let maxDetailsChars = 4000
    static let maxDiagnosticsChars = 2000

    /// Anonymous install-ID key (random UUID, generated once, persisted).
    /// Sent ONLY inside report bodies on explicit Send — the server's
    /// per-install quota identity. Not shown in UI, never logged.
    /// Tier-3 registered + resettable (see PersistenceService).
    static let installIDKey = "utilix.feedbackInstallID"

    /// Reads the persisted install ID, generating + storing one on first
    /// use. Injectable defaults (unit-tested, hermetic). A corrupt/blank
    /// stored value regenerates (never send an empty ID — the server
    /// would treat every such client as one quota bucket).
    static func installID(defaults: UserDefaults = .standard) -> String {
        if let stored = defaults.string(forKey: installIDKey),
           !stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return stored
        }
        let fresh = UUID().uuidString
        defaults.set(fresh, forKey: installIDKey)
        return fresh
    }

    /// Closed error set the form renders (never engine text). Mirrors the
    /// worker's error codes 1:1 — unknown codes degrade to sendFailed.
    /// Limit-shaped errors share tomorrow copy (never disclose counts,
    /// windows, or IP — the user only hears "try again tomorrow").
    enum SendError: String, Error {
        case badKind = "bad_kind"
        case badJSON = "bad_json"
        case missingFields = "missing_fields"
        case rateLimited = "rate_limited"
        case duplicate
        case upstreamUnreachable = "upstream_unreachable"
        case upstreamLimited = "upstream_limited"
        case upstreamError = "upstream_error"
        case notConfigured
        case offline
        case timedOut
        case sendFailed

        /// Plain-language copy for the inline state (repo rule: no modals).
        /// No message contains a digit-count, a time window, or the word
        /// "limit" (pinned by test — limits are never disclosed).
        var message: String {
            switch self {
            case .badKind, .badJSON, .missingFields:
                return "That report didn't pass validation. Check the fields and try again."
            case .rateLimited, .upstreamLimited:
                return "Thanks — please try again tomorrow."
            case .duplicate:
                return "Looks like this was already filed — thanks."
            case .upstreamUnreachable, .timedOut, .offline:
                return "Couldn't reach the report service. Check your connection and try again."
            case .upstreamError, .sendFailed:
                return "Couldn't file the report. Try again later."
            case .notConfigured:
                return "Reporting isn't set up in this build yet."
            }
        }

        static func from(code: String?) -> SendError {
            guard let code else { return .sendFailed }
            return SendError(rawValue: code) ?? .sendFailed
        }
    }

    // MARK: Diagnostics (version + OS + chip + model + memory + check + log tail)
    //
    // Auto-attached block, always included (no toggle, no preview — the
    // vocabulary is fixed, so there is nothing to consent per-field).
    // Triage-grade: app version, macOS version, chip, Mac model identifier,
    // memory GB, last manual update-check summary, plus the scrubbed tail
    // of the app-local lifecycle log (AppLog: launches, checks, sends,
    // error codes — never user content). NEVER clipboard/snippet/chat/
    // settings content (privacy doctrine). Pure over injected values
    // (unit-tested); the live overload below reads the real bundle/OS/
    // sysctl.
    //
    // Machine identity note: hw.model names the MODEL (MacBookAir15,2),
    // not the machine — same value for every unit of that model, so it
    // triages (which hardware) without fingerprinting (which unit).
    static func diagnosticsBlock(appVersion: String, macOSVersion: String,
                                 architecture: String, model: String? = nil,
                                 memoryGB: Int? = nil,
                                 lastCheckSummary: String? = nil) -> String {
        var block = ["Utilix \(appVersion)",
                     machineSummary(macOSVersion: macOSVersion, architecture: architecture,
                                    model: model, memoryGB: memoryGB)]
            .joined(separator: " · ")
        if let lastCheckSummary, !lastCheckSummary.isEmpty {
            block += "\nLast check: \(lastCheckSummary)"
        }
        return block
    }

    /// Machine line alone (no app version): About's "This Mac" row reads this,
    /// the bug report's block composes it — one rule, so the two can never
    /// disagree about the machine the user is describing. Unreadable values are
    /// OMITTED, never printed as "unknown" (absence reads as absence).
    static func machineSummary(macOSVersion: String, architecture: String,
                               model: String? = nil, memoryGB: Int? = nil) -> String {
        var parts = ["macOS \(macOSVersion)", architecture]
        if let model, !model.isEmpty { parts.append(model) }
        if let memoryGB, memoryGB > 0 { parts.append("\(memoryGB)GB") }
        return parts.joined(separator: " · ")
    }

    /// Live machine line for the running app (no network, no subprocess).
    static func liveMachineSummary() -> String {
        machineSummary(macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                       architecture: currentArchitecture(),
                       model: hardwareModel(),
                       memoryGB: memoryGB())
    }

    /// Live diagnostics for the running app.
    static func liveDiagnostics() -> String {
        diagnosticsBlock(appVersion: UtilixVersion.short,
                         macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                         architecture: currentArchitecture(),
                         model: hardwareModel(),
                         memoryGB: memoryGB(),
                         lastCheckSummary: lastCheckSummaryFromDefaults())
    }

    /// Last-check line without touching the @MainActor engine: reads the
    /// persisted row UserDefaults directly (same values About restores).
    /// Never triggers a check. Injectable defaults (unit-tested).
    static func lastCheckSummaryFromDefaults(_ defaults: UserDefaults = .standard) -> String? {
        UpdateCenter.lastCheckSummaryLine(
            lastCheckDate: defaults.object(forKey: UpdateCenter.lastCheckDateKey) as? Date,
            foundUpdate: defaults.bool(forKey: UpdateCenter.lastCheckFoundKey),
            version: defaults.string(forKey: UpdateCenter.lastCheckVersionKey))
    }

    /// Mac model identifier via sysctl hw.model ("MacBookAir15,2").
    /// Nil on failure (caller omits, never prints "unknown" — triage
    /// reads absence as absence, not as data). Shared helper (agent
    /// tools shell out for the same value; this path never spawns).
    static func hardwareModel() -> String? {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return nil }
        let model = String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
        return model.isEmpty ? nil : model
    }

    /// Whole-GB memory (16 for 16GB). Nil when unreadable (omitted).
    static func memoryGB() -> Int? {
        let bytes = ProcessInfo.processInfo.physicalMemory
        guard bytes > 0 else { return nil }
        return Int(bytes / (1024 * 1024 * 1024))
    }

    /// arm64/x86_64 via NXGetLocalArchInfo (no sysctl, no shell-out).
    /// Pure-mappable (unit-tested through the cputype constants).
    static func currentArchitecture() -> String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    // MARK: Validation (client-side, mirrors the worker)

    /// Nil when submittable, otherwise the inline hint. Pure (unit-tested).
    static func validationHint(title: String, details: String) -> String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Give it a one-line title."
        }
        if details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Add a few details — repro steps for bugs, the problem for ideas."
        }
        return nil
    }

    /// JSON body for POST {host}/report. Caps enforced (worker re-checks).
    /// Carries the anonymous install ID (quota identity) + a fresh
    /// reportUUID per tap (idempotency — a retried tap returns the
    /// original issue without refiling). Injectable install ID + UUID
    /// (unit-tested, hermetic — the live path passes the real ones).
    static func requestBody(kind: FeedbackKind, title: String, details: String,
                            includeDiagnostics: Bool, installID: String? = nil,
                            reportUUID: String? = nil,
                            defaults: UserDefaults = .standard) -> [String: Any] {
        var body: [String: Any] = [
            "kind": kind.rawValue,
            "title": String(title.prefix(maxTitleChars)),
            "details": String(details.prefix(maxDetailsChars)),
            "installID": installID ?? self.installID(defaults: defaults),
            "reportUUID": reportUUID ?? UUID().uuidString,
        ]
        if includeDiagnostics {
            // Facts + scrubbed lifecycle tail, still inside the worker's
            // 2000-char envelope (tail takes what's left after the facts;
            // fresh installs with no log yet send facts only).
            var diag = liveDiagnostics()
            let tailBudget = max(0, maxDiagnosticsChars - diag.count - "\nRecent log:\n".count)
            let tail = AppLog.tailForReport(maxChars: tailBudget)
            if !tail.isEmpty { diag += "\nRecent log:\n" + tail }
            body["diagnostics"] = String(diag.prefix(maxDiagnosticsChars))
        }
        return body
    }

    // MARK: Send (explicit tap only, 15s ceiling, manual resend only)

    /// Posts the report. Calls completion on MAIN. No auto-retries: the
    /// worker IS idempotent on reportUUID, so a manual resend (same UUID)
    /// safely returns the original issue — but automatic retries would
    /// still burn quota, so only the user re-taps.
    static func send(kind: FeedbackKind, title: String, details: String,
                     includeDiagnostics: Bool, reportUUID: String? = nil,
                     completion: @escaping (Result<String, SendError>) -> Void) {
        guard !endpointHost.isEmpty, let base = URL(string: endpointHost) else {
            DispatchQueue.main.async { completion(.failure(.notConfigured)) }
            return
        }
        // Single outcome choke point: every completion logs the closed
        // vocabulary (kind + sent/failed + error code) to the app-local
        // lifecycle log — never titles, bodies, URLs, or user content.
        let done: (Result<String, SendError>) -> Void = { result in
            switch result {
            case .success: AppLog.append("report \(kind.rawValue) sent")
            case .failure(let error): AppLog.append("report \(kind.rawValue) failed \(error.rawValue)")
            }
            completion(result)
        }
        let url = base.appendingPathComponent("report")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let data = try? JSONSerialization.data(
            withJSONObject: requestBody(kind: kind, title: title, details: details,
                                        includeDiagnostics: includeDiagnostics,
                                        reportUUID: reportUUID)) else {
            DispatchQueue.main.async { done(.failure(.sendFailed)) }
            return
        }
        request.httpBody = data
        URLSession(configuration: .ephemeral).dataTask(with: request) { data, _, error in
            DispatchQueue.main.async {
                if let nsError = error as NSError? {
                    if nsError.domain == NSURLErrorDomain,
                       nsError.code == NSURLErrorNotConnectedToInternet ||
                       nsError.code == NSURLErrorNetworkConnectionLost {
                        done(.failure(.offline))
                    } else if nsError.domain == NSURLErrorDomain,
                              nsError.code == NSURLErrorTimedOut {
                        done(.failure(.timedOut))
                    } else {
                        done(.failure(.sendFailed))
                    }
                    return
                }
                guard let data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    done(.failure(.sendFailed))
                    return
                }
                if (obj["ok"] as? Bool) == true {
                    done(.success((obj["issue_url"] as? String) ?? ""))
                } else {
                    done(.failure(SendError.from(code: obj["error"] as? String)))
                }
            }
        }.resume()
    }
}
