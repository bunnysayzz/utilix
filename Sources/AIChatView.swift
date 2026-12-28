import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Chat Thumbnail Cache
/// Decoded chat thumbnails keyed by content bytes. Message bodies re-evaluate
/// on every streaming tick; without this each tick re-decoded every attached
/// PNG from Data (visible jank on image-heavy histories).
private enum ChatThumbnailCache {
    private static let cache: NSCache<NSData, NSImage> = {
        let c = NSCache<NSData, NSImage>()
        c.countLimit = 200
        return c
    }()

    static func image(for data: Data) -> NSImage? {
        let key = data as NSData
        if let hit = cache.object(forKey: key) { return hit }
        guard let img = NSImage(data: data) else { return nil }
        cache.setObject(img, forKey: key)
        return img
    }
}

// MARK: - AI Chat View
// Conversational AI interface embedded inside the Command Palette.
// Features: streaming typewriter text, tool execution cards, consent prompts,
// session persistence, chat history, and a pulsing AI status ring.

struct AIChatView: View {
    @ObservedObject var utilities: Utilities
    var onSwitchToSearch: () -> Void
    /// True while the chat page is the visible palette page. Drives input focus
    /// so typing lands in the right field after swiping between pages.
    var isActive: Bool = false
    
    @StateObject private var viewModel = AIChatViewModel()
    @State private var inputText: String = ""
    @State private var hoveredSessionID: String? = nil
    @State private var hoveredMessageID: String? = nil
    @FocusState private var isInputFocused: Bool
    @State private var showHistory: Bool = false
    @State private var distanceFromBottom: CGFloat = 0
    @State private var viewportHeight: CGFloat = 0
    @State private var lastTailScroll = Date.distantPast
    @State private var showingClearAllConfirm = false
    /// Web Mode selection (Phase 2): shared store, observed so the header
    /// Menu + pane branch stay synced with Settings chips. API paths never
    /// read this (vault/composer/history are mode-unaware by design).
    @StateObject private var webStore = WebChatStore.shared

    var body: some View {
        VStack(spacing: 0) {
            // Header with new chat + history toggle (+ API|Web switcher
            // when Web Chat is enabled; OFF = static caption, as before).
            chatHeader

            Divider().background(UXColors.border)

            // Web Mode replaces the whole API stack (history sidebar +
            // conversation + composer): the two modes share nothing but
            // the header row. Vault banners stay inside the API branch.
            // Custom selection resolves to a site id; a stale id (removed
            // site) falls back to the built-in provider prop (the store
            // already fell forward, so this is belt).
            if webStore.effectiveMode == .web, let webProvider = webStore.effectiveProvider {
                let customID = WebChatSelection.customID(from: webStore.lastProviderRaw)
                    .flatMap { id in webStore.customSites.contains(where: { $0.id == id }) ? id : nil }
                WebChatView(store: webStore, provider: webProvider, customID: customID)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                apiStack
            }
        }
        .frame(maxHeight: .infinity)
        .onExitCommand {
            // Staged Esc, mirroring Search mode: stop a live stream first
            // (it used to keep running headless), then clear the composer,
            // then step back to Search (a further Esc hides via the panel).
            // Web Mode: Esc is the page's own (no staged handling here).
            if webStore.effectiveMode == .web {
                onSwitchToSearch()
            } else if viewModel.isStreaming {
                viewModel.stopStreaming()
            } else if !inputText.isEmpty {
                inputText = ""
            } else {
                onSwitchToSearch()
            }
        }
        .onAppear {
            viewModel.utilities = utilities
            viewModel.loadSessions()
            isInputFocused = isActive && webStore.effectiveMode == .api
            viewModel.composerPageActive = isActive && webStore.effectiveMode == .api
            viewModel.composerFocused = isActive && webStore.effectiveMode == .api
            installPasteMonitor()
        }
        .onDisappear(perform: removePasteMonitor)
        .onChange(of: isActive) { active in
            // Page became visible → focus the composer; hidden → drop focus so
            // keystrokes don't get absorbed by the off-screen page.
            // Web Mode: focus belongs to the page (see paletteDidShow below).
            let apiActive = active && webStore.effectiveMode == .api
            isInputFocused = apiActive
            viewModel.composerPageActive = apiActive
        }
        .onChange(of: isInputFocused) { focused in
            viewModel.composerFocused = focused
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("UtilixPaletteDidShow"))) { _ in
            // Panel reappears without onAppear (orderOut), re-assert focus.
            // API → composer; Web → the page keeps its own focus (never
            // steal: becoming first responder from here would yank focus
            // on every background show).
            if isActive, webStore.effectiveMode == .api {
                isInputFocused = true
            }
        }
    }

    // MARK: - API stack (existing chat, mode-unaware, untouched behavior)
    //
    // Everything below this line is the pre-Web API UI verbatim (moved,
    // not modified): history sidebar + conversation + consent + vault
    // banners + storage notice + composer. Web Mode unmounts it wholesale.
    private var apiStack: some View {
        HStack(spacing: 0) {
            // History sidebar (collapsible)
            if showHistory {
                historyPanel
                    .frame(width: 180)
                    .transition(.move(edge: .leading).combined(with: .opacity))

                Divider().background(UXColors.border)
            }

            // Main chat area
            VStack(spacing: 0) {
                // Conversation
                conversationView

                // Consent card (if pending approval)
                if let approval = viewModel.agentExecutor.pendingApproval {
                    consentCard(for: approval)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .padding(.horizontal, UXLayout.spacingMD)
                        .padding(.bottom, UXLayout.spacingSM)
                }

                // Vault state: empty (never configured) vs locked (keys
                // configured, secrets not yet read this session) vs ready.
                // Locked shows its own banner; the composer stays enabled
                // so the first Send unlocks. No vault read here:
                // unlock happens only on Send.
                switch keyManager.vaultUIState {
                case .empty:
                    noAPIKeyBanner
                        .padding(.horizontal, UXLayout.spacingMD)
                        .padding(.bottom, UXLayout.spacingSM)
                case .locked:
                    vaultLockedBanner
                        .padding(.horizontal, UXLayout.spacingMD)
                        .padding(.bottom, UXLayout.spacingSM)
                case .ready:
                    EmptyView()
                }

                // Open-time classify (DB presence, no secret touch): a
                // configured provider whose DB row is missing/corrupt
                // (recreated file, deleted support dir) shows its own
                // honest banner with re-add guidance. Grant Access is
                // vestigial post-migration (kept for pre-migration
                // installs where Keychain items still exist).
                if case .blocked(let providers) = keyManager.keychainAccess,
                   !providers.isEmpty {
                    keychainBlockedBanner(providers: providers)
                            .padding(.horizontal, UXLayout.spacingMD)
                            .padding(.bottom, UXLayout.spacingSM)
                    }

                    // One-shot storage notice (image drops, eviction, trim)
                    if let notice = viewModel.chatNotice {
                        HStack(spacing: UXLayout.spacingSM) {
                            Image(systemName: "info.circle")
                                .font(UXFont.paneBody())
                                .foregroundColor(UXColors.accentWarning)
                            Text(notice)
                                .font(UXFont.caption())
                                .foregroundColor(UXColors.textSecondary)
                                .lineLimit(3)
                            Spacer()
                            // Permission denies offer the Settings pane
                            // (parity with the Mac Vision pane rows).
                            if viewModel.chatNoticeShowsSettings {
                                Button(action: {
                                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                        NSWorkspace.shared.open(url)
                                    }
                                    viewModel.chatNoticeShowsSettings = false
                                }) {
                                    Text("Open Settings")
                                        .font(UXFont.caption())
                                        .foregroundColor(UXColors.ember)
                                }
                                .buttonStyle(.plain)
                                .help("Open Screen Recording settings")
                                .accessibilityLabel("Open Screen Recording settings")
                            }
                            Button(action: {
                                viewModel.chatNotice = nil
                                viewModel.chatNoticeShowsSettings = false
                            }) {
                                Image(systemName: "xmark")
                                    .font(UXFont.microLabel())
                                    .foregroundColor(UXColors.textSecondary)
                                    .frame(width: 24, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Dismiss")
                            .accessibilityLabel("Dismiss notice")
                        }
                        .padding(.horizontal, UXLayout.spacingMD)
                        .padding(.vertical, UXLayout.spacingSM)
                        .background(
                            RoundedRectangle(cornerRadius: UXRadius.md)
                                .fill(UXColors.accentWarning.opacity(0.08))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: UXRadius.md)
                                .strokeBorder(UXColors.accentWarning.opacity(0.25), lineWidth: 0.5)
                        )
                        .padding(.horizontal, UXLayout.spacingMD)
                        .padding(.bottom, UXLayout.spacingSM)
                    }

                    // Input bar (always at bottom)
                    inputBar
            }
        }
    }
    
    // MARK: - No API Key Banner
    private var noAPIKeyBanner: some View {
        HStack(spacing: UXLayout.spacingSM) {
            Image(systemName: "key.slash")
                .font(UXFont.paneBody())
                .foregroundColor(UXColors.accentWarning)

            Text("No API key configured, chat is disabled.")
                .font(UXFont.caption())
                .foregroundColor(UXColors.textSecondary)

            Spacer()

            Button("Add Key…") {
                // Leaving the palette for Settings: dismiss explicitly (the
                // panel no longer yields on focus timing, so dialogs survive).
                CommandPaletteController.shared?.hidePalette()
                (NSApp.delegate as? AppDelegate)?.showPreferencesWithTab(PreferenceTab.aiSettings.rawValue)
            }
            .buttonStyle(UXPrimaryButtonStyle())
            .accessibilityLabel("Open AI Settings to add an API key")
        }
        .padding(.horizontal, UXLayout.spacingMD)
        .padding(.vertical, UXLayout.spacingSM)
        .background(
            RoundedRectangle(cornerRadius: UXRadius.md)
                .fill(UXColors.accentWarning.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: UXRadius.md)
                .strokeBorder(UXColors.accentWarning.opacity(0.25), lineWidth: 0.5)
        )
    }

    // MARK: - Vault Locked Banner
    /// Keys are configured but secrets haven't been read this session
    /// (lazy vault: no keychain touch at launch/toggle/appear). The
    /// composer stays enabled so the first Send unlocks; nothing prompts
    /// until then. Distinct from noAPIKeyBanner ("never configured") and
    /// from keychainBlockedBanner ("unlock itself was blocked").
    private var vaultLockedBanner: some View {
        HStack(spacing: UXLayout.spacingSM) {
            Image(systemName: "lock")
                .font(UXFont.paneBody())
                .foregroundColor(UXColors.accentWarning)

            Text("Keys saved. Send a message to unlock and start chatting.")
                .font(UXFont.caption())
                .foregroundColor(UXColors.textSecondary)

            Spacer()
        }
        .padding(.horizontal, UXLayout.spacingMD)
        .padding(.vertical, UXLayout.spacingSM)
        .background(
            RoundedRectangle(cornerRadius: UXRadius.md)
                .fill(UXColors.accentWarning.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: UXRadius.md)
                .strokeBorder(UXColors.accentWarning.opacity(0.25), lineWidth: 0.5)
        )
        .accessibilityLabel("API keys are saved but locked. Send a message to unlock.")
    }

    // MARK: - Vault Row-Missing Banner (vestigial Keychain-blocked slot)
    /// Post-migration the vault is DB-only and reads are silent by
    /// construction, so this banner only fires for pre-migration installs
    /// (Keychain items still present but unreadable). Kept (not deleted)
    /// so old installs never hit a dead end; the copy no longer promises
    /// a Keychain model. Distinct from noAPIKeyBanner ("never configured").
    private func keychainBlockedBanner(providers: [AIProvider]) -> some View {
        VStack(alignment: .leading, spacing: UXLayout.spacingXS) {
            HStack(spacing: UXLayout.spacingSM) {
                Image(systemName: "lock.shield")
                    .font(UXFont.paneBody())
                    .foregroundColor(UXColors.accentWarning)

                Text("Your saved keys couldn't be read.")
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textSecondary)

                Spacer()

                Button("Retry") {
                    APIKeyManager.shared.retryKeychainAccess()
                }
                .buttonStyle(UXPrimaryButtonStyle())
                .accessibilityLabel("Retry reading saved API keys")
            }
            Text("If this persists, re-add the key in Settings → AI Settings. Nothing was deleted.")
                .font(UXFont.caption())
                .foregroundColor(UXColors.textTertiary)
                .lineLimit(3)
        }
        .padding(.horizontal, UXLayout.spacingMD)
        .padding(.vertical, UXLayout.spacingSM)
        .background(
            RoundedRectangle(cornerRadius: UXRadius.md)
                .fill(UXColors.accentWarning.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: UXRadius.md)
                .strokeBorder(UXColors.accentWarning.opacity(0.25), lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("macOS is blocking access to saved keys for \(providers.map(\.displayName).joined(separator: ", "))")
    }

    // MARK: - Chat Header
    private var chatHeader: some View {
        HStack(spacing: UXLayout.spacingSM) {
            // History toggle, stable glyph; active state carries the meaning.
            // Hidden in Web Mode (history is the site's own there).
            if webStore.effectiveMode == .api {
                Button(action: {
                    withAnimation(UXAnimation.snappy) {
                        showHistory.toggle()
                    }
                }) {
                    Image(systemName: "sidebar.left")
                        .font(UXFont.body())
                        .foregroundColor(showHistory ? UXColors.textPrimary : UXColors.textSecondary)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: UXRadius.sm)
                                .fill(showHistory ? UXColors.accentPrimary.opacity(0.12) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .help("Chat History")
                .accessibilityLabel("Toggle chat history sidebar")
            }

            Spacer()

            // Center: static caption when Web is off (as before); the
            // API|Web icon Menu when Web is on (one control, ~40px, zero
            // extra rows — names live in the dropdown, never in chrome).
            modeSwitcher

            Spacer()

            // New chat button, API-only (Web Mode has the site's own
            // composer). The mode switch back to Search lives in the
            // palette footer (always visible), so the header stays minimal.
            if webStore.effectiveMode == .api {
                Button(action: {
                    withAnimation(UXAnimation.snappy) {
                        viewModel.startNewSession()
                        inputText = ""
                    }
                }) {
                    Image(systemName: "square.and.pencil")
                        .font(UXFont.body())
                        .foregroundColor(UXColors.textSecondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("New Chat")
                .accessibilityLabel("Start new chat")
            }
        }
        .padding(.horizontal, UXLayout.spacingMD)
        .padding(.vertical, 6)
    }

    // MARK: - Mode switcher (Utilix AI | Web AI slider, Web-on only)
    //
    // Same component language as the footer Search|AI modeSwitch
    // (CommandPaletteView): capsule, matched-geometry thumb, bouncy
    // animation — but its OWN namespace (sharing the footer's would
    // corrupt the geometry effect). Click-only, no shortcut. Tapping
    // Web AI selects the effective provider (last-used or first
    // visible); GPT→Claude switching lives in the web rail, not here.
    // Web OFF → the static caption below (pixel-identical).
    @Namespace private var apiWebSwitchNS
    @ViewBuilder
    private var modeSwitcher: some View {
        if !webStore.isEnabled {
            if !viewModel.messages.isEmpty {
                Text(viewModel.currentSession?.title ?? "Chat")
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textTertiary)
                    .lineLimit(1)
            } else {
                Text("Utilix AI")
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textTertiary)
            }
        } else {
            let isWeb = webStore.effectiveMode == .web
            let canUseWeb = !webStore.visibleProviders.isEmpty || !webStore.visibleCustomSites().isEmpty
            HStack(spacing: 2) {
                apiWebSegment(icon: "sparkles", label: "Utilix AI", isWeb: false,
                              isActive: !isWeb, enabled: true) {
                    webStore.selectAPI()
                }
                apiWebSegment(icon: "globe", label: "Web AI", isWeb: true,
                              isActive: isWeb, enabled: canUseWeb) {
                    // Custom selection first (custom-only Web Mode has no
                    // built-in to select); then the effective provider.
                    if let id = WebChatSelection.customID(from: webStore.lastProviderRaw),
                       webStore.customSites.contains(where: { $0.id == id }) {
                        webStore.selectCustom(id: id)
                    } else if let current = webStore.effectiveProvider {
                        webStore.selectWeb(current)
                    } else if let first = webStore.visibleProviders.first {
                        webStore.selectWeb(first)
                    } else if let custom = webStore.visibleCustomSites().first {
                        webStore.selectCustom(id: custom.id)
                    }
                }
            }
            .padding(3)
            .background(Capsule().fill(UXColors.canvas))
            .overlay(Capsule().strokeBorder(UXColors.border, lineWidth: 1))
            .accessibilityLabel("Switch between Utilix AI and Web AI")
            .opacity(canUseWeb ? 1 : 0.5)
            .help(canUseWeb ? "Switch between API chat and provider websites"
                            : "No web providers visible — enable some in Settings → AI Settings → Web Chat")
        }
    }

    private func apiWebSegment(icon: String, label: String, isWeb: Bool,
                               isActive: Bool, enabled: Bool,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(UXFont.microLabel())
                    .foregroundColor(apiWebForeground(isActive: isActive, isWeb: isWeb, enabled: enabled))
                Text(label)
                    .font(UXFont.captionEmphasis())
                    .foregroundColor(apiWebForeground(isActive: isActive, isWeb: isWeb, enabled: enabled))
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(
                ZStack {
                    if isActive {
                        apiWebThumb(isWeb: isWeb)
                            .matchedGeometryEffect(id: "apiWebSwitchThumb", in: apiWebSwitchNS)
                    }
                }
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .animation(UXAnimation.bouncy, value: webStore.effectiveMode)
        .help(isWeb ? "Web AI chat (provider websites)" : "Utilix AI chat (API keys)")
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }

    private func apiWebForeground(isActive: Bool, isWeb: Bool, enabled: Bool) -> Color {
        guard enabled else { return UXColors.textTertiary }
        if !isActive { return UXColors.textTertiary }
        // Active API = white thumb (footer Search language);
        // active Web = white-on-ember (footer AI language).
        return isWeb ? .white : Color(hex: "#0D0D0D")
    }

    @ViewBuilder
    private func apiWebThumb(isWeb: Bool) -> some View {
        if isWeb {
            Capsule()
                .fill(LinearGradient(
                    colors: [UXColors.ember, UXColors.emberDeep],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
        } else {
            Capsule()
                .fill(Color.white.opacity(0.92))
        }
    }
    
    // MARK: - Provider + Model Selector
    @ObservedObject private var keyManager = APIKeyManager.shared

    private var modelSelector: some View {
        Menu {
            // Provider switcher: any configured key can drive chat
            if keyManager.configuredProviders.count > 1 {
                Section("Provider") {
                    ForEach(keyManager.configuredProviders) { provider in
                        Button(action: {
                            keyManager.selectProvider(provider)
                        }) {
                            HStack {
                                Text(provider.displayName)
                                if keyManager.currentProvider == provider {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                Divider()
            }

            if keyManager.isLoadingModels {
                Text("Loading models…")
            } else if keyManager.availableModels.isEmpty {
                Text("No models loaded")
            } else {
                ForEach(keyManager.availableModels) { model in
                    Button(action: {
                        keyManager.selectedModel = model
                    }) {
                        HStack {
                            Text(model.name)
                            if keyManager.selectedModel?.id == model.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "cpu")
                    .font(UXFont.microLabel())
                Text(selectorLabel)
                    .font(UXFont.microLabel())
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(UXFont.microLabel())
            }
            .foregroundColor(UXColors.ember)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(UXColors.ember.opacity(0.1))
            )
            .overlay(
                Capsule()
                    .strokeBorder(UXColors.ember.opacity(0.2), lineWidth: 0.5)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Switch AI provider and model")
        .accessibilityLabel("Choose AI provider and model")
        // Model list loads from the in-memory secret when unlocked; locked
        // vaults show "No models loaded" until the first Send unlocks (no
        // keychain touch here, appear must never prompt).
        .onAppear {
            if !keyManager.currentAPIKey.isEmpty { keyManager.ensureModelsLoaded() }
        }
    }

    /// Compact label: shows the model, prefixed with the provider when more
    /// than one key is stored so the user can see which account is answering.
    private var selectorLabel: String {
        if keyManager.configuredProviders.count > 1,
           let provider = keyManager.currentProvider {
            let model = keyManager.selectedModel?.name ?? "…"
            return "\(provider.displayName) · \(model)"
        }
        return keyManager.selectedModel?.name ?? "Model"
    }
    
    // MARK: - History Panel
    private var historyPanel: some View {
        VStack(spacing: 0) {
            if viewModel.sessionsRecoveredFromBackup {
                Label("Recovered \(viewModel.sessions.count) chats from backup, the main file was corrupt.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.accentWarning)
                    .lineLimit(3)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            }
            if viewModel.sessions.isEmpty {
                Text("No chats yet")
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textTertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, UXLayout.spacingMD)
                    .accessibilityLabel("No conversations yet")
            }
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 2) {
                    ForEach(viewModel.sessions) { session in
                        sessionRow(session)
                    }
                }
                .padding(.vertical, UXLayout.spacingSM)
                .padding(.horizontal, 6)
            }
            
            if !viewModel.sessions.isEmpty {
                Divider().background(UXColors.border)

                Button(action: {
                    showingClearAllConfirm = true
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                            .font(UXFont.micro())
                        Text("Clear All")
                            .font(UXFont.caption())
                    }
                    .foregroundColor(UXColors.accentDanger.opacity(0.7))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .confirmationDialog(
                    "Delete all chat sessions?",
                    isPresented: $showingClearAllConfirm,
                    titleVisibility: .visible
                ) {
                    Button("Delete All Sessions", role: .destructive) {
                        viewModel.clearAllSessions()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This removes all \(viewModel.sessions.count) conversations. This can't be undone.")
                }
            }
        }
        .background(UXColors.canvas.opacity(0.5))
    }
    
    private func sessionRow(_ session: ChatSession) -> some View {
        let isActive = viewModel.currentSession?.id == session.id
        let isHovered = hoveredSessionID == session.id

        // The tap-to-open gesture lives on the label area only. The delete
        // button is a sibling outside it: nested inside the gesture it fired
        // both actions (delete the session AND load the deleted session).
        return HStack(spacing: 6) {
            HStack(spacing: 6) {
            Image(systemName: "bubble.left.fill")
                .font(UXFont.micro())
                .foregroundColor(isActive ? UXColors.accentPrimary : UXColors.textTertiary)

            VStack(alignment: .leading, spacing: 2) {
                Text(session.title)
                    .font(isActive ? UXFont.captionEmphasis() : UXFont.caption())
                    .foregroundColor(isActive ? UXColors.textPrimary : UXColors.textSecondary)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    Text(formatDate(session.updatedAt))
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textTertiary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Text("· \(TrashPolicy.formatBytes(Int64(ChatStorageMeter.textBytes(messageContents: session.messages.map(\.content), apiContents: session.apiHistory.map(\.content)))))")
                        .font(UXFont.shortcut())
                        .foregroundColor(UXColors.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(UXAnimation.snappy) {
                    viewModel.loadSession(session.id)
                }
            }

            // Delete button, revealed on hover
            if isHovered {
                Button(action: {
                    exportSession(session)
                }) {
                    Image(systemName: "square.and.arrow.up")
                        .font(UXFont.microLabel())
                        .foregroundColor(UXColors.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Export chat as Markdown")
                .accessibilityLabel("Export chat")
                .transition(.opacity)
                Button(action: {
                    copySessionTranscript(session)
                }) {
                    Image(systemName: "doc.on.doc")
                        .font(UXFont.microLabel())
                        .foregroundColor(UXColors.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Copy transcript")
                .accessibilityLabel("Copy transcript")
                .transition(.opacity)
                Button(action: { [viewModel] in
                    withAnimation(UXAnimation.snappy) {
                        if let removed = viewModel.deleteSession(session.id) {
                            utilities.registerUndoDelete(label: "Chat deleted") { [weak viewModel] in
                                viewModel?.restoreDeleted(removed)
                            }
                        }
                    }
                }) {
                    Image(systemName: "xmark")
                        .font(UXFont.microLabel())
                        .foregroundColor(UXColors.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Delete chat")
                .accessibilityLabel("Delete chat")
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: UXRadius.sm)
                .fill(isActive
                      ? UXColors.accentPrimary.opacity(0.1)
                      : (isHovered ? UXColors.surfaceHover : Color.clear))
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(UXAnimation.interactive) {
                if hovering {
                    hoveredSessionID = session.id
                } else if hoveredSessionID == session.id {
                    hoveredSessionID = nil
                }
            }
        }
    }
    
    private func formatDate(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            let formatter = DateFormatter()
            formatter.dateFormat = "h:mm a"
            return formatter.string(from: date)
        } else if calendar.isDateInYesterday(date) {
            return "Yesterday"
        } else {
            let formatter = DateFormatter()
            formatter.dateFormat = "MMM d"
            return formatter.string(from: date)
        }
    }
    
    // MARK: - Conversation View
    /// Preference key: reports the bottom anchor's Y inside the chat's
    /// coordinate space so auto-scroll can tell whether the newest text is
    /// actually visible before pulling the reader down.
    private struct ChatBottomOffsetKey: PreferenceKey {
        static var defaultValue: CGFloat = .infinity
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
    }

    private var conversationView: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: UXLayout.spacingLG) {
                    // Welcome message if empty
                    if viewModel.messages.isEmpty {
                        welcomeMessage
                    }
                    
                    ForEach(viewModel.messages) { message in
                        chatBubble(for: message)
                            .id(message.id)
                    }
                    
                    // Context-budget notice: turns were left out of the last
                    // request. Sits in the transcript, above the newest
                    // content, so it is read in the flow of the conversation.
                    if let notice = viewModel.contextNotice {
                        contextNoticeRow(notice)
                    }

                    // Streaming indicator
                    if viewModel.isStreaming {
                        streamingIndicator
                            .id("streaming")
                    }
                    
                    // Tool execution cards
                    ForEach(viewModel.toolExecutions) { entry in
                        toolExecutionCard(for: entry)
                    }
                    
                    // Invisible anchor for auto-scroll. Its Y in the chat
                    // coordinate space measures how far the reader has scrolled
                    // away from the newest content.
                    Color.clear
                        .frame(height: 1)
                        .id("bottom-anchor")
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: ChatBottomOffsetKey.self,
                                    value: geo.frame(in: .named("chatScroll")).minY
                                )
                            }
                        )
                }
                .padding(.horizontal, UXLayout.spacingLG)
                .padding(.vertical, UXLayout.spacingMD)
            }
            .coordinateSpace(name: "chatScroll")
            .onPreferenceChange(ChatBottomOffsetKey.self) { anchorMinY in
                // At the very bottom the anchor sits exactly at the viewport
                // edge, so its distance from the edge is the scroll offset.
                // Epsilon guard: this write re-renders, which re-writes the
                // preference the same frame, without it SwiftUI faults
                // ("tried to update multiple times per frame") on every
                // streamed token. The reader only thresholds at 80pt, so
                // sub-point precision is irrelevant.
                let newValue = anchorMinY - viewportHeight
                if abs(newValue - distanceFromBottom) > 0.5 {
                    distanceFromBottom = newValue
                }
            }
            .background(
                GeometryReader { outer in
                    Color.clear
                        .onAppear { viewportHeight = outer.size.height }
                        .onChange(of: outer.size.height) { newHeight in
                            // Epsilon guard (same 0.5pt rule as the anchor
                            // preference below): panel show/hide animations
                            // sweep fractional heights every frame, and each
                            // write re-renders into another layout pass.
                            if abs(newHeight - viewportHeight) > 0.5 {
                                viewportHeight = newHeight
                            }
                        }
                }
            )
            .onChange(of: viewModel.messages.count) { _ in
                // New or completed messages always land at the newest content.
                withAnimation(UXAnimation.gentle) {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
            .onChange(of: viewModel.displayedStreamingText) { _ in
                // Follow the live tail, but never yank the reader away when
                // they have scrolled up to re-read earlier messages. No
                // animation: a typewriter must not make the viewport bounce.
                // Throttled to ~8Hz so 33Hz text updates don't relayout scroll
                // on every tick.
                guard distanceFromBottom < 80 else { return }
                let now = Date()
                guard now.timeIntervalSince(lastTailScroll) > 0.12 else { return }
                lastTailScroll = now
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
            }
            .onChange(of: viewModel.isStreaming) { nowStreaming in
                // A fresh send jumps straight to the bottom.
                if nowStreaming {
                    withAnimation(UXAnimation.gentle) {
                        proxy.scrollTo("bottom-anchor", anchor: .bottom)
                    }
                }
            }
        }
    }
    
    // MARK: - Welcome Message
    private var welcomeMessage: some View {
        VStack(spacing: UXLayout.spacingMD) {
            // AI status ring
            ZStack {
                Circle()
                    .stroke(UXColors.glassBorder, lineWidth: 1.5)
                    .frame(width: 48, height: 48)
                
                Circle()
                    .fill(UXColors.ember.opacity(0.1))
                    .frame(width: 44, height: 44)
                
                Image(systemName: "sparkles")
                    .font(UXFont.headerGlyph())
                    .foregroundColor(UXColors.ember)
            }
            
            Text("Utilix AI")
                .font(UXFont.title())
                .foregroundColor(UXColors.textPrimary)
                .kerning(UXFont.titleTracking)
            
            Text("Ask me anything or tell me to control your Mac")
                .font(UXFont.caption())
                .foregroundColor(UXColors.textTertiary)
                .multilineTextAlignment(.center)
            
            // Quick action chips
            VStack(spacing: UXLayout.spacingSM) {
                HStack(spacing: UXLayout.spacingSM) {
                    quickChip("What's my battery?", icon: "battery.100")
                    quickChip("Run speed test", icon: "speedometer")
                }
                HStack(spacing: UXLayout.spacingSM) {
                    quickChip("Show clipboard", icon: "doc.on.clipboard")
                    quickChip("List Desktop files", icon: "folder")
                }
            }
            .padding(.top, UXLayout.spacingSM)
        }
        .padding(.vertical, UXLayout.spacingXL)
        .frame(maxWidth: .infinity)
    }
    
    private func quickChip(_ text: String, icon: String) -> some View {
        Button(action: {
            inputText = text
            sendMessage()
        }) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(UXFont.micro())
                Text(text)
                    .font(UXFont.caption())
            }
            .foregroundColor(UXColors.textSecondary)
            .padding(.horizontal, UXLayout.spacingSM)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(UXColors.glassFill)
            )
            .overlay(
                Capsule()
                    .strokeBorder(UXColors.glassBorder, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
    }
    
    // MARK: - Chat Bubble
    @ViewBuilder
    private func chatBubble(for message: AIChatMessage) -> some View {
        switch message.role {
        case .user:
            userBubble(message)
        case .assistant:
            assistantBubble(message)
        case .tool:
            toolResultBubble(message.content, toolName: message.toolName ?? "Tool")
        default:
            EmptyView()
        }
    }
    
    private func userBubble(_ message: AIChatMessage) -> some View {
        let isHovered = hoveredMessageID == message.id
        let isCopied = viewModel.copiedMessageId == message.id
        let isLatestUserTurn = !viewModel.isStreaming
            && viewModel.messages.lastIndex(where: { $0.role == .user })
               == viewModel.messages.firstIndex(where: { $0.id == message.id })

        return HStack {
            Spacer(minLength: 60)

            VStack(alignment: .trailing, spacing: 6) {
                // Image thumbnails
                if let images = message.imageData, !images.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(Array(images.enumerated()), id: \.offset) { _, imgData in
                            if let nsImage = ChatThumbnailCache.image(for: imgData) {
                                Image(nsImage: nsImage)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 80, height: 60)
                                    .cornerRadius(8)
                                    .clipped()
                            }
                        }
                    }
                }
                
                // Quiet neutral card, right-aligned
                Text(message.content)
                    .font(UXFont.chatBody())
                    .foregroundColor(UXColors.textPrimary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(.horizontal, UXLayout.spacingMD)
                    .padding(.vertical, UXLayout.spacingSM)
                    .background(
                        RoundedRectangle(cornerRadius: UXLayout.chatBubbleCornerRadius)
                            .fill(UXColors.surfaceOverlay)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: UXLayout.chatBubbleCornerRadius)
                            .strokeBorder(UXColors.borderSubtle, lineWidth: 0.5)
                    )

                // Fixed-height action strip: Edit + Retry live on the prompt,
                // not the reply. The strip always occupies its slot, so fading
                // buttons in on hover never moves any text.
                HStack(spacing: 6) {
                    Spacer()
                    if isLatestUserTurn {
                        bubbleActionButton(systemName: "pencil", title: "Edit", help: "Edit and resend this prompt") {
                            editUserMessage(message)
                        }
                        bubbleActionButton(systemName: "arrow.clockwise", title: "Retry", help: "Regenerate this prompt") {
                            viewModel.regenerateLastResponse()
                        }
                    }
                    bubbleActionButton(
                        systemName: isCopied ? "checkmark" : "doc.on.doc",
                        title: isCopied ? "Copied" : "Copy",
                        help: "Copy message",
                        foreground: isCopied ? UXColors.accentSuccess : nil
                    ) {
                        viewModel.copyMessage(message.content, messageId: message.id)
                    }
                }
                .opacity((isHovered || isCopied) ? 1 : 0)
                .allowsHitTesting(isHovered || isCopied)
                .frame(height: 18)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(UXAnimation.interactive) {
                hoveredMessageID = hovering ? message.id : (hoveredMessageID == message.id ? nil : hoveredMessageID)
            }
        }
        .contextMenu {
            Button("Copy Message") {
                viewModel.copyMessage(message.content, messageId: message.id)
            }
            if isLatestUserTurn {
                Button("Edit Prompt") { editUserMessage(message) }
                Button("Retry Prompt") { viewModel.regenerateLastResponse() }
            }
        }
    }
    
    // GPT-style: assistant replies are open full-width text with a small
    // avatar + name row on top. No hover buttons here, a single small copy
    // icon sits next to the name, always present, so nothing ever shifts.
    // Retry lives on the prompt message, not the reply.
    private func assistantBubble(_ message: AIChatMessage) -> some View {
        let isCopied = viewModel.copiedMessageId == message.id

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                aiAvatar(size: 18)
                Text("Utilix AI")
                    .font(UXFont.captionEmphasis())
                    .foregroundColor(UXColors.textSecondary)

                // Always-present copy control (fixed width) so no layout jump
                Button(action: {
                    viewModel.copyMessage(message.content, messageId: message.id)
                }) {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .font(UXFont.microLabel())
                        .foregroundColor(isCopied ? UXColors.accentSuccess : UXColors.textTertiary)
                        .frame(width: 12)
                }
                .buttonStyle(.plain)
                .help("Copy reply")

                Spacer()
            }

            RichChatText(content: message.content)
                .padding(.leading, 24) // align under the name, past the avatar
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.trailing, UXLayout.spacingSM)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy Message") {
                viewModel.copyMessage(message.content, messageId: message.id)
            }
        }
    }
    
    private func toolResultBubble(_ text: String, toolName: String) -> some View {
        HStack(alignment: .top, spacing: UXLayout.spacingSM) {
            // Left accent bar (2px sliver by shape, not a missed token).
            RoundedRectangle(cornerRadius: 2)
                .fill(UXColors.ember)
                .frame(width: 3)
            
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape.fill")
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.ember)
                    
                    Text(toolName.replacingOccurrences(of: "_", with: " ").capitalized)
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.ember)
                        .fontWeight(.medium)
                }
                
                Text(text)
                    .font(UXFont.mono())
                    .foregroundColor(UXColors.textSecondary)
                    .lineLimit(8)
                    .textSelection(.enabled)
            }
            .padding(UXLayout.spacingSM)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(UXColors.ember.opacity(0.06))
            .cornerRadius(UXLayout.resultRowCornerRadius)
            .overlay(
                RoundedRectangle(cornerRadius: UXLayout.resultRowCornerRadius)
                    .strokeBorder(UXColors.ember.opacity(0.15), lineWidth: 0.5)
            )
        }
        .padding(.leading, 24) // Align with assistant content
    }
    
    // MARK: - Streaming Indicator
    // Same open layout as a finished assistant message, with a blinking
    // caret bar riding at the end of the text, like Claude typing.
    /// Explains a shortened request in the transcript. Deliberately not a chat
    /// message: it must never enter the API history or be saved with the
    /// session, since it describes one request rather than the conversation.
    @ViewBuilder
    private func contextNoticeRow(_ notice: String) -> some View {
        HStack(alignment: .top, spacing: UXLayout.spacingSM) {
            Image(systemName: "scissors")
                .font(UXFont.caption())
                .foregroundColor(UXColors.textTertiary)
                .padding(.top, 1)
            Text(notice)
                .font(UXFont.caption())
                .foregroundColor(UXColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                withAnimation(UXAnimation.snappy) { viewModel.contextNotice = nil }
            } label: {
                Image(systemName: "xmark")
                    .font(UXFont.microLabel())
                    .foregroundColor(UXColors.textTertiary)
            }
            .buttonStyle(.plain)
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
            .accessibilityLabel("Dismiss context notice")
        }
        .padding(UXLayout.spacingSM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: UXRadius.sm)
                .fill(UXColors.glassFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: UXRadius.sm)
                .strokeBorder(UXColors.glassBorder, lineWidth: 0.5)
        )
    }

    private var streamingIndicator: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                aiAvatar(size: 18, isThinking: true)
                Text("Utilix AI")
                    .font(UXFont.captionEmphasis())
                    .foregroundColor(UXColors.textSecondary)
                Text("thinking…")
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textTertiary)
                // Progress readout once the loop goes past the first request:
                // a tool chain that takes six rounds should not look identical
                // to a one-word reply that happens to be slow.
                if viewModel.agentExecutor.currentStep > 1 {
                    Text("step \(viewModel.agentExecutor.currentStep) of \(viewModel.agentExecutor.maxIterations)")
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textTertiary)
                        .accessibilityLabel("Step \(viewModel.agentExecutor.currentStep) of \(viewModel.agentExecutor.maxIterations)")
                }
                Spacer()
            }

            HStack(alignment: .bottom, spacing: 2) {
                if !viewModel.displayedStreamingText.isEmpty {
                    RichChatText(content: viewModel.displayedStreamingText)
                }

                // Blinking caret (1px sliver by shape, not a missed token;
                // static under Reduce Motion: streaming text itself moves).
                RoundedRectangle(cornerRadius: 1)
                    .fill(UXColors.ember)
                    .frame(width: 7, height: 14)
                    .opacity(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : viewModel.cursorOpacity)
                    .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                               ? nil : UXAnimation.pulse, value: viewModel.cursorOpacity)
            }
            .padding(.leading, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.trailing, UXLayout.spacingSM)
    }
    
    // MARK: - AI Avatar
    private func aiAvatar(size: CGFloat, isThinking: Bool = false) -> some View {
        ZStack {
            if isThinking {
                // Rotating ember ring (static under Reduce Motion: the
                // ProgressView below already signals busy without motion).
                Circle()
                    .stroke(
                        AngularGradient(
                            colors: [
                                UXColors.ember,
                                UXColors.emberDeep,
                                UXColors.ember
                            ],
                            center: .center
                        ),
                        lineWidth: 2
                    )
                    .frame(width: size, height: size)
                    .rotationEffect(.degrees(
                        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : viewModel.ringRotation))
                    .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                               ? nil : UXAnimation.spin, value: viewModel.ringRotation)
            } else {
                Circle()
                    .stroke(UXColors.glassBorder, lineWidth: 1)
                    .frame(width: size, height: size)
            }
            
            Circle()
                .fill(UXColors.ember.opacity(0.1))
                .frame(width: size - 4, height: size - 4)
            
            Image(systemName: "sparkles")
                .font(.system(size: size * 0.4, weight: .medium))
                .foregroundColor(UXColors.ember)
        }
    }
    
    // MARK: - Tool Execution Card
    private func toolExecutionCard(for entry: ToolExecutionEntry) -> some View {
        HStack(spacing: UXLayout.spacingSM) {
            Image(systemName: entry.statusIcon)
                .font(UXFont.paneBody())
                .foregroundColor(toolStatusColor(entry.status))
            
            Text(entry.displayName)
                .font(UXFont.caption())
                .foregroundColor(UXColors.textSecondary)
            
            Spacer()
            
            switch entry.status {
            case .pending, .executing:
                ProgressView()
                    .scaleEffect(0.5)
                    .frame(width: 14, height: 14)
            case .completed(let result):
                Text(String(result.prefix(40)))
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textTertiary)
                    .lineLimit(1)
            case .denied:
                Text("Denied")
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.accentDanger)
            case .blocked(let reason):
                Text("Blocked")
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.accentWarning)
                    .help(reason)
            case .error(let msg):
                Text(msg.prefix(30))
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.accentDanger)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, UXLayout.spacingSM)
        .padding(.vertical, 6)
        .background(UXColors.glassFill)
        .cornerRadius(6)
        .padding(.leading, 24)
    }
    
    private func toolStatusColor(_ status: ToolExecutionEntry.Status) -> Color {
        switch status {
        case .pending: return UXColors.accentWarning
        case .executing: return UXColors.accentPrimary
        case .completed: return UXColors.accentSuccess
        case .denied: return UXColors.accentDanger
        case .blocked: return UXColors.accentWarning
        case .error: return UXColors.accentDanger
        }
    }
    
    // MARK: - Consent Card

    /// The plain-language consequence for the card, read from live app state
    /// (the Trash count is what makes "empty the Trash" honest). Kept out of
    /// the view builder: the pasteboard read plus the argument lookup defeats
    /// the type checker when inlined.
    private func consequenceLine(for approval: PendingToolApproval) -> String? {
        AgentConsequence.summary(
            tool: approval.tool.name,
            arguments: approval.arguments,
            trashItemCount: utilities.trashItemCount,
            clipboardHasContent: !(NSPasteboard.general.string(forType: .string) ?? "").isEmpty
        )
    }

    /// The verbatim command or script the agent is about to run. Split out of
    /// `consentCard` because the nested optionals plus the modifiers defeat the
    /// type checker when inlined (the card failed to compile as one expression).
    @ViewBuilder
    private func consentDetail(for approval: PendingToolApproval) -> some View {
        let body: String? = (approval.arguments["command"] as? String)
            ?? (approval.arguments["script"] as? String).map { String($0.prefix(200)) }
        if let body {
            Text(body)
                .font(UXFont.mono())
                .foregroundColor(UXColors.accentDanger)
                .padding(UXLayout.spacingSM)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(UXColors.accentDanger.opacity(0.06))
                .cornerRadius(6)
        }
    }

    /// Deny / Always Allow / Approve. Enabled on the approval pause:
    /// `agentExecutor.isAwaitingApproval` means the stream is over and this card
    /// owns the next step; disabled only while a real stream is running.
    private func consentActions(for approval: PendingToolApproval) -> some View {
        let paused = viewModel.isStreaming && !viewModel.agentExecutor.isAwaitingApproval
        return HStack(spacing: UXLayout.spacingMD) {
            Spacer()

            Button("Deny") {
                withAnimation(UXAnimation.snappy) {
                    viewModel.denyPendingTool()
                }
            }
            .buttonStyle(GlassButtonStyle(color: UXColors.textTertiary))
            .disabled(paused)

            // Per-tool allowlist, set where the question is asked. Without it
            // "read the clipboard" was asked on every single call, which trains
            // the user to click through the one prompt that matters. Dangerous
            // tools never show it: ChatApprovalPolicy ignores .always for them,
            // so an Always button here would be a lie.
            if approval.tool.safety != .dangerous {
                Button("Always Allow") {
                    ToolAutonomyStore.setOverride(.always, for: approval.tool.name)
                    withAnimation(UXAnimation.snappy) {
                        viewModel.approvePendingTool()
                    }
                }
                .buttonStyle(GlassButtonStyle(color: UXColors.textSecondary))
                .disabled(paused)
                .accessibilityLabel("Always allow \(approval.tool.displayName)")
                .accessibilityHint("Stops asking for this tool; change it in Settings, AI, Agent Permissions")
            }

            Button("Approve") {
                withAnimation(UXAnimation.snappy) {
                    viewModel.approvePendingTool()
                }
            }
            .buttonStyle(GlassButtonStyle(color: approval.tool.safety == .dangerous ? UXColors.accentDanger : UXColors.accentWarning))
            // Single-flight lives in the approve guard: no double-spawn while
            // the resumed stream runs.
            .disabled(paused)
        }
    }

    private func consentCard(for approval: PendingToolApproval) -> some View {
        VStack(alignment: .leading, spacing: UXLayout.spacingSM) {
            HStack(spacing: UXLayout.spacingSM) {
                Image(systemName: approval.tool.safety == .dangerous ? "exclamationmark.triangle.fill" : "hand.raised.fill")
                    .font(UXFont.paneEmphasis())
                    .foregroundColor(approval.tool.safety == .dangerous ? UXColors.accentDanger : UXColors.accentWarning)
                
                Text(approval.tool.safety == .dangerous ? "Dangerous Action" : "Action Requires Approval")
                    .font(UXFont.heading())
                    .foregroundColor(UXColors.textPrimary)
            }
            
            Text("Agent wants to: **\(approval.tool.description)**")
                .font(UXFont.body())
                .foregroundColor(UXColors.textSecondary)

            // What the call actually touches (audit batch 7: the card named
            // the tool but never the consequence). Counts come from the app
            // state so "empty the Trash" can say how much that is.
            if let consequence = consequenceLine(for: approval) {
                Label(consequence, systemImage: "info.circle")
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            
            // Show command details for dangerous actions
            if approval.tool.safety == .dangerous {
                consentDetail(for: approval)
            }

            consentActions(for: approval)
        }
        .padding(UXLayout.spacingMD)
        .background(
            RoundedRectangle(cornerRadius: UXLayout.resultRowCornerRadius)
                .fill(approval.tool.safety == .dangerous ?
                      UXColors.accentDanger.opacity(0.06) :
                      UXColors.accentWarning.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: UXLayout.resultRowCornerRadius)
                .strokeBorder(
                    approval.tool.safety == .dangerous ?
                    UXColors.accentDanger.opacity(0.2) :
                    UXColors.accentWarning.opacity(0.2),
                    lineWidth: 1
                )
        )
    }
    
    // MARK: - Input Composer
    // Claude-style composer: a raised card with a growing multiline field on
    // top and a control row underneath, attach/paste on the left, model
    // picker + circular gradient send on the right. The border tints violet
    // Composer enablement: locked vault still allows the first send (it
    // IS the unlock gesture); only truly-empty vaults disable. canSend
    // gates on text, not on the secret: sendMessage unlocks first, then
    // re-checks before running the pipeline.
    private var isVaultEmpty: Bool {
        if case .empty = keyManager.vaultUIState { return true }
        return false
    }

    private var canSend: Bool {
        // The empty banner promises "chat is disabled" without keys, the
        // composer honors it (the send button doubles as Stop, which stays
        // enabled via the isStreaming arm at the call site). Locked vaults
        // stay sendable: tapping Send unlocks.
        !isVaultEmpty
            && (!inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !viewModel.pendingAttachments.isEmpty)
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: UXLayout.spacingSM) {
            // Pending attachments (images + files)
            if !viewModel.pendingAttachments.isEmpty {
                attachmentStrip
            }

            // Growing multiline field, Return sends. Images/files paste
            // straight in with Cmd+V (no button needed).
            TextField("Message Utilix AI… (⌘V pastes images/files)", text: $inputText, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .font(UXFont.chatBody())
                .lineSpacing(3)
                .foregroundColor(UXColors.textPrimary)
                .focused($isInputFocused)
                .disabled(isVaultEmpty)
                .onSubmit { sendMessage() }

            // Control row
            HStack(spacing: 2) {
                composerIconButton("plus", size: 13, help: "Attach Image or File", action: attachFile)
                composerIconButton("viewfinder", size: 12, help: "Screenshot an area to attach", action: screenshotToAttach)

                Spacer()

                // Conversation size against the model's window: the pane showed
                // the model and the stream but never how close the chat was to
                // the point where old turns start being left out.
                if webStore.effectiveMode == .api, let usage = viewModel.contextUsage {
                    contextMeter(usage)
                }

                modelSelector

                // Send / stop: the chat's one primary, white circle, dark
                // glyph, like the palette's white-pill primaries.
                Button(action: sendMessage) {
                    Image(systemName: viewModel.isStreaming ? "stop.fill" : "arrow.up")
                        .font(UXFont.captionEmphasis())
                        .foregroundColor(Color(hex: "#0D0D0D"))
                        .frame(width: 26, height: 26)
                        .background(
                            Circle().fill(Color.white.opacity(
                                (canSend || viewModel.isStreaming) ? 0.92 : 0.25))
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSend && !viewModel.isStreaming)
                .help(viewModel.isStreaming ? "Stop generating" : "Send (⏎)")
                .animation(UXAnimation.gentle, value: canSend)
            }
        }
        .padding(UXLayout.spacingMD)
        .background(
            RoundedRectangle(cornerRadius: UXRadius.lg)
                .fill(UXColors.surfaceElevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: UXRadius.lg)
                .strokeBorder(
                    isInputFocused ? UXColors.ember.opacity(0.45) : UXColors.border,
                    lineWidth: 1)
        )
        .animation(UXAnimation.gentle, value: isInputFocused)
        .padding(.horizontal, UXLayout.spacingMD)
        .padding(.bottom, UXLayout.spacingMD)
        .onTapGesture { isInputFocused = true }
    }

    /// Composer token meter: estimated request tokens of the model's window,
    /// tinted when the next request will leave turns out. Uses the same
    /// estimator and reply reserve as the trimmer, so it reports behavior, not
    /// an independent guess.
    private func contextMeter(_ usage: (used: Int, window: Int)) -> some View {
        let overBudget = ChatContextBudget.isOverBudget(
            used: usage.used,
            window: usage.window,
            reserveForReply: AIService.configuredMaxTokens())
        let text = ChatContextBudget.usageText(used: usage.used, window: usage.window)
        return Text(text)
            .font(UXFont.shortcut())
            .foregroundColor(overBudget ? UXStatus.warning : UXColors.textTertiary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.trailing, 4)
            .help(overBudget
                  ? "This conversation has passed the model's working window, so the oldest turns are left out of each request. They stay in your history below."
                  : "Estimated tokens in this conversation, of the model's window")
            .accessibilityLabel("Conversation size: \(text)")
    }

    private func composerIconButton(_ symbol: String, size: CGFloat, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundColor(UXColors.textTertiary)
                .frame(width: 26, height: 26)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
    
    // MARK: - Attachment Strip (pending images + files)
    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(viewModel.pendingAttachments.indices, id: \.self) { idx in
                    let attachment = viewModel.pendingAttachments[idx]
                    ZStack(alignment: .topTrailing) {
                        switch attachment {
                        case .image(let imgData):
                            if let nsImage = ChatThumbnailCache.image(for: imgData) {
                                Image(nsImage: nsImage)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 52, height: 40)
                                    .cornerRadius(6)
                                    .clipped()
                            }
                        case .fileText:
                            HStack(spacing: 5) {
                                Image(systemName: attachment.icon)
                                    .font(UXFont.body())
                                    .foregroundColor(UXColors.textSecondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(attachment.displayName)
                                        .font(UXFont.microLabel())
                                        .foregroundColor(UXColors.textPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(attachment.detail)
                                        .font(UXFont.shortcut())
                                        .foregroundColor(UXColors.textTertiary)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 40)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(UXColors.surfaceOverlay)
                            )
                        }

                        // Remove button
                        Button(action: {
                            withAnimation(UXAnimation.snappy) {
                                if idx < viewModel.pendingAttachments.count {
                                    viewModel.pendingAttachments.remove(at: idx)
                                }
                            }
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(UXFont.paneBody())
                                .foregroundColor(UXColors.textSecondary)
                                .background(Circle().fill(UXColors.canvas).frame(width: 10, height: 10))
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Remove attachment")
                        .accessibilityLabel("Remove \(attachment.displayName) attachment")
                        .offset(x: 4, y: -4)
                    }
                }
            }
            .padding(.top, 4) // room for the offset remove buttons
        }
    }
    
    // MARK: - Actions
    private func sendMessage() {
        // While streaming, the send button is a stop button
        if viewModel.isStreaming {
            viewModel.stopStreaming()
            return
        }

        let hasText = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasAttachments = !viewModel.pendingAttachments.isEmpty
        guard hasText || hasAttachments else { return }
        // Unlock-on-send: the FIRST and only interactive keychain read in
        // the chat flow. Empty vaults stay disabled above; locked vaults
        // reach here and unlock. A blocked/failed unlock leaves the banner
        // (blocked) or the locked row in place, never runs keyless.
        guard keyManager.ensureUnlockedForChat(),
              !keyManager.currentAPIKey.isEmpty else { return }

        let message = inputText
        let attachments = viewModel.pendingAttachments
        inputText = ""
        viewModel.pendingAttachments = []
        // Images ride vision parts; file text is fenced into the message so
        // every model (including text-only ones) reads it. The default
        // prompt names what was attached.
        let images = attachments.compactMap(\.imageData)
        let files = attachments.compactMap { a -> (name: String, detail: String, text: String)? in
            if case .fileText(let name, let text, let detail) = a { return (name, detail, text) }
            return nil
        }
        let fullMessage: String
        if message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if !files.isEmpty, images.isEmpty {
                fullMessage = ChatAttachmentPrompt.assemble(
                    message: "Summarize this file", files: files)
            } else {
                fullMessage = ChatAttachmentPrompt.assemble(message: "What's in this image?", files: files)
            }
        } else {
            fullMessage = ChatAttachmentPrompt.assemble(message: message, files: files)
        }
        // Models load lazily off the just-unlocked secret (no-op when
        // cached); the send below uses the in-memory key.
        keyManager.ensureModelsLoaded()
        viewModel.sendMessage(fullMessage, utilities: utilities, images: images)
    }

    private func attachFile() {
        // Sheet on the palette (UtilixPanelPresenter). The palette lives at
        // .popUpMenu, so the old app-modal picker rendered BEHIND it while
        // blocking the palette's events; the workaround here (hide the palette,
        // sleep 0.15s, activate, stamp .popUpMenu onto the system panel) is now
        // the presenter's job, natively: a sheet is a child of the window the
        // user is looking at, so it fronts with it and needs no level surgery.
        // The chat also stays visible behind the picker instead of flashing.
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ChatAttachmentClassifier.pickerContentTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Select images or files to attach"
        UtilixPanelPresenter.present(panel) { [self] response in
            // Back to chat on every exit, cancel included, so Esc in the
            // picker never eats the session.
            CommandPaletteController.shared?.switchToAIMode()
            guard response == .OK else { return }
            let urls = panel.urls
            // Read + convert off-main so a large PDF can't beachball the
            // palette; rows append back on main as each finishes. Drops are
            // typed and noticed, never silent.
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                for url in urls {
                    let result = ChatAttachmentPipeline.load(url: url)
                    DispatchQueue.main.async { [self] in
                        switch result {
                        case .success(let attachment):
                            viewModel.pendingAttachments.append(attachment)
                        case .failure(let reason):
                            viewModel.chatNotice = ChatAttachmentPipeline.dropNotice(
                                name: url.lastPathComponent, reason: reason)
                        }
                    }
                }
            }
        }
    }
    
    /// Screenshot-to-chat (Mac Vision selector, chat destination): hides the
    /// palette so the overlay owns the screen, captures the selected pixels,
    /// attaches them as a pending image, and re-shows the palette in AI
    /// mode. EVERY exit path re-shows, cancel, timeout, and failure never
    /// strand the user with no UI.
    private func screenshotToAttach() {
        // Preflight before hiding anything: a permission error must read in
        // the chat notice, not flash the palette away and back. Denied
        // (not toggled-off) also fires the one-shot OS sheet first.
        if let unavailable = utilities.macVisionAvailabilityError() {
            if utilities.macVisionPermissionBlocked() {
                _ = Utilities.ensureScreenCapturePrompt()
                viewModel.chatNoticeShowsSettings = true
            } else {
                viewModel.chatNoticeShowsSettings = false
            }
            viewModel.chatNotice = unavailable
            return
        }
        // One overlay resource shared with Mac Vision OCR.
        guard !utilities.isMacVisionCapturing else {
            viewModel.chatNoticeShowsSettings = false
            viewModel.chatNotice = "A capture is already in progress, select an area or press Esc first."
            return
        }
        // Immediate hide: the overlay activates the app right below, and the
        // old 0.15s settle only existed to outlast the palette's hide animation
        // (which no longer runs on this path).
        CommandPaletteController.shared?.hidePalette(immediately: true)
        DispatchQueue.main.async { [self] in
            utilities.captureSelectedPixels { [self] outcome in
                guard case .image(let cropped) = outcome else {
                    // Cancelled or failed: back to chat, nothing attached.
                    // (Cancelled stays silent here — the user dismissed it;
                    // failures already surfaced at their own gates.)
                    CommandPaletteController.shared?.switchToAIMode()
                    CommandPaletteController.shared?.showPalette()
                    return
                }
                // PNG-encode off-main; the crop is screen-sized.
                DispatchQueue.global(qos: .userInitiated).async { [self] in
                    let png: Data?
                    let size = NSSize(width: cropped.width, height: cropped.height)
                    if size.width > 0, size.height > 0 {
                        let image = NSImage(cgImage: cropped, size: size)
                        png = ChatAttachmentImage.downscaledPNG(from: image, maxDimension: 1024)
                    } else {
                        png = nil
                    }
                    DispatchQueue.main.async { [self] in
                        if let png {
                            viewModel.pendingAttachments.append(.image(png))
                        } else {
                            viewModel.chatNoticeShowsSettings = false
                            viewModel.chatNotice = "Screenshot captured but couldn't be encoded, try again."
                        }
                        CommandPaletteController.shared?.switchToAIMode()
                        CommandPaletteController.shared?.showPalette()
                    }
                }
            }
        }
    }

    // MARK: - Direct Paste (Cmd+V images/files, no button)
    // The paste-image button is gone: image/file clipboard content attaches
    // straight into the composer. A local key monitor steals plain Cmd+V
    // ONLY when it will actually consume it (composer focused on the AI
    // page + image/file payload present), every other keystroke, including
    // text-only pastes, passes through untouched.
    @State private var pasteMonitor: Any?

    private func installPasteMonitor() {
        guard pasteMonitor == nil else { return }
        // Local copy: the closure must not capture the View struct (stale
        // focus state); the view model object is stable and always current.
        // Web Mode gate: the monitor is API-only (Web ⌘V belongs to the
        // page). The store is read at fire time, not install time, so
        // mode flips take effect without reinstalling the monitor.
        let vm = viewModel
        let web = webStore
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let exactCommand = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
            // Cheap gates first (key, focus, mode); the pasteboard read only
            // runs when they all pass, then the full contract decides.
            guard web.effectiveMode == .api,
                  event.keyCode == PasteIntercept.vKeyCode, exactCommand, !event.isARepeat,
                  vm.composerReadyForPaste,
                  NSApp.keyWindow is CommandPalettePanel,
                  NSApp.keyWindow?.firstResponder is NSText else { return event }
            // Payload check on main before swallowing: images, then copied
            // files. Text-only boards fall through to the field.
            let pb = NSPasteboard.general
            let hasImage = pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil
            let hasFiles = !(pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? [])
                .filter(\.isFileURL).isEmpty
            guard PasteIntercept.shouldSteal(
                keyCode: event.keyCode, exactCommandV: exactCommand, isRepeat: event.isARepeat,
                composerReady: vm.composerReadyForPaste,
                paletteFront: NSApp.keyWindow is CommandPalettePanel,
                editingText: NSApp.keyWindow?.firstResponder is NSText,
                hasPayload: hasImage || hasFiles
            ) else { return event }
            vm.attachPasteboardContents(pb)
            return nil
        }
    }

    private func removePasteMonitor() {
        if let monitor = pasteMonitor {
            NSEvent.removeMonitor(monitor)
            pasteMonitor = nil
        }
    }

    // MARK: - Message Actions
    /// Shared pill used by the Copy/Edit/Retry action rows under chat bubbles.
    private func bubbleActionButton(
        systemName: String,
        title: String,
        help: String,
        foreground: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: systemName)
                    .font(UXFont.microLabel())
                Text(title)
                    .font(UXFont.microLabel())
            }
            .foregroundColor(foreground ?? UXColors.textTertiary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(UXColors.surfaceOverlay))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func editUserMessage(_ message: AIChatMessage) {
        guard let turn = viewModel.extractTurnForEditing(messageID: message.id) else { return }
        inputText = turn.prompt
        viewModel.pendingAttachments = turn.images.map { .image($0) }
        isInputFocused = true
    }

    // MARK: - Per-Chat Export / Copy
    /// Transcript turns for a session (live messages when it's open, stored
    /// ones otherwise). System turns are boilerplate, skipped. Image
    /// attachments are marked (bytes persist separately in Phase C).
    private func transcriptTurns(for session: ChatSession) -> [ExportableTurn] {
        let source: [(role: ChatMessage.Role, content: String, images: Int)]
        if viewModel.currentSession?.id == session.id {
            source = viewModel.messages.map { ($0.role, $0.content, $0.imageData?.count ?? 0) }
        } else {
            source = (session.messages + session.apiHistory).map {
                (ChatMessage.Role(rawValue: $0.role) ?? .user, $0.content, 0)
            }
        }
        return source.compactMap { item in
            let role: ExportableTurn.Role
            switch item.role {
            case .user: role = .user
            case .assistant: role = .assistant
            case .tool: role = .tool
            case .system: return nil
            }
            var text = item.content
            if item.images > 0 {
                text += "\n[\(item.images) image\(item.images == 1 ? "" : "s") attached]"
            }
            return ExportableTurn(role: role, text: text)
        }
    }

    private func exportSession(_ session: ChatSession) {
        let md = ChatExporter.markdown(title: session.title, date: session.updatedAt,
                                       turns: transcriptTurns(for: session))
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = session.title + ".md"
        // Sheet on the palette: an app-modal panel sat behind it, event-dead.
        UtilixPanelPresenter.present(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            try? md.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func copySessionTranscript(_ session: ChatSession) {
        let md = ChatExporter.markdown(title: session.title, date: session.updatedAt,
                                       turns: transcriptTurns(for: session))
        utilities.copyToClipboard(md, addToHistory: false)
    }
}

// MARK: - Chat View Model
@MainActor
class AIChatViewModel: ObservableObject {
    @Published var messages: [AIChatMessage] = []
    @Published var streamingText: String = ""
    @Published var displayedStreamingText: String = ""  // Typewriter: what user sees
    @Published var isStreaming: Bool = false
    @Published var cursorOpacity: Double = 0.3
    @Published var ringRotation: Double = 0
    @Published var toolExecutions: [ToolExecutionEntry] = []
    /// Set when the request had to be shortened to fit the model's window
    /// (audit batch 7: the history was sent in full and failed at the
    /// provider). Shown in the transcript so a model that cannot recall the
    /// start of the conversation reads as explained, not as ignoring you.
    @Published var contextNotice: String? = nil
    @Published var sessions: [ChatSession] = []
    @Published var currentSession: ChatSession?
    /// Set when chats came back from backup (primary was corrupt): the
    /// sidebar says so instead of silently showing a smaller list.
    @Published var sessionsRecoveredFromBackup = false
    @Published var pendingAttachments: [ChatAttachment] = []  // Images + files waiting to send
    @Published var copiedMessageId: String? = nil  // Shows "Copied" feedback
    /// Direct-paste gating (mirror of the view's isActive/isInputFocused ,
    /// structs can't share FocusState with the key monitor, so the view
    /// syncs here and the monitor reads a stable reference).
    var composerPageActive = false
    var composerFocused = false
    var composerReadyForPaste: Bool { composerPageActive && composerFocused }

    /// The context-budget callback handed to the agent loop. The loop calls it
    /// inside `MainActor.run`, but the closure type is not actor-isolated, so
    /// this hops explicitly instead of relying on that.
    var contextNoticeHandler: (String) -> Void {
        { [weak self] text in
            Task { @MainActor in self?.contextNotice = text }
        }
    }

    /// Pastes image/file clipboard content as attachments. Returns true when
    /// anything was consumed (caller swallows the keystroke); false leaves
    /// text-only boards for the field. Snapshot on main, convert off-main.
    @discardableResult
    func attachPasteboardContents(_ pb: NSPasteboard = .general) -> Bool {
        let pngData = pb.data(forType: .png)
        let tiffData = pb.data(forType: .tiff)
        let fileURLs = (pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? [])
            .filter(\.isFileURL)
        guard pngData != nil || tiffData != nil || !fileURLs.isEmpty else { return false }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var fresh: [ChatAttachment] = []
            var notices: [String] = []
            if let data = pngData, let image = NSImage(data: data) {
                fresh.append(.image(ChatAttachmentImage.downscaledPNG(from: image, maxDimension: 1024) ?? data))
            } else if let data = tiffData,
                      let bitmap = NSBitmapImageRep(data: data),
                      let png = bitmap.representation(using: .png, properties: [:]) {
                if let image = NSImage(data: png),
                   let scaled = ChatAttachmentImage.downscaledPNG(from: image, maxDimension: 1024) {
                    fresh.append(.image(scaled))
                } else {
                    fresh.append(.image(png))
                }
            }
            for url in fileURLs {
                switch ChatAttachmentPipeline.load(url: url) {
                case .success(let attachment): fresh.append(attachment)
                case .failure(let reason):
                    notices.append(ChatAttachmentPipeline.dropNotice(name: url.lastPathComponent, reason: reason))
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                pendingAttachments.append(contentsOf: fresh)
                if !notices.isEmpty {
                    chatNotice = notices.count == 1 ? notices[0]
                        : "\(notices.count) files couldn't be attached. \(notices[0])"
                }
            }
        }
        return true
    }
    /// One-shot honest notice (image drops, eviction, trim). Cleared on
    /// next successful save; the view shows it as a dismissible banner.
    @Published var chatNotice: String? = nil
    /// When true the notice banner also offers Open Settings (permission
    /// denies). Reset alongside chatNotice wherever it is set/cleared.
    @Published var chatNoticeShowsSettings: Bool = false

    /// Estimated size of the request history against the model's window, read
    /// by the composer meter (audit batch 7). Computed from the same
    /// `chatHistory` the trimmer fits, so the meter can never disagree with
    /// what actually gets sent. Nil with no model or an empty conversation.
    var contextUsage: (used: Int, window: Int)? {
        guard let window = APIKeyManager.shared.selectedModel?.contextWindow,
              !chatHistory.isEmpty else { return nil }
        return (ChatContextBudget.estimatedTokens(of: chatHistory), window)
    }
    
    let agentExecutor = AgentExecutor()
    var utilities: Utilities?
    /// Persistence seam (tests swap in a recorder, never the real store).
    var persistSessions: ([ChatSession]) -> Void = { MemoryManager.shared.saveChatSessions($0) }
    private var chatHistory: [ChatMessage] = []
    private var bufferedStreamingText: String = ""  // Typewriter: full buffer
    private var typewriterTimer: Timer?
    private var streamTask: Task<Void, Never>?
    
    // MARK: - Session Management
    
    func loadSessions() {
        // Decode off-main; chat JSON grows with image attachments.
        Task { [weak self] in
            let (loaded, recovered) = await Task.detached(priority: .utility) {
                MemoryManager.shared.loadChatSessionsRecovered()
            }.value
            let sorted = loaded.sorted { $0.updatedAt > $1.updatedAt }
            guard let self else { return }
            self.sessions = sorted
            self.sessionsRecoveredFromBackup = recovered && !sorted.isEmpty

            // Load the most recent session if any
            if let latest = sorted.first {
                self.loadSession(latest.id)
            }
        }
    }
    
    func startNewSession() {
        // A session switch never inherits a live stream: stop first (keeps
        // the partial reply in the old session), otherwise the orphaned task
        // appends its completion to whatever is loaded next.
        if isStreaming { stopStreaming() }
        // Save current session first
        saveCurrentSession()
        
        // Create new session
        let session = ChatSession()
        currentSession = session
        messages = []
        chatHistory = []
        streamingText = ""
        isStreaming = false
        toolExecutions = []
        contextNotice = nil
    }
    
    func loadSession(_ id: String) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        if isStreaming { stopStreaming() }

        // Save current session first
        saveCurrentSession()
        
        // Load the selected session (images come back from disk; a missing
        // file means an orphan sweep or manual delete won, the turn stays).
        currentSession = session
        messages = session.messages.map { m in
            let imgs = (m.images ?? []).compactMap { MemoryManager.shared.loadChatImage(named: $0) }
            return AIChatMessage(role: ChatMessage.Role(rawValue: m.role) ?? .user, content: m.content,
                                 toolName: m.toolName, imageData: imgs.isEmpty ? nil : imgs)
        }
        chatHistory = session.apiHistory.map { $0.toChatMessage() }
        streamingText = ""
        isStreaming = false
        toolExecutions = []
        // The notice described the previous session's request, so it must not
        // follow the user into this one.
        contextNotice = nil
    }
    
    /// A removed session with everything needed to put it back (5s Undo).
    struct DeletedChat {
        var session: ChatSession
        var wasCurrent: Bool
        var messages: [AIChatMessage]
        var chatHistory: [ChatMessage]
    }

    @discardableResult
    func deleteSession(_ id: String) -> DeletedChat? {
        // Deleting the live session stops its stream first: stopStreaming
        // finalizes into the old session, then the delete below removes it ,
        // without this the orphaned task re-inserted the deleted session.
        if isStreaming && currentSession?.id == id { stopStreaming() }
        guard let doomed = sessions.first(where: { $0.id == id }) else { return nil }
        let wasCurrent = currentSession?.id == id
        let removed = DeletedChat(session: doomed, wasCurrent: wasCurrent,
                                  messages: wasCurrent ? messages : [],
                                  chatHistory: wasCurrent ? chatHistory : [])
        sessions.removeAll { $0.id == id }
        persistSessions(sessions)
        // No orphan sweep here: the 5s Undo may bring this session back,
        // and sweeping now would delete its image files first. The next
        // save sweeps instead (saveCurrentSession always does).

        // If we deleted the current session, clear the view
        if wasCurrent {
            currentSession = nil
            messages = []
            chatHistory = []
        }
        return removed
    }

    /// Restores a deleteSession bundle (Undo banner). Reinserts in recency
    /// order; reloads the transcript when it was the live session.
    func restoreDeleted(_ deleted: DeletedChat) {
        if !sessions.contains(where: { $0.id == deleted.session.id }) {
            sessions.append(deleted.session)
            sessions.sort { $0.updatedAt > $1.updatedAt }
        }
        if deleted.wasCurrent {
            currentSession = deleted.session
            messages = deleted.messages
            chatHistory = deleted.chatHistory
        }
        persistSessions(sessions)
        MemoryManager.shared.sweepChatImageOrphans(
            referencedNames: MemoryManager.chatImageRefs(sessions: sessions))
    }
    
    func clearAllSessions() {
        if isStreaming { stopStreaming() }
        sessions = []
        currentSession = nil
        messages = []
        chatHistory = []
        toolExecutions = []
        contextNotice = nil
        MemoryManager.shared.clearChatSessions()
    }
    
    private func saveCurrentSession() {
        guard var session = currentSession, !messages.isEmpty else { return }

        // Bound transcript growth: sessions cap at 20, but messages were
        // unbounded, long chats ballooned JSON, slowed opens, and janked
        // the typewriter. Keep the tail; drop images from trimmed turns is
        // unnecessary since whole old turns go.
        trimTranscriptToCap()
        // Per-session text cap (2MB): oldest turns go first, system prompt
        // survives in API history. Sets the trim flag for the notice.
        let textTrimmed = trimTranscriptToByteCap()

        // Update session data
        session.updatedAt = Date()
        var droppedImages = 0
        session.messages = messages.map { msg in
            var s = SerializableChatMessage(role: msg.role.rawValue, content: msg.content, toolName: msg.toolName)
            s.images = persistMessageImages(msg.imageData, sessionID: session.id, dropped: &droppedImages)
            return s
        }
        session.apiHistory = chatHistory.map { SerializableChatMessage.from($0) }
        
        // Auto-title from first user message
        if session.title == "New Chat", let firstUser = messages.first(where: { $0.role == .user }) {
            session.title = String(firstUser.content.prefix(40))
        }
        
        // Update or add to sessions list
        if let idx = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[idx] = session
        } else {
            sessions.insert(session, at: 0)
        }
        
        currentSession = session
        // Store cap (25MB): evict oldest-updated first, never the live
        // session (bounded to ~5MB by the text+image caps, so skipping it
        // can't wedge the loop). Evicted image dirs go with them.
        var notices: [String] = []
        var sizes: [String: Int] = [:]
        for s in sessions {
            sizes[s.id] = ChatStorageMeter.textBytes(
                messageContents: s.messages.map(\.content),
                apiContents: s.apiHistory.map(\.content))
                + MemoryManager.shared.sessionImageBytes(sessionID: s.id)
        }
        let total = sizes.values.reduce(0, +)
        let evicted = ChatStorageMeter.evictionOrder(
            byAgeOldestFirst: sessions.reversed().map(\.id),
            sizes: sizes, totalBytes: total, protectedID: session.id)
        if !evicted.isEmpty {
            let gone = Set(evicted)
            sessions.removeAll { gone.contains($0.id) }
            for id in evicted {
                try? FileManager.default.removeItem(
                    at: MemoryManager.shared.chatImagesDirectory.appendingPathComponent(id, isDirectory: true))
            }
            notices.append("Oldest \(evicted.count) chat\(evicted.count == 1 ? " was" : "s were") removed to stay under 25MB.")
        }
        persistSessions(sessions)
        MemoryManager.shared.sweepChatImageOrphans(
            referencedNames: MemoryManager.chatImageRefs(sessions: sessions))
        if droppedImages > 0 {
            notices.append("\(droppedImages) image\(droppedImages == 1 ? " was" : "s were") too large to keep (>512KB even downscaled) and \(droppedImages == 1 ? "was" : "were") not saved with this chat.")
        }
        if textTrimmed {
            notices.append("Oldest messages trimmed past 2MB of text, newest context kept.")
        }
        if notices.isEmpty {
            if chatNotice?.contains("too large to keep") == true
                || chatNotice?.contains("25MB") == true
                || chatNotice?.contains("2MB") == true {
                chatNotice = nil
            }
        } else {
            chatNotice = notices.joined(separator: " ")
        }
    }

    /// Byte-caps the live transcripts (2MB): display messages keep the
    /// newest suffix; API history keeps the system prompt + newest suffix.
    /// Returns true when anything was dropped (caller notices honestly).
    private func trimTranscriptToByteCap() -> Bool {
        let cap = ChatStorageMeter.sessionTextCapBytes
        var trimmed = false
        let msgSizes = messages.map { $0.content.utf8.count }
        if msgSizes.reduce(0, +) > cap {
            let keep = Set(ChatStorageMeter.keptIndices(sizes: msgSizes, capBytes: cap))
            if keep.count < messages.count {
                messages = messages.enumerated().filter { keep.contains($0.offset) }.map(\.element)
                trimmed = true
            }
        }
        let histSizes = chatHistory.map { $0.content.utf8.count }
        if histSizes.reduce(0, +) > cap {
            let keepSystem = chatHistory.first?.role == .system
            let keep = Set(ChatStorageMeter.keptIndices(sizes: histSizes, capBytes: cap, keepFirst: keepSystem))
            if keep.count < chatHistory.count {
                chatHistory = chatHistory.enumerated().filter { keep.contains($0.offset) }.map(\.element)
                trimmed = true
            }
        }
        return trimmed
    }

    /// Persists a message's images, honoring the per-image and per-session
    /// caps. Counts drops for the notice; callers surface them honestly.
    private func persistMessageImages(_ images: [Data]?, sessionID: String, dropped: inout Int) -> [String]? {
        guard let images, !images.isEmpty else { return nil }
        var refs: [String] = []
        // Seed with what's already on disk: caps apply across saves, not
        // per save (else every response could add 512KB forever).
        // Preexisting names skip accounting (same bytes rewrite the same
        // hash file, counting them again would strand fitting images).
        var bytes = MemoryManager.shared.sessionImageBytes(sessionID: sessionID)
        let preexisting = MemoryManager.shared.chatImageNames(sessionID: sessionID)
        for data in images {
            guard let saved = MemoryManager.shared.persistChatImage(sessionID: sessionID, data: data) else {
                dropped += 1
                continue
            }
            let filename = URL(fileURLWithPath: saved.ref).lastPathComponent
            let addedByThisSave = !preexisting.contains(filename)
            if addedByThisSave {
                bytes += saved.bytes
            }
            // Per-session image cap refuses further NEW images; preexisting
            // refs stay valid (their bytes predate this save, the files are
            // already there, dropping the reference would only orphan them).
            if bytes > ChatStorageMeter.sessionImageCapBytes, addedByThisSave {
                try? FileManager.default.removeItem(
                    at: MemoryManager.shared.chatImagesDirectory.appendingPathComponent(saved.ref))
                dropped += 1
                continue
            }
            refs.append(saved.ref)
        }
        return refs.isEmpty ? nil : refs
    }

    /// Maximum turns kept per session (display + API history alike).
    static let maxMessagesPerSession = 200

    /// Drops the oldest turns past the cap, preserving the system prompt and
    /// the newest context the model actually needs. Runs in-memory (so the
    /// live view stays bounded) and therefore also bounds what gets saved.
    private func trimTranscriptToCap() {
        let cap = Self.maxMessagesPerSession
        if messages.count > cap {
            messages = Array(messages.suffix(cap))
        }
        if chatHistory.count > cap {
            let system = chatHistory.first.flatMap { $0.role == .system ? [$0] : nil } ?? []
            let tail = chatHistory.suffix(cap - system.count)
            chatHistory = system + tail
        }
    }
    
    // MARK: - Edit Prompt
    /// Pulls the newest user turn back into the composer for editing. Removes
    /// that turn and everything that answered it from both the display and the
    /// API history, so the edited prompt re-runs as a clean new turn.
    func extractTurnForEditing(messageID: String) -> (prompt: String, images: [Data])? {
        guard !isStreaming, agentExecutor.pendingApproval == nil else { return nil }
        guard let idx = messages.firstIndex(where: { $0.id == messageID }),
              messages[idx].role == .user else { return nil }
        // Only the newest user turn is editable (nothing may follow it).
        guard messages.lastIndex(where: { $0.role == .user }) == idx else { return nil }

        // Find the matching user entry inside the API history by counting how
        // many user turns precede this one in the display transcript.
        let priorUserCount = messages[..<idx].filter { $0.role == .user }.count
        var seen = 0
        var historyUserIndex: Int? = nil
        for (i, entry) in chatHistory.enumerated() where entry.role == .user {
            if seen == priorUserCount { historyUserIndex = i; break }
            seen += 1
        }

        let removed = messages[idx]
        messages.removeSubrange(idx...)
        if let hIdx = historyUserIndex {
            chatHistory.removeSubrange(hIdx...)
        }
        saveCurrentSession()
        return (removed.content, removed.imageData ?? [])
    }

    // MARK: - Regenerate
    /// Whether the transcript ends with an assistant reply that can be redone.
    var canRegenerate: Bool {
        !isStreaming && agentExecutor.pendingApproval == nil && messages.last?.role == .assistant
    }

    /// Regenerate the last assistant reply using the currently selected model.
    /// Replaces the old reply in place instead of adding a new user turn, and
    /// rewinds the API history to just after that user message so the model
    /// sees the same context it had for the first attempt.
    func regenerateLastResponse() {
        guard canRegenerate, let utilities = utilities else { return }
        guard let lastUserIndex = messages.lastIndex(where: { $0.role == .user }) else { return }

        let prompt = messages[lastUserIndex]
        let images = prompt.imageData ?? []

        // Drop the old assistant reply (and any tool turns) from the display
        messages.removeSubrange((lastUserIndex + 1)...)

        // ... and from the API history, keeping everything up to the user turn
        if let lastUser = chatHistory.lastIndex(where: { $0.role == .user }) {
            chatHistory.removeSubrange((lastUser + 1)...)
        }

        // Same streaming pipeline as sendMessage, minus the new user bubble
        isStreaming = true
        streamingText = ""
        displayedStreamingText = ""
        bufferedStreamingText = ""
        cursorOpacity = 1.0
        ringRotation = 360
        toolExecutions = []

        startTypewriterTimer()

        let imageDataForAPI: [Data]? = images.isEmpty ? nil : images
        // Session identity (same stale write-back guard as sendMessage).
        let regenSessionID = currentSession?.id

        streamTask = Task { [weak self] in
            guard let self = self else { return }
            var localHistory = self.chatHistory
            await self.agentExecutor.executeAgentLoop(
                userMessage: prompt.content,
                chatHistory: &localHistory,
                utilities: utilities,
                imageData: imageDataForAPI,
                appendUserMessage: false,
                onToken: { [weak self] token in
                    Task { @MainActor in
                        self?.bufferedStreamingText += token
                    }
                },
                onToolExecution: { [weak self] entry in
                    Task { @MainActor in
                        guard let self = self else { return }
                        if let index = self.toolExecutions.firstIndex(where: { $0.toolName == entry.toolName }) {
                            self.toolExecutions[index] = entry
                        } else {
                            self.toolExecutions.append(entry)
                        }
                        if self.agentExecutor.isAwaitingApproval {
                            self.isStreaming = false
                        }
                    }
                },
                onComplete: { [weak self] in
                    Task { @MainActor in
                        guard let self = self else { return }
                        self.stopTypewriterTimer()
                        self.displayedStreamingText = self.bufferedStreamingText

                        if !self.displayedStreamingText.isEmpty {
                            self.messages.append(AIChatMessage(role: .assistant, content: self.displayedStreamingText))
                        }
                        self.streamingText = ""
                        self.displayedStreamingText = ""
                        self.bufferedStreamingText = ""
                        self.isStreaming = false
                        self.ringRotation = 0

                        self.saveCurrentSession()
                    }
                },
                onError: { [weak self] error in
                    Task { @MainActor in
                        guard let self = self else { return }
                        self.stopTypewriterTimer()
                        self.messages.append(AIChatMessage(
                            role: .assistant,
                            content: "⚠️ \(error)"
                        ))
                        self.isStreaming = false
                        self.streamingText = ""
                        self.displayedStreamingText = ""
                        self.bufferedStreamingText = ""

                        self.saveCurrentSession()
                    }
                },
                onContextNotice: contextNoticeHandler
            )
            // Same stale write-back guard as sendMessage (session may have
            // switched while regenerating).
            if self.currentSession?.id == regenSessionID {
                self.chatHistory = localHistory
            }
        }
    }

    // MARK: - Send Message
    func sendMessage(_ text: String, utilities: Utilities, images: [Data] = []) {
        // Parked approval owns the loop: a send mid-pause must not spawn a
        // second stream task that races approve/deny's history write-back.
        guard agentExecutor.pendingApproval == nil else { return }
        // Create a session if none exists
        if currentSession == nil {
            currentSession = ChatSession()
        }
        // Session identity: the async write-back below must not clobber a
        // session switch/load/clear that lands mid-stream.
        let sendSessionID = currentSession?.id
        
        // Add user message to display (with images if any)
        let userMsg = AIChatMessage(role: .user, content: text, imageData: images.isEmpty ? nil : images)
        messages.append(userMsg)
        
        // Start streaming state
        isStreaming = true
        streamingText = ""
        displayedStreamingText = ""
        bufferedStreamingText = ""
        cursorOpacity = 1.0
        ringRotation = 360
        toolExecutions = []
        
        // Start typewriter timer
        startTypewriterTimer()
        
        // Pass images into the chat history for the API
        let imageDataForAPI: [Data]? = images.isEmpty ? nil : images
        
        streamTask = Task { [weak self] in
            guard let self = self else { return }
            var localHistory = self.chatHistory
            await self.agentExecutor.executeAgentLoop(
                userMessage: text,
                chatHistory: &localHistory,
                utilities: utilities,
                imageData: imageDataForAPI,
                onToken: { [weak self] token in
                    Task { @MainActor in
                        self?.bufferedStreamingText += token
                    }
                },
                onToolExecution: { [weak self] entry in
                    Task { @MainActor in
                        guard let self = self else { return }
                        if let index = self.toolExecutions.firstIndex(where: { $0.toolName == entry.toolName }) {
                            self.toolExecutions[index] = entry
                        } else {
                            self.toolExecutions.append(entry)
                        }
                        // Approval pause: the executor parked on the consent
                        // card with no stream in flight. Clear the spinner so
                        // Approve/Deny (pause-aware disabled state) can run ,
                        // the loop is paused, not streaming.
                        if self.agentExecutor.isAwaitingApproval {
                            self.isStreaming = false
                        }
                    }
                },
                onComplete: { [weak self] in
                    Task { @MainActor in
                        guard let self = self else { return }
                        self.stopTypewriterTimer()
                        // Flush remaining buffer
                        self.displayedStreamingText = self.bufferedStreamingText

                        if !self.displayedStreamingText.isEmpty {
                            self.messages.append(AIChatMessage(role: .assistant, content: self.displayedStreamingText))
                        }
                        self.streamingText = ""
                        self.displayedStreamingText = ""
                        self.bufferedStreamingText = ""
                        self.isStreaming = false
                        self.ringRotation = 0

                        // Auto-save session after each response
                        self.saveCurrentSession()
                    }
                },
                onError: { [weak self] error in
                    Task { @MainActor in
                        guard let self = self else { return }
                        self.stopTypewriterTimer()
                        self.messages.append(AIChatMessage(
                            role: .assistant,
                            content: "⚠️ \(error)"
                        ))
                        self.isStreaming = false
                        self.streamingText = ""
                        self.displayedStreamingText = ""
                        self.bufferedStreamingText = ""

                        // Save even on error so the user message is preserved
                        self.saveCurrentSession()
                    }
                },
                onContextNotice: contextNoticeHandler
            )
            // Stale write-back guard: a session switch/load/clear during the
            // stream must not clobber the new session's history, and a dead
            // ViewModel must not resurrect one.
            if self.currentSession?.id == sendSessionID {
                self.chatHistory = localHistory
            }
        }
    }
    
    // MARK: - Stop Streaming
    /// Cancels the in-flight request and finalizes whatever has streamed so far.
    /// Also retracts a parked approval pause: Stop-then-Approve used to resume
    /// a dead loop (approval state survived the stop, history write-back raced).
    func stopStreaming() {
        streamTask?.cancel()
        streamTask = nil
        stopTypewriterTimer()

        let partial = bufferedStreamingText
        if !partial.isEmpty {
            messages.append(AIChatMessage(role: .assistant, content: partial))
        }
        streamingText = ""
        displayedStreamingText = ""
        bufferedStreamingText = ""
        isStreaming = false
        ringRotation = 0
        agentExecutor.isExecuting = false
        // Parked approval dies with the stop: no orphaned card, no resume
        // into a history the stop already finalized.
        agentExecutor.pendingApproval = nil
        agentExecutor.isAwaitingApproval = false
        saveCurrentSession()
    }

    // MARK: - Typewriter Animation
    private func startTypewriterTimer() {
        typewriterTimer?.invalidate()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // 33Hz with larger chunks: halves MainActor hops + markdown re-parses
        // vs the old 66Hz/3-5-char timer. displayedCount avoids recounting the
        // visible prefix every tick (one O(n) count on the buffer only).
        typewriterTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let buffered = self.bufferedStreamingText
                let displayedCount = self.displayedStreamingText.count

                guard displayedCount < buffered.count else { return }

                // Respect Reduce Motion: show text as it arrives, no reveal effect
                if reduceMotion {
                    self.displayedStreamingText = buffered
                    return
                }

                // Reveal up to ~24 chars per tick for fast but visible typing
                let remaining = buffered.count - displayedCount
                let charsToReveal = min(remaining, remaining > 60 ? 24 : 12)
                self.displayedStreamingText = String(buffered.prefix(displayedCount + charsToReveal))
            }
        }
    }
    
    private func stopTypewriterTimer() {
        typewriterTimer?.invalidate()
        typewriterTimer = nil
    }
    
    // MARK: - Copy Message
    func copyMessage(_ content: String, messageId: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        copiedMessageId = messageId
        
        // Reset after 1.5 seconds
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            if self?.copiedMessageId == messageId {
                self?.copiedMessageId = nil
            }
        }
    }
    
    func approvePendingTool() {
        guard let utilities = utilities else { return }
        // Pause-aware single-flight: the approval pause is NOT a stream
        // (executor.isAwaitingApproval), so Approve must run there; a live
        // resumed stream still blocks double-clicks. The old `!isStreaming`
        // guard deadlocked Approve on the pause it was meant to resolve.
        let onPause = agentExecutor.isAwaitingApproval
        guard onPause || !isStreaming else { return }
        // The click is the decision: take the card off the PUBLISHED state
        // synchronously, then resume from the captured approval. Hiding it
        // inside the Task below left the card, and its still-enabled buttons,
        // on screen for at least a main-actor hop (and let a fast second click
        // re-enter the same approval).
        guard let approval = agentExecutor.resolvePendingApproval() else { return }
        // Resume the same streaming pipeline the initial send uses so the
        // post-approval response is actually rendered as it arrives.
        isStreaming = true
        bufferedStreamingText = ""
        displayedStreamingText = ""
        startTypewriterTimer()
        // Session identity (same stale write-back guard as sendMessage).
        let approveSessionID = currentSession?.id

        streamTask = Task { [weak self] in
            guard let self = self else { return }
            var localHistory = self.chatHistory
            await self.agentExecutor.approveToolCall(
                approval,
                chatHistory: &localHistory,
                utilities: utilities,
                onToken: { [weak self] token in
                    Task { @MainActor in
                        self?.bufferedStreamingText += token
                    }
                },
                onToolExecution: { [weak self] entry in
                    Task { @MainActor in
                        guard let self = self else { return }
                        if let index = self.toolExecutions.firstIndex(where: { $0.toolName == entry.toolName }) {
                            self.toolExecutions[index] = entry
                        } else {
                            self.toolExecutions.append(entry)
                        }
                        if self.agentExecutor.isAwaitingApproval {
                            self.isStreaming = false
                        }
                    }
                },
                onComplete: { [weak self] in
                    Task { @MainActor in
                        guard let self = self else { return }
                        self.stopTypewriterTimer()
                        let finalText = self.bufferedStreamingText
                        if !finalText.isEmpty {
                            self.messages.append(AIChatMessage(role: .assistant, content: finalText))
                        }
                        self.streamingText = ""
                        self.displayedStreamingText = ""
                        self.bufferedStreamingText = ""
                        self.isStreaming = false
                        self.saveCurrentSession()
                    }
                },
                onError: { [weak self] error in
                    Task { @MainActor in
                        guard let self = self else { return }
                        self.stopTypewriterTimer()
                        self.messages.append(AIChatMessage(role: .assistant, content: "⚠️ \(error)"))
                        self.streamingText = ""
                        self.displayedStreamingText = ""
                        self.bufferedStreamingText = ""
                        self.isStreaming = false
                        self.saveCurrentSession()
                    }
                },
                onContextNotice: contextNoticeHandler
            )
            if self.currentSession?.id == approveSessionID {
                self.chatHistory = localHistory
            }
        }
    }

    func denyPendingTool() {
        // Same synchronous click contract as approve: the card is gone the
        // moment Deny is pressed, the work runs off the captured approval.
        guard let approval = agentExecutor.resolvePendingApproval() else { return }
        var localHistory = self.chatHistory
        agentExecutor.denyToolCall(
            approval,
            chatHistory: &localHistory,
            onToolExecution: { [weak self] entry in
                Task { @MainActor in
                    guard let self = self else { return }
                    if let index = self.toolExecutions.firstIndex(where: { $0.toolName == entry.toolName }) {
                        self.toolExecutions[index] = entry
                    } else {
                        self.toolExecutions.append(entry)
                    }
                }
            },
            onComplete: { [weak self] in
                Task { @MainActor in
                    self?.messages.append(AIChatMessage(
                        role: .assistant,
                        content: "Understood. I won't perform that action."
                    ))
                    self?.isStreaming = false
                }
            }
        )
        // denyToolCall is synchronous: the history is final on return, so
        // the write-back is exact here (no async race like the stream paths).
        self.chatHistory = localHistory
    }
}

// MARK: - Chat Message Model (Display)
struct AIChatMessage: Identifiable {
    let id = UUID().uuidString
    let role: ChatMessage.Role
    let content: String
    var toolName: String? = nil
    var imageData: [Data]? = nil  // Attached images (PNG data)
}

// MARK: - Glass Button Style
struct GlassButtonStyle: ButtonStyle {
    let color: Color
    
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(UXFont.caption())
            .fontWeight(.medium)
            .foregroundColor(color)
            .padding(.horizontal, UXLayout.spacingMD)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(color.opacity(configuration.isPressed ? 0.15 : 0.08))
            )
            .overlay(
                Capsule()
                    .strokeBorder(color.opacity(0.3), lineWidth: 0.5)
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(UXAnimation.interactive, value: configuration.isPressed)
    }
}

// MARK: - Lightweight Markdown Chat Rendering
// Renders assistant text the way a chat app should: fenced code blocks become
// dark, monospaced cards with a copy button; prose gets inline code, bold,
// italic and headings - instead of raw ``` fences dumped into one Text.
struct RichChatText: View {
    let content: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(RichChatText.parseBlocks(content).enumerated()), id: \.offset) { _, block in
                switch block {
                case .code(let language, let code):
                    RichCodeBlock(language: language, code: code)
                        .padding(.vertical, 4)
                case .text(let text):
                    RichProseBlock(text: text)
                        .padding(.vertical, 2)
                }
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            NSWorkspace.shared.open(url)
            return .handled
        })
    }

    // MARK: Block splitting (fenced code vs prose)
    fileprivate enum Block {
        case text(String)
        case code(language: String?, code: String)
    }

    fileprivate static func parseBlocks(_ content: String) -> [Block] {
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
        var blocks: [Block] = []
        var prose: [String] = []
        var code: [String] = []
        var language: String? = nil
        var inCode = false

        func flushProse() {
            guard !prose.isEmpty else { return }
            blocks.append(.text(prose.joined(separator: "\n")))
            prose = []
        }
        func flushCode() {
            guard !code.isEmpty else { return }
            blocks.append(.code(language: language, code: code.joined(separator: "\n")))
            code = []
            language = nil
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    flushCode()
                    inCode = false
                } else {
                    flushProse()
                    inCode = true
                    let info = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    language = info.split(separator: " ").first.map(String.init)
                }
            } else if inCode {
                code.append(String(line))
            } else {
                prose.append(String(line))
            }
        }
        // An unclosed fence (still streaming) keeps its content as a code block
        // rather than dumping raw backticks into the prose.
        if inCode { flushCode() } else { flushProse() }
        return blocks
    }
}

// MARK: - Prose (inline markdown: code, bold, italic, headings, bullets)
private final class AttributedStringBox {
    let value: AttributedString
    init(_ value: AttributedString) { self.value = value }
}

private struct RichProseBlock: View {
    let text: String

    /// Memoizes completed prose segments: while streaming, every 30Hz tail
    /// tick re-evaluates all history bubbles, and without this each one
    /// re-parses markdown from scratch. Segment text is immutable, so a hit
    /// is always valid. Bounded to 20KB inputs; the growing tail re-parses
    /// (correctly) until it settles.
    private static let blockCache: NSCache<NSString, AttributedStringBox> = {
        let cache = NSCache<NSString, AttributedStringBox>()
        // A streaming reply deposits one prefix per tick; cap the count so a
        // long session can't fill memory with stale prefixes. NSCache also
        // evicts under pressure.
        cache.countLimit = 500
        return cache
    }()

    var body: some View {
        Text(RichProseBlock.attributedBlock(text))
            .font(UXFont.chatBody())
            .foregroundColor(UXColors.textPrimary)
            .lineSpacing(3)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Turns a prose segment into ONE attributed string: headings become
    /// larger semibold runs, bullets get a dot glyph, and source line breaks
    /// are kept so a single drag can select across the whole reply instead of
    /// being confined to one paragraph's Text view.
    fileprivate static func attributedBlock(_ text: String) -> AttributedString {
        // Fast path: settled history segments hit the cache.
        let key = text as NSString
        if text.count <= 20_000, let hit = blockCache.object(forKey: key) {
            return hit.value
        }
        var result = AttributedString()
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)

        for (index, rawLine) in lines.enumerated() {
            let trimmedStart = rawLine.drop(while: { $0 == " " })
            let hashCount = trimmedStart.prefix(while: { $0 == "#" }).count
            let afterHash = trimmedStart.dropFirst(hashCount)

            if hashCount >= 1 && hashCount <= 3, afterHash.first == " " {
                var heading = AttributedString(String(afterHash.dropFirst()).trimmingCharacters(in: .whitespaces))
                heading.font = .system(size: hashCount == 1 ? 15 : (hashCount == 2 ? 14 : 13), weight: .semibold)
                heading.foregroundColor = UXColors.textPrimary
                result += heading
            } else if trimmedStart.hasPrefix("- ") || trimmedStart.hasPrefix("* ") {
                var bullet = AttributedString("•  ")
                bullet.font = .system(size: 13, weight: .semibold)
                bullet.foregroundColor = UXColors.textTertiary
                result += bullet
                result += ChatInlineMarkdown.attributedInline(String(trimmedStart.dropFirst(2)))
            } else {
                result += ChatInlineMarkdown.attributedInline(String(rawLine))
            }

            // Preserve source line breaks; blank lines become paragraph gaps.
            if index < lines.count - 1 {
                result += AttributedString("\n")
            }
        }
        if text.count <= 20_000 {
            blockCache.setObject(AttributedStringBox(result), forKey: text as NSString)
        }
        return result
    }
}

// MARK: - Inline markdown parsing (backtick code, **bold**, *italic*, links)
private enum ChatInlineMarkdown {
    fileprivate static func attributedInline(_ text: String) -> AttributedString {
        var result = AttributedString()
        for token in inlineTokens(text) {
            switch token {
            case .plain(let s):
                for (chunk, url) in linkify(s) {
                    if let url = url {
                        var run = AttributedString(chunk)
                        run.link = url
                        run.foregroundColor = UXColors.ember
                        result += run
                    } else {
                        result += AttributedString(chunk)
                    }
                }
            case .link(let display, let urlString):
                var run = AttributedString(display)
                // S11: only http/https/mailto become tappable. file://,
                // x-apple.systempreferences:, utilix:// self-loops etc. from
                // model/OCR/pasted text render as plain text, one click
                // must never open a local file or system pane.
                if let url = URL(string: urlString),
                   let scheme = url.scheme?.lowercased(),
                   ["http", "https", "mailto"].contains(scheme) {
                    run.link = url
                    run.foregroundColor = UXColors.ember
                } else {
                    run.foregroundColor = UXColors.textPrimary
                }
                result += run
            case .bold(let s):
                var run = AttributedString(s)
                run.font = .system(size: 13, weight: .semibold)
                result += run
            case .italic(let s):
                var run = AttributedString(s)
                run.font = Font.system(size: 13, weight: .regular).italic()
                result += run
            case .code(let s):
                var run = AttributedString(s)
                run.font = .system(size: 12, weight: .regular, design: .monospaced)
                run.foregroundColor = UXColors.ember
                result += run
            }
        }
        return result
    }

    private enum Token {
        case plain(String)
        case link(display: String, url: String)
        case bold(String)
        case italic(String)
        case code(String)
    }

    /// Scans left to right for `` ` ``, `**`, and single `*`; a marker is only
    /// honored when its closer exists, so stray asterisks in prose stay literal.
    private static func inlineTokens(_ text: String) -> [Token] {
        let chars = Array(text)
        var tokens: [Token] = []
        var plain = ""
        var i = 0

        func flush() {
            if !plain.isEmpty {
                tokens.append(.plain(plain))
                plain = ""
            }
        }

        while i < chars.count {
            let c = chars[i]
            if c == "[" {
                // Markdown link [label](url)
                if let openParen = closer(in: chars, from: i + 1, marker: "](") {
                    let label = String(chars[(i + 1)..<openParen])
                    if let closeParen = closer(in: chars, from: openParen + 2, marker: ")") {
                        let urlString = String(chars[(openParen + 2)..<closeParen]).trimmingCharacters(in: .whitespaces)
                        if !label.isEmpty, !urlString.isEmpty, !urlString.contains(" ") {
                            flush()
                            tokens.append(.link(display: label, url: urlString))
                            i = closeParen + 1
                            continue
                        }
                    }
                }
            } else if c == "`" {
                if let close = closer(in: chars, from: i + 1, marker: "`") {
                    flush()
                    tokens.append(.code(String(chars[(i + 1)..<close])))
                    i = close + 1
                    continue
                }
            } else if c == "*" {
                if i + 1 < chars.count && chars[i + 1] == "*" {
                    if let close = closer(in: chars, from: i + 2, marker: "**") {
                        flush()
                        tokens.append(.bold(String(chars[(i + 2)..<close])))
                        i = close + 2
                        continue
                    }
                } else if let close = closer(in: chars, from: i + 1, marker: "*") {
                    flush()
                    tokens.append(.italic(String(chars[(i + 1)..<close])))
                    i = close + 1
                    continue
                }
            }
            plain.append(c)
            i += 1
        }
        flush()
        return tokens
    }

    private static func closer(in chars: [Character], from start: Int, marker: String) -> Int? {
        let m = Array(marker)
        guard m.count >= 1 else { return nil }
        var i = start
        while i < chars.count {
            if m.count == 2 {
                if chars[i] == m[0], i + 1 < chars.count, chars[i + 1] == m[1] {
                    return i
                }
            } else if chars[i] == m[0] {
                return i
            }
            i += 1
        }
        return nil
    }

    /// Splits a plain-text run on bare http(s) URLs so they render as links.
    /// Regex compiled once, this runs per plain token per message per render
    /// (and per 30Hz streaming tick while the tail grows).
    private static let linkRegex: NSRegularExpression? = try? NSRegularExpression(pattern: #"https?://[^\s<>()]+"#)

    private static func linkify(_ text: String) -> [(chunk: String, url: URL?)] {
        guard let regex = linkRegex else {
            return [(text, nil)]
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [(text, nil)] }

        var out: [(chunk: String, url: URL?)] = []
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                out.append((ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)), nil))
            }
            var urlString = ns.substring(with: match.range)
            while let last = urlString.last, ".,;:!?'\"".contains(last) {
                urlString.removeLast()
            }
            if !urlString.isEmpty {
                out.append((urlString, URL(string: urlString)))
            }
            cursor = NSMaxRange(match.range)
        }
        if cursor < ns.length {
            out.append((ns.substring(with: NSRange(location: cursor, length: ns.length - cursor)), nil))
        }
        return out
    }
}

// MARK: - Fenced code block card
private struct RichCodeBlock: View {
    let language: String?
    let code: String

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header strip: language + copy
            HStack(spacing: 6) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(UXFont.microLabel())
                Text((language.flatMap { $0.isEmpty ? nil : $0 }) ?? "code")
                    .font(UXFont.shortcut())
                    .lineLimit(1)
                Spacer()
                Button(action: copyCode) {
                    HStack(spacing: 3) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(UXFont.microLabel())
                        Text(copied ? "Copied" : "Copy")
                            .font(UXFont.microLabel())
                    }
                    .foregroundColor(copied ? UXColors.accentSuccess : UXColors.textTertiary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Copy code")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(UXColors.surfaceElevated.opacity(0.6))

            Divider().overlay(UXColors.borderSubtle)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code.isEmpty ? " " : code)
                    .font(UXFont.mono())
                    .foregroundColor(Color.white.opacity(0.88))
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: UXRadius.md)
                .fill(UXColors.surfaceOverlay)
        )
        .overlay(
            RoundedRectangle(cornerRadius: UXRadius.md)
                .strokeBorder(UXColors.borderSubtle, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: UXRadius.md))
    }

    private func copyCode() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(code, forType: .string)
        withAnimation(UXAnimation.interactive) { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            withAnimation(UXAnimation.interactive) { copied = false }
        }
    }
}
