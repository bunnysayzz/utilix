import Cocoa
import SwiftUI
import UniformTypeIdentifiers
import ServiceManagement
import EventKit
import UserNotifications

// MARK: - Launch at Login Manager
// The app targets macOS 13+, so the modern SMAppService API is always available.
class LaunchAtLoginManager: ObservableObject {
    @Published var isEnabled: Bool = false

    init() {
        checkCurrentStatus()
    }

    func checkCurrentStatus() {
        isEnabled = SMAppService.mainApp.status == .enabled
    }

    /// Fresh-install force decision (pure, unit-tested): register on first
    /// install only — never in test builds (their transient bundle path
    /// must not pollute real login items), never when already enabled.
    /// Every other status (notRegistered, requiresApproval, …) attempts.
    nonisolated static func shouldForceRegister(isFreshInstall: Bool, isTestBuild: Bool,
                                                status: SMAppService.Status) -> Bool {
        isFreshInstall && !isTestBuild && status != .enabled
    }

    /// Best-effort force register for first installs (AppDelegate launch
    /// hook). Failures land in the app log; the Settings row badge nags
    /// until the grant does. Returns whether a register was attempted.
    @discardableResult
    static func forceRegisterIfNeeded(isFreshInstall: Bool, isTestBuild: Bool) -> Bool {
        guard shouldForceRegister(isFreshInstall: isFreshInstall, isTestBuild: isTestBuild,
                                  status: SMAppService.mainApp.status) else { return false }
        do {
            try SMAppService.mainApp.register()
            AppLog.append("login item registered fresh install")
        } catch {
            AppLog.append("login item register failed fresh install")
        }
        return true
    }

    func toggle() {
        do {
            if isEnabled {
                try SMAppService.mainApp.unregister()
                print("✅ Removed from login items")
            } else {
                try SMAppService.mainApp.register()
                print("✅ Added to login items")
            }
            isEnabled.toggle()
        } catch {
            print("❌ Failed to toggle launch at login: \(error)")
            // Show error to user
            DispatchQueue.main.async {
                self.showLoginItemError(error.localizedDescription)
            }
        }
    }

    private func showLoginItemError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Launch at Login Error"
        alert.informativeText = "Failed to update launch at login setting: \(message)"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "OK")
        // First button (index 1000) opens Login Items; approval beyond
        // our control lives there (requiresApproval has no sheet API).
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

class PreferencesWindow: NSPanel {
    private var preferencesView: PreferencesView?
    private let utilities: Utilities

    /// Settings must accept keyboard focus for its text fields, Esc close and
    /// Cmd+W; stated explicitly because the panel style is what makes the window
    /// admissible to another app's fullscreen Space (see init).
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(utilities: Utilities) {
        self.utilities = utilities
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 600),
            // `.nonactivatingPanel` is the piece that lets Settings be shown
            // where the user is without activating this app: activation is what
            // moves a user off another app's fullscreen Space (Apple DTS,
            // forum 826308), and a non-activating panel still takes key status,
            // so its text fields and Cmd+W keep working. Same recipe as the
            // palette and the annotate editor; measured by
            // scripts/space_probe.sh (spaceChanges=0, keys>0).
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        
        self.title = "Utilix Preferences"
        self.isReleasedWhenClosed = false
        // PANEL, not a plain window: being a panel is what lets macOS composite
        // Settings as an auxiliary surface over another app's fullscreen Space
        // (the palette, the annotate editor and every overlay here are panels
        // for the same reason). A .normal-level NSWindow cannot be placed on a
        // foreign fullscreen Space at all, so every summon from one made Mission
        // Control reveal a desktop Space instead: the reported swipe. The window
        // level is chosen per context by AppDelegate.refreshSettingsBand().
        //
        // Panel defaults overridden back to window-like behavior:
        //   - isFloatingPanel is true by default, which would park Settings above
        //     other apps' windows on an ordinary desktop.
        //   - hidesOnDeactivate is true by default for panels, which would make
        //     Settings vanish the moment the user clicked another app.
        self.isFloatingPanel = false
        self.hidesOnDeactivate = false
        // Esc is handled by `cancelOperation` below, NOT by the close button's
        // key equivalent: the ladder is "leave the utility page, then close",
        // and a button key equivalent would win over the responder chain and
        // close the window on the first press from anywhere.
        // Bounded resize story: content scrolls, so the window may grow for
        // readability but never into an unwieldy wall or below the 700×600
        // design size. (Palette stays fixed 700×520 by design, Raycast
        // pattern; popover sizes from the Appearance tab.)
        self.minSize = NSSize(width: 700, height: 600)
        self.maxSize = NSSize(width: 980, height: 900)

        // Space contract, base: `.fullScreenAuxiliary` only. It is the piece
        // that lets macOS composite this window over another app's fullscreen
        // Space, and it needs no activation to do so. Every summon then sets
        // the full contract per context (`OverlayPresentation.
        // settingsSpaceBehavior`): a desktop show adds `.moveToActiveSpace`
        // before ordering front, because that show DOES activate, and without
        // the flag macOS reveals this singleton on the Space it last lived on
        // and slides the user back there (the reported desktop-to-desktop
        // swipe).
        collectionBehavior = OverlayPresentation.editorSpaceBehavior
        recenterOnActiveScreen()

        preferencesView = PreferencesView(utilities: utilities)
        self.contentView = NSHostingView(rootView: preferencesView!)
    }

    /// Clamps a window size into a visible frame (pure, unit-tested). The
    /// singleton is resizable up to 980×900, which covers a 13" Air screen
    /// edge-to-edge ("Settings opens fullscreen"); every summon re-fits it.
    static func clampedSize(current: NSSize, visible: NSSize) -> NSSize {
        NSSize(width: min(current.width, visible.width),
               height: min(current.height, visible.height))
    }

    /// Centers on the display under the pointer, clamped into its visible
    /// frame. Runs on every show (not just init): the singleton otherwise
    /// reopened on a stale display/Space, or off-screen after unplug.
    func recenterOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) else {
            center()
            return
        }
        let vf = screen.visibleFrame
        let fitted = Self.clampedSize(current: frame.size, visible: vf.size)
        let x = min(max(vf.midX - (fitted.width / 2), vf.minX), vf.maxX - fitted.width)
        let y = min(max(vf.midY - (fitted.height / 2), vf.minY), vf.maxY - fitted.height)
        setFrame(NSRect(x: x, y: y, width: fitted.width, height: fitted.height), display: false)
    }
    
    func setSelectedTab(_ tabIndex: Int) {
        // Drives the live selection on Utilities: mutating the stored
        // PreferencesView struct would only change our copy, never the view
        // the NSHostingView is actually displaying.
        let tab = PreferenceTab(rawValue: tabIndex) ?? .general
        if let detail = tab.routedUtilityDetail {
            // A pane that now lives inside its utility still owes its deep link
            // an answer: open the Utilities tab with that utility's page.
            utilities.selectedPreferenceTab = .utilities
            utilities.selectedUtilityDetail = detail
            return
        }
        if let routed = tab.routedTab {
            // A tab that has been retired owes its deep link an answer too: the
            // Shortcuts tab's subject matter is now General's keyboard card.
            utilities.selectedPreferenceTab = routed
            utilities.selectedUtilityDetail = nil
            return
        }
        utilities.selectedPreferenceTab = tab
        // Every other tab entry is a fresh visit to the grid, never a stale
        // utility page left open from last time.
        utilities.selectedUtilityDetail = nil
    }

    /// What the first Escape press inside Settings does. Leaving the utility
    /// page before closing is the owner's choice (audit/12-settings-restructure.md):
    /// Esc used to close the window from one level deep, which is how someone
    /// loses their place. Pure so the ladder is pinned by test.
    enum EscapeOutcome: Equatable { case backToGrid, close }
    nonisolated static func escapeOutcome(hasOpenUtility: Bool) -> EscapeOutcome {
        hasOpenUtility ? .backToGrid : .close
    }

    /// Esc: back one level first, then close (keyboard users were previously
    /// trapped: no default button, invisible focus, no way out but the mouse).
    override func cancelOperation(_ sender: Any?) {
        switch Self.escapeOutcome(hasOpenUtility: utilities.selectedUtilityDetail != nil) {
        case .backToGrid:
            utilities.selectedUtilityDetail = nil
        case .close:
            performClose(nil)
        }
    }
}

// MARK: - Preference Tabs
// Raw values are part of the app's API surface: AppDelegate and the chat's
// "Add Key…" banner open tabs by index (e.g. showPreferencesWithTab(5) → AI).
// About is appended LAST (8) so every existing index is untouched.
//
// A tab whose controls moved inside a utility's own page (Desktop Switch) keeps
// its case and raw value: the sidebar no longer lists it, its deep link lands
// on the utility page instead (see `routedUtilityDetail`).
enum PreferenceTab: Int, CaseIterable {
    case general = 0
    case appearance = 1
    case utilities = 2
    case shortcuts = 3
    case commandPalette = 4
    case aiSettings = 5
    case desktopSwitch = 6
    case permissions = 7
    case about = 8

    var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Popover"
        case .utilities: return "Utilities"
        case .shortcuts: return "Shortcuts"
        case .commandPalette: return "Command Palette"
        case .aiSettings: return "AI"
        case .desktopSwitch: return "Desktop Switch"
        case .permissions: return "Permissions"
        case .about: return "About"
        }
    }

    /// Sidebar clusters (spacing-separated, no headers — the 600pt window
    /// has no room for label rows). Order here is the sidebar order; raw
    /// values above are the deep-link contract and never move with it.
    /// App: system behavior · Surfaces: the two visible surfaces + their
    /// keys · Features: single-feature configs · System: grants + identity.
    /// Desktop Switch is deliberately absent: it is reached by opening its
    /// utility card, so a sidebar row for it would be a second door to the same
    /// room (audit/12-settings-restructure.md). The enum case stays, and
    /// `routedUtilityDetail` keeps `showPreferencesWithTab(6)` working.
    /// Shortcuts is absent on purpose (audit/14 §6): the owner's rule is that a
    /// key lives on the page that owns it, so there is no central keys pane and
    /// no sidebar row for one. The case and its raw value stay, and
    /// `routedTab` sends every old deep link to General.
    static let groupedTabs: [[PreferenceTab]] = [
        [.general, .utilities],
        [.appearance, .commandPalette],
        [.aiSettings],
        [.permissions, .about],
    ]

    /// Deep-link index → the utility page that now owns it. Nil for every tab
    /// that still has its own sidebar pane.
    var routedUtilityDetail: UtilitySection? {
        switch self {
        case .desktopSwitch: return .edgeGlow
        default: return nil
        }
    }

    /// Deep-link index → the tab that now owns it, for panes that were retired
    /// rather than moved into a utility. Nil for every tab that still has its
    /// own sidebar pane.
    var routedTab: PreferenceTab? {
        switch self {
        case .shortcuts: return .general
        default: return nil
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape.fill"
        case .appearance: return "menubar.rectangle"
        case .utilities: return "slider.horizontal.3"
        case .shortcuts: return "keyboard"
        case .commandPalette: return "command.square.fill"
        case .aiSettings: return "sparkles"
        case .desktopSwitch: return "rectangle.lefthalf.inset.filled.arrow.left"
        case .permissions: return "lock.shield.fill"
        case .about: return "info.circle.fill"
        }
    }
}

struct PreferencesView: View {
    @ObservedObject var utilities: Utilities

    var body: some View {
            HStack(spacing: 0) {
            // Sidebar with icons
        VStack(spacing: 0) {
                // App Icon and Title
                VStack(spacing: 12) {
                    // Use actual Utilix app icon
                    if let appIcon = NSImage(named: "UtilixAppIcon") {
                        Image(nsImage: appIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: UXRadius.lg))
                    } else if let bundlePath = Bundle.main.path(forResource: "UtilixAppIcon", ofType: "png"),
                              let appIcon = NSImage(contentsOfFile: bundlePath) {
                        Image(nsImage: appIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: UXRadius.lg))
                    } else {
                        // Fallback to SF Symbol if icon not found
                        Image(systemName: "wrench.and.screwdriver.fill")
                            .font(.system(size: 48))
                            .foregroundColor(UXColors.ember)
                    }
                    
                    Text("Utilix")
                        .font(.title2)
                        .fontWeight(.bold)
                    
                    HStack(spacing: 4) {
                        Text(UtilixVersion.displayString)
                            .font(.caption)
                            .foregroundColor(.secondary)

                    }
                }
                .padding(.top, 30)
                .padding(.bottom, 20)
                
                Divider()
                    .padding(.horizontal, 16)
                
                // Tab Buttons, clustered with breathing room (groupedTabs:
                // 3x the row rhythm reads as intentional clusters, and the
                // 600pt window has no budget for label rows).
                VStack(spacing: UXSpacing.xs) {
                    ForEach(Array(PreferenceTab.groupedTabs.enumerated()), id: \.offset) { _, group in
                        ForEach(group, id: \.self) { tab in
                            SidebarTabButton(
                                icon: tab.icon,
                                title: tab.title,
                                isSelected: utilities.selectedPreferenceTab == tab
                            ) {
                                utilities.selectedPreferenceTab = tab
                            }
                        }
                        if group != PreferenceTab.groupedTabs.last {
                            // VStack adds xs above and below: 4 + 4 + 4 = 12
                            // (UXSpacing.md) of air between clusters.
                            Spacer()
                                .frame(height: UXSpacing.xs)
                        }
                    }
                }
                .padding(.horizontal, UXSpacing.sm)
                .padding(.top, UXSpacing.lg)
                
                Spacer()
            }
            .frame(width: 192)
            .background(Color(NSColor.controlBackgroundColor))
            
            Divider()
            
            // Content Area
            VStack(spacing: 0) {
            // Tab Content
            ScrollViewReader { proxy in
            ScrollView {
                    VStack(alignment: .leading, spacing: UXSpacing.xxl) {
                    // Top anchor. Without it the content ScrollView keeps its
                    // offset while the window is ordered out, so reopening
                    // Settings landed mid-pane ("it opens at the bottom").
                    Color.clear.frame(height: 0).id(Self.topAnchor)
                    switch utilities.selectedPreferenceTab {
                    case .general:
                        GeneralTab(utilities: utilities)
                    case .appearance:
                        AppearanceTab(utilities: utilities)
                    case .utilities:
                        // The grid is the list of doors; a utility's own page
                        // replaces it while that door is open. One drill level,
                        // with the back row at the top of every page
                        // (audit/12-settings-restructure.md).
                        if let detail = utilities.selectedUtilityDetail {
                            UtilityDetailPage(section: detail, utilities: utilities)
                        } else {
                            UtilitiesTab(utilities: utilities)
                        }
                    case .shortcuts:
                        // Reachable only by a direct write: every deep link routes
                        // index 3 to General (see `routedTab`). Kept so the switch
                        // stays exhaustive and a stray write can never leave the
                        // pane blank.
                        GeneralTab(utilities: utilities)
                    case .commandPalette:
                        CommandPaletteTab(utilities: utilities)
                    case .aiSettings:
                        AISettingsTab()
                    case .desktopSwitch:
                        // Reachable only by a direct write: every deep link
                        // routes index 6 to the Utilities tab with the Desktop
                        // Switch page open. Kept so the switch stays exhaustive
                        // and a stray write can never leave the pane blank.
                        UtilityDetailPage(section: .edgeGlow, utilities: utilities)
                    case .permissions:
                        PermissionsTab()
                    case .about:
                        AboutTab(utilities: utilities)
                    }
                }
                    .padding(32)
            }
            // Both boundaries of "a fresh visit": switching panes and
            // re-summoning the window. Re-scrolling on tab change is free
            // when the pane is already at the top.
            .onChange(of: utilities.selectedPreferenceTab) { _ in
                scrollToTop(proxy)
            }
            .onChange(of: utilities.selectedUtilityDetail) { _ in
                scrollToTop(proxy)
            }
            .onChange(of: utilities.settingsPresentationToken) { _ in
                scrollToTop(proxy)
            }
            }
            
            Spacer()
        }
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 700, minHeight: 600)
    }

    private static let topAnchor = "settings-content-top"

    private func scrollToTop(_ proxy: ScrollViewProxy) {
        proxy.scrollTo(Self.topAnchor, anchor: .top)
    }
}

struct SidebarTabButton: View {
    let icon: String
    let title: String
    let isSelected: Bool
    let action: () -> Void
    
    @State private var isHovered = false
    
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(isSelected ? .white : (isHovered ? UXColors.ember : .secondary))
                    .frame(width: 20)
                
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(isSelected ? .white : (isHovered ? UXColors.ember : .primary))
                    // Two lines max ("Command Palette"), tail-cut beyond that:
                    // the label column must never push the row past the
                    // sidebar frame and clip at the window edge.
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .fill(isSelected ? UXColors.ember : (isHovered ? UXColors.ember.opacity(0.1) : Color.clear))
            )
        }
        .buttonStyle(PlainButtonStyle())
        .onHover { hovering in
            withAnimation(UXAnimation.interactive) {
                isHovered = hovering
            }
        }
    }
}

struct GeneralTab: View {
    @ObservedObject var utilities: Utilities
    @StateObject private var launchAtLoginManager = LaunchAtLoginManager()
    @AppStorage("showNotifications") private var showNotifications = true

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xxl) {
            PrefSectionHeader(
                title: "General",
                subtitle: "Configure how Utilix behaves on your system"
            )

            // Settings
            PrefCard {
                PrefToggleRow(
                    icon: "arrow.up.circle.fill",
                    title: "Launch at Login",
                    // Persistent nag: the recommendation reads on every
                    // Settings visit until the grant lands (no modal, the
                    // app stays fully usable). Status re-reads on appear.
                    subtitle: launchAtLoginManager.isEnabled
                        ? "Automatically start Utilix when you log in"
                        : "Automatically start Utilix when you log in · recommended, so Utilix survives restarts",
                    showsDivider: true,
                    isOn: Binding(
                        get: { launchAtLoginManager.isEnabled },
                        set: { _ in launchAtLoginManager.toggle() }
                    )
                )

                PrefToggleRow(
                    icon: "bell.fill",
                    title: "Show Notifications",
                    subtitle: "Display notifications for utility actions",
                    isOn: $showNotifications
                )
            }
            .onAppear {
                launchAtLoginManager.checkCurrentStatus()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                // Back from System Settings with a fresh grant, flip the
                // login row without requiring a tab switch.
                launchAtLoginManager.checkCurrentStatus()
            }

            // App Surfaces, a segmented choice (not two toggles) so both
            // surfaces can never be off at once: at least one way back into
            // Utilix always stays live. Stacked (label above, picker full
            // width below): the three segments need ~330pt and a side-by-side
            // row clipped "Menu bar only" at narrow widths.
            PrefCard {
                VStack(alignment: .leading, spacing: UXSpacing.sm) {
                    HStack(spacing: UXSpacing.md) {
                        RoundedRectangle(cornerRadius: UXRadius.sm)
                            .fill(UXColors.ember)
                            .frame(width: 26, height: 26)
                            .overlay(
                                Image(systemName: "rectangle.on.rectangle")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(.white)
                            )
                        VStack(alignment: .leading, spacing: UXSpacing.xxs) {
                            Text("Show Utilix in")
                                .font(.body)
                                .lineLimit(1)
                            Text(utilities.interfaceMode.explainer)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: UXSpacing.sm)
                    }
                    Picker("", selection: $utilities.interfaceMode) {
                        ForEach(InterfaceMode.allCases, id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("App surfaces")
                }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.vertical, UXSpacing.md - 2)
            }

            // Menu-bar live title (opt-in): pomodoro countdown, keep-awake
            // dot, or next-meeting countdown beside the icon.
            PrefCard {
                PrefToggleRow(
                    icon: "dot.radiowaves.left.and.right",
                    title: "Live Menu-Bar Status",
                    subtitle: "Show timer or meeting countdown next to the icon",
                    isOn: Binding(
                        get: { utilities.menuBarLiveTitle },
                        set: { utilities.setMenuBarLiveTitle($0) }
                    )
                )
            }

            // Keyboard. This is all that is left of the retired Shortcuts tab
            // (audit/14 §6): the master switch, the two bulk actions, and the
            // one honest line. Every individual key lives on the page of the
            // utility that owns it, so there is nothing to list here.
            VStack(alignment: .leading, spacing: UXSpacing.md) {
                Text("Keyboard")
                    .font(.headline)

                PrefCard {
                    PrefToggleRow(
                        icon: "keyboard",
                        title: "Enable Global Shortcuts",
                        subtitle: "Allow Utilix to respond to keyboard shortcuts system-wide",
                        isOn: Binding(
                            get: { utilities.shortcutsEnabled },
                            set: { _ in utilities.toggleShortcuts() }
                        )
                    )
                }

                ShortcutBulkActions(utilities: utilities)

                Text("Each key is listed on the page of the utility it belongs to: open a utility in Utilities to change its keys. Changes take effect at once, and a key another app already owns is shown as taken.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()
        }
    }
}

/// Content-pattern ignore list (Maccy-style regexes): matching copies are
/// never recorded. Invalid patterns fail closed with an inline error.
struct ClipboardPatternCard: View {
    @ObservedObject var utilities: Utilities
    @State private var draft = ""
    @State private var error: String? = nil

    var body: some View {
        PrefRow(
            icon: "text.badge.xmark",
            title: "Ignored Content",
            subtitle: utilities.clipboardIgnorePatterns.isEmpty
                ? "Regexes never recorded, e.g. ^Bearer "
                : "\(utilities.clipboardIgnorePatterns.count) pattern\(utilities.clipboardIgnorePatterns.count == 1 ? "" : "s") skip matching copies",
            showsDivider: !utilities.clipboardIgnorePatterns.isEmpty || error != nil
        ) {
            HStack(spacing: 6) {
                TextField("Regex…", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 130)
                    .accessibilityLabel("Ignore pattern")
                    .onSubmit(add)
                Button("Add", action: add)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        if let error {
            PrefRow(icon: "exclamationmark.triangle.fill",
                    tint: UXStatus.danger,
                    title: error,
                    subtitle: nil,
                    showsDivider: !utilities.clipboardIgnorePatterns.isEmpty) {}
        }
        ForEach(utilities.clipboardIgnorePatterns, id: \.self) { pattern in
            PrefRow(
                icon: "xmark.circle",
                tint: UXStatus.danger,
                title: pattern,
                subtitle: "Matching copies aren't recorded",
                showsDivider: pattern != utilities.clipboardIgnorePatterns.last
            ) {
                Button("Remove") {
                    utilities.setClipboardIgnorePatterns(utilities.clipboardIgnorePatterns.filter { $0 != pattern })
                }
            }
        }
    }

    private func add() {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        guard ClipboardIgnore.isValidPattern(value) else {
            error = "“\(value)” isn't a valid regex, nothing added."
            return
        }
        guard !utilities.clipboardIgnorePatterns.contains(value) else {
            error = "That pattern is already ignored."
            return
        }
        error = nil
        draft = ""
        utilities.setClipboardIgnorePatterns(utilities.clipboardIgnorePatterns + [value])
    }
}

/// Toggle row in a standalone card (legacy shape kept for single-row uses).
struct SettingRow: View {
    let icon: String
    let title: String
    let description: String
    @Binding var isOn: Bool

    var body: some View {
        PrefCard {
            PrefToggleRow(icon: icon, title: title, subtitle: description, isOn: $isOn)
        }
    }
}

// MARK: - About (the single update home)

/// Settings → About: app identity + the ONLY update interface. Observes
/// `UpdateCenter.shared` (singleton survives Settings closing); renders
/// one status row per state, never opens windows/dialogs itself.
struct AboutTab: View {
    @ObservedObject var utilities: Utilities
    @ObservedObject private var updates = UpdateCenter.shared
    /// Bug-popover presentation (About bug icon + status-menu request).
    @State private var showingFeedbackPopover = false
    /// Local-diagnostics copy outcome: nil before the first tap, then the
    /// pasteboard's answer, so the button reports what actually happened.
    @State private var diagnosticsCopyResult: Bool? = nil
    /// Local-diagnostics failure line (copy refused, folder unopenable): shown
    /// in the card instead of a silent button, cleared by a successful retry.
    @State private var diagnosticsIssue: String? = nil
    /// Version-copy outcome for the identity card (nil = not asked yet).
    @State private var versionCopyResult: Bool? = nil
    /// This Mac's OS/arch/model/memory, read once on appear: it takes a sysctl
    /// read, which does not belong in `body`.
    @State private var machineLine = ""

    private var canUpdate: Bool { UpdateCenter.canCheckForUpdates() }

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xxl) {
            PrefSectionHeader(
                title: "About",
                subtitle: "App info, updates and support"
            )

            identityCard

            // Update status, the single update UI. One row per state;
            // notes live behind the info icon (hover/click/focus), never
            // inline, so the available row costs one line.
            PrefSectionHeader(
                title: "Software Update",
                subtitle: canUpdate ? "Always on — checks about every 12 hours and installs silently" : "Updates only work in the release build"
            )
            PrefCard {
                updateStatusRow
            }

            // Current version notes: compact one-liner so About is the
            // version source of truth (pending-update notes live behind
            // inline links above; post-update banner stays in the palette).
            // Hidden while the Updated row covers the same version's notes
            // (strict single-ⓘ: two popovers for one release read as a bug).
            let currentNotes = WhatsNew.items(for: UtilixVersion.short).map(\.text)
            let updatedRowOwnsNotes = UpdateCenter.updatedRowCoversNotes(state: updates.state,
                                                                         runningVersion: UtilixVersion.short)
            if !currentNotes.isEmpty, !updatedRowOwnsNotes {
                PrefCard {
                    PrefRow(icon: "sparkles",
                            title: "What's new in \(UtilixVersion.short)",
                            subtitle: currentNotes.prefix(2).joined(separator: " · ")) {
                        HStack(spacing: UXSpacing.xs) {
                            UpdateNotesInfoButton(version: UtilixVersion.short,
                                                  notes: currentNotes,
                                                  isFallback: !WhatsNew.hasNotes(for: UtilixVersion.short))
                            if let url = WhatsNew.releaseURL(for: UtilixVersion.short) {
                                Link("Release Notes ↗", destination: url)
                            }
                        }
                    }
                }
            }

            helpSection

            diagnosticsSection

            // Anonymous usage counts: installs + daily opens + version, tied
            // to a random ID. No personal data. Opt-out, default ON; the
            // choice survives Settings resets.
            PrefSectionHeader(
                title: "Privacy",
                subtitle: "What gets counted, and the switch to stop it"
            )
            PrefCard {
                PrefRow(icon: "chart.bar",
                        title: "Anonymous Usage Counts",
                        subtitle: "Daily opens + app version, random ID only") {
                    Toggle("", isOn: Binding(
                        get: { UsagePulse.isEnabled() },
                        set: { UsagePulse.setEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .accessibilityLabel("Anonymous usage counts")
                    .accessibilityHint("Counts daily opens and app version under a random ID. Off sends nothing.")
                }
            }

            // Your Data (moved from General: backup, restore, and erases
            // describe this install's data lifecycle, so they live with
            // updates, privacy, and notes under About).
            PrefSectionHeader(
                title: "Your Data",
                subtitle: "Back up, restore, or erase this install"
            )
            DataManagementCard(utilities: utilities)

            Spacer()
        }
        .onAppear {
            // markUpdateSeen: About appearing means a background-found
            // update is now seen (clears badge/notification state).
            UpdateCenter.shared.markUpdateSeen()
            // This Mac, read once (sysctl on appear, never in `body`).
            if machineLine.isEmpty {
                machineLine = FeedbackReporter.liveMachineSummary()
            }
            // A fresh visit re-arms the copy actions: the last visit's
            // confirmation is about a pasteboard that may have changed since.
            versionCopyResult = nil
            diagnosticsCopyResult = nil
            diagnosticsIssue = nil
            // Consume a status-menu bug-report request that arrived
            // before About mounted (the onChange below only fires while
            // observed — appear covers the unmounted order).
            if utilities.settingsFeedbackRequested {
                utilities.settingsFeedbackRequested = false
                showingFeedbackPopover = true
            }
        }
        .onChange(of: utilities.settingsFeedbackRequested) { requested in
            // Status-menu "Report a Bug…" while About is up: pop the
            // same bug form the About icon owns.
            if requested {
                utilities.settingsFeedbackRequested = false
                showingFeedbackPopover = true
            }
        }
    }

    // MARK: - Identity (the hero card)
    //
    // Layout follows the About pane of a menu-bar app that does this well
    // (Ice, github.com/jordanbaird/Ice — `AboutSettingsPane.swift`: hero
    // identity, then the update controls, then a credits/link row), adapted to
    // a Settings pane at this window's width: same order of information, no
    // 225pt hero art, all type and color from the shared tokens.
    //
    // Everything a support note needs at a glance: icon, name, version,
    // copyright, the copy-version action, and the credit line for the one
    // third-party component the app ships. Type comes from UXFont and color
    // from the system's adaptive roles — Settings cards are adaptive, so the
    // dark-chrome text tokens would be white-on-white in light mode; ember
    // stays the only accent.

    /// Links this card offers. Both are pinned by test against the repo and
    /// project the app already links elsewhere, so neither can drift (and the
    /// PRIVATE source repo is never the one linked here).
    static let repositoryURL = "https://github.com/bunnysayzz/utilix"
    static let sparkleURL = "https://sparkle-project.org"

    /// Named asset first (app bundle), then the SPM resource file (the plain
    /// test host has no main-bundle images). Nil = the symbol fallback shows.
    static func appIcon() -> NSImage? {
        if let named = NSImage(named: "UtilixAppIcon") { return named }
        if let path = Bundle.main.path(forResource: "UtilixAppIcon", ofType: "png") {
            return NSImage(contentsOfFile: path)
        }
        return nil
    }

    private var identityCard: some View {
        PrefCard {
            HStack(alignment: .center, spacing: UXSpacing.lg) {
                appIconTile

                VStack(alignment: .leading, spacing: UXSpacing.xs) {
                    HStack(spacing: UXSpacing.sm) {
                        Text("Utilix")
                            .font(UXFont.title())
                            .lineLimit(1)
                        versionPill
                    }
                    Text(UtilixVersion.copyright)
                        .font(UXFont.caption())
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: UXSpacing.sm)

                copyVersionButton
            }
            .padding(.horizontal, UXSpacing.lg)
            .padding(.vertical, UXSpacing.lg)

            Divider()
                .padding(.leading, UXSpacing.lg + 26 + UXSpacing.md)

            PrefRow(icon: "shippingbox",
                    title: "Acknowledgements",
                    subtitle: "In-app updates by Sparkle, the open-source update framework") {
                linkAction(title: "Sparkle", url: URL(string: AboutTab.sparkleURL),
                           help: "Open the Sparkle project site")
            }
        }
    }

    /// The app icon at hero size, with the same fallback chain the sidebar uses
    /// (named asset → bundle PNG → symbol) and a hairline edge so a light icon
    /// on a light card still reads as a tile.
    private var appIconTile: some View {
        Group {
            if let icon = AboutTab.appIcon() {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "wrench.and.screwdriver.fill")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundColor(UXColors.ember)
            }
        }
        .frame(width: 64, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: UXRadius.lg))
        .overlay(
            RoundedRectangle(cornerRadius: UXRadius.lg)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        )
        .accessibilityHidden(true)
    }

    /// Marketing version only (never the build: VersionDisplayTests pins that)
    /// in a quiet keycap pill, so it reads as a fact and the app NAME keeps the
    /// hero's weight.
    private var versionPill: some View {
        Text(UtilixVersion.displayString)
            .font(UXFont.shortcut())
            .monospacedDigit()
            .foregroundColor(.secondary)
            .lineLimit(1)
            .padding(.horizontal, UXSpacing.sm)
            .padding(.vertical, UXSpacing.xxs + 1)
            .background(
                RoundedRectangle(cornerRadius: UXRadius.xs)
                    .fill(Color.secondary.opacity(0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: UXRadius.xs)
                    .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
            )
            .accessibilityLabel(UtilixVersion.displayString)
    }

    /// Copy the version for a support note. Reports its own outcome instead of
    /// flashing and forgetting (same shape as the diagnostics copy): copied,
    /// refused, or still to be asked.
    private var copyVersionButton: some View {
        rowAction(title: versionCopyLabel,
                  icon: versionCopyIcon,
                  tint: versionCopyTint,
                  help: versionCopyHelp) {
            versionCopyResult = AboutTab.copyToPasteboard(UtilixVersion.copyText)
        }
    }

    private var versionCopyLabel: String {
        switch versionCopyResult {
        case .none: return "Copy version"
        case .some(true): return "Copied"
        case .some(false): return "Couldn't copy"
        }
    }

    private var versionCopyIcon: String {
        switch versionCopyResult {
        case .none: return "doc.on.doc"
        case .some(true): return "checkmark"
        case .some(false): return "exclamationmark.triangle"
        }
    }

    private var versionCopyTint: Color {
        switch versionCopyResult {
        case .none: return UXColors.ember
        case .some(true): return UXStatus.active
        case .some(false): return UXStatus.danger
        }
    }

    private var versionCopyHelp: String {
        versionCopyResult == false
            ? "The clipboard refused. Tap to try again"
            : "Copy \"\(UtilixVersion.copyText)\" for a support note"
    }

    /// Pasteboard write with the answer, so a row action can say what happened.
    static func copyToPasteboard(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    // MARK: - Help & Feedback
    //
    // Three rows, one job each (a single row used to carry every action, which
    // is what read as broken once the window narrowed): the bug form stays
    // in-app and anonymous, ideas and the source open on GitHub in the browser.
    // Reports file via FeedbackReporter + workers/feedback/, no login.

    private var helpSection: some View {
        VStack(alignment: .leading, spacing: UXSpacing.md) {
            PrefSectionHeader(
                title: "Help & Feedback",
                subtitle: "Bugs file in-app and anonymously · ideas and source open on GitHub"
            )
            PrefCard {
                PrefRow(icon: "sparkles",
                        title: "Welcome Tour",
                        subtitle: "Replay the first-run tour, shortcut and permissions included",
                        showsDivider: true) {
                    rowAction(title: "Show",
                              icon: "play.circle",
                              help: "Show the welcome tour again") {
                        MainActor.assumeIsolated {
                            WelcomeTourWindowController.shared.showAgain(
                                utilities: utilities,
                                openPalette: {
                                    CommandPaletteController.shared?
                                        .showPaletteForUpdateShowcase()
                                })
                        }
                    }
                }

                PrefRow(icon: FeedbackKind.bug.icon,
                        title: "Report a Bug",
                        subtitle: "Anonymous · no account · diagnostics attached",
                        showsDivider: true) {
                    rowAction(title: "Report",
                              icon: "paperplane.fill",
                              help: "Open the anonymous bug report form") {
                        showingFeedbackPopover = true
                    }
                    .popover(isPresented: $showingFeedbackPopover) {
                        FeedbackPopoverView(onDismiss: { showingFeedbackPopover = false })
                    }
                }

                PrefRow(icon: FeedbackKind.feature.icon,
                        title: "Suggest an Idea",
                        subtitle: "Opens a GitHub issue form in your browser",
                        showsDivider: true) {
                    linkAction(title: "Open GitHub",
                               url: URL(string: FeedbackReporter.ideasURLString),
                               help: "Suggest an idea on GitHub")
                }

                PrefRow(icon: "chevron.left.forwardslash.chevron.right",
                        title: "Source & Releases",
                        subtitle: "Every version, the changelog and the issue tracker") {
                    linkAction(title: "Open GitHub",
                               url: URL(string: AboutTab.repositoryURL),
                               help: "Open the Utilix repository on GitHub")
                }
            }
        }
    }

    // MARK: - Diagnostics (this Mac + the local report)
    //
    // The facts a user can read out or hand over: the exact machine line the
    // bug report's diagnostics block carries (same source, so the two can
    // never disagree) plus the two local actions. Nothing here touches the
    // network unless the user sends the report themselves.

    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: UXSpacing.md) {
            PrefSectionHeader(
                title: "Diagnostics",
                subtitle: "Nothing leaves your Mac unless you send it"
            )
            PrefCard {
                PrefRow(icon: "laptopcomputer",
                        title: "This Mac",
                        subtitle: machineLine.isEmpty ? nil : machineLine,
                        showsDivider: true) {}

                PrefRow(icon: "stethoscope",
                        title: "Copy Diagnostics",
                        subtitle: "Version facts, permission states and the recent log, nothing personal",
                        showsDivider: true) {
                    rowAction(title: diagnosticsCopyResult == true ? "Copied" : "Copy",
                              icon: diagnosticsCopyResult == true ? "checkmark" : "doc.on.clipboard",
                              tint: diagnosticsCopyResult == true ? UXStatus.active : UXColors.ember,
                              help: "Copy the diagnostics to the clipboard") {
                        diagnosticsCopyResult = DiagnosticsReport.copyToClipboard()
                        diagnosticsIssue = diagnosticsCopyResult == true
                            ? nil
                            : "The clipboard refused. Use Show in Finder instead."
                    }
                }

                PrefRow(icon: "folder",
                        title: "Diagnostics Folder",
                        subtitle: "The crash and hang reports macOS collects for Utilix") {
                    rowAction(title: "Show in Finder",
                              icon: "arrow.up.forward.square",
                              help: "Reveal the diagnostics folder in Finder") {
                        // Success clears a stale failure line: an error that
                        // no longer applies must not stay on screen.
                        if DiagnosticsReport.revealFolder() {
                            diagnosticsIssue = nil
                        } else {
                            diagnosticsIssue = "Couldn't open the diagnostics folder. Try again."
                        }
                    }
                }

                if let diagnosticsIssue {
                    PrefRow(icon: "exclamationmark.triangle.fill",
                            tint: UXStatus.danger,
                            title: "Couldn't finish",
                            subtitle: diagnosticsIssue) {}
                }
            }
        }
    }

    // MARK: - Row actions (one button language for this pane)

    /// Capsule action for a row's trailing slot: icon + label, one hit target,
    /// tooltip and VoiceOver label, and a fixed size so a narrow window
    /// compresses the row's TEXT first (the squeeze this pane used to show when
    /// five controls shared one row).
    private func rowAction(title: String,
                           icon: String,
                           tint: Color = UXColors.ember,
                           help: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: UXSpacing.xs) {
                Image(systemName: icon)
                Text(title)
            }
        }
        .buttonStyle(UXSecondaryButtonStyle(tint: tint))
        .fixedSize(horizontal: true, vertical: false)
        .help(help)
        .accessibilityLabel(title)
        .accessibilityHint(help)
    }

    /// External link as the same capsule (a real button, so the whole control
    /// shares one hit target). Nil URL renders nothing — never a dead link.
    @ViewBuilder
    private func linkAction(title: String,
                            icon: String = "arrow.up.forward.square",
                            url: URL?,
                            help: String) -> some View {
        if let url {
            Button { NSWorkspace.shared.open(url) } label: {
                HStack(spacing: UXSpacing.xs) {
                    Image(systemName: icon)
                    Text(title)
                }
            }
            .buttonStyle(UXSecondaryButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .help(help)
            .accessibilityLabel(title)
            .accessibilityHint(help)
        }
    }

    // MARK: - Status row (one per UpdateCenter.State)
    //
    // One button language per role (DESIGN.md): the single primary action
    // per state is the white pill (Update Now / Install Now); every
    // secondary check action is the same secondary capsule (Check Now /
    // Check Again / Retry); progress states show spinners/bars + at most
    // one icon-only ghost (cancel); .updated shows a non-interactive
    // StatusBadge, never a dead button. Every trailing stack is
    // fixed-size so narrow widths compress the LABEL first, never the
    // controls (the .updated triple of info + Installed + Check Again is
    // what used to squeeze/overlap — the badge is ~70pt vs ~110pt chip).

    /// Secondary check action (Check Now / Check Again / Retry): one shared
    /// capsule so the three never drift apart again.
    private func checkButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: UXSpacing.xs) {
                Image(systemName: icon)
                Text(title)
            }
        }
        .buttonStyle(UXSecondaryButtonStyle())
        .disabled(!canUpdate || updates.isChecking)
        .help(canUpdate ? "Check for a new version now" : "Updates only work in the release build")
        .accessibilityLabel(title == "Retry" ? "Retry update check" : "Check for updates \(title == "Check Now" ? "now" : "again")")
    }

    @ViewBuilder
    private var updateStatusRow: some View {
        switch updates.state {
        case .idle:
            PrefRow(icon: "arrow.down.circle", title: "Check for Updates", subtitle: lastCheckSummary()) {
                checkButton(title: "Check Now", icon: "arrow.down.circle") {
                    UpdateCenter.shared.checkForUpdates()
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        case .checking:
            PrefRow(icon: "arrow.triangle.2.circlepath", title: "Checking for updates…", subtitle: "Contacting the update server") {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Checking for updates")
            }
        case .upToDate:
            PrefRow(icon: "checkmark.seal", tint: UXStatus.active, title: "You're up to date", subtitle: lastCheckSummary()) {
                checkButton(title: "Check Again", icon: "arrow.down.circle") {
                    UpdateCenter.shared.checkForUpdates()
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        case .available(let version, let notes):
            // Strict single-ⓘ: pending-version notes get an inline Release
            // Notes link (same as the current-version card), never a second
            // ⓘ popover. The tab's one ⓘ lives on the current-version card.
            PrefRow(icon: "arrow.down.circle", title: "Update Available, Version \(version)", subtitle: "Ready when you are") {
                HStack(spacing: UXSpacing.xs) {
                    if !notes.isEmpty, let url = WhatsNew.releaseURL(for: version) {
                        Link("Release Notes ↗", destination: url)
                    }
                    Button("Update Now") { UpdateCenter.shared.installAvailableUpdate() }
                        .buttonStyle(UXPrimaryButtonStyle())
                        .accessibilityLabel("Download and install version \(version) now")
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        case .infoAvailable(let version, _):
            // Info-only feed item: no payload, so no Install, Learn More
            // opens the linked page instead. Never a dead Update Now.
            // Same single-ⓘ rule as .available: inline link, no popover.
            PrefRow(icon: "info.circle", title: "Update Available, Version \(version)", subtitle: "See the announcement for details") {
                HStack(spacing: UXSpacing.xs) {
                    if let url = UpdateCenter.shared.availableInfoURL ?? WhatsNew.releaseURL(for: version) {
                        Link("Learn More ↗", destination: url)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        case .downloading(let progress):
            PrefRow(icon: "arrow.down.circle", title: "Downloading… \(Int((progress * 100).rounded()))%", subtitle: "The update is on its way") {
                HStack(spacing: UXSpacing.xs) {
                    // Flexible bar (120 floor, not fixed): at narrow widths
                    // the bar shrinks instead of pushing the cancel ghost
                    // out of the card.
                    ProgressView(value: progress)
                        .frame(minWidth: 80, idealWidth: 120, maxWidth: 140)
                        .accessibilityLabel("Downloading update, \(Int((progress * 100).rounded())) percent")
                    // Icon-only cancel (the text chip cost a full row of
                    // width): same action + disabled honesty, ghost style.
                    UXGhostIconButton(
                        icon: "xmark",
                        size: 11,
                        help: canUpdate ? "Stop the download" : "Updates only work in the release build",
                        accessibilityLabel: "Cancel the update download"
                    ) {
                        UpdateCenter.shared.cancelDownload()
                    }
                    .disabled(!canUpdate)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        case .extracting:
            PrefRow(icon: "checkmark.seal", title: "Verifying update…", subtitle: "Checking the download is genuine") {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Verifying update")
            }
        case .readyToInstall(let version):
            PrefRow(icon: "arrow.down.circle", title: version.isEmpty ? "Update ready to install" : "Update \(version) ready to install", subtitle: "Verified, installs and relaunches automatically") {
                Button("Install Now") { UpdateCenter.shared.installAvailableUpdate() }
                    .buttonStyle(UXPrimaryButtonStyle())
                    .accessibilityLabel("Install the downloaded update now")
                    .fixedSize(horizontal: true, vertical: false)
            }
        case .installing:
            PrefRow(icon: "gearshape", title: "Installing…", subtitle: "Utilix will relaunch automatically") {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Installing update")
            }
        case .updated(let version):
            // Post-update confirmation: names what landed + its notes
            // behind the same (i) control, so About answers "what changed"
            // without another check. StatusBadge (not a disabled chip):
            // nothing left to do, and a dead button reads as broken. A live
            // Update Now here would lie (no reply is held post-relaunch, it
            // would re-check) — Check Again is the honest action.
            PrefRow(icon: "checkmark.seal.fill", tint: UXStatus.active, title: "Updated to \(version)", subtitle: "You're on the latest version") {
                HStack(spacing: UXSpacing.xs) {
                    let updatedNotes = UpdateCenter.restoredNotes(for: version)
                    UpdateNotesInfoButton(version: version,
                                          notes: updatedNotes.isEmpty ? WhatsNew.featureTour.map(\.text) : updatedNotes,
                                          isFallback: updatedNotes.isEmpty || !WhatsNew.hasNotes(for: version))
                    StatusBadge(text: "Installed", tint: UXStatus.active)
                    checkButton(title: "Check Again", icon: "arrow.down.circle") {
                        UpdateCenter.shared.checkForUpdates()
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        case .failed(let message):
            PrefRow(icon: "exclamationmark.triangle.fill", tint: UXStatus.danger, title: "Update didn't finish", subtitle: message) {
                checkButton(title: "Retry", icon: "arrow.clockwise") {
                    UpdateCenter.shared.retry()
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private func lastCheckSummary() -> String? {
        guard let date = updates.lastCheckDate else { return nil }
        let when = date.formatted(date: .omitted, time: .shortened)
        let base = updates.lastCheckFoundUpdate ? "Last checked \(when)" : "Last checked \(when), nothing new"
        // Background-attempt suffix (silent path observability): the manual
        // row stays the sentence; a background attempt only appends when it
        // exists, so "no background attempt yet" reads exactly as before.
        // Failed attempts phrase as still-checking ("will retry"), never as
        // an error (the failed row + Retry belong to manual taps only).
        guard let attemptDate = updates.lastBackgroundAttemptDate,
              let outcome = updates.lastBackgroundAttemptOutcome else { return base }
        let attemptWhen = attemptDate.formatted(date: .omitted, time: .shortened)
        if outcome == "failed" {
            return "\(base) · background check \(attemptWhen), will retry"
        }
        return "\(base) · background check \(attemptWhen), nothing new"
    }
}

// MARK: - Update notes info button (compact hover card)

/// The `(ⓘ)` next to update rows and the What's New card: notes live here,
/// never inline, so rows cost one line. Hover reveals the card (debounced
/// so edge brushes don't flicker); click / Enter / VoiceOver toggles it for
/// users without hover. Esc or mouse-leave closes. The card caps at 4
/// bullets + a Release Notes link, full changelog is one click away on
/// GitHub. Owns its own `@State showNotes` (never a shared binding): two
/// ⓘ buttons on one screen sharing one flag toggle each other.
/// `isFallback` labels the generic-tour card honestly ("Highlights" +
/// why) instead of pretending they're version notes.
struct UpdateNotesInfoButton: View {
    let version: String
    let notes: [String]
    var isFallback = false
    @State private var showNotes = false
    @State private var hoverTask: Task<Void, Never>?

    var body: some View {
        Button(action: { showNotes.toggle() }) {
            Image(systemName: "info.circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show what's new in version \(version)")
        .accessibilityLabel("Show what's new in version \(version)")
        .accessibilityHint("Opens the release notes summary")
        .onHover { hovering in
            hoverTask?.cancel()
            if hovering {
                hoverTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard !Task.isCancelled else { return }
                    showNotes = true
                }
            } else {
                hoverTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    guard !Task.isCancelled else { return }
                    showNotes = false
                }
            }
        }
        .popover(isPresented: $showNotes, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: UXSpacing.xs) {
                Text(isFallback ? "Highlights" : "What's new in \(version)")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                if isFallback {
                    Text("Full notes for this version aren't bundled, these are the app highlights.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(notes.prefix(4).enumerated()), id: \.offset) { _, note in
                    HStack(alignment: .top, spacing: UXSpacing.xs) {
                        Text("•")
                            .foregroundColor(.secondary)
                        Text(note)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.caption)
                    .foregroundColor(.secondary)
                }
                if let url = WhatsNew.releaseURL(for: version) {
                    Link("Release Notes ↗", destination: url)
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(UXColors.ember)
                        .accessibilityLabel("Open full release notes for version \(version)")
                }
            }
            .padding(UXSpacing.md)
            .frame(width: 280)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("What's new in version \(version)")
        }
    }
}

/// Export / Import / Reset. Previously `exportAllData`/`importData` had zero
/// UI callers (dead safety net). Export writes inside AppSupport then reveals
/// in Finder; import validates version + reports per-store counts; reset is
/// 3-way (settings-only / data-only / everything), confirm-first, so a prefs
/// reset can never wipe user data and vice versa.
struct DataManagementCard: View {
    @ObservedObject var utilities: Utilities
    @State private var showingImporter = false
    @State private var showingSettingsResetConfirm = false
    @State private var showingDataResetConfirm = false
    @State private var showingFullResetConfirm = false
    @State private var statusText: String? = nil
    /// A backup/restore in flight. The label names the store being written and
    /// the flag is what the worker polls. One at a time (the buttons disable
    /// while it runs), so two transfers cannot interleave their writes.
    @State private var transferLabel: String? = nil
    @State private var transferCancel: WorkCancellation? = nil

    private var isTransferring: Bool { transferLabel != nil }

    /// Runs a store operation on a utility queue with a cancel flag, keeps the
    /// progress line updated, and reports back on main. Both callers used to do
    /// their whole job synchronously on the button (audit FS1), which froze the
    /// Settings window for the duration of a large export or restore. `work`
    /// returns the line to show when it finishes.
    private func startTransfer(_ initialLabel: String,
                               _ work: @escaping (WorkCancellation, @escaping (String) -> Void) -> String?) {
        guard !isTransferring else { return }
        let cancel = WorkCancellation()
        transferCancel = cancel
        transferLabel = initialLabel
        DispatchQueue.global(qos: .utility).async {
            let result = work(cancel) { name in
                DispatchQueue.main.async {
                    // Guarded by identity: a finished transfer must not let a
                    // late progress hop overwrite the next one's label.
                    guard transferCancel === cancel else { return }
                    transferLabel = "\(initialLabel)  \(name)"
                }
            }
            DispatchQueue.main.async {
                guard transferCancel === cancel else { return }
                transferLabel = nil
                transferCancel = nil
                statusText = result
                refreshChatStorage()
            }
        }
    }

    /// Plain-language result of a restore. A cancelled restore and a failed one
    /// used to share one message, so the user could not tell a stop from a
    /// write error (audit FS3). Pure, unit-tested.
    static func restoreStatus(for report: MemoryManager.DataImportReport) -> String {
        let imported = report.imported.values.reduce(0, +)
        let skipped = report.skipped.values.reduce(0, +)
        let rejected = report.rejected
        if report.cancelled {
            // Merges are per-store and already written, so say what landed
            // rather than implying the restore was undone.
            return imported == 0
                ? "Restore cancelled before anything was applied."
                : "Restore stopped early, \(imported) items applied so far, relaunch to apply"
        }
        if imported == 0, skipped == 0, !rejected.isEmpty {
            // Nothing applied: every present store was wrong-shaped. Existing
            // data is untouched (kept), say exactly that instead of
            // "Imported 0 items".
            let names = rejected.keys.sorted().joined(separator: ", ")
            return "Nothing imported (\(names) not Utilix entries), your data is unchanged"
        }
        var tail = skipped > 0 ? " (\(skipped) bad entries skipped)" : ""
        if !rejected.isEmpty {
            tail += " (\(rejected.keys.sorted().joined(separator: ", ")) not Utilix entries, kept existing)"
        }
        return "Imported \(imported) items" + tail + ", relaunch to apply"
    }

    /// Cached meter (chatStoreSize stats every stored chat image, file I/O that
    /// must never run in `body`). Refreshed on appear + after mutations, and on
    /// a utility queue: enumerating that directory on the main thread made the
    /// About tab wait on disk before it could paint. The store's SQLite reads
    /// are serialized on its own connection queue, so the whole call is safe
    /// off-main; only the resulting string hops back.
    @State private var chatStorageText: String = ChatStorageMeter.storageSubtitle(jsonBytes: 0, imageBytes: 0)
    /// Request identity: two refreshes can overlap on the utility queue, and the
    /// older one must not clobber the newer reading when it lands last.
    @State private var chatStorageRequest = 0

    private func refreshChatStorage() {
        chatStorageRequest += 1
        let request = chatStorageRequest
        DispatchQueue.global(qos: .utility).async {
            let size = MemoryManager.shared.chatStoreSize()
            let text = ChatStorageMeter.storageSubtitle(jsonBytes: size.jsonBytes, imageBytes: size.imageBytes)
            DispatchQueue.main.async {
                guard request == chatStorageRequest else { return }
                chatStorageText = text
            }
        }
    }

    var body: some View {
        PrefCard {
            PrefRow(icon: "square.and.arrow.up",
                    title: "Back Up Data",
                    subtitle: "Export clipboard, snippets, QR, files, chats, notes, and settings to one JSON file (cleartext, store it somewhere safe)") {
                Button("Export…") {
                    // Panel on main (it is main-thread UI), then the build and
                    // write off-main with a progress line and a cancel.
                    guard let url = MemoryManager.shared.chooseExportDestination() else {
                        statusText = "Export cancelled before choosing a destination."
                        return
                    }
                    startTransfer("Exporting…") { cancel, progress in
                        let ok = MemoryManager.shared.writeExport(
                            to: url,
                            progress: progress,
                            isCancelled: { cancel.isCancelled })
                        if cancel.isCancelled {
                            return "Export cancelled. Nothing was written."
                        }
                        guard ok else {
                            return "Export failed. Check disk space and try again."
                        }
                        DispatchQueue.main.async {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                        return "Exported \(url.lastPathComponent)"
                    }
                }
                .disabled(isTransferring)
            }
            PrefRow(icon: "square.and.arrow.down",
                    title: "Restore Data",
                    subtitle: "Import a Utilix export (format v2/v3). Overwrites current data, export first",
                    showsDivider: true) {
                Button("Import…") { showingImporter = true }
                    .disabled(isTransferring)
            }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
                guard case .success(let url) = result else { return }
                startTransfer("Restoring…") { cancel, progress in
                    let report = MemoryManager.shared.importData(
                        from: url,
                        progress: progress,
                        isCancelled: { cancel.isCancelled })
                    return Self.restoreStatus(for: report)
                }
            }
            if let transferLabel {
                PrefRow(icon: "arrow.triangle.2.circlepath",
                        title: "Working",
                        subtitle: transferLabel,
                        showsDivider: true) {
                    HStack(spacing: UXSpacing.sm) {
                        ProgressView()
                            .controlSize(.small)
                        Button("Cancel") { transferCancel?.cancel() }
                    }
                }
            }
            PrefRow(icon: "bubble.left.and.bubble.right",
                    title: "Chat Storage",
                    subtitle: chatStorageText,
                    showsDivider: statusText != nil) {
                Button("Reveal") {
                    NSWorkspace.shared.open(MemoryManager.shared.appSupportURL)
                }
            }
            .onAppear(perform: refreshChatStorage)
            if let statusText {
                // Static short title, dynamic detail in the wrapping
                // subtitle: a 1-line title cut the action ("relaunch…").
                PrefRow(icon: "info.circle",
                        title: "Last Action",
                        subtitle: statusText) {
                    Button("Reveal") {
                        NSWorkspace.shared.open(MemoryManager.shared.appSupportURL)
                    }
                }
            }
            PrefRow(icon: "trash",
                    tint: UXStatus.danger,
                    title: "Reset Settings",
                    subtitle: "Back to defaults. Your clipboard, snippets, chats, and files stay") {
                Button("Reset Settings…") { showingSettingsResetConfirm = true }
                    .foregroundColor(UXStatus.danger)
            }
            .confirmationDialog("Reset settings to defaults?", isPresented: $showingSettingsResetConfirm, titleVisibility: .visible) {
                Button("Reset Settings", role: .destructive) {
                    utilities.resetSettingsToDefaults()
                    statusText = "Settings reset, your data is untouched"
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Toggles, appearance, shortcuts, palette, AI options, Desktop Switch, and per-feature options go back to defaults. Clipboard, snippets, QR, files, chats, and notes are kept. Saved API keys are kept.")
            }
            PrefRow(icon: "trash",
                    tint: UXStatus.danger,
                    title: "Erase User Data",
                    subtitle: "Clears clipboard, snippets, QR, files, chats, notes. Settings stay",
                    showsDivider: statusText != nil) {
                Button("Erase Data…") { showingDataResetConfirm = true }
                    .foregroundColor(UXStatus.danger)
            }
            .confirmationDialog("Erase all Utilix data?", isPresented: $showingDataResetConfirm, titleVisibility: .visible) {
                Button("Erase Data", role: .destructive) {
                    utilities.resetUserData()
                    statusText = "All data erased, settings kept"
                    refreshChatStorage()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Every clipboard item, snippet, QR code, file record, chat, and note will be removed. Settings are kept.")
            }
            PrefRow(icon: "trash",
                    tint: UXStatus.danger,
                    title: "Erase Everything",
                    subtitle: "Settings + data. Saved API keys are kept",
                    showsDivider: false) {
                Button("Erase All…") { showingFullResetConfirm = true }
                    .foregroundColor(UXStatus.danger)
            }
            .confirmationDialog("Erase everything?", isPresented: $showingFullResetConfirm, titleVisibility: .visible) {
                Button("Erase Everything", role: .destructive) {
                    utilities.resetEverything()
                    statusText = "Everything erased"
                    refreshChatStorage()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Settings (including shortcuts, palette, AI options, Desktop Switch) and all data will be removed. Saved API keys are kept, remove them under AI Settings.")
            }
        }
    }
}

struct AppearanceTab: View {
    @ObservedObject var utilities: Utilities
    @State private var isDragging = false
    @State private var isActivelyDragging = false
    
    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xxl) {
            PrefSectionHeader(
                title: "Popover",
                subtitle: "Size and scale of the menu-bar popover"
            )

            // Settings
            PrefCard {
                PrefSliderRow(
                    icon: "arrow.left.and.right",
                    title: "Popover Width",
                    subtitle: "Adjust the width of the utilities menu",
                    valueText: "\(Int(utilities.popoverWidth)) px",
                    showsDivider: true
                ) {
                    Slider(
                        value: Binding(
                            get: { utilities.popoverWidth },
                            set: { newValue in
                                utilities.updatePopoverAppearance(width: newValue, height: utilities.popoverHeight, textScale: utilities.textScaleFactor)
                            }
                        ),
                        in: 200...400,
                        step: 10,
                        onEditingChanged: { editing in
                            isActivelyDragging = editing
                            if editing {
                                isDragging = true
                                showPopoverPreview()
                                enablePreviewMode()
                            } else {
                                // Edit done: restore transient dismissal AND
                                // take the preview popover down (it used to
                                // linger), and clear the drag flag so a later
                                // onDisappear can't hide a manually opened one.
                                disablePreviewMode()
                                hidePopoverPreview()
                                isDragging = false
                            }
                        }
                    )
                }

                PrefSliderRow(
                    icon: "arrow.up.and.down",
                    title: "Popover Height",
                    subtitle: "Adjust the height of the utilities menu",
                    valueText: "\(Int(utilities.popoverHeight)) px",
                    showsDivider: true
                ) {
                    Slider(
                        value: Binding(
                            get: { utilities.popoverHeight },
                            set: { newValue in
                                utilities.updatePopoverAppearance(width: utilities.popoverWidth, height: newValue, textScale: utilities.textScaleFactor)
                            }
                        ),
                        in: 250...600,
                        step: 10,
                        onEditingChanged: { editing in
                            isActivelyDragging = editing
                            if editing {
                                isDragging = true
                                showPopoverPreview()
                                enablePreviewMode()
                            } else {
                                // Edit done: restore transient dismissal AND
                                // take the preview popover down (it used to
                                // linger), and clear the drag flag so a later
                                // onDisappear can't hide a manually opened one.
                                disablePreviewMode()
                                hidePopoverPreview()
                                isDragging = false
                            }
                        }
                    )
                }

                PrefSliderRow(
                    icon: "textformat.size",
                    title: "Text Size",
                    subtitle: "Scale all text in the popover menu",
                    valueText: "\(Int(utilities.textScaleFactor * 100))%"
                ) {
                    Slider(
                        value: Binding(
                            get: { utilities.textScaleFactor },
                            set: { newValue in
                                utilities.updatePopoverAppearance(width: utilities.popoverWidth, height: utilities.popoverHeight, textScale: newValue)
                            }
                        ),
                        in: 0.8...1.5,
                        step: 0.1,
                        onEditingChanged: { editing in
                            isActivelyDragging = editing
                            if editing {
                                isDragging = true
                                showPopoverPreview()
                                enablePreviewMode()
                            } else {
                                // Edit done: restore transient dismissal AND
                                // take the preview popover down (it used to
                                // linger), and clear the drag flag so a later
                                // onDisappear can't hide a manually opened one.
                                disablePreviewMode()
                                hidePopoverPreview()
                                isDragging = false
                            }
                        }
                    )
                }
            }

            // Reset Button (popover size only: the full Settings reset lives
            // in General → Data Management).
            Button(action: {
                isDragging = true
                showPopoverPreview()
                enablePreviewMode()
                utilities.updatePopoverAppearance(width: 260, height: 350, textScale: 1.0)

                // Disable preview mode after a short delay
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    disablePreviewMode()
                    hidePopoverPreview()
                    isDragging = false
                }
            }) {
                HStack(spacing: UXSpacing.sm) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 12, weight: .medium))
                    Text("Reset Popover Size")
                        .font(.system(size: 13, weight: .medium))
                }
            }
            .buttonStyle(UXSecondaryButtonStyle())
            .help("Restore the default popover size")
            .accessibilityLabel("Reset popover size to defaults")

            Spacer()
        }
        .onDisappear {
            // Hide preview when leaving the tab
            if isDragging {
                hidePopoverPreview()
            }
        }
    }
    
    private func showPopoverPreview() {
        // Show the popover via AppDelegate
        if let delegate = NSApp.delegate as? AppDelegate {
            delegate.showPopoverForPreview()
        }
    }
    
    private func hidePopoverPreview() {
        // Hide the popover via AppDelegate
        if let delegate = NSApp.delegate as? AppDelegate {
            delegate.hidePopoverPreview()
        }
    }
    
    private func enablePreviewMode() {
        // Enable preview mode to prevent closing during drag
        if let delegate = NSApp.delegate as? AppDelegate {
            delegate.enablePreviewMode()
        }
    }
    
    private func disablePreviewMode() {
        // Disable preview mode to allow normal closing
        if let delegate = NSApp.delegate as? AppDelegate {
            delegate.disablePreviewMode()
        }
    }
}

struct UtilitiesTab: View {
    @ObservedObject var utilities: Utilities
    /// Search by utility name, or by a key it holds (audit/14 §7). This is what
    /// replaced the deleted Shortcuts map's job of answering "where is that
    /// key?": the answer is a card, and opening it shows the key.
    @State private var query = ""
    /// Observed so a key recorded on a utility page updates the search results
    /// without leaving the grid.
    @ObservedObject private var shortcutStore = ShortcutSettingsStore.shared

    private var ordered: [UtilitySection] {
        _ = shortcutStore.revision
        let all = UtilitySection.orderedForDisplay(enabled: { utilities.isUtilityEnabled($0) })
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return all }
        return all.filter { section in
            [section.settingsTitle, section.displayName, section.gridSummary]
                .contains { $0.lowercased().contains(needle) }
                || Self.heldCombos(section, utilities: utilities)
                    .contains { $0.lowercased().contains(needle) }
        }
    }

    /// The combos a utility currently holds, for the search above. Reads the
    /// same resolved table the rows draw from.
    static func heldCombos(_ section: UtilitySection, utilities: Utilities) -> [String] {
        ShortcutRegistry.entries(for: .utility(section),
                                 resolved: ShortcutRegistry.resolvedAll(utilities: utilities))
            .compactMap { $0.combo?.displayString }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xxl) {
            PrefSectionHeader(
                title: "Utilities",
                subtitle: "Turn a utility on or off here. Open a card to change that utility's own settings."
            )

            TextField("Search by name or by a key (⌃⌥⇧V)", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)
                .accessibilityLabel("Search utilities by name or key")

            // Enable/Disable Section
            VStack(alignment: .leading, spacing: UXSpacing.md) {
                if ordered.isEmpty {
                    PrefCard {
                        PrefRow(icon: "magnifyingglass",
                                title: "No utility matches “\(query)”",
                                subtitle: "Try a name (Clipboard) or one of its keys (⌃⌥⇧V)") {
                            EmptyView()
                        }
                    }
                }
                // Utilities Grid
                LazyVGrid(columns: [
                    GridItem(.flexible()),
                    GridItem(.flexible())
                ], spacing: UXSpacing.lg) {
                    // One catalog, one order: names, icons and one-line
                    // descriptions come from `UtilitySection`, and the enabled
                    // utilities come first with the disabled ones after them
                    // (audit/12-settings-restructure.md). The grid used to be
                    // 27 hand-written cards in their own order, which drifted
                    // from the popover's and the palette's.
                    ForEach(ordered, id: \.self) { section in
                        UtilityCard(
                            icon: section.symbolName,
                            title: section.settingsTitle,
                            description: section.gridSummary,
                            isEnabled: utilities.isUtilityEnabled(section),
                            onToggle: { utilities.toggleUtility(section) },
                            onOpen: { utilities.selectedUtilityDetail = section }
                        )
                    }




                    
                    
                    
                    
                    
                    
                    




                }
            }

            Spacer()
        }
    }
}

/// Pomodoro's own settings, on Pomodoro's own page. Still shown when the
/// utility is off (the page dims them and says why): a setting that vanishes
/// takes its own explanation with it.
struct PomodoroSettingsSection: View {
    @ObservedObject var utilities: Utilities

    var body: some View {
        Group {
            PrefCard {
                        PrefSliderRow(
                            icon: "timer",
                            title: "Focus Length",
                            subtitle: "Minutes per focus session",
                            valueText: "\(utilities.pomodoro.focusMinutes) min",
                            showsDivider: true
                        ) {
                            Slider(
                                value: Binding(
                                    get: { Double(utilities.pomodoro.focusMinutes) },
                                    set: { utilities.pomodoro.setFocusMinutes(Int($0)) }
                                ),
                                in: 5...90,
                                step: 5
                            )
                            .frame(width: 120)
                        }

                        PrefSliderRow(
                            icon: "cup.and.saucer.fill",
                            title: "Break Length",
                            subtitle: "Minutes per break",
                            valueText: "\(utilities.pomodoro.breakMinutes) min",
                            showsDivider: true
                        ) {
                            Slider(
                                value: Binding(
                                    get: { Double(utilities.pomodoro.breakMinutes) },
                                    set: { utilities.pomodoro.setBreakMinutes(Int($0)) }
                                ),
                                in: 1...30,
                                step: 1
                            )
                            .frame(width: 120)
                        }

                        // Long break + cycle size (audit batch 8): the timer
                        // knew two phases, so the rest after a full cycle could
                        // never be the longer one.
                        PrefSliderRow(
                            icon: "moon.zzz.fill",
                            title: "Long Break",
                            subtitle: "Rest after a full cycle",
                            valueText: "\(utilities.pomodoro.longBreakMinutes) min",
                            showsDivider: true
                        ) {
                            Slider(
                                value: Binding(
                                    get: { Double(utilities.pomodoro.longBreakMinutes) },
                                    set: { utilities.pomodoro.setLongBreakMinutes(Int($0)) }
                                ),
                                in: Double(PomodoroManager.longBreakRange.lowerBound)...Double(PomodoroManager.longBreakRange.upperBound),
                                step: 5
                            )
                            .frame(width: 120)
                        }

                        PrefSliderRow(
                            icon: "arrow.triangle.2.circlepath",
                            title: "Sessions per Cycle",
                            subtitle: "Focus blocks before the long break",
                            valueText: "\(utilities.pomodoro.sessionsPerCycle)",
                            showsDivider: true
                        ) {
                            Slider(
                                value: Binding(
                                    get: { Double(utilities.pomodoro.sessionsPerCycle) },
                                    set: { utilities.pomodoro.setSessionsPerCycle(Int($0)) }
                                ),
                                in: Double(PomodoroManager.sessionsPerCycleRange.lowerBound)...Double(PomodoroManager.sessionsPerCycleRange.upperBound),
                                step: 1
                            )
                            .frame(width: 120)
                        }

                        PrefSliderRow(
                            icon: "flame.fill",
                            title: "Daily Goal",
                            subtitle: "Focus minutes that light the streak",
                            valueText: "\(utilities.pomodoro.focusStats.dailyGoalMinutes) min"
                        ) {
                            Slider(
                                value: Binding(
                                    get: { Double(utilities.pomodoro.focusStats.dailyGoalMinutes) },
                                    set: { utilities.pomodoro.setDailyGoalMinutes(Int($0)) }
                                ),
                                in: 30...240,
                                step: 10
                            )
                            .frame(width: 120)
                        }
                    }
                }
            .disabled(!utilities.isPomodoroEnabled)

}
}

/// Calendar's own settings, on Calendar's own page.
struct CalendarSettingsSection: View {
    @ObservedObject var utilities: Utilities

    var body: some View {
        Group {
            PrefCard {
                    PrefRow(
                        icon: "bell.badge",
                        title: "Meeting Reminder",
                        subtitle: utilities.meetingReminderLeadMinutes == 0
                            ? "Off, no pre-meeting notification"
                            : "A notification this long before a meeting starts; tap it to open Calendar",
                        showsDivider: false
                    ) {
                        Picker("", selection: Binding(
                            get: { utilities.meetingReminderLeadMinutes },
                            set: { utilities.meetingReminderLeadMinutes = $0 }
                        )) {
                            Text("Off").tag(0)
                            Text("1 min").tag(1)
                            Text("5 min").tag(5)
                            Text("10 min").tag(10)
                            Text("15 min").tag(15)
                            Text("30 min").tag(30)
                            Text("1 hour").tag(60)
                        }
                        .labelsHidden()
                        .frame(width: 110)
                        .accessibilityLabel("Meeting reminder lead time")
                        .accessibilityHint("How long before a meeting starts the notification appears")
                    }
                }
            }
            .disabled(!utilities.isCalendarEnabled)

}
}

/// Window Snap's own settings, on its own page. Same manager and the same
/// preferences the popover pane binds: Settings is the discoverable surface,
/// the pane is the at-the-moment one, the store is one.
struct WindowSnapSettingsSection: View {
    @ObservedObject var utilities: Utilities

    var body: some View {
        Group {
            PrefCard {
                        PrefRow(
                            icon: "arrow.down.to.line",
                            title: "Drag to Edges",
                            subtitle: "Drop windows on screen edges and corners to tile them",
                            showsDivider: true
                        ) {
                            Toggle("", isOn: Binding(
                                get: { utilities.windowSnapManager.dragSnapEnabled },
                                set: { utilities.windowSnapManager.setDragSnapEnabled($0) }
                            ))
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .accessibilityLabel("Drag windows to screen edges")
                            .accessibilityHint("Needs the same Accessibility grant as snapping")
                        }

                        PrefRow(
                            icon: "rectangle.inset.filled",
                            title: "Spacing Around Windows",
                            subtitle: "A gap around every tiled window. Off keeps windows flush at every edge",
                            showsDivider: true
                        ) {
                            // Same manager and same setter as the pane's row,
                            // so the two surfaces cannot disagree.
                            Picker("", selection: Binding(
                                get: { utilities.windowSnapManager.snapSpacing },
                                set: { utilities.windowSnapManager.setSnapSpacing($0) }
                            )) {
                                ForEach(WindowSnapManager.spacingOptions, id: \.self) { value in
                                    Text(value == 0 ? "Off" : "\(Int(value))pt").tag(value)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .frame(maxWidth: 100)
                            .accessibilityLabel("Spacing around tiled windows")
                            .accessibilityHint("Moves and centering keep their exact position")
                        }

                        PrefRow(
                            icon: "rectangle.dashed",
                            title: "Custom Zones",
                            subtitle: utilities.windowSnapManager.customZones.isEmpty
                                ? "None yet, add them from the Window Snap pane"
                                : "\(utilities.windowSnapManager.customZones.count) zone\(utilities.windowSnapManager.customZones.count == 1 ? "" : "s") beat built-ins at drop time"
                        ) {
                            EmptyView()
                        }
                    }
                }
            .disabled(!utilities.isWindowSnapEnabled)

}
}

/// Screenshot's own settings, on Screenshot's own page: the same store the
/// palette's Defaults section binds (copy/save/both, folder, editor, first
/// tool, scroll mode), so the two surfaces can never disagree.
struct ScreenshotSettingsSection: View {
    @ObservedObject var utilities: Utilities
    /// Same store the palette's Screenshot pane binds to, so the two surfaces
    /// can never show different values for the same setting.
    @ObservedObject private var screenshotDefaults = ScreenshotDefaults.shared

    var body: some View {
        Group {
            PrefCard {
                    PrefRow(
                        icon: "doc.on.doc",
                        title: "When Editor Is Off",
                        subtitle: "What a capture does with no annotation",
                        showsDivider: true
                    ) {
                        Picker("", selection: $screenshotDefaults.saveAction) {
                            ForEach(Utilities.ScreenshotSaveAction.allCases, id: \.self) { action in
                                Text(action.label).tag(action)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .accessibilityLabel("Default action without editor")
                    }

                    // The destination is a FOLDER, not a choice from a list:
                    // the default is the Screenshots folder in Pictures (created
                    // on first use, falling back to Downloads, Desktop or home
                    // when it cannot be made), and Choose… replaces it with any
                    // folder the user points at. Used Default only appears when a
                    // choice is actually set, so the row never offers a no-op.
                    PrefRow(
                        icon: "folder",
                        title: "Save To",
                        subtitle: screenshotDefaults.destinationPath,
                        showsDivider: true
                    ) {
                        HStack(spacing: UXSpacing.sm) {
                            Text(screenshotDefaults.destinationName)
                                .font(.caption)
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 170, alignment: .trailing)
                                .help(screenshotDefaults.destinationPath)
                            Button("Choose…") {
                                ScreenshotDestination.chooseFolder(current: screenshotDefaults.destinationFolder) { _ in
                                    screenshotDefaults.refreshDestination()
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel("Choose the folder saved screenshots go into")
                            .accessibilityValue(screenshotDefaults.destinationPath)
                            if screenshotDefaults.saveFolder != nil {
                                Button("Use Default") { screenshotDefaults.saveFolder = nil }
                                    .buttonStyle(.plain)
                                    .font(.caption)
                                    .foregroundColor(UXColors.ember)
                                    .help("Back to the Screenshots folder in Pictures")
                                    .accessibilityLabel("Use the default screenshots folder")
                            }
                        }
                    }

                    PrefRow(
                        icon: "questionmark.circle",
                        title: "Ask Each Time",
                        subtitle: "Show a save panel for every capture instead of saving into the folder above",
                        showsDivider: true
                    ) {
                        Toggle("", isOn: $screenshotDefaults.askEachTime)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .accessibilityLabel("Ask for a folder on every capture")
                    }

                    PrefRow(
                        icon: "pencil.and.outline",
                        title: "Open Editor on Capture",
                        subtitle: "Every capture, including Multi-Snap's combined shot. Turn it off and captures are copied or saved straight away",
                        showsDivider: true
                    ) {
                        Toggle("", isOn: $screenshotDefaults.editorOnCapture)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .accessibilityLabel("Open editor on capture")
                    }

                    PrefRow(
                        icon: "arrow.up.right",
                        title: "First Tool",
                        subtitle: "Selected when the editor opens",
                        showsDivider: true
                    ) {
                        Picker("", selection: $screenshotDefaults.defaultTool) {
                            ForEach(AnnotTool.allCases, id: \.self) { item in
                                Text(item.label).tag(item)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .accessibilityLabel("Default annotation tool")
                    }

                    PrefRow(
                        icon: "scroll",
                        title: "Scrolling Capture",
                        subtitle: "Select an area, then scroll the page yourself: it captures as you go, and Stop or Escape finishes the long shot. The switch hands the scrolling to Utilix instead (it posts the scroll steps, which needs Accessibility)"
                    ) {
                        // The one control this feature needs. Off is the default
                        // and the mode that needs no permission; the subtitle
                        // above describes the default rather than promising the
                        // automatic session regardless of the switch.
                        Toggle("", isOn: $screenshotDefaults.scrollAutoScroll)
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .labelsHidden()
                            .accessibilityLabel("Scroll the page for me")
                            .accessibilityHint("Off: you scroll and it captures. On: Utilix scrolls the page itself while it captures, which needs Accessibility.")
                    }
                }
            }
            .disabled(!utilities.isScreenshotEnabled)

}
}

/// Mac Vision's own settings, on its own page: capture mode plus the
/// clipboard and text-cleanup toggles the palette pane binds to, so the
/// two surfaces can never show different values for the same setting.
/// (Before this, the page had no functions section at all: Mac Vision
/// fell through to EmptyView and its toggles lived only in the palette.)
struct MacVisionSettingsSection: View {
    @ObservedObject var utilities: Utilities

    /// One binding per setting, so the rows below never spell out
    /// the store again (the god-store gate counts those references).
    private var captureMode: Binding<MacVisionCaptureMode> { $utilities.macVisionCaptureMode }
    private var appendToClipboard: Binding<Bool> { $utilities.macVisionAppendToClipboard }
    /// Text cleanup as one binding: flipping any of the three toggles
    /// re-applies the cleanup to the last capture, same as the palette.
    private var postprocessOptions: Binding<OcrPostprocessOptions> {
        Binding(
            get: { utilities.macVisionPostprocessOptions },
            set: {
                utilities.macVisionPostprocessOptions = $0
                utilities.applyMacVisionPostprocessToLastCapture()
            }
        )
    }

    var body: some View {
        Group {
            PrefCard {
                    PrefRow(
                        icon: "rectangle.dashed",
                        title: "Capture Mode",
                        subtitle: "What ⌥X captures: a dragged area, or the whole display at once",
                        showsDivider: true
                    ) {
                        Picker("", selection: captureMode) {
                            ForEach(MacVisionCaptureMode.allCases, id: \.self) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .accessibilityLabel("Capture mode")
                    }

                    PrefRow(
                        icon: "doc.on.doc",
                        title: "Append Captures to Clipboard",
                        subtitle: "Keep stacking captures onto the clipboard instead of replacing it",
                        showsDivider: true
                    ) {
                        Toggle("", isOn: appendToClipboard)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .accessibilityLabel("Append captures to clipboard")
                    }

                    PrefRow(
                        icon: "textformat",
                        title: "De-hyphenate Line Breaks",
                        subtitle: "Join words split across lines (unin-vasive becomes un-invasive)",
                        showsDivider: true
                    ) {
                        Toggle("", isOn: postprocessOptions.dehyphenate)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .accessibilityLabel("De-hyphenate line breaks")
                    }

                    PrefRow(
                        icon: "textformat.abc",
                        title: "Keep Line Breaks",
                        subtitle: "Keep one break per line in the captured text",
                        showsDivider: true
                    ) {
                        Toggle("", isOn: postprocessOptions.keepLineBreaks)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .accessibilityLabel("Keep line breaks")
                    }

                    PrefRow(
                        icon: "paragraphsign",
                        title: "Stitch Paragraphs",
                        subtitle: "Fold single newlines into spaces, keep blank-line paragraph breaks"
                    ) {
                        Toggle("", isOn: postprocessOptions.stitchParagraphs)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .accessibilityLabel("Stitch paragraphs")
                    }
                }
            }
            .disabled(!utilities.isMacVisionEnabled)

}
}

/// Temp Note's own settings, on its own page: recovery-ring management. The
/// live note body is untouched, only saved snapshots clear, with a confirm.
struct TempNoteSettingsSection: View {
    @ObservedObject var utilities: Utilities

    var body: some View {
        Group {
            PrefCard {
                    PrefRow(
                            icon: "clock.arrow.circlepath",
                            title: "Saved Versions",
                            subtitle: utilities.tempNoteVersions.versions.isEmpty
                                ? "None yet, snapshots land as you edit"
                                : "\(utilities.tempNoteVersions.versions.count) snapshot\(utilities.tempNoteVersions.versions.count == 1 ? "" : "s") for bad clear/paste recovery"
                        ) {
                            Button("Clear") {
                                utilities.clearTempNoteVersions()
                            }
                            .disabled(utilities.tempNoteVersions.versions.isEmpty)
                            .accessibilityLabel("Clear saved note versions")
                            .accessibilityHint("The current note text is kept, only snapshots are dropped")
                        }
                    }
                }
            .disabled(!utilities.isTempNoteEnabled)

}
}

/// Clipboard's own settings, on Clipboard's own page: how much history to
/// keep, the privacy controls, and what gets recorded at all.
struct ClipboardSettingsSection: View {
    @ObservedObject var utilities: Utilities

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xxl) {
                PrefCard {
                    PrefSliderRow(
                    icon: "doc.on.clipboard.fill",
                    title: "Items to Keep",
                        subtitle: "How many clipboard entries Utilix remembers",
                        valueText: "\(utilities.clipboardHistoryLimit) items"
                    ) {
                        Slider(
                            value: Binding(
                                get: { Double(utilities.clipboardHistoryLimit) },
                                set: { utilities.setClipboardHistoryLimit(Int($0)) }
                            ),
                            // Matches the model clamp (5…500): a stored 500
                            // used to be unrestorable from this slider.
                            in: 5...500,
                            step: 5
                        )
                    }
                }

                // Privacy: pause + per-app ignore (password managers and
                // concealed items are always ignored, see ClipboardIgnore).
                PrefCard {
                    PrefRow(
                        icon: utilities.isClipboardPaused ? "pause.circle.fill" : "record.circle",
                        tint: utilities.isClipboardPaused ? UXStatus.warning : UXColors.ember,
                        title: utilities.isClipboardPaused ? "Recording paused" : "Recording active",
                        subtitle: utilities.isClipboardPaused
                            ? (ClipboardPause.label(until: utilities.clipboardPauseUntil).map { "\($0), recording resumes by itself" }
                               ?? "Copies aren't recorded until you resume")
                            : "Pause for sensitive work, password managers are never recorded",
                        showsDivider: true
                    ) {
                        if utilities.isClipboardPaused {
                            Button("Resume") { utilities.resumeClipboardHistory() }
                        } else {
                            Button("Pause \(ClipboardPause.defaultMinutes)m") {
                                utilities.pauseClipboardHistory(minutes: ClipboardPause.defaultMinutes)
                            }
                        }
                    }

                    // One-shot skip: the engine had it since v1 with no
                    // surface anywhere (audit C4). Same control as the
                    // palette chip, so the arming state is visible in both.
                    PrefRow(
                        icon: utilities.skipNextClipboardCapture ? "forward.circle.fill" : "forward.circle",
                        tint: utilities.skipNextClipboardCapture ? UXStatus.warning : UXColors.ember,
                        title: utilities.skipNextClipboardCapture
                            ? "Next copy will be skipped"
                            : "Skip the next copy",
                        subtitle: "One-shot, for a single sensitive paste. It clears itself",
                        showsDivider: true
                    ) {
                        Button(utilities.skipNextClipboardCapture ? "Cancel skip" : "Skip next") {
                            utilities.skipNextClipboardCapture.toggle()
                        }
                    }

                    let ignored = utilities.clipboardIgnoredApps
                    let ignoreTarget = utilities.lastExternalFrontmostAppName
                        ?? utilities.lastExternalFrontmostAppID
                    PrefRow(
                        icon: "app.badge.checkmark",
                        title: "Ignored Apps",
                        subtitle: ignored.isEmpty
                            ? "No apps ignored, record everywhere except password managers"
                            : "Ignored: \(ignored.joined(separator: ", "))",
                        showsDivider: !ignored.isEmpty
                    ) {
                        Button(ignoreTarget.map { "Ignore \($0)" } ?? "Ignore Current App") {
                            if let id = utilities.lastExternalFrontmostAppID,
                               !utilities.clipboardIgnoredApps.contains(id) {
                                utilities.setClipboardIgnoredApps(utilities.clipboardIgnoredApps + [id])
                            }
                        }
                        .disabled(ignoreTarget == nil || (utilities.lastExternalFrontmostAppID.map { utilities.clipboardIgnoredApps.contains($0) } ?? false))
                        .help(ignoreTarget.map { "Never record copies from \($0)" }
                            ?? "Open any other app first, then come back here")
                    }

                    if !ignored.isEmpty {
                        ForEach(ignored, id: \.self) { id in
                            PrefRow(
                                icon: "xmark.circle",
                                tint: UXStatus.danger,
                                title: id,
                                subtitle: "Copies from this app aren't recorded"
                            ) {
                                Button("Remove") {
                                    utilities.setClipboardIgnoredApps(utilities.clipboardIgnoredApps.filter { $0 != id })
                                }
                            }
                        }
                        PrefRow(
                            icon: "trash",
                            tint: UXStatus.danger,
                            title: "Clear Ignored Apps",
                            subtitle: "Record from all apps again (password managers stay ignored)",
                            showsDivider: true
                        ) {
                            Button("Clear") {
                                utilities.setClipboardIgnoredApps([])
                            }
                        }
                    }

                    ClipboardPatternCard(utilities: utilities)

                    // Retention + capture scope (privacy close-out): unpinned
                    // items older than N days expire; rich types toggle
                    // independently; lock-clear is opt-in and disclosed.
                    PrefRow(
                        icon: "calendar.badge.clock",
                        title: "Keep Items For",
                        subtitle: utilities.clipboardRetainDays == 0
                            ? "Forever (pinned and unpinned)"
                            : "Unpinned items older than \(utilities.clipboardRetainDays) days expire"
                    ) {
                        Picker("", selection: Binding(
                            get: { utilities.clipboardRetainDays },
                            set: { utilities.setClipboardRetainDays($0) }
                        )) {
                            Text("7 days").tag(7)
                            Text("30 days").tag(30)
                            Text("90 days").tag(90)
                            Text("Forever").tag(0)
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .accessibilityLabel("Clipboard retention")
                    }
                    PrefRow(
                        icon: "photo",
                        title: "Record Images",
                        subtitle: "Screenshots and copied pictures (downscaled, 5MB cap)",
                        showsDivider: true
                    ) {
                        Toggle("", isOn: Binding(
                            get: { utilities.clipboardCaptureImages },
                            set: { utilities.setClipboardCapture(images: $0) }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("Record images")
                    }
                    PrefRow(
                        icon: "doc.on.doc",
                        title: "Record Files",
                        subtitle: "Finder file copies (paths only, first 10)",
                        showsDivider: true
                    ) {
                        Toggle("", isOn: Binding(
                            get: { utilities.clipboardCaptureFiles },
                            set: { utilities.setClipboardCapture(files: $0) }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("Record files")
                    }
                    PrefRow(
                        icon: "doc.richtext",
                        title: "Record Rich Text",
                        subtitle: "Formatted text with its plain-text fallback",
                        showsDivider: true
                    ) {
                        Toggle("", isOn: Binding(
                            get: { utilities.clipboardCaptureRichText },
                            set: { utilities.setClipboardCapture(richText: $0) }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("Record rich text")
                    }
                    PrefRow(
                        icon: "lock.fill",
                        title: "Clear on Lock",
                        subtitle: "Empty history when the screen locks or sleeps",
                        showsDivider: true
                    ) {
                        Toggle("", isOn: Binding(
                            get: { utilities.clipboardClearOnLock },
                            set: { utilities.setClipboardCapture(clearOnLock: $0) }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("Clear clipboard on lock")
                    }
                    PrefRow(
                        icon: "iphone.and.arrow.forward",
                        title: "Record Handoff Copies",
                        subtitle: "Keep copies handed off from iPhone/iPad in history"
                    ) {
                        Toggle("", isOn: Binding(
                            get: { utilities.clipboardRecordRemote },
                            set: { utilities.setClipboardCapture(recordRemote: $0) }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("Record Universal Clipboard")
                    }
                    PrefRow(
                        icon: "arrow.down.circle",
                        title: "Compress Big Images on Copy",
                        subtitle: "Downscale pasted images over 1600px so pastes stay small"
                    ) {
                        Toggle("", isOn: Binding(
                            get: { utilities.compressOnCopy },
                            set: { utilities.setClipboardCapture(compressOnCopy: $0) }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("Compress big images on copy")
                        .accessibilityHint("Rewrites the pasteboard with the smaller image. Off by default.")
                    }
                }
            }

}
}

/// Snippets' own settings, on Snippets' own page. Expansion lives and dies
/// with the utility, so its switch lives here rather than in General.
struct SnippetExpansionSettingsSection: View {
    @ObservedObject var utilities: Utilities
    @AppStorage(SnippetExpander.enabledKey) private var snippetExpansionEnabled = true
    /// Re-checked on appear/activate: a bare `let trusted` snapshot never
    /// flipped after the user granted Accessibilty and came back. Silent
    /// effective read (formal OR functional), never prompts.
    @State private var accessibilityTrusted = AccessibilityPermission.isEffectivelyTrusted()

    var body: some View {
        Group {
                PrefCard {
                    PrefToggleRow(
                        icon: "text.badge.plus",
                        title: "Expand Snippets While Typing",
                        subtitle: "Type a snippet abbreviation (e.g. ;;email) in any app and Utilix replaces it with the snippet content",
                        showsDivider: true,
                        isOn: $snippetExpansionEnabled
                    )
                    .onChange(of: snippetExpansionEnabled) { newValue in
                        utilities.setSnippetExpansionEnabled(newValue)
                    }

                    let trusted = accessibilityTrusted
                    PrefRow(
                        icon: trusted ? "checkmark.shield.fill" : "exclamationmark.shield.fill",
                        tint: trusted ? UXStatus.active : UXStatus.warning,
                        title: trusted ? "Accessibility permission granted" : "Accessibility permission needed",
                        subtitle: trusted
                            ? "Expansion is live in other apps"
                            : "Utilix needs Accessibility access to type into other apps",
                        showsDivider: true
                    ) {
                        if !trusted {
                            Button("Open Settings") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                        }
                    }

                    let exclusions = utilities.snippetExpansionExcludedApps()
                    // The target is the last external app (the click itself makes
                    // Utilix frontmost). Name it so the button never promises a
                    // mystery, and disable when there is no candidate yet.
                    let excludeTarget = utilities.lastExternalFrontmostAppName
                        ?? utilities.lastExternalFrontmostAppID
                    PrefRow(
                        icon: "app.badge.checkmark",
                        title: "Excluded Apps",
                        // Names, not bundle ids (audit S3): a settings row that
                        // lists "com.apple.Safari" reads as a bug.
                        subtitle: exclusions.isEmpty
                            ? "No apps excluded, expand everywhere"
                            : "Excluded: \(exclusions.map(AppIdentity.displayName(forBundleID:)).joined(separator: ", "))",
                        showsDivider: !exclusions.isEmpty
                    ) {
                        Button(excludeTarget.map { "Exclude \($0)" } ?? "Exclude Current App") {
                            utilities.excludeCurrentAppFromSnippetExpansion()
                        }
                        .disabled(excludeTarget == nil)
                        .help(excludeTarget.map { "Never expand snippets in \($0)" }
                            ?? "Open any other app first, then come back here")
                    }

                    if !exclusions.isEmpty {
                        PrefRow(
                            icon: "xmark.circle",
                            tint: UXStatus.danger,
                            title: "Remove Exclusions",
                            subtitle: "Expand snippets in all apps again"
                        ) {
                            Button("Clear") {
                                utilities.clearSnippetExpansionExclusions()
                            }
                        }
                    }
                }
                .onAppear {
                    snippetExpansionEnabled = UserDefaults.standard.bool(forKey: SnippetExpander.enabledKey)
                    accessibilityTrusted = AccessibilityPermission.isEffectivelyTrusted()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    // Back from System Settings with a fresh grant, flip the
                    // row without requiring a tab switch.
                    accessibilityTrusted = AccessibilityPermission.isEffectivelyTrusted()
                }
            }
    }
}

struct UtilityCard: View {
    let icon: String
    let title: String
    let description: String
    let isEnabled: Bool
    let onToggle: () -> Void
    /// Opens the utility's own Settings page. The card is an entry: the switch
    /// is the on/off, the rest of the card is the door (owner's brief,
    /// audit/12-settings-restructure.md).
    var onOpen: () -> Void = {}

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.md) {
            HStack(alignment: .top, spacing: UXSpacing.sm) {
                // A real Button (not a tap gesture) so Enter, Space and
                // VoiceOver all reach it, and so it can never share an event
                // with the switch beside it.
                Button(action: onOpen) {
                    HStack(alignment: .top, spacing: UXSpacing.sm) {
                        Image(systemName: icon)
                            .font(.system(size: 20))
                            .foregroundColor(isEnabled ? UXColors.ember : .secondary)
                            .frame(width: 24, alignment: .leading)

                        VStack(alignment: .leading, spacing: UXSpacing.xs) {
                            HStack(spacing: UXSpacing.xs) {
                                Text(title)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.primary)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(isHovered ? UXColors.ember : .secondary)
                            }

                            Text(description)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(title) settings")
                .accessibilityHint("Opens the settings for \(title)")

                Toggle(isOn: Binding(
                    get: { isEnabled },
                    set: { _ in onToggle() }
                )) {
                    Text(title)
                }
                .toggleStyle(SwitchToggleStyle())
                .labelsHidden()
                .accessibilityLabel("\(title), \(isEnabled ? "on" : "off")")
                .accessibilityHint("Turns \(title) \(isEnabled ? "off" : "on")")
            }
        }
        .padding(UXSpacing.lg)
        .background(
            RoundedRectangle(cornerRadius: UXRadius.md)
                .fill(isHovered ? UXColors.ember.opacity(0.06) : Color(NSColor.controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: UXRadius.md)
                        .stroke(isEnabled ? UXColors.ember.opacity(0.3) : Color(NSColor.separatorColor).opacity(0.5), lineWidth: 1)
                )
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(UXAnimation.interactive) { isHovered = hovering }
        }
        // Hint only: the switch and the entry button above are the two real
        // controls, so clicking the card's padding must not fire either one.
        .help("\(description) — open \(title) settings, or switch it \(isEnabled ? "off" : "on")")
    }
}

// Snippets are now managed in the global window - no preference tab needed

/// Desktop Switch's own settings, on its own page. It used to be a whole
/// sidebar entry of its own AND a card in the grid: one setting with two doors
/// (audit/12-settings-restructure.md). The sidebar row is gone, and the switch
/// itself lives on the utility page header, so this section is the settings.
struct EdgeGlowSettingsSection: View {
    @ObservedObject var utilities: Utilities

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xxl) {
            // Last edge-click failure (denied grant): inline + deep link,
            // never console-only.
            if let actionError = utilities.edgeGlowManager.edgeActionError {
                PrefCard {
                    PrefRow(
                        icon: "exclamationmark.circle.fill",
                        tint: UXStatus.warning,
                        title: "Edge click needs permission",
                        subtitle: actionError
                    ) {
                        if let url = URL(string: AccessibilityPermission.settingsURLString) {
                            Link("Open Settings ↗", destination: url)
                                .font(.caption)
                        }
                    }
                }
            }

            // Appearance + actions stay visible while the utility is off (the
            // page dims them) so the settings preview instead of dead-ending.
            Group {
                // Appearance Settings
                VStack(alignment: .leading, spacing: UXSpacing.md) {
                    Text("Appearance")
                        .font(.headline)

                    PrefCard {
                        PrefRow(
                            icon: "paintpalette.fill",
                            title: "Glow Color",
                            subtitle: "Choose the color for the edge glow effect",
                            showsDivider: true
                        ) {
                            ColorPicker("", selection: Binding(
                                get: { Color(utilities.edgeGlowManager.currentGlowColor) },
                                set: { utilities.edgeGlowManager.updateGlowColor(NSColor($0)) }
                            ))
                            .labelsHidden()
                            .frame(width: 50)
                        }

                        PrefRow(
                            icon: "slider.horizontal.3",
                            title: "Thickness: \(Int(utilities.edgeGlowManager.currentGlowThickness))px",
                            subtitle: "Adjust the width of the edge glow"
                        ) {
                            Slider(
                                value: Binding(
                                    get: { Double(utilities.edgeGlowManager.currentGlowThickness) },
                                    set: { utilities.edgeGlowManager.updateGlowThickness(CGFloat($0)) }
                                ),
                                in: 4...20,
                                step: 1
                            )
                            .frame(width: 100)
                        }
                    }
                }

                // Actions Settings
                VStack(alignment: .leading, spacing: UXSpacing.md) {
                    Text("Actions")
                        .font(.headline)

                    PrefCard {
                        PrefRow(
                            icon: "chevron.left.circle.fill",
                            title: "Left Edge Action",
                            subtitle: "Action when clicking the left screen edge",
                            showsDivider: true
                        ) {
                            Picker("", selection: Binding(
                                get: { utilities.edgeGlowManager.currentLeftAction },
                                set: { utilities.edgeGlowManager.updateLeftAction($0) }
                            )) {
                                ForEach(EdgeAction.allCases, id: \.self) { action in
                                    HStack {
                                        Image(systemName: action.iconName)
                                        Text(action.displayName)
                                    }
                                    .tag(action)
                                }
                            }
                            .pickerStyle(MenuPickerStyle())
                            .labelsHidden()
                            .frame(width: 150)
                        }

                        PrefRow(
                            icon: "chevron.right.circle.fill",
                            title: "Right Edge Action",
                            subtitle: "Action when clicking the right screen edge"
                        ) {
                            Picker("", selection: Binding(
                                get: { utilities.edgeGlowManager.currentRightAction },
                                set: { utilities.edgeGlowManager.updateRightAction($0) }
                            )) {
                                ForEach(EdgeAction.allCases, id: \.self) { action in
                                    HStack {
                                        Image(systemName: action.iconName)
                                        Text(action.displayName)
                                    }
                                    .tag(action)
                                }
                            }
                            .pickerStyle(MenuPickerStyle())
                            .labelsHidden()
                            .frame(width: 150)
                        }
                    }
                }

                // Info Section
                VStack(alignment: .leading, spacing: UXSpacing.md) {
                    Text("How it works")
                        .font(.headline)

                    VStack(alignment: .leading, spacing: UXSpacing.sm) {
                        HStack(spacing: UXSpacing.sm) {
                            Image(systemName: "1.circle.fill")
                                .foregroundColor(UXColors.ember)
                                .font(.caption)
                            Text("Subtle glowing edges appear on the left and right sides of your screen")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        HStack(spacing: UXSpacing.sm) {
                            Image(systemName: "2.circle.fill")
                                .foregroundColor(UXColors.ember)
                                .font(.caption)
                            Text("The glow pulses gently to show it's active and brightens when you hover near the edge")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        HStack(spacing: UXSpacing.sm) {
                            Image(systemName: "3.circle.fill")
                                .foregroundColor(UXColors.ember)
                                .font(.caption)
                            Text("Click the edges to switch between desktops, just like the three-finger swipe gesture")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        HStack(spacing: UXSpacing.sm) {
                            Image(systemName: "keyboard.fill")
                                .foregroundColor(UXColors.ember)
                                .font(.caption)
                            Text("Needs Accessibility access plus the Ctrl–←/→ Mission Control shortcuts enabled in System Settings → Keyboard → Shortcuts")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.vertical, UXSpacing.md)
                .background(
                    RoundedRectangle(cornerRadius: UXRadius.md)
                        .fill(UXColors.ember.opacity(0.05))
                        .overlay(
                            RoundedRectangle(cornerRadius: UXRadius.md)
                                .stroke(UXColors.ember.opacity(0.2), lineWidth: 1)
                        )
                )
            }
        }
    }
}

struct PermissionsTab: View {
    // Slim status-only tab (no custom permission windows anywhere in the
    // app): five live status rows, each deep-linking its System Settings
    // pane. Reads are silent (never prompt); re-read on appear and on
    // return-from-Settings (didBecomeActive). The AX row phrases
    // stale-grant (toggle OFF/ON) vs fresh-need distinctly via the sticky
    // bit in AccessibilityPermission. Tab index 7 is kept (About pins 8,
    // deep links use indices). Cleanup lives in reset-permissions.sh only.
    @State private var accessibilityState: AccessibilityPermission.TrustState = .freshNeed
    @State private var fullDiskAccessEnabled = false
    @State private var screenRecordingEnabled = false
    @State private var calendarsEnabled = false
    @State private var notificationsEnabled = false
    /// Formal TCC grant (badge truth). Features gate on effective trust;
    /// when the two disagree the row says so instead of going green.
    @State private var accessibilityFormallyTrusted = false
    @State private var accessibilityFunctionalFallback = false
    /// One-shot ScreenCaptureKit relaunch note (first grant needs a
    /// restart before capture works — research-confirmed platform rule).
    @State private var showScreenRelaunchNote = false
    static let screenSeenDeniedKey = "utilix_screenrec_seen_denied"
    /// 1s re-read while the tab is frontmost (no TCC-change callback API
    /// exists; appear + activate alone leave split-screen grants stale).
    @State private var pollTimer: Timer?

    private var accessibilityEnabled: Bool { accessibilityFormallyTrusted }
    private var accessibilityHint: String {
        if accessibilityFunctionalFallback {
            return "Working via system check — Settings may still list it as off"
        }
        switch accessibilityState {
        case .granted:
            return "Window snap, snippets, and global shortcuts are live"
        case .staleGrant:
            return "Grant lost after update, toggle Utilix OFF then ON in Settings"
        case .freshNeed:
            return "Required for window snap, snippets, and global shortcuts"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xxl) {
            PrefSectionHeader(
                title: "Permissions",
                subtitle: "Live status, grants apply instantly. Stuck toggles: switch OFF and ON once."
            )

            VStack(spacing: UXSpacing.lg) {
                PermissionRow(
                    icon: "hand.raised.fill",
                    title: "Accessibility",
                    description: accessibilityHint,
                    isEnabled: .constant(accessibilityEnabled),
                    statusText: accessibilityEnabled ? "Enabled" : "Disabled",
                    onToggle: {
                        AccessibilityPermission.openSettings()
                    }
                )

                PermissionRow(
                    icon: "externaldrive.fill",
                    title: "Full Disk Access",
                    description: "Trash, file tools, and browser data",
                    isEnabled: $fullDiskAccessEnabled,
                    statusText: fullDiskAccessEnabled ? "Enabled" : "Disabled",
                    onToggle: {
                        _ = Utilities.attemptFullDiskAccessTrigger()
                        openFullDiskAccessSettings()
                    }
                )

                PermissionRow(
                    icon: "record.circle.fill",
                    title: "Screen Recording",
                    description: showScreenRelaunchNote
                        ? "Screen capture and text recognition · quit + reopen Utilix once to activate"
                        : "Screen capture and text recognition",
                    isEnabled: $screenRecordingEnabled,
                    statusText: screenRecordingEnabled ? "Enabled" : "Disabled",
                    onToggle: {
                        openScreenRecordingSettings()
                    }
                )

                PermissionRow(
                    icon: "calendar",
                    title: "Calendars",
                    description: "Upcoming meetings with one-click join (asked on first open)",
                    isEnabled: $calendarsEnabled,
                    statusText: calendarsEnabled ? "Enabled" : "Not granted",
                    onToggle: {
                        openCalendarsSettings()
                    }
                )

                PermissionRow(
                    icon: "bell.fill",
                    title: "Notifications",
                    description: "Meeting warnings, timers, and completion signals (asked on first use)",
                    isEnabled: $notificationsEnabled,
                    statusText: notificationsEnabled ? "Enabled" : "Not granted",
                    onToggle: {
                        openNotificationsSettings()
                    }
                )
            }

            Spacer()
        }
        .onAppear {
            refreshPermissions()
            startPolling()
        }
        .onDisappear {
            stopPolling()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Back from System Settings with a fresh grant: flip rows
            // without requiring a tab switch.
            refreshPermissions()
        }
    }

    /// Synchronous live reads (AX reads are cheap process-local TCC
    /// checks; the EventKit/notification legs hop as before). No spinners,
    /// no buttons: appearing IS the refresh, plus the 1s visible-only poll.
    private func refreshPermissions() {
        accessibilityState = AccessibilityPermission.refreshTrustState()
        // Badge truth is the formal TCC grant; the effective value (with
        // its functional fallback) keeps driving features + the footnote.
        let formal = AccessibilityPermission.isTrusted()
        let effective = AccessibilityPermission.isEffectivelyTrusted()
        accessibilityFormallyTrusted = formal
        accessibilityFunctionalFallback = AccessibilityPermission.isFunctionalFallback(
            formallyTrusted: formal, effectivelyTrusted: effective)
        fullDiskAccessEnabled = FullDiskAccessStatus.isGranted()
        let screenNow = checkScreenRecordingPermission()
        // One-shot relaunch note: a first grant needs a restart before
        // ScreenCaptureKit works in this process. Show once per grant.
        if screenNow, UserDefaults.standard.bool(forKey: Self.screenSeenDeniedKey) {
            showScreenRelaunchNote = true
            UserDefaults.standard.set(false, forKey: Self.screenSeenDeniedKey)
        }
        if !screenNow {
            UserDefaults.standard.set(true, forKey: Self.screenSeenDeniedKey)
        }
        screenRecordingEnabled = screenNow
        let status = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14.0, *) {
            calendarsEnabled = status == .authorized || status == .fullAccess
        } else {
            calendarsEnabled = status == .authorized
        }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let granted: Bool
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                granted = true
            default:
                granted = false
            }
            DispatchQueue.main.async {
                self.notificationsEnabled = granted
            }
        }
    }

    private func checkScreenRecordingPermission() -> Bool {
        // TCC truth, not a pixel probe: CGDisplayCreateImage disagrees
        // with System Settings off the main desktop (fullscreen Spaces
        // read denied with the grant). Same signal as the capture gate.
        if #available(macOS 10.15, *) {
            return CGPreflightScreenCaptureAccess()
        }
        return true
    }

    /// 1s re-read while frontmost: no TCC-change callback API exists, so
    /// appear + activate alone leave split-screen grants stale. Timer
    /// lives only while the tab is visible; reads are prompt-free.
    private func startPolling() {
        stopPolling()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            refreshPermissions()
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func openFullDiskAccessSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        NSWorkspace.shared.open(url)
    }

    private func openScreenRecordingSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        NSWorkspace.shared.open(url)
    }

    private func openCalendarsSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!
        NSWorkspace.shared.open(url)
    }

    private func openNotificationsSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications")!
        NSWorkspace.shared.open(url)
    }
}

/// One status row: tinted icon tile, title/subtitle, trailing badge + one
/// Open/Fix button (kept, not inlined into PrefRow: the badge + button
/// stack is Permissions-specific).
struct PermissionRow: View {
    let icon: String
    let title: String
    let description: String
    @Binding var isEnabled: Bool
    let statusText: String
    let onToggle: () -> Void

    var body: some View {
        PrefCard {
            PrefRow(
                icon: icon,
                tint: isEnabled ? UXStatus.active : UXStatus.warning,
                title: title,
                subtitle: description
            ) {
                VStack(alignment: .trailing, spacing: UXSpacing.xs) {
                    StatusBadge(
                        text: statusText,
                        tint: isEnabled ? UXStatus.active : UXStatus.warning
                    )

                    Button(isEnabled ? "Open" : "Fix…") {
                        onToggle()
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help(isEnabled ? "Open System Settings" : "Open System Settings to fix this permission")
                }
            }
        }
    }
}

// The Shortcuts tab is gone (audit/14 §6). Its master switch and bulk actions
// moved to General; its four utility rows moved onto those utilities' pages
// (audit/12); and its complete map was deleted with it, because a key belongs on
// the page that owns it. `PreferenceTab.shortcuts` keeps its raw value and
// routes to General, so every existing deep link still lands somewhere real.

// MARK: - Command Palette Tab
struct CommandPaletteTab: View {
    @AppStorage(PalettePrefs.widthKey) private var paletteWidth: Double = PalettePrefs.defaultWidth
    @AppStorage(PalettePrefs.animateKey) private var animateOpenClose = true
    @ObservedObject var utilities: Utilities
    @ObservedObject private var shortcutStore = ShortcutSettingsStore.shared
    /// Recorded-usage count for the History row (refreshed on appear +
    /// after clearing; Usage writes happen in the palette, not here).
    @State private var usageCount: Int = 0

    /// The summon is an ordinary registry entry now, so its row is the same
    /// component as every other key (status badge included: "Taken" is what
    /// Spotlight owning ⌘Space looks like from here).
    private var summonEntry: ResolvedShortcut? {
        _ = shortcutStore.revision
        return ShortcutRegistry.resolvedAll(utilities: utilities)
            .first { $0.definition.id == ShortcutRegistry.paletteSummonID }
    }

    static func paletteUsageCount(defaults: UserDefaults = .standard) -> Int {
        (defaults.dictionary(forKey: PaletteCommand.usageKey) as? [String: Int])?.count ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xxl) {
            PrefSectionHeader(
                title: "Command Palette",
                subtitle: "Configure the floating command palette (\(utilities.paletteHotkey.displayString))"
            )

            // Hotkey Section
            PrefCard {
                if let entry = summonEntry {
                    ShortcutRow(entry: entry,
                                status: utilities.shortcutStatus[ShortcutRegistry.paletteSummonID]
                                    ?? entry.status,
                                isPausedByUtility: false,
                                utilities: utilities)
                }
            }
            if utilities.paletteHotkey == .default {
                // The one default that cannot work everywhere, said before the
                // user presses a key that does nothing. The row above already
                // says "Taken" when Spotlight holds it.
                Label("If Spotlight owns ⌘Space, free it in System Settings → Keyboard → Shortcuts, or record another combo above.",
                      systemImage: "info.circle")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Settings
            PrefCard {
                PrefSliderRow(
                    icon: "arrow.left.and.right",
                    title: "Palette Width",
                    valueText: "\(Int(paletteWidth)) px",
                    showsDivider: true
                ) {
                    Slider(value: $paletteWidth, in: 540...740, step: 20)
                }

                PrefToggleRow(
                    icon: "wand.and.stars",
                    title: "Animate Open/Close",
                    subtitle: "Use spring animation when showing/hiding the palette",
                    isOn: $animateOpenClose
                )
            }

            // Aliases, strict jump keywords (type "cb" to jump to Clipboard).
            CommandAliasCard()

            // Ranking memory (recorded usage that nudges ranking + the
            // recency signal): inspectable count with a clear. Favorites
            // are explicit pins and survive the clear; they toggle
            // per-row via ⌘K in the palette.
            VStack(alignment: .leading, spacing: UXSpacing.md) {
                Text("History")
                    .font(.headline)
                PrefCard {
                    PrefRow(
                        icon: "clock.arrow.circlepath",
                        title: "Recorded Usage",
                        subtitle: usageCount == 0
                            ? "Nothing recorded yet"
                            : "\(usageCount) command\(usageCount == 1 ? "" : "s") ranked by recent use"
                    ) {
                        Button("Clear") {
                            PaletteCommand.clearUsage()
                            usageCount = Self.paletteUsageCount()
                        }
                        .disabled(usageCount == 0)
                        .accessibilityLabel("Clear recorded command usage")
                        .accessibilityHint("Ranking memory is dropped, favorites are kept")
                    }
                }
            }
            .onAppear { usageCount = Self.paletteUsageCount() }

            Spacer()
        }
    }

}

/// Strict palette aliases (one token, lowercase, unique). Editing writes the
/// custom-override map the palette merges over its built-ins.
struct CommandAliasCard: View {
    private static let rows: [(id: String, title: String, def: String)] = [
        ("clipboard", "Clipboard", "cb"), ("snippets", "Snippets", "sn"),
        ("qr", "QR Generator", "qr"), ("temp_note", "Temp Note", "note"),
        ("dev_tools", "Dev Tools", "dev"), ("translate", "Translate", "tr"),
        ("window_snap", "Window Snap", "snap"), ("gif_recorder", "GIF Recorder", "gif"),
        ("calendar", "Calendar", "cal"), ("color_picker", "Color Picker", "color"),
        ("emoji", "Emoji", "em"), ("file", "File Compressor", "zip"),
        ("report_bug", "Report a Bug", "bug"),
    ]
    @State private var overrides: [String: String] = (UserDefaults.standard.dictionary(forKey: "utilix.paletteCommandAliases") as? [String: String]) ?? [:]
    @State private var error: String? = nil

    private func effectiveAlias(for id: String, def: String) -> String {
        overrides[id] ?? def
    }

    private func commit(id: String, def: String, value: String) {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if v.isEmpty {
            overrides.removeValue(forKey: id)
            error = nil
        } else if v.contains(" ") || v.contains(where: { !"abcdefghijklmnopqrstuvwxyz0123456789".contains($0) }) {
            error = "Aliases are one lowercase token (a-z, 0-9), cleared nothing, fix “\(value)”."
            return
        } else if Self.rows.contains(where: { $0.id != id && effectiveAlias(for: $0.id, def: $0.def) == v }) {
            error = "“\(v)” is already taken, pick another."
            return
        } else {
            overrides[id] = v
            error = nil
        }
        UserDefaults.standard.set(overrides, forKey: "utilix.paletteCommandAliases")
        PaletteCommand.bumpSettingsRevision()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.md) {
            Text("Aliases")
                .font(.headline)
            Text("Short jump keywords, type one in the palette to jump straight to its command. Blank restores the default.")
                .font(.caption)
                .foregroundColor(.secondary)
            PrefCard {
                VStack(spacing: 0) {
                    ForEach(Self.rows, id: \.id) { row in
                        PrefRow(
                            icon: "textformat.alt",
                            tint: UXColors.ember,
                            title: row.title,
                            subtitle: "Default: \(row.def)",
                            showsDivider: row.id != Self.rows.last?.id
                        ) {
                            TextField(row.def, text: Binding(
                                get: { overrides[row.id] ?? "" },
                                set: { commit(id: row.id, def: row.def, value: $0) }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                            .multilineTextAlignment(.center)
                            .accessibilityLabel("Alias for \(row.title)")
                            .onSubmit { commit(id: row.id, def: row.def, value: overrides[row.id] ?? "") }
                        }
                    }
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundColor(UXStatus.danger)
            }
        }
    }
}

// MARK: - AI Settings Tab
struct AISettingsTab: View {
    @StateObject private var keyManager = APIKeyManager.shared
    @State private var apiKeyInput: String = ""
    @State private var customKeyInput: String = ""
    @State private var customBaseURLInput: String = APIKeyManager.customOpenAIBaseURL ?? ""
    /// S2: explicit opt-in for plain-http local endpoints. A Bearer key over
    /// cleartext HTTP leaks to any network observer, never on by default.
    @State private var customAllowInsecureHTTP = false
    @State private var isCustomConnecting: Bool = false
    @State private var customError: String?
    @State private var pendingRemoval: AIProvider?
    @State private var providerBeingTested: AIProvider?
    @AppStorage("aiTemperature") private var temperature: Double = 0.7
    @AppStorage("aiMaxTokens") private var maxTokens: Double = 2048
    @AppStorage("aiStreamResponses") private var streamResponses = true
    @AppStorage("aiAutoApproveSafe") private var autoApproveSafe = false
    /// Web Chat state: THE single writer/reader is WebChatStore.shared
    /// (bound below as @StateObject). Separate @AppStorage copies of the
    /// same keys are banned — two writers to one key drift (last
    /// UserDefaults write wins, the other view goes stale silently).
    @StateObject private var webStore = WebChatStore.shared
    /// Web Chat memory readout: measured off-main on appear and whenever the
    /// pool size changes, never on every pane event.
    @State private var webPaneSummary: String = WebChatFootprint.paneSummary(paneCount: 0, footprintBytes: nil)

    @State private var showingClearAllConfirm = false
    /// ToolAutonomyStore is UserDefaults, not observable state: bumping this
    /// re-runs the section after a write so the dial and the count follow.
    @State private var autonomyVersion = 0
    /// Persisted assistant action log (audit 09 P1). Observable, so the list
    /// follows live while the agent runs.
    @StateObject private var auditLog = AgentAuditLog.shared
    @State private var showingClearLogConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xl) {
            PrefSectionHeader(
                title: "AI",
                subtitle: "Store keys for any providers, then pick the one to chat with. Models load from the active provider."
            )

            addProviderSection
            customEndpointSection
            configuredProvidersSection
            agentPermissionsSection
            agentActivitySection
            webChatSection
            modelSection
            generationSection
            behaviorSection
            clearDataSection

            Spacer()
        }
        .padding(.vertical, 4)
        .confirmationDialog(
            "Remove this API key?",
            isPresented: removalDialogPresented,
            titleVisibility: .visible
        ) {
            Button("Remove Key", role: .destructive) {
                if let provider = pendingRemoval {
                    keyManager.removeProvider(provider)
                }
                pendingRemoval = nil
            }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text(pendingRemoval.map { "\($0.displayName) will no longer be available for chat." } ?? "")
        }
        .confirmationDialog(
            "Clear all AI data?",
            isPresented: $showingClearAllConfirm,
            titleVisibility: .visible
        ) {
            Button("Clear Everything", role: .destructive) {
                keyManager.clearAll()
                WebChatStore.shared.clearCustomSites()
                auditLog.clear()
                apiKeyInput = ""
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All stored API keys (unrecoverable, the vault key is deleted too), model choices, custom websites, chat history, and the agent activity log will be removed.")
        }
        .confirmationDialog(
            "Remove this website?",
            isPresented: customRemovalDialogPresented,
            titleVisibility: .visible
        ) {
            Button("Remove Website", role: .destructive) {
                if let site = pendingCustomRemoval {
                    webStore.removeCustomSite(id: site.id)
                }
                pendingCustomRemoval = nil
            }
            Button("Cancel", role: .cancel) { pendingCustomRemoval = nil }
        } message: {
            Text(pendingCustomRemoval.map { "\($0.label) will no longer appear in Web Chat. Its login stays in the browser data until cleared." } ?? "")
        }
    }

    // MARK: - Agent Permissions

    /// Per-tool autonomy dial (audit batch 7: consent tools asked on every
    /// single call, and there was no way to disable one tool). "Always Allow"
    /// on the consent card writes the same store this reads, so the two can
    /// never disagree.
    private var agentPermissionsSection: some View {
        VStack(alignment: .leading, spacing: UXSpacing.sm) {
            PrefSectionHeader(
                title: "Agent Permissions",
                subtitle: "What the assistant may do without asking. Destructive tools always ask."
            )
            PrefCard {
                let tools = ToolRegistry.shared.tools
                ForEach(Array(tools.enumerated()), id: \.element.id) { index, tool in
                    autonomyRow(for: tool, showsDivider: index < tools.count - 1)
                }
            }
            HStack(spacing: UXSpacing.sm) {
                Text("\(overrideCount) of \(ToolRegistry.shared.tools.count) tools changed from their default")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Reset All") {
                    ToolAutonomyStore.resetAll()
                    autonomyVersion += 1
                }
                .controlSize(.small)
                .disabled(overrideCount == 0)
            }
        }
    }

    private func autonomyRow(for tool: AgentTool, showsDivider: Bool) -> some View {
        let position = ToolAutonomyDisplay.position(
            override: ToolAutonomyStore.override(for: tool.name),
            safety: tool.safety.rawValue,
            globalAutoApproveSafe: autoApproveSafe
        )
        return PrefRow(
            icon: autonomyIcon(for: tool),
            tint: tool.safety == .dangerous ? UXColors.accentDanger : UXColors.ember,
            title: tool.displayName,
            subtitle: ToolAutonomyDisplay.explanation(position: position, safety: tool.safety.rawValue),
            showsDivider: showsDivider
        ) {
            Picker("", selection: autonomyBinding(for: tool)) {
                ForEach(ToolAutonomyDisplay.options(safety: tool.safety.rawValue), id: \.self) { option in
                    Text(autonomyLabel(option)).tag(option)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 190)
            .accessibilityLabel("\(tool.displayName) permission")
        }
    }

    private func autonomyBinding(for tool: AgentTool) -> Binding<ToolAutonomy> {
        Binding(
            get: {
                ToolAutonomyDisplay.position(
                    override: ToolAutonomyStore.override(for: tool.name),
                    safety: tool.safety.rawValue,
                    globalAutoApproveSafe: autoApproveSafe
                )
            },
            set: { newValue in
                ToolAutonomyStore.setOverride(
                    ToolAutonomyDisplay.storedOverride(
                        position: newValue,
                        safety: tool.safety.rawValue,
                        globalAutoApproveSafe: autoApproveSafe
                    ),
                    for: tool.name
                )
                autonomyVersion += 1
            }
        )
    }

    private func autonomyLabel(_ option: ToolAutonomy) -> String {
        switch option {
        case .always: return "Always"
        case .ask: return "Ask"
        case .never: return "Never"
        }
    }

    // MARK: - Agent Activity

    /// Audit 09 follow-up P1: the executor's entries used to die with the
    /// session, so "what did the assistant actually do" had no answer and the
    /// new refusals were invisible. The store keeps the last 200 terminal
    /// outcomes on disk; denied and blocked calls are included.
    private var agentActivitySection: some View {
        VStack(alignment: .leading, spacing: UXSpacing.sm) {
            PrefSectionHeader(
                title: "Agent Activity",
                subtitle: "What the assistant did on this Mac, newest first. Denied and blocked calls are listed too."
            )
            PrefCard {
                if auditLog.records.isEmpty {
                    PrefRow(
                        icon: "clock.arrow.circlepath",
                        tint: UXColors.textTertiary,
                        title: "No actions yet",
                        subtitle: "Tool calls appear here once the assistant runs something."
                    ) {
                        EmptyView()
                    }
                } else {
                    let shown = Array(auditLog.records.prefix(8))
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, record in
                        activityRow(record, showsDivider: index < shown.count - 1)
                    }
                }
            }
            HStack(spacing: UXSpacing.sm) {
                Text(activityFootnote)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Clear Log") { showingClearLogConfirm = true }
                    .controlSize(.small)
                    .disabled(auditLog.records.isEmpty)
            }
        }
        .confirmationDialog(
            "Clear agent activity?",
            isPresented: $showingClearLogConfirm,
            titleVisibility: .visible
        ) {
            Button("Clear Log", role: .destructive) { auditLog.clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The assistant's action history will be removed. Chat transcripts are not affected.")
        }
    }

    private func activityRow(_ record: AgentAuditRecord, showsDivider: Bool) -> some View {
        PrefRow(
            icon: activityIcon(record.outcome),
            tint: activityTint(record.outcome),
            title: record.displayName,
            subtitle: activitySubtitle(record),
            showsDivider: showsDivider
        ) {
            StatusBadge(text: record.outcome.label, tint: activityTint(record.outcome))
        }
        .accessibilityElement(children: .combine)
    }

    /// Time first (when it happened), then what was asked, then the refusal or
    /// error reason on the rows where the reason is the point.
    private func activitySubtitle(_ record: AgentAuditRecord) -> String {
        var parts: [String] = [Self.activityTimeFormatter.localizedString(for: record.date, relativeTo: Date())]
        if !record.argumentSummary.isEmpty {
            parts.append(record.argumentSummary)
        }
        if let detail = record.detail, !detail.isEmpty {
            parts.append(detail)
        }
        return parts.joined(separator: " · ")
    }

    private func activityIcon(_ outcome: AgentAuditOutcome) -> String {
        switch outcome {
        case .completed: return "checkmark.circle"
        case .error: return "exclamationmark.triangle"
        case .denied: return "xmark.circle"
        case .blocked: return "nosign"
        }
    }

    private func activityTint(_ outcome: AgentAuditOutcome) -> Color {
        switch outcome {
        case .completed: return UXColors.accentSuccess
        case .error: return UXColors.accentDanger
        case .denied: return UXColors.accentDanger
        case .blocked: return UXColors.accentWarning
        }
    }

    private var activityFootnote: String {
        let count = auditLog.records.count
        guard count > 0 else { return "Nothing recorded yet." }
        let kept = "\(count) action\(count == 1 ? "" : "s") kept on this Mac"
        return count > 8 ? "\(kept), showing the latest 8." : kept + "."
    }

    private static let activityTimeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private func autonomyIcon(for tool: AgentTool) -> String {
        switch tool.safety {
        case .safe: return "checkmark.shield"
        case .consent: return "hand.raised"
        case .dangerous: return "exclamationmark.triangle"
        }
    }

    /// Count of tools whose stored override differs from their default. The
    /// Reset button is honest: it disables when there is nothing to reset.
    private var overrideCount: Int {
        _ = autonomyVersion
        return ToolRegistry.shared.tools.reduce(0) { count, tool in
            ToolAutonomyStore.override(for: tool.name) == nil ? count : count + 1
        }
    }

    // MARK: - Clear Data
    private var clearDataSection: some View {
        HStack {
            Spacer()
            Button(role: .destructive) {
                showingClearAllConfirm = true
            } label: {
                Text("Clear All AI Data")
                    .font(.system(size: 12, weight: .medium))
            }
            .controlSize(.small)
        }
    }

    // MARK: - Generation
    private var generationSection: some View {
        VStack(alignment: .leading, spacing: UXSpacing.sm) {
            PrefSectionHeader(
                title: "Generation",
                subtitle: "How the AI writes responses."
            )
            PrefCard {
                PrefSliderRow(
                            icon: "thermometer.medium",
                            title: "Temperature",
                    subtitle: "Lower = more focused · Higher = more creative",
                    valueText: String(format: "%.1f", temperature),
                    showsDivider: true
                ) {
                    Slider(value: $temperature, in: 0.0...2.0, step: 0.1)
                }
                PrefSliderRow(
                            icon: "text.alignleft",
                            title: "Max Tokens",
                    subtitle: "Maximum length of AI responses",
                    valueText: "\(Int(maxTokens))"
                ) {
                    Slider(value: $maxTokens, in: 256...8192, step: 256)
                }
            }
        }
    }

    // MARK: - Behavior
    private var behaviorSection: some View {
        VStack(alignment: .leading, spacing: UXSpacing.sm) {
            PrefSectionHeader(
                title: "Behavior",
                subtitle: "Streaming and tool permissions."
            )
            PrefCard {
                PrefToggleRow(
                            icon: "text.bubble",
                            title: "Stream responses",
                    subtitle: "Show words as they arrive",
                    showsDivider: true,
                    isOn: $streamResponses
                )
                PrefToggleRow(
                            icon: "checkmark.shield",
                            title: "Auto-approve safe tools",
                    subtitle: "Off = every AI tool asks first (recommended)",
                    isOn: $autoApproveSafe
                )
            }
        }
    }

    // MARK: - Add Provider
    private var addProviderSection: some View {
        VStack(alignment: .leading, spacing: UXSpacing.sm) {
            PrefSectionHeader(
                title: "Add Provider",
                subtitle: "Detected from the key prefix, then verified with a live request."
            )
            PrefCard {
                VStack(alignment: .leading, spacing: UXSpacing.sm) {
                    HStack(spacing: UXSpacing.sm) {
                        SecureField("Paste an API key, provider is auto-detected", text: $apiKeyInput)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { submitNewKey() }
                            .onChange(of: keyManager.keyStatus, perform: clearKeyInputOnValid)

                        Button("Add & Validate") {
                            submitNewKey()
                        }
                        .buttonStyle(UXPrimaryButtonStyle())
                        .disabled(apiKeyInput.isEmpty || keyManager.keyStatus == .detecting)
                    }

                    HStack(spacing: UXSpacing.xs) {
                        if keyManager.keyStatus == .detecting {
                            ProgressView()
                                .controlSize(.mini)
                            Text("Detecting provider and validating key…")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            Button("Cancel") {
                                keyManager.cancelDetect()
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundColor(UXColors.ember)
                        } else if let error = keyManager.addError {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundColor(UXStatus.danger)
                                .lineLimit(2)
                        } else if let provider = keyManager.currentProvider, keyManager.keyStatus == .valid(provider: provider) {
                            Label("Connected to \(provider.displayName). Add more keys or switch below.", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundColor(UXStatus.active)
                        } else {
                            Text("AgentRouter keys (dsk-…) auto-detect here, no setup needed. Other proxies go below.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.vertical, UXSpacing.md - 2)
            }
        }
    }

    // MARK: - Custom OpenAI-Compatible Endpoint
    // For services that accept keys in any format behind an OpenAI-compatible
    // base URL (OpenRouter-style proxies, LM Studio, gateways). AgentRouter
    // is first-class above (dsk- keys auto-detect) and needs nothing here.
    private var customEndpointSection: some View {
        VStack(alignment: .leading, spacing: UXSpacing.sm) {
            PrefSectionHeader(
                title: "Custom OpenAI-Compatible Endpoint",
                subtitle: "OpenRouter-style proxies, local servers."
            )
            PrefCard {
                VStack(alignment: .leading, spacing: UXSpacing.sm) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Base URL")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.secondary)
                        TextField("https://your-endpoint.example.com/v1", text: $customBaseURLInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))
                        // S2: http needs a deliberate toggle, the key would
                        // otherwise travel in cleartext without the user
                        // realizing it.
                        if customBaseURLInput.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://") {
                            Toggle("Allow insecure http (local servers only, key travels unencrypted)", isOn: $customAllowInsecureHTTP)
                                .font(.caption)
                                .foregroundColor(UXStatus.danger)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("API Key")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.secondary)
                        SecureField("Any key format (e.g. dsk-…, sk-…)", text: $customKeyInput)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { submitCustomProvider() }
                    }

                    HStack {
                        Button("Add & Connect") {
                            submitCustomProvider()
                        }
                        .buttonStyle(UXPrimaryButtonStyle())
                        .disabled(customKeyInput.isEmpty || customBaseURLInput.isEmpty || isCustomConnecting)

                        if isCustomConnecting {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("Connecting to \(customBaseURLInput)…")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }

                        Spacer()
                    }

                    HStack(spacing: 6) {
                        if keyManager.isConfigured(.customOpenAI) {
                            Label("Connected. Models load from this endpoint and you can pick one below.", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundColor(UXStatus.active)
                                .lineLimit(2)
                        } else if let customError {
                            Label(customError, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundColor(UXStatus.danger)
                                .lineLimit(2)
                        } else {
                            Text("Adding again replaces this endpoint.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                    }
                }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.vertical, UXSpacing.md - 2)
            }
        }
    }

    private func submitCustomProvider() {
        guard !customKeyInput.isEmpty, !customBaseURLInput.isEmpty, !isCustomConnecting else { return }
        customError = nil
        isCustomConnecting = true
        keyManager.addCustomProvider(key: customKeyInput, baseURL: customBaseURLInput,
                                     allowInsecureHTTP: customAllowInsecureHTTP) { ok, message in
            isCustomConnecting = false
            if ok {
                customKeyInput = ""
            } else {
                customError = message ?? "Could not connect."
            }
        }
    }

    // MARK: - Configured Providers
    private var configuredProvidersSection: some View {
        VStack(alignment: .leading, spacing: UXSpacing.sm) {
            PrefSectionHeader(
                title: "Configured Providers (\(keyManager.configuredProviders.count))",
                subtitle: keyManager.configuredProviders.isEmpty ? nil : "The active provider drives chat."
            )
            PrefCard {
                if keyManager.configuredProviders.isEmpty {
                    Text("No providers configured yet. Add a key above, you can keep keys for many providers at once.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.horizontal, UXSpacing.lg)
                        .padding(.vertical, UXSpacing.md - 2)
                } else {
                    VStack(spacing: 0) {
                        ForEach(keyManager.configuredProviders) { provider in
                            providerRow(provider)
                            if provider != keyManager.configuredProviders.last {
                                Divider()
                                    .padding(.leading, UXSpacing.lg + 26 + UXSpacing.md)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func providerRow(_ provider: AIProvider) -> some View {
        let isActive = keyManager.currentProvider == provider
        // Monochrome chrome (see webProviderChip): the ACTIVE badge carries
        // selection in ember; provider color survives only as the rail/row
        // art problem — brand hues are content (provider brands), never
        // chrome state, so the status badge stays ember, not brand.
        let brandColor = UXColors.ember
        return HStack(spacing: UXSpacing.md) {
            RoundedRectangle(cornerRadius: UXRadius.sm)
                .fill(brandColor.opacity(0.16))
                .frame(width: 26, height: 26)
                .overlay(
                    Image(systemName: provider.icon)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(brandColor)
                )

            VStack(alignment: .leading, spacing: UXSpacing.xxs) {
                HStack(spacing: UXSpacing.xs) {
                    Text(provider.displayName)
                        .font(.body)
                    if isActive {
                        StatusBadge(text: "ACTIVE", tint: brandColor)
                    }
                }
                Text(providerCaption(provider))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    // Middle-cut: the key preview leads and the host/reason
                    // trails, tail truncation would hide exactly the point.
                    .truncationMode(.middle)
            }

            Spacer(minLength: UXSpacing.sm)

            HStack(spacing: UXSpacing.xs) {
                if !isActive {
                    Button("Use") {
                        keyManager.selectProvider(provider)
                    }
                    .controlSize(.small)
                    .help("Make this the active provider for chat")
                }

                Button {
                    testProvider(provider)
                } label: {
                    if providerBeingTested == provider {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 18, height: 14)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .controlSize(.small)
                .help("Test connection")
                .accessibilityLabel("Test \(provider.displayName) connection")

                Button(role: .destructive) {
                    pendingRemoval = provider
                } label: {
                    Image(systemName: "trash")
                }
                .controlSize(.small)
                .help("Remove this API key")
                .accessibilityLabel("Remove \(provider.displayName) API key")
            }
        }
        .padding(.horizontal, UXSpacing.lg)
        .padding(.vertical, UXSpacing.sm)
    }

    private func providerCaption(_ provider: AIProvider) -> String {
        let key = keyManager.providerKeyPreviews[provider] ?? ""
        if provider == .customOpenAI, let host = APIKeyManager.customOpenAIHost {
            return key.isEmpty ? "Base URL: \(host)" : "Base URL: \(host) · \(key)"
        }
        guard let status = keyManager.providerStatuses[provider] else {
            return key.isEmpty ? "Key stored" : "Key \(key)"
        }
        switch status {
        case .valid:
            return "Key \(key) · Connected"
        case .invalid(let reason):
            // Reasons come from the network (long URLs, HTML), cap at the
            // source so the row can't push its buttons out.
            return "Key \(key) · \(reason.prefix(80))"
        case .detecting:
            return "Key \(key) · Testing…"
        case .none, .untested:
            return "Key \(key) · Untested"
        }
    }

    private func testProvider(_ provider: AIProvider) {
        providerBeingTested = provider
        keyManager.testConnection(for: provider) { _ in
            DispatchQueue.main.async {
                providerBeingTested = nil
            }
        }
    }

    // MARK: - Web Chat (web-mode pane, no API key needed)
    //
    // One compact section: a master toggle (default ON for fresh installs;
    // stored OFF still wins) + icon-only provider chips when on. Names live in tooltips + VoiceOver only — 7 text rows would cost
    // ~364px, the chip flow costs ~120px. All state binds WebChatStore
    // (single writer); the toggle genuinely gates the feature (the store
    // tears webviews down when OFF).
    private var webChatSection: some View {
        VStack(alignment: .leading, spacing: UXSpacing.sm) {
            PrefSectionHeader(
                title: "Web Chat",
                subtitle: "Use provider websites inside Utilix, no API key needed."
            )
            PrefCard {
                PrefToggleRow(
                    icon: "globe",
                    title: "Enable Web Chat",
                    subtitle: webStore.isEnabled
                        ? "Adds an API | Web switch in AI chat"
                        : "Off = today's API-only chat, nothing changes",
                    showsDivider: webStore.isEnabled,
                    isOn: Binding(
                        get: { webStore.isEnabled },
                        set: { webStore.setEnabled($0) }
                    )
                )
                if webStore.isEnabled {
                    VStack(alignment: .leading, spacing: UXSpacing.xs) {
                        // Icon-only chips: 26px brand tiles (same asset as
                        // the palette switcher), dimmed when hidden. Tap
                        // toggles visibility. Names in tooltip + VO (icon
                        // discipline: chrome carries no text). + tile
                        // appends the inline URL adder; custom sites render
                        // after built-ins with their own × remove badge.
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 34), spacing: UXSpacing.xs)],
                                  spacing: UXSpacing.xs) {
                            ForEach(AIProvider.webChatProviders) { provider in
                                webProviderChip(provider)
                            }
                            ForEach(webStore.customSites) { site in
                                webCustomChip(site)
                            }
                            webCustomAddTile()
                        }
                        if showingCustomSiteAdder {
                            customSiteAdderRow
                        }
                        Text("Checked providers appear in the chat switcher.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, UXSpacing.lg)
                    .padding(.vertical, UXSpacing.sm)
                }

                // Launch preload (the reported "Couldn't load OpenAI / the
                // page took too long" card): the pane used to be built on
                // first open, so a cold entry load was something the user
                // watched. Warming it at launch moves that cost behind the
                // palette; the switch is here because each warm pane is real
                // memory.
                //
                // The copy names the real scope: it loads the providers you have
                // used, not just the one you land on, which is what makes
                // switching between them instant. Saying "the web pane" when it
                // builds up to maxPreloadedPanes of them would undersell what the
                // user is agreeing to spend memory on.
                PrefToggleRow(
                    icon: "bolt.horizontal.circle",
                    title: "Preload at Launch",
                    subtitle: webStore.preloadAtLaunch
                        ? "Loads your recent providers in the background so switching between chats is instant"
                        : "Each chat loads the first time you open it, which you will see",
                    showsDivider: true,
                    isOn: Binding(
                        get: { webStore.preloadAtLaunch },
                        set: { webStore.preloadAtLaunch = $0 }
                    )
                )

                // Pool size used to be a hardcoded 3 with nothing in the UI:
                // a user rotating through more providers than that had the
                // coldest pane rebuilt on every return (the reload the pool
                // exists to prevent) with no explanation. Each warm pane is a
                // live browser context, so the cost is stated in the row below.
                PrefRow(
                    icon: "square.stack.3d.up",
                    title: "Warm Panes",
                    subtitle: "How many provider sites stay loaded for instant switching",
                    showsDivider: true
                ) {
                    Picker("", selection: Binding(
                        get: { webStore.panePoolSize },
                        set: { webStore.panePoolSize = $0 }
                    )) {
                        ForEach(WebChatStore.panePoolRange, id: \.self) { size in
                            Text(size == WebChatStore.defaultPanePoolSize
                                 ? "\(size) (default)" : "\(size)").tag(size)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .accessibilityLabel("Warm web panes retained")
                }

                PrefRow(
                    icon: "memorychip",
                    title: "Web Chat Memory",
                    subtitle: webPaneSummary
                ) {
                    EmptyView()
                }
            }
        }
        .task { await refreshWebPaneSummary() }
        .onChange(of: webStore.panePoolSize) { _ in
            Task { await refreshWebPaneSummary() }
        }
    }

    /// Reads the WebContent children off-main (a pid sweep is a few ms, never
    /// on the main thread) and publishes the summary line.
    private func refreshWebPaneSummary() async {
        let count = webStore.retainedPaneCount
        let bytes = await Task.detached(priority: .utility) {
            WebChatFootprint.webContentBytes()
        }.value
        webPaneSummary = WebChatFootprint.paneSummary(paneCount: count, footprintBytes: bytes)
    }

    /// One 26px brand tile chip: ember ring when visible, dimmed when
    /// hidden. A real Button (VO traits kept), ≥24px target by size.
    /// Badge INSIDE the tile bounds (top-trailing inset, never a positive
    /// outward offset): the old x:+4/y:-4 overhung the 34px cell and read
    /// as one-sided cutoff. Same rule for the custom × below.
    private func webProviderChip(_ provider: AIProvider) -> some View {
        let visible = webStore.isProviderVisible(provider)
        let tile: CGFloat = 26
        return Button {
            webStore.setProviderVisible(provider, visible: !visible)
        } label: {
            // Monochrome chrome: the ember ring carries selection, not a
            // per-provider color wash (rainbow tiles broke the black-chrome
            // identity; provider color survives only as the rail icon art).
            RoundedRectangle(cornerRadius: UXRadius.sm)
                .fill(UXColors.glassFill.opacity(visible ? 1 : 0.4))
                .frame(width: tile, height: tile)
                .overlay(
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .strokeBorder(visible ? UXColors.ember.opacity(0.55) : Color.secondary.opacity(0.25),
                                      lineWidth: visible ? 1.5 : 1)
                )
                .overlay(alignment: .center) {
                    WebTileImage(provider: provider)
                        .frame(width: 16, height: 16)
                        .opacity(visible ? 1 : 0.35)
                }
                .overlay(alignment: .topTrailing) {
                    if visible {
                        // Decor badge (not a control): 10pt floor glyph,
                        // inside the tile corner like every other badge.
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(UXColors.ember)
                            .background(Circle().fill(Color(nsColor: .controlBackgroundColor)))
                            .accessibilityHidden(true)
                            .offset(x: -1, y: 1)
                    }
                }
                .frame(width: 34, height: 34, alignment: .center)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(provider.displayName): \(visible ? "shown" : "hidden") in the chat switcher. Click to \(visible ? "hide" : "show").")
        .accessibilityLabel("\(provider.displayName) web chat, currently \(visible ? "shown" : "hidden")")
        .accessibilityHint("Toggles whether \(provider.displayName) appears in the AI chat switcher")
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(visible ? "shown" : "hidden")
    }

    // MARK: - Custom websites (+ add, × remove, favicon persisted)

    @State private var showingCustomSiteAdder = false
    @State private var customSiteInput = ""
    @State private var customSiteError: String?
    @State private var customSiteAdding = false
    @State private var pendingCustomRemoval: WebCustomSite?

    /// Inline URL adder row (field + Add button + inline error, same
    /// language as the API key + custom-endpoint forms above). Favicon is
    /// fetched + downscaled + saved to customsites.sqlite on Add; failure
    /// still adds the site with a letter tile (favicon is enhancement,
    /// never a blocker).
    private var customSiteAdderRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: UXSpacing.xs) {
                TextField("Paste a website URL (https://…)", text: $customSiteInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .disabled(customSiteAdding)
                    .onSubmit { submitCustomSite() }
                Button(customSiteAdding ? "Adding…" : "Add") {
                    submitCustomSite()
                }
                .buttonStyle(UXPrimaryButtonStyle())
                .disabled(customSiteAdding || customSiteInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if customSiteAdding {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Fetching the site icon…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else if let customSiteError {
                Text(customSiteError)
                    .font(.caption)
                    .foregroundColor(UXStatus.danger)
            } else {
                Text("The icon is fetched once and saved on this Mac.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func submitCustomSite() {
        let input = customSiteInput
        customSiteError = nil
        customSiteAdding = true
        Task {
            let (_, error) = await webStore.addCustomSite(rawURL: input)
            await MainActor.run {
                customSiteAdding = false
                if let error {
                    customSiteError = error
                } else {
                    customSiteInput = ""
                    showingCustomSiteAdder = false
                }
            }
        }
    }

    /// + tile (dashed ember outline, same 26px cell): reveals the inline
    /// URL row. Inline form, not a sheet (Settings has no sheet precedent
    /// except fileImporter; inline matches the API key + custom-endpoint
    /// forms above).
    private func webCustomAddTile() -> some View {
        Button {
            showingCustomSiteAdder.toggle()
            customSiteError = nil
        } label: {
            RoundedRectangle(cornerRadius: UXRadius.sm)
                .strokeBorder(UXColors.ember.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                .frame(width: 26, height: 26)
                .overlay {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(UXColors.ember)
                }
                .frame(width: 34, height: 34, alignment: .center)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Add a website by URL — its icon is fetched and saved")
        .accessibilityLabel(showingCustomSiteAdder ? "Hide website URL field" : "Add a website by URL")
    }

    /// One custom-site chip: favicon bytes (or letter tile). Tap tile =
    /// toggle visibility; the × is a REAL sibling Button (never nested
    /// inside the tile button — nested Buttons double-fire) parked
    /// top-trailing INSIDE the 34px cell via a ZStack, not an overlay on
    /// the outer Button's label.
    private func webCustomChip(_ site: WebCustomSite) -> some View {
        let visible = webStore.isCustomVisible(id: site.id)
        return ZStack(alignment: .topTrailing) {
            Button {
                webStore.setCustomVisible(id: site.id, visible: !visible)
            } label: {
                RoundedRectangle(cornerRadius: UXRadius.sm)
                .fill(UXColors.glassFill.opacity(visible ? 1 : 0.4))
                .frame(width: 26, height: 26)
                .overlay(
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .strokeBorder(visible ? UXColors.ember.opacity(0.55) : Color.secondary.opacity(0.25),
                                      lineWidth: visible ? 1.5 : 1)
                )
                .overlay(alignment: .center) {
                    WebCustomTileImage(site: site)
                        .frame(width: 16, height: 16)
                        .opacity(visible ? 1 : 0.35)
                }
                .frame(width: 34, height: 34, alignment: .center)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("\(site.label) (\(site.url)): \(visible ? "shown" : "hidden"). Click to \(visible ? "hide" : "show").")
            .accessibilityLabel("\(site.label) website, currently \(visible ? "shown" : "hidden")")
            .accessibilityHint("Toggles visibility")
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(visible ? "shown" : "hidden")

            // Sibling remove (ZStack top-trailing, inside the 34px cell):
            // tapping × must ONLY remove, never toggle visibility too.
            Button {
                pendingCustomRemoval = site
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                    .background(Circle().fill(Color(nsColor: .controlBackgroundColor)))
                    .frame(width: 24, height: 24, alignment: .topTrailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove \(site.label)")
            .accessibilityLabel("Remove \(site.label) website")
            .accessibilityHint("Asks for confirmation, then deletes the site")
        }
        .frame(width: 34, height: 34, alignment: .center)
    }

    private var removalDialogPresented: Binding<Bool> {
        Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })
    }

    private var customRemovalDialogPresented: Binding<Bool> {
        Binding(get: { pendingCustomRemoval != nil }, set: { if !$0 { pendingCustomRemoval = nil } })
    }

    private func submitNewKey() {
        guard !apiKeyInput.isEmpty else { return }
        keyManager.addKey(apiKeyInput)
    }

    /// Clears the pasted secret once validation succeeds (the custom-endpoint
    /// flow already clears on success, this matches it, no shoulder-surfing
    /// residue, no accidental resubmit).
    private func clearKeyInputOnValid(_ status: APIKeyManager.KeyStatus) {
        if case .valid = status {
            apiKeyInput = ""
        }
    }

    // MARK: - Active Model
    private var modelSection: some View {
        VStack(alignment: .leading, spacing: UXSpacing.sm) {
            PrefSectionHeader(
                title: "Active Model",
                subtitle: keyManager.currentProvider.map { "From \($0.displayName)." }
            )
            PrefCard {
                if keyManager.currentProvider == nil {
                    Text("Add a provider key above to see its available models.")
                        .font(.body)
                        .foregroundColor(.secondary)
                        .padding(.horizontal, UXSpacing.lg)
                        .padding(.vertical, UXSpacing.md - 2)
                } else if keyManager.isLoadingModels {
                    HStack(spacing: UXSpacing.sm) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Loading models…")
                            .font(.body)
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, UXSpacing.lg)
                    .padding(.vertical, UXSpacing.md - 2)
                } else if keyManager.availableModels.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("No models available. Refresh or check your API key.")
                            .font(.body)
                            .foregroundColor(.secondary)
                        if let modelsError = keyManager.modelsError {
                            Text(modelsError)
                                .font(.caption)
                                .foregroundColor(UXStatus.warning)
                                .lineLimit(2)
                        }
                    }
                    .padding(.horizontal, UXSpacing.lg)
                    .padding(.vertical, UXSpacing.md - 2)
                } else {
                    HStack(spacing: UXSpacing.md) {
                        Text("Model")
                            .font(.body)
                        Spacer()
                        Picker("Active Model", selection: Binding(
                            get: { keyManager.selectedModel?.id ?? "" },
                            set: { newId in
                                keyManager.selectedModel = keyManager.availableModels.first(where: { $0.id == newId })
                            }
                        )) {
                            ForEach(keyManager.availableModels) { model in
                                Text(model.name).tag(model.id)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        Button {
                            keyManager.refreshActiveModels()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .controlSize(.small)
                        .help("Reload models from the active provider")
                        .accessibilityLabel("Reload models from the active provider")
                        .disabled(keyManager.isLoadingModels || keyManager.currentAPIKey.isEmpty)
                    }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.vertical, UXSpacing.md - 2)
            }

            // Probe-then-pick: the top hosts rejected the key, but lower
            // ranked candidates were never probed (secret not sprayed).
            // The user picks; exactly that host gets one direct probe.
            if let picker = keyManager.candidatePicker {
                PrefCard {
                    VStack(alignment: .leading, spacing: UXSpacing.xs) {
                        Text("Top matches rejected it, is your key from one of these?")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        ForEach(picker.candidates, id: \.self) { provider in
                            HStack(spacing: UXSpacing.sm) {
                                Image(systemName: provider.icon)
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                    .frame(width: 20)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(provider.displayName)
                                        .font(.system(size: 12, weight: .medium))
                                    Text(URL(string: provider.baseURL)?.host ?? provider.baseURL)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Button("Try") {
                                    keyManager.probePickedCandidate(provider: provider)
                                }
                                .buttonStyle(.plain)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(UXColors.ember)
                                .disabled(keyManager.keyStatus == .detecting)
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("Try \(provider.displayName)")
                            .accessibilityAddTraits(.isButton)
                        }
                    }
                    .padding(.horizontal, UXSpacing.lg)
                    .padding(.vertical, UXSpacing.sm)
                }
            }
        }
    }
    }
}

