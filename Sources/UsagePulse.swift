import Foundation

// MARK: - Anonymous usage pulse (one tiny ping per install per UTC day)
//
// Counts installs + daily actives + version split with zero PII: the body
// carries only the random install UUID (server stores its truncated hash),
// the marketing version, and the arch. No IP/UA stored server-side, no
// user content anywhere. Endpoint is the existing feedback worker
// (POST {host}/pulse, beside /report) — same host constant, same
// anonymous-no-auth doctrine (a baked-in secret is extractable).
//
// Client discipline (free-tier minimalism): once-daily UTC gate persisted
// in Tier-3 defaults, 8s ceiling, background queue, silent failure, NO
// retry (a missed day is a gap, never a debt). The day marker is recorded
// only on {ok:true}, so an offline launch retries next launch — bounded
// to one attempt per launch, server-deduped regardless.
//
// Consent: opt-OUT, default ON. Missing key means ON (fresh installs count
// from day one); About owns the toggle + one-line explainer. The opt-out
// key is allowlisted but NOT resettable: a Settings reset must never flip
// a privacy choice back on silently. The day marker IS resettable (a reset
// just re-pings once; the server collapses it).
enum UsagePulse {
    static let pulsePath = "/pulse"
    static let timeout: TimeInterval = 8

    /// Opt-out flag (missing = ON). Allowlisted, never reset.
    static let enabledKey = "utilix.pulseEnabled"
    /// Last UTC day successfully pinged ("YYYY-MM-DD"). Allowlisted +
    /// resettable (date marker, not a choice).
    static let lastDayKey = "utilix.lastPulseDay"

    /// True unless the user explicitly opted out. Injectable defaults
    /// (unit-tested, hermetic).
    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: enabledKey) != nil else { return true }
        return defaults.bool(forKey: enabledKey)
    }

    static func setEnabled(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: enabledKey)
    }

    /// UTC calendar day ("YYYY-MM-DD"). Injectable now (unit-tested).
    static func todayString(now: Date = Date()) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: now)
    }

    /// Pure gate: ping unless this exact day already landed. Any mismatch
    /// (nil, corrupt, stale) fires — the fail-open direction (a stray
    /// extra ping collapses server-side; a missed day is lost).
    static func shouldPulse(lastDay: String?, today: String) -> Bool {
        lastDay != today
    }

    /// JSON body for POST {host}/pulse. Caps mirrored server-side.
    static func requestBody(installID: String, version: String,
                            arch: String) -> [String: Any] {
        ["installID": installID, "version": version, "arch": arch]
    }

    /// Fire-and-forget launch ping. Returns immediately; everything runs
    /// off-main. Silent on every failure path (disabled, gated, offline,
    /// server codes) — counts never interrupt the user.
    static func maybePulse(defaults: UserDefaults = .standard) {
        guard isEnabled(defaults: defaults) else { return }
        let today = todayString()
        guard shouldPulse(lastDay: defaults.string(forKey: lastDayKey),
                          today: today) else { return }
        guard !FeedbackReporter.endpointHost.isEmpty,
              let base = URL(string: FeedbackReporter.endpointHost) else { return }
        let body = requestBody(
            installID: FeedbackReporter.installID(defaults: defaults),
            version: UtilixVersion.short,
            arch: FeedbackReporter.currentArchitecture())
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        var request = URLRequest(url: base.appendingPathComponent(pulsePath))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        URLSession(configuration: .ephemeral).dataTask(with: request) { data, _, _ in
            // Codes only in the log (closed worker vocabulary + transport),
            // never bodies, URLs, or IDs.
            var obj: [String: Any] = [:]
            if let data,
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                obj = parsed
            }
            guard (obj["ok"] as? Bool) == true else {
                AppLog.append("pulse failed \((obj["error"] as? String) ?? "transport")")
                return
            }
            defaults.set(today, forKey: lastDayKey)
            AppLog.append("pulse sent")
        }.resume()
    }
}
