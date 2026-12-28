import Foundation
import WebKit

// MARK: - WebChatStore (Web Mode lifecycle: ONE pool, LRU panes, no reloads)
//
// Owns everything Web Mode needs and nothing else:
//
//   - ONE shared WKProcessPool + WKWebsiteDataStore.default() (persistent
//     jar, Safari-isolated), created lazily on the FIRST Web open — never
//     at launch, never when Web is disabled. The pool is never recreated
//     while enabled (recreating it orphans session-only cookies, the cmux
//     #994 lesson), so panes detach/attach instead of rebuilding.
//   - provider -> PaneState (webView, hasLoaded, lastTerminalState) with an
//     LRU cap of 3: only the selected provider's view is ATTACHED to the
//     container; the rest are detached-but-retained. Detach does not
//     reload, so switching back is instant (scroll + conversation intact).
//     The 4th provider evicts the oldest view (its cookies/storage survive
//     in the shared store; revisiting loads exactly once).
//   - @AppStorage mirrors of the 4 Tier-3 keys (Phase 1): isEnabled,
//     visibility overrides, mode, last provider. THE single writer for
//     all four (Settings chips + header Menu both bind here): separate
//     @AppStorage copies in other views are banned (dual writers drift,
//     see PreferencesWindow.webChatSection which binds this store).
//
// Memory discipline: 1 pool, <=3 retained WKWebViews, 1 attached renderer.
// No JS bridge, no title/URL polling timers, no hidden duplicates, no
// per-frame work. Teardown on disable (views + pool nil; the persistent
// jar keeps logins, so re-enable restores without re-login).
//
// Threading: @MainActor (all WKWebView work is main-thread by contract).
// API Chat never touches this type (no import in AIService/AgentTools).

@MainActor
final class WebChatStore: ObservableObject {
    static let shared = WebChatStore()

    /// Default retained pane count: 3 = current + 2 recent, so the common
    /// switch-back is instant with bounded WebContent cost.
    /// `nonisolated` so the pure clamp rule and the Settings picker can read
    /// them without an actor hop (they are immutable configuration).
    nonisolated static let defaultPanePoolSize = 3

    /// Allowed range for the retained-pane count. Below 2 there is no
    /// switch-back at all (the previous pane is gone by the time you return);
    /// above 5 every extra pane is another live browser context.
    nonisolated static let panePoolRange = 2...5

    /// Clamp for stored or programmatically set values (pure, unit-tested).
    nonisolated static func clampedPanePoolSize(_ value: Int) -> Int {
        min(max(value, panePoolRange.lowerBound), panePoolRange.upperBound)
    }

    /// Tier-3 mirrors (registered in PersistenceService, Phase 1).
    /// isEnabled=false tears everything down (see setEnabled).
    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled { teardownAll() }
        }
    }
    /// Raw visibility overrides (provider raw -> shown). Absent = visible
    /// (new v1 providers appear without a migration). Written by the
    /// Settings chips; read here + by the header Menu.
    @Published var visibilityOverrides: [String: Bool] {
        didSet {
            if let data = try? JSONEncoder().encode(visibilityOverrides) {
                UserDefaults.standard.set(data, forKey: Self.providersKey)
            }
            // The active web provider got hidden: fall forward, never dangle.
            if mode == .web,
               let raw = lastProviderRaw,
               let current = AIProvider(rawValue: raw),
               !isProviderVisible(current) {
                fallForward(from: current)
            }
        }
    }
    /// Persisted mode (api/web). Web with nothing visible reads back .api
    /// (dangling selections are unrepresentable at read sites).
    @Published var mode: WebChatMode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) }
    }
    /// Last web provider (raw). Nil/unsupported/hidden reads back nil.
    @Published var lastProviderRaw: String? {
        didSet {
            if let lastProviderRaw {
                UserDefaults.standard.set(lastProviderRaw, forKey: Self.lastProviderKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.lastProviderKey)
            }
        }
    }
    /// Providers used recently, newest first (raw keys, built-in or custom).
    ///
    /// The launch preload used to bring up exactly one provider, the one the
    /// user would land on, so every OTHER provider paid a cold navigation in
    /// front of them. Measured on this Mac, chatgpt.com took 1.88s and 4.02s
    /// across two launches, with a third run past 10s (webchat-trace.log,
    /// 2026-09-23): that spread is the "web chat is not smooth" report. A short
    /// recency list lets the launch preload bring up the providers the user
    /// actually rotates between, turning the next switch into a view swap.
    @Published var providerRecency: [String] {
        didSet {
            if let data = try? JSONEncoder().encode(providerRecency) {
                UserDefaults.standard.set(data, forKey: Self.recencyKey)
            }
        }
    }
    /// Provider rail collapsed (Web pane left rail). Default expanded.
    /// Persisted so the layout survives relaunch; registered Tier-3.
    @Published var sidebarCollapsed: Bool {
        didSet { UserDefaults.standard.set(sidebarCollapsed, forKey: Self.sidebarCollapsedKey) }
    }
    /// Overlay epoch: bumped on every setOverlay/reload/pane-create so
    /// SwiftUI re-renders overlayView. (The panes dict itself is NOT
    /// @Published — without this, crash/failed/loading overlays would
    /// never appear. Views read this token alongside overlay(for:).)
    /// Download state rides the same epoch (see downloadCard below).
    @Published private(set) var overlayEpoch = 0

    /// Load the web pane at launch, behind the palette, so the first open is
    /// never a cold load (see warmAtLaunch). Default ON: the reported failure
    /// was a cold entry load timing out in front of the user, and the cost of
    /// avoiding it is one WebKit pane, which the LRU cap already allows.
    @Published var preloadAtLaunch: Bool {
        didSet { UserDefaults.standard.set(preloadAtLaunch, forKey: Self.preloadKey) }
    }

    /// How many provider panes stay warm. Audit batch 7: the old constant was
    /// a reasonable default but invisible, so a user rotating through five
    /// providers had the coldest pane evicted and rebuilt — the exact reload
    /// the pool exists to avoid — with nothing in the UI explaining it. The
    /// pool now follows this value, and lowering it trims immediately instead
    /// of waiting for the next switch.
    @Published var panePoolSize: Int {
        didSet {
            guard panePoolSize != oldValue else { return }
            let clamped = Self.clampedPanePoolSize(panePoolSize)
            if clamped != panePoolSize {
                // Re-enters once with the clamped value, which then no-ops.
                panePoolSize = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Self.panePoolKey)
            evictIfNeeded()
        }
    }

    static let enabledKey = "aiWebChatEnabled"
    static let providersKey = "aiWebChatProviders"
    static let modeKey = "aiChatMode"
    static let lastProviderKey = "aiWebChatLastProvider"
    static let sidebarCollapsedKey = "aiWebChatSidebarCollapsed"
    static let preloadKey = "aiWebChatPreload"
    static let panePoolKey = "aiWebChatPanePool"
    static let recencyKey = "aiWebChatRecency"

    init(defaults: UserDefaults = .standard) {
        // Web chat is ON for fresh installs (missing key defaults true);
        // stored choices always win, explicit OFF stays OFF.
        self.isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        self.visibilityOverrides = (defaults.data(forKey: Self.providersKey))
            .flatMap { try? JSONDecoder().decode([String: Bool].self, from: $0) } ?? [:]
        self.mode = WebChatMode.decode(defaults.string(forKey: Self.modeKey))
        self.lastProviderRaw = defaults.string(forKey: Self.lastProviderKey)
        self.sidebarCollapsed = defaults.object(forKey: Self.sidebarCollapsedKey) as? Bool ?? false
        self.preloadAtLaunch = defaults.object(forKey: Self.preloadKey) as? Bool ?? true
        self.panePoolSize = Self.clampedPanePoolSize(
            defaults.object(forKey: Self.panePoolKey) as? Int ?? Self.defaultPanePoolSize)
        self.providerRecency = (defaults.data(forKey: Self.recencyKey))
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }

    // MARK: - Derived state (pure over stored keys, unit-tested)
    //
    // Nonisolated static mirrors of the derivation rules: the store's
    // computed properties are @MainActor (WKWebView contract), but the
    // RULES are pure and pinned here without an actor hop.

    /// Stored override check (no side effects): absent = visible.
    nonisolated static func isProviderVisible(raw: String, overrides: [String: Bool]) -> Bool {
        overrides[raw] ?? true
    }

    /// Visible providers: capability first, then the Settings filter.
    /// Order = webChatProviders (most-used).
    nonisolated static func visibleProviders(overrides: [String: Bool]) -> [AIProvider] {
        AIProvider.webChatProviders.filter { $0.supportsWebChat && isProviderVisible(raw: $0.rawValue, overrides: overrides) }
    }

    /// Effective mode: .web only when enabled AND mode == .web AND at
    /// least one selectable target is visible; otherwise .api (Web OFF
    /// stays pixel-identical to today). `visible` is built-ins;
    /// `hasCustomVisible` unions custom sites (custom-only Web Mode must
    /// still mount — the view resolves the custom id separately).
    nonisolated static func effectiveMode(isEnabled: Bool, mode: WebChatMode,
                                          visible: [AIProvider],
                                          hasCustomVisible: Bool = false) -> WebChatMode {
        guard isEnabled, mode == .web, (!visible.isEmpty || hasCustomVisible) else { return .api }
        return .web
    }

    /// Effective provider: last-selected when still visible, else first
    /// visible, else nil (caller falls back to API, never dangles).
    nonisolated static func effectiveProvider(effectiveMode: WebChatMode,
                                              lastRaw: String?, visible: [AIProvider]) -> AIProvider? {
        guard effectiveMode == .web else { return nil }
        if let raw = lastRaw,
           let provider = AIProvider(rawValue: raw),
           visible.contains(provider) { return provider }
        return visible.first
    }

    /// Stored override check (no side effects): absent = visible.
    func isProviderVisible(_ provider: AIProvider) -> Bool {
        Self.isProviderVisible(raw: provider.rawValue, overrides: visibilityOverrides)
    }

    /// Providers shown in the header Menu: capability first, then the
    /// Settings visibility filter. Order = webChatProviders (most-used).
    var visibleProviders: [AIProvider] {
        Self.visibleProviders(overrides: visibilityOverrides)
    }

    /// Effective mode: .web only when enabled AND at least one target
    /// (built-in provider OR custom site) is visible; otherwise .api
    /// (Web OFF stays pixel-identical to today). Customs ride the
    /// visible-builtins list by union (see hasAnyVisibleTarget).
    var effectiveMode: WebChatMode {
        Self.effectiveMode(isEnabled: isEnabled, mode: mode,
                           visible: visibleProviders, hasCustomVisible: !visibleCustomSites().isEmpty)
    }

    /// Effective web provider: last-selected when still visible, else the
    /// first visible provider, else nil (caller falls back to API).
    /// Custom selections resolve separately (AIChatView maps lastRaw via
    /// WebChatSelection.customID); a custom-only state still needs a
    /// non-nil built-in fallback here so the pane mounts — the view then
    /// overrides with the custom id.
    var effectiveProvider: AIProvider? {
        Self.effectiveProvider(effectiveMode: effectiveMode,
                               lastRaw: lastProviderRaw, visible: visibleProviders)
            ?? (hasAnyCustomVisible ? AIProvider.webChatProviders.first : nil)
    }

    /// True when at least one custom site is visible (custom-only Web
    /// Mode must still mount the pane — see effectiveProvider above).
    private var hasAnyCustomVisible: Bool { !visibleCustomSites().isEmpty }

    // MARK: - Selection writes (header slider + rail + Settings call these)
    //
    // THE single writer for all Tier-3 web keys. Views bind this store
    // (@StateObject), never their own @AppStorage copies: two writers to
    // the same key mean the last UserDefaults write wins and the other
    // view's in-memory state goes stale with no notification.

    /// User picked API in the header slider: persist (panes stay retained
    /// for instant switch-back — detach, never destroy, on mode flip).
    func selectAPI() {
        mode = .api
    }

    /// Master toggle writer (Settings switch). OFF tears everything down
    /// via the isEnabled didSet; ON creates nothing (lazy first Web open).
    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
    }

    /// Rail collapse writer (rail chevron + floating expand button).
    func setSidebarCollapsed(_ collapsed: Bool) {
        sidebarCollapsed = collapsed
    }

    /// Visibility writer (Settings chips). The didSet persists + falls
    /// forward when the active web provider gets hidden (never dangles).
    func setProviderVisible(_ provider: AIProvider, visible: Bool) {
        var dict = visibilityOverrides
        dict[provider.rawValue] = visible
        visibilityOverrides = dict
    }

    /// Visibility writer for custom sites (Settings × / rail). Same
    /// fall-forward rule via the didSet (lastRaw may name a custom id —
    /// see fallForwardCustom below).
    func setCustomVisible(id: String, visible: Bool) {
        var dict = visibilityOverrides
        dict[WebCustomSite.visibilityKey(for: id)] = visible
        visibilityOverrides = dict
        if mode == .web, lastProviderRaw == WebChatSelection.customRaw(id: id), !visible {
            fallForwardCustom(excluding: id)
        }
    }

    /// True when a custom site id is visible (absent = visible).
    func isCustomVisible(id: String) -> Bool {
        Self.isProviderVisible(raw: WebCustomSite.visibilityKey(for: id),
                               overrides: visibilityOverrides)
    }

    /// User picked a web provider: persist mode + provider. No-op for
    /// hidden/unsupported providers (rail never offers them; belt).
    func selectWeb(_ provider: AIProvider) {
        guard provider.supportsWebChat, isProviderVisible(provider) else { return }
        mode = .web
        lastProviderRaw = provider.rawValue
        providerRecency = Self.recency(afterSelecting: provider.rawValue, previous: providerRecency)
        touch(provider)
    }

    /// User picked a custom site (rail tile): persist mode + custom id.
    /// No-op for hidden/unknown ids (belt).
    func selectCustom(id: String) {
        guard customSites.contains(where: { $0.id == id }), isCustomVisible(id: id) else { return }
        mode = .web
        lastProviderRaw = WebChatSelection.customRaw(id: id)
        providerRecency = Self.recency(afterSelecting: WebChatSelection.customRaw(id: id),
                                       previous: providerRecency)
        touchCustom(id: id)
    }

    // MARK: - Pane lifecycle (LRU, load-once, detach-not-destroy)

    /// Retained pane per provider raw. Only the selected provider's view
    /// is attached to the SwiftUI container at any moment.
    struct PaneState {
        var webView: WKWebView
        /// True once the entry URL has been loaded (load fires exactly
        /// once per provider per process lifetime, or after eviction).
        var hasLoaded: Bool
        /// Last terminal overlay state. Written by the store-owned
        /// preload delegate AND the coordinator (both funnel here so the
        /// warm window and the attached window report identically).
        var overlay: WebChatOverlay
        /// Loading watchdog generation: each load bumps it; a stale
        /// timeout (older generation) is ignored, never a false failure.
        var loadGeneration: Int
        /// LRU clock: bumped on every select/attach.
        var lastUsed: Int
    }

    /// Terminal overlay states for one pane. None = live web content.
    /// loading = entry load in flight (native skeleton, no white box).
    /// retrying = the same skeleton, saying that a previous attempt failed and
    /// this one is automatic (see reportLoadFailure).
    enum WebChatOverlay: Equatable {
        case none
        case loading
        case retrying(attempt: Int)
        case crashed(crashes: Int)
        case failed(message: String)
    }

    private var panes: [String: PaneState] = [:]
    private var clock = 0
    /// Loading watchdog budget: a load with no delegate callback in this
    /// window flips to .failed + Retry (never an infinite skeleton).
    /// Pure constant (unit-tested band).
    nonisolated static func loadingTimeoutSeconds() -> Double { 30 }
    /// Raw keys whose pane has finished a load at least once. Retries are for
    /// first loads only: once the page has painted, a later failure is
    /// something the user can see behind the card, so the card is honest.
    private var paintedRaws: Set<String> = []
    /// Unsolicited retries spent per pane, reset on a successful load and on
    /// any manual reload.
    private var autoRetryCounts: [String: Int] = [:]
    /// Pending retry work per pane, cancelled on manual reload, eviction and
    /// teardown (no timer may outlive the pane it belongs to).
    private var pendingAutoRetries: [String: DispatchWorkItem] = [:]
    /// Last URL issued per pane, so a retry re-issues the same entry point
    /// rather than whatever the view happens to be showing.
    private var lastLoadURLs: [String: URL] = [:]

    /// Retained process pool (single instance for the store's lifetime).
    /// NOTE: Apple deprecated multi-pool creation in macOS 12 (pools are
    /// effectively process-shared now); we keep ONE pool object for its
    /// documented session-affinity semantics, never for isolation. The
    /// load-bearing persistence is WKWebsiteDataStore.default() below.
    /// The two deprecation warnings on this declaration + the factory are
    /// known-accepted (no replacement API exists on the macOS 13 floor).
    private var pool: WKProcessPool?
    private var dataStore: WKWebsiteDataStore?

    /// Shared pool + store, created ONCE on first Web open (lazy: never at
    /// launch, never when disabled). Nil while disabled.
    /// The pool assignment is belt (single pool on modern WebKit); the
    /// load-bearing persistence is the data store below: on macOS 14+ a
    /// NAMED store (WebKit profiles API — Apple's blessed durable-session
    /// partition, independent of the process-pool lifecycle); on macOS 13
    /// WKWebsiteDataStore.default() (floor has no named-store API).
    /// Stable identifier (never random): the same UUID every launch, or
    /// the partition — and every login in it — orphans.
    nonisolated static func webDataStoreIdentifier() -> UUID {
        // Fixed UUID, documented here (rotating it logs every user out).
        UUID(uuidString: "C7A2F1B4-9D3E-4A6F-8C1B-2E5D7A9F0B4C")!
    }

    private func ensureEnvironment() {
        guard isEnabled else { return }
        if pool == nil { pool = makeProcessPool() }
        if dataStore == nil { dataStore = Self.makeDataStore() }
    }

    /// Named store on macOS 14+, default() on the macOS 13 floor.
    /// Sources (named per repo rules): WebKit blog "Building Profiles
    /// with new WebKit API" (webkit.org/blog/14423); WKWebsiteDataStore.h
    /// (dataStoreForIdentifier:, macOS 14+); cmux#994 (session-only
    /// cookies die with the pool under .default() — the named partition
    /// survives independently).
    private static func makeDataStore() -> WKWebsiteDataStore {
        if #available(macOS 14, *) {
            return WKWebsiteDataStore(forIdentifier: Self.webDataStoreIdentifier())
        }
        return WKWebsiteDataStore.default()
    }

    /// Returns the pane for `provider`, creating + loading it on first use
    /// (load-once rule). Evicts the LRU pane past the cap. The caller
    /// attaches the returned view; previously attached views are detached
    /// by the container (detach != reload, state intact).
    /// Identity seam for the coordinator's already-attached check.
    func paneView(for provider: AIProvider) -> WKWebView? {
        panes[provider.rawValue]?.webView
    }

    func pane(for provider: AIProvider) -> PaneState? {
        guard provider.supportsWebChat, let url = provider.webChatURL else { return nil }
        ensureEnvironment()
        guard let pool, let dataStore else { return nil }
        touch(provider)
        if panes[provider.rawValue] == nil {
            evictIfNeeded()
            let config = WKWebViewConfiguration()
            config.processPool = pool
            config.websiteDataStore = dataStore
            // Blob-download bridge (WebChatDownloadPolicy): provider
            // downloads are blob: URLs WebKit cannot fetch natively, so an
            // in-page fetch posts the bytes to this handler. Registered at
            // CONFIG time (before any view exists) so every pane — warm,
            // attached, popup — carries it; the attached coordinator sets
            // itself as the handler target on attach (the store can't — it
            // isn't a WKScriptMessageHandler and must not become one;
            // message routing needs the live coordinator for claims).
            // NOTE: userContentController is per-config (per pane): each
            // pane gets its own controller, no cross-pane handler leak.
            WebChatBlobBridge.install(on: config.userContentController)
            // Context-menu capture (WebChatContextMenuPolicy): WebKit's own
            // Download items are dead ends (see the policy header) and the
            // item carries no URL, so a document-start listener records the
            // right-clicked object and posts it on the SAME bridge channel.
            // Every frame (forMainFrameOnly: false): an image inside a
            // marketing/OAuth iframe still reports itself.
            config.userContentController.addUserScript(
                WKUserScript(source: WebChatContextMenuPolicy.listenerScript(),
                             injectionTime: .atDocumentStart,
                             forMainFrameOnly: false))
            // Sheet containment (Gemini add-files sheet): fixed-width tile
            // rows overflow narrow panes even at the zoom floor, so cap
            // overflow WITHOUT restyling the site — a scrollable sheet
            // beats a clipped one. Scoped to dialog roles only (never
            // body/page layout): userContentController CSS injection at
            // document start, no JS behavior change. Per the approved
            // plan: hold the 0.75 zoom floor, contain the sheet, never
            // shrink text under the 10pt floor to chase a fixed tile row.
            // Script source lives in WebChatProviders (test-pinned CSS);
            // built here where WebKit is imported.
            if provider == .google {
                let source = "var s=document.createElement('style');s.textContent='\(WebChatSheetContainment.css())';document.documentElement.appendChild(s);"
                config.userContentController.addUserScript(
                    WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            }
            // Born at the real pane size, not .zero: a zero-size view has
            // no layout pass, so the warm load would render at a 0px
            // viewport and reflow on attach (see warmPaneSize). The mask
            // keeps that size fluid for the attach constraints.
            let view = WebChatWebView(frame: CGRect(origin: .zero, size: WebChatPolicy.warmPaneSize()),
                                      configuration: config)
            view.autoresizingMask = [.width, .height]
            view.allowsBackForwardNavigationGestures = false
            // Fit-to-palette zoom (WebChatPolicy.fitZoomDefault): 788px
            // sheet denominator (Phase-0 probe), CSS-zoom without reload;
            // set at creation, re-applied on width change (no reload —
            // pageZoom is live). Never per navigation.
            view.pageZoom = WebChatPolicy.clampedZoom(WebChatPolicy.fitZoomDefault(for: provider))
            // Delegates at CREATION (not at attach): the warm path loads
            // headless, and a delegate-less load can neither clear .loading
            // on finish nor report failure — the stuck-skeleton bug. The
            // store-owned preload delegate funnels to the same overlay
            // writes the coordinator uses; attach() re-points delegates to
            // the coordinator (policy/uploads need it), which reports here
            // too. Exactly one reporter is active at any moment.
            view.navigationDelegate = preloadDelegate
            panes[provider.rawValue] = PaneState(webView: view, hasLoaded: false,
                                                 overlay: .none, loadGeneration: 0,
                                                 lastUsed: clock)
        }
        // Load exactly once (first attach). Every later attach reuses the
        // live view: no reload on show/hide/focus/resize/Settings/pager.
        if panes[provider.rawValue]?.hasLoaded == false {
            issueLoad(url: url, for: provider)
        }
        return panes[provider.rawValue]
    }

    /// Issues the entry load + arms the watchdog. Single funnel for first
    /// loads AND manual reloads (no second load path to drift).
    private func issueLoad(url: URL, for provider: AIProvider) {
        issueLoadRaw(url: url, raw: provider.rawValue)
    }

    /// Store-owned preload navigation delegate: reports warm-window
    /// finishes/failures/crashes to the same overlay writes the
    /// coordinator uses. Replaced by the coordinator on attach (which
    /// re-reports identically) — exactly one active reporter per view.
    private lazy var preloadDelegate = WebPreloadDelegate(store: self)

    /// Pre-warm the default provider (palette-open idle path): creates +
    /// loads the effective provider's pane WITHOUT attaching it, so the
    /// first Web open paints instantly. Once per process lifetime
    /// (didWarm gate): palette opens constantly, the network must not.
    /// No-op when disabled, headless (no container yet — the coordinator
    /// attaches on select), or already warmed/loaded. A failed warm
    /// unlatches didWarm (watchdog path) so the next open retries.
    private var didWarm = false

    func warmDefaultProvider() {
        guard isEnabled, !didWarm else { return }
        guard let provider = Self.effectiveProvider(
            effectiveMode: Self.effectiveMode(isEnabled: isEnabled, mode: mode,
                                              visible: visibleProviders),
            lastRaw: lastProviderRaw, visible: visibleProviders) else { return }
        guard !hasLoaded(provider) else { return }
        didWarm = true
        _ = pane(for: provider)
    }

    /// Whether the launch warm should run at all. Pure so the decision is
    /// pinned by test: warming builds a WebKit pane, which is real memory, so
    /// it happens only when web chat is switched on (both master and launch
    /// preload) and web mode is either current or has been used before.
    nonisolated static func shouldWarmAtLaunch(isPreloadEnabled: Bool, isEnabled: Bool,
                                              mode: WebChatMode,
                                              lastProviderRaw: String?) -> Bool {
        guard isPreloadEnabled, isEnabled else { return false }
        return mode == .web || lastProviderRaw != nil
    }

    /// Panes the launch preload is willing to build, whatever the pool allows.
    /// Each warm pane is a complete chat single-page app with its own websocket
    /// and timers, so a menu-bar utility caps how many it opens on its own; the
    /// pool still retains up to its own size and the rest load on demand.
    nonisolated static let maxPreloadedPanes = 3

    /// How many providers the recency list remembers: longer than any sane pool,
    /// short enough that a one-off visit does not keep a pane warm forever.
    nonisolated static let recencyCap = 6

    /// Gap between preloads. The landing provider goes first and alone (it must
    /// not compete with launch); the rest follow at this spacing so a cold start
    /// never opens three chat sites in the same instant.
    nonisolated static let recencyWarmStepSeconds: Double = 2.5

    /// What the launch preload brings up, in order: the provider the user will
    /// land on first, then the ones they last used, newest first, de-duplicated
    /// and capped at `limit`. Pure, so the order and the cap are pinned by test
    /// instead of by watching which panes happen to appear.
    nonisolated static func warmOrder(landing: String?, recency: [String], limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        var ordered: [String] = []
        if let landing, !landing.isEmpty { ordered.append(landing) }
        for raw in recency where !raw.isEmpty && !ordered.contains(raw) {
            ordered.append(raw)
        }
        return Array(ordered.prefix(limit))
    }

    /// Recency list after the user picks `raw`: move to front, de-duplicate, cap.
    /// An empty key or a zero cap leaves the list untouched rather than emptying
    /// it, which is the shape that would make the next launch preload nothing.
    nonisolated static func recency(afterSelecting raw: String, previous: [String],
                                    cap: Int = recencyCap) -> [String] {
        guard !raw.isEmpty, cap > 0 else { return previous }
        var next = previous.filter { $0 != raw }
        next.insert(raw, at: 0)
        return Array(next.prefix(cap))
    }

    /// How many panes the launch preload may hold: never more than the pool
    /// retains, because warming a pane the pool would immediately evict is a
    /// wasted navigation and a memory spike for nothing.
    nonisolated static func preloadLimit(panePoolSize: Int) -> Int {
        max(0, min(maxPreloadedPanes, panePoolSize))
    }

    /// Launch warm: loads the provider the user will land on before anyone
    /// opens the pane, so the reported cold-load timeout has nowhere to happen.
    /// Idempotent (warmDefaultProvider's didWarm gate) and safe to call from
    /// every launch path.
    func warmAtLaunch() {
        guard Self.shouldWarmAtLaunch(isPreloadEnabled: preloadAtLaunch,
                                      isEnabled: isEnabled,
                                      mode: mode,
                                      lastProviderRaw: lastProviderRaw) else { return }
        warmDefaultProvider()
        scheduleRecencyPreload()
    }

    /// Brings up the other providers the user rotates between, spaced out, so
    /// landing on one is a view swap rather than a visible navigation.
    ///
    /// Once per process (didWarmPreloads), only with the launch preload on, and
    /// only up to what the pool can retain: a pane warmed past the pool would be
    /// evicted immediately, which is a wasted load and a memory spike with
    /// nothing to show for it. A hidden or since-deleted key is skipped, so a
    /// stale recency entry can never resurrect a provider the user turned off.
    private func scheduleRecencyPreload() {
        guard isEnabled, preloadAtLaunch, !didWarmPreloads else { return }
        let landing = Self.effectiveProvider(
            effectiveMode: Self.effectiveMode(isEnabled: isEnabled, mode: mode,
                                              visible: visibleProviders),
            lastRaw: lastProviderRaw, visible: visibleProviders)?.rawValue
        let order = Self.warmOrder(landing: landing, recency: providerRecency,
                                   limit: Self.preloadLimit(panePoolSize: panePoolSize))
        let pending = order.filter { !hasLoadedRaw($0) }
        guard !pending.isEmpty else { return }
        didWarmPreloads = true
        WebLog.trace("preload-schedule panes=\(pending.count)")
        stepRecencyPreload(pending, index: 0)
    }

    private func stepRecencyPreload(_ raws: [String], index: Int) {
        guard index < raws.count else { return }
        // Generation-guarded like the load watchdog: parking the store must not
        // leave a queued step building a fresh pane on a parked store.
        let generation = preloadGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.recencyWarmStepSeconds) { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                guard self.preloadGeneration == generation else {
                    WebLog.trace("preload SKIP (parked)")
                    return
                }
                self.preloadRaw(raws[index])
                self.stepRecencyPreload(raws, index: index + 1)
            }
        }
    }

    /// Builds the pane for a raw key (built-in provider or custom site) without
    /// attaching it. Unknown keys are skipped silently: a recency list outlives
    /// the providers it names.
    private func preloadRaw(_ raw: String) {
        if let id = WebChatSelection.customID(from: raw) {
            guard let site = customSites.first(where: { $0.id == id }), isCustomVisible(id: id) else { return }
            _ = pane(forCustom: site)
            return
        }
        guard let provider = AIProvider(rawValue: raw), provider.supportsWebChat,
              isProviderVisible(provider) else { return }
        WebLog.trace("preload-pane raw=\(raw)")
        _ = pane(for: provider)
    }

    private var didWarmPreloads = false
    private var preloadGeneration = 0

    /// Watchdog/test path: a failed load unlatches the once-gate so the
    /// next palette open re-warms (a failed warm must not poison the run).
    /// Called by the preload delegate + coordinator failure paths.
    func unlatchWarmAfterFailure() {
        didWarm = false
    }

    /// Schedule the warm ~0.5s after palette open (activation + Search
    /// field win the first milliseconds). Cancellable via the returned
    /// token: hidePalette before it fires must not spin up WebKit.
    /// The token is a plain date: callers compare against their own hide
    /// timestamp (no timer object to leak).
    nonisolated static func warmDelaySeconds() -> Double { 0.5 }

    /// Launch warm fires later than the palette warm: the status item, the
    /// popover, the menus and the update check all outrank a speculative page
    /// load, and 1.5 s in the user has not reached the chat yet.
    nonisolated static func launchWarmDelaySeconds() -> Double { 1.5 }

    /// Manual reload (crash overlay Reload button / failed Retry ONLY).
    /// Never called by lifecycle paths (show/hide/focus/resize/switch).
    /// Shows the loading skeleton until didFinish clears it.
    func reload(_ provider: AIProvider) {
        guard let url = provider.webChatURL else { return }
        reloadRaw(provider.rawValue, url: url)
    }

    /// Rail refresh: reloads the ACTIVE pane (built-in or custom) —
    /// the always-available escape hatch for any stuck state,
    /// independent of overlays.
    func reloadActive() {
        if let id = WebChatSelection.customID(from: lastProviderRaw),
           let site = customSites.first(where: { $0.id == id }),
           let url = URL(string: site.url) {
            reloadRaw(id, url: url)
            return
        }
        if mode == .web,
           let raw = lastProviderRaw,
           let provider = AIProvider(rawValue: raw),
           let url = provider.webChatURL {
            reloadRaw(raw, url: url)
            return
        }
        if let provider = effectiveProvider, let url = provider.webChatURL {
            reloadRaw(provider.rawValue, url: url)
        }
    }

    /// Coordinator reports a terminal state (crash/failure/cleared).
    /// Every write bumps the overlay epoch so SwiftUI re-renders.
    func setOverlay(_ overlay: WebChatOverlay, for provider: AIProvider) {
        panes[provider.rawValue]?.overlay = overlay
        overlayEpoch += 1
    }

    /// Attach-time reconciliation: the coordinator calls this after
    /// re-pointing delegates. If the load already finished before attach
    /// (warm window), the overlay may still read .loading with nothing in
    /// flight — heal to .none. Idempotent: live loads (isLoading) and
    /// terminal states (crashed/failed) are untouched.
    func reconcileAfterAttach(_ provider: AIProvider) {
        reconcileAfterAttachRaw(provider.rawValue)
    }

    func overlay(for provider: AIProvider) -> WebChatOverlay {
        panes[provider.rawValue]?.overlay ?? .none
    }

    // MARK: - Download state (done-card + Share, session-only)
    //
    // One transient download at a time (serial like auth popups — provider
    // sites download one file per click). States: preparing (bridge fetch
    // or WKDownload in flight) → done (file URL, Reveal + Share) / failed
    // (plain reason, dismiss). No history list (the card is transient; a
    // persisted log is a separate feature). Session-only: never stored.
    // All writes bump overlayEpoch so the SwiftUI card re-renders with the
    // same token the terminal overlays already subscribe to.

    /// Terminal download state for the done-card. None = no card.
    enum WebDownloadState: Equatable {
        case none
        /// Bridge fetch or WKDownload running (spinner + cancel-less wait;
        /// completion clears it either way — no stuck spinner).
        case preparing(filename: String)
        /// Bytes on disk: file URL for Reveal + Share.
        case done(filename: String, fileURL: URL)
        /// Plain-language failure (quota, write error, bridge error).
        case failed(message: String)
    }

    /// Current card state. Main-thread only (@MainActor store).
    @Published private(set) var downloadState: WebDownloadState = .none

    /// Pending blob claim: URL string -> (claim date, title hint). The
    /// coordinator notes a claim when it cancels a blob:/data: navigation
    /// into the bridge; posted payloads match against it (same URL +
    /// fresh) so drive-by posts can never trigger a write. Pruned on note
    /// + on consume. The hint seeds the save-panel filename (the posting
    /// view may be a popup — WKScriptMessage carries no source view, so
    /// the hint is captured at note time from the originating webview).
    private var pendingBlobClaims: [String: (notedAt: Date, titleHint: String?, destination: WebChatDownloadDestination)] = [:]

    /// Notes a blob-bridge fetch (coordinator, on blob navigation cancel).
    /// Prunes expired claims first so the map never grows.
    func noteBlobDownload(urlString: String,
                          titleHint: String? = nil,
                          destination: WebChatDownloadDestination = .askUser) {
        let now = Date()
        pendingBlobClaims = pendingBlobClaims.filter {
            WebChatDownloadPolicy.pendingIsFresh(notedAt: $0.value.notedAt, now: now)
        }
        let hint = titleHint?.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingBlobClaims[urlString] = (now, hint?.isEmpty == false ? hint : nil, destination)
        downloadState = .preparing(filename: "Fetching download…")
        overlayEpoch += 1
        WebLog.trace("download-bridge raw=pending claim url=\(urlString.prefix(64))")
    }

    /// True when a fresh claim exists for this exact URL (called by the
    /// bridge handler before any byte is written). Returns claimed + the
    /// stored title hint (save-panel seed) and the destination the click
    /// asked for (a context-menu download skips the panel).
    func consumeBlobClaim(urlString: String) -> (claimed: Bool, titleHint: String?, destination: WebChatDownloadDestination) {
        pruneBlobClaims()
        guard let claim = pendingBlobClaims[urlString],
              WebChatDownloadPolicy.pendingIsFresh(notedAt: claim.notedAt) else {
            WebLog.trace("download-bridge DROP stale/unclaimed url=\(urlString.prefix(64))")
            return (false, nil, .askUser)
        }
        pendingBlobClaims.removeValue(forKey: urlString)
        return (true, claim.titleHint, claim.destination)
    }

    /// Clears expired claims (called on note/consume; cheap, map is tiny).
    func pruneBlobClaims() {
        let now = Date()
        pendingBlobClaims = pendingBlobClaims.filter {
            WebChatDownloadPolicy.pendingIsFresh(notedAt: $0.value.notedAt, now: now)
        }
    }

    /// Bridge/WKDownload finished: bytes landed at `fileURL`.
    func reportDownloadDone(filename: String, fileURL: URL) {
        pruneBlobClaims()
        downloadState = .done(filename: filename, fileURL: fileURL)
        overlayEpoch += 1
        WebLog.trace("download-done file=\(filename)")
    }

    /// Bridge/WKDownload failed: honest reason, no modal (repo rule).
    func reportDownloadFailed(_ message: String) {
        pruneBlobClaims()
        downloadState = .failed(message: message)
        overlayEpoch += 1
        WebLog.trace("download-fail msg=\(message.prefix(80))")
    }

    /// Preparing state with a better name (bridge resolved the filename).
    func reportDownloadPreparing(filename: String) {
        downloadState = .preparing(filename: filename)
        overlayEpoch += 1
    }

    /// Dismisses the card (× tap, new download start, mode switch).
    func clearDownloadState() {
        guard downloadState != .none else { return }
        downloadState = .none
        overlayEpoch += 1
    }

    /// Staging dir for bridge-fetched bytes: Application Support
    /// Downloads-staging (filename-collision free via UUID prefix).
    /// The user picks the FINAL destination in the save panel; this dir is
    /// a handoff, swept on launch (never user-visible in Finder).
    func downloadStagingURL(filename: String) -> URL {
        let dir = MemoryManager.shared.appSupportURL
            .appendingPathComponent("webchat-downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(UUID().uuidString)-\(filename)")
    }

    /// Launch sweep: stale staged bytes from a killed session never
    /// accumulate. Best-effort, never throws (called from cleanup paths).
    func sweepDownloadStaging() {
        let dir = MemoryManager.shared.appSupportURL
            .appendingPathComponent("webchat-downloads", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in files {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// Raw-keyed panes (built-ins keyed by provider raw, customs by site
    /// id): overlay/reload/recordCrash/hasLoaded/reconcile twins so the
    /// coordinator + rail treat both kinds identically. The provider
    /// variants above stay (existing call sites untouched).
    func overlay(forCustomID id: String) -> WebChatOverlay {
        panes[id]?.overlay ?? .none
    }

    func setOverlay(_ overlay: WebChatOverlay, forCustomID id: String) {
        panes[id]?.overlay = overlay
        overlayEpoch += 1
    }

    func hasLoadedCustom(id: String) -> Bool {
        panes[id]?.hasLoaded ?? false
    }

    func recordCrashCustom(id: String) {
        let now = Date()
        var log = (crashLog[id] ?? []).filter { now.timeIntervalSince($0) < 300 }
        log.append(now)
        crashLog[id] = log
    }

    func shouldOfferReloadCustom(id: String) -> Bool {
        let now = Date()
        let recent = (crashLog[id] ?? []).filter { now.timeIntervalSince($0) < 300 }
        return recent.count <= 3
    }

    func reconcileAfterAttachCustom(id: String) {
        guard panes[id]?.overlay == .loading,
              panes[id]?.webView.isLoading == false else { return }
        panes[id]?.overlay = .none
        overlayEpoch += 1
    }

    /// Raw-keyed overlay read (both kinds; the provider variant would
    /// miss custom overlays — the overlay twin of the stuck skeleton).
    func overlayRaw(_ raw: String) -> WebChatOverlay {
        panes[raw]?.overlay ?? .none
    }

    /// Raw-keyed overlay write (orphan panes + owner routing). Bumps the
    /// epoch so SwiftUI re-renders.
    func setOverlayRaw(_ overlay: WebChatOverlay, raw: String) {
        panes[raw]?.overlay = overlay
        overlayEpoch += 1
    }

    /// Raw-keyed reload gate (both kinds): rail refresh + Retry funnel.
    func shouldOfferReloadRaw(_ raw: String) -> Bool {
        let now = Date()
        let recent = (crashLog[raw] ?? []).filter { now.timeIntervalSince($0) < 300 }
        return recent.count <= 3
    }

    /// Raw-keyed pane-owner lookup for the preload delegate AND the view
    /// coordinator (different types, same file). Panes stay store-private;
    /// identity resolution crosses via this. Internal (not fileprivate):
    /// the coordinator must resolve stale-callback owners too.
    func ownerRaw(of webView: WKWebView) -> String? {
        panes.first { $0.value.webView === webView }?.key
    }

    /// Raw-keyed pane view (both kinds) for the coordinator's
    /// already-attached check.
    func paneView(forRaw raw: String) -> WKWebView? {
        panes[raw]?.webView
    }

    /// Ensures the raw-keyed pane exists (creating + loading once) and
    /// returns its view. Built-ins resolve provider+URL from the raw;
    /// custom ids resolve from customSites. Nil when the selection no
    /// longer resolves (removed site, unknown raw — caller shows nothing,
    /// never fabricates a load).
    func ensurePane(raw: String) -> WKWebView? {
        if let provider = AIProvider(rawValue: raw), provider.supportsWebChat {
            return pane(for: provider)?.webView
        }
        guard let site = customSites.first(where: { $0.id == raw }) else { return nil }
        return pane(forCustom: site)?.webView
    }

    /// Raw-keyed loading state for attach-time reconciliation (both kinds).
    func hasLoadedRaw(_ raw: String) -> Bool {
        panes[raw]?.hasLoaded ?? false
    }

    /// Raw-keyed reconcile (both kinds): missed-finish heal, see provider
    /// variant above.
    func reconcileAfterAttachRaw(_ raw: String) {
        guard panes[raw]?.overlay == .loading,
              panes[raw]?.webView.isLoading == false else { return }
        panes[raw]?.overlay = .none
        overlayEpoch += 1
    }

    /// Raw-keyed reload (both kinds): rail refresh + Retry funnel here.
    /// Nil URL = selection no longer resolves (removed site): no-op,
    /// never a fabricated load. Manual-only: NO lifecycle path (show /
    /// hide / focus / resize / Settings / pager / rail switch / zoom /
    /// containment) calls this — audited 2026-09-18: callers are
    /// reloadActive (rail button), terminalCard Retry/Reload, reload /
    /// reloadCustom (both caller-less escape hatches). show/hide/focus/
    /// resize/switch flow through attach() (detach != reload) and
    /// applyZoomRaw (pageZoom is live, no reload).
    func reloadRaw(_ raw: String, url: URL?) {
        guard let url, panes[raw] != nil else { return }
        // A manual reload is the user taking over: the automatic retry budget
        // starts over, and any pending retry for this pane is dropped.
        cancelAutoRetry(raw)
        autoRetryCounts[raw] = 0
        issueLoadRaw(url: url, raw: raw)
    }

    /// Creates/loads a custom site's pane (load-once, LRU-shared with
    /// built-ins: one cap, one clock, one eviction rule). Delegates are
    /// set at creation (same stuck-skeleton fix as built-ins).
    func pane(forCustom site: WebCustomSite) -> PaneState? {
        guard let url = URL(string: site.url) else { return nil }
        ensureEnvironment()
        guard let pool, let dataStore else { return nil }
        touchCustom(id: site.id)
        if panes[site.id] == nil {
            evictIfNeeded()
            let config = WKWebViewConfiguration()
            config.processPool = pool
            config.websiteDataStore = dataStore
            // Same blob bridge as built-ins (custom sites download too),
            // and the same context-menu capture (right-click downloads are
            // a property of the pane, not of a provider).
            WebChatBlobBridge.install(on: config.userContentController)
            config.userContentController.addUserScript(
                WKUserScript(source: WebChatContextMenuPolicy.listenerScript(),
                             injectionTime: .atDocumentStart,
                             forMainFrameOnly: false))
            // Same born-at-real-size rule as built-ins (warmPaneSize).
            let view = WebChatWebView(frame: CGRect(origin: .zero, size: WebChatPolicy.warmPaneSize()),
                                      configuration: config)
            view.autoresizingMask = [.width, .height]
            view.allowsBackForwardNavigationGestures = false
            // Custom sites: conservative desktop-first default (unknown
            // layouts get the same 0.9 most measured providers use).
            view.pageZoom = WebChatPolicy.clampedZoom(WebChatPolicy.fitZoomDefaultCustom())
            view.navigationDelegate = preloadDelegate
            panes[site.id] = PaneState(webView: view, hasLoaded: false,
                                       overlay: .none, loadGeneration: 0,
                                       lastUsed: clock)
        }
        if panes[site.id]?.hasLoaded == false {
            issueLoadRaw(url: url, raw: site.id)
        }
        return panes[site.id]
    }

    /// Width-adaptive re-zoom (no reload — pageZoom is live): call when
    /// the pane width changes (panel width pref, rail collapse/expand).
    /// Same sheet-fit math as creation (fitZoom(for:contentWidth:));
    /// no-op when the snapped value is unchanged (never churn zoom on
    /// sub-pixel layout passes).
    func applyZoomRaw(_ raw: String, contentWidth: CGFloat) {
        guard let view = panes[raw]?.webView else { return }
        let zoom = zoomForPopupRaw(raw, contentWidth: contentWidth)
        if abs(view.pageZoom - zoom) > 0.001 {
            WebLog.trace("zoom raw=\(raw) width=\(Int(contentWidth)) -> \(zoom)")
            view.pageZoom = zoom
        }
    }

    /// Zoom value for a raw pane key at a content width (pane + auth
    /// popup share it — a full-size popup would reintroduce the clipping
    /// the pane zoom fixed). Non-optional: customs + unknown raws fall
    /// back to the conservative default (never strand the popup at 1.0).
    func zoomForPopupRaw(_ raw: String, contentWidth: CGFloat) -> CGFloat {
        if let provider = AIProvider(rawValue: raw), provider.supportsWebChat {
            return WebChatPolicy.fitZoom(for: provider, contentWidth: contentWidth)
        }
        return WebChatPolicy.fitZoomDefaultCustom()
    }
    /// Raw-keyed load funnel (built-ins delegate here too — see issueLoad
    /// below). Generation-guarded watchdog, same as provider path.
    private func issueLoadRaw(url: URL, raw: String) {
        panes[raw]?.hasLoaded = true
        lastLoadURLs[raw] = url
        // A retry in flight keeps saying so: without this the skeleton falls
        // back to a plain spinner and the user loses the "this is automatic"
        // part exactly when they are waiting on it.
        let attempt = autoRetryCounts[raw] ?? 0
        panes[raw]?.overlay = attempt > 0 ? .retrying(attempt: attempt) : .loading
        panes[raw]?.loadGeneration += 1
        overlayEpoch += 1
        let generation = panes[raw]?.loadGeneration ?? 0
        WebLog.trace("load raw=\(raw) gen=\(generation) entry=\(url.host ?? "?")")
        panes[raw]?.webView.load(URLRequest(url: url))
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.loadingTimeoutSeconds()) { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                let current = self.panes[raw]
                guard current?.loadGeneration == generation else {
                    WebLog.trace("watchdog raw=\(raw) gen=\(generation) SKIP (superseded, now gen=\(current?.loadGeneration ?? -1))")
                    return
                }
                guard current?.overlay == .loading else {
                    WebLog.trace("watchdog raw=\(raw) gen=\(generation) SKIP (overlay=\(String(describing: current?.overlay)))")
                    return
                }
                WebLog.trace("watchdog raw=\(raw) gen=\(generation) FIRE -> retry/failed")
                // A stall is retried the same way a failure is: the watchdog
                // exists because a first load can hang with no callback at
                // all, and asking the user to clear that by hand is the
                // reported complaint.
                self.reportLoadFailure(raw: raw,
                                       message: "This is taking too long. Check your connection and retry.",
                                       retryable: true)
            }
        }
    }

    // MARK: - First-load retry

    /// A load failed (or stalled past the watchdog) before the pane ever
    /// painted. While attempts remain and the failure is one a retry can fix,
    /// the pane is re-issued automatically behind a skeleton that says so;
    /// otherwise the honest failure card appears as before.
    ///
    /// `raw` is optional so the delegate call sites can pass what they have:
    /// a stale callback for an evicted pane reports nowhere, exactly like the
    /// overlay writes next to them.
    func reportLoadFailure(raw: String?, message: String, retryable: Bool) {
        guard let raw else { return }
        let spent = autoRetryCounts[raw] ?? 0
        let canRetry = Self.shouldAutoRetry(spent: spent,
                                            retryable: retryable,
                                            hasPainted: paintedRaws.contains(raw))
            && panes[raw] != nil
            && lastLoadURLs[raw] != nil
        guard canRetry else {
            panes[raw]?.overlay = .failed(message: message)
            overlayEpoch += 1
            unlatchWarmAfterFailure()
            return
        }
        autoRetryCounts[raw] = spent + 1
        panes[raw]?.overlay = .retrying(attempt: spent + 1)
        overlayEpoch += 1
        WebLog.trace("auto-retry raw=\(raw) attempt=\(spent + 1) reason=\(message)")
        scheduleAutoRetry(raw: raw, attempt: spent + 1)
    }

    /// The pane painted: retries are over for it and its budget resets.
    func noteLoadFinished(raw: String?) {
        guard let raw else { return }
        paintedRaws.insert(raw)
        autoRetryCounts[raw] = 0
        cancelAutoRetry(raw)
    }

    private func scheduleAutoRetry(raw: String, attempt: Int) {
        guard let url = lastLoadURLs[raw], panes[raw] != nil else { return }
        cancelAutoRetry(raw)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                guard self.panes[raw] != nil else { return }
                self.pendingAutoRetries[raw] = nil
                self.issueLoadRaw(url: url, raw: raw)
            }
        }
        pendingAutoRetries[raw] = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + WebChatPolicy.autoRetryDelaySeconds(attempt: attempt),
            execute: work)
    }

    /// Pure retry decision, so the rule is pinned by test rather than by
    /// waiting out four network timeouts. A pane that has painted is never
    /// retried behind the user's back: the page is visible behind the card.
    nonisolated static func shouldAutoRetry(spent: Int, retryable: Bool, hasPainted: Bool) -> Bool {
        guard retryable, !hasPainted else { return false }
        return spent < WebChatPolicy.maxAutoRetries()
    }

    /// Drops a pending retry and the bookkeeping for a pane that is going
    /// away (evicted, torn down) or being taken over by a manual reload.
    private func cancelAutoRetry(_ raw: String) {
        pendingAutoRetries[raw]?.cancel()
        pendingAutoRetries[raw] = nil
    }

    private func forgetPaneState(_ raw: String) {
        cancelAutoRetry(raw)
        autoRetryCounts[raw] = nil
        lastLoadURLs[raw] = nil
        paintedRaws.remove(raw)
    }

    /// Manual reload for a custom site (rail refresh / Retry only).
    func reloadCustom(id: String) {
        guard panes[id] != nil,
              let site = customSites.first(where: { $0.id == id }),
              let url = URL(string: site.url) else { return }
        issueLoadRaw(url: url, raw: id)
    }

    /// True once the entry URL has been issued for `provider` (load-once
    /// rule). The coordinator snapshots this BEFORE pane(for:) to decide
    /// the first-paint fade (pane(for:) flips it on creation, so reading
    /// it after always says "loaded" and the fade would never fire).
    func hasLoaded(_ provider: AIProvider) -> Bool {
        panes[provider.rawValue]?.hasLoaded ?? false
    }

    /// Crash bookkeeping for the >3-crashes/5min external-fallback rule.
    /// Pure timestamps (unit-tested); the view reads shouldOfferReload.
    private var crashLog: [String: [Date]] = [:]

    func recordCrash(for provider: AIProvider) {
        recordCrashRaw(provider.rawValue)
    }

    /// Raw-keyed crash log (both kinds): rail refresh gate reads this.
    func recordCrashRaw(_ raw: String) {
        let now = Date()
        var log = (crashLog[raw] ?? []).filter { now.timeIntervalSince($0) < 300 }
        log.append(now)
        crashLog[raw] = log
    }

    /// False after >3 crashes in 5 minutes: overlay offers "Open in
    /// browser" only (no infinite reload loop, never auto-reloads).
    func shouldOfferReload(for provider: AIProvider) -> Bool {
        shouldOfferReloadRaw(provider.rawValue)
    }

    /// Disable path: park everything WITHOUT touching stored data.
    /// stopLoading lets in-flight cookie/storage writes settle before the
    /// views drop (a mid-write kill is the classic session-loss shape);
    /// the pool/store handles go nil but the on-disk partition (named
    /// store, or default() on macOS 13) is WebKit-owned — logins survive,
    /// re-enable reuses them without re-login. NEVER call removeData here
    /// (nothing in this repo does — grep removeDataOfTypes to confirm).
    /// Snapshot-then-clear (never mutate the dict while iterating it).
    func teardownAll() {
        parkAllPanes()
        pool = nil
        dataStore = nil
        crashLog = [:]
    }

    /// Session-safe park: stop loads (settle storage writes), detach,
    /// keep the store handles. Shared by teardownAll (which then drops
    /// the handles), the update pre-install flush, and app termination.
    /// Panes dict is cleared; the DISK partition is untouched. Download
    /// state also clears (a done-card pointing at staged bytes from a dead
    /// session is a lie; staged bytes are swept separately).
    func parkAllPanes() {
        let live = Array(panes.values)
        // A queued preload step belongs to the panes it was building: retire the
        // chain before they go, or a later step builds a fresh pane on a store
        // the caller just parked.
        preloadGeneration += 1
        // Retry timers belong to the panes they were armed for: drop them all
        // before the views go, or a retry fires into a torn-down surface.
        for work in pendingAutoRetries.values { work.cancel() }
        pendingAutoRetries = [:]
        autoRetryCounts = [:]
        lastLoadURLs = [:]
        paintedRaws = []
        panes = [:]
        downloadState = .none
        pendingBlobClaims = [:]
        for pane in live {
            pane.webView.stopLoading()
            pane.webView.removeFromSuperview()
        }
    }

    /// Single WKProcessPool factory. Isolated so the macOS 12 deprecation
    /// (pools are process-shared) lives in exactly one construction site:
    /// the API still exists, still assigns, and still carries the
    /// documented session-affinity semantics on the macOS 13 floor.
    private func makeProcessPool() -> WKProcessPool {
        WKProcessPool()
    }

    // MARK: - Internals (pure where possible)

    private func touch(_ provider: AIProvider) {
        clock += 1
        panes[provider.rawValue]?.lastUsed = clock
    }

    private func touchCustom(id: String) {
        clock += 1
        panes[id]?.lastUsed = clock
    }

    private func evictIfNeeded() {
        // Loop, not a single pass: lowering the pool by two has to trim two
        // panes, and the eviction is cheap (stop + detach, no rebuild).
        while panes.count > panePoolSize,
              let oldest = panes.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key {

            // SILENT eviction: stop + detach only, overlay untouched (the
            // pane is not visible — painting .failed on an evicted pane
            // would surface a stale card on switch-back, the "unwanted
            // loading" family). Cookies/storage live in the shared
            // partition, so revisit is load-once, login intact.
            WebLog.trace("evict raw=\(oldest)")
            forgetPaneState(oldest)
            panes[oldest]?.webView.stopLoading()
            panes[oldest]?.webView.removeFromSuperview()
            panes[oldest] = nil
        }
    }

    private func fallForward(from hidden: AIProvider) {
        if let next = visibleProviders.first(where: { $0 != hidden }) {
            lastProviderRaw = next.rawValue
        } else if let custom = visibleCustomSites().first {
            lastProviderRaw = WebChatSelection.customRaw(id: custom.id)
        } else {
            mode = .api
        }
    }

    /// Custom-site variant: the hidden/removed custom id is gone, so fall
    /// to the first visible built-in, else the first visible custom
    /// (excluding the removed one), else API. Never dangles.
    private func fallForwardCustom(excluding id: String) {
        if let next = visibleProviders.first {
            lastProviderRaw = next.rawValue
        } else if let custom = visibleCustomSites().first(where: { $0.id != id }) {
            lastProviderRaw = WebChatSelection.customRaw(id: custom.id)
        } else {
            mode = .api
        }
    }

    // MARK: - Custom sites (user-added websites, customsites.sqlite)
    //
    // Loaded once on first Web use (lazy, never at launch), cached in
    // memory, persisted per-row in customsites.sqlite (own file,
    // per-domain isolation). Visibility rides visibilityOverrides under
    // "custom:<id>" keys (no new Tier-3 key). Panes/overlays/LRU/timeouts
    // are shared with built-ins via the raw-keyed maps below (a custom
    // id can never collide with a provider raw: provider raws contain no
    // colon, custom keys always do — enforced by customRaw()).

    /// In-memory custom sites (order = creation). Empty until loaded.
    @Published private(set) var customSites: [WebCustomSite] = []
    private var customSitesLoaded = false

    /// AppSupport base dir (isolated per build via UTILIX_APPDATA_DIR,
    /// same rule as the vault — test builds never touch prod).
    private static func customSitesSupportURL() -> URL {
        MemoryManager.shared.appSupportURL
    }

    private func openCustomSitesDB() -> SQLiteDatabase? {
        let db = SQLiteDatabase(baseDirectory: Self.customSitesSupportURL())
        do {
            _ = try db.customSites.openCustomSitesOnly()
            return db
        } catch {
            print("⚠️ Custom sites DB unavailable (\(error)), treating as empty")
            return nil
        }
    }

    /// Loads custom sites from disk (idempotent, first Web use only).
    /// Corrupt-file recreation surfaces as empty (own file, nothing else
    /// touched) — honest missing state, never a crash.
    func loadCustomSitesIfNeeded() {
        guard !customSitesLoaded else { return }
        customSitesLoaded = true
        guard let db = openCustomSitesDB() else { return }
        defer { db.closeAll() }
        let rows = (try? db.customSites.loadAll()) ?? []
        customSites = rows.map {
            WebCustomSite(id: $0.id, label: $0.label, url: $0.url,
                          iconBlob: $0.iconBlob, createdAt: Date(timeIntervalSince1970: 0))
        }
    }

    /// Visible custom sites (creation order), for the rail + slider.
    func visibleCustomSites() -> [WebCustomSite] {
        customSites.filter { isCustomVisible(id: $0.id) }
    }

    /// Adds a custom site by user-entered URL: normalize → cap check →
    /// favicon fetch (content-type sniffed, downscaled, capped) → insert
    /// row → adopt + select. Returns the site or a plain-language error.
    /// Main-actor (favicon fetch is async, overlay writes are main).
    func addCustomSite(rawURL: String) async -> (site: WebCustomSite?, error: String?) {
        loadCustomSitesIfNeeded()
        let (normalized, validationError) = WebCustomSiteURL.normalize(rawURL)
        guard let normalized else { return (nil, validationError ?? "That URL didn't work.") }
        guard customSites.count < WebCustomSite.maxSites else {
            return (nil, "Too many custom sites (max \(WebCustomSite.maxSites)). Remove one first.")
        }
        // Duplicate URL (case-insensitive host+path): adopt + select, no
        // second row, no second fetch.
        if let existing = customSites.first(where: { $0.url.lowercased() == normalized.lowercased() }) {
            mode = .web
            lastProviderRaw = WebChatSelection.customRaw(id: existing.id)
            return (existing, nil)
        }
        let icon = await WebFaviconFetcher.fetch(urlString: normalized)
        let site = WebCustomSite(id: UUID().uuidString.lowercased(),
                                 label: WebCustomSiteURL.label(for: normalized),
                                 url: normalized, iconBlob: icon,
                                 createdAt: Date())
        guard let db = openCustomSitesDB() else {
            return (nil, "Couldn't save the site (data unavailable). Try again.")
        }
        defer { db.closeAll() }
        do {
            try db.customSites.save(id: site.id, label: site.label, url: site.url, iconBlob: site.iconBlob)
        } catch {
            print("❌ Custom sites save failed: \(error)")
            return (nil, "Couldn't save the site. Try again.")
        }
        customSites.append(site)
        mode = .web
        lastProviderRaw = WebChatSelection.customRaw(id: site.id)
        return (site, nil)
    }

    /// Removes a custom site (Settings ×, confirmed): deletes the row,
    /// drops the retained pane (stop + detach), clears its visibility
    /// override, falls forward when it was selected. Never dangles.
    func removeCustomSite(id: String) {
        if let db = openCustomSitesDB() {
            defer { db.closeAll() }
            try? db.customSites.remove(id: id)
        }
        if panes[id] != nil {
            panes[id]?.webView.stopLoading()
            panes[id]?.webView.removeFromSuperview()
            panes[id] = nil
        }
        crashLog[id] = nil
        customSites.removeAll { $0.id == id }
        var dict = visibilityOverrides
        dict.removeValue(forKey: WebCustomSite.visibilityKey(for: id))
        visibilityOverrides = dict
        if lastProviderRaw == WebChatSelection.customRaw(id: id) {
            fallForwardCustom(excluding: id)
        }
    }

    /// Clears custom sites from disk + memory (Clear All AI Data path
    /// owns the call; the vault's clearAll stays the entry point).
    func clearCustomSites() {
        if let db = openCustomSitesDB() {
            defer { db.closeAll() }
            try? db.customSites.clear()
        }
        for site in customSites {
            let id = site.id
            panes[id]?.webView.stopLoading()
            panes[id]?.webView.removeFromSuperview()
            panes[id] = nil
        }
        customSites = []
        customSitesLoaded = true
        if let raw = lastProviderRaw, WebChatSelection.customID(from: raw) != nil {
            if let next = visibleProviders.first {
                lastProviderRaw = next.rawValue
            } else {
                mode = .api
            }
        }
    }

    // MARK: - Readouts (no side effects)

    /// How many panes are warm right now. Read by the Settings memory row;
    /// `panes` is not published, so the row refreshes on appear/pool change
    /// rather than on every pane event. Main-actor, deliberate.
    var retainedPaneCount: Int { panes.count }

    // MARK: - Test seams (no WKWebView needed)

    /// LRU victim for a given usage map (pure, unit-tested).
    nonisolated static func lruVictim(lastUsed: [String: Int]) -> String? {
        lastUsed.min(by: { $0.value < $1.value })?.key
    }
}

// MARK: - WebChatSelection (built-in provider raw vs custom site id)
//
// lastProviderRaw carries BOTH kinds: a provider raw ("openai") or a
// custom site ("custom:<uuid>"). Provider raws never contain a colon;
// custom ids (uuids) never do either — the "custom:" prefix (with colon)
// makes the two namespaces disjoint by construction.

enum WebChatSelection {
    /// lastProviderRaw value for a custom site id.
    static func customRaw(id: String) -> String { "custom:\(id)" }

    /// Custom site id from a lastProviderRaw value, or nil for built-ins.
    /// Rejects empty ids and ids containing a second colon (never strand
    /// on a corrupt read — fall-forward treats it as unknown).
    static func customID(from raw: String?) -> String? {
        guard let raw, raw.hasPrefix("custom:") else { return nil }
        let id = String(raw.dropFirst("custom:".count))
        guard !id.isEmpty, !id.contains(":") else { return nil }
        return id
    }

    /// True when `raw` names a custom site (vs a built-in provider raw).
    static func isCustom(raw: String?) -> Bool { customID(from: raw) != nil }
}

// MARK: - WebChatBlobBridge (message-handler registration + payload intake)
//
// The WebKit half of the download bridge whose pure half is
// WebChatDownloadPolicy (see WebChatProviders.swift for sources). Two jobs:
//
//  1. install(on:): registers a lightweight forwarder as the
//     WKScriptMessageHandler for bridgeHandlerName on a FRESH
//     WKUserContentController (call at config time, before any view
//     exists). The forwarder holds a WEAK coordinator target set on
//     attach — the store never sees messages, so no retain cycle and no
//     cross-pane leak (one controller per config per pane).
//  2. handleMessageBody(_:target:): validates + decodes a posted payload
//     against the coordinator's pending claim, writes bytes to staging,
//     reports done/failed on the store. Pure validation first (claim,
//     JSON shape, dataURL, size cap) — disk last.
//
// Threading: script messages arrive on the main thread by contract; the
// handler asserts nothing but touches the store only via the @MainActor
// target's methods (all main-bound).

/// Weak forwarder: WebKit retains the handler, the handler must not
/// retain the coordinator (attach/detach cycles would leak it). One channel
/// carries two payload kinds and routes them here, so neither the pane nor
/// the popup needs a second handler: a context-menu hit (marker key) goes to
/// handleContextMenuHitBody, anything else is a blob payload.
final class WebChatBlobForwarder: NSObject, WKScriptMessageHandler {
    weak var target: WebChatBlobTarget?

    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == WebChatDownloadPolicy.bridgeHandlerName,
              let body = message.body as? String else { return }
        if WebChatContextMenuPolicy.isContextMenuHitBody(body) {
            target?.handleContextMenuHitBody(body)
            return
        }
        target?.handleBlobMessageBody(body)
    }
}

/// What the attached coordinator implements to receive bridge posts.
@MainActor
protocol WebChatBlobTarget: AnyObject {
    func handleBlobMessageBody(_ body: String)
    /// Right-click capture (WebChatContextMenuPolicy.listenerScript).
    func handleContextMenuHitBody(_ body: String)
}

enum WebChatBlobBridge {
    /// Registers the forwarder on a fresh controller. Returns the
    /// forwarder so the coordinator can point it at itself on attach.
    @discardableResult
    static func install(on controller: WKUserContentController) -> WebChatBlobForwarder {
        let forwarder = WebChatBlobForwarder()
        controller.removeScriptMessageHandler(forName: WebChatDownloadPolicy.bridgeHandlerName)
        controller.add(forwarder, name: WebChatDownloadPolicy.bridgeHandlerName)
        return forwarder
    }

    /// Validates + decodes a posted body. Returns (url, mime, bytes) plus
    /// an optional plain-language failure reason (nil = success). The
    /// caller reports the reason verbatim into download state. Pure
    /// (composed of unit-tested policy pieces).
    /// Failure messages are a closed set, pinned here (never engine text):
    /// - "The download didn't arrive intact. Try again." (bad JSON/shape)
    /// - "The site couldn't prepare that file. Try again." (page-side error)
    /// - "That file is too large to save through the panel." (size cap)
    static func decodePostedBody(_ body: String) -> (value: (urlString: String, mimeType: String, data: Data)?, failure: String?) {
        guard let json = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else {
            return (nil, "The download didn't arrive intact. Try again.")
        }
        guard let urlString = obj["url"] as? String, !urlString.isEmpty else {
            return (nil, "The download didn't arrive intact. Try again.")
        }
        if let err = obj["error"] as? String, !err.isEmpty {
            return (nil, "The site couldn't prepare that file. Try again.")
        }
        guard let dataURL = obj["dataURL"] as? String,
              let parsed = WebChatDownloadPolicy.parseDataURL(dataURL) else {
            return (nil, "The download didn't arrive intact. Try again.")
        }
        let mime = (obj["mimeType"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? parsed.mimeType
        if WebChatDownloadPolicy.isOversize(parsed.data.count) {
            return (nil, "That file is too large to save through the panel.")
        }
        return ((urlString, mime, parsed.data), nil)
    }
}

// MARK: - WebFaviconFetcher (favicon resolve + sniff + downscale)
//
// Candidates: /favicon.ico, then /apple-touch-icon.png. Content-type MUST
// sniff image/* before decoding (servers serve HTML error pages with 200
// — the grok.com 404-body trap, verified 2026-09-16). Bytes capped at
// WebCustomSite.faviconMaxBytes; decoded image downscaled to 52px via the
// shared ChatAttachmentImage.downscaledPNG path (no new image pipeline).

enum WebFaviconFetcher {
    /// Fetches + validates + downscales a favicon for `urlString`.
    /// Returns 52px PNG bytes, or nil (caller falls back to letter tile —
    /// a missing favicon is never an error).
    static func fetch(urlString: String) async -> Data? {
        for candidate in WebCustomSiteURL.faviconCandidates(for: urlString) {
            if let bytes = await fetchCandidate(candidate) { return bytes }
        }
        return nil
    }

    private static func fetchCandidate(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8.0
        request.httpMethod = "GET"
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !data.isEmpty, data.count <= WebCustomSite.faviconMaxBytes * 4 else { return nil }
            let contentType = (response as? HTTPURLResponse)?
                .value(forHTTPHeaderField: "Content-Type")
            guard WebCustomSiteURL.isImageContentType(contentType) else { return nil }
            guard let image = NSImage(data: data) else { return nil }
            // Downscale to 52px (@2x tile); the 26px tile derives at
            // render. Cap enforced again on the output (never store more
            // than the budget even if the source was a large PNG).
            guard let png = ChatAttachmentImage.downscaledPNG(from: image, maxDimension: 52),
                  !png.isEmpty, png.count <= WebCustomSite.faviconMaxBytes else { return nil }
            return png
        } catch {
            return nil
        }
    }
}

// MARK: - WebPreloadDelegate (store-owned warm-window reporter)
//
// Assigned at WKWebView CREATION (pane(for:)), replaced by the
// coordinator on attach. Reports warm-window finishes/failures/crashes to
// the same overlay writes — without it, a load that settles before attach
// leaves .loading stuck forever (the reported stuck-skeleton bug).
// Navigation policy is deliberately ABSENT here (allow everything): the
// coordinator re-points delegates before any user-driven navigation, and
// policing a headless warm could cancel the very entry load.
@MainActor
final class WebPreloadDelegate: NSObject, WKNavigationDelegate {
    private weak var store: WebChatStore?

    init(store: WebChatStore) {
        self.store = store
        super.init()
    }

    /// Finds which retained pane owns `webView` (identity, not URL —
    /// URLs redirect and about:blank has none). Covers built-ins AND
    /// custom sites (both key the same panes map). Delegates to the
    /// store's file-private seam (panes is store-private).
    private func ownerRaw(of webView: WKWebView) -> String? {
        store?.ownerRaw(of: webView)
    }

    /// Owner as a resolved selection: built-in provider, custom site, or
    /// orphan (pane key surviving its site's removal — still clear/failed
    /// by raw so no skeleton sticks, but resolve no selection). Nil when
    /// the view is already evicted/torn down (stale callback — report
    /// nowhere, never crash).
    private func ownerSelection(of webView: WKWebView) -> WebChatOwner? {
        guard let raw = ownerRaw(of: webView),
              let store else { return nil }
        if store.customSites.contains(where: { $0.id == raw }) {
            return .custom(id: raw)
        }
        if let provider = AIProvider(rawValue: raw) {
            return .provider(provider)
        }
        return .orphan(raw: raw)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let selection = ownerSelection(of: webView) else { return }
        WebLog.trace("preload-finish store=\(selection)")
        WebChatLayoutProbe.report(webView, tag: "warm-finish")
        store?.noteLoadFinished(raw: ownerRaw(of: webView))
        switch selection {
        case .provider(let provider):
            store?.setOverlay(.none, for: provider)
        case .custom(let id):
            store?.setOverlay(.none, forCustomID: id)
        case .orphan(let raw):
            store?.setOverlayRaw(.none, raw: raw)
        }
    }

    func webView(_ webView: WKWebView,
                 didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        // Warm-window reporter: same benign filter as the coordinator
        // (the 102 obituary also fires headless — a warm cancelled by an
        // attach-time load must neither paint failed nor unlatch didWarm
        // into a retry loop; the attached coordinator owns the report).
        let ns = error as NSError
        if WebChatPolicy.isBenignInterruption(domain: ns.domain, code: ns.code) { return }
        guard let selection = ownerSelection(of: webView) else { return }
        reportFailure(selection, error: error)
    }

    func webView(_ webView: WKWebView,
                 didFail navigation: WKNavigation!,
                 withError error: Error) {
        // Committed warm failure: benign filter PLUS the finished-document
        // guard (same rule as the coordinator — a finished headless warm
        // torn down by a process swap reports nothing).
        let ns = error as NSError
        if WebChatPolicy.isBenignInterruption(domain: ns.domain, code: ns.code) { return }
        if !webView.isLoading, webView.backForwardList.currentItem != nil { return }
        guard let selection = ownerSelection(of: webView) else { return }
        reportFailure(selection, error: error)
    }

    private func reportFailure(_ selection: WebChatOwner, error: Error) {
        WebLog.trace("preload-fail store=\(selection) code=\((error as NSError).code)")
        let message = WebChatView.friendlyLoadError(error)
        let ns = error as NSError
        let retryable = WebChatPolicy.shouldAutoRetryLoad(domain: ns.domain, code: ns.code)
        switch selection {
        case .provider(let provider):
            store?.reportLoadFailure(raw: provider.rawValue, message: message, retryable: retryable)
        case .custom(let id):
            store?.reportLoadFailure(raw: id, message: message, retryable: retryable)
        case .orphan(let raw):
            store?.reportLoadFailure(raw: raw, message: message, retryable: retryable)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let selection = ownerSelection(of: webView) else { return }
        WebLog.trace("preload-crash store=\(selection)")
        switch selection {
        case .provider(let provider):
            store?.recordCrash(for: provider)
            store?.setOverlay(.crashed(crashes: 1), for: provider)
        case .custom(let id):
            store?.recordCrashCustom(id: id)
            store?.setOverlay(.crashed(crashes: 1), forCustomID: id)
        case .orphan(let raw):
            store?.setOverlayRaw(.crashed(crashes: 1), raw: raw)
        }
    }
}

// MARK: - WebChatLayoutProbe (trace-gated diagnostic)

/// Reports what the PAGE thinks its viewport is, versus the view's own
/// bounds, so the warm-versus-attached layout can be compared in the trace.
///
/// This is the probe that caught the zero-viewport warm bug: every warm pane
/// used to report `frame=0x0 layout=0x0` and reflowed on attach. Kept because
/// it is the only way to see warm geometry at all (WebKit exposes no public
/// "what size did the page lay out at" reading), and it costs nothing when
/// tracing is off: `WebLog.isTracing` is false in release builds, so the
/// guard returns before any JavaScript is evaluated.
@MainActor
enum WebChatLayoutProbe {
    static func report(_ webView: WKWebView, tag: String) {
        guard WebLog.isTracing else { return }
        let frame = "\(Int(webView.frame.width))x\(Int(webView.frame.height))"
        webView.evaluateJavaScript("[document.documentElement.clientWidth, document.documentElement.clientHeight].join('x')") { value, error in
            let layout = (value as? String) ?? "error:\((error as NSError?)?.code ?? -1)"
            WebLog.trace("probe \(tag) frame=\(frame) layout=\(layout) zoom=\(webView.pageZoom)")
        }
    }
}

/// Owner of a WKWebView that fired a delegate callback: a built-in
/// provider, a custom site id, or an orphan pane key (site removed
/// mid-load — still resolved so no skeleton sticks).
enum WebChatOwner {
    case provider(AIProvider)
    case custom(id: String)
    case orphan(raw: String)
}
