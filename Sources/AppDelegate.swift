import Cocoa
import SwiftUI
import Security
import ApplicationServices
import Carbon.HIToolbox
import UserNotifications
import CoreSpotlight

public class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSMenuDelegate {

    // Public so the executable target's main.swift can instantiate the delegate.
    public override init() {
        super.init()
    }
    private func setupMainMenu() {
        // If a menu already exists, don't overwrite
        if NSApp.mainMenu != nil { return }
        
        let mainMenu = NSMenu(title: "MainMenu")
        
        // App menu (standard macOS ordering: About, Settings…, Hide, Quit).
        // Settings… gets ⌘, per HIG; Hide keeps the system ⌘H muscle memory.
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Utilix", action: #selector(showAbout), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(togglePreferences), keyEquivalent: ",")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Hide Utilix", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Quit Utilix", action: #selector(quitApp), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)
        
        // Edit menu with standard commands to enable Cmd+C/V/X/A routing
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        
        NSApp.mainMenu = mainMenu
    }

    // MARK: - System Services + Deep Links
    /// Owns the NSServices provider for the app's lifetime (NSApp holds it
    /// weakly, a local would deallocate and silently unregister us).
    private var servicesProvider: ServicesProvider?

    private func setupServicesProvider() {
        let provider = ServicesProvider()
        // Selected text → same flow as the ⌥T hotkey minus the grab.
        // Services-menu invocations are explicit user gestures, so they may
        // unlock the vault like chat Send does (one interactive read).
        provider.onTranslateSelection = { [weak self] text in
            guard let self else { return }
            guard APIKeyManager.shared.ensureUnlockedForChat() else { return }
            let session = self.utilities.translateSession
            session.sourceText = text
            session.error = nil
            session.onComplete = nil
            if self.utilities.interfaceMode.isPaletteEnabled {
                CommandPaletteController.shared?.openPalette(at: .translate)
                session.run(apiKey: APIKeyManager.shared.currentAPIKey,
                            provider: APIKeyManager.shared.currentProvider ?? .openAI)
            } else {
                session.onComplete = { [weak self] result in
                    self?.utilities.copyToClipboard(result)
                    AppNotifications.send(title: "Translation ready",
                                          body: "Copied to clipboard.",
                                          sound: false)
                }
                session.run(apiKey: APIKeyManager.shared.currentAPIKey,
                            provider: APIKeyManager.shared.currentProvider ?? .openAI)
            }
        }
        // Selected text → Temp Note + open the note pane as feedback.
        provider.onAddSelectionToNote = { [weak self] text in
            guard let self else { return }
            _ = self.utilities.sendToTempNote(text)
            CommandPaletteController.shared?.openPalette(at: .tempNote)
        }
        // Finder files → the ONE compression batch runner the pane uses, with
        // the same saved settings read through the same reader (audit FC5).
        // The old version ran up to five converts concurrently inside a
        // DispatchGroup, read the raw defaults itself, capped at a hardcoded 5
        // and could run alongside a pane batch; per-file errors went to
        // compressError, which the user only saw if the pane happened to be
        // open. Now: sequential, one batch app-wide, and every failure is named
        // in the notification instead of collapsing into a tally.
        // Skips unsupported types honestly instead of failing the batch.
        provider.onCompressFiles = { [weak self] urls in
            guard let self else { return }
            let supported = urls.filter { self.utilities.isFileTypeSupported($0) }
            guard !supported.isEmpty else {
                AppNotifications.send(title: "Nothing to compress",
                                      body: "Only images and PDFs are supported.",
                                      sound: false)
                return
            }
            let started = self.utilities.runCompressionBatch(
                supported,
                settings: CompressionSettings.saved()
            ) { outcome in
                let title = outcome.errors.isEmpty
                    ? "Compressed \(outcome.completed) file\(outcome.completed == 1 ? "" : "s")"
                    : "Compressed \(outcome.completed) of \(outcome.attempted)"
                let body = outcome.errors.isEmpty
                    ? "See the File Compressor pane for results."
                    : outcome.errors.prefix(2).joined(separator: "\n")
                AppNotifications.send(title: title, body: body, sound: false)
            }
            if !started {
                AppNotifications.send(title: "Compression already running",
                                      body: "Stop it in the File Compressor pane, then try again.",
                                      sound: false)
            }
        }
        // Finder file URLs → newline-joined POSIX paths on the clipboard.
        provider.onCopyPOSIXPaths = { [weak self] text in
            guard let self else { return }
            self.utilities.copyToClipboard(text)
            AppNotifications.send(title: "Paths copied",
                                  body: text.components(separatedBy: "\n").count == 1
                                    ? "One path is on the clipboard."
                                    : "\(text.components(separatedBy: "\n").count) paths are on the clipboard.",
                                  sound: false)
        }
        // Finder folder (or file → parent) → new Terminal window there.
        // /usr/bin/open exits the moment Terminal takes over, so this never
        // blocks; failures surface honestly instead of silently no-op'ing.
        provider.onOpenInTerminal = { dir in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-a", "Terminal", dir.path]
            do {
                try MonitorProcess.run(process, timeout: 10)
            } catch {
                AppNotifications.send(title: "Couldn't open Terminal",
                                      body: "Terminal didn't take the folder.",
                                      sound: false)
            }
        }
        // Finder folder (or file → parent) → unique empty file + reveal.
        provider.onNewFileHere = { [weak self] dir in
            guard let self else { return }
            let taken = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))
                .map(Set.init) ?? Set<String>()
            let name = ServicesProvider.uniqueFileName(base: "Untitled", ext: nil, taken: taken)
            let url = dir.appendingPathComponent(name)
            guard FileManager.default.createFile(atPath: url.path, contents: Data()) else {
                AppNotifications.send(title: "Couldn't create the file",
                                      body: "The folder may not be writable.",
                                      sound: false)
                return
            }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        // Global flag, no input: single shared implementation with the
        // palette command (SystemToggles.toggleHiddenFiles).
        provider.onToggleHiddenFiles = {
            SystemToggles.toggleHiddenFiles()
        }
        self.servicesProvider = provider
        NSApp.servicesProvider = provider
        NSUpdateDynamicServices()
    }

    /// `utilix://open?pane=<paletteUtilityID>[&text=...]`, routes to the
    /// existing palette/send buses. Unknown panes are ignored (log only).
    public func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            // utilix://snap?action=<rawValue>: automation (Shortcuts, URL
            // schemes). Never a guess, and never a silent refusal: the caller
            // is a script, a Shortcut or the agent, none of which can see a
            // console log (audit WS1). Runs the same guarded path as hotkeys.
            if url.scheme?.lowercased() == "utilix", url.host?.lowercased() == "snap" {
                if let action = SnapLayoutEngine.parseAutomationURL(url) {
                    if utilities.isWindowSnapEnabled {
                        _ = utilities.windowSnapManager.snap(action)
                    } else {
                        AppNotifications.send(title: "Snapshot refused",
                                              body: "Window Snap is switched off. Turn it on in Settings.",
                                              sound: false)
                    }
                } else {
                    AppNotifications.send(title: "Snapshot refused",
                                          body: "Unknown action in \(url.absoluteString).",
                                          sound: false)
                }
                continue
            }
            guard url.scheme?.lowercased() == "utilix", url.host?.lowercased() == "open" else { continue }
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            var query: [String: String] = [:]
            for item in parts?.queryItems ?? [] {
                if let value = item.value {
                    query[item.name] = value
                }
            }
            guard let pane = query["pane"],
                  let section = UtilitySection.displayOrder.first(where: { $0.paletteUtilityID == pane }) else {
                print("⚠️ utilix:// unknown pane in \(url)")
                continue
            }
            if let text = query["text"], !text.isEmpty {
                switch section {
                case .translate:
                    utilities.translateSession.sourceText = text
                case .tempNote:
                    // S11: unauthenticated IPC, any local process or web page
                    // can fire utilix://. Writing a note with zero gesture is
                    // unsolicited-data injection, so only honor text= when the
                    // app is already frontmost (user is driving it).
                    if NSApp.isActive {
                        _ = utilities.sendToTempNote(text)
                    } else {
                        print("⚠️ utilix:// text= ignored while app is in background")
                    }
                default:
                    break
                }
            }
            CommandPaletteController.shared?.openPalette(at: section)
        }
    }
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var utilities: Utilities!
    private var preferencesWindow: PreferencesWindow?
    private var lastClickTime: TimeInterval = 0
    private var fullDiskAccessTimer: Timer?
    /// Menu-bar live title ticker (1s, app lifetime). Stored so the
    /// lifetime is explicit, invalidated on terminate like every timer.
    private var liveTitleTimer: Timer?
    
    // Appearance preview mode flag
    private var isAppearancePreviewMode = false

    // Global shortcuts
    private var globalShortcutMonitor: Any?
    private var keystrokeArtifactMonitor: Any?
    private var isProcessingGlobalShortcut: Bool = false
    
    // Carbon registration itself lives in ShortcutRegistrar (one pass, one
    // handler, per-entry status; audit/13-dynamic-shortcuts.md, section H).
    // What is left here is the ACTION table (see installShortcutDispatch) and
    // the two non-Carbon monitors: the ⌥X fallback below, and the keystroke
    // artifact swallower.
    
    // Command Palette (Raycast-style floating window)
    private var commandPaletteController: CommandPaletteController?
    
    // Full Disk Access revocation monitor (60s leg below). No cached grant
    // state lives here: every read goes through FullDiskAccessStatus live.
    
    /// True for the "Utilix Test" build produced by test/run_test.sh. Test
    /// builds skip the permission onboarding gates (and their quit-and-reopen
    /// loops) so the app opens straight into the UI; macOS-level grants still
    /// apply, but Utilix never nags or force-restarts. Test builds share the
    /// real Utilix data (Application Support + Keychain).
    private var isTestBuild: Bool {
        Bundle.main.object(forInfoDictionaryKey: "UtilixTestBuild") as? Bool == true
            || ProcessInfo.processInfo.environment["UTILIX_TEST_BUILD"] == "1"
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        print("🚀 Utilix starting up...")
        // Always-on lifecycle line (the print above is DEBUG-only): the
        // bug-report tail starts here on every launch.
        AppLog.append("launch \(UtilixVersion.short)")

        // Anonymous usage pulse (installs + DAU + versions, random ID only):
        // fire-and-forget, once per UTC day, silent on every failure path.
        // Opt out in Settings, About, Privacy.
        UsagePulse.maybePulse()

        // Local diagnostics (audit S10): MetricKit reports crashes and hangs on
        // the system's schedule; without a subscriber those reports went
        // nowhere and a user had nothing to hand back. Collection is local
        // only, nothing is sent.
        DiagnosticsCollector.shared.start()

        // Notification taps route into the app (pomodoro pane, Permissions
        // tab). Without a delegate, clicks just dismiss.
        UNUserNotificationCenter.current().delegate = self
        // No custom permission windows, ever (the launch wizard is deleted):
        // pro Mac apps check silently, degrade inline, and deep-link
        // Settings. Missing grants surface in gated features + the slim
        // Settings → Permissions status rows. Straight through to launch.
        MainActor.assumeIsolated {
            continueLaunchAfterPermissionGate()
        }
    }

    // MARK: - Update Safety Net (Phase A snapshot + Phase B verify)
    //
    // Pre-install capture (Sparkle willInstallUpdate → posted request):
    // flush debounced in-memory state to disk FIRST (an update that lands
    // mid-debounce window would otherwise snapshot stale counts), then
    // enumerate vault accounts (names only), SQLite counts, Tier-3 AI
    // defaults. Stored in-memory AND temp JSON (memory dies at relaunch).
    // Never blocks install: wrapped so a snapshot failure only logs.
    @objc private func capturePreUpdateSnapshot() {
        // Park WebKit FIRST (stop loads → storage writes settle while the
        // partition is hot), then flush debounced state, then snapshot.
        // Order matters: the snapshot reads the debounce window the flush
        // closes, and a mid-write bundle swap logs the user out everywhere.
        MainActor.assumeIsolated {
            WebChatStore.shared.parkAllPanes()
        }
        utilities.flushPersistence()
        let version = UtilixVersion.short
        let manager = APIKeyManager.shared
        let aiDefaults = Self.snapshotAIDefaults()
        // In-memory account names (no vault read): the pre-install capture
        // must never touch secrets mid-update.
        let supportURL = utilities.sharedMemoryManager.appSupportURL
        let snapshot = UpdateSafety.makeSnapshot(
            appVersion: version,
            keychainAccounts: manager.configuredKeyAccounts(),
            aiDefaults: aiDefaults,
            appSupportURL: supportURL)
        let storeResult = UpdateSafety.saveSnapshot(
            snapshot, in: UpdateSafety.snapshotsDirectory(appSupportURL: supportURL))
        UpdateSafety.saveStitchExtras(version: version,
                                      previews: manager.currentPreviewsByRaw(),
                                      validated: manager.currentValidatedByRaw(),
                                      in: UpdateSafety.snapshotsDirectory(appSupportURL: supportURL))
        switch storeResult {
        case .saved:
            UpdateLog.snapshot("Pre-update snapshot: \(snapshot.providersPresent.count) providers, "
                + "\(snapshot.sqliteRowCounts.count) domains, \(snapshot.aiDefaults.count) defaults (v\(version))")
        case .saveFailed(let reason):
            // Loud, not silent: without a snapshot the post-update verify
            // reports inconclusive instead of clean.
            UpdateLog.snapshot("Pre-update snapshot NOT saved (\(reason)), post-update verify will be inconclusive (v\(version))")
        }
    }

    /// Tier-3 AI UserDefaults that must survive updates (selection/metadata
    /// only, secrets live in the encrypted DB vault and are snapshotted by
    /// account name, never value). Missing keys are simply absent.
    /// Suite-injected variant exists for tests (UserDefaults.standard in prod).
    static func snapshotAIDefaults(from defaults: UserDefaults = .standard) -> [String: String] {
        snapshotAIDefaultsForSuite(defaults)
    }

    static func snapshotAIDefaultsForSuite(_ defaults: UserDefaults) -> [String: String] {
        var out: [String: String] = [:]
        let d = defaults
        if let v = d.string(forKey: "aiActiveProviderRaw") { out["aiActiveProviderRaw"] = v }
        if let v = d.string(forKey: "aiCustomOpenAIBaseURL") { out["aiCustomOpenAIBaseURL"] = v }
        if let v = d.string(forKey: "aiCustomOpenAIDefaultModel") { out["aiCustomOpenAIDefaultModel"] = v }
        if let dict = d.dictionary(forKey: "aiModelSelectionByProvider") as? [String: String] {
            for (k, v) in dict.sorted(by: { $0.key < $1.key }) { out["aiModelSelectionByProvider.\(k)"] = v }
        }
        if let dict = d.dictionary(forKey: "aiValidatedProviders") as? [String: Bool] {
            for (k, v) in dict.sorted(by: { $0.key < $1.key }) { out["aiValidatedProviders.\(k)"] = v ? "1" : "0" }
        }
        return out
    }

    // MARK: - Update Safety Net (Phase B verify + Phase C stitch)
    //
    // Post-update verify, once per version: diff the previous version's
    // snapshot against current state. Clean → mark verified, log. Dirty →
    // stitch missing providers as .untested placeholders (Phase C) + log
    // loudly (print = Console-visible; a notification would nag on every
    // update even when stitching succeeded). Missing UserDefaults / shrunk
    // domains are REPORTED ONLY, re-creating user data from counts is
    // impossible and fabricating it would be worse than the loss.
    private func verifyPostUpdateData() {
        let current = UtilixVersion.short
        guard !UpdateSafety.alreadyVerified(version: current) else { return }
        let supportURL = utilities.sharedMemoryManager.appSupportURL
        let snapshotsDir = UpdateSafety.snapshotsDirectory(appSupportURL: supportURL)
        // The snapshot that matters is the one taken by the PREVIOUS version
        // (pre-install). Find the newest snapshot that isn't this version.
        guard let snapshot = newestForeignSnapshot(currentVersion: current, in: snapshotsDir) else { return }
        let manager = APIKeyManager.shared
        // In-memory account names (no vault read): post-update launch stays
        // silent. Reachability is classified by the vault itself below.
        let rowCounts = UpdateSafety.rowCountsResult(appSupportURL: supportURL)
        let diff = UpdateSafety.diff(
            snapshot: snapshot,
            currentAccounts: manager.configuredKeyAccounts(),
            currentDefaults: Self.snapshotAIDefaults(),
            currentCounts: rowCounts.counts,
            countsComplete: rowCounts.complete)
        if diff.isClean {
            if diff.isCountsInconclusive {
                // Providers/defaults match, but counts couldn't be read:
                // inconclusive, not clean. Loud so a missing DB dir never
                // masquerades as a verified-healthy update.
                UpdateLog.verify("Update verify inconclusive: providers + defaults match "
                    + "\(snapshot.takenAtAppVersion) → \(current), but row counts "
                    + "could not be read (missing dir or open failure)")
            } else {
                UpdateLog.verify("Update verify clean: data survived \(snapshot.takenAtAppVersion) → \(current)")
            }
        } else {
            if !diff.missingProviders.isEmpty {
                let extras = UpdateSafety.loadStitchExtras(version: snapshot.takenAtAppVersion, in: snapshotsDir)
                manager.stitchMissingProviders(diff.missingProviders,
                                               previews: extras?.previews ?? [:],
                                               validated: extras?.validated ?? [:])
            }
            if !diff.missingDefaultsKeys.isEmpty {
                UpdateLog.verify("Update verify: \(diff.missingDefaultsKeys.count) AI defaults missing after update "
                    + "(reported only, never fabricated): \(diff.missingDefaultsKeys.joined(separator: ", "))")
            }
            for (domain, counts) in diff.shrunkDomains.sorted(by: { $0.key < $1.key }) {
                UpdateLog.verify("Update verify: \(domain) shrank \(counts.before) → \(counts.after) rows "
                    + "(reported only, per-file recreate lists in recreatedStores)")
            }
            if !diff.missingProviders.isEmpty {
                UpdateLog.verify("Update verify: stitched \(diff.missingProviders.count) provider(s) as untested: "
                    + "\(diff.missingProviders.joined(separator: ", "))")
            }
        }
        UpdateSafety.markVerified(version: current)
    }

    /// Newest snapshot whose taken-version differs from current (nil when
    /// none, first installs and versions that never snapshotted). Reads the
    /// durable snapshots dir (R2), never tmp.
    private func newestForeignSnapshot(currentVersion: String, in directory: URL? = nil) -> UpdateDataSnapshot? {
        let dir = directory ?? UpdateSafety.snapshotsDirectory(
            appSupportURL: utilities.sharedMemoryManager.appSupportURL)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil) else { return nil }
        let versions = files
            .filter { $0.lastPathComponent.hasPrefix("UtilixUpdateSnapshot-") }
            .map { $0.lastPathComponent
                .replacingOccurrences(of: "UtilixUpdateSnapshot-", with: "")
                .replacingOccurrences(of: ".json", with: "") }
            .filter { $0 != currentVersion }
            .sorted()
        for version in versions.reversed() {
            if let snapshot = UpdateSafety.loadSnapshot(forAppVersion: version, in: dir) {
                return snapshot
            }
        }
        return nil
    }

    // MARK: - Post-gate launch (silent permission posture, no windows)
    //
    // Everything after launch entry. Accessibility trust is read silently
    // (AccessibilityPermission.refreshTrustState maintains the sticky bit);
    // nothing prompts, nothing blocks, nothing restarts. Untrusted means the
    // limited app: gated features fail inline with a Settings deep link.
    @MainActor
    private func continueLaunchAfterPermissionGate() {
        // Silent posture read (pure, never prompts). The sticky bit it
        // maintains is what separates fresh-need from stale-grant in
        // Settings rows.
        let axState = AccessibilityPermission.refreshTrustState()
        switch axState {
        case .granted:
            print("✅ Accessibility permission granted")
        case .staleGrant:
            print("⚠️ Accessibility grant lost after update (toggle OFF/ON in Settings → Permissions), continuing limited.")
        case .freshNeed:
            print("⚠️ Continuing without Accessibility, automation features will report their own errors (grant anytime in Settings → Permissions).")
        }
        if !checkFullDiskAccess() {
            print("⚠️ Continuing without Full Disk Access, file features will report their own errors (grant anytime in Settings → Permissions).")
        }
        
        // Support hook: UTILIX_FDA_PROBE=1 forces one FDA auto-add trigger
        // at launch (used to verify the onboarding path end-to-end without
        // wiping real grants; harmless otherwise, denied reads just create
        // the Settings row, granted reads are no-ops).
        if ProcessInfo.processInfo.environment["UTILIX_FDA_PROBE"] != nil {
            let attempted = Utilities.attemptFullDiskAccessTrigger()
            print("🔐 FDA probe trigger attempted on \(attempted) protected files")
        }

        // Initialize utilities data model
        utilities = Utilities()

        // Launch at login: force-register on fresh installs (never test
        // builds — their transient path must not pollute real login
        // items). Runs before markSeen (which would destroy the fresh
        // signal). Existing installs that never enabled get the Settings
        // badge nag instead; status stays the source of truth, no stored
        // bool to drift.
        LaunchAtLoginManager.forceRegisterIfNeeded(
            isFreshInstall: UtilixVersion.lastSeenVersion() == nil,
            isTestBuild: isTestBuild)

        // UpdateSafety Phase A listener: Sparkle's willInstallUpdate hook
        // posts here (UpdateCenter has no Utilities reference). The
        // capture runs synchronously on the delegate callback, fast by
        // design (vault account names + 9 COUNT(*) reads, in-memory + temp JSON).
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(capturePreUpdateSnapshot),
            name: UpdateSafetySnapshotRequest.name,
            object: nil
        )

        // UpdateSafety Phase B: verify the previous version's snapshot (if
        // any) against current state, once per version. Runs AFTER Utilities()
        // exists (APIKeyManager vault loaded) and only when a snapshot for
        // the PREVIOUS version exists, first installs have nothing to diff.
        verifyPostUpdateData()
        
        // Start the update engine (no-op for the dev/test build, which has
        // no feed keys and is rebuilt constantly). Updates are forced ON:
        // clear any retired per-user opt-out first, then start (checks +
        // silent download/install, 12h schedule owns the rest). State lands
        // in UpdateCenter, Settings → About is the only surface rendering it.
        UpdateCenter.clearForcedUpdateKeys()
        UpdateCenter.shared.start()

        // Retired keys (the removed usage counters, scroll capture's old mode
        // flag): delete what is stored so no install carries a dead setting.
        // One-way, idempotent.
        PersistenceService.purgeRetiredKeys()
        
        // Install a minimal main menu with Edit commands so Cmd+C/V/X/A work everywhere
        setupMainMenu()

        // System Services (Services menu + Finder context): same-binary
        // provider reusing Translate/Note/Compress flows. Registration is
        // picked up by pbs on next login/launch; handlers assume a warm
        // instance (LSMultipleInstancesProhibited routes here).
        setupServicesProvider()
        
        // Create status item
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        
        if let button = statusItem.button {
            // Use monochrome icon for menu bar (crystal clear visibility)
            if let iconImage = NSImage(named: "UtilixMenuBar") {
                iconImage.isTemplate = true  // Makes it respect dark/light mode
                iconImage.size = NSSize(width: 18, height: 18)
                button.image = iconImage
            } else {
                // Try to load from bundle
                if let bundlePath = Bundle.main.path(forResource: "UtilixMenuBar", ofType: "png"),
                   let iconImage = NSImage(contentsOfFile: bundlePath) {
                    iconImage.isTemplate = true
                    iconImage.size = NSSize(width: 18, height: 18)
                    button.image = iconImage
                } else {
                    // Fallback to emoji if image not found
                    button.title = "🛠️"
                }
            }
            button.action = #selector(statusItemClicked(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = statusItemTooltip(for: utilities.interfaceMode)

            // Prevent event conflicts
            button.isEnabled = true
        }
        
        // Create popover for utilities
        setupPopover()

        // Web Chat launch warm: load the provider the user will land on before
        // anyone opens the pane, so a first entry load can never be the thing
        // they see. Scheduled late (~1.5 s) so it cannot compete with launch
        // work, and skipped entirely when the user keeps API chat or turned
        // the preload off (WebChatStore owns both gates).
        scheduleWebChatLaunchWarm()

        // NOTE: no global click-outside monitor, NSPopover .transient already
        // closes on outside clicks without waking the app for every mouse-down
        // system-wide. (The old monitor also compared locationInWindow against
        // a screen-space frame, so it could misfire.)

                // Setup global keyboard shortcut (Option+X for Mac Vision)
        setupGlobalKeyboardShortcuts() 
        
        // Initialize the Command Palette (Raycast-style floating window, triggered by Cmd+Space)
        commandPaletteController = CommandPaletteController(utilities: utilities)
        
        // Listen for shortcut settings changes
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(shortcutSettingsChanged),
            name: NSNotification.Name("ShortcutSettingsChanged"),
            object: nil
        )
        // The Focus entry is armed only once its Shortcuts shortcut exists; the
        // prerequisite check runs off-main and this is how the answer lands.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(shortcutPrerequisitesChanged),
            name: ShortcutPrerequisites.changedNotification,
            object: nil
        )
        
        // Palette-gated callers route here when the palette is switched off
        // (Settings → General → Menu bar only): surface the dropdown instead
        // so deep links never hit a dead end.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(openMenuBarPopoverRouted),
            name: .utilixOpenMenuBarPopover,
            object: nil
        )
        
        // If the dropdown is switched off while open, close it so a live
        // popover never outlives its own switch.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(interfaceModeChanged),
            name: .utilixInterfaceModeChanged,
            object: nil
        )
        
        // Start periodic Full Disk Access check (every 30 seconds) - delayed start
        DispatchQueue.main.asyncAfter(deadline: .now() + 60.0) {
            self.startFullDiskAccessMonitoring()
        }

        // Menu-bar live title (opt-in): 1s tick, early-out unless enabled.
        // One string compare per second is cheaper than Combine wiring for a
        // single toggled flag. Timer closures are @Sendable under Swift 6:
        // snapshot the MainActor-bound update as a closure value first so no
        // non-Sendable self crosses the hop. Stored (not fire-and-forget):
        // the timer lives for the app lifetime by design, and storing it
        // documents that instead of looking leaked (R5).
        let liveTitleUpdate: @Sendable () -> Void = { [weak self] in
            MainActor.assumeIsolated {
                self?.updateMenuBarLiveTitle()
            }
        }
        liveTitleTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            liveTitleUpdate()
        }

        // Post-install/update showcase: the FIRST launch of a fresh install
        // or a new version auto-opens the palette once (palette-enabled
        // modes only), so users see what the app does. Every other launch
        // stays silent (release notes remain one click away in Settings →
        // About). The seen-marker is written only AFTER the show lands (or
        // the fallback notifies), so a crash mid-show retries next launch.
        // Test builds (rebuilt constantly) and menu-bar-only mode (an
        // explicit user choice) never showcase.
        maybeShowcasePalette()

        // Artifact smoke sweep (env-gated, off for every normal launch): drives
        // every palette pane so a check can prove the assembled bundle renders
        // the whole UI, not merely that the process survived launch. See
        // LaunchSmoke, scripts/smoke_test_app.sh.
        LaunchSmoke.runIfRequested()
        LaunchSmoke.runOverlayProbeIfRequested()
        LaunchSmoke.runDragProbeIfRequested()
        LaunchSmoke.runSurfaceProbeIfRequested()
        LaunchSmoke.runShortcutsProbeIfRequested()
        // The only probe that drives a whole session rather than a surface, so it
        // needs the live Utilities (scripts/multisnap_probe.sh).
        LaunchSmoke.runMultiSnapProbeIfRequested(utilities: utilities)

        print("✅ Utilix initialization complete")
    }

    /// Update-showcase gate (pure rule in PaletteShowcaseGate): first launch
    /// of a new version + palette on + real build + no modal up → open once.
    /// Anything else falls through to the silent markSeenIfNew path AND the
    /// every-launch auto-open below (never both: the open is idempotent,
    /// but scheduling twice is sloppy).
    private func maybeShowcasePalette() {
        // First launch ever: the welcome tour replaces the palette pop
        // for this launch only. Skip or Finish sets its marker, so it
        // never auto-shows again. Later launches keep the behaviour
        // below untouched.
        let tourShown = MainActor.assumeIsolated {
            WelcomeTourWindowController.shared.showIfFirstLaunch(
                utilities: utilities,
                isTestBuild: isTestBuild,
                openPalette: { [weak self] in
                    self?.commandPaletteController?
                        .showPaletteForUpdateShowcase()
                })
        }
        if tourShown {
            UtilixVersion.markSeenIfNew(isTestBuild: isTestBuild)
            return
        }
        guard PaletteShowcaseGate.shouldShowcase(
            isTestBuild: isTestBuild,
            isNewVersion: UtilixVersion.isNewVersionSinceLastSeen(),
            paletteEnabled: utilities.interfaceMode.isPaletteEnabled,
            modalUp: NSApp.modalWindow != nil) else {
            UtilixVersion.markSeenIfNew(isTestBuild: isTestBuild)
            maybeShowPaletteOnLaunch()
            return
        }
        // Sparkle-relaunch race diagnostic: a still-alive old process holds
        // the Carbon hotkey registration, which explains a dead Cmd+Space.
        if let bundleID = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count > 1 {
            print("⚠️ Palette showcase: duplicate Utilix process detected (Sparkle relaunch race?), hotkey may be held by the old process")
        }
        // ~0.8s so activation settles (background relaunch starts inactive)
        // and any just-closed permission wizard finishes dismissing. The
        // wizard path funnels through here after its window closes, so this
        // never competes with it.
        print("📣 Palette showcase: new version \(UtilixVersion.short), opening palette once")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.fireShowcaseAttempt(isRetry: false)
        }
    }

    /// Palette auto-open on every launch (pure rule in PaletteLaunchOpen):
    /// quit+reopen lands with the palette up. Same 0.8s settle as showcase;
    /// a modal at fire time defers once (+5s), then stays silent (routine,
    /// not news — no notification fallback). Skipped for test builds and
    /// menu-bar-only, re-checked after each delay.
    private func maybeShowPaletteOnLaunch(isRetry: Bool = false) {
        guard PaletteLaunchOpen.shouldOpen(
            isTestBuild: isTestBuild,
            paletteEnabled: utilities.interfaceMode.isPaletteEnabled) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (isRetry ? 5.0 : 0.8)) { [weak self] in
            guard let self, PaletteLaunchOpen.shouldOpen(
                isTestBuild: self.isTestBuild,
                paletteEnabled: self.utilities.interfaceMode.isPaletteEnabled) else { return }
            if NSApp.modalWindow != nil {
                if !isRetry { self.maybeShowPaletteOnLaunch(isRetry: true) }
                return
            }
            self.commandPaletteController?.showPaletteForUpdateShowcase()
        }
    }

    /// One showcase attempt: open via the normal show path, mark seen only
    /// when it lands. A modal up defers once (5s); a show that still can't
    /// land falls back to a single notification instead of a dead flash.
    /// Every terminal outcome marks seen, only a crash retries next launch.
    private func fireShowcaseAttempt(isRetry: Bool) {
        guard utilities.interfaceMode.isPaletteEnabled else {
            // Switched to menu-bar-only during the delay: respect the
            // choice, stay silent.
            print("⏭️ Palette showcase skipped: switched to menu-bar-only")
            UtilixVersion.markSeen()
            return
        }
        if NSApp.modalWindow != nil {
            print("⏭️ Palette showcase deferred: modal window up")
            if !isRetry {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
                    self?.fireShowcaseAttempt(isRetry: true)
                }
                return
            }
            AppNotifications.send(title: "Utilix updated",
                                  body: "Press Cmd+Space to open the command palette.",
                                  sound: false)
            UtilixVersion.markSeen()
            return
        }
        commandPaletteController?.showPaletteForUpdateShowcase()
        if commandPaletteController?.isPaletteVisible == true {
            UtilixVersion.markSeen()
        } else {
            // Activation failed (background relaunch the OS wouldn't front):
            // notify once rather than flash-and-die, and mark so this never
            // nags on every launch.
            print("⚠️ Palette showcase: show did not land, falling back to notification")
            AppNotifications.send(title: "Utilix updated",
                                  body: "Press Cmd+Space to open the command palette.",
                                  sound: false)
            UtilixVersion.markSeen()
        }
    }

    /// Launch-time Web Chat preload (see the call site). Once per launch, and
    /// only when the store's gate says a warm is wanted.
    private func scheduleWebChatLaunchWarm() {
        // No build-type gate on purpose: the isolated test app must exercise
        // the same path as the shipped app, or this is verified nowhere.
        let delay = WebChatStore.launchWarmDelaySeconds()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard self != nil else { return }
            Task { @MainActor in
                WebChatStore.shared.warmAtLaunch()
            }
        }
    }

    /// Opt-in live text next to the menu-bar icon: pomodoro countdown first,
    /// then keep-awake dot, then next-meeting countdown. Icon-only otherwise.
    private func updateMenuBarLiveTitle() {
        guard let button = statusItem?.button else { return }
        guard utilities.menuBarLiveTitle else {
            if button.title != "" { button.title = "" }
            return
        }
        var title = ""
        if utilities.pomodoro.isRunning {
            title = PomodoroManager.formatted(utilities.pomodoro.remainingSeconds)
        } else if utilities.isKeepAwakeActive {
            title = "●"
        } else if let next = MeetingAgenda.nextLiveOrUpcoming(utilities.upcomingMeetings),
                  next.startsWithinMinutes < 60 {
            title = CalendarMeetings.countdownText(for: next)
        }
        if button.title != title {
            button.title = title
        }
    }
    
    private func setupPopover() {
        popover = NSPopover()
        popover.contentSize = NSSize(width: utilities.popoverWidth, height: utilities.popoverHeight)
        popover.behavior = .transient  // Close when clicking outside
        popover.animates = true
        popover.contentViewController = NSHostingController(
            rootView: ContentView(utilities: utilities, popover: popover)
        )
        
        // Set delegate for better control
        popover.delegate = self
        
        // Listen for appearance changes
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(updatePopoverSize),
            name: NSNotification.Name("PopoverAppearanceChanged"),
            object: nil
        )
    }
    
    // MARK: - Fullscreen-Space popover fix
    //
    // Sources (adapted, not copied): SO 35859623 ("Status Item NSPopover
    // won't display if app is fullscreened"), SO 29153729, Tokcat PR #12
    // (prepare-before-show: join-all-spaces/fullScreenAuxiliary/transient +
    // popUpMenu level + order-front-regardless), Claude-Usage-Tracker PR #257
    // (activate-before-show for accessory agents), VibeMeter CustomMenuWindow
    // ([.canJoinAllSpaces, .fullScreenAuxiliary, .transient]). Same shape as
    // Utilix: an accessory-agent app whose popover.show() without prior
    // activation renders onto the desktop Space behind another app's
    // fullscreen window, so the click appears to do nothing. Settings never
    // had this bug: it flips to .regular + NSApp.activate before ordering
    // front; the palette carries .fullScreenAuxiliary on its own panel.
    //
    // Fix = both halves: NSApp.activate(ignoringOtherApps:) BEFORE show so
    // AppKit composites onto the Space the user is looking at, plus
    // .fullScreenAuxiliary on the popover's host window after show
    // (belt-and-suspenders, the Ice/Stats/Itsycal recipe). The focus steal is
    // inherent: drawing over someone else's fullscreen Space requires
    // activation, same as every menu-bar app. .transient dismissal (outside
    // click / Esc) is unaffected.
    static func preparedPopoverBehaviors(from current: NSWindow.CollectionBehavior) -> NSWindow.CollectionBehavior {
        var prepared = current
        prepared.insert(.fullScreenAuxiliary)
        prepared.insert(.transient)
        return prepared
    }

    /// Stamps the fullscreen flags onto the live popover window. Must run
    /// AFTER show(): the window does not exist before, and AppKit may
    /// recreate it between shows, so this is re-applied every time.
    private func stampPopoverSpaceBehaviors() {
        guard let window = popover.contentViewController?.view.window else { return }
        window.collectionBehavior = Self.preparedPopoverBehaviors(from: window.collectionBehavior)
    }

    @objc private func updatePopoverSize() {
        DispatchQueue.main.async {
            // Smooth animation for size changes
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.25
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                self.popover.contentSize = NSSize(width: self.utilities.popoverWidth, height: self.utilities.popoverHeight)
            })
        }
    }
    
    // MARK: - Preview Support for Preferences
    func showPopoverForPreview() {
        guard let button = statusItem.button else { return }

        DispatchQueue.main.async {
            if !self.popover.isShown {
                // Same fullscreen-Space contract as the real dropdown
                // (activate-before-show, stamp-after-show).
                NSApp.activate(ignoringOtherApps: true)
                self.popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
                self.stampPopoverSpaceBehaviors()
                // Deliberately NOT made key: the sliders live in Settings and
                // stealing key fought Settings for focus mid-drag.
            }
        }
    }
    
    func hidePopoverPreview() {
        DispatchQueue.main.async {
            // Disable appearance preview mode
            self.isAppearancePreviewMode = false
            
            // Restore normal transient behavior
            self.popover.behavior = .transient
            
            if self.popover.isShown {
                self.popover.performClose(nil)
            }
        }
    }
    
    func enablePreviewMode() {
        DispatchQueue.main.async {
            // Enable appearance preview mode ONLY during active drag
            self.isAppearancePreviewMode = true
            
            // Change popover behavior to stay open during drag
            self.popover.behavior = .applicationDefined
        }
    }
    
    func disablePreviewMode() {
        DispatchQueue.main.async {
            // Disable appearance preview mode after drag ends
            self.isAppearancePreviewMode = false
            
            // Restore normal transient behavior (can close on outside click)
            self.popover.behavior = .transient
        }
    }
    
    // MARK: - Click-outside handling
    // NSPopover.behavior == .transient owns outside-click dismissal; no custom
    // global mouse monitor is installed (see applicationDidFinishLaunching).

    /// Ctrl-click (and two-finger taps delivered as left-clicks) count as
    /// right-click, so the dropdown is reachable however the user clicks.
    private func isControlClick(_ event: NSEvent) -> Bool {
        event.type == .leftMouseUp && event.modifierFlags.contains(.control)
    }

    @objc func statusItemClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        // Time-based debouncing to prevent rapid clicking without flickering
        let currentTime = Date().timeIntervalSince1970
        if currentTime - lastClickTime < 0.15 {
            return
        }
        lastClickTime = currentTime

        if event.type == .rightMouseUp || isControlClick(event) {
            // Right-click (or Ctrl-click / two-finger tap delivered as such):
            // native menu with built-in toggle (second right-click while
            // open dismisses, see showContextMenu).
            showContextMenu()
        } else if utilities.interfaceMode.isMenuBarEnabled {
            // Left-click: Show utilities popover
            showPopover()
        } else {
            // Menu-bar dropdown is switched off (palette-only mode): the
            // icon stays so Settings/quit remain reachable, open Settings.
            showPreferences()
        }
    }
    
    /// Fallback for palette-gated callers when the palette is off. The mode
    /// enum guarantees the dropdown is on in that case; Settings is the
    /// defensive fallback so the request never dies silently.
    @objc private func openMenuBarPopoverRouted() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.utilities.interfaceMode.isMenuBarEnabled {
                // Ensure open, never toggle: this often fires from a row
                // inside the already-open popover (e.g. "Show all"), and
                // showPopover() toggles, calling it blind would dismiss
                // the very dropdown the user is looking at.
                if !self.popover.isShown {
                    self.showPopover()
                }
            } else {
                self.showPreferences()
            }
        }
    }
    
    @objc private func interfaceModeChanged() {
        if popover != nil, !utilities.interfaceMode.isMenuBarEnabled, popover.isShown {
            popover.performClose(nil)
        }
        // A live menu must not outlive the switch that turned it off.
        // (The right-click menu is a synchronous NSMenu, it can't outlive
        // anything; this line only ever mattered to the retired panel.)
        // The tooltip names the surfaces that actually work in this mode
        // (the summon combo is freed for other apps in menu-bar-only mode).
        statusItem.button?.toolTip = statusItemTooltip(for: utilities.interfaceMode)
    }

    /// Per-mode tooltip so the icon never promises a dead surface.
    private func statusItemTooltip(for mode: InterfaceMode) -> String {
        switch mode {
        case .both:
            return "Utilix, click for utilities, right-click for menu · \(utilities.paletteHotkey.displayString) for the palette"
        case .paletteOnly:
            return "Utilix, click for Settings, right-click for menu · \(utilities.paletteHotkey.displayString) for the palette"
        case .menuBarOnly:
            return "Utilix, click for utilities, right-click for menu"
        }
    }

    /// The popover gets out of the way for a Mac Vision selection it summoned
    /// (the selector wants the screen, not a panel over it) and comes back when
    /// the capture ends. Restore never toggles: a cancel that raced the user
    /// reopening the popover must not close it.
    func hidePopoverForCapture() {
        popover.performClose(nil)
    }

    func restorePopoverAfterCapture() {
        guard !popover.isShown else { return }
        showPopover()
    }

    /// Show the menu-bar dropdown with one utility's row already expanded: the
    /// hand-off from a utility's Settings page to its live pane. The request
    /// rides the store because the expanded row is ContentView's own view
    /// state; `showPopover()` below brings the dropdown up as a normal summon.
    func showPopover(expanding utility: UtilitySection) {
        utilities.popoverRequestedUtility = utility
        showPopover()
    }

    /// Global-key path for the popover entry: hidden shows it, shown closes it.
    /// Deliberately the same `showPopover` the status item uses, so a key can
    /// never open the popover by a path the click does not take.
    private func togglePopoverFromShortcut() {
        guard NSApp.modalWindow == nil else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }

        // The palette no longer hides on resign timing (dialogs keep it),
        // so surfaces that take over dismiss it explicitly, never via
        // focus side effects. Immediate: this path activates the app right
        // below, and an activation must not run while a Utilix panel is still
        // on screen (the condition macOS uses to decide a Space needs
        // revealing).
        commandPaletteController?.hidePalette(immediately: true)

        // Decide synchronously (already on main): each click deterministically
        // toggles instead of two queued blocks serializing as close→reopen.
        let willClose = popover.isShown

        // Ensure we're on the main thread
        DispatchQueue.main.async {
            if willClose {
                self.popover.performClose(nil)
            } else {
                // Ensure normal behavior when opened from menu bar
                self.isAppearancePreviewMode = false
                self.popover.behavior = .transient
                
                // Close any existing context menu first
                self.statusItem.menu = nil

                // Remember who to type into before the popover steals focus.
                self.utilities.autoTypingManager.captureTargetApp()

                // Fullscreen-Space fix: activate BEFORE show so AppKit
                // composites onto the Space the user is looking at instead of
                // the desktop behind a fullscreen window (see
                // preparedPopoverBehaviors). Brief focus steal is inherent.
                NSApp.activate(ignoringOtherApps: true)

                // Show popover with proper positioning
                self.popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)

                // The popover window only exists after show(); stamp the
                // fullscreen flags every time (AppKit may recreate it).
                self.stampPopoverSpaceBehaviors()

                // Ensure popover becomes key
                self.popover.contentViewController?.view.window?.makeKey()
            }
        }
    }
    
    // MARK: - Right-click menu (native NSMenu)
    //
    // Sources (adapted, not copied): amantus-ai/vibetunnel
    // StatusBarMenuManager (right-click = NSMenu, OS owns dismiss/keyboard/VO),
    // steipete/Peekaboo StatusBarController (strip injected "standard" item
    // images), and StackOverflow 59635971 (statusItem.menu + performClick so
    // AppKit centers the menu under the icon). This REPLACES the custom
    // StatusMenuPanel/StatusMenuView (deleted): the panel's nonactivating
    // style meant outside clicks often never resigned key (nothing hid),
    // hover/keyboard fought over two selection states (flicker), and
    // right-click never toggled. A native menu dismisses on any outside
    // click, Esc, Cmd-Tab, or Spaces swipe, by construction.
    //
    // Centering (measured popUp, fixed 2026-09): the performClick route
    // (statusItem.menu + button.performClick) anchors the menu's leading
    // edge near the icon, so the menu read one-sided instead of centered
    // below it. We now show the SAME NSMenu via popUp(positioning:at:in:)
    // at an x-offset of (buttonWidth - menuWidth)/2, which puts the menu's
    // horizontal center exactly under the icon's center (see tests in
    // StatusMenuTests: "menu x-offset centers the menu under the icon").
    // Multi-display safe: popUp in the button's own coordinate space, so no
    // screen-space math can drift. Same four actions in the same order
    // (muscle memory), separators between every group, plus a disabled
    // version footer. Toggle: an open menu is cleared on second right-click
    // (menuDidClose clears either way, no monitor, nothing to leak).
    private func showContextMenu() {
        if popover.isShown {
            popover.performClose(nil)
        }
        // Explicit (see showPopover): the palette no longer yields on focus.
        // Immediate for the same reason: the menu takes over this beat.
        commandPaletteController?.hidePalette(immediately: true)
        guard let button = statusItem.button else { return }
        // Toggle: a second right-click while open dismisses.
        if StatusMenuModel.shouldDismissOnRightClick(menuOpen: statusItem.menu != nil) {
            statusItem.menu = nil
            return
        }
        // Runs on main (status-item click handler). canCheckForUpdates is a
        // nonisolated read by design (pure bundle-id check), so no hop.
        // The row stays visible in dev/test (About shows honest disabled
        // copy there), it just routes instead of checking.
        let includeUpdates = true
        let menu = NSMenu()
        menu.delegate = self
        menu.showsStateColumn = false
        menu.autoenablesItems = false
        for row in StatusMenuModel.rows(includeUpdates: includeUpdates) {
            switch row {
            case .separator:
                menu.addItem(.separator())
            case .action(let action):
                menu.addItem(menuItem(for: action))
            }
        }
        let footer = NSMenuItem(title: UtilixVersion.displayString, action: nil, keyEquivalent: "")
        footer.isEnabled = false
        menu.addItem(.separator())
        menu.addItem(footer)
        Self.stripMenuItemImages(menu)
        // Center under the icon: popUp pins the menu's top-LEFT at the
        // given point (Apple docs), so shift left by half the width delta.
        // Keep statusItem.menu assigned for the toggle/menuDidClose contract.
        statusItem.menu = menu
        button.highlight(true)
        menu.update()
        let x = StatusMenuModel.centeredMenuX(buttonWidth: button.bounds.width,
                                              menuWidth: menu.size.width)
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: button.bounds.maxY + 5), in: button)
    }

    /// One NSMenuItem per StatusMenuAction. Only genuinely-wired shortcuts
    /// get a keyEquivalent (the model's honest-hint rule, an unwired hint
    /// would lie). Targets are self with @objc selectors (same handlers the
    /// retired panel called).
    private func menuItem(for action: StatusMenuAction) -> NSMenuItem {
        let item: NSMenuItem
        switch action {
        case .settings:
            item = NSMenuItem(title: action.title, action: #selector(togglePreferences),
                              keyEquivalent: ",")
            item.keyEquivalentModifierMask = .command
        case .checkForUpdates:
            // Single update UI with one-click check: opens Settings → About
            // (which owns Check / Update Now) and starts the check at once,
            // so the user never clicks twice. Never triggers Sparkle
            // directly, About is the only surface that drives UpdateCenter.
            item = NSMenuItem(title: action.title, action: #selector(showAboutUpdates),
                              keyEquivalent: "")
        case .about:
            item = NSMenuItem(title: action.title, action: #selector(showAbout),
                              keyEquivalent: "")
        case .reportBug:
            // Opens Settings → About AND pops the bug form there (About
            // consumes utilities.settingsFeedbackRequested on change +
            // on appear, so the request survives every mount order).
            item = NSMenuItem(title: action.title, action: #selector(showFeedbackReport),
                              keyEquivalent: "")
        case .quit:
            item = NSMenuItem(title: action.title, action: #selector(quitApp),
                              keyEquivalent: "q")
            item.keyEquivalentModifierMask = .command
        }
        item.target = self
        item.toolTip = action.accessibilityHint
        return item
    }

    /// Routes the status-menu "Check for Updates…" row to Settings → About
    /// AND starts the check immediately, so one click both opens About and
    /// drives UpdateCenter (About keeps rendering progress from there).
    /// No-op when updates can't run (dev/test bundle) or a manual check is
    /// already in flight; About still opens either way.
    @objc private func showAboutUpdates(_ sender: Any?) {
        // Every summon brings Settings here (no close-on-summon exists), so
        // the tap always drives the check with its progress surface up.
        showPreferencesWithTab(PreferenceTab.about.rawValue)
        // Menu actions run on the main thread by AppKit contract.
        MainActor.assumeIsolated {
            guard StatusMenuModel.shouldStartCheckOnOpen(
                canCheck: UpdateCenter.canCheckForUpdates(),
                alreadyChecking: UpdateCenter.shared.isChecking
            ) else { return }
            UpdateCenter.shared.checkForUpdates()
        }
    }

    /// Strip macOS-injected "standard" item images (Peekaboo found the OS
    /// keys Settings…/Quit titles and reserves an image column). Called on
    /// build AND menuWillOpen, belt and suspenders per Peekaboo.
    private nonisolated static func stripMenuItemImages(_ menu: NSMenu) {
        for item in menu.items {
            item.image = nil
            item.onStateImage = nil
            item.offStateImage = nil
            item.mixedStateImage = nil
        }
    }

    public nonisolated func menuWillOpen(_ menu: NSMenu) {
        Self.stripMenuItemImages(menu)
    }

    /// Cleanup: the OS dismisses on outside click / Esc / Cmd-Tab / swipe ,
    /// this just drops our reference and un-highlights the button so the
    /// next right-click toggles fresh. (VibeTunnel menuDidClose pattern.)
    /// Runs synchronously: AppKit always calls NSMenuDelegate on the main
    /// thread, so no DispatchQueue hop (and no @Sendable closure) is needed ,
    /// the hop was the last Swift 6 Sendable warning source here.
    /// The pointer check skips the clear when a NEWER menu is already up
    /// (rapid right-click during dismiss must not kill the fresh menu).
    public nonisolated func menuDidClose(_ menu: NSMenu) {
        let closingMenuID = Unmanaged.passUnretained(menu).toOpaque()
        // NSStatusBarButton.highlight is MainActor-isolated in Swift 6 headers;
        // assumeIsolated re-enters safely: AppKit guarantees main thread here.
        MainActor.assumeIsolated {
            if let current = self.statusItem.menu,
               Unmanaged.passUnretained(current).toOpaque() == closingMenuID {
                self.statusItem.menu = nil
            }
            self.statusItem.button?.highlight(false)
        }
    }
    
    @objc func checkForUpdatesAction() {
        // Legacy entry kept for external callers: same one-click contract
        // as the status-menu row (open About + start the check).
        showAboutUpdates(nil)
    }
    
    @objc public func showPreferences() {
        showPreferencesWithTab(0) // Default to General tab
    }

    /// Deep link into one utility's own Settings page. Settings → Utilities is
    /// now a list of doors, so "settings for this utility" must land on that
    /// utility instead of a grid the user has to search through; the popover
    /// rows and the palette panes use this, and every path already routed
    /// through `showPreferencesWithTab` keeps working unchanged.
    /// (audit/12-settings-restructure.md)
    func showPreferences(utility: UtilitySection) {
        showPreferencesWithTab(PreferenceTab.utilities.rawValue)
        // Set after the summon: `setSelectedTab` deliberately starts every
        // visit on the grid, so the detail has to be applied on top of it.
        utilities.selectedUtilityDetail = utility
    }
    
    /// Summon outcome for Settings, palette-style: a summon while the window
    /// is up closes it, anything else brings the singleton here. Pure so the
    /// rule is pinned by test. The window is only ever ordered out, never
    /// destroyed, so toggling back reuses the same instance with its state.
    /// Explicit deep links (Add Key…, a permission callout, a bug-report
    /// request) call showPreferencesWithTab directly and always show — the
    /// same split the palette has between its hotkey and its deep links.
    enum SettingsSummon: Equatable { case bringHere, toggleOff }
    nonisolated static func settingsSummon(windowExists: Bool, windowVisible: Bool) -> SettingsSummon {
        windowVisible ? .toggleOff : .bringHere
    }

    /// Toggle entry for the surfaces whose whole job is "Settings": the app
    /// menu's Settings… (⌘,), the status-menu row, and the palette's gear.
    @objc public func togglePreferences() {
        switch Self.settingsSummon(windowExists: preferencesWindow != nil,
                                   windowVisible: preferencesWindow?.isVisible == true) {
        case .toggleOff:
            hidePreferences()
        case .bringHere:
            showPreferencesWithTab(utilities.selectedPreferenceTab.rawValue)
        }
    }

    /// Toggle-off. orderOut does not fire willClose, so everything the close
    /// observer would have done is done here explicitly: drop the raised
    /// fullscreen band and hand focus back when no Utilix surface is left on
    /// screen.
    public func hidePreferences() {
        guard let window = preferencesWindow, window.isVisible else { return }
        window.orderOut(nil)
        window.level = .normal
        // Leaving one level deep inside a utility must not survive the close
        // (owner's rule: coming back to Settings always shows the on/off grid,
        // so nobody is stranded inside a utility page they forgot about).
        utilities.selectedUtilityDetail = nil
        removeSettingsEscapeMonitor()
        restoreAccessoryPolicyAfterSettings()
        let othersUp = NSApplication.shared.windows.contains { $0.isVisible }
        if !othersUp {
            NSApplication.shared.hide(nil)
        }
    }

    public func showPreferencesWithTab(_ tabIndex: Int) {
        if preferencesWindow == nil {
            preferencesWindow = PreferencesWindow(utilities: utilities)
            // Restore the menu-bar-only identity when Settings goes away (only
            // a desktop show elevates it) and drop the raised band, so a session
            // that started in a fullscreen Space can never leave the window
            // floating later. Observed once at creation (singleton): fires for
            // X, Cmd+W, Esc, and programmatic close alike.
            NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: preferencesWindow,
                queue: .main
            ) { [weak self] _ in
                self?.restoreAccessoryPolicyAfterSettings()
                self?.preferencesWindow?.level = .normal
                // Same rule as hidePreferences: closing from a utility page
                // folds the page away with the window.
                self?.utilities.selectedUtilityDetail = nil
                self?.removeSettingsEscapeMonitor()
            }
            // The band Settings needs depends on the context it was summoned
            // into (desktop vs another app's fullscreen Space), and the context
            // can change while the window stays open: swiping Spaces, unplugging
            // a display. Re-evaluate instead of leaving a stale band behind.
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(settingsContextChanged),
                name: NSApplication.didChangeScreenParametersNotification,
                object: nil
            )
            NSWorkspace.shared.notificationCenter.addObserver(
                self,
                selector: #selector(settingsContextChanged),
                name: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil
            )
        }
        // Presentation contract lives with the window (PreferencesWindow.init):
        // a titled, NON-activating PANEL. Being a panel that macOS may
        // composite as an auxiliary window is what lets the same window join
        // another app's fullscreen Space instead of forcing a Mission Control
        // switch to a desktop (a plain .normal-level NSWindow cannot be placed
        // there at all). The band and the Space behavior are both
        // context-dependent and are set below, before the window is ordered
        // front.
        preferencesWindow?.setSelectedTab(tabIndex)
        // Every summon starts the pane at the top (the window is a singleton
        // that is only ordered out, so it would otherwise reopen at the old
        // scroll offset).
        utilities.settingsPresentationToken &+= 1
        // Re-center every show: the singleton kept its first-run position
        // across display unplug/Space switches.
        preferencesWindow?.recenterOnActiveScreen()
        refreshSettingsBand()
        // How Settings fronts depends on the context it was summoned into
        // (OverlayPresentation.presentsWithoutActivating):
        //
        // - Over another app's fullscreen Space, present WITHOUT activating
        //   this app. The activation policy flip to .regular is gone with it:
        //   it existed only so an activating window could front while the app
        //   stays menu-bar-only, and it cost a Dock-icon flash plus a Space
        //   association for activation to swipe to. The HIDE → ACTIVATE → SHOW
        //   dance is gone for the same reason: a non-activating panel does not
        //   swipe at all (measured by scripts/space_probe.sh).
        // - On an ordinary desktop, activate as before: an inactive app's
        //   .normal-level window fronts behind the active app's windows, and
        //   Settings has to be visible.
        //
        // The palette is ordered out first either way, because two Utilix
        // surfaces competing for key is its own bug (the window the user asked
        // for takes key).
        CommandPaletteController.shared?.hidePalette(immediately: true)
        preferencesWindow?.orderOut(nil)
        guard let window = preferencesWindow else { return }
        let raised = window.level.rawValue > NSWindow.Level.normal.rawValue
        // The singleton was last shown on some other Space; whether it is
        // pulled HERE or the user is pulled THERE is this flag's whole job
        // (OverlayPresentation.settingsSpaceBehavior). Set before ordering
        // front, same as the band, because both are read at order time.
        window.collectionBehavior = OverlayPresentation.settingsSpaceBehavior(raisedBand: raised)
        if OverlayPresentation.presentsWithoutActivating(raisedBand: raised) {
            OverlayPresentation.presentAuxiliaryPanel(window)
        } else {
            // Ordinary desktop: the pre-existing path, policy flip included.
            // Menu-bar (.accessory) apps have their windows shelved behind the
            // frontmost app (steipete.me 2025; the "Settings hides" reports),
            // so Settings briefly becomes .regular while it is up and drops
            // back on close. None of this is needed over a fullscreen Space,
            // where activating is the thing that moves the user.
            settingsElevationWanted = true
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        installSettingsEscapeMonitor()
    }

    /// Esc inside Settings: back one level first, then close. The close button's
    /// key equivalent is gone (a button key equivalent beats the responder chain
    /// and would close the window on the first press from a utility page), so the
    /// ladder is wired explicitly here rather than depending on the responder
    /// chain reaching `cancelOperation`, which SwiftUI views can swallow. Local
    /// monitors are how this app already handles keys it must not lose (the
    /// popover's arrows, the palette's catcher).
    private var settingsEscapeMonitor: Any?

    private func installSettingsEscapeMonitor() {
        guard settingsEscapeMonitor == nil else { return }
        settingsEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  event.keyCode == 53,
                  let window = self.preferencesWindow,
                  window.isVisible,
                  window.isKeyWindow
            else { return event }
            switch PreferencesWindow.escapeOutcome(hasOpenUtility: self.utilities.selectedUtilityDetail != nil) {
            case .backToGrid:
                self.utilities.selectedUtilityDetail = nil
                return nil
            case .close:
                self.hidePreferences()
                return nil
            }
        }
    }

    private func removeSettingsEscapeMonitor() {
        if let monitor = settingsEscapeMonitor {
            NSEvent.removeMonitor(monitor)
            settingsEscapeMonitor = nil
        }
    }

    /// Whether the current Settings session elevated the activation policy.
    /// Set on every desktop show, cleared on restore, so a close that races a
    /// show never drops the policy from under the fresh window.
    private var settingsElevationWanted = false

    /// Restores the menu-bar-only identity after Settings closes. No-op unless
    /// this session elevated (a desktop show does; a fullscreen one does not).
    private func restoreAccessoryPolicyAfterSettings() {
        guard settingsElevationWanted else { return }
        settingsElevationWanted = false
        NSApp.setActivationPolicy(.accessory)
    }

    /// Probe access (LaunchSmoke's shortcuts probe): the real Settings window,
    /// so the recorder pills can be measured where they are actually laid out.
    var debugPreferencesWindow: NSWindow? { preferencesWindow }

    /// Probe access (LaunchSmoke's surface probe): the facts the
    /// fullscreen-Space contract depends on, without making the window public.
    var debugPreferencesFacts: String {
        guard let window = preferencesWindow else { return "none" }
        return "onActiveSpace=" + (window.isOnActiveSpace ? "yes" : "no")
            + " key=" + (window.isKeyWindow ? "yes" : "no")
            + " visible=" + (window.isVisible ? "yes" : "no")
            + " level=" + String(Int(window.level.rawValue))
            // Which Space contract the last summon installed (the editor
            // reports the same fact): desktop=yes, fullscreen=no.
            + " moveToActiveSpace="
            + (window.collectionBehavior.contains(.moveToActiveSpace) ? "yes" : "no")
    }

    /// Keeps Settings in the band its context requires (see FullscreenContext):
    /// raised only while another app owns a fullscreen Space on the display the
    /// pointer is on, ordinary otherwise. Never a blanket "always on top".
    private func refreshSettingsBand() {
        guard let window = preferencesWindow else { return }
        window.level = FullscreenContext.currentLevel()
    }

    /// Space/display change with Settings up: the context it was summoned into
    /// may be gone, so re-evaluate the band instead of leaving the window above
    /// or below what the new context needs.
    @objc private func settingsContextChanged() {
        guard preferencesWindow?.isVisible == true else { return }
        refreshSettingsBand()
    }


    @objc func showAbout() {
        // No separate About window: About is its own Settings tab, so every
        // About entry point (menu bar, app menu) routes there.
        showPreferencesWithTab(PreferenceTab.about.rawValue)
    }

    /// Routes the status-menu "Report a Bug…" row to Settings → About and
    /// requests the bug form there. Runs on main by AppKit contract; About
    /// consumes the flag on change and on appear (either mount order pops).
    @objc func showFeedbackReport() {
        // Every summon brings Settings here (no close-on-summon exists), so
        // the tap always pops the form.
        showPreferencesWithTab(PreferenceTab.about.rawValue)
        utilities.settingsFeedbackRequested = true
    }
    
    @objc func quitApp() {
        // Flush everything (debounced snippet/QR/compress/rename/note saves
        // would otherwise be lost quitting inside the 0.75s window).
        utilities.flushPersistence()
        NSApplication.shared.terminate(nil)
    }
    
    public func applicationWillTerminate(_ notification: Notification) {
        // Clean up all global windows and protection
        utilities.cleanup()

        // Flush everything, not just clipboard (see quitApp).
        utilities.flushPersistence()

        // (No global click monitor to remove, .transient owns dismissal.)

        // Stop Full Disk Access monitoring
        fullDiskAccessTimer?.invalidate()
        fullDiskAccessTimer = nil
        liveTitleTimer?.invalidate()
        liveTitleTimer = nil

        print("✅ App termination cleanup completed")
    }
    
    // MARK: - Full Disk Access (MANDATORY)

    /// Single FDA truth for the app process (G2): delegates to the shared
    /// restricted-paths check. The old Safari-Bookmarks single-file probe
    /// disagreed with the Permissions tab and could report opposite states
    /// for the same grant.
    fileprivate func checkFullDiskAccess() -> Bool {
        FullDiskAccessStatus.isGranted()
    }

    // NOTE: the launch permission wizard (PermissionOnboardingWindow) and
    // both AX modals (stale-grant refresh alert, "Permission Refreshed!"
    // success alert) are deleted, not kept as fallback: custom permission
    // windows drift apart from the OS flow within a release. Silent checks
    // (AccessibilityPermission) + inline status + deep links replace them.
    
    private func restartApp() {
        // Relaunch without a tmp script file: the old version wrote +
        // chmod +x'd a shell script in $TMPDIR and executed it (fragile
        // under quarantine, leaves an exec bit in tmp). `sh -c` with a fixed
        // sleep carries no file, no exec bit, no cleanup.
        let bundlePath = Bundle.main.bundlePath
        let escaped = bundlePath.replacingOccurrences(of: "'", with: "'\\''")
        let task = Process()
        task.launchPath = "/bin/sh"
        task.arguments = ["-c", "sleep 1; open '\(escaped)'"]
        do {
            try task.run()
            print("🔄 Restart scheduled, terminating current instance...")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                NSApp.terminate(nil)
            }
        } catch {
            print("❌ Restart failed: \(error), staying running")
            AppNotifications.send(title: "Restart failed",
                                  body: "Relaunch Utilix manually.",
                                  sound: false)
        }
    }
    
    private func openFullDiskAccessPreferences() {
        // The trigger above runs synchronously, so our FDA row already
        // exists by now; the delay below is just a courtesy so Settings
        // finishes loading the list before the user looks at it.
        self.triggerFullDiskAccessAddition()
        
        // Small delay to let the trigger take effect
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            // Method 1: Try direct URL to Full Disk Access (works on macOS 13+)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                NSWorkspace.shared.open(url)
                return
            }
            
            // Method 2: Fallback for older macOS versions
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
                NSWorkspace.shared.open(url)
            }
        }
    }
    
    private func startFullDiskAccessMonitoring() {
        // Check every 60 seconds if Full Disk Access is still granted (less aggressive).
        // The timer NEVER stops on loss: revoking at runtime used to log once
        // and go permanently blind (no recovery detection, no user signal).
        fullDiskAccessTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }

            if !self.checkFullDiskAccess() {
                print("⚠️ Full Disk Access appears to be lost. Some features may not work properly.")
                self.warnFullDiskAccessLossOnce()
            } else if self.didWarnFDALoss {
                // Re-granted while running: say so, reset the latch.
                print("✅ Full Disk Access restored at runtime")
                self.didWarnFDALoss = false
            }
        }
    }

    /// One-shot runtime-revocation signal (not a 60s modal nag): file
    /// features fail with only console logs otherwise. A notification (tap
    /// routes to Settings → Permissions) instead of an alert: revocation
    /// while working must not steal focus with a modal.
    private var didWarnFDALoss = false
    private func warnFullDiskAccessLossOnce() {
        guard !didWarnFDALoss else { return }
        didWarnFDALoss = true
        print("⚠️ Full Disk Access was revoked, Trash/file/browser features will fail until re-granted.")
        AppNotifications.send(
            title: "Full Disk Access Was Revoked",
            body: "Re-grant it in Settings → Permissions to restore Trash and file features.",
            sound: false,
            category: .permissions)
    }
    
    private func triggerFullDiskAccessAddition() {
        // Synchronous in-process trigger (see Utilities
        // .attemptFullDiskAccessTrigger): the denied reads make tccd create
        // our FDA list row BEFORE Settings opens, so the user only slides.
        // Must stay synchronous, the old fire-and-forget background probes
        // (subprocess reads + tccutil reset) raced the Settings open and
        // users saw an empty list. No subprocesses (they attribute to the
        // child) and NO tccutil reset here (that wipes a live grant;
        // resetting is reset-permissions.sh's job only).
        let attempted = Utilities.attemptFullDiskAccessTrigger()
        print("🔐 FDA auto-add trigger attempted on \(attempted) protected files")
    }

    // MARK: - Permission deep links (Settings rows call these)
    //
    // No trigger pokes, no modals, no polling here: the caller pre-creates
    // the FDA list row synchronously (attemptFullDiskAccessTrigger) just
    // before opening Settings, and the AX row exists as soon as trust has
    // ever been checked. Views re-read live on appear / didBecomeActive.

    /// Opens System Settings → Privacy & Security → Accessibility. Called
    /// by the Permissions tab AX row (single opener; the three-candidate +
    /// fallback chain collapsed to the one canonical macOS 13+ URL plus a
    /// plain-Settings fallback).
    func openAccessibilityPreferencesFromPreferences() {
        if let url = URL(string: AccessibilityPermission.settingsURLString),
           NSWorkspace.shared.open(url) {
            print("🔗 Opened System Settings (Accessibility)")
            return
        }
        if let settingsURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
            NSWorkspace.shared.open(settingsURL)
            print("🔗 Opened System Settings app (fallback)")
        } else {
            print("❌ Failed to open System Settings")
        }
    }

    // MARK: - Global Keyboard Shortcuts
    //
    // Registration is ShortcutRegistrar's job. This file owns the ACTIONS: one
    // id → behaviour table, so a key can never fire a family that is off and a
    // new entry only needs a case here.

    /// Wired once, before anything can register.
    private func installShortcutDispatch() {
        guard ShortcutRegistrar.shared.action == nil else { return }
        ShortcutRegistrar.shared.action = { [weak self] id in
            self?.fireShortcut(id)
        }
    }

    /// What each registry entry does when its key fires. Carbon ids never leave
    /// the registrar, so every branch is keyed by the registry id.
    private func fireShortcut(_ id: String) {
        switch id {
        case ShortcutRegistry.paletteSummonID:
            // The controller does its own modal/sheet swallowing.
            CommandPaletteController.shared?.handleHotkeyTriggered()
            return
        case ShortcutRegistry.macVisionID:
            triggerMacVisionCapture()
            return
        case ShortcutRegistry.translateID:
            guard NSApp.modalWindow == nil else { return }
            triggerTranslateHotkey()
            return
        case ShortcutRegistry.screenshotID:
            guard NSApp.modalWindow == nil else { return }
            utilities.startScreenshot()
            return
        case ShortcutRegistry.focusToggleID:
            guard NSApp.modalWindow == nil else { return }
            SystemToggles.toggleFocus()
            return
        case ShortcutRegistry.popoverToggleID:
            // The menu-bar popover. Same show path as the status item, so the
            // fullscreen-Space contract and the palette-dismissal rule are the
            // ones already proven there.
            togglePopoverFromShortcut()
            return
        case ShortcutRegistry.aiChatID:
            // The AI chat, which lives inside the palette rather than in a
            // window of its own: summon, then ask for AI mode.
            guard NSApp.modalWindow == nil else { return }
            guard let palette = CommandPaletteController.shared else { return }
            palette.showPalette()
            palette.switchToAIMode()
            return
        default:
            break
        }
        // A modal grant/confirm is up: firing now would queue a surprise
        // action behind it.
        guard NSApp.modalWindow == nil else { return }
        if let action = SnapAction.allCases.first(where: { ShortcutRegistry.snapID($0) == id }) {
            triggerSnapHotkey(action: action)
            return
        }
        if id.hasPrefix("command.") {
            fireCommandHotkey(commandID: String(id.dropFirst("command.".count)))
        }
    }

    /// One registration pass. Called at launch, on any shortcut write, when the
    /// master switch flips, and when the palette's on/off mode changes.
    private func setupGlobalKeyboardShortcuts() {
        installShortcutDispatch()
        ShortcutRegistrar.shared.apply(utilities: utilities)
        updateMacVisionFallbackMonitor()
    }

    /// Carbon refused ⌥X (something else owns the combo): keep the old
    /// non-consuming global monitor as the last resort, watching whatever combo
    /// that entry actually holds instead of a hardcoded keyCode 7.
    private func updateMacVisionFallbackMonitor() {
        if let monitor = globalShortcutMonitor {
            NSEvent.removeMonitor(monitor)
            globalShortcutMonitor = nil
        }
        let status = ShortcutRegistrar.shared.status(of: ShortcutRegistry.macVisionID)
        guard status?.isRegistered == false,
              let entry = utilities.resolvedShortcut(ShortcutRegistry.macVisionID),
              entry.isBound, let combo = entry.combo else { return }
        globalShortcutMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == combo.keyCode,
                  PaletteHotkey.carbonModifiers(from: event.modifierFlags) == combo.modifiers else { return }
            DispatchQueue.main.async {
                self?.triggerMacVisionCapture()
                self?.suppressOptionXKeystrokeArtifact()
            }
        }
        AppLog.append("macvision carbon refused: fallback monitor on \(combo.displayString)")
    }

    /// Fires a bound command hotkey: a dock-tile match opens the palette at that
    /// pane (same rule as runPaletteCommand), otherwise the command's own action
    /// runs. Non-bindable ids can never arrive (excluded at bind time and by the
    /// registry), and are refused here anyway.
    private func fireCommandHotkey(commandID: String) {
        guard CommandHotkeys.isBindable(commandID) else { return }
        if let section = UtilitySection.displayOrder.first(where: { $0.paletteUtilityID == commandID }) {
            CommandPaletteController.shared?.openPalette(at: section)
            return
        }
        guard let cmd = PaletteCommand.allCommands(from: utilities).first(where: { $0.id == commandID }) else { return }
        cmd.action(utilities)
    }

    /// ⌃⌥ hotkey fire path: pref gates, then straight into the manager (which
    /// owns trust checks + refusal surfacing).
    private func triggerSnapHotkey(action: SnapAction) {
        guard utilities.shortcutsEnabled && utilities.isWindowSnapEnabled else { return }
        utilities.windowSnapManager.snap(action)
    }

    @objc private func shortcutSettingsChanged() {
        // One pass covers every family: the registry is the only input, so
        // there is nothing to reconcile per feature here.
        setupGlobalKeyboardShortcuts()
    }

    /// The Focus entry waits on a macOS Shortcuts shortcut existing (its
    /// prerequisite is checked off-main). When that answer changes, one more
    /// registration pass picks the key up or drops it.
    @objc private func shortcutPrerequisitesChanged() {
        setupGlobalKeyboardShortcuts()
    }
    /// ⌥T: grab the frontmost selection → translate → show in the palette
    /// pane (or clipboard-copy when the palette is switched off). Honors the
    /// master + per-feature shortcut toggles like ⌥X does.
    private func triggerTranslateHotkey() {
        guard utilities.shortcutsEnabled && utilities.translateShortcutEnabled else { return }
        guard utilities.isTranslateEnabled else { return }
        // The panel is the target surface: remember who to paste/type back
        // into BEFORE grabbing (grabbing never steals focus, but be safe).
        utilities.autoTypingManager.captureTargetApp()

        let grabbed = TranslateEngine.grabSelectedText()
            ?? TranslateEngine.grabViaCopy()
        let session = utilities.translateSession
        if let grabbed, !grabbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // ⌥T is an explicit send gesture: unlock the vault first (one
            // interactive read). Locked vaults surface the honest error in
            // the pane instead of running keyless.
            guard APIKeyManager.shared.ensureUnlockedForChat() else {
                session.sourceText = grabbed
                session.error = "The vault is locked. Send a chat message once to unlock, or add a key in Settings → AI."
                session.onComplete = nil
                if utilities.interfaceMode.isPaletteEnabled {
                    CommandPaletteController.shared?.openPalette(at: .translate, keepCapturedPasteTarget: true)
                }
                return
            }
            session.sourceText = grabbed
            session.error = nil
            session.onComplete = nil
            if utilities.interfaceMode.isPaletteEnabled {
                CommandPaletteController.shared?.openPalette(at: .translate, keepCapturedPasteTarget: true)
                session.run(apiKey: APIKeyManager.shared.currentAPIKey,
                            provider: APIKeyManager.shared.currentProvider ?? .openAI)
            } else {
                // Menu-bar-only mode: no pane to show in. Translate headless
                // and land the result on the clipboard with a signal.
                session.onComplete = { [weak self] text in
                    guard let self else { return }
                    self.utilities.copyToClipboard(text)
                    AppNotifications.send(title: "Translation ready",
                                          body: "Copied to clipboard.",
                                          sound: false)
                }
                session.run(apiKey: APIKeyManager.shared.currentAPIKey,
                            provider: APIKeyManager.shared.currentProvider ?? .openAI)
            }
        } else {
            // Nothing grabbed: deny and empty used to share one message
            // (denied users blamed their selection). The grabs above
            // already sheeted once if needed; explain honestly here.
            session.error = TranslateEngine.emptyGrabMessage(
                trusted: AccessibilityPermission.isEffectivelyTrusted(),
                pasteHint: "here")
            if utilities.interfaceMode.isPaletteEnabled {
                CommandPaletteController.shared?.openPalette(at: .translate, keepCapturedPasteTarget: true)
            }
        }
    }

    private func triggerMacVisionCapture() {
        // ⌥X is a toggle, like every other Mac Vision surface: a second press
        // during a live capture stops it. The old behavior was to ignore the
        // press ("Already processing capture"), which left Esc as the only
        // way out of the selection overlay.
        if Utilities.macVisionToggle(isCapturing: utilities.isMacVisionCapturing) == .stop {
            utilities.cancelMacVisionCapture()
            return
        }
        // Prevent multiple simultaneous captures
        guard !isProcessingGlobalShortcut else {
            print("🎯 Option+X ignored - Already processing capture")
            return
        }
        
        print("🎯 Option+X triggered - Starting Mac Vision capture")
        isProcessingGlobalShortcut = true
        
        // Close popover if open
        if popover.isShown {
            popover.performClose(nil)
        }
        
        // Close the command palette too if it is open, so the capture overlay
        // appears over the screen the user is looking at (not Utilix's own UI).
        commandPaletteController?.hidePalette()
        
        // Add a timeout safety mechanism
        let timeoutId = UUID().uuidString
        DispatchQueue.main.asyncAfter(deadline: .now() + 60.0) { [weak self] in
            if self?.isProcessingGlobalShortcut == true {
                print("⚠️ Mac Vision capture timeout - resetting (ID: \(timeoutId))")
                self?.resetGlobalShortcutState()
            }
        }
        
        // Trigger Mac Vision capture with on-screen feedback and proper cleanup.
        // Cancel-aware: the completion may be a "Capture cancelled" message
        // (Esc/timeout/Stop), reset the choke either way so ⌥X never goes
        // dead (the old code only reset on success + a 60s backstop).
        utilities.startMacVisionCapture { [weak self] result in
            guard let self = self else {
                print("❌ AppDelegate deallocated during Mac Vision capture")
                return
            }

            // Ensure state reset happens on main thread with proper cleanup
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }

                print("🔄 Resetting global shortcut state after Mac Vision completion")
                self.resetGlobalShortcutState()

                // Force focus reset to ensure next Option+X works immediately
                self.ensureProperFocusReset()

                // Surface the result: success toasts a paste hint, misses
                // and cancels say so (nothing silent, the old code only
                // printed to the log).
                if result.hasPrefix("✅") {
                    AppNotifications.send(title: "Mac Vision",
                                          body: result.replacingOccurrences(of: "✅ ", with: ""),
                                          sound: false)
                } else if result.contains("Capture cancelled") {
                    print("🔥 Mac Vision cancelled by user")
                } else {
                    AppNotifications.send(title: "Mac Vision",
                                          body: result.replacingOccurrences(of: "❌ ", with: ""),
                                          sound: false)
                }
                print("🔥 Mac Vision completed: \(result)")
            }
        }
    }
    
    private func suppressOptionXKeystrokeArtifact() {
        // Swallow the next local keyUp for X to avoid stray character in focused app.
        // One-shot: the monitor removes itself after the first keyUp so repeated
        // shortcut presses don't stack monitors.
        guard keystrokeArtifactMonitor == nil else { return }
        keystrokeArtifactMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            if let self, let monitor = self.keystrokeArtifactMonitor {
                NSEvent.removeMonitor(monitor)
                self.keystrokeArtifactMonitor = nil
            }
            if event.keyCode == 7 && event.modifierFlags.contains(.option) {
                return nil
            }
            return event
        }
    }
    
    // MARK: - On-Screen Toast Notifications
    
    private func resetGlobalShortcutState() {
        isProcessingGlobalShortcut = false
        print("✅ Global shortcut state reset")
    }
    
    private func ensureProperFocusReset() {
        // Ensure system focus is properly restored for next Option+X.
        // performCompleteMacVisionCleanup already hands focus back to the app
        // the user came from, so this must NOT re-activate Utilix (that would
        // steal focus again). We only clear lingering key/overlay state.
        DispatchQueue.main.async {
            NSApplication.shared.windows.forEach { window in
                if window.isKeyWindow && (window.className.contains("Selection") || window.className.contains("Overlay")) {
                    window.resignKey()
                }
            }
            print("🎯 Focus state cleared - ready for next Option+X")
        }
    }
    
    // REMOVED: showOnScreenToast function (was causing crashes)
    
    // MARK: - NSPopoverDelegate
    public func popoverShouldClose(_ popover: NSPopover) -> Bool {
        // If in appearance preview mode, don't allow closing on outside click
        if isAppearancePreviewMode {
            return false
        }
        
        // Normal mode: allow popover to close when clicking outside
        return true
    }
    
    public func popoverDidClose(_ notification: Notification) {
        // Clean up when popover closes
        DispatchQueue.main.async {
            // Ensure any context menus are cleared
            self.statusItem.menu = nil
            // Hand focus back: showing the popover activated Utilix, and
            // dismissing it left us frontmost with no key window, stranding
            // the user's next keystroke. Yield only when no other Utilix
            // surface (Settings, palette, utility window) is up. Never
            // while a pick paste is in flight: the paste engine is
            // reactivating the target app itself, and hide(nil) racing
            // that shuffle was part of the beep-and-no-paste bug. And
            // never when we are not active: focus already handed back.
            let popoverWindow = self.popover.contentViewController?.view.window
            let otherSurfaceUp = NSApplication.shared.windows.contains {
                $0.isVisible && $0 !== popoverWindow
            }
            if !otherSurfaceUp, NSApp.isActive, !PasteBackEngine.isPending {
                NSApplication.shared.hide(nil)
            }
        }
    }
    
    public func popoverWillShow(_ notification: Notification) {
        // Ensure popover is properly configured when showing
        DispatchQueue.main.async {
            // Close any existing context menus
            self.statusItem.menu = nil
        }
    }
    
    // 🛡️ SMART: App Termination Protection - Allow menu quit, prevent window-based quit
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        print("🛡️ Global Protection: App termination requested")
        
        // Check if the Mac Vision capture is still running
        if MacVisionGuard.isActive {
            print("🔥 Global Protection: Mac Vision OCR in progress - termination BLOCKED")
            return .terminateCancel
        }
        
        // Always allow termination - let the system handle it properly
        // The protection is at the window level, not app level
        // utilities is still nil if the user quits during launch onboarding
        // (the FDA/Accessibility modals run before it is assigned), that
        // used to trap on the implicit unwrap and crash instead of quitting.
        if let utilities {
            utilities.cleanup()
        } else {
            print("🛡️ Termination during launch onboarding, nothing to clean up")
        }
        return .terminateNow
    }
    
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        print("🛡️ Global Protection: Prevented app termination after last window closed")
        return false  // Never terminate when windows close - only allow menu quit
    }

    /// Spotlight taps on indexed commands/snippets land here. Routes through
    /// the existing palette buses (no new surfaces): commands open their
    /// pane, snippets open the pane editing that snippet.
    public func application(_ application: NSApplication,
                            continue userActivity: NSUserActivity,
                            restorationHandler: @escaping ([NSUserActivityRestoring]) -> Void) -> Bool {
        guard userActivity.activityType == CSSearchableItemActionType,
              let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String else {
            return false
        }
        if identifier.hasPrefix("cmd:") {
            let id = String(identifier.dropFirst(4))
            if let section = UtilitySection.displayOrder.first(where: { $0.paletteUtilityID == id }) {
                CommandPaletteController.shared?.openPalette(at: section)
                return true
            }
        } else if identifier.hasPrefix("snip:") {
            let uuid = String(identifier.dropFirst(5))
            if let snippet = utilities.snippets.first(where: { $0.id.uuidString == uuid }) {
                CommandPaletteController.shared?.openPalette(at: .snippets, editingSnippetID: snippet.id)
                return true
            }
            CommandPaletteController.shared?.openPalette(at: .snippets)
            return true
        }
        return false
    }
    
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        print("🛡️ Global Protection: App reopened - ensuring proper state")
        return true
    }
    
    deinit {
        // Clean up global shortcuts
        if let monitor = globalShortcutMonitor {
            NSEvent.removeMonitor(monitor)
            globalShortcutMonitor = nil
        }
        ShortcutRegistrar.shared.unregisterAll()
        
        // Clean up timers
        fullDiskAccessTimer?.invalidate()
        fullDiskAccessTimer = nil
        liveTitleTimer?.invalidate()
        liveTitleTimer = nil

        // Reset processing flags
        isProcessingGlobalShortcut = false
        
        print("🧹 AppDelegate cleaned up successfully")
    }
}

// MARK: - Silent auto-install busy source (idle gate)

extension AppDelegate: AutoInstallBusySource {
    /// Live while an auto-typing run is mid-flight (keystrokes landing in
    /// another app): a self-relaunch then would cut the run. Countdown
    /// showing counts as live too (the run is committed).
    var isAutoTypingLive: Bool {
        utilities.autoTypingManager.isTyping || utilities.autoTypingManager.showCountdown
    }
}

// MARK: - Notification Tap Routing
extension AppDelegate: UNUserNotificationCenterDelegate {
    /// Show banners even while we're the active app (phase changes arrive
    /// while the user works elsewhere in Utilix).
    public func userNotificationCenter(_ center: UNUserNotificationCenter,
                                       willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// Route taps: pomodoro → Pomodoro pane, calendar → Calendar pane (where
    /// Join is one keystroke), permissions → Settings tab, updates → Settings →
    /// About (the single update home). Clicks used to just dismiss; the meeting
    /// nudge was not routed at all until audit batch 6.
    public func userNotificationCenter(_ center: UNUserNotificationCenter,
                                       didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.content.categoryIdentifier
        await MainActor.run {
            if id == AppNotifications.Category.pomodoro.rawValue {
                CommandPaletteController.shared?.openPalette(at: .pomodoro)
            } else if id == AppNotifications.Category.permissions.rawValue {
                self.showPreferencesWithTab(PreferenceTab.permissions.rawValue)
            } else if id == AppNotifications.Category.updates.rawValue {
                self.showPreferencesWithTab(PreferenceTab.about.rawValue)
            } else if id == AppNotifications.Category.calendar.rawValue {
                CommandPaletteController.shared?.openPalette(at: .calendar)
            }
        }
    }
}

// MARK: - Removed Toast Window System (was causing crashes)


