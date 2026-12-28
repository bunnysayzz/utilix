import Foundation
#if DEBUG
@testable import UtilixCore

// WebChat foundations: capability mapping (v1 set only, https URLs,
// allowlist hosts, icon assets), WebChatMode decode fallback, Tier-3 key
// registration (allowlist + resettable), and brand-asset presence.
// Pure, no network, no webviews.
func runWebChatTests() {

    T.run("v1 web set is exactly the 7 consumer chat sites") {
        let expected: [AIProvider] = [.openAI, .anthropic, .google, .xAI, .deepSeek, .mistral, .perplexity]
        T.expectEqual(AIProvider.webChatProviders, expected)
        for provider in AIProvider.allCases {
            T.expectEqual(provider.supportsWebChat, expected.contains(provider),
                          "\(provider.rawValue) capability drift")
        }
    }

    T.run("every web provider has an https entry URL, API-only has none") {
        for provider in AIProvider.webChatProviders {
            guard let url = provider.webChatURL else {
                T.fail("\(provider.rawValue) missing webChatURL")
                continue
            }
            T.expectEqual(url.scheme, "https", "\(provider.rawValue) must be https")
            T.expect(url.host != nil && !url.host!.isEmpty, "\(provider.rawValue) needs a host")
        }
        // Representative API-only providers (gateways, inference hosts,
        // bare-token hosts, custom slot) must stay URL-less.
        for provider in [AIProvider.agentRouter, .groq, .lepton, .ai21, .customOpenAI, .openRouter] {
            T.expectFalse(provider.supportsWebChat, "\(provider.rawValue) must stay API-only")
            T.expectNil(provider.webChatURL, "\(provider.rawValue) must have no web URL")
            T.expect(provider.webAllowedHosts.isEmpty, "\(provider.rawValue) must have no allowed hosts")
            T.expectNil(provider.webIconAssetName, "\(provider.rawValue) must have no icon asset")
        }
    }

    T.run("allowlist covers the entry host plus auth hosts") {
        for provider in AIProvider.webChatProviders {
            guard let host = provider.webChatURL?.host else { continue }
            // Entry host itself, or its registrable tail (www.perplexity.ai
            // allows perplexity.ai + www.perplexity.ai), must be listed.
            let coversEntry = provider.webAllowedHosts.contains { allowed in
                host == allowed || host.hasSuffix("." + allowed) || allowed.hasSuffix("." + host)
            }
            T.expect(coversEntry, "\(provider.rawValue) allowlist must cover \(host)")
            T.expect(!provider.webAllowedHosts.isEmpty, "\(provider.rawValue) allowlist empty")
        }
    }

    T.run("web icon assets resolve in the resource bundle") {
        // On-disk SPM bundle (executable-adjacent Utilix_UtilixCore.bundle
        // in both hosts): NSImage(named:) has no main bundle in the
        // plain-executable test host, so assert file presence instead.
        // Production uses NSImage(named:) like UtilixMenuBar.
        guard let bundleURL = WebChatTiles.resourceBundleURL(),
              let bundle = Bundle(url: bundleURL) else {
            T.fail("resource bundle not found next to test executable")
            return
        }
        for provider in AIProvider.webChatProviders {
            guard let asset = provider.webIconAssetName else {
                T.fail("\(provider.rawValue) missing icon asset name")
                continue
            }
            T.expectFalse(asset.isEmpty)
            T.expect(WebChatTiles.tileExists(asset: asset, in: bundle),
                      "missing tile asset: \(asset)")
        }
    }

    T.run("mode decode falls back to web on missing or corrupt values") {
        // Fresh installs land on web chat; stored "api" still wins.
        T.expectEqual(WebChatMode.decode(nil), .web)
        T.expectEqual(WebChatMode.decode(""), .web)
        T.expectEqual(WebChatMode.decode("webchat"), .web)
        T.expectEqual(WebChatMode.decode("web"), .web)
        T.expectEqual(WebChatMode.decode("api"), .api)
    }

    T.run("web chat keys are registered Tier-3 (allowlist + resettable)") {
        for key in ["aiWebChatEnabled", "aiWebChatProviders", "aiChatMode", "aiWebChatLastProvider",
                    "aiWebChatSidebarCollapsed", "aiWebChatPreload"] {
            T.expect(PersistenceService.userDefaultsAllowlist.contains(key),
                      "allowlist misses: \(key)")
            T.expect(PersistenceService.resettableEphemeralKeys.contains(key),
                      "resettable misses: \(key)")
        }
    }

    T.run("web chat defaults: on, web mode, no last provider") {
        // Fresh keys absent: enabled reads true, mode decodes web.
        // (Read via decode/bool fallbacks, never fabricating state.)
        // Stored OFF / "api" still win for existing users.
        T.expect(UserDefaults.standard.object(forKey: "aiWebChatEnabled") as? Bool ?? true)
        T.expectEqual(WebChatMode.decode(UserDefaults.standard.string(forKey: "aiChatMode")), .web)
    }

    // The reported failure: "Couldn't load OpenAI / The page took too long to
    // respond. Retry in a bit." over a pane that had never loaded. A cold first
    // load is now retried automatically instead of painting that card, and the
    // rules that decide it are pure.
    T.run("the first load of a cold pane is retried, not surfaced") {
        // A timeout, a dropped connection, a refused connection and an unknown
        // engine error are all worth another try.
        for code in [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost,
                     NSURLErrorCannotConnectToHost, NSURLErrorUnknown] {
            T.expect(WebChatPolicy.shouldAutoRetryLoad(domain: NSURLErrorDomain as String, code: code),
                     "NSURLError \(code) should be retried")
        }
        // Failures a retry cannot fix keep their honest card immediately.
        for code in [NSURLErrorNotConnectedToInternet, NSURLErrorCannotFindHost,
                     NSURLErrorDNSLookupFailed, NSURLErrorServerCertificateUntrusted,
                     NSURLErrorUnsupportedURL, NSURLErrorUserAuthenticationRequired] {
            T.expectFalse(WebChatPolicy.shouldAutoRetryLoad(domain: NSURLErrorDomain as String, code: code),
                          "NSURLError \(code) must not be retried")
        }
        // A cancelled load was superseded by us: still not a retry.
        T.expectFalse(WebChatPolicy.shouldAutoRetryLoad(domain: NSURLErrorDomain as String,
                                                       code: NSURLErrorCancelled))
        // Unknown domains (a WebKit error we do not classify) get one.
        T.expect(WebChatPolicy.shouldAutoRetryLoad(domain: "SomeEngineDomain", code: 7))

        // The provider's own 5xx is transient far more often than not.
        T.expect(WebChatPolicy.shouldAutoRetryStatus(code: 503))
        T.expect(WebChatPolicy.shouldAutoRetryStatus(code: 500))
        T.expectFalse(WebChatPolicy.shouldAutoRetryStatus(code: 404))
        T.expectFalse(WebChatPolicy.shouldAutoRetryStatus(code: 200))
    }

    T.run("auto-retry budget, backoff and painted gate") {
        T.expectEqual(WebChatPolicy.maxAutoRetries(), 3)
        // Backoff strictly grows and the whole run stays inside half a minute.
        let waits = (1...WebChatPolicy.maxAutoRetries()).map { WebChatPolicy.autoRetryDelaySeconds(attempt: $0) }
        T.expect(waits == waits.sorted(), "waits must not shrink: \(waits)")
        T.expect(waits[0] < waits[waits.count - 1], "the last wait must be the longest: \(waits)")
        T.expect(waits.reduce(0, +) <= 30, "total retry window: \(waits.reduce(0, +))s")
        T.expect(WebChatPolicy.autoRetryDelaySeconds(attempt: 0) >= 1, "never a busy loop")

        // Three retries, then the card. A pane that has painted is never
        // retried behind the user's back.
        T.expect(WebChatStore.shouldAutoRetry(spent: 0, retryable: true, hasPainted: false))
        T.expect(WebChatStore.shouldAutoRetry(spent: 2, retryable: true, hasPainted: false))
        T.expectFalse(WebChatStore.shouldAutoRetry(spent: 3, retryable: true, hasPainted: false))
        T.expectFalse(WebChatStore.shouldAutoRetry(spent: 0, retryable: false, hasPainted: false))
        T.expectFalse(WebChatStore.shouldAutoRetry(spent: 0, retryable: true, hasPainted: true))
    }

    T.run("launch warm only for someone who actually uses web chat") {
        // The reported case: web mode, enabled, preload on.
        T.expect(WebChatStore.shouldWarmAtLaunch(isPreloadEnabled: true, isEnabled: true,
                                                mode: .web, lastProviderRaw: "openAI"))
        // API mode but web mode has been used before: still worth warming.
        T.expect(WebChatStore.shouldWarmAtLaunch(isPreloadEnabled: true, isEnabled: true,
                                                mode: .api, lastProviderRaw: "anthropic"))
        // API-only user who never touched web chat: no WebKit pane for them.
        T.expectFalse(WebChatStore.shouldWarmAtLaunch(isPreloadEnabled: true, isEnabled: true,
                                                     mode: .api, lastProviderRaw: nil))
        // Either switch off means no warm, whatever the mode says.
        T.expectFalse(WebChatStore.shouldWarmAtLaunch(isPreloadEnabled: false, isEnabled: true,
                                                     mode: .web, lastProviderRaw: "openAI"))
        T.expectFalse(WebChatStore.shouldWarmAtLaunch(isPreloadEnabled: true, isEnabled: false,
                                                     mode: .web, lastProviderRaw: "openAI"))
        // The launch warm trails the palette warm, and both are sub-second-ish.
        T.expect(WebChatStore.launchWarmDelaySeconds() > WebChatStore.warmDelaySeconds())
        T.expect(WebChatStore.launchWarmDelaySeconds() <= 3)
    }

    T.run("store derives visible providers from capability + overrides") {
        // Absent overrides = all v1 visible (no migration needed).
        T.expectEqual(WebChatStore.visibleProviders(overrides: [:]), AIProvider.webChatProviders)
        // Hiding flows through the same override map the chips write.
        let hidden = WebChatStore.visibleProviders(overrides: ["anthropic": false])
        T.expectFalse(hidden.contains(.anthropic))
        T.expect(hidden.contains(.openAI))
    }

    T.run("effective mode falls back to api when web is unavailable") {
        let all = AIProvider.webChatProviders
        // Disabled always reads api, whatever the mode says.
        T.expectEqual(WebChatStore.effectiveMode(isEnabled: false, mode: .web, visible: all), .api)
        T.expectNil(WebChatStore.effectiveProvider(effectiveMode: .api, lastRaw: "deepseek", visible: all))
        // Enabled + web + visible: last provider wins, else first visible.
        let mode = WebChatStore.effectiveMode(isEnabled: true, mode: .web, visible: all)
        T.expectEqual(mode, .web)
        T.expectEqual(WebChatStore.effectiveProvider(effectiveMode: mode, lastRaw: "deepseek", visible: all), .deepSeek)
        T.expectEqual(WebChatStore.effectiveProvider(effectiveMode: mode, lastRaw: nil, visible: all), .openAI)
        // Hidden last provider falls forward to the first visible.
        let minusDeep = all.filter { $0 != .deepSeek }
        T.expectEqual(WebChatStore.effectiveProvider(effectiveMode: mode, lastRaw: "deepseek", visible: minusDeep), .openAI)
        // Unknown last raw falls forward too (never dangling).
        T.expectEqual(WebChatStore.effectiveProvider(effectiveMode: mode, lastRaw: "nope", visible: all), .openAI)
        // Nothing visible: back to api, provider nil (never dangling).
        T.expectEqual(WebChatStore.effectiveMode(isEnabled: true, mode: .web, visible: []), .api)
        T.expectNil(WebChatStore.effectiveProvider(effectiveMode: .api, lastRaw: "deepseek", visible: []))
    }

    T.run("LRU victim is the least-recently-used pane") {
        T.expectEqual(WebChatStore.lruVictim(lastUsed: ["a": 3, "b": 1, "c": 2]), "b")
        T.expectNil(WebChatStore.lruVictim(lastUsed: [:]))
    }

    T.run("navigation policy: allowed hosts in-view, foreign external") {
        // Pure classifier mirror of the coordinator rule (allowlist hit =
        // in-view, foreign = NSWorkspace). Classifier itself is pure.
        for provider in AIProvider.webChatProviders {
            guard let host = provider.webChatURL?.host?.lowercased() else { continue }
            T.expect(WebChatPolicy.shouldLoadInView(host: host, allowedHosts: provider.webAllowedHosts),
                      "\(provider.rawValue) entry host must load in-view")
            T.expectFalse(WebChatPolicy.shouldLoadInView(host: "evil.example.com", allowedHosts: provider.webAllowedHosts),
                          "\(provider.rawValue) must send foreign hosts external")
        }
        // Subdomain of an allowed host stays in-view (login flows).
        T.expect(WebChatPolicy.shouldLoadInView(host: "sub.accounts.google.com",
                                                allowedHosts: ["accounts.google.com"]))
    }

    T.run("navigation verdict: subframes in-view, popups defer, main policed") {
        // The reported bug: the hCaptcha checkbox iframe
        // (newassets.hcaptcha.com/.../hcaptcha.html#frame=checkbox-invisible)
        // is a SUBFRAME — it must load in-view, never pop a browser tab.
        let allowed = AIProvider.anthropic.webAllowedHosts
        T.expectEqual(WebChatPolicy.verdict(isMainFrame: false, targetIsNil: false,
                                            host: "newassets.hcaptcha.com",
                                            allowedHosts: allowed), .allow)
        // about:blank + CDN subframes: in-view (host is empty/foreign,
        // must not matter off the main frame).
        T.expectEqual(WebChatPolicy.verdict(isMainFrame: false, targetIsNil: false,
                                            host: "", allowedHosts: allowed), .allow)
        T.expectEqual(WebChatPolicy.verdict(isMainFrame: false, targetIsNil: false,
                                            host: "cdn.foreign.example.com",
                                            allowedHosts: allowed), .allow)
        // New window (target=_blank, window.open): defer — createWebViewWith
        // applies the host allowlist exactly once (routing here too would
        // double-open external links: one tab per handler).
        T.expectEqual(WebChatPolicy.verdict(isMainFrame: false, targetIsNil: true,
                                            host: "evil.example.com",
                                            allowedHosts: allowed), .deferToPopup)
        T.expectEqual(WebChatPolicy.verdict(isMainFrame: false, targetIsNil: true,
                                            host: "claude.ai",
                                            allowedHosts: allowed), .deferToPopup)
        // Main frame: the host allowlist decides (unchanged behavior).
        let entry = AIProvider.anthropic.webChatURL?.host ?? "claude.ai"
        T.expectEqual(WebChatPolicy.verdict(isMainFrame: true, targetIsNil: false,
                                            host: entry, allowedHosts: allowed), .allow)
        T.expectEqual(WebChatPolicy.verdict(isMainFrame: true, targetIsNil: false,
                                            host: "evil.example.com",
                                            allowedHosts: allowed), .external)
    }

    T.run("sidebar collapse key is registered Tier-3") {
        T.expect(PersistenceService.userDefaultsAllowlist.contains("aiWebChatSidebarCollapsed"),
                  "allowlist misses rail key")
        T.expect(PersistenceService.resettableEphemeralKeys.contains("aiWebChatSidebarCollapsed"),
                  "resettable misses rail key")
    }

    T.run("warm delay is a short idle slot, not instant") {
        // Palette activation + Search focus win the first milliseconds;
        // the warm must trail them, but stay under a second (instant-feel
        // budget for the AI→Web flip).
        let delay = WebChatStore.warmDelaySeconds()
        T.expect(delay >= 0.3 && delay <= 1.0, "warm delay out of band: \(delay)")
    }

    T.run("loading timeout is a bounded escape hatch, not instant") {
        // Too short (<10s) fails slow provider SPAs on first paint; too
        // long (>60s) leaves the skeleton stuck past any reasonable load.
        let timeout = WebChatStore.loadingTimeoutSeconds()
        T.expect(timeout >= 10 && timeout <= 60, "loading timeout out of band: \(timeout)")
    }

    T.run("custom URL validation: https-only, host required, plain errors") {
        // Valid shapes normalize (bare host gains https, slashes trim).
        let (bare, bareErr) = WebCustomSiteURL.normalize("example.com/chat")
        T.expectNil(bareErr)
        T.expectEqual(bare, "https://example.com/chat")
        let (trail, _) = WebCustomSiteURL.normalize("https://example.com///")
        T.expectEqual(trail, "https://example.com")
        // Rejections carry plain-language reasons (UI shows them inline).
        let (_, emptyErr) = WebCustomSiteURL.normalize("   ")
        T.expect(!(emptyErr ?? "").isEmpty)
        let (_, httpErr) = WebCustomSiteURL.normalize("http://example.com/")
        T.expect((httpErr ?? "").contains("http"), "http rejection must name http: \(httpErr ?? "")")
        let (_, garbageErr) = WebCustomSiteURL.normalize("not a url at all")
        T.expect(!(garbageErr ?? "").isEmpty)
        let (_, schemeErr) = WebCustomSiteURL.normalize("ftp://example.com/x")
        T.expect(!(schemeErr ?? "").isEmpty)
    }

    T.run("custom label derives host without www") {
        T.expectEqual(WebCustomSiteURL.label(for: "https://www.example.com/chat"), "example.com")
        T.expectEqual(WebCustomSiteURL.label(for: "https://chat.example.com/"), "chat.example.com")
    }

    T.run("favicon sniff rejects HTML error pages, accepts images") {
        // The grok.com trap: 200 + text/html body must not decode.
        T.expectFalse(WebCustomSiteURL.isImageContentType("text/html; charset=utf-8"))
        T.expectFalse(WebCustomSiteURL.isImageContentType(nil))
        T.expectFalse(WebCustomSiteURL.isImageContentType("application/json"))
        T.expect(WebCustomSiteURL.isImageContentType("image/png"))
        T.expect(WebCustomSiteURL.isImageContentType("image/x-icon"))
        T.expect(WebCustomSiteURL.isImageContentType("image/svg+xml"))
    }

    T.run("selection namespace: provider raws vs custom ids disjoint") {
        // Built-in raws never resolve as custom; customs round-trip.
        T.expectNil(WebChatSelection.customID(from: "openai"))
        T.expectNil(WebChatSelection.customID(from: nil))
        T.expectNil(WebChatSelection.customID(from: ""))
        T.expectNil(WebChatSelection.customID(from: "custom:"))
        T.expectNil(WebChatSelection.customID(from: "custom:a:b"))
        let id = UUID().uuidString.lowercased()
        T.expectEqual(WebChatSelection.customID(from: WebChatSelection.customRaw(id: id)), id)
        T.expect(WebChatSelection.isCustom(raw: WebChatSelection.customRaw(id: id)))
        T.expectFalse(WebChatSelection.isCustom(raw: "anthropic"))
        T.expectEqual(WebCustomSite.visibilityKey(for: id), "custom:\(id)")
    }

    T.run("custom-only web mode still mounts (built-ins empty)") {
        // effectiveMode unions customs: all built-ins hidden + one custom
        // visible must still read .web (else custom-only users strand on
        // API with no way into their site).
        T.expectEqual(WebChatStore.effectiveMode(isEnabled: true, mode: .web, visible: [], hasCustomVisible: true), .web)
        T.expectEqual(WebChatStore.effectiveMode(isEnabled: true, mode: .web, visible: [], hasCustomVisible: false), .api)
        T.expectEqual(WebChatStore.effectiveMode(isEnabled: false, mode: .web, visible: [], hasCustomVisible: true), .api)
    }

    T.run("custom site budgets: count cap + favicon byte cap sane") {
        T.expect(WebCustomSite.maxSites >= 5 && WebCustomSite.maxSites <= 50)
        T.expect(WebCustomSite.faviconMaxBytes >= 16 * 1024 && WebCustomSite.faviconMaxBytes <= 256 * 1024)
    }

    T.run("entry loads resolve in-view: allowlist covers every redirect the probe saw") {
        // Verified 2026-09-17 with a real WKWebView probe (default UA,
        // fresh profile): every entry didFinish in-view with zero
        // main-frame external cancels. The probe-observed main-frame hosts
        // below must ALL classify in-view — a miss here is the wedged
        // Loading state (cancel is silent, overlay never clears).
        let observed: [(AIProvider, [String])] = [
            (.openAI, ["chatgpt.com"]),
            (.anthropic, ["claude.ai"]),       // /login bounce stays same-host
            (.google, ["gemini.google.com"]),  // /app bounce stays same-host
            (.xAI, ["grok.com"]),
            (.deepSeek, ["chat.deepseek.com"]), // /sign_in bounce stays same-host
            (.mistral, ["chat.mistral.ai"]),   // /chat bounce stays same-host
            (.perplexity, ["www.perplexity.ai"]),
        ]
        for (provider, hosts) in observed {
            for host in hosts {
                T.expect(WebChatPolicy.shouldLoadInView(host: host, allowedHosts: provider.webAllowedHosts),
                         "\(provider.rawValue) must load \(host) in-view")
                T.expectEqual(WebChatPolicy.verdict(isMainFrame: true, targetIsNil: false,
                                                    host: host, allowedHosts: provider.webAllowedHosts), .allow)
            }
        }
    }

    T.run("foreign main frames stay external (clicks escape, entry never does)") {
        // The external branch exists for user CLICK navigations (docs,
        // share links, foreign OAuth) — the entry load always resolves
        // in-view (test above). Clicking out must still escape.
        // navigationTypeRaw: 0 = .linkActivated (true click), 1 =
        // .formSubmitted, -1 = .other (server-driven). Unknown initiator
        // (nil, e.g. programmatic) stays conservative = external.
        for provider in AIProvider.webChatProviders {
            let allowed = provider.webAllowedHosts
            T.expectEqual(WebChatPolicy.verdict(isMainFrame: true, targetIsNil: false,
                                                host: "docs.foreign.example.com",
                                                allowedHosts: allowed,
                                                navigationTypeRaw: 0), .external)
            T.expectEqual(WebChatPolicy.verdict(isMainFrame: true, targetIsNil: false,
                                                host: "docs.foreign.example.com",
                                                allowedHosts: allowed,
                                                navigationTypeRaw: nil), .external)
        }
    }

    T.run("server-driven login bounces stay in-pane (Safari-eject regression)") {
        // Login is redirects + form POSTs, not clicks: a foreign main
        // frame with a server-driven initiator must NOT eject to Safari
        // (ejecting mid-login writes cookies to Safari's jar — our named
        // store is Safari-isolated — and the pane stays logged out).
        // Sources: turbo-ios#134, goofy/SafariLoginController.
        let allowed = AIProvider.google.webAllowedHosts
        for type in [-1, 1, 2, 3, 4] {  // other/form/formResubmit/backForward/reload
            T.expectEqual(WebChatPolicy.verdict(isMainFrame: true, targetIsNil: false,
                                                host: "sso.foreign-idp.example.com",
                                                allowedHosts: allowed,
                                                navigationTypeRaw: type), .allowRedirect,
                          "server-driven type \(type) must stay in-pane")
        }
        // But a real CLICK on the same foreign host still escapes.
        T.expectEqual(WebChatPolicy.verdict(isMainFrame: true, targetIsNil: false,
                                            host: "sso.foreign-idp.example.com",
                                            allowedHosts: allowed,
                                            navigationTypeRaw: 0), .external)
        // Allowed hosts load regardless of initiator (entry never bounces).
        T.expectEqual(WebChatPolicy.verdict(isMainFrame: true, targetIsNil: false,
                                            host: "gemini.google.com",
                                            allowedHosts: allowed,
                                            navigationTypeRaw: 0), .allow)
        // Subframes + popups ignore initiator (unchanged rules).
        T.expectEqual(WebChatPolicy.verdict(isMainFrame: false, targetIsNil: false,
                                            host: "evil.example.com",
                                            allowedHosts: allowed,
                                            navigationTypeRaw: 1), .allow)
        T.expectEqual(WebChatPolicy.verdict(isMainFrame: false, targetIsNil: true,
                                            host: "evil.example.com",
                                            allowedHosts: allowed,
                                            navigationTypeRaw: 1), .deferToPopup)
    }

    T.run("auth-graph allowlist covers login bounces (no Safari eject)") {
        // Each provider's login chain must resolve in-view: entry host +
        // provider auth roots + Google/Apple SSO (+ Microsoft for xAI).
        // A miss here = mid-login eject to Safari = logged-out pane.
        let chains: [(AIProvider, [String])] = [
            (.openAI, ["chatgpt.com", "auth.openai.com", "openai.com", "accounts.google.com", "appleid.apple.com", "idmsa.apple.com"]),
            (.anthropic, ["claude.ai", "anthropic.com", "console.anthropic.com", "accounts.google.com"]),
            (.google, ["gemini.google.com", "accounts.google.com", "google.com", "myaccount.google.com"]),
            (.xAI, ["grok.com", "x.com", "login.x.com", "login.microsoftonline.com", "login.live.com", "accounts.google.com"]),
            (.deepSeek, ["chat.deepseek.com", "deepseek.com", "accounts.google.com"]),
            (.mistral, ["chat.mistral.ai", "mistral.ai", "console.mistral.ai", "accounts.google.com"]),
            (.perplexity, ["www.perplexity.ai", "perplexity.ai", "accounts.google.com", "appleid.apple.com"]),
        ]
        for (provider, hosts) in chains {
            for host in hosts {
                T.expect(WebChatPolicy.shouldLoadInView(host: host, allowedHosts: provider.webAllowedHosts),
                         "\(provider.rawValue) login bounce \(host) must stay in-pane")
            }
        }
    }

    T.run("trace gate is debug-only (release hot path costs nothing)") {
        // WebLog.trace compiles away in release; in debug it follows the
        // env flag. The gate itself is what the policy path calls per
        // navigation, so pin its cheapness contract here.
#if DEBUG
        T.expect(ProcessInfo.processInfo.environment["UTILIX_WEBCHAT_TRACE"] == nil
                 || WebLog.isTracing == (ProcessInfo.processInfo.environment["UTILIX_WEBCHAT_TRACE"] == "1"))
#else
        T.expectFalse(WebLog.isTracing)
#endif
    }

    T.run("benign interruptions never paint the card (xAI regression)") {
        // The screenshot: "Couldn't load xAI Grok / Frame load interrupted"
        // over a RENDERED grok.com page (cookie banner + 'What should we
        // explore?' visible BEHIND the card). The subtitle was WebKit's raw
        // error-102 obituary for a cancelled provisional load — a dead
        // load that never started, not a page failure. Both benign shapes
        // must classify silent on BOTH failure callbacks (coordinator +
        // preload delegate route through this one classifier).
        T.expect(WebChatPolicy.isBenignInterruption(domain: NSURLErrorDomain as String,
                                                    code: NSURLErrorCancelled),
                 "-999 (superseded/external-routing cancel) is silent")
        T.expect(WebChatPolicy.isBenignInterruption(domain: "WebKitErrorDomain", code: 102),
                 "102 'Frame load interrupted' obituary is silent")
        T.expect(WebChatPolicy.isBenignInterruption(domain: "WebKitErrorDomain", code: 101),
                 "101 frame-interrupted sibling is silent")
        // Genuine failures must STILL surface (offline/DNS/TLS/timeout +
        // unknown engine errors are never benign).
        for code in [NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut,
                     NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
                     NSURLErrorServerCertificateUntrusted, NSURLErrorUnknown] {
            T.expectFalse(WebChatPolicy.isBenignInterruption(domain: NSURLErrorDomain as String, code: code),
                          "NSURLError \(code) must still surface")
        }
        T.expectFalse(WebChatPolicy.isBenignInterruption(domain: "WebKitErrorDomain", code: 999),
                      "unknown WebKit errors must still surface")
        // friendlyLoadError is the last line of defense: even if a 102
        // ever reaches it (new callback path forgetting the filter), it
        // must not ship the raw engine string as card copy.
        let obituary = NSError(domain: "WebKitErrorDomain", code: 102,
                               userInfo: [NSLocalizedDescriptionKey: "Frame load interrupted"])
        T.expectFalse(WebChatView.friendlyLoadError(obituary).contains("Frame load interrupted"),
                      "card copy must never be the raw 102 obituary")
    }

    T.run("fit zoom: sheet-fit table in band, grok native, customs conservative") {
        // Measured by the Phase-0 WKWebView probe at 656px pane width:
        // 788px 4-tile sheet denominator (synthetic 4x180px row),
        // Gemini's own breakpoints 600/768/960px (all above our width),
        // grok fits (no >660px elements). pageZoom scales the sheet too
        // (CSS zoom on all page content) — 788px at 0.85 renders ~670px.
        // Band keeps 13px site type >= the 10pt repo floor.
        let band = WebChatPolicy.zoomClampBand()
        T.expectEqual(band.min, 0.75)
        T.expectEqual(band.max, 1.0)
        let table: [(AIProvider, CGFloat)] = [
            (.openAI, 0.85), (.google, 0.85), (.anthropic, 0.9), (.xAI, 1.0),
            (.deepSeek, 0.9), (.mistral, 0.9), (.perplexity, 0.9),
        ]
        for (provider, expected) in table {
            let zoom = WebChatPolicy.fitZoomDefault(for: provider)
            T.expectEqual(zoom, expected, "\(provider.rawValue) zoom drift")
            T.expect(zoom >= band.min && zoom <= band.max,
                     "\(provider.rawValue) zoom \(zoom) outside band")
        }
        // xAI measured fitting: identity zoom, never shrunk.
        T.expectEqual(WebChatPolicy.fitZoomDefault(for: .xAI), 1.0)
        // Width-adaptive: 496px (540pt panel) hits the floor, 656
        // matches the table, 696+ relaxes, xAI stays native everywhere.
        T.expectEqual(WebChatPolicy.fitZoom(for: .google, contentWidth: 496), 0.75)
        T.expectEqual(WebChatPolicy.fitZoom(for: .google, contentWidth: 656), 0.85)
        T.expect(WebChatPolicy.fitZoom(for: .google, contentWidth: 696) >= 0.85,
                 "wide pane must not zoom harder than default")
        T.expectEqual(WebChatPolicy.fitZoom(for: .xAI, contentWidth: 496), 1.0)
        // Customs: unknown desktop-first layouts get the conservative 0.9.
        T.expectEqual(WebChatPolicy.fitZoomDefaultCustom(), 0.9)
        // Clamp pins strays: oversize snaps to 1.0, tiny to 0.75.
        T.expectEqual(WebChatPolicy.clampedZoom(1.5), 1.0)
        T.expectEqual(WebChatPolicy.clampedZoom(0.5), 0.75)
        T.expectEqual(WebChatPolicy.clampedZoom(0.85), 0.85)
        // API-only providers fall through to the conservative default.
        T.expectEqual(WebChatPolicy.fitZoomDefault(for: .groq), 0.9)
    }

    T.run("sheet containment CSS is tight (dialog roles only, additive)") {
        let css = WebChatSheetContainment.css()
        T.expect(css.contains("[role=\"dialog\"]"), "must scope to dialog roles")
        T.expect(css.contains("max-width"), "must cap width, never restyle layout")
        T.expect(css.contains("overflow-x"), "clipped sheet must scroll, not vanish")
        T.expectFalse(css.contains("body"), "must never touch page layout")
        T.expectFalse(css.contains("display"), "must never re-layout tiles")
    }

    T.run("session store id is stable (rotating it logs everyone out)") {
        // The named WKWebsiteDataStore partition (macOS 14+) is keyed by
        // this UUID: same id every launch or the partition — and every
        // login in it — orphans. Pin the literal.
        T.expectEqual(WebChatStore.webDataStoreIdentifier().uuidString,
                      "C7A2F1B4-9D3E-4A6F-8C1B-2E5D7A9F0B4C")
    }

    T.run("blob and data schemes route to the bridge, http(s) to policy") {
        // Provider downloads are blob: behind a download attribute — the
        // old scheme gate cancelled them silently ("nothing happens").
        T.expectEqual(WebChatDownloadPolicy.routeForActionScheme("blob"), .blobBridge)
        T.expectEqual(WebChatDownloadPolicy.routeForActionScheme("BLOB"), .blobBridge)
        T.expectEqual(WebChatDownloadPolicy.routeForActionScheme("data"), .blobBridge)
        T.expectEqual(WebChatDownloadPolicy.routeForActionScheme("http"), .navigationPolicy)
        T.expectEqual(WebChatDownloadPolicy.routeForActionScheme("https"), .navigationPolicy)
        T.expectEqual(WebChatDownloadPolicy.routeForActionScheme("mailto"), .external)
        T.expectEqual(WebChatDownloadPolicy.routeForActionScheme("file"), .external)
        T.expectEqual(WebChatDownloadPolicy.routeForActionScheme(nil), .external)
        T.expectEqual(WebChatDownloadPolicy.routeForActionScheme(""), .external)
    }

    T.run("dataURL decode round-trips mime + bytes, rejects junk") {
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01])
        let url = "data:image/png;base64," + bytes.base64EncodedString()
        guard let parsed = WebChatDownloadPolicy.parseDataURL(url) else {
            T.fail("valid dataURL must parse")
            return
        }
        T.expectEqual(parsed.mimeType, "image/png")
        T.expectEqual(parsed.data, bytes)
        T.expectNil(WebChatDownloadPolicy.parseDataURL("https://example.com/x.png"))
        T.expectNil(WebChatDownloadPolicy.parseDataURL("data:image/png,nobase64marker"))
        T.expectNil(WebChatDownloadPolicy.parseDataURL("data:image/png;base64,"))
        T.expectNil(WebChatDownloadPolicy.parseDataURL("data:image/png;base64,!!!not-base64!!!"))
        T.expectNil(WebChatDownloadPolicy.parseDataURL(""))
    }

    T.run("oversize blobs refuse before any write") {
        T.expectEqual(WebChatDownloadPolicy.maxBlobBytes(), 256 * 1024 * 1024)
        T.expect(WebChatDownloadPolicy.isOversize(WebChatDownloadPolicy.maxBlobBytes() + 1))
        T.expectFalse(WebChatDownloadPolicy.isOversize(WebChatDownloadPolicy.maxBlobBytes()))
        T.expectFalse(WebChatDownloadPolicy.isOversize(1024))
    }

    T.run("filenames sanitize + map common types, never empty") {
        T.expectEqual(WebChatDownloadPolicy.filenameExtension(forMimeType: "image/png"), "png")
        T.expectEqual(WebChatDownloadPolicy.filenameExtension(forMimeType: "application/pdf"), "pdf")
        T.expectEqual(WebChatDownloadPolicy.filenameExtension(forMimeType: "not/a-type"), "bin")
        T.expectEqual(WebChatDownloadPolicy.filenameExtension(forMimeType: ""), "bin")
        T.expectEqual(WebChatDownloadPolicy.sanitizedFilenameBase("ChatGPT"), "ChatGPT")
        T.expectEqual(WebChatDownloadPolicy.sanitizedFilenameBase("a/b:c"), "a-b-c")
        T.expectEqual(WebChatDownloadPolicy.sanitizedFilenameBase("   "), "download")
        T.expectEqual(WebChatDownloadPolicy.sanitizedFilenameBase(nil), "download")
        T.expectEqual(WebChatDownloadPolicy.sanitizedFilenameBase(String(repeating: "x", count: 100)).count, 60)
        T.expectEqual(WebChatDownloadPolicy.suggestedFilename(titleHint: "ChatGPT", mimeType: "image/png"), "ChatGPT.png")
    }

    T.run("bridge script posts fetch results to the handler") {
        let script = WebChatDownloadPolicy.blobFetchScript(urlString: "blob:https://chatgpt.com/uuid")
        T.expectEqual(WebChatDownloadPolicy.bridgeHandlerName, "utilixBlobDownload")
        T.expect(script.contains("utilixBlobDownload"))
        T.expect(script.contains("fetch("))
        T.expect(script.contains("FileReader"))
        T.expect(script.contains("readAsDataURL"))
        T.expect(script.contains("postMessage"))
        T.expect(script.contains("blob:https://chatgpt.com/uuid"))
        let evil = WebChatDownloadPolicy.blobFetchScript(urlString: "blob:x/\"quoted\"")
        T.expect(evil.contains("\\\"quoted\\\""), "quotes must escape, never break out")
    }

    T.run("pending blob claims expire (stale posts never write)") {
        let now = Date()
        T.expect(WebChatDownloadPolicy.pendingIsFresh(notedAt: now, now: now))
        T.expect(WebChatDownloadPolicy.pendingIsFresh(notedAt: now.addingTimeInterval(-59), now: now))
        T.expectFalse(WebChatDownloadPolicy.pendingIsFresh(notedAt: now.addingTimeInterval(-61), now: now))
    }

    T.run("posted bridge bodies decode or fail with the closed message set") {
        let bytes = Data([0x25, 0x50, 0x44, 0x46])
        func body(url: String = "blob:https://x/y", mime: String = "application/pdf",
                  dataURL: String? = nil, error: String? = nil) -> String {
            var obj: [String: Any] = ["url": url, "mimeType": mime]
            if let dataURL { obj["dataURL"] = dataURL }
            if let error { obj["error"] = error }
            return String(data: try! JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!
        }
        let good = body(dataURL: "data:application/pdf;base64," + bytes.base64EncodedString())
        let decoded = WebChatBlobBridge.decodePostedBody(good)
        T.expectNil(decoded.failure)
        T.expectEqual(decoded.value?.urlString, "blob:https://x/y")
        T.expectEqual(decoded.value?.mimeType, "application/pdf")
        T.expectEqual(decoded.value?.data, bytes)
        // Page-side error → site message, not engine text.
        T.expectEqual(WebChatBlobBridge.decodePostedBody(body(error: "NetworkError")).failure,
                      "The site couldn't prepare that file. Try again.")
        // Bad shapes → intact message.
        T.expectEqual(WebChatBlobBridge.decodePostedBody("not json").failure,
                      "The download didn't arrive intact. Try again.")
        T.expectEqual(WebChatBlobBridge.decodePostedBody(body(dataURL: "data:x,nocap")).failure,
                      "The download didn't arrive intact. Try again.")
        T.expectEqual(WebChatBlobBridge.decodePostedBody(body(url: "")).failure,
                      "The download didn't arrive intact. Try again.")
        // MIME fallback: empty mimeType field uses the dataURL's.
        let fallback = WebChatBlobBridge.decodePostedBody(body(mime: "", dataURL: "data:image/png;base64," + bytes.base64EncodedString()))
        T.expectEqual(fallback.value?.mimeType, "image/png")
        T.expectNil(fallback.failure)
    }

    T.run("pane pool size clamps to the supported range") {
        // Audit batch 7: the cap used to be an untouchable constant. A stored
        // or programmatically set value outside the range must never reach
        // the eviction rule, or the pool either never trims (too high) or
        // stops retaining anything (too low).
        T.expectEqual(WebChatStore.clampedPanePoolSize(0), WebChatStore.panePoolRange.lowerBound)
        T.expectEqual(WebChatStore.clampedPanePoolSize(1), WebChatStore.panePoolRange.lowerBound)
        T.expectEqual(WebChatStore.clampedPanePoolSize(3), 3)
        T.expectEqual(WebChatStore.clampedPanePoolSize(5), WebChatStore.panePoolRange.upperBound)
        T.expectEqual(WebChatStore.clampedPanePoolSize(99), WebChatStore.panePoolRange.upperBound)
        T.expectEqual(WebChatStore.clampedPanePoolSize(-4), WebChatStore.panePoolRange.lowerBound)
        // The default must itself be inside the range, or a fresh install
        // starts outside its own contract.
        T.expect(WebChatStore.panePoolRange.contains(WebChatStore.defaultPanePoolSize),
                 "the default pool size is in range")
    }

    T.run("memory readout never claims a number it did not measure") {
        // Nothing warm yet: say so, do not read as "0 panes, 0 bytes".
        T.expectEqual(WebChatFootprint.paneSummary(paneCount: 0, footprintBytes: nil),
                      "No web pane is warm right now")
        // Panes known, kernel read failed: state the count, drop the size.
        T.expectEqual(WebChatFootprint.paneSummary(paneCount: 3, footprintBytes: nil),
                      "3 panes retained in memory")
        // A measured zero is not a measurement worth printing either.
        T.expectEqual(WebChatFootprint.paneSummary(paneCount: 1, footprintBytes: 0),
                      "1 pane retained in memory")
        // Real read: singular/plural plus a formatted size.
        T.expectEqual(WebChatFootprint.paneSummary(paneCount: 1, footprintBytes: 512 * 1024),
                      "1 pane retained, using 512 KB")
        T.expectEqual(WebChatFootprint.paneSummary(paneCount: 4, footprintBytes: 480 * 1024 * 1024),
                      "4 panes retained, using 480 MB")
    }

    // The launch preload used to bring up one provider, the one the user would
    // land on, so every other switch was a cold navigation in front of them
    // (measured 1.9s, 4.0s, and >10s for chatgpt.com across three launches,
    // webchat-trace.log 2026-09-23). These pin the rules that decide which
    // panes get built ahead of time and in what order.

    T.run("launch preload warms the landing provider first, then recency") {
        T.expectEqual(WebChatStore.warmOrder(landing: "openai",
                                             recency: ["anthropic", "google"],
                                             limit: 3),
                      ["openai", "anthropic", "google"])
        // No landing provider (nothing stored yet): recency alone.
        T.expectEqual(WebChatStore.warmOrder(landing: nil, recency: ["anthropic"], limit: 3),
                      ["anthropic"])
        T.expectEqual(WebChatStore.warmOrder(landing: "", recency: ["anthropic"], limit: 3),
                      ["anthropic"])
        // A landing provider already in recency must not be warmed twice.
        T.expectEqual(WebChatStore.warmOrder(landing: "openai",
                                             recency: ["openai", "google"],
                                             limit: 3),
                      ["openai", "google"])
        // Duplicates in the stored list collapse rather than building two panes.
        T.expectEqual(WebChatStore.warmOrder(landing: nil,
                                             recency: ["a", "a", "b"], limit: 4),
                      ["a", "b"])
        // Empty keys are skipped, never turned into a pane lookup.
        T.expectEqual(WebChatStore.warmOrder(landing: nil, recency: ["", "a"], limit: 3), ["a"])
        // The cap is the cap: the landing provider does not escape it.
        T.expectEqual(WebChatStore.warmOrder(landing: "openai",
                                             recency: ["a", "b", "c"], limit: 2),
                      ["openai", "a"])
        T.expect(WebChatStore.warmOrder(landing: nil, recency: [], limit: 3).isEmpty)
    }

    T.run("preload never builds a pane the pool would immediately evict") {
        // Warming past the pool is a wasted navigation plus a memory spike: the
        // pane is dropped as soon as the next one appears.
        T.expectEqual(WebChatStore.preloadLimit(panePoolSize: 3), 3)
        T.expectEqual(WebChatStore.preloadLimit(panePoolSize: 5), WebChatStore.maxPreloadedPanes)
        T.expectEqual(WebChatStore.preloadLimit(panePoolSize: 2), 2)
        T.expectEqual(WebChatStore.preloadLimit(panePoolSize: 1), 1)
        T.expectEqual(WebChatStore.preloadLimit(panePoolSize: 0), 0)
        T.expectEqual(WebChatStore.preloadLimit(panePoolSize: -3), 0)
        // The cap must stay a cap: this is a menu-bar app, and each warm pane is
        // a full chat single-page app with its own websocket and timers.
        T.expect(WebChatStore.maxPreloadedPanes <= WebChatStore.panePoolRange.upperBound,
                 "preloading more panes than the pool can retain would thrash")
        T.expect(WebChatStore.maxPreloadedPanes >= 2,
                 "warming only the landing pane is the behaviour this replaced")
    }

    T.run("a warm pane is born at the size it will be shown at, never zero") {
        // The shipped bug: panes were created at .zero, so the warm load
        // rendered at a 0px viewport and the first visible frame was the
        // reflow on attach (trace: frame=0x0 layout=0x0 while warm).
        let size = WebChatPolicy.warmPaneSize()
        T.expect(size.width > 0 && size.height > 0, "a warm pane needs a real viewport")
        T.expectEqual(size.width, WebChatPolicy.paneContentWidth(),
                      "the warm width must be the pane's content width")
        // The palette constant and the rail walk: 700 − 44 = 656.
        T.expectEqual(WebChatPolicy.paneContentWidth(panelWidth: 700), 656)
        T.expectEqual(WebChatPolicy.paneContentWidth(panelWidth: 700, railCollapsed: true), 700)
        T.expectEqual(WebChatPolicy.warmPaneSize(panelHeight: 520).height, 520)
        // The fit zoom is computed for exactly the width the pane is born
        // at, so warm and attached agree (no re-zoom on attach, no second
        // reflow). Any drift here means one of the two constants moved.
        for provider in AIProvider.webChatProviders {
            T.expectEqual(WebChatPolicy.fitZoomDefault(for: provider),
                          WebChatPolicy.fitZoom(for: provider, contentWidth: size.width),
                          "\(provider.rawValue) fit zoom drifted from the warm width")
        }
        // Pathological panel widths can never produce a degenerate viewport.
        T.expect(WebChatPolicy.paneContentWidth(panelWidth: 0) >= 1)
        T.expect(WebChatPolicy.paneContentWidth(panelWidth: 44) >= 1)
    }

    T.run("recency moves the picked provider to the front and stays capped") {
        T.expectEqual(WebChatStore.recency(afterSelecting: "b", previous: ["a"]), ["b", "a"])
        // Picking an existing entry reorders rather than duplicating it.
        T.expectEqual(WebChatStore.recency(afterSelecting: "a", previous: ["b", "a", "c"]),
                      ["a", "b", "c"])
        // An empty key or a zero cap leaves the list alone; neither may wipe it,
        // because an empty list means the next launch preloads nothing.
        T.expectEqual(WebChatStore.recency(afterSelecting: "", previous: ["a"]), ["a"])
        T.expectEqual(WebChatStore.recency(afterSelecting: "b", previous: ["a"], cap: 0), ["a"])
        // Capped from the front: the newest survive, the stalest fall off.
        let capped = WebChatStore.recency(afterSelecting: "d", previous: ["a", "b", "c"], cap: 3)
        T.expectEqual(capped, ["d", "a", "b"])
        T.expect(capped.count <= WebChatStore.recencyCap, "the stored list stays bounded")
        // A list longer than the cap (from an older build) is trimmed on use.
        T.expectEqual(WebChatStore.recency(afterSelecting: "z",
                                           previous: ["a", "b", "c", "d", "e", "f", "g"],
                                           cap: 3),
                      ["z", "a", "b"])
    }

    T.run("context-menu download items are identified by WebKit's own ids") {
        // The reported bug: right-clicking an image offers "Download Image"
        // and clicking it does nothing. WebKit builds that item with a private
        // target and selector, carries no URL in it, and never calls the app
        // back — its IDENTIFIER is the only stable, unlocalized handle on it
        // (WebContextMenuProxyMac.mm menuItemIdentifier + WKMenuItemIdentifiers.mm).
        T.expectEqual(WebChatContextMenuPolicy.Target.from(identifier: "WKMenuItemIdentifierDownloadImage"), .image)
        T.expectEqual(WebChatContextMenuPolicy.Target.from(identifier: "WKMenuItemIdentifierDownloadLinkedFile"), .link)
        T.expectEqual(WebChatContextMenuPolicy.Target.from(identifier: "WKMenuItemIdentifierDownloadMedia"), .media)
        T.expectNil(WebChatContextMenuPolicy.Target.from(identifier: "WKMenuItemIdentifierCopyImage"))
        T.expectNil(WebChatContextMenuPolicy.Target.from(identifier: "WKMenuItemIdentifierOpenImageInNewWindow"))
        T.expectNil(WebChatContextMenuPolicy.Target.from(identifier: "openInNewTab"))
        T.expectNil(WebChatContextMenuPolicy.Target.from(identifier: nil))
        // Our stamp must never read as one of WebKit's (a second repair pass
        // on the same menu would otherwise wrap the item's context again).
        for target in WebChatContextMenuPolicy.Target.allCases {
            T.expectNil(WebChatContextMenuPolicy.Target.from(identifier: target.repairedIdentifier),
                        "\(target.rawValue) stamp collides with a WebKit id")
        }
    }

    T.run("a right-click hit decodes, and an empty one clears the kept hit") {
        let body = #"{"kind":"menuHit","image":"https://x/a.png","link":"https://x/page","alt":"A cat"}"#
        guard let hit = WebChatContextMenuPolicy.decodeHit(body) else {
            T.fail("a marker body with an image must decode")
            return
        }
        T.expectEqual(hit.urlString(for: .image), "https://x/a.png")
        T.expectEqual(hit.urlString(for: .link), "https://x/page")
        T.expectNil(hit.urlString(for: .media))
        T.expectEqual(hit.alt, "A cat")
        // The marker is the router for the pane's single script channel.
        T.expect(WebChatContextMenuPolicy.isContextMenuHitBody(body))
        T.expectFalse(WebChatContextMenuPolicy.isContextMenuHitBody(#"{"url":"blob:x","dataURL":"data:x;base64,AA=="}"#))
        T.expectFalse(WebChatContextMenuPolicy.isContextMenuHitBody("not json"))
        T.expectNil(WebChatContextMenuPolicy.decodeHit(#"{"image":"https://x/a.png"}"#),
                    "a body without the marker is not a hit")
        // A right-click that touched nothing downloadable decodes to nil, so
        // the kept hit is cleared instead of the previous object being saved.
        T.expectNil(WebChatContextMenuPolicy.decodeHit(#"{"kind":"menuHit","at":1}"#))
        // Schemes that must never reach the download path.
        T.expectNil(WebChatContextMenuPolicy.decodeHit(#"{"kind":"menuHit","image":"javascript:alert(1)"}"#))
        T.expectNil(WebChatContextMenuPolicy.decodeHit(#"{"kind":"menuHit","link":"file:///etc/passwd"}"#))
        T.expect(WebChatContextMenuPolicy.isDownloadableScheme("blob"))
        T.expect(WebChatContextMenuPolicy.isDownloadableScheme("data"))
        T.expect(WebChatContextMenuPolicy.isDownloadableScheme("HTTPS"))
        T.expectFalse(WebChatContextMenuPolicy.isDownloadableScheme("javascript"))
        T.expectFalse(WebChatContextMenuPolicy.isDownloadableScheme(nil))
    }

    T.run("a pulled hit is only trusted while it is recent") {
        // The click-time read-back reads the MAIN frame, so an old value means
        // the right-click happened in another frame and must be refused rather
        // than downloaded by guesswork.
        let now = Date()
        let fresh = WebChatContextMenuPolicy.Hit(image: "https://x/a.png", link: nil,
                                                 media: nil, alt: nil, at: now)
        T.expect(fresh.isFresh(now: now))
        T.expect(fresh.isFresh(now: now.addingTimeInterval(9)))
        T.expectFalse(fresh.isFresh(now: now.addingTimeInterval(11)))
        T.expectEqual(WebChatContextMenuPolicy.pullFreshnessSeconds(), 10)
        T.expect(WebChatContextMenuPolicy.startWatchdogSeconds() > 0,
                 "a start the engine never acknowledges must not spin forever")
    }

    T.run("the right-click listener reports on the existing bridge channel") {
        let script = WebChatContextMenuPolicy.listenerScript()
        T.expect(script.contains("contextmenu"))
        T.expect(script.contains("addEventListener"))
        T.expect(script.contains("composedPath"), "shadow-rooted images must still be found")
        T.expect(script.contains(WebChatContextMenuPolicy.hitGlobal))
        T.expect(script.contains(WebChatDownloadPolicy.bridgeHandlerName))
        T.expect(script.contains("\"menuHit\""))
        T.expect(script.contains("postMessage"))
        // Reads only: the page's own menu and its handlers stay in charge.
        T.expectFalse(script.contains("preventDefault"))
        // The fallback reads the same state the push carries.
        T.expect(WebChatContextMenuPolicy.readLastHitScript().contains(WebChatContextMenuPolicy.hitGlobal))
    }

    T.run("downloads-folder names never overwrite and keep their extension") {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("utilix-webchat-dl-\(UUID().uuidString)")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let first = WebChatContextMenuPolicy.uniqueURL(in: dir, filename: "photo.png", fileManager: fm)
        T.expectEqual(first.lastPathComponent, "photo.png")
        try? Data([0x01]).write(to: first)
        let second = WebChatContextMenuPolicy.uniqueURL(in: dir, filename: "photo.png", fileManager: fm)
        T.expectEqual(second.lastPathComponent, "photo 2.png")
        try? Data([0x02]).write(to: second)
        T.expectEqual(WebChatContextMenuPolicy.uniqueURL(in: dir, filename: "photo.png", fileManager: fm)
                        .lastPathComponent, "photo 3.png")
        // An extension-less name stays that way here; the MIME supplies one in
        // filename(base:suggested:mimeType:) below.
        T.expectEqual(WebChatContextMenuPolicy.uniqueURL(in: dir, filename: "notes", fileManager: fm)
                        .lastPathComponent, "notes")
        // The clicked object's own name wins, the engine's suggestion is the
        // fallback, and a nameless URL gets the response's extension.
        T.expectEqual(WebChatContextMenuPolicy.filename(base: "A cat", suggested: "content", mimeType: "image/png"),
                      "A cat.png")
        T.expectEqual(WebChatContextMenuPolicy.filename(base: "photo.jpg", suggested: "x", mimeType: "image/png"),
                      "photo.jpg")
        T.expectEqual(WebChatContextMenuPolicy.filename(base: nil, suggested: "report.pdf", mimeType: "application/pdf"),
                      "report.pdf")
        T.expectEqual(WebChatContextMenuPolicy.filename(base: nil, suggested: "content", mimeType: "image/png"),
                      "content.png")
        T.expect(WebChatContextMenuPolicy.downloadsDirectory() != nil, "a Mac always has a Downloads folder")
    }

    T.run("the clicked object's own name seeds the download filename") {
        // An image or video is named after the site's own label for it; a link
        // is named after its URL (link text is not a filename).
        T.expectEqual(WebChatContextMenuPolicy.baseName(for: .image,
                                                        urlString: "https://chatgpt.com/backend-api/estuary/content",
                                                        alt: "A brown dog"),
                      "A brown dog")
        T.expectEqual(WebChatContextMenuPolicy.baseName(for: .image,
                                                        urlString: "https://x/photo.jpg",
                                                        alt: nil),
                      "photo.jpg")
        T.expectEqual(WebChatContextMenuPolicy.baseName(for: .media,
                                                        urlString: "https://x/clip.mp4",
                                                        alt: "  "),
                      "clip.mp4")
        T.expectEqual(WebChatContextMenuPolicy.baseName(for: .link,
                                                        urlString: "https://x/guide.pdf",
                                                        alt: "Download the guide"),
                      "guide.pdf")
        // Query strings drop, hostile characters are sanitized, a data: URL has
        // no filename, and a directory path has none either.
        T.expectEqual(WebChatContextMenuPolicy.lastPathComponent("https://x/photo.jpg?w=1200&h=800"), "photo.jpg")
        T.expectEqual(WebChatContextMenuPolicy.lastPathComponent("https://x/a/b:c.png"), "b-c.png")
        T.expectNil(WebChatContextMenuPolicy.lastPathComponent("data:image/png;base64,AAAA"))
        T.expectNil(WebChatContextMenuPolicy.lastPathComponent("https://x/"))
    }
}
#endif
