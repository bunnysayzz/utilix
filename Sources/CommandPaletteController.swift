import Cocoa
import SwiftUI

extension Notification.Name {
    /// Posted when the menu-bar dropdown asks the palette to open on a utility.
    static let utilixPaletteOpenUtility = Notification.Name("UtilixPaletteOpenUtility")
    /// Posted when the palette should open its compact bug-report popover
    /// (footer bug icon tap or the "Report a Bug" search command).
    static let utilixOpenFeedbackPopover = Notification.Name("UtilixOpenFeedbackPopover")
    /// Bracket for modal dialogs above the palette (attach-image file panel):
    /// resigning key underneath one must not dismiss the palette.
    static let utilixPaletteModalWillShow = Notification.Name("UtilixPaletteModalWillShow")
    static let utilixPaletteModalDidHide = Notification.Name("UtilixPaletteModalDidHide")
}

// MARK: - CommandPaletteController
// Orchestrates the Command Palette lifecycle: hotkey registration, panel creation,
// toggling, positioning, and mode switching.
//
// Uses Carbon RegisterEventHotKey (same as Raycast/Alfred) to register the
// summon combo. The combo is stored (PaletteHotkey, default ⌘Space); a user
// who keeps Spotlight on ⌘Space records an alternative in Settings →
// Command Palette instead of fighting the system shortcut.

/// `ObservableObject` so the palette view can adopt `currentMode` when it
/// changes from outside the view: the AI global key calls `switchToAIMode()`
/// and the view follows. Nothing else depends on the conformance.
class CommandPaletteController: NSObject, ObservableObject {
    
    // MARK: - Properties
    private var panel: CommandPalettePanel?
    private let utilities: Utilities
    private var isVisible: Bool = false
    
    // The summon's Carbon registration belongs to ShortcutRegistrar now (one
    // handler, one id space, per-entry status). This controller owns what the
    // summon DOES, and the guide for when the combo is taken.

    // Debounce
    private var lastToggleTime: TimeInterval = 0

    /// Pending copy-pick auto-dismiss. Cancelled by any explicit show/hide so
    /// a re-summoned palette is never killed by the previous session's timer.
    private var pendingAutoHide: DispatchWorkItem?
    
    // MARK: - Mode State
    enum PaletteMode {
        case search
        case ai
    }
    @Published var currentMode: PaletteMode = .search
    
    /// For the registrar's dispatch (a Carbon callback cannot capture).
    static var shared: CommandPaletteController?
    
    // MARK: - Initialization
    init(utilities: Utilities) {
        self.utilities = utilities
        super.init()
        
        CommandPaletteController.shared = self
        
        // The palette can be switched off in Settings → General (menu-bar
        // only mode). When off, the hotkey stays unregistered so the stored
        // combo passes through to the system, and no setup guide nags.
        if utilities.interfaceMode.isPaletteEnabled {
            // Try to register the stored summon combo (⌘Space default).
            let registered = registerSummonHotkey()

            if !registered {
                // Registration failed: something else owns the combo
                // (Spotlight for ⌘Space, another app for a custom one). The
                // guide shows once per version (not once ever): a reclaimed
                // shortcut after an update otherwise strands the hotkey
                // silently forever. The hotkey itself is retried on every
                // launch + first activation, so freeing the combo later
                // still enables the summon without the guide.
                let lastGuideVersion = UserDefaults.standard.string(forKey: "UtilixSpotlightGuideVersion")
                if lastGuideVersion != Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    showSpotlightDisableGuide()
                } else {
                    AppLog.append("summon hotkey unavailable: \(utilities.paletteHotkey.displayString)")
                }
            }
        }
        
        // Listen for shortcut changes
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(hotkeySettingsChanged),
            name: NSNotification.Name("CommandPaletteHotkeyChanged"),
            object: nil
        )
        
        // Listen for interface-mode changes (palette on/off switch)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(interfaceModeChanged),
            name: .utilixInterfaceModeChanged,
            object: nil
        )

        // Modal dialogs above the palette (attach-image file panel)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(paletteModalWillShow),
            name: .utilixPaletteModalWillShow,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(paletteModalDidHide),
            name: .utilixPaletteModalDidHide,
            object: nil
        )

        // Swiping Spaces or changing displays with the palette up desyncs
        // the toggle (next hotkey hides instead of showing → double-press).
        // Auto-dismiss so every summon after a slide is one fresh show.
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(activeSpaceChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        // Belt for the resignKey rule: if focus leaves the app in the same
        // tick as the resign (Cmd+Tab race), the deferred panel check can
        // see a still-active app and wrongly stay, deactivation itself
        // always hides. Dialogs keep the app active, so they're unaffected.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidResignActive),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
        // Post-update safety net: a Sparkle relaunch races the dying old
        // process, which can still hold the Carbon registration when ours
        // runs (silent failure). One retry on first activation, when the
        // old process is gone.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActiveFirstTime),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        
        print("✅ CommandPaletteController initialized")
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        CommandPaletteController.shared = nil
    }
    
    // MARK: - The summon key
    //
    // One pass through the registrar registers the stored combo (⌘Space by
    // default) alongside every other entry, so the summon can no longer be the
    // one key with its own Carbon signature and its own idea of "registered".
    /// True when the combo is live. Re-running is idempotent: the registrar
    /// tears every registration down and rebuilds, so Settings changes and the
    /// first-activation retry can never stack duplicate refs.
    func registerSummonHotkey() -> Bool {
        let desired = utilities.paletteHotkey
        // Already live with the right combo? Leave the table alone: this
        // controller is built right after the launch pass, and re-registering
        // would tear down every other key for nothing.
        if ShortcutRegistrar.shared.registeredCombo(of: ShortcutRegistry.paletteSummonID) == desired {
            return true
        }
        ShortcutRegistrar.shared.apply(utilities: utilities)
        if ShortcutRegistrar.shared.status(of: ShortcutRegistry.paletteSummonID)?.isRegistered == true {
            AppLog.append("summon registered \(desired.displayString)")
            return true
        }
        return false
    }

    /// Fired by the registrar's dispatch. Internal, not private: the Carbon
    /// handler cannot reach a private member.
    func handleHotkeyTriggered() {
        let now = Date().timeIntervalSince1970
        guard now - lastToggleTime > 0.25 else { return }
        lastToggleTime = now

        DispatchQueue.main.async { [weak self] in
            // A modal grant/confirm is up (e.g. onboarding): firing now would
            // queue a surprise-open behind it. Swallow the keystroke.
            guard NSApp.modalWindow == nil else {
                print("⌨️ Hotkey swallowed: modal window up")
                return
            }
            // A sheet is up ON the panel (file picker / save panel, see
            // UtilixPanelPresenter): ordering the palette out would tear its own
            // sheet down mid-flow, so the keystroke is swallowed the same way a
            // modal window swallows it.
            if self?.panel?.isPresentingModal == true {
                print("⌨️ Hotkey swallowed: palette is hosting a modal sheet")
                return
            }
            self?.togglePalette()
        }
    }

    /// One-shot first-activation retry: if our launch-time registration lost
    /// the Sparkle-relaunch race (or the combo was freed since), claim it
    /// now. Loud either way so a dead hotkey is always diagnosable.
    private var didFirstActivationRetry = false

    @objc private func appDidBecomeActiveFirstTime() {
        guard !didFirstActivationRetry else { return }
        didFirstActivationRetry = true
        NotificationCenter.default.removeObserver(
            self, name: NSApplication.didBecomeActiveNotification, object: nil)
        guard utilities.interfaceMode.isPaletteEnabled else { return }
        guard ShortcutRegistrar.shared.status(of: ShortcutRegistry.paletteSummonID)?.isRegistered != true
        else { return }
        let combo = utilities.paletteHotkey.displayString
        let success = registerSummonHotkey()
        AppLog.append(success
            ? "summon \(combo) claimed on first activation (launch-time registration lost the race)"
            : "summon \(combo) still unavailable at first activation (something else holds it)")
    }
    
    // MARK: - Spotlight Disable Guide
    // Shows an alert guiding the user to free the combo. For the ⌘Space
    // default that means disabling Spotlight's shortcut; for a custom combo
    // it names the recorded keys and points at the recorder instead.
    private func showSpotlightDisableGuide() {
        // Once per version (not once ever): a reclaimed shortcut after an
        // update otherwise strands the hotkey silently forever. The "already
        // shown" marker key stays allowlisted for older installs.
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            UserDefaults.standard.set(version, forKey: "UtilixSpotlightGuideVersion")
        }
        UserDefaults.standard.set(true, forKey: "UtilixDidShowSpotlightGuide")
        let combo = utilities.paletteHotkey
        let isDefault = combo == .default
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            let alert = NSAlert()
            alert.messageText = isDefault ? "Set Up Cmd+Space for Utilix"
                : "Free \(combo.displayString) for Utilix"
            alert.informativeText = isDefault ? """
            To use Cmd+Space for Utilix (like Raycast), you need to disable Spotlight's shortcut first:

            1. Open System Settings → Keyboard → Keyboard Shortcuts → Spotlight
            2. Uncheck "Show Spotlight search" (or change its shortcut)
            3. Restart Utilix

            This is the same process used by Raycast and Alfred.
            """ : """
            \(combo.displayString) is already used by another app, so Utilix can't summon the palette with it.

            Pick a different combo in Settings → Command Palette → Toggle Palette, or free this one in the other app and restart Utilix.
            """
            alert.alertStyle = .informational
            if isDefault {
                alert.addButton(withTitle: "Open Keyboard Settings")
                alert.addButton(withTitle: "Later")
            } else {
                alert.addButton(withTitle: "Open Palette Settings")
                alert.addButton(withTitle: "Later")
            }

            let response = alert.runModal()

            if response == .alertFirstButtonReturn {
                if isDefault {
                    // Open System Settings → Keyboard Shortcuts
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.keyboard?Shortcuts") {
                        NSWorkspace.shared.open(url)
                    }
                } else {
                    // The combo is theirs to change: surface the recorder.
                    // Routed to our own Settings window — the old
                    // showSettingsWindow: selector was a SwiftUI Settings-scene
                    // artefact with no responder here, so the button did
                    // nothing at all.
                    self?.utilities.selectedPreferenceTab = .commandPalette
                    (NSApp.delegate as? AppDelegate)?
                        .showPreferencesWithTab(PreferenceTab.commandPalette.rawValue)
                }
            }
            
            // Also try to register again after a delay (user might have disabled Spotlight)
            DispatchQueue.main.asyncAfter(deadline: .now() + 10.0) { [weak self] in
                self?.applyPaletteEnabled()
            }
        }
    }
    
    // MARK: - Retry Registration (call after user frees the combo)
    /// Re-registers the CURRENT stored combo (Settings recorder writes it,
    /// then posts CommandPaletteHotkeyChanged which lands here). Loud both
    /// ways so a dead hotkey is always diagnosable, never silent.
    func retryHotkeyRegistration() {
        guard utilities.interfaceMode.isPaletteEnabled else { return }
        let combo = utilities.paletteHotkey.displayString
        let success = registerSummonHotkey()
        AppLog.append(success
            ? "summon \(combo) registered"
            : "summon \(combo) still unavailable (something else owns it)")
    }
    
    // MARK: - Interface Mode (palette on/off switch in Settings → General)
    /// Applies the current mode: register the hotkey when the palette is on,
    /// hide + unregister when it is off. Called at launch (via init path),
    /// on mode change, and on shortcut changes. The registrar gates the summon
    /// entry on this same mode, so one pass is the whole update.
    func applyPaletteEnabled() {
        if utilities.interfaceMode.isPaletteEnabled {
            retryHotkeyRegistration()
        } else {
            hidePalette()
            ShortcutRegistrar.shared.apply(utilities: utilities)
        }
    }
    
    @objc private func interfaceModeChanged() {
        DispatchQueue.main.async { [weak self] in
            self?.applyPaletteEnabled()
        }
    }
    
    /// Routes palette callers to the menu-bar dropdown when the palette is
    /// off (deep links must route instead of spawning nothing). The app
    /// delegate observes this and shows the popover (or Settings).
    private func routeToMenuBar() {
        print("🧭 Palette off (menu-bar-only mode), routing to menu-bar dropdown")
        hidePalette()
        FeatureRouter.post(.openMenuBarPopover)
    }
    
    // MARK: - Panel Lifecycle
    /// Pure toggle rule (unit-tested): the `isVisible` flag desyncs from the
    /// real window across Space/display switches and lost-key races, so the
    /// toggle checks ground truth. Flag-visible-but-window-gone means show
    /// (a stale hide already happened); only a truly-up window toggles off.
    static func toggleDecision(flagVisible: Bool, windowVisible: Bool) -> Bool {
        // Returns true = show, false = hide.
        flagVisible && windowVisible ? false : true
    }

    func togglePalette() {
        guard utilities.interfaceMode.isPaletteEnabled else {
            routeToMenuBar()
            return
        }
        if Self.toggleDecision(flagVisible: isVisible, windowVisible: panel?.isVisible ?? false) {
            showPalette()
        } else {
            hidePalette()
        }
    }

    /// Post-install/update showcase path: opens through the normal show flow
    /// plus a focus guarantee the plain path lacks. Background relaunches
    /// start inactive, and NSApp.activate is best-effort: without the verify
    /// step the panel opens unkeyed and the resign-hide trap kills it in the
    /// same tick (the "flashes then hides" report). One re-activate retry, a
    /// short resign-grace, then the caller decides (notification fallback).
    /// This is the one deliberate activation left: showPalette captured the
    /// paste target before it, and a pick reactivates that app before
    /// posting Cmd+V, so paste-back still works from the showcase.
    /// Does NOT touch hideIsToggle gating, Space/display dismissal, or Esc.
    func showPaletteForUpdateShowcase() {
        showPalette()
        guard isVisible, let panel else { return }
        // Toggle the grace window (resign events in the same tick as a
        // background-relaunch show must not dismiss what we just opened).
        showcaseGraceUntil = Date().addingTimeInterval(Self.showcaseResignGrace)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        if !panel.isKeyWindow {
            // One retry: the first activate can be swallowed while the
            // relaunch settles. After that, surrender, the caller's
            // isPaletteVisible check reports the miss honestly.
            print("⚠️ Palette showcase: panel not key after activate, retrying once")
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
        FeatureRouter.post(.paletteDidShow)
    }

    /// Deadline until which resign-key/auto-hide must not dismiss a showcase
    /// show (background-relaunch activation race). Checked by the panel's
    /// resign path and the controller-level deactivate observer.
    private var showcaseGraceUntil: Date?

    /// 0.6s: covers the activate-settle tick without swallowing a genuine
    /// later Cmd+Tab (grace expiry returns normal behavior).
    private static let showcaseResignGrace: TimeInterval = 0.6

    /// True while a showcase show is inside its activation grace window.
    private func inShowcaseGrace() -> Bool {
        guard let until = showcaseGraceUntil else { return false }
        if Date() < until { return true }
        showcaseGraceUntil = nil
        return false
    }
    
    /// `keepCapturedPasteTarget` is for chained shows (popover "Show
    /// all", the translate hotkey) where an earlier surface already
    /// captured the app to paste back into and Utilix may be frontmost
    /// by the time the palette opens.
    func showPalette(keepCapturedPasteTarget: Bool = false) {
        guard utilities.interfaceMode.isPaletteEnabled else {
            routeToMenuBar()
            return
        }
        // Ground truth over flag: a system dialog (confirm/file picker) can
        // hide the window behind our back (resignKey), leaving isVisible
        // true with no window. Refusing here stranded the hotkey forever ,
        // proceed to show unless the window is genuinely up.
        if isVisible, panel?.isVisible == true {
            panel?.orderFrontRegardless()
            panel?.makeKey()
            return
        }

        // Create panel if needed (lazy initialization, only once)
        if panel == nil {
            createPanel()
        }

        // Remember who to paste/type back into BEFORE showing anything.
        // The panel no longer activates the app, but chained surfaces
        // (popover, showcase) do, and capture after the show races that
        // activation and can record Utilix itself or a stale app.
        utilities.autoTypingManager.captureTargetApp(
            keepCapturedPasteTarget: keepCapturedPasteTarget)

        // DON'T reset mode, preserve AI/Search state across hide/show
        // DON'T recreate view, just show the existing panel

        panel?.showAnimated()
        isVisible = true
        // An explicit show wins over everything pending: a scheduled
        // copy-pick auto-hide must not kill this fresh session, and any
        // toggle-hide flag from a superseded hide is over.
        pendingAutoHide?.cancel()
        pendingAutoHide = nil
        panel?.hideIsToggle = false

        // Let the palette pages re-assert focus on the visible pane (the panel
        // hides via orderOut, which never re-fires SwiftUI onAppear).
        FeatureRouter.post(.paletteDidShow)

        // Web Chat warm: idle-schedule the default provider's first load
        // (~0.5s, after activation + Search focus win the first
        // milliseconds) so flipping to Web AI paints instantly. Once per
        // process lifetime, Web-enabled only, never on hide-paths: the
        // store owns the once-gate + disabled guard. Hide-before-fire
        // cancels (no WebKit spin-up for a flashed palette).
        scheduleWebChatWarm()

        print("🟢 Command Palette opened (mode: \(currentMode == .ai ? "AI" : "Search"))")
    }

    /// Idle Web Chat pre-warm (see showPalette). Token = fire date: if the
    /// palette hid before it fires, skip (the user never went near AI).
    private var webWarmToken: Date?

    private func scheduleWebChatWarm() {
        webWarmToken = Date().addingTimeInterval(WebChatStore.warmDelaySeconds())
        guard let token = webWarmToken else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + WebChatStore.warmDelaySeconds()) { [weak self] in
            guard let self, self.webWarmToken == token, self.isVisible else { return }
            self.webWarmToken = nil
            // MainActor hop: the store is @MainActor-isolated.
            Task { @MainActor in
                WebChatStore.shared.warmDefaultProvider()
            }
        }
    }
    
    /// Hides the palette.
    ///
    /// `immediately` exists for surfaces that are about to take over the screen
    /// in the same runloop (Settings). The animated path keeps the panel on
    /// screen for 0.12s, and during that window a presentation that activates
    /// the app does it with a visible Utilix panel in the window list — one of
    /// the inputs macOS uses when it decides a Space has to be revealed. Ordering
    /// the panel out first makes the "activate with nothing visible" guarantee
    /// (see AppDelegate.showPreferencesWithTab) actually hold.
    /// The focus-yield is skipped on that path on purpose: the caller is about to
    /// present its own window, and the idle check would race that window's order.
    func hidePalette(immediately: Bool = false) {
        if immediately {
            // Hard guarantee, not a state flip: the caller is about to
            // activate the app and order its own window front, and macOS only
            // skips the Mission Control Space reveal when NOTHING of ours is
            // visible. A prior animated hide already cleared isVisible while
            // leaving the panel on screen for its 0.12s fade, so this orders
            // out whatever is actually there, flag or no flag.
            isVisible = false
            pendingAutoHide?.cancel()
            pendingAutoHide = nil
            webWarmToken = nil
            panel?.orderOut(nil)
            panel?.alphaValue = 1
            panel?.hideIsToggle = false
            print("🔴 Command Palette closed (immediate)")
            return
        }
        guard isVisible else { return }

        // Immediate state update for responsiveness
        isVisible = false
        pendingAutoHide?.cancel()
        pendingAutoHide = nil
        // A hidden palette never needs the web warm: cancel the idle slot
        // (the token check in the fired block double-guards the race).
        webWarmToken = nil

        // Tell panel this is a programmatic hide
        panel?.hideIsToggle = true
        panel?.hideAnimated { [weak self] in
            self?.panel?.hideIsToggle = false
            // Post-orderOut yield (generation-guarded inside hideAnimated,
            // so a superseded hide never gets here).
            self?.yieldFocusIfIdle()
        }

        print("🔴 Command Palette closed")
    }

    /// Hands focus back when the palette was the last Utilix surface up ,
    /// the popover's popoverDidClose twin. Skipped while Settings, the menu,
    /// a utility window, or a modal owns the screen.
    private func yieldFocusIfIdle() {
        // The palette normally never activated the app, so there is
        // nothing to yield: ordering the panel out already returned key
        // to the target app's field. Hiding an inactive app would only
        // shuffle activation for no reason. Hide only when a surface
        // that did activate us (showcase, popover chain) left us
        // frontmost with nothing else up.
        guard NSApp.isActive else { return }
        let othersUp = NSApplication.shared.windows.contains {
            $0.isVisible && !($0 is CommandPalettePanel)
        }
        if !othersUp {
            NSApplication.shared.hide(nil)
        }
    }

    /// Copy-pick flows (clipboard, emoji, converter, capture button) dismiss
    /// through here, not raw asyncAfter: the work item is tracked, so an
    /// explicit re-show cancels it instead of being killed by it.
    func scheduleAutoHide(after seconds: Double) {
        pendingAutoHide?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.pendingAutoHide = nil
            self?.hidePalette()
        }
        pendingAutoHide = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    /// Brackets a modal dialog presented above the palette (attach-image file
    /// panel): resigning key underneath it must not dismiss the palette.
    func beginModal() { panel?.isPresentingModal = true }
    func endModal() { panel?.isPresentingModal = false }

    @objc private func paletteModalWillShow() { beginModal() }
    @objc private func paletteModalDidHide() { endModal() }

    /// Space/display slide with the palette up: dismiss via the normal path
    /// (synchronous flag flip, generation-guarded animation) so the next
    /// hotkey is always a single fresh show on the current Space.
    @objc private func activeSpaceChanged() {
        guard isVisible else { return }
        hidePalette()
    }

    @objc private func screenParametersChanged() {
        guard isVisible else { return }
        hidePalette()
    }

    @objc private func appDidResignActive() {
        guard isVisible else { return }
        // A showcase show racing activation: the resign is our own
        // background state, not the user leaving. The deferred panel check
        // applies the same grace (belt + suspenders, one tick each).
        if inShowcaseGrace() { return }
        // The palette is non-activating, so the app resigning active is
        // normal life (popover chain handing over, Settings closing),
        // not the user leaving. Only a palette that also lost key is
        // really dismissed; resignKey owns that path, this is the belt
        // for a Cmd+Tab race where resignKey saw a stale state.
        if panel?.isKeyWindow == true { return }
        hidePalette()
    }
    
    // MARK: - Panel Creation
    private func createPanel() {
        let newPanel = CommandPalettePanel()
        newPanel.showcaseGraceActive = { [weak self] in self?.inShowcaseGrace() ?? false }
        newPanel.onEscapeRequest = { [weak self] in self?.hidePalette() }
        newPanel.onDismiss = { [weak self] in
            // The panel's generation guard already suppresses stale hides
            // (a hide completing after a newer show never orders out), so
            // any onDismiss that fires means the window REALLY hid, the
            // flag must follow, whoever initiated it. The old early-return
            // when isVisible was true stranded the hotkey forever after
            // system dialogs (confirm/file pickers) hid the window behind
            // our back via resignKey.
            guard let self else { return }
            let wasFlagged = self.isVisible
            self.isVisible = false
            // Controller-driven hides already yield in their own completion;
            // yield here only for behind-our-back dismissals, so resigning
            // to a dialog doesn't strand us frontmost with no key window.
            if wasFlagged {
                self.yieldFocusIfIdle()
            }
        }
        panel = newPanel
        updatePanelContent()
        
        print("📦 CommandPalettePanel created")
    }
    
    private func updatePanelContent() {
        guard let panel = panel else { return }
        
        let contentView = CommandPaletteView(
            utilities: utilities,
            controller: self
        )
        
        panel.setContent(contentView)
    }
    
    // MARK: - Mode Switching
    func switchToAIMode() {
        currentMode = .ai
        // Don't call updatePanelContent(), it recreates the view and resets @State
        print("🤖 Switched to AI mode")
    }
    
    func switchToSearchMode() {
        currentMode = .search
        print("🔍 Switched to Search mode")
    }
    
    // MARK: - Resizing support
    func updatePanelHeight(isAIMode: Bool) {
        if isAIMode {
            panel?.expandForChat()
        } else {
            panel?.contractToSearch()
        }
    }
    
    // MARK: - Settings
    /// Re-registers the stored combo (posted by Utilities.paletteHotkey's
    /// didSet when the Settings recorder writes a new combo — same path as
    /// the legacy name this observes, so the recorder "just works").
    @objc private func hotkeySettingsChanged() {
        applyPaletteEnabled()
    }
    
    // MARK: - Deep Links (menu-bar dropdown → palette)
    /// Opens the palette with a specific utility pane focused. The menu-bar
    /// dropdown uses this for “Show all clipboard”, “New Snippet”, QR generate
    /// etc., so those flows surface inside the palette instead of spawning
    /// separate small windows.
    func openPalette(at section: UtilitySection, createSnippet: Bool = false, editingSnippetID: UUID? = nil, keepCapturedPasteTarget: Bool = false) {
        guard utilities.interfaceMode.isPaletteEnabled else {
            routeToMenuBar()
            return
        }
        if panel == nil {
            createPanel()
        }
        if !isVisible {
            showPalette(keepCapturedPasteTarget: keepCapturedPasteTarget)
        }
        currentMode = .search
        // Typed route (same name + userInfo shape as the legacy post, the
        // palette observer is untouched this phase).
        FeatureRouter.post(.openPaletteUtility(PaletteUtilityRoute(
            utilityID: section.paletteUtilityID,
            createSnippet: createSnippet,
            editingSnippetID: editingSnippetID
        )))
        // No NSApp.activate: the panel is non-activating on purpose, so
        // the app the user came from keeps its focused field and picks
        // can paste straight back into it. Just make sure we hold key.
        panel?.orderFrontRegardless()
        panel?.makeKey()
    }

    // MARK: - Public Accessors
    var isPaletteVisible: Bool { return isVisible }
    /// The live palette panel, for `UtilixPanelPresenter`: system panels attach
    /// as sheets to the surface the user is looking at. Nil until the first
    /// show (panels requested before any summon fall back to the key window).
    var paletteWindow: NSWindow? { panel }
    var paletteMode: PaletteMode { return currentMode }
    /// Lets views re-assert focus when a slow activation dropped it.
    var isPaletteKeyWindow: Bool { panel?.isKeyWindow ?? false }
}
