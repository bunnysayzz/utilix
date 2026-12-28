import SwiftUI
import WebKit
import ObjectiveC

// MARK: - WebChatView (Web Mode pane: native container, provider web content)
//
// The Web half of the AI pane. Native chrome (provider strip + states),
// provider site underneath. Design contract:
//
// - Sizing: fills the AI pane (inherits 700x520 + PalettePrefs.width via
//   the maxWidth/maxHeight container). The WKWebView autoresizes with the
//   container (NSViewRepresentable, no JS bridge, Retina-correct).
// - Lifecycle: WebChatStore owns pool/panes/LRU; this view only ATTACHES
//   the selected provider's retained view (detach != reload). Load fires
//   once per provider per lifetime; show/hide/focus/resize/Settings/pager
//   NEVER reload. First-paint white flash: native canvas behind + alpha
//   0 -> 1 on didFinish (first load only).
// - States (honest, one primary each): loading (spinner) / live / crashed
//   (Reload + Open in browser) / failed-offline (Retry + Open in browser).
//   No dead controls, no print-only callbacks.
// - Uploads: runOpenPanelWith -> NSOpenPanel sheet on the palette panel
//   inside the existing modal bracket (beginModal/endModal), so resign-key
//   can't kill the palette mid-picker. No SwiftUI onDrop here: Finder
//   drags land on the sites' own HTML5 drop targets.
// - Navigation policy: provider + auth hosts in-view; everything foreign
//   opens externally via NSWorkspace (same rule as chat markdown links).
//   target=_blank auth popups stay in-view, foreign popups go external.
// - Crash isolation: out-of-process rendering; a dead WebContent blanks
//   only this pane. Manual recovery only (no auto-loop, no timers);
//   >3 crashes/5min offers Open-in-browser only.

struct WebChatView: View {
    @ObservedObject var store: WebChatStore
    var provider: AIProvider
    /// Selected custom site id (nil = built-in provider above). Carried
    /// alongside `provider` (which stays a valid built-in fallback so
    /// every existing call site keeps working unchanged).
    var customID: String? = nil

    var body: some View {
        // Reading overlayEpoch subscribes this view to overlay changes:
        // the panes dict is not @Published, so without this token the
        // loading/crashed/failed cards would never appear.
        // customSites is @Published (add/remove re-renders the rail).
        let _ = store.overlayEpoch
        let _ = store.customSites.count
        // Active selection: custom id wins when it still resolves,
        // otherwise the built-in provider prop (fall-forward already ran
        // in the store, so a stale customID can only mean removal).
        let activeCustom: WebCustomSite? = customID.flatMap { id in
            store.customSites.first { $0.id == id }
        }
        return HStack(spacing: 0) {
            // Left icon rail (44px, collapsible): built-ins first, then
            // custom sites, then rail actions (refresh, collapse). One tap
            // switches, no reload of siblings. Collapsed state persists.
            if !store.sidebarCollapsed {
                providerRail(activeCustomID: activeCustom?.id)
                Divider().background(UXColors.border)
            }
            // Web area: exact-size container (no resize jump) + retained
            // view attach + terminal overlays. Width-adaptive zoom rides
            // the same geometry pass (no extra layout, no reload):
            // panel-width pref or rail collapse changes contentWidth ->
            // applyZoomRaw re-snaps pageZoom live.
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    WebPaneRepresentable(store: store, provider: provider, customID: activeCustom?.id)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .id(activeCustom?.id ?? provider.rawValue)
                        .onChange(of: geo.size.width) { newWidth in
                            store.applyZoomRaw(activeCustom?.id ?? provider.rawValue,
                                               contentWidth: newWidth)
                        }
                    overlayView(activeCustom: activeCustom)
                    // Collapsed-rail expand affordance: floating ghost
                    // chevron, top-left of the web area (never covers the
                    // site's own controls for long — one tap restores).
                    if store.sidebarCollapsed {
                        UXGhostIconButton(
                            icon: "chevron.right",
                            size: 11,
                            help: "Show provider sidebar",
                            accessibilityLabel: "Show web chat provider sidebar"
                        ) {
                            store.setSidebarCollapsed(false)
                        }
                        .padding(6)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(UXColors.canvas)
        .onAppear { store.loadCustomSitesIfNeeded() }
    }

    // MARK: - Provider rail (icon-only sidebar, collapsible)

    /// 44px left rail mirroring the API history sidebar pattern: built-in
    /// brand tiles, then custom favicon tiles, then rail actions
    /// (refresh, collapse). Tooltip + VO carry names.
    private func providerRail(activeCustomID: String?) -> some View {
        VStack(spacing: UXSpacing.xs) {
            ForEach(store.visibleProviders) { item in
                webStripTile(item, selected: activeCustomID == nil && item == provider)
            }
            ForEach(store.visibleCustomSites()) { site in
                webCustomTile(site, selected: activeCustomID == site.id)
            }
            Spacer(minLength: 0)
            // Rail refresh: manual reload of the ACTIVE pane (built-in or
            // custom) — the always-available escape hatch for any stuck
            // state, independent of overlays.
            UXGhostIconButton(
                icon: "arrow.clockwise",
                size: 11,
                help: "Reload this page",
                accessibilityLabel: "Reload the current web chat page"
            ) {
                store.reloadActive()
            }
            UXGhostIconButton(
                icon: "chevron.left",
                size: 11,
                help: "Hide provider sidebar",
                accessibilityLabel: "Hide web chat provider sidebar"
            ) {
                store.setSidebarCollapsed(true)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .frame(width: 44)
        .accessibilityLabel("Web chat providers")
    }

    private func webStripTile(_ item: AIProvider, selected: Bool) -> some View {
        let tile: CGFloat = 26
        return Button {
            store.selectWeb(item)
        } label: {
            // Monochrome chrome (see webProviderChip): selection = ember
            // ring + wash; unselected = quiet glass, never a brand wash.
            RoundedRectangle(cornerRadius: UXRadius.sm)
                .fill(selected ? UXColors.emberSoft : UXColors.glassFill)
                .frame(width: tile, height: tile)
                .overlay(
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .strokeBorder(selected ? UXColors.ember : Color.secondary.opacity(0.25),
                                      lineWidth: selected ? 1.5 : 1)
                )
                .overlay {
                    WebTileImage(provider: item)
                        .frame(width: 16, height: 16)
                }
        }
        .buttonStyle(.plain)
        .help(item.displayName)
        .accessibilityLabel("\(item.displayName) web chat")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// Custom-site rail tile: favicon bytes or letter tile, ember ring
    /// when active. Same 26px cell + tooltip/VO discipline as built-ins.
    private func webCustomTile(_ site: WebCustomSite, selected: Bool) -> some View {
        let tile: CGFloat = 26
        return Button {
            store.selectCustom(id: site.id)
        } label: {
            RoundedRectangle(cornerRadius: UXRadius.sm)
                .fill(selected ? UXColors.emberSoft : UXColors.glassFill)
                .frame(width: tile, height: tile)
                .overlay(
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .strokeBorder(selected ? UXColors.ember : Color.secondary.opacity(0.25),
                                      lineWidth: selected ? 1.5 : 1)
                )
                .overlay {
                    WebCustomTileImage(site: site)
                        .frame(width: 16, height: 16)
                }
        }
        .buttonStyle(.plain)
        .help("\(site.label) (\(site.url))")
        .accessibilityLabel("\(site.label) website")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: - Terminal overlays (native, one primary per state)

    /// Overlay inputs: raw pane key + display name + entry URL, resolved
    /// ONCE by the caller (built-in provider or custom site). The bodies
    /// below are selection-agnostic — one code path, no drift.
    /// `download` is the store's transient download card state (done-card
    /// + Share rides ALONGSIDE any terminal overlay — a finished download
    /// must not be hidden behind a stale card, nor hide one).
    private struct OverlayTarget {
        var raw: String
        var displayName: String
        var entryURL: URL?
        var tile: AnyView
        var download: WebChatStore.WebDownloadState
    }

    private func overlayTarget(activeCustom: WebCustomSite?) -> OverlayTarget {
        if let site = activeCustom {
            return OverlayTarget(raw: site.id, displayName: site.label,
                                 entryURL: URL(string: site.url),
                                 tile: AnyView(WebCustomTileImage(site: site)),
                                 download: store.downloadState)
        }
        return OverlayTarget(raw: provider.rawValue, displayName: provider.displayName,
                             entryURL: provider.webChatURL,
                             tile: AnyView(WebTileImage(provider: provider)),
                             download: store.downloadState)
    }

    @ViewBuilder
    private func overlayView(activeCustom: WebCustomSite?) -> some View {
        let target = overlayTarget(activeCustom: activeCustom)
        // Raw-keyed read (both kinds share the panes map; the provider
        // variant would miss custom overlays — the stuck-skeleton twin).
        let overlay = store.overlayRaw(target.raw)
        ZStack(alignment: .bottom) {
            switch overlay {
            case .none:
                EmptyView()
            case .loading:
                loadingSkeleton(target: target, attempt: nil)
            case .retrying(let attempt):
                // A first load that failed is re-issued automatically. The
                // same skeleton, saying which attempt this is: identical
                // spinner for a retry and a first try is how a stalled pane
                // reads as frozen.
                loadingSkeleton(target: target, attempt: attempt)
            case .crashed:
                terminalCard(
                    icon: "exclamationmark.triangle.fill",
                    title: "\(target.displayName) ran into a problem",
                    subtitle: "The web page stopped responding. Your login is kept — reload to continue where you left off.",
                    primaryLabel: store.shouldOfferReloadRaw(target.raw) ? "Reload" : nil,
                    primaryAction: { store.reloadRaw(target.raw, url: target.entryURL) },
                    entryURL: target.entryURL,
                    displayName: target.displayName
                )
            case .failed(let message):
                terminalCard(
                    icon: "wifi.slash",
                    title: "Couldn't load \(target.displayName)",
                    subtitle: message,
                    primaryLabel: "Retry",
                    primaryAction: { store.reloadRaw(target.raw, url: target.entryURL) },
                    entryURL: target.entryURL,
                    displayName: target.displayName
                )
            }
            // Download card floats above (bottom-anchored, never covers the
            // terminal card's primary buttons: bottom padding + compact).
            downloadCard(state: target.download)
        }
    }

    /// Native skeleton while the entry load is in flight: tile + spinner on
    /// canvas (never a white box). Cleared on didFinish; failures replace it
    /// (never stacked). `attempt` names an automatic retry so the wait is
    /// explained instead of looking like a hang.
    @ViewBuilder
    private func loadingSkeleton(target: OverlayTarget, attempt: Int?) -> some View {
        let retries = WebChatPolicy.maxAutoRetries()
        VStack(spacing: UXSpacing.sm) {
            Spacer()
            target.tile
                .frame(width: 32, height: 32)
                .opacity(0.85)
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Loading \(target.displayName)")
            Text(attempt == nil
                 ? "Loading \(target.displayName)…"
                 : "Retrying \(target.displayName) (\(attempt ?? 1) of \(retries))…")
                .font(UXFont.caption())
                .foregroundColor(UXColors.textSecondary)
            if attempt != nil {
                Text("The first attempt did not answer in time. Nothing to do; this is automatic.")
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 260)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(UXColors.canvas)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(attempt == nil
                            ? "Loading \(target.displayName)"
                            : "Retrying \(target.displayName), attempt \(attempt ?? 1) of \(retries)")
    }

    /// Transient download card (bottom toast): preparing spinner / done
    /// (filename + Reveal + Share) / failed (reason + dismiss). One
    /// primary per state (Reveal on done, Dismiss on failed), Share as the
    /// quiet secondary — same banner discipline as UndoDeleteBanner.
    /// ShareLink with the file URL = the native picker (macOS 13-safe, no
    /// custom sheet, same pattern as the compressor rows).
    @ViewBuilder
    private func downloadCard(state: WebChatStore.WebDownloadState) -> some View {
        switch state {
        case .none:
            EmptyView()
        case .preparing(let filename):
            HStack(spacing: UXSpacing.xs) {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Saving download")
                Text(filename)
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, UXSpacing.md)
            .padding(.vertical, UXSpacing.xs + 2)
            .background(
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .fill(UXColors.surfaceOverlay)
            )
            .overlay(
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .strokeBorder(UXColors.border, lineWidth: 1)
            )
            .padding(.horizontal, UXSpacing.lg)
            .padding(.bottom, UXSpacing.md)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Saving download: \(filename)")
        case .done(let filename, let fileURL):
            HStack(spacing: UXSpacing.xs) {
                Image(systemName: "checkmark.circle.fill")
                    .font(UXFont.body())
                    .foregroundColor(UXColors.accentSuccess)
                    .accessibilityHidden(true)
                Text(filename)
                    .font(UXType.label(1))
                    .foregroundColor(UXColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                Button("Reveal") {
                    NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                }
                .buttonStyle(UXPrimaryButtonStyle())
                .font(UXType.caption(1).weight(.medium))
                .fixedSize(horizontal: true, vertical: false)
                .help("Show in Finder")
                .accessibilityLabel("Reveal \(filename) in Finder")
                ShareLink(item: fileURL, preview: SharePreview(filename)) {
                    Image(systemName: "square.and.arrow.up")
                        .font(UXFont.paneBody())
                        .foregroundColor(UXColors.textSecondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Share \(filename)")
                .accessibilityLabel("Share \(filename)")
                Button {
                    store.clearDownloadState()
                } label: {
                    Image(systemName: "xmark")
                        .font(UXFont.microLabel())
                        .foregroundColor(UXColors.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss download card")
            }
            .padding(.horizontal, UXSpacing.md)
            .padding(.vertical, UXSpacing.xs + 2)
            .background(
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .fill(UXColors.surfaceOverlay)
            )
            .overlay(
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .strokeBorder(UXColors.border, lineWidth: 1)
            )
            .padding(.horizontal, UXSpacing.lg)
            .padding(.bottom, UXSpacing.md)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Download saved: \(filename)")
        case .failed(let message):
            HStack(spacing: UXSpacing.xs) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(UXFont.body())
                    .foregroundColor(UXColors.accentDanger)
                    .accessibilityHidden(true)
                Text(message)
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textSecondary)
                    .lineLimit(2)
                    .layoutPriority(1)
                Button("Dismiss") { store.clearDownloadState() }
                    .buttonStyle(UXSecondaryButtonStyle())
                    .font(UXType.caption(1).weight(.medium))
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("Dismiss download error")
            }
            .padding(.horizontal, UXSpacing.md)
            .padding(.vertical, UXSpacing.xs + 2)
            .background(
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .fill(UXColors.accentDanger.opacity(0.1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .strokeBorder(UXColors.accentDanger.opacity(0.3), lineWidth: 1)
            )
            .padding(.horizontal, UXSpacing.lg)
            .padding(.bottom, UXSpacing.md)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Download failed: \(message)")
        }
    }

    /// Native recovery card: reason + manual Reload/Retry (white-pill
    /// primary) + "Open in browser" fallback. No auto-reload, no timers.
    private func terminalCard(icon: String, title: String, subtitle: String,
                              primaryLabel: String?, primaryAction: @escaping () -> Void,
                              entryURL: URL?, displayName: String) -> some View {
        VStack(spacing: UXSpacing.sm) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 22, weight: .medium))
                .foregroundColor(UXColors.accentWarning)
            Text(title)
                .font(UXFont.title())
                .foregroundColor(UXColors.textPrimary)
            Text(subtitle)
                .font(UXFont.caption())
                .foregroundColor(UXColors.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            HStack(spacing: UXSpacing.sm) {
                if let primaryLabel {
                    Button(primaryLabel, action: primaryAction)
                        .buttonStyle(UXPrimaryButtonStyle())
                        .accessibilityLabel("\(primaryLabel) \(displayName)")
                }
                if let url = entryURL {
                    Button("Open in browser") { NSWorkspace.shared.open(url) }
                        .buttonStyle(UXSecondaryButtonStyle())
                        .accessibilityLabel("Open \(displayName) in browser")
                }
            }
            .padding(.top, UXSpacing.xs)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Opaque under Reduce Transparency (the wash exists to soften the
        // webview edge over chrome, never as a readability layer).
        .background(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                    ? UXColors.canvas : UXColors.canvas.opacity(0.97))
    }
}

// MARK: - Brand tile image (production loader)

/// 16px brand tile: NSImage(named:) first (app bundle, like UtilixMenuBar),
/// SPM resource-bundle file fallback, first-letter tile last (never empty).
struct WebTileImage: View {
    var provider: AIProvider

    var body: some View {
        Group {
            if let nsImage = WebTileImageLoader.image(for: provider) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Text(String(provider.displayName.prefix(1)))
                    .font(UXFont.paneEmphasis())
                    .foregroundColor(UXColors.textSecondary)
            }
        }
    }
}

/// Custom-site tile: favicon bytes (52px PNG from customsites.sqlite),
/// letter tile fallback (never empty, never a broken image).
struct WebCustomTileImage: View {
    var site: WebCustomSite

    var body: some View {
        Group {
            if let blob = site.iconBlob, let nsImage = NSImage(data: blob) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Text(String(site.label.prefix(1)).uppercased())
                    .font(UXFont.paneEmphasis())
                    .foregroundColor(UXColors.textSecondary)
            }
        }
    }
}

enum WebTileImageLoader {
    static func image(for provider: AIProvider) -> NSImage? {
        guard let asset = provider.webIconAssetName else { return nil }
        if let named = NSImage(named: asset) { return named }
        // SPM resource-bundle fallback (dev/test hosts, install.sh layout).
        if let url = WebChatTiles.resourceBundleURL() {
            for name in ["\(asset)@2x.png", "\(asset).png"] {
                let file = url.appendingPathComponent("Contents/Resources/\(name)")
                    .path
                // Note: bundle layout is <bundle>/<file> at top level for
                // .process resources (verified in .build output), so also
                // try the direct path.
                let direct = url.appendingPathComponent(name).path
                if let img = NSImage(contentsOfFile: file) { return img }
                if let img = NSImage(contentsOfFile: direct) { return img }
            }
        }
        return nil
    }
}

// MARK: - NSViewRepresentable host (attach retained view, delegates, policy)

/// Attaches the store's retained WKWebView for the selection (built-in
/// provider or custom site id — exactly one is active). Delegates live on
/// the Coordinator (retained by SwiftUI for the representable's
/// lifetime); the WKWebView itself is store-owned (survives rebuilds +
/// detach). Raw-keyed throughout: provider raws and site ids share the
/// store's panes map, so one attach path serves both (no drift).
struct WebPaneRepresentable: NSViewRepresentable {
    @ObservedObject var store: WebChatStore
    var provider: AIProvider
    /// Active custom site id (nil = built-in `provider` above).
    var customID: String? = nil

    /// Raw pane key for the current selection (both kinds).
    private var selectionRaw: String {
        customID ?? provider.rawValue
    }

    /// Allowed hosts for the current selection: built-in allowlist, or
    /// [entry host] + SSO pair for custom sites (derived, not stored).
    private var selectionHosts: [String] {
        if let customID,
           let site = store.customSites.first(where: { $0.id == customID }),
           let host = URL(string: site.url)?.host, !host.isEmpty {
            return [host, "accounts.google.com", "appleid.apple.com"]
        }
        return provider.webAllowedHosts
    }

    /// Entry URL for the current selection (reload/Retry target).
    private var selectionURL: URL? {
        if let customID,
           let site = store.customSites.first(where: { $0.id == customID }) {
            return URL(string: site.url)
        }
        return provider.webChatURL
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, provider: provider, customID: customID)
    }

    func makeNSView(context: Context) -> NSView {
        // HoverContainer (not a bare NSView): a transparent ActiveAlways
        // tracking area on the pane container keeps mouse-move/enter/exit
        // flowing to the WKWebView while the nonactivating palette panel
        // is not key — without it CSS :hover + native tooltips + pointer
        // cursors starve whenever the panel loses key, which reads as
        // flicker on controls like the ChatGPT composer "+" (hover state
        // flapping as key focus flaps). Follows the thuki#234
        // hover-activate pattern (public AppKit only, never activates the
        // app, never steals focus): mouseEntered promotes the PANEL to
        // key (key window ≠ app activation — no Space pull, no focus
        // steal, the panel is already frontmost), mouseExited stands
        // down. The tracker draws nothing and owns no cursor rects: the
        // single WKWebView in the container remains the only cursor
        // driver (overlapping webviews must not BOTH drive the cursor —
        // the wry#1763 lesson; ours is the only webview here).
        let container = WebHoverContainer()
        context.coordinator.attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        // Selection switch (provider OR custom id): re-attach (detach !=
        // reload, sibling state intact). Same-selection updates are no-ops
        // (never reload, never re-point delegates — re-pointing restarts
        // WebKit's tooltip manager mid-hover, the ChatGPT "+" flicker).
        context.coordinator.provider = provider
        context.coordinator.customID = customID
        context.coordinator.attach(to: container)
    }

    static func dismantleNSView(_ container: NSView, coordinator: Coordinator) {
        // Detach only (the store retains the view for instant switch-back).
        // Coordinator teardown: drop delegates' back-references.
        coordinator.detach()
    }

    // MARK: - Coordinator (navigation + UI delegates, crash mapping)

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WebChatBlobTarget, WebChatContextMenuRepair {
        /// The raw pane key CURRENTLY attached (nil = none). Distinct from
        /// the SwiftUI selection (provider prop + customID prop): on a rail
        /// tap the props change first and updateNSView re-attaches;
        /// comparing against the attached key (not the props) is what
        /// makes switches actually swap views.
        private var attachedRaw: String?
        var provider: AIProvider
        var customID: String?
        private weak var store: WebChatStore?
        private weak var container: NSView?
        private var attachedView: WKWebView?
        /// Bridge forwarders for the CURRENTLY attached pane + live popup
        /// (pointed at self on attach, cleared on detach — the configs own
        /// them, we only borrow the target slot).
        private var paneBlobForwarder: WebChatBlobForwarder?
        private var popupBlobForwarder: WebChatBlobForwarder?
        /// First-paint fade: alpha 0 until didFinish on the first load.
        /// Per raw key (an evicted + recreated pane fades again; a
        /// re-attached live view never does).
        private var paintedRaws: Set<String> = []

        /// Last right-click the page reported (WebChatContextMenuPolicy
        /// listener). Replaced by every post — including one that describes
        /// nothing, so a right-click the page answered can never leave the
        /// PREVIOUS object armed. Known limit: a frame that refuses injected
        /// scripts posts nothing at all, and there the kept hit is the last
        /// one that did arrive (the click-time pull below reads the main frame
        /// and its freshness check covers every frame we can reach).
        private var lastContextMenuHit: WebChatContextMenuPolicy.Hit?

        /// The web view that opened the menu being handled (pane or auth
        /// popup): a blob download must be fetched by the document that
        /// minted it.
        private weak var lastContextMenuView: WebChatWebView?

        /// What a context-menu download carries from the menu click to its
        /// destination decision: the name resolved from the clicked object
        /// (the decision has the response, not the element).
        private struct ContextMenuDownload {
            var baseName: String?
        }

        /// Context-menu downloads the engine acknowledged, keyed by the
        /// download OBJECT: the destination decision that gets forced into
        /// ~/Downloads belongs to exactly this download, so a website download
        /// button clicked in between keeps its own save panel.
        private var contextMenuDownloads: [ObjectIdentifier: ContextMenuDownload] = [:]

        /// A start the engine has not acknowledged yet: armed before
        /// startDownload, cleared by its completion (the only "it started"
        /// signal), so a start that produces no download at all still ends in
        /// an honest message instead of a spinner that never stops. The nonce
        /// keeps a superseded watchdog from touching a newer start's state.
        private var contextMenuStart: (nonce: Int, download: ContextMenuDownload)?
        private var contextMenuStartNonce = 0

        init(store: WebChatStore, provider: AIProvider, customID: String? = nil) {
            self.store = store
            self.provider = provider
            self.customID = customID
        }

    /// Raw pane key for the current selection (both kinds).
    private var selectionRaw: String { customID ?? provider.rawValue }

        /// Allowed hosts for the current selection (built-in allowlist or
        /// custom [host]+SSO — same derivation as the representable).
        private var selectionHosts: [String] {
            if let customID, let store,
               let site = store.customSites.first(where: { $0.id == customID }),
               let host = URL(string: site.url)?.host, !host.isEmpty {
                return [host, "accounts.google.com", "appleid.apple.com"]
            }
            return provider.webAllowedHosts
        }

        /// Attach the store's retained view for the CURRENT selection to
        /// `container`. Idempotent per selection (same view re-attached is
        /// a no-op, never a reload); a changed selection detaches the old
        /// view first (detach != reload, sibling state intact).
        func attach(to container: NSView) {
            guard let store else { return }
            let raw = selectionRaw
            // Same selection, same view, still in this container: FULL
            // no-op (never reload AND never re-point delegates).
            // Re-pointing navigationDelegate/uiDelegate restarts WebKit's
            // tooltip/hover manager mid-hover — the ChatGPT "+" flicker
            // (WebKit changeset 291287: tooltip tracking is
            // enter/exit-event driven; re-delegating re-arms it and the
            // in-flight hover state flaps). Delegates are already self
            // from the attach that seated this view; nothing to repair.
            if attachedRaw == raw,
               let attachedView,
               attachedView.superview === container,
               store.paneView(forRaw: raw) === attachedView {
                return
            }
            detach()
            // Snapshot load-once state BEFORE pane creation (which flips
            // hasLoaded): only a genuinely first load fades.
            let firstLoad = !store.hasLoadedRaw(raw)
            guard let view = store.ensurePane(raw: raw) else { return }
            // Re-point delegates to the coordinator (policy/uploads need
            // it). The store-owned preload delegate owned the warm window
            // and reported identically; from here this coordinator is the
            // single reporter. Reconcile AFTER re-pointing: a warm that
            // finished pre-attach leaves .loading with nothing in flight.
            view.navigationDelegate = self
            view.uiDelegate = self
            // Context-menu hook: the pane repairs WebKit's dead download
            // items while it is the attached view, and stops owning them on
            // detach (a detached pane's menu belongs to nobody).
            (view as? WebChatWebView)?.contextMenuRepair = self
            // Point this pane's bridge forwarder at self (weak): blob posts
            // from THIS document reach handleBlobMessageBody with live
            // claims. Re-install is idempotent (remove-then-add inside
            // install) and returns the live forwarder — there is no
            // public accessor for the registered handler object, so
            // re-install + keep is the only handle. One call per attach;
            // detach() nils the target so a detached pane's late posts
            // die instead of routing into the next selection.
            paneBlobForwarder = Self.forwarder(on: view.configuration.userContentController)
            paneBlobForwarder?.target = self
            store.reconcileAfterAttachRaw(raw)
            view.translatesAutoresizingMaskIntoConstraints = false
            // First-paint fade (first load only): native canvas behind,
            // alpha animates on didFinish. Repeat attaches stay opaque.
            if firstLoad, !paintedRaws.contains(raw) {
                view.alphaValue = 0
            }
            // Seed the frame when the container is already sized (re-attach
            // after a layout pass): the pane is born at the default width,
            // so a seeded frame keeps the first paint on the layout the
            // page already rendered at — and the width-adaptive zoom is
            // aligned to the width actually shown. A fresh representable
            // container is still .zero here; the constraints below size
            // both, and the warm size already matches, so nothing reflows.
            if container.bounds.width > 1 {
                view.frame = container.bounds
                store.applyZoomRaw(raw, contentWidth: container.bounds.width)
            }
            container.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                view.topAnchor.constraint(equalTo: container.topAnchor),
                view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            self.container = container
            self.attachedView = view
            self.attachedRaw = raw
            WebChatLayoutProbe.report(view, tag: "attach raw=\(raw)")
        }

        func detach() {
            closeAuthPopup()
            paneBlobForwarder?.target = nil
            paneBlobForwarder = nil
            (attachedView as? WebChatWebView)?.contextMenuRepair = nil
            attachedView?.navigationDelegate = nil
            attachedView?.uiDelegate = nil
            attachedView?.removeFromSuperview()
            attachedView = nil
            attachedRaw = nil
            container = nil
        }

        /// Forwarder lookup on a controller: there is no public accessor
        /// for the registered handler object, so re-install (idempotent —
        /// install removes-then-adds) and keep the returned forwarder.
        /// Called on attach only (never per navigation): one add per pane
        /// lifetime plus one per re-attach, both harmless.
        private static func forwarder(on controller: WKUserContentController) -> WebChatBlobForwarder {
            WebChatBlobBridge.install(on: controller)
        }

        // MARK: Navigation policy (frames first, allowlist second, no JS)

        /// Shared action router for BOTH decidePolicyFor variants. WebKit
        /// calls the preferences variant when implemented (plain is the
        /// fallback) — routing in exactly one place keeps verdict /
        /// allowlist / Safari-eject behavior identical no matter which
        /// variant WebKit dispatches (a bare `.allow` fallthrough in one
        /// variant would silently bypass the login/auth policy).
        /// `consultEngineDownload` is true only in the preferences
        /// variant (shouldPerformDownload's home, hermes-swift-mac#66).
        private enum ActionOutcome {
            case blobBridge(urlString: String)
            case engineDownload
            case allow
            case cancelExternal(url: URL)
            case cancel
        }

        private func routeAction(url: URL?, targetIsNil: Bool, isMain: Bool,
                                 navTypeRaw: Int?, shouldDownload: Bool) -> ActionOutcome {
            // SCHEME FIRST (WebChatDownloadPolicy.routeForActionScheme):
            // blob:/data: navigations are provider downloads (ChatGPT
            // image/export, Claude artifacts) — WebKit cannot fetch them
            // natively, and the old http-only gate cancelled them SILENTLY
            // ("nothing happens"). Cancel into the in-page bridge instead
            // (fetch → FileReader → messageHandler → staging → save panel).
            // Never let a blob:/data: URL reach the verdict/external path:
            // opening one in Safari is a garbage tab, not a download.
            guard let url else { return .cancel }
            switch WebChatDownloadPolicy.routeForActionScheme(url.scheme?.lowercased()) {
            case .blobBridge:
                return .blobBridge(urlString: url.absoluteString)
            case .external, .navigationPolicy:
                break // non-http(s): hand-off below; http(s): verdict below
            }
            if shouldDownload { return .engineDownload }
            // Frame routing BEFORE scheme/host (see WebChatPolicy.verdict):
            // provider iframes (hCaptcha checkbox/challenge, CDN,
            // about:blank) must load in-view — policing them by host pops
            // tabs in the external browser and breaks logins. New windows
            // defer to createWebViewWith (routes once, no double-open).
            // Initiator matters on foreign main frames: a real CLICK
            // (.linkActivated) escapes to Safari, but a SERVER-driven
            // bounce (redirect/form-POST/back-forward — the login shape)
            // stays in-pane so auth completes in our session (ejecting
            // mid-login writes cookies to Safari's jar; the pane stays
            // logged out). Sources: turbo-ios#134 (linkActivated vs
            // formSubmitted split), goofy/SafariLoginController (allow
            // the auth graph, eject only clicks).
            let host = url.host?.lowercased() ?? ""
            let verdict = WebChatPolicy.verdict(isMainFrame: isMain, targetIsNil: targetIsNil,
                                                host: host, allowedHosts: selectionHosts,
                                                navigationTypeRaw: navTypeRaw)
            WebLog.trace("policy raw=\(selectionRaw) main=\(isMain) nilTarget=\(targetIsNil) navType=\(navTypeRaw.map(String.init) ?? "(nil)") host=\(host.isEmpty ? "(empty)" : host) -> \(verdict)")
            switch verdict {
            case .allow where !targetIsNil && !isMain:
                return .allow
            case .deferToPopup:
                // Allow into createWebViewWith, which applies the host
                // allowlist exactly once (the popup loads nowhere until
                // that method routes it).
                return .allow
            case .allowRedirect:
                // Server-driven foreign bounce (login redirect chain):
                // stay in-pane. The chain resolves back to an allowed
                // host (verified per provider); each hop re-polices.
                return .allow
            case .allow, .external:
                break // Main frame: fall through to scheme + host policy.
            }
            guard let scheme = url.scheme?.lowercased() else { return .cancel }
            // Non-http(s) (mailto:, tel:, app schemes): hand off, never
            // trap. Matches the chat markdown policy (http/https/mailto
            // links, file:// + utilix:// render inert).
            guard scheme == "http" || scheme == "https" else {
                if scheme == "mailto" { return .cancelExternal(url: url) }
                return .cancel
            }
            let mainHost = url.host?.lowercased() ?? ""
            let inView = WebChatPolicy.shouldLoadInView(host: mainHost, allowedHosts: selectionHosts)
            WebLog.trace("policy-main raw=\(selectionRaw) host=\(mainHost.isEmpty ? "(empty)" : mainHost) -> \(inView ? "allow" : "external")")
            if inView { return .allow }
            // Foreign main frame (user CLICKED a docs/share/foreign-OAuth
            // link): open externally. Overlay discipline: only paint the
            // "Opened in your browser" notice when the pane is still in
            // .loading (an entry load that escaped — per the probe this
            // never happens, belt only). When the pane is LIVE (.none),
            // the click leaves a rendered document underneath — painting
            // any card over it (the xAI-screenshot shape) is wrong, so
            // report nothing and let the live page stand.
            return .cancelExternal(url: url)
        }

        /// Side effects for .cancelExternal (shared by both variants so a
        /// Safari eject reports identically however dispatched).
        private func openExternally(_ url: URL) {
            NSWorkspace.shared.open(url)
            if store?.overlayRaw(selectionRaw) == .loading {
                let ownerName = store?.customSites.first(where: { $0.id == customID })?.label ?? provider.displayName
                store?.setOverlayRaw(.failed(message: "Opened in your browser — this page lives outside \(ownerName)."), raw: selectionRaw)
            }
        }

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let action = navigationAction
            let outcome = routeAction(url: action.request.url,
                                      targetIsNil: action.targetFrame == nil,
                                      isMain: action.targetFrame?.isMainFrame ?? false,
                                      navTypeRaw: action.navigationType.rawValue,
                                      shouldDownload: false)
            switch outcome {
            case .blobBridge(let urlString):
                startBlobDownload(urlString: urlString, in: webView)
                decisionHandler(.cancel)
            case .engineDownload:
                // Unreachable here (consultEngineDownload=false) — belt.
                decisionHandler(.download)
            case .allow:
                decisionHandler(.allow)
            case .cancelExternal(let url):
                openExternally(url)
                decisionHandler(.cancel)
            case .cancel:
                decisionHandler(.cancel)
            }
        }

        /// shouldPerformDownload twin (hermes-swift-mac#66 full shape): a
        /// plain http(s) navigation the engine flags as a download must
        /// become a WKDownload, never render inline. Routes through the
        /// SHARED routeAction above (consultEngineDownload=true) so the
        /// blob bridge, verdict, allowlist, and Safari-eject behavior are
        /// identical to the plain variant — WebKit dispatches here when
        /// implemented, and a divergent fallthrough would bypass policy.
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     preferences: WKWebpagePreferences,
                     decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
            let action = navigationAction
            let outcome = routeAction(url: action.request.url,
                                      targetIsNil: action.targetFrame == nil,
                                      isMain: action.targetFrame?.isMainFrame ?? false,
                                      navTypeRaw: action.navigationType.rawValue,
                                      shouldDownload: action.shouldPerformDownload)
            switch outcome {
            case .blobBridge(let urlString):
                WebLog.trace("policy-pref raw=\(selectionRaw) -> blobBridge")
                startBlobDownload(urlString: urlString, in: webView)
                decisionHandler(.cancel, preferences)
            case .engineDownload:
                WebLog.trace("policy-pref raw=\(selectionRaw) -> download (engine-flagged)")
                decisionHandler(.download, preferences)
            case .allow:
                decisionHandler(.allow, preferences)
            case .cancelExternal(let url):
                openExternally(url)
                decisionHandler(.cancel, preferences)
            case .cancel:
                decisionHandler(.cancel, preferences)
            }
        }

        /// WKDownload twin for ACTION-initiated downloads (without this,
        /// only response-side didBecome sets the delegate and action-side
        /// downloads orphan — no destination panel, silent death).
        func webView(_ webView: WKWebView,
                     navigationAction: WKNavigationAction,
                     didBecome download: WKDownload) {
            WebLog.trace("download-action raw=\(ownerRaw(for: webView))")
            store?.reportDownloadPreparing(filename: "Fetching download…")
            download.delegate = self
        }
        /// target=_blank auth flows and window.open() popups whose host is
        /// in the auth graph load in a REAL popup webview built with the
        /// PASSED configuration (shares cookies/storage with the pane —
        /// mandatory: a fresh config would orphan the session and the
        /// login would complete nowhere). window.opener works because this
        /// is a genuine WebKit popup (returned, not nil). Foreign non-auth
        /// popups keep the old external+nil path. webViewDidClose tears
        /// down (remove + release, no leak). Sources: onmyway133
        /// WKWebView popup guide (passed-config sharing), SO 78758812 /
        /// 79442054 (nil-return breaks window.opener.postMessage).
        /// Managed as one popup per coordinator (auth flows are serial;
        /// a second popup replaces the first — no stacking).
        private var authPopupView: WebChatWebView?

        /// target=_blank (SSO popups, checkout): auth-graph hosts open in
        /// the in-pane popup (session-preserving); foreign non-auth hosts
        /// open externally + drop (no orphan view).
        func webView(_ webView: WKWebView,
                     createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard let url = navigationAction.request.url else { return nil }
            let host = url.host?.lowercased() ?? ""
            // about:blank popup scaffold (empty host): allow the shell —
            // the real navigation follows and re-polices. Refusing it
            // opens Safari on a blank URL (garbage tab, broken opener).
            if url.scheme?.lowercased() == "about" || host.isEmpty {
                return makeAuthPopup(with: configuration, loading: nil)
            }
            if WebChatPolicy.shouldLoadInView(host: host, allowedHosts: selectionHosts) {
                return makeAuthPopup(with: configuration, loading: URLRequest(url: url))
            }
            NSWorkspace.shared.open(url)
            return nil
        }

        /// Builds + seats the auth popup (passed config = shared session),
        /// loading `request` when non-nil (nil = blank scaffold; WebKit
        /// drives the follow-up navigation into it). Replaces any live
        /// popup (auth is serial). Delegates to self so the popup's own
        /// navigations re-police identically (per onmyway133: check the
        /// webView param — ownerRaw already routes every callback by
        /// identity, attached-or-stale). Bridge-capable too: a download
        /// click inside a popup bridges the same (forwarder = popup's
        /// own controller, target = self).
        private func makeAuthPopup(with configuration: WKWebViewConfiguration,
                                   loading request: URLRequest?) -> WebChatWebView? {
            guard let container else { return nil }
            closeAuthPopup()
            popupBlobForwarder = WebChatBlobBridge.install(on: configuration.userContentController)
            popupBlobForwarder?.target = self
            let popup = WebChatWebView(frame: container.bounds, configuration: configuration)
            popup.navigationDelegate = self
            popup.uiDelegate = self
            popup.contextMenuRepair = self
            // Same fit as the pane (sheet-fit denominator per provider,
            // current content width): a full-size popup would reintroduce
            // the clipping the pane zoom fixed (Gemini sheet tiles).
            popup.pageZoom = store?.zoomForPopupRaw(selectionRaw, contentWidth: container.bounds.width)
                ?? WebChatPolicy.clampedZoom(WebChatPolicy.fitZoomDefault(for: provider))
            popup.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(popup)
            NSLayoutConstraint.activate([
                popup.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                popup.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                popup.topAnchor.constraint(equalTo: container.topAnchor),
                popup.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            authPopupView = popup
            WebLog.trace("auth-popup raw=\(selectionRaw) url=\(request?.url?.host ?? "blank-scaffold")")
            if let request { popup.load(request) }
            return popup
        }

        /// Popup teardown: detach + release. Called on webViewDidClose
        /// (site-driven close after OAuth postMessage) and before seating
        /// a replacement. The PANE underneath is untouched (its document
        /// + session already carry the login via the shared store).
        /// Bridge target cleared too (a closed popup's posts must die).
        private func closeAuthPopup() {
            popupBlobForwarder?.target = nil
            popupBlobForwarder = nil
            authPopupView?.contextMenuRepair = nil
            authPopupView?.navigationDelegate = nil
            authPopupView?.uiDelegate = nil
            authPopupView?.stopLoading()
            authPopupView?.removeFromSuperview()
            authPopupView = nil
        }

        func webViewDidClose(_ webView: WKWebView) {
            if authPopupView === webView {
                WebLog.trace("auth-popup-closed raw=\(selectionRaw)")
                closeAuthPopup()
            }
        }

        /// Owner raw for a callback view: the attached selection when the
        /// view matches, else the store's identity lookup (evicted/stale —
        /// report by raw so no skeleton sticks, resolve nothing).
        private func ownerRaw(for webView: WKWebView) -> String {
            if let attachedView, attachedView === webView, let attachedRaw {
                return attachedRaw
            }
            return store?.ownerRaw(of: webView) ?? selectionRaw
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // First paint: fade the native canvas out. Latched per raw key
            // (an evicted + recreated pane fades again; a re-attached live
            // view never does). Never re-arms on overlay changes: the fade
            // is a one-shot per pane lifetime, not per finish — repeat
            // finishes (SPA navigations, subframe settles) must not repaint
            // under the cursor (hover/tooltip restart = "+" flicker).
            let raw = ownerRaw(for: webView)
            WebLog.trace("finish raw=\(raw) url=\(webView.url?.host ?? "?")")
            if !paintedRaws.contains(raw) {
                paintedRaws.insert(raw)
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.18
                    webView.animator().alphaValue = 1
                }
            }
            // Painted: the retry budget is over for this pane, and its
            // automatic retries stop (the page is there).
            store?.noteLoadFinished(raw: raw)
            store?.setOverlayRaw(.none, raw: raw)
        }

        func webView(_ webView: WKWebView,
                     didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            // Offline/DNS/TLS: native failed card with manual Retry.
            // Benign interruptions are SILENT (never an error card):
            // -999 (superseded loads: rail switches, our external-routing
            // cancel — switching providers mid-load must not flash), and
            // the 102 "Frame load interrupted" obituary WebKit posts for
            // an interrupted provisional load (external-routing cancel,
            // policy hand-off, download conversion — the page underneath
            // is untouched, there is no dead load to report).
            // A failed warm unlatches the once-gate (next open retries).
            let ns = error as NSError
            if WebChatPolicy.isBenignInterruption(domain: ns.domain, code: ns.code) { return }
            let raw = ownerRaw(for: webView)
            WebLog.trace("fail-prov raw=\(raw) code=\(ns.code) host=\(webView.url?.host ?? "?")")
            // Retry-first for a pane that has never painted (the reported
            // cold-load timeout); the honest card otherwise.
            store?.reportLoadFailure(
                raw: raw,
                message: WebChatView.friendlyLoadError(error),
                retryable: WebChatPolicy.shouldAutoRetryLoad(domain: ns.domain, code: ns.code))
        }

        func webView(_ webView: WKWebView,
                     didFail navigation: WKNavigation!,
                     withError error: Error) {
            // Committed-load failure: same benign filter as provisional
            // (the 102 obituary can surface on either callback), PLUS the
            // finished-document guard — a didFail arriving while the view
            // is NOT loading with a live back/forward item means the frame
            // was torn down around a finished document (process swap, late
            // subresource abort): the page is there, report nothing.
            // Genuine committed failures (offline mid-load, TLS drop) keep
            // their card — webView.isLoading is true for exactly those.
            let ns = error as NSError
            if WebChatPolicy.isBenignInterruption(domain: ns.domain, code: ns.code) { return }
            if !webView.isLoading, webView.backForwardList.currentItem != nil { return }
            let raw = ownerRaw(for: webView)
            WebLog.trace("fail raw=\(raw) code=\(ns.code) host=\(webView.url?.host ?? "?")")
            store?.reportLoadFailure(
                raw: raw,
                message: WebChatView.friendlyLoadError(error),
                retryable: WebChatPolicy.shouldAutoRetryLoad(domain: ns.domain, code: ns.code))
        }

        /// Out-of-process crash: record (external-fallback rule), show the
        /// native crashed card. Manual recovery only — WebKit auto-reloads
        /// only when the delegate does NOT implement this (we do, we own it).
        /// NOTE: the delegate callback carries no reason; the crash COUNT
        /// is informational (overlay copy never claims a specific cause).
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            let raw = ownerRaw(for: webView)
            WebLog.trace("crash raw=\(raw)")
            store?.recordCrashRaw(raw)
            store?.setOverlayRaw(.crashed(crashes: 1), raw: raw)
        }

        // MARK: Uploads (mandatory UI delegate, else inputs silently die)

        /// File upload control (<input type=file>, attach buttons):
        /// native NSOpenPanel as a sheet on the palette panel, inside the
        /// existing modal bracket (beginModal/endModal) so resign-key can't
        /// dismiss the palette mid-picker. Honors the site's multi-select +
        /// directory flags. Cancel -> completionHandler(nil) (correct).
        func webView(_ webView: WKWebView,
                     runOpenPanelWith parameters: WKOpenPanelParameters,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping ([URL]?) -> Void) {
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = parameters.allowsDirectories
            panel.allowsMultipleSelection = parameters.allowsMultipleSelection
            panel.canCreateDirectories = false
            // Sheet on the palette panel when available (modal bracket
            // held); app-modal fallback otherwise (never stranded).
            CommandPaletteController.shared?.beginModal()
            let finish: ([URL]?) -> Void = { urls in
                CommandPaletteController.shared?.endModal()
                completionHandler(urls)
            }
            if let window = webView.window {
                panel.beginSheetModal(for: window) { response in
                    finish(response == .OK ? panel.urls : nil)
                }
            } else {
                let response = panel.runModal()
                finish(response == .OK ? panel.urls : nil)
            }
        }

        /// Download routing (hermes-swift-mac#66 pattern): a navigation
        /// whose response is an attachment (Content-Disposition) or a type
        /// WebKit cannot show (canShowMIMEType == false) must become a
        /// WKDownload, never render raw bytes inline in the pane. Without
        /// this, clicking a generated file (export, image download) paints
        /// binary/garbled content over the chat — the "unwanted loading"
        /// family. 5xx wins over download (a 503 with an attachment header
        /// is a server failure, route to the error card, not a save).
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if let http = navigationResponse.response as? HTTPURLResponse,
               (500...599).contains(http.statusCode) {
                decisionHandler(.cancel)
                let raw = ownerRaw(for: webView)
                WebLog.trace("response-5xx raw=\(raw) status=\(http.statusCode)")
                store?.reportLoadFailure(
                    raw: raw,
                    message: "The provider site hit an error (\(http.statusCode)). Retry in a bit.",
                    retryable: WebChatPolicy.shouldAutoRetryStatus(code: http.statusCode))
                return
            }
            if navigationResponse.canShowMIMEType {
                decisionHandler(.allow)
                return
            }
            WebLog.trace("response-download raw=\(ownerRaw(for: webView)) mime=\(navigationResponse.response.mimeType ?? "?")")
            decisionHandler(.download)
        }

        /// WKDownload handoff: attach a save panel scoped to the palette
        /// window (sheet when windowed, app-modal fallback). Returning nil
        /// on cancel aborts the download (correct — no stranded file).
        /// Save panel runs inside the modal bracket (beginModal/endModal,
        /// mirroring uploads) so resign-key can't kill the palette
        /// mid-picker.
        func webView(_ webView: WKWebView,
                     navigationResponse: WKNavigationResponse,
                     didBecome download: WKDownload) {
            download.delegate = self
        }

        // MARK: - Blob bridge (fetch in-page, save native)

        /// Starts a blob:/data: download: notes the pending claim (drive-by
        /// posts die without one), shows preparing, and evaluates the
        /// bridge fetch in the page's own world (same-origin with the blob —
        /// a native fetch would be cross-origin status 0, the SO 69029847
        /// trap). The posted payload lands in handleBlobMessageBody. The
        /// originating view's title seeds the save-panel filename (a popup
        /// post carries no source view, so the hint is captured here).
        private func startBlobDownload(urlString: String, in webView: WKWebView,
                                       destination: WebChatDownloadDestination = .askUser,
                                       titleHint: String? = nil) {
            store?.clearDownloadState()
            // The clicked object's own name wins over the page title (a
            // context-menu download has one; a site button does not).
            let requested = titleHint?.trimmingCharacters(in: .whitespacesAndNewlines)
            let pageTitle = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hint = requested?.isEmpty == false ? requested : pageTitle
            store?.noteBlobDownload(urlString: urlString,
                                    titleHint: hint?.isEmpty == false ? hint : nil,
                                    destination: destination)
            let script = WebChatDownloadPolicy.blobFetchScript(urlString: urlString)
            webView.evaluateJavaScript(script) { [weak self] _, error in
                if let error {
                    WebLog.trace("download-bridge-eval-fail err=\(error.localizedDescription.prefix(80))")
                    self?.store?.reportDownloadFailed("The site couldn't prepare that file. Try again.")
                }
            }
        }

        /// Bridge intake (WebChatBlobTarget): claim-check, decode, stage,
        /// save-panel, report. Every exit reports (done/failed) — the
        /// preparing spinner can never stick.
        func handleBlobMessageBody(_ body: String) {
            guard let store else { return }
            let decoded = WebChatBlobBridge.decodePostedBody(body)
            guard let value = decoded.value else {
                store.reportDownloadFailed(decoded.failure ?? "The download didn't arrive intact. Try again.")
                return
            }
            let claim = store.consumeBlobClaim(urlString: value.urlString)
            guard claim.claimed else {
                // Stale or unclaimed post: preparing may be showing — clear
                // it rather than strand the spinner on a dropped payload.
                store.clearDownloadState()
                return
            }
            let filename = WebChatDownloadPolicy.suggestedFilename(
                titleHint: claim.titleHint,
                mimeType: value.mimeType)
            store.reportDownloadPreparing(filename: filename)
            let staging = store.downloadStagingURL(filename: filename)
            do {
                try value.data.write(to: staging, options: .atomic)
            } catch {
                WebLog.trace("download-stage-fail err=\(error.localizedDescription.prefix(80))")
                store.reportDownloadFailed("Couldn't save that file here. Check disk space and try again.")
                return
            }
            deliverStagedFile(stagedURL: staging, filename: filename,
                              destination: claim.destination)
        }

        // MARK: - Context-menu downloads (WebKit's dead items, repaired)
        //
        // WebKit builds its own "Download Image / Download Linked File /
        // Download Media" items with a private target and selector, carries
        // no URL in them, and calls the app back nowhere — so for an
        // embedding app the click is swallowed (see WebChatContextMenuPolicy
        // for the sources: Curio 14 notes, SO 37858337, WebKit's own
        // WebContextMenuProxyMac). The pane therefore repairs those items
        // when the menu opens, resolves the object from the page's own
        // right-click report, and downloads it to ~/Downloads the way a
        // browser does. Anything it cannot resolve goes back to WebKit.

        /// Right-click report from the page (bridge payload kind 2). Nil is a
        /// real answer (the click touched nothing downloadable) and clears
        /// the kept hit rather than leaving the previous one armed.
        func handleContextMenuHitBody(_ body: String) {
            let hit = WebChatContextMenuPolicy.decodeHit(body)
            lastContextMenuHit = hit
            WebLog.trace("menu-hit raw=\(selectionRaw) described=\(hit != nil)")
        }

        /// Re-points WebKit's download items at this coordinator. Every other
        /// item is left exactly as WebKit built it.
        func repairContextMenu(_ menu: NSMenu, from webView: WebChatWebView) {
            lastContextMenuView = webView
            for item in menu.items {
                guard let target = WebChatContextMenuPolicy.Target.from(identifier: item.identifier?.rawValue)
                else { continue }
                item.representedObject = WebChatDownloadMenuItem(target: target,
                                                                 fallbackAction: item.action,
                                                                 fallbackTarget: item.target)
                item.identifier = NSUserInterfaceItemIdentifier(target.repairedIdentifier)
                item.target = self
                item.action = #selector(saveContextMenuDownload(_:))
                // Enabled/disabled stays WebKit's own call (the menu runs with
                // autoenables off): we repair a live item, never resurrect a
                // dead one.
            }
        }

        /// The repaired item's action: resolve the object the user clicked,
        /// download it, or hand the click straight back to WebKit so the item
        /// can never be a dead end.
        @objc private func saveContextMenuDownload(_ sender: NSMenuItem) {
            guard let context = sender.representedObject as? WebChatDownloadMenuItem else { return }
            if let hit = lastContextMenuHit, let raw = hit.urlString(for: context.target) {
                runContextMenuDownload(raw: raw, target: context.target, hit: hit)
                return
            }
            // Nothing for this menu (a frame that blocked the capture script,
            // a post that lost the race with the menu): ask the page once,
            // then give the click back to WebKit.
            pullContextMenuHit { [weak self] hit in
                guard let self else { return }
                if let hit, let raw = hit.urlString(for: context.target) {
                    self.runContextMenuDownload(raw: raw, target: context.target, hit: hit)
                } else {
                    WebLog.trace("menu-download forward raw=\(self.selectionRaw) target=\(context.target.rawValue)")
                    context.forwardToWebKit(sender)
                }
            }
        }

        /// Reads the capture listener's global back. Only a recent hit counts:
        /// the pull reads the MAIN frame, so an old value means the right-click
        /// happened in another frame and must not be downloaded by guesswork.
        private func pullContextMenuHit(_ completion: @escaping (WebChatContextMenuPolicy.Hit?) -> Void) {
            guard let view = lastContextMenuView ?? attachedView else {
                completion(nil)
                return
            }
            view.evaluateJavaScript(WebChatContextMenuPolicy.readLastHitScript()) { result, _ in
                guard let body = result as? String, !body.isEmpty,
                      let hit = WebChatContextMenuPolicy.decodeHit(body),
                      hit.isFresh() else {
                    completion(nil)
                    return
                }
                completion(hit)
            }
        }

        /// One context-menu download, routed exactly like the site's own
        /// downloads: blob:/data: through the in-page bridge (WebKit cannot
        /// fetch them — unsupported-URL -1002), http(s) through a WKDownload
        /// (same cookies and session as the pane). Both land in ~/Downloads.
        private func runContextMenuDownload(raw: String,
                                            target: WebChatContextMenuPolicy.Target,
                                            hit: WebChatContextMenuPolicy.Hit) {
            guard let store, let url = URL(string: raw) else { return }
            let view = lastContextMenuView ?? attachedView
            let base = WebChatContextMenuPolicy.baseName(for: target, urlString: raw, alt: hit.alt)
            switch WebChatDownloadPolicy.routeForActionScheme(url.scheme) {
            case .blobBridge:
                guard let view else { return }
                WebLog.trace("menu-download raw=\(selectionRaw) target=\(target.rawValue) scheme=blob")
                startBlobDownload(urlString: raw, in: view, destination: .downloadsFolder,
                                  titleHint: base)
            case .navigationPolicy:
                guard let view else { return }
                // The name seed and the destination ride to the delegate: the
                // destination decision has the response (its MIME type), and
                // there is no panel on this path to collect either. The nonce
                // keeps the watchdog below from clearing a LATER download's
                // state.
                contextMenuStartNonce += 1
                let nonce = contextMenuStartNonce
                contextMenuStart = (nonce: nonce, download: ContextMenuDownload(baseName: base))
                store.reportDownloadPreparing(filename: base ?? "Fetching download…")
                WebLog.trace("menu-download raw=\(selectionRaw) target=\(target.rawValue) scheme=http")
                armContextMenuStartWatchdog(nonce)
                view.startDownload(using: URLRequest(url: url)) { [weak self] download in
                    guard let self, let start = self.contextMenuStart, start.nonce == nonce else { return }
                    self.contextMenuStart = nil
                    self.contextMenuDownloads[ObjectIdentifier(download)] = start.download
                    // didBecome sets this too: a programmatic download with no
                    // delegate has no destination decision at all.
                    download.delegate = self
                    WebLog.trace("menu-download started raw=\(self.selectionRaw)")
                }
            case .external:
                store.reportDownloadFailed("That \(target.label) can't be downloaded.")
            }
        }

        /// A download that never reaches a destination decision must not
        /// leave the card on "preparing" forever: startDownload's completion
        /// is the only "it started" signal the engine gives us, so a start
        /// that is never acknowledged clears itself honestly. Fires only if
        /// THIS start is still pending (see the nonce).
        private func armContextMenuStartWatchdog(_ nonce: Int) {
            let seconds = WebChatContextMenuPolicy.startWatchdogSeconds()
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                guard let self, self.contextMenuStart?.nonce == nonce else { return }
                self.contextMenuStart = nil
                WebLog.trace("menu-download start-timeout raw=\(self.selectionRaw)")
                self.store?.reportDownloadFailed("That download never started. Try again.")
            }
        }

        /// Staged bytes → their destination. The site's own download button
        /// asks (save panel, remembered folder); the pane's context-menu
        /// download writes straight into ~/Downloads under a unique name —
        /// the browser rule, and no panel to host on a nonactivating palette.
        private func deliverStagedFile(stagedURL: URL, filename: String,
                                       destination: WebChatDownloadDestination) {
            guard let store else {
                try? FileManager.default.removeItem(at: stagedURL)
                return
            }
            switch destination {
            case .downloadsFolder:
                saveStagedFile(stagedURL: stagedURL, filename: filename)
            case .askUser:
                presentSavePanel(stagedURL: stagedURL, filename: filename)
            }
        }

        /// Downloads-folder hand-off: unique name (never overwrite), atomic
        /// replace, same done card. A missing Downloads folder is reported,
        /// never silently redirected somewhere else.
        private func saveStagedFile(stagedURL: URL, filename: String) {
            guard let store else {
                try? FileManager.default.removeItem(at: stagedURL)
                return
            }
            guard let directory = WebChatContextMenuPolicy.downloadsDirectory() else {
                try? FileManager.default.removeItem(at: stagedURL)
                store.reportDownloadFailed("Couldn't find your Downloads folder. Try again.")
                return
            }
            let destination = WebChatContextMenuPolicy.uniqueURL(in: directory, filename: filename)
            do {
                try AtomicFileCopy.replace(destination: destination, withContentsOf: stagedURL)
                try? FileManager.default.removeItem(at: stagedURL)
                store.reportDownloadDone(filename: destination.lastPathComponent, fileURL: destination)
            } catch {
                try? FileManager.default.removeItem(at: stagedURL)
                WebLog.trace("download-move-fail err=\(error.localizedDescription.prefix(80))")
                store.reportDownloadFailed("Couldn't save that file to your Downloads folder.")
            }
        }

        /// Save-panel hand-off (site download button): modal-bracketed like
        /// uploads so resign-key cannot kill the palette mid-picker, with the
        /// remembered folder pre-applied. Cancel clears preparing and deletes
        /// the staged bytes (never accumulate).
        private func presentSavePanel(stagedURL: URL, filename: String) {
            guard let store else {
                try? FileManager.default.removeItem(at: stagedURL)
                return
            }
            CommandPaletteController.shared?.beginModal()
            let finish: (URL?) -> Void = { [weak self] dest in
                CommandPaletteController.shared?.endModal()
                guard let self, let dest else {
                    try? FileManager.default.removeItem(at: stagedURL)
                    store.clearDownloadState()
                    return
                }
                do {
                    // Replace-or-create in one step (AtomicFileCopy): the old
                    // remove-then-move deleted the user's file before a move
                    // that could still fail, and the catch below then deleted
                    // the staged bytes too, so that download was lost as well.
                    try AtomicFileCopy.replace(destination: dest, withContentsOf: stagedURL)
                    try? FileManager.default.removeItem(at: stagedURL)
                    store.reportDownloadDone(filename: dest.lastPathComponent, fileURL: dest)
                } catch {
                    try? FileManager.default.removeItem(at: stagedURL)
                    WebLog.trace("download-move-fail err=\(error.localizedDescription.prefix(80))")
                    store.reportDownloadFailed("Couldn't save that file there. Pick another location.")
                }
            }
            DispatchQueue.main.async { [weak self] in
                let panel = NSSavePanel()
                panel.nameFieldStringValue = filename
                // Remembered folder + folder creation (UtilixPanelPresenter), so
                // a download lands where the user's last save landed instead of
                // wherever NSSavePanel's own per-kind memory points.
                UtilixPanelPresenter.applyDefaults(panel)
                let wrap: (NSApplication.ModalResponse) -> Void = { result in
                    if result == .OK {
                        UtilixPanelPresenter.rememberDirectory(panel.url?.deletingLastPathComponent())
                    }
                    finish(result == .OK ? panel.url : nil)
                }
                if let window = self?.attachedView?.window {
                    panel.beginSheetModal(for: window, completionHandler: wrap)
                } else {
                    wrap(panel.runModal())
                }
            }
        }
    }
}

// MARK: - WebHoverContainer (ActiveAlways tracking, draws nothing)

/// Transparent pane container (Phase 2): keeps hover alive in the
/// nonactivating panel. mouseEntered promotes the PANEL to key (key
/// window ≠ app activation: no Space pull, no focus steal — the panel
/// is already frontmost; thuki#234 hover-activate pattern, public
/// AppKit only). mouseExited stands down. Reinstalls its tracker when
/// the visible rect changes (inVisibleRect covers resize;
/// updateTrackingAreas covers hierarchy moves). teardown:
/// removeTrackingArea on deinit.
final class WebHoverContainer: NSView {
    private var hoverArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        installHoverTracker()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        installHoverTracker()
    }

    private func installHoverTracker() {
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .mouseMoved,
                                            .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        hoverArea = area
        addTrackingArea(area)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        installHoverTracker()
    }

    /// Key promotion WITHOUT activation: the palette is a
    /// .nonactivatingPanel — makeKey() delivers key events + hover to
    /// the webview without pulling the user off their Space or app.
    /// Guarded: only when the window exists, isn't already key, and the
    /// app is active (a background cursor pass must never summon key).
    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard let window, !window.isKeyWindow, NSApp.isActive else { return }
        window.makeKey()
    }

    deinit { if let hoverArea { removeTrackingArea(hoverArea) } }
}

extension WebPaneRepresentable.Coordinator: WKDownloadDelegate {
    /// Save destination: palette-window sheet (matches the upload sheet
    /// scoping), pre-filled with the server filename. Runs on main by
    /// contract; guard anyway since WKDownload may call off-main.
    /// Modal-bracketed (like uploads + the blob save panel) so resign-key
    /// can't kill the palette mid-picker. Preparing state shown on
    /// didBecome (see above) so the wait has a face.
    func download(_ download: WKDownload,
                  decideDestinationUsing response: URLResponse,
                  suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let filename = suggestedFilename.isEmpty ? "download" : suggestedFilename
        store?.reportDownloadPreparing(filename: filename)
        // Context-menu download: no panel, straight into ~/Downloads under a
        // unique name. Recorded before the handler returns — downloadDidFinish
        // carries no destination back — so the done card's Reveal can point
        // at the file that actually landed.
        if let pending = contextMenuDownloads.removeValue(forKey: ObjectIdentifier(download)) {
            guard let directory = WebChatContextMenuPolicy.downloadsDirectory() else {
                store?.reportDownloadFailed("Couldn't find your Downloads folder. Try again.")
                completionHandler(nil)
                return
            }
            let name = WebChatContextMenuPolicy.filename(base: pending.baseName,
                                                        suggested: filename,
                                                        mimeType: response.mimeType ?? "")
            let destination = WebChatContextMenuPolicy.uniqueURL(in: directory, filename: name)
            downloadDestByDownload[ObjectIdentifier(download)] = destination
            store?.reportDownloadPreparing(filename: destination.lastPathComponent)
            WebLog.trace("menu-download dest=downloads raw=\(attachedRaw ?? "?")")
            completionHandler(destination)
            return
        }
        CommandPaletteController.shared?.beginModal()
        DispatchQueue.main.async { [weak self] in
            let panel = NSSavePanel()
            panel.nameFieldStringValue = filename
            // Same folder memory as the blob path: one remembered destination
            // for every Utilix save panel.
            UtilixPanelPresenter.applyDefaults(panel)
            let finish: (URL?) -> Void = { url in
                CommandPaletteController.shared?.endModal()
                if url != nil {
                    UtilixPanelPresenter.rememberDirectory(panel.url?.deletingLastPathComponent())
                }
                if let url {
                    // Record BEFORE handing to WebKit: downloadDidFinish
                    // carries no URL back, so the dest must wait here.
                    self?.downloadDestByDownload[ObjectIdentifier(download)] = url
                } else {
                    // Cancel: clear preparing (no stranded spinner), the
                    // download aborts with the nil (correct).
                    self?.store?.clearDownloadState()
                }
                completionHandler(url)
            }
            if let window = self?.attachedView?.window {
                panel.beginSheetModal(for: window) { result in
                    finish(result == .OK ? panel.url : nil)
                }
            } else {
                finish(panel.runModal() == .OK ? panel.url : nil)
            }
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        WebLog.trace("download-done raw=\(attachedRaw ?? "?")")
        // WKDownload carries no destination back to the delegate — it was
        // recorded in decideDestination (panel choice) under the download's
        // identity. Consume it here; the belt clears the spinner if the
        // record is somehow missing (bytes are still on disk where the
        // user pointed the panel).
        contextMenuDownloads.removeValue(forKey: ObjectIdentifier(download))
        if let dest = downloadDestByDownload.removeValue(forKey: ObjectIdentifier(download)) {
            store?.reportDownloadDone(filename: dest.lastPathComponent, fileURL: dest)
        } else {
            store?.clearDownloadState()
        }
    }

    /// Download → panel-chosen destination (set in decideDestination,
    /// consumed in downloadDidFinish — WKDownload carries no dest back).
    /// Keyed by object identity (downloads are serial per coordinator,
    /// but identity is exact where seriality is assumption). Stored via
    /// associated object: extensions can't add stored properties.
    private var downloadDestByDownload: [ObjectIdentifier: URL] {
        get { (objc_getAssociatedObject(self, &downloadDestKey) as? [ObjectIdentifier: URL]) ?? [:] }
        set { objc_setAssociatedObject(self, &downloadDestKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    func download(_ download: WKDownload, didFailWithError error: Error,
                  resumeData: Data?) {
        // Quiet inline state (repo rule: no modal alerts): failed card
        // with the plain reason, pane content untouched. Clear the
        // recorded dest (no finish can follow a failure).
        downloadDestByDownload.removeValue(forKey: ObjectIdentifier(download))
        contextMenuDownloads.removeValue(forKey: ObjectIdentifier(download))
        WebLog.trace("download-fail raw=\(attachedRaw ?? "?") code=\((error as NSError).code)")
        let message: String
        let code = (error as NSError).code
        if code == NSURLErrorCancelled {
            // User cancelled the panel (nil dest aborts): just clear.
            store?.clearDownloadState()
            return
        }
        switch code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
            message = "You're offline. Check your connection and try again."
        case NSURLErrorTimedOut:
            message = "The download took too long. Try again."
        default:
            message = "That download failed. Try again."
        }
        store?.reportDownloadFailed(message)
    }
}

// MARK: - Coordinator download-dest store (associated key)

/// Associated-object key for Coordinator.downloadDestByDownload (the
/// extension can't add stored properties). File-scope, never exported.
private var downloadDestKey: UInt8 = 0

// MARK: - Error copy (plain language, no engine strings)

extension WebChatView {
    /// Offline/DNS/TLS/load failures in one quiet line (no modal copy).
    /// Benign interruptions never reach here (filtered at the call sites —
    /// see WebChatPolicy.isBenignInterruption); the default arm below is a
    /// belt for genuinely unknown engine errors. One exception: the 102
    /// "Frame load interrupted" obituary is ALSO neutralized here (never
    /// shipped raw), so any future callback path that forgets the filter
    /// degrades to a generic line instead of the xAI-screenshot card.
    static func friendlyLoadError(_ error: Error) -> String {
        let ns = error as NSError
        // Belt for the 102 obituary (see isBenignInterruption): filtered at
        // every call site, but if one ever leaks through, degrade to the
        // generic line — never the raw engine string as card copy.
        if WebChatPolicy.isBenignInterruption(domain: ns.domain, code: ns.code) {
            return "The page failed to load. Retry in a bit."
        }
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
                return "You're offline. Check your connection and retry."
            case NSURLErrorTimedOut:
                return "The page took too long to respond. Retry in a bit."
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
                return "Couldn't reach the provider site. Retry in a bit."
            case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate:
                return "The provider's certificate couldn't be verified."
            default:
                break
            }
        }
        let detail = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if detail.isEmpty || detail == "The operation couldn’t be completed." {
            return "The page failed to load. Retry in a bit."
        }
        return detail.count > 140 ? String(detail.prefix(137)).trimmingCharacters(in: .whitespaces) + "…" : detail
    }
}

// MARK: - WebChatWebView (the context-menu seam on the one web view type)

/// What the pane does when a menu opens (the coordinator).
@MainActor
protocol WebChatContextMenuRepair: AnyObject {
    func repairContextMenu(_ menu: NSMenu, from webView: WebChatWebView)
}

/// WKWebView with exactly one hook: WebKit's own download items are dead
/// ends for an embedding app and carry no URL (see WebChatContextMenuPolicy),
/// so the pane repairs them as the menu opens. willOpenMenu/didCloseMenu are
/// the documented NSView entry points for this (iCab, "Customize the
/// contextual menu of WKWebView on macOS", 2022) — nothing here touches
/// navigation, delegates, uploads, or the page.
final class WebChatWebView: WKWebView {
    weak var contextMenuRepair: WebChatContextMenuRepair?

    /// Two hooks, one idempotent repair: `menu(for:)` is where a view builds
    /// its contextual menu, `willOpenMenu` is the last moment before AppKit
    /// displays it (the hook iCab's article uses for exactly this). Repairing
    /// in both keeps the fix independent of which one WebKit's pop-up path
    /// happens to trigger; a repair that already stamped the item skips it.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        if let menu { contextMenuRepair?.repairContextMenu(menu, from: self) }
        return menu
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        contextMenuRepair?.repairContextMenu(menu, from: self)
    }
}

// MARK: - Repaired download item (what the click needs)

/// Carried on a repaired menu item: which object the user asked for, plus
/// WebKit's original target/action. A click the pane cannot resolve is handed
/// straight back to WebKit, so the item is never worse than it is today.
final class WebChatDownloadMenuItem: NSObject {
    let target: WebChatContextMenuPolicy.Target
    private let fallbackAction: Selector?
    private weak var fallbackTarget: AnyObject?

    init(target: WebChatContextMenuPolicy.Target,
         fallbackAction: Selector?,
         fallbackTarget: AnyObject?) {
        self.target = target
        self.fallbackAction = fallbackAction
        self.fallbackTarget = fallbackTarget
    }

    /// Runs WebKit's own action for this item (the behavior without us).
    func forwardToWebKit(_ item: NSMenuItem) {
        guard let fallbackAction else { return }
        if let fallbackTarget {
            _ = fallbackTarget.perform(fallbackAction, with: item)
        } else {
            NSApp.sendAction(fallbackAction, to: nil, from: item)
        }
    }
}
