import Foundation
import Cocoa
import Combine
import EventKit
import Network
import SwiftUI
import ApplicationServices
import Carbon.HIToolbox
import Compression
import ImageIO
import PDFKit
import AVFoundation
import UniformTypeIdentifiers
import CoreServices
import QuartzCore
import CoreGraphics
import Vision
import ScreenCaptureKit
import CoreMedia
import CoreVideo

// MARK: - App Surfaces (palette vs menu-bar dropdown)
/// Which ways into Utilix are switched on. A segmented control (not two
/// toggles) so the invalid state, both off, stranding the user with no way
/// back in, is unrepresentable. At least one surface is always live.
enum InterfaceMode: String, CaseIterable {
    case both
    case paletteOnly
    case menuBarOnly

    /// Decode with a safe fallback: unknown stored values mean "both".
    static func decode(_ raw: String?) -> InterfaceMode {
        guard let raw, let mode = InterfaceMode(rawValue: raw) else { return .both }
        return mode
    }

    var isPaletteEnabled: Bool { self != .menuBarOnly }
    var isMenuBarEnabled: Bool { self != .paletteOnly }

    var label: String {
        switch self {
        case .both: return "Both"
        case .paletteOnly: return "Palette only"
        case .menuBarOnly: return "Menu bar only"
        }
    }

    /// Plain-language consequence shown under the picker. Every mode keeps
    /// a way back into Settings, so no choice strands the user. Kept to one
    /// line each so switching modes never moves the row (pinned by test).
    var explainer: String {
        switch self {
        case .both:
            return "Palette on the summon key; utilities in the menu bar."
        case .paletteOnly:
            return "Menu-bar icon opens Settings; palette on the summon key."
        case .menuBarOnly:
            return "Summon key freed; everything in the menu-bar menu."
        }
    }
}

/// Settings → Command Palette keys + defaults, shared by the tab and the
/// panel so the two can never spell them apart (or disagree on the default
/// width, 700pt historic, again).
enum PalettePrefs {
    static let widthKey = "paletteWidth"
    static let animateKey = "paletteAnimateOpenClose"
    static let defaultWidth: Double = 700
    static let minWidth: Double = 540
    static let maxWidth: Double = 740

    static var width: Double {
        let w = UserDefaults.standard.object(forKey: widthKey) as? Double ?? defaultWidth
        return min(max(w, minWidth), maxWidth)
    }
    static var animateOpenClose: Bool {
        UserDefaults.standard.object(forKey: animateKey) as? Bool ?? true
    }
}

/// Single source for the user-visible version. Always the marketing version
/// ("1.0.0"), the build number (CFBundleVersion, e.g. 100) is Sparkle
/// plumbing and must never appear in UI. Pinned by test.
/// `lastSeenVersionKey` drives the once-per-version What's New: compared
/// against `short` at launch; matched versions never re-show.
enum UtilixVersion {
    /// UserDefaults key for the last version that showed What's New.
    static let lastSeenVersionKey = "utilix_last_seen_version"
    static var short: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }
    static var displayString: String { "Version \(short)" }
    static var copyright: String { "© 2026 Utilix" }

    /// What About's copy action puts on the pasteboard: product + marketing
    /// version, never the build number (VersionDisplayTests pins that the
    /// build is Sparkle plumbing and stays out of the UI).
    static var copyText: String { "Utilix \(short)" }

    /// True when this launch is a new version (fresh install or Sparkle
    /// update) the user hasn't seen yet. Pure, unit-tested.
    static func isNewVersion(lastSeen: String?, current: String) -> Bool {
        lastSeen != current
    }

    /// Convenience over the running bundle's version.
    static func isNewVersionSinceLastSeen() -> Bool {
        let lastSeen = UserDefaults.standard.string(forKey: lastSeenVersionKey)
        return isNewVersion(lastSeen: lastSeen, current: short)
    }

    /// Last-seen value, nil on fresh installs (drives the welcome variant).
    static func lastSeenVersion() -> String? {
        UserDefaults.standard.string(forKey: lastSeenVersionKey)
    }

    /// Records the current version as seen. Call AFTER the What's New
    /// surface appears (not before), so a crash mid-show retries next launch.
    static func markSeen() {
        UserDefaults.standard.set(short, forKey: lastSeenVersionKey)
    }

    /// Silent-update path: mark the current version seen when it is new,
    /// without showing anything. Test builds always mark (rebuilt
    /// constantly, every build would otherwise look "new" forever).
    /// Pure-readable, writes only when the marker differs.
    static func markSeenIfNew(isTestBuild: Bool = false) {
        guard isTestBuild || isNewVersionSinceLastSeen() else { return }
        markSeen()
    }
}

/// Post-install/update palette showcase gate. Pure rule (unit-tested) so
/// the AppDelegate path stays a thin if/else:
///   - test builds never showcase (rebuilt constantly, every build is "new")
///   - seen versions never re-showcase
///   - menu-bar-only never showcases (an explicit "no palette" choice, the
///     silent markSeen path runs instead so the marker stays honest)
///   - a modal up defers (AppDelegate retries once, then notifies)
/// The caller owns markSeen (only after the show lands) and the delays.
enum PaletteShowcaseGate {
    static func shouldShowcase(isTestBuild: Bool, isNewVersion: Bool,
                               paletteEnabled: Bool, modalUp: Bool) -> Bool {
        !isTestBuild && isNewVersion && paletteEnabled && !modalUp
    }
}

/// Every-launch palette auto-open gate. Pure rule (unit-tested): real
/// builds with the palette enabled open on every launch — quit+reopen
/// must land with the palette up, never silently off. Test builds and
/// menu-bar-only never open. Modals are handled at fire time (defer
/// once, then silent), not here, so a modal at launch never cancels.
enum PaletteLaunchOpen {
    static func shouldOpen(isTestBuild: Bool, paletteEnabled: Bool) -> Bool {
        !isTestBuild && paletteEnabled
    }
}

extension Notification.Name {    /// Posted when InterfaceMode changes so the palette controller can
    /// (un)register its hotkey and the app delegate can settle the popover.
    static let utilixInterfaceModeChanged = Notification.Name("UtilixInterfaceModeChanged")
    /// Posted when palette-gated code needs the menu-bar dropdown instead
    /// (palette disabled): the app delegate shows the popover (or Settings
    /// if that is off too, which the mode enum makes impossible, kept as a
    /// defensive fallback).
    static let utilixOpenMenuBarPopover = Notification.Name("UtilixOpenMenuBarPopover")
}

// MARK: - Full Disk Access status (single truth, G2)

/// Single FDA truth for the app process AND the Permissions tab: only
/// genuinely restricted paths count. There is deliberately NO fallback to
/// a world-readable path (it returns true on every Mac and once masked a
/// revoked grant behind a permanent green "Enabled").
enum FullDiskAccessStatus {
    nonisolated static func isGranted() -> Bool {
        let restrictedPaths = [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            "/System/Library/Extensions",
            "/private/var/db/dslocal/nodes/Default/users",
        ]
        for path in restrictedPaths {
            if FileManager.default.isReadableFile(atPath: path) {
                return true
            }
        }
        return false
    }
}

class Utilities: NSObject, ObservableObject {
    // MARK: - Memory Limits
    private let DEFAULT_CLIPBOARD_HISTORY_LIMIT = 100
    private let MAX_SNIPPETS = 20
    private let MAX_QR_CODES = 10
    private let MAX_QR_TITLE_LENGTH = 12
    private let MAX_COMPRESSED_FILES = 5
    /// Single-item byte caps: unbounded strings exploded their JSON stores,
    /// stalled saves, and risked OOM relaunch. Oversized input is rejected
    /// with a message, never silently truncated.
    static let maxClipboardItemBytes = 256 * 1024
    static let maxSnippetContentBytes = 256 * 1024
    static let maxTempNoteBytes = 1024 * 1024
    /// Reverse-log depth for batch rename (newest first).
    static let maxRenameBatches = 10
    
    // MARK: - Published Properties
    // Popover appearance settings
    @Published var popoverWidth: CGFloat = 260
    @Published var popoverHeight: CGFloat = 350
    @Published var textScaleFactor: CGFloat = 1.0

    /// Last user-facing QR/compression failure, shown as an inline banner by
    /// the palette composers and legacy windows. Nil when healthy.
    @Published var qrError: String? = nil
    /// Path of the last QR export, so the pane can confirm the save and offer
    /// "Reveal in Finder" instead of leaving the user guessing (audit: a save
    /// that succeeds must not look like it did nothing).
    @Published var qrLastExportPath: String? = nil
    /// Path of the logo inset into generated codes, or nil for none (QR P2).
    /// Persisted, and the single source every surface reads, so the pane, the
    /// palette command and the next launch all inset the same image.
    @Published var qrLogoPath: String? = UserDefaults.standard.string(forKey: QRLogo.defaultsKey) {
        didSet {
            guard !isLoadingData, oldValue != qrLogoPath else { return }
            if let path = qrLogoPath {
                UserDefaults.standard.set(path, forKey: QRLogo.defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: QRLogo.defaultsKey)
            }
            refreshQRCodeThumbnails()
        }
    }
    /// Result of the last "save all codes" run: what was written, where, and
    /// what refused. Nil until the user has run one.
    @Published var qrBatchExportReport: QRBatchExportReport? = nil
    /// True while a whole-list export is rendering, so the button can say so.
    @Published var isExportingAllQRCodes = false

    /// Clipboard image OCR (audit S8): status sentence while a read is running
    /// or when it refuses, plus the text that came out. The pane shows both, so
    /// there is no silent no-op. Nil status means nothing to report.
    @Published var clipboardOCRStatus: String? = nil
    @Published var clipboardOCRText: String? = nil
    /// Why the last clipboard/snippet pick copied instead of pasting
    /// (permission missing, Secure Input, target gone). Shown as a
    /// banner in the palette and the menu-bar dropdown; nil when the
    /// last pick pasted or copied on purpose. Never a silent failure.
    @Published var pasteNotice: String? = nil
    @Published private(set) var pasteNoticeKind: PasteNoticeKind? = nil
    @Published private(set) var pasteNoticeAction: PasteNoticeAction? = nil
    /// Notice kinds the user dismissed this session: later picks of the
    /// same kind copy quietly instead of nagging on every pick.
    private var dismissedPasteNoticeKinds: Set<PasteNoticeKind> = []
    private var isRestartingForPermission = false
    private let pasteBackEngine = PasteBackEngine()

    /// Show a paste notice unless this kind was dismissed this session.
    /// Returns true when shown (caller stays open), false when the pick
    /// should just copy and hide.
    @discardableResult
    func showPasteNotice(_ content: PasteNoticeContent) -> Bool {
        guard PasteBack.shouldShowNotice(
            kind: content.kind, dismissed: dismissedPasteNoticeKinds)
        else {
            clearPasteNotice()
            return false
        }
        pasteNotice = content.text
        pasteNoticeKind = content.kind
        pasteNoticeAction = content.action
        return true
    }

    func clearPasteNotice() {
        pasteNotice = nil
        pasteNoticeKind = nil
        pasteNoticeAction = nil
    }

    /// Banner X: remember the kind so it does not nag again this session.
    func dismissPasteNotice() {
        if let pasteNoticeKind {
            dismissedPasteNoticeKinds.insert(pasteNoticeKind)
        }
        clearPasteNotice()
    }

    /// Banner button: the one tap that fixes it.
    func performPasteNoticeAction() {
        switch pasteNoticeAction {
        case .openAccessibilitySettings:
            // Ask macOS first so Utilix is in the list, then deep-link
            // to the exact pane. No hunting through System Settings.
            if !CGPreflightPostEventAccess() {
                _ = CGRequestPostEventAccess()
            }
            AccessibilityPermission.openSettings()
        case .restartUtilix:
            restartUtilix()
        case .openInstalledUtilix:
            openInstalledUtilix()
        case nil:
            break
        }
    }

    /// Relaunch in place: macOS freezes the PostEvent verdict per
    /// process, so a fresh process is what makes a granted toggle work.
    /// Detached helper waits for this PID to exit, then opens the same
    /// bundle fresh (see RelaunchCommand). Opening a second instance
    /// while we still run, then terminating, just quit the app: the
    /// new instance handed off to the dying one and died with it.
    func restartUtilix() {
        guard !isRestartingForPermission else { return }
        isRestartingForPermission = true
        let command = RelaunchCommand.make(
            pid: ProcessInfo.processInfo.processIdentifier,
            bundlePath: Bundle.main.bundlePath)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: command.executable)
        task.arguments = command.arguments
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            isRestartingForPermission = false
            return
        }
        // Helper is detached and waiting on our PID; now quit so it
        // can open the fresh instance with the permission live.
        NSApp.terminate(nil)
    }

    /// Test copy escape: open the installed app, then quit this copy so
    /// only one Utilix (and one permission entry) is in play.
    func openInstalledUtilix() {
        let installed = URL(fileURLWithPath: "/Applications/Utilix.app")
        guard FileManager.default.fileExists(atPath: installed.path) else {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            return
        }
        NSWorkspace.shared.openApplication(
            at: installed, configuration: NSWorkspace.OpenConfiguration()
        ) { _, error in
            DispatchQueue.main.async {
                if error == nil { NSApp.terminate(nil) }
            }
        }
    }

    /// Live re-check when the app becomes active again (returning from
    /// System Settings): a grant that landed clears the banner, a grant
    /// macOS froze turns it into the one-tap Restart notice. Never a
    /// stale cached no.
    func refreshPastePermissionNotice() {
        guard let kind = pasteNoticeKind,
              kind == .permission || kind == .restartToApply else { return }
        if CGPreflightPostEventAccess() {
            clearPasteNotice()
            return
        }
        showPasteNotice(PasteBack.permissionNotice(
            axTrusted: AccessibilityPermission.isTrusted(),
            bundlePath: Bundle.main.bundlePath))
    }
    /// CGRequestPostEventAccess fires at most once per process, like
    /// the Accessibility prompt; repeats explain inline instead.
    private var didRequestPostEventAccess = false
    @Published var compressError: String? = nil
    /// True while a compression batch owns the compressor, from either entry
    /// point (pane or Finder service). One batch app-wide (audit FC5).
    @Published private(set) var isCompressionBatchRunning = false

    @Published var clipboardHistory: [ClipboardItem] = []
    /// Maximum clipboard entries kept, user-configurable in Preferences.
    @Published var clipboardHistoryLimit: Int = 100
    /// Bundle IDs never recorded (plus built-in password managers + concealed
    /// pasteboard types, see ClipboardIgnore). Persisted.
    @Published var clipboardIgnoredApps: [String] = []
    /// Content regexes never recorded (Maccy-style ignore patterns).
    /// Invalid patterns fail closed (never match). Persisted.
    @Published var clipboardIgnorePatterns: [String] = []
    /// One-shot skip (Maccy shift-option-click): the next external copy is
    /// swallowed (baseline advanced) then auto-cleared. Session-only.
    @Published var skipNextClipboardCapture: Bool = false
    /// Retention in days (0 = keep forever). Pinned items survive expiry.
    /// Default 30, clipboard is the most privacy-heavy store.
    @Published var clipboardRetainDays: Int = 30
    /// Rich capture toggles (all default on; off = that type never stored).
    @Published var clipboardCaptureImages: Bool = true
    @Published var clipboardCaptureFiles: Bool = true
    @Published var clipboardCaptureRichText: Bool = true
    /// When true, locking the screen (sleep/screensaver) clears history.
    /// Default off, surprising if enabled silently.
    @Published var clipboardClearOnLock: Bool = false
    /// Record Handoff copies from other Apple devices. Default on (current
    /// behavior); off keeps iPhone/iPad copies out of Mac history.
    @Published var clipboardRecordRemote: Bool = true
    /// On-the-fly compression: downscale pasted images over the codec cap
    /// so the paste matches history size. Default OFF (rewriting the
    /// pasteboard unasked is opt-in only).
    @Published var compressOnCopy: Bool = false
    /// Opt-in menu-bar live title (pomodoro countdown / keep-awake dot /
    /// next-meeting countdown next to the icon). Default off, menu-bar
    /// space is precious and every second tick costs a layout.
    @Published var menuBarLiveTitle: Bool = false
    /// Timed pause deadline; nil = recording. Not persisted across relaunch
    /// (pause is a session intent, not a setting).
    @Published var clipboardPauseUntil: Date? = nil
    /// Clears the deadline the moment it passes (see
    /// scheduleClipboardPauseExpiry). Not published: it only exists to make
    /// the deadline and the published state change together.
    private var clipboardPauseExpiryTimer: Timer?
    var isClipboardPaused: Bool {
        if let until = clipboardPauseUntil { return until > Date() }
        return false
    }
    /// Minutes left in a timed pause, nil when recording is live. Read by the
    /// three surfaces that show the pause so they cannot disagree (audit C3).
    var clipboardPauseRemainingMinutes: Int? {
        ClipboardPause.remainingMinutes(until: clipboardPauseUntil)
    }
    /// Sequential-paste cursor (Raycast pattern): each fire pastes the next
    /// item most-recent-first; resets after 30s idle or new copy.
    /// Rules live in SequentialQueue (pure, tested); this is the live store.
    var pasteQueue = SequentialQueue()
    var pasteSequenceIndex: Int {
        get { pasteQueue.index }
        set { pasteQueue.index = newValue }
    }
    var pasteSequenceExpiry: Date? {
        get { pasteQueue.expiry }
        set { pasteQueue.expiry = newValue }
    }
    static let pasteSequenceTimeout: TimeInterval = SequentialQueue.timeout
    @Published var snippets: [Snippet] = [] {
        didSet {
            if !isLoadingData {
                scheduleSnippetsSave()
            }
        }
    }
    @Published var qrCodes: [QRCode] = [] {
        didSet {
            if !isLoadingData {
                scheduleQRCodesSave()
            }
        }
    }
    @Published var compressedFiles: [CompressedFile] = [] {
        didSet {
            if !isLoadingData {
                scheduleCompressedFilesSave()
            }
        }
    }
    /// Batch-rename reverse log (newest first, capped). Persisted; "Undo
    /// last batch" survives relaunch. The 5s banner covers the latest batch.
    @Published var renameBatches: [RenameBatch] = [] {
        didSet {
            if !isLoadingData {
                scheduleRenameBatchesSave()
            }
        }
    }
    /// Inline rename failure channel (mirrors compressError).
    @Published var renameError: String? = nil
    @Published var tempNoteContent: String = "" {
        didSet {
            if !isLoadingData {
                scheduleTempNoteSave()
            }
        }
    }
    /// Autosaved version ring (last 5, 10min apart) for bad clear/paste
    /// recovery. Tier-3 JSON, loaded with the note body.
    @Published var tempNoteVersions = TempNoteVersions()
    static let tempNoteVersionsKey = "utilix.tempNote.versions"

    /// Restores a version snapshot (undoable via the same path as Clear:
    /// the pre-restore body is kept for one Undo).
    func restoreTempNoteVersion(_ snapshot: TempNoteVersions.Snapshot) {
        let previous = tempNoteContent
        tempNoteContent = snapshot.body
        if previous != snapshot.body {
            registerUndoDelete(label: "Note version restored") { [weak self] in
                self?.tempNoteContent = previous
            }
        }
    }

    /// Drops all saved versions (Settings → Utilities data management).
    /// The live note body is untouched; only the recovery ring clears.
    func clearTempNoteVersions() {
        tempNoteVersions = TempNoteVersions()
        Self.persistTempNoteVersions(tempNoteVersions)
    }
    /// Shared draft inputs for cross-utility chaining (Send-to bus v2).
    /// Views prefill from these when opened via a send; edits stay local
    /// to the pane (the store is a handoff, not live two-way binding).
    /// Session-only: drafts are transient intents, not persisted stores.
    @Published var autoTypeDraftText: String = ""
    @Published var translateDraftText: String = ""
    @Published var devToolsDraftText: String = ""
    /// Receipt of the most recent successful send (for back-link UI).
    /// Session-only.
    @Published var lastSendReceipt: SendReceipt? = nil

    // MARK: - Debounced Background Persistence
    /// Coalesces rapid @Published mutations (typing, clipboard bursts) into
    /// a single background disk write. Snapshots are captured on main at
    /// schedule time so the background queue never touches main-bound state.
    /// All six stores share one PersistencePipeline: same-key schedules
    /// coalesce, and flush/reset/clear join in-flight stale writes
    /// (cancel + drain) before writing or wiping, so no older snapshot can
    /// land after a quit, reset, or clear.
    private let persistencePipeline = PersistencePipeline()
    private enum PersistKey {
        static let snippets = "snippets"
        static let qrCodes = "qrCodes"
        static let compressedFiles = "compressedFiles"
        static let renameBatches = "renameBatches"
        static let tempNote = "tempNote"
        static let clipboard = "clipboard"
    }
    private var pendingAppearanceSave: DispatchWorkItem?
    private var pendingSettingsSave: DispatchWorkItem?
    /// Undo-toast state for single-item deletes (clipboard/snippet/QR/file).
    /// Panes show an Undo banner while set; expires after 5s.
    @Published var undoDeleteLabel: String? = nil
    private var undoDeleteAction: (() -> Void)? = nil
    private var undoDeleteExpiry: DispatchWorkItem? = nil

    private func scheduleSnippetsSave() {
        let snapshot = snippets
        persistencePipeline.schedule(key: PersistKey.snippets) { [weak self] in
            self?.memoryManager.saveSnippets(snapshot)
            // Snippet titles feed the system Spotlight index (debounced with
            // the save itself, never per keystroke).
            DispatchQueue.main.async { self?.refreshSpotlightIndex() }
        }
    }

    private func scheduleQRCodesSave() {
        let snapshot = qrCodes
        persistencePipeline.schedule(key: PersistKey.qrCodes) { [weak self] in
            self?.memoryManager.saveQRCodes(snapshot)
        }
    }

    private func scheduleCompressedFilesSave() {
        let snapshot = compressedFiles
        persistencePipeline.schedule(key: PersistKey.compressedFiles) { [weak self] in
            self?.memoryManager.saveCompressedFiles(snapshot)
        }
    }

    private func scheduleRenameBatchesSave() {
        let snapshot = renameBatches
        persistencePipeline.schedule(key: PersistKey.renameBatches) { [weak self] in
            self?.memoryManager.saveRenameBatches(snapshot)
        }
    }

    private func scheduleTempNoteSave() {
        let snapshot = tempNoteContent
        persistencePipeline.schedule(key: PersistKey.tempNote) { [weak self] in
            self?.persistence.saveTempNote(snapshot)
            // Version ring (bad clear/paste recovery): snapshotted at save
            // time, not keystroke time — the engine's 10min spacing +
            // same-content skip make this cheap and quiet.
            //
            // The ring mutation HOPS TO MAIN even though everything around it
            // runs here, and that hop is load-bearing: tempNoteVersions is
            // @Published and SwiftUI observes Utilities, so sending it from
            // this queue invalidated SwiftUI's attribute graph off-main.
            // SwiftUI then blocked waiting for main
            // (Attribute.syncMainIfReferences → _MovableLockSyncMain) while
            // main blocked on the Combine publisher lock this send held — a
            // permanent deadlock (main sampled parked in
            // ObservableObjectPublisher.Inner.send; the app froze on
            // restart, 2026-10-06). Only the mutation hops; the write stays.
            Self.onMain { [weak self] in
                self?.recordTempNoteVersion(snapshot)
            }
        }
    }

    /// Appends one autosave version of the scratch note to the ring and
    /// persists it. Main thread only (see scheduleTempNoteSave): the ring is
    /// @Published, and mutating it off-main deadlocks against SwiftUI.
    func recordTempNoteVersion(_ body: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        tempNoteVersions.snapshot(body: body)
        Self.persistTempNoteVersions(tempNoteVersions)
    }

    /// Encodes the version ring and writes it under the ring's defaults key.
    /// The ONE writer for that key, so its call sites cannot drift apart.
    static func persistTempNoteVersions(_ ring: TempNoteVersions, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(ring) {
            defaults.set(data, forKey: tempNoteVersionsKey)
        }
    }

    /// The stored version ring, or nil when nothing valid is stored yet.
    static func loadTempNoteVersions(from defaults: UserDefaults = .standard) -> TempNoteVersions? {
        guard let data = defaults.data(forKey: tempNoteVersionsKey) else { return nil }
        return try? JSONDecoder().decode(TempNoteVersions.self, from: data)
    }

    private func scheduleClipboardSave() {
        let snapshot = clipboardHistory
        persistencePipeline.schedule(key: PersistKey.clipboard) { [weak self] in
            self?.memoryManager.saveClipboardHistory(snapshot)
        }
    }

    /// Cancels pending debounced writes, JOINS any in-flight stale write,
    /// then persists latest state synchronously. Called on quit/terminate
    /// paths where data loss is worse than a one-time main-thread write.
    /// The drain is the fix: cancelling only stops queued work, an
    /// already-running older snapshot could still finish after these
    /// synchronous saves and clobber them.
    func flushPersistence() {
        persistencePipeline.cancelAll()
        persistencePipeline.drain()
        // Flush the debounced settings too: quitting within the window after
        // a slider drag used to revert appearance/autotype choices.
        saveUtilitySettings()
        memoryManager.saveSnippets(snippets)
        memoryManager.saveQRCodes(qrCodes)
        memoryManager.saveCompressedFiles(compressedFiles)
        memoryManager.saveRenameBatches(renameBatches)
        memoryManager.saveClipboardHistory(clipboardHistory)
        persistence.saveTempNote(tempNoteContent)
        Self.persistTempNoteVersions(tempNoteVersions)
    }

    /// Runs `work` on the main thread: inline when already there (a call from
    /// UI code keeps its synchronous ordering), hopped otherwise.
    ///
    /// Every @Published mutation a background queue triggers must go through
    /// this. Sending `objectWillChange` off-main lets SwiftUI invalidate its
    /// attribute graph on that thread, which deadlocks against main's own
    /// publish on the same Combine lock (see scheduleTempNoteSave, which
    /// froze the app on 2026-10-06).
    static func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    /// Forwards a forwarded manager's change into Utilities' publisher, on
    /// main. The edge-glow/window-snap managers hand their `objectWillChange`
    /// to Utilities (their readers live on `utilities.<manager>.*`), so one of
    /// them publishing off its own thread would otherwise send ours off-main.
    private func forwardChangeToViews() {
        Self.onMain { [weak self] in self?.objectWillChange.send() }
    }

    /// Stages an undoable single-item delete: publishes the banner label and
    /// keeps the restore closure for 5s. A newer delete replaces the pending
    /// one (one level of undo, newest wins). ALSO arms the payload tombstone
    /// (see payloadTombstones): fileRef payloads deleted here must not be
    /// physically removed until the banner expires, or an Undo tap restores
    /// an entry whose bytes are already gone (placeholder / failed paste).
    func registerUndoDelete(label: String, restore: @escaping () -> Void, preservePayloadRefs: Set<String> = []) {
        undoDeleteExpiry?.cancel()
        undoDeleteLabel = label
        undoDeleteAction = restore
        payloadTombstones.formUnion(preservePayloadRefs)
        let preserved = preservePayloadRefs
        let item = DispatchWorkItem { [weak self] in
            self?.undoDeleteLabel = nil
            self?.undoDeleteAction = nil
            // Banner expired with no Undo: tombstoned bytes are now truly
            // orphaned — sweep with the CURRENT live refs (UUID filenames,
            // never reused, so no live entry can collide with a tombstone).
            self?.payloadTombstones.subtract(preserved)
            if let live = self?.clipboardHistory.compactMap(\.fileRef) {
                self?.sweepClipboardPayloadOrphans(referenced: Set(live))
            }
        }
        undoDeleteExpiry = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: item)
    }

    /// Runs the staged restore (Undo banner tap). No-op when expired.
    /// Clears tombstones first: the restored entry's payload is live again
    /// and must survive the expiry sweep.
    func undoLastDelete() {
        undoDeleteExpiry?.cancel()
        undoDeleteExpiry = nil
        let action = undoDeleteAction
        undoDeleteLabel = nil
        undoDeleteAction = nil
        payloadTombstones.removeAll()
        action?()
    }

    /// fileRef payloads whose history entry is deleted-but-undoable (5s
    /// banner live). While a ref is tombstoned, trim/delete file removal
    /// must SKIP it — the bytes still belong to a restorable entry. Expire
    /// (banner timeout without Undo) or consume (Undo tap) clears it.
    /// Main-thread only (all writers are main-bound UI paths).
    private var payloadTombstones: Set<String> = []

    /// Removes payload files, skipping tombstoned refs (see above). All
    /// clipboard file deletion funnels here — never removeItem a fileRef
    /// inline anywhere else.
    private func removePayloadFiles(_ refs: Set<String>) {
        let live = refs.subtracting(payloadTombstones)
        guard !live.isEmpty else { return }
        clipboardWorkQueue.async { [weak self] in
            guard let dir = self?.clipboardPayloadsURL else { return }
            for ref in live {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(ref))
            }
        }
    }


    @Published var batteryPercentage: Int = 0
    @Published var batteryCycles: Int = 0
    /// Health condition word ("Normal", "Service Recommended"). A dash
    /// until a real reading lands, never a guessed word.
    @Published var batteryStatus: String = "—"
    /// True when the power source is charging (parsed from system_profiler/pmset,
    /// not inferred from Condition which is health like "Normal"/"Service").
    @Published var batteryIsCharging: Bool = false
    @Published var batteryMaximumCapacity: Int = 0
    /// False when no State of Charge ever parsed (desktop/VM): the pane
    /// shows an empty state instead of 0% Live.
    @Published var batteryIsPresent: Bool = true
    /// False until the first poll lands: status reads "Checking…" instead of
    /// a fabricated 0%.
    @Published var batteryHasPolled: Bool = false
    /// Why the battery could not be read, if it could not (BA1: the pane used
    /// to sit on "Checking battery…" forever). Nil while a read is healthy.
    @Published var batteryError: String? = nil
    /// True while the power source reports AC (native read).
    @Published var batteryIsOnAC: Bool = false
    /// Minutes to empty (or to full while charging) when the OS reports it.
    @Published var batteryTimeRemaining: Int = 0
    /// Battery temperature in Celsius when the registry reports it.
    @Published var batteryTemperature: Double? = nil
    /// Plain charge state from the live power source, for display.
    var batteryChargeState: String {
        BatteryReader.chargeState(percentage: batteryPercentage,
                                  isCharging: batteryIsCharging,
                                  isOnAC: batteryIsOnAC)
    }
    /// 15-min-decimated samples feeding BatteryTrend (C6): appended on the
    /// main hop only when the percent/charge state actually changed, so the
    /// 30s poll doesn't spam the ring. Session-only (rebuilt per launch).
    var batterySamples: [BatterySample] = []
    /// Max-capacity % as Double for the health band (Int store is the
    /// display value; the band needs Double math).
    var batteryMaxCapacityPercent: Double? {
        batteryMaximumCapacity > 0 ? Double(batteryMaximumCapacity) : nil
    }
    @Published var localIP: String = "Loading..."
    @Published var networkInterface: String = "en0"
    @Published var publicIP: String = "Loading..."
    /// Network tick counter (the IP leg runs every tick, the expensive probes
    /// every Nth; see startRealTimeMonitoring).
    private var networkTickCount = 0
    /// When the public IP last succeeded, nil until the first success: drives
    /// the immediate-first-fetch rule and the honest failure copy.
    @Published var publicIPFetchedAt: Date? = nil
    /// Why the public IP could not be read, and the last value that worked, so
    /// an offline laptop does not just read "Unavailable" (audit NE1).
    @Published var publicIPError: String? = nil
    @Published var lastKnownPublicIP: String? = nil
    /// Last ping/DNS probe (C6): refreshed with the 15s network leg when the
    /// Network pane is enabled, session-only. Nil fields render "-".
    @Published var pingSummary: String? = nil
    @Published var dnsServers: [String] = []
    /// Bumped whenever a background exchange-rate refresh lands, so the
    /// palette's currency rows re-render with fresh (or missing) live rates.
    @Published var fxRatesUpdatedAt: Date? = nil
    @Published var lastSpeedTest: String = "Not tested"
    @Published var lastUploadTest: String = "Not tested"
    @Published var isSpeedTestRunning: Bool = false
    @Published var lastDownloadMbps: Double = 0
    @Published var lastUploadMbps: Double = 0
    @Published var lastPingMs: Int = 0
    @Published var trashItemCount: Int = 0
    /// Confirm request for destructive empty-trash (palette command path).
    /// The pane/popover show their own dialogs; the command (which has no
    /// view state) raises this flag and the palette converts it into the
    /// SAME dialog with the live count. Never persisted, always reset after
    /// firing so a stale true can't re-prompt on next launch.
    @Published var trashConfirmRequested = false
    /// Speed history (last 30 runs, Tier-3 JSON): record on completion,
    /// never on cancel. didSet persists; loaded once with settings.
    @Published var speedRuns: [SpeedRun] = [] {
        didSet { persistSpeedRuns() }
    }
    
    // MARK: - Utility Toggle States
    @Published var isKeepAwakeEnabled: Bool = true
    @Published var isClipboardHistoryEnabled: Bool = true
    @Published var isSnippetsEnabled: Bool = true
    @Published var isQRGeneratorEnabled: Bool = true
    @Published var isFileCompressorEnabled: Bool = true
    @Published var isBatchRenameEnabled: Bool = true
    @Published var isTempNoteEnabled: Bool = true
    @Published var isEmojiEnabled: Bool = true
    @Published var isDevToolsEnabled: Bool = true
    @Published var isColorPickerEnabled: Bool = true
    @Published var isPomodoroEnabled: Bool = true
    @Published var isAutoTypingEnabled: Bool = true
    @Published var isWindowSnapEnabled: Bool = true
    // NOTE: no isEdgeGlowEnabled, Desktop Switch state lives solely in
    // edgeGlowManager (single source; see toggleUtility/isUtilityEnabled).
    @Published var isMacVisionEnabled: Bool = true
    @Published var isTranslateEnabled: Bool = true
    @Published var isCalendarEnabled: Bool = true
    /// Shared translate runner (hotkey, palette pane, agent flows).
    let translateSession = TranslateSession()

    @Published var isBatteryHealthEnabled: Bool = false
    @Published var isNetworkMonitorEnabled: Bool = false
    @Published var isPublicIPEnabled: Bool = false
    @Published var isSpeedTestEnabled: Bool = true
    @Published var isDefaultBrowserEnabled: Bool = true
    @Published var isEmptyTrashEnabled: Bool = true
    @Published var interfaceMode: InterfaceMode = .both {
        didSet {
            if oldValue != interfaceMode {
                saveUtilitySettings()
                FeatureRouter.post(.interfaceModeChanged)
            }
        }
    }

    /// Settings sidebar selection. Lives here, not @State in PreferencesView ,
    /// because PreferencesWindow drives it externally via setSelectedTab, and
    /// @State inside the NSHostingView's view copy is unreachable from outside:
    /// deep links (AI "Add Key…", menus) silently opened the wrong tab.
    /// Transient on purpose: not saved, always opens on General.
    @Published var selectedPreferenceTab: PreferenceTab = .general

    /// Which utility's own page the Utilities tab is showing (nil = the on/off
    /// grid). Same transient-external-drive pattern as selectedPreferenceTab:
    /// AppDelegate sets it for deep links and clears it when the window is
    /// ordered out, so a folded-away Settings never reopens one level deep
    /// inside a utility where the user cannot find their way back
    /// (audit/12-settings-restructure.md).
    @Published var selectedUtilityDetail: UtilitySection? = nil

    /// A utility whose live pane should be showing next time the popover
    /// appears, set by a utility's Settings page (its "Open" action) and
    /// consumed on appear by ContentView. The popover's expanded row is local
    /// view state, so the request rides the store: the same consume-on-present
    /// pattern as selectedPreferenceTab and settingsFeedbackRequested.
    @Published var popoverRequestedUtility: UtilitySection? = nil

    /// Status-menu "Report a Bug…" request. Same transient-external-drive
    /// pattern as selectedPreferenceTab: AppDelegate sets it, AboutTab
    /// consumes it (presents the bug popover, resets to false). A Bool with
    /// consume-on-present + consume-on-appear covers every mount order, so
    /// a tap can never be lost to a not-yet-mounted About view.
    @Published var settingsFeedbackRequested = false

    /// Bumped on every Settings summon. The window is a singleton that is
    /// only ever ordered out (never destroyed), so reopening it would
    /// otherwise come back at whatever scroll position the last visit left,
    /// mid-way down a pane. The content scroll view watches this and returns
    /// to the top, which is what "open Settings" should always mean.
    @Published var settingsPresentationToken: Int = 0

    // MARK: - Keep Awake State
    @Published var currentKeepAwakeDuration: KeepAwakeDuration? = nil
    @Published var isKeepAwakeActive: Bool = false
    
    // MARK: - Default Browser Properties
    @Published var availableBrowsers: [String] = []
    
    // Dynamic browser mapping storage
    private var dynamicBrowserMappings: [String: String] = [:]

    // All browser discovery is serialized on this queue. NSBundle/CFBundle are
    // not safe to load concurrently for the same app URLs, and the mappings
    // dictionary must not be mutated off the main thread, the old code let
    // the 5s polling timer (main) race the background refresh, which crashed
    // with heap corruption inside CFBundleCreate.
    private let browserQueue = DispatchQueue(label: "utilix.browsers")
    private var browserScanInFlight = false
    private var lastKnownDefaultBrowser: String?
    /// Queue-local discovered pairs for the in-flight scan; the main thread
    /// snapshot lives in `dynamicBrowserMappings`.
    private var scanMappings: [(display: String, bundleId: String)] = []
    @Published var currentDefaultBrowser: String?
    
    // Auto-refresh timer
    private var browserRefreshTimer: Timer?
    
    // Real-time monitoring timers
    private var batteryMonitorTimer: Timer?
    private var trashMonitorTimer: Timer?
    private var networkMonitorTimer: Timer?
    private var calendarMonitorTimer: Timer?
    
    // Launch Services monitoring
    private var launchServicesMonitor: DispatchSourceFileSystemObject?
    private var isMonitoringLaunchServices = false
    
    // MARK: - Private Properties
    private var cancellables = Set<AnyCancellable>()
    private var clipboardTimer: Timer?
    /// Block-observer tokens (NSWorkspace didActivate/didWake/sleep): these
    /// MUST be removed in deinit, the old code never did, leaking every
    /// Utilities into the notification graph.
    private var appActivateObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    /// S7: screen-lock observer (distributed center, separate token type).
    private var screenLockObserver: NSObjectProtocol?
    private var lastClipboardContent: String = ""
    private var lastClipboardChangeCount: Int = 0
    private var lastExpirySweep: Date = .distantPast
    /// Max stored image bytes (post-downscale PNG/JPEG). Pasteboard keeps
    /// full fidelity; history keeps a bounded preview-capable copy.
    static let maxClipboardImageBytes = 5 * 1024 * 1024
    static let maxClipboardFiles = 10
    /// Write gate for the six persisted @Published stores: while true,
    /// didSet skips scheduling debounced saves (reset paths, launch
    /// applies, import applies).
    private var isLoadingData: Bool = false
    /// Launch-load completion: the six loader-queue decodes + their
    /// main-thread applies are tracked here, and startClipboardMonitoring
    /// waits on it. The old loadGroup tracked only the decodes, so the
    /// first 1s tick could fire before the applies ran and see an empty
    /// history. didSet ALSO consults this: applies run before completion,
    /// so a user edit racing launch still schedules its save.
    private let launchLoadGroup = DispatchGroup()
    
    // MARK: - Memory Management
    private let memoryManager = MemoryManager.shared
    /// Shared manager accessor for UpdateSafety (pre-update snapshots need
    /// the appSupport dir; the manager itself stays private).
    var sharedMemoryManager: MemoryManager { memoryManager }
    /// Typed persistence façade (Phase 1: settings/user-data separation).
    /// Owns AppSettings I/O + last-capture file + per-feature clear helpers.
    /// Store mechanics (atomic, backup, restore-tmp) still live in
    /// MemoryManager, this only enforces the tier contract. Additive seam:
    /// all other stores keep using `memoryManager` directly for now.
    private let persistence = PersistenceService()
    
    // MARK: - Auto Typing Management
    // Var (not let) so SwiftUI can form writable bindings through it
    // ($utilities.autoTypingManager.keyDelayMs for the sliders).
    var autoTypingManager = AutoTypingManager()
    
    // MARK: - Edge Glow Management
    let edgeGlowManager = EdgeGlowManager()

    // MARK: - Window Snap Management
    /// Owns AX snapping, restore history, and status (edgeGlow pattern:
    /// manager is the source of truth, Utilities toggles/persists/forwards).
    let windowSnapManager = WindowSnapManager()

    // MARK: - GIF Recorder Management
    /// Owns the SCStream session, transcode, and recording status (same
    /// manager pattern: Utilities toggles/persists/forwards, quits tear down).
    let screenRecorder = ScreenRecorder()
    @Published var isGIFRecorderEnabled: Bool = true

    // MARK: - Screen Ruler Management
    /// Overlay measure session (transient, never persisted): the overlay
    /// owns its window, Utilities owns the lifecycle + last result.
    @Published var isScreenRulerEnabled: Bool = true
    @Published var isSystemMonitorEnabled: Bool = true

    // MARK: - Screenshot + Annotate Management
    //
    // Capture reuses captureSelectedPixels (selection overlay + SCKit +
    // cancelled/failed split); annotation lives in one AnnotateSession
    // window at a time. A second capture while open refuses honestly.
    @Published var isScreenshotEnabled: Bool = true
    @Published var screenshotStatus: String = "Ready"
    @Published var isAnnotateSessionLive: Bool = false
    private var annotateSession: AnnotateSession?
    /// Retained while the system window picker is live (it holds a weak
    /// observer; something must own the picker or callbacks never arrive).
    /// Typed as NSObject: the concrete picker class is macOS-14-gated and
    /// stored properties can't carry availability.
    private var retainedWindowPicker: NSObject?
    /// Last captured shot (session only): powers Annotate-last and
    /// Copy-last without re-capturing. Set on every editor open.
    private var lastScreenshotImage: CGImage?
    /// Last selected region + display, for repeat-region capture.
    static let screenshotLastRectKey = "utilix.screenshot.lastRect"
    /// Editor defaults (Tier-3, pane surface): save action when the editor
    /// is off (copy/save/both), save directory, editor-on-capture, default
    /// annotation tool. Missing keys take the conservative defaults below.
    static let screenshotSaveActionKey = "utilix.screenshot.saveAction"
    static let screenshotEditorOnCaptureKey = "utilix.screenshot.editorOnCapture"
    static let screenshotDefaultToolKey = "utilix.screenshot.defaultTool"

    enum ScreenshotSaveAction: String, CaseIterable {
        case copy, save, both
        var label: String {
            switch self {
            case .copy: return "Copy"
            case .save: return "Save"
            case .both: return "Both"
            }
        }
    }

    static func screenshotSaveAction(defaults: UserDefaults = .standard) -> ScreenshotSaveAction {
        ScreenshotSaveAction(rawValue: defaults.string(forKey: screenshotSaveActionKey) ?? "") ?? .copy
    }

    static func screenshotEditorOnCapture(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: screenshotEditorOnCaptureKey) != nil else { return true }
        return defaults.bool(forKey: screenshotEditorOnCaptureKey)
    }

    static func screenshotDefaultTool(defaults: UserDefaults = .standard) -> AnnotTool {
        let raw = defaults.string(forKey: screenshotDefaultToolKey) ?? ""
        return AnnotTool(rawValue: raw) ?? .arrow
    }

    /// "Screenshot 2026-09-20 at 00.46.15.png". One formatter for every save
    /// path (see ScreenshotNaming); this stays as the facade the app and tests
    /// already call.
    static func screenshotFileName(now: Date = Date()) -> String {
        ScreenshotNaming.fileName(now: now)
    }

    /// What is running right now, derived from the live flags so there is no
    /// second copy of the state to desync (see ScreenshotSessionMachine).
    var screenshotSessionKind: ScreenshotSessionKind {
        if isAnnotateSessionLive { return .annotating }
        if isScrollCapturing { return .scrolling }
        // Multi-Snap holds the selector for its whole loop, so it is the same
        // kind of live session as a single selection: a second capture request
        // must be refused with the reason instead of starting over it.
        if isMultiSnapActive { return .selecting }
        if currentSelectionOverlay != nil { return .selecting }
        return .idle
    }

    /// Whether a previous capture is still in memory. The "Copy last shot" and
    /// "Annotate last shot" commands both need it, and both used to be offered
    /// with no indication that they would do nothing after a relaunch
    /// (audit SC2).
    var hasLastShot: Bool { lastScreenshotImage != nil }

    /// The reason this request cannot run right now, nil when it can. Surfaces
    /// that would otherwise dismiss themselves ask this first, so a refusal
    /// stays on screen with its explanation instead of closing on a no-op.
    func screenshotRefusal(for request: ScreenshotRequest) -> String? {
        ScreenshotSessionMachine.decision(
            for: request,
            kind: screenshotSessionKind,
            captureEnabled: isScreenshotEnabled,
            hasLastShot: lastScreenshotImage != nil,
            hasLastRegion: Self.storedRegion() != nil).reason
    }

    /// Gate every capture path runs through. True when the request may
    /// proceed; on refusal the reason is recorded on the status line every
    /// screenshot surface renders and (unless the caller reports it itself,
    /// so one press never produces two toasts) notified, because the command
    /// and hotkey paths close the surface the user asked from.
    @discardableResult
    private func allowed(_ request: ScreenshotRequest, notify: Bool = true) -> Bool {
        guard let reason = screenshotRefusal(for: request) else { return true }
        screenshotStatus = reason
        if notify {
            AppNotifications.send(title: "Screenshot", body: reason, sound: false)
        }
        return false
    }

    /// Fire-and-forget delivery when the editor is off: copy and/or save
    /// per the action default, then notify (the only surface, since no
    /// window opens). The two channels report separately: "Both" with a failed
    /// save must never read as "copied" and nothing else, and the save never
    /// overwrites an existing file of the same name.
    func deliverScreenshot(_ image: CGImage) {
        let action = Self.screenshotSaveAction()
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            screenshotStatus = "Couldn't render the shot."
            return
        }
        var outcome = ScreenshotDelivery.Outcome()
        if action == .copy || action == .both {
            let pb = NSPasteboard.general
            pb.clearContents()
            outcome.copied = pb.setData(data, forType: .png)
            if !outcome.copied {
                outcome.failures.append(ScreenshotDelivery.clipboardRefused)
            }
            lastClipboardChangeCount = pb.changeCount
        }
        if action == .save || action == .both {
            if ScreenshotDestination.askEachTime() {
                // The clipboard half has already happened; the panel's
                // completion owns the report so a cancel cannot read as a
                // successful save (or the reverse).
                presentScreenshotSavePanel(data: data, alreadyCopied: outcome.copied)
                return
            }
            // The destination folder (user's choice, else ~/Pictures/Screenshots
            // with fallbacks) is resolved per save: a folder deleted or a volume
            // unplugged since the choice was made must fall back rather than
            // fail every capture.
            let folder = ScreenshotDestination.resolved().url
            if let dir = folder {
                let url = ScreenshotNaming.uniqueURL(in: dir, stem: ScreenshotNaming.stem())
                do {
                    try data.write(to: url, options: .atomic)
                    outcome.savedURL = url
                } catch {
                    outcome.failures.append(ScreenshotDelivery.saveFailed(
                        folder: ScreenshotDestination.displayName(for: dir),
                        reason: error.localizedDescription))
                }
            } else {
                outcome.failures.append(ScreenshotDelivery.folderUnavailable("Screenshots"))
            }
        }
        reportScreenshotDelivery(outcome)
    }

    /// "Ask each time" branch of `deliverScreenshot`: a save panel for the PNG.
    /// The presenter attaches it to the surface the user is looking at and
    /// remembers the folder, so the next shot's panel starts there.
    private func presentScreenshotSavePanel(data: Data, alreadyCopied: Bool) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = ScreenshotNaming.fileName()
        panel.title = "Save Screenshot"
        panel.message = "The next shot comes back to this folder"
        UtilixPanelPresenter.present(panel) { [weak self] response in
            var outcome = ScreenshotDelivery.Outcome()
            outcome.copied = alreadyCopied
            guard response == .OK, let url = panel.url else {
                if !alreadyCopied {
                    outcome.failures.append("you cancelled the save")
                }
                self?.reportScreenshotDelivery(outcome)
                return
            }
            do {
                try data.write(to: url, options: .atomic)
                outcome.savedURL = url
            } catch {
                outcome.failures.append(ScreenshotDelivery.saveFailed(
                    folder: url.deletingLastPathComponent().lastPathComponent,
                    reason: error.localizedDescription))
            }
            self?.reportScreenshotDelivery(outcome)
        }
    }

    /// One place that turns a delivery outcome into the status line and the
    /// notification, so every branch (fixed folder, asked folder, cancel)
    /// reports identically.
    private func reportScreenshotDelivery(_ outcome: ScreenshotDelivery.Outcome) {
        guard outcome.succeeded else {
            screenshotStatus = outcome.summary
            AppNotifications.send(title: "Screenshot", body: outcome.summary, sound: false)
            return
        }
        screenshotStatus = "Ready"
        AppNotifications.send(
            title: "Screenshot \(outcome.summary)",
            body: outcome.failureNote ?? "No editor (open it from the pane).",
            sound: false)
    }

    /// Starts a region capture → editor session. Completion is main-thread
    /// (captureSelectedPixels contract). Cancel is silent; genuine failure
    /// names Screen Recording (the path already prompted once).
    /// Capture modes (palette commands + pane picker share these).
    enum ScreenshotMode {
        case region, window, fullScreen
    }

    /// Starts a capture. Region uses the selection overlay; window uses
    /// the system sharing picker (macOS 14+, honest note below that);
    /// full-screen grabs the mouse display with no overlay. The capture timer
    /// that used to live here is gone: macOS ships one in ⌘⇧5, and with the
    /// plain modes it belonged to no longer offered it had no UI left.
    func startScreenshot(mode: ScreenshotMode = .region) {
        // One gate for every entry point (pane, popover, command, hotkey): a
        // refused capture is a sentence, never a silent return.
        let request: ScreenshotRequest
        switch mode {
        case .region: request = .captureRegion
        case .window: request = .captureWindow
        case .fullScreen: request = .captureFullScreen
        }
        guard allowed(request) else { return }
        // Dismiss-first, synchronously, for every entry point that can reach
        // here (pane button, popover, palette command, global hotkey). The
        // region overlay activates the app in the same beat, and the window
        // picker sheets off its own window; an animated hide would leave the
        // palette panel on screen during that activation, which is exactly the
        // "this app has a visible window, so reveal its Space" condition macOS
        // reads as a request to leave the current fullscreen Space. The legacy
        // macOS 13 capture path also has no window exclusion at all, so a
        // visible palette would be captured into the user's screenshot.
        CommandPaletteController.shared?.hidePalette(immediately: true)
        switch mode {
        case .region:
            // Multi-Snap: the region command is the compose loop (drag, drag,
            // drag, Enter) and the editor opens once at the end. See
            // MultiSnapPlan for why the loop moved out of the editor.
            startMultiSnap()
        case .window:
            captureWindowIntoEditor()
        case .fullScreen:
            captureFullScreenIntoEditor()
        }
    }

    /// Plain-language reason for a capture that came back empty while the
    /// permission is granted. Blaming Screen Recording there sends the user
    /// round a loop they cannot win: on macOS 13 there is no one-shot
    /// ScreenCaptureKit capture, and the legacy CGDisplayCreateImage path cannot
    /// see another app's fullscreen Space at all (it returns wallpaper).
    static func captureFailureReason() -> String {
        if #available(macOS 14.0, *) {
            return "Couldn't capture that area. Try again."
        }
        return "macOS 13 can't capture a fullscreen app's Space. Leave fullscreen (⌃⌘F) and try again."
    }

    /// Region path, used by Repeat (a stored region, no overlay). Multi-Snap's
    /// loop owns the interactive region command now.
    private func captureRegionIntoEditor() {
        screenshotStatus = "Selecting…"
        captureSelectedPixels { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .cancelled:
                self.screenshotStatus = "Ready"
            case .failed:
                if self.checkScreenRecordingPermission() {
                    // Granted: this is not a permission problem, so do not say it
                    // is. The check above swapped the prompt for the real reason.
                    let reason = Self.captureFailureReason()
                    self.screenshotStatus = reason
                    AppNotifications.send(title: "Screenshot failed", body: reason, sound: false)
                } else {
                    self.screenshotStatus = "Needs Screen Recording"
                    AppNotifications.send(title: "Screenshot needs Screen Recording",
                                          body: "Grant it in Settings → Permissions, then retry.",
                                          sound: false)
                }
            case .image(let cg):
                self.openAnnotateSession(base: cg)
            }
        }
    }

    /// Window path: system picker → single-shot capture with the picker's
    /// own filter (it already scopes to the chosen window — no window-ID
    /// extraction, no 15.2-gated filter properties). macOS 13 has no
    /// picker: honest note instead of a broken promise.
    private func captureWindowIntoEditor() {
        if #available(macOS 14.0, *) {
            screenshotStatus = "Pick a window…"
            let picker = WindowCapturePicker()
            retainedWindowPicker = picker
            picker.onPick = { [weak self] filter in
                guard let self else { return }
                self.retainedWindowPicker = nil
                guard let filter else {
                    self.screenshotStatus = "Ready"
                    return
                }
                self.screenshotStatus = "Capturing…"
                let config = SCStreamConfiguration()
                // Ask for the window's own size in pixels (rect × point scale).
                // The hardcoded 2560x1440 that used to live here resampled
                // every window that was not 16:9 into a distorted capture.
                let size = CaptureGeometry.outputPixelSize(
                    contentRect: filter.contentRect,
                    pointPixelScale: CGFloat(filter.pointPixelScale))
                config.width = size.width
                config.height = size.height
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.colorSpaceName = CGColorSpace.sRGB
                // Cursor policy and quality stated explicitly: the screenshot
                // is a still of a window, not a stream frame.
                config.showsCursor = false
                if #available(macOS 14.2, *) {
                    config.captureResolution = .best
                }
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { [weak self] image, _ in
                    // SCKit answers off-main (same contract as the region
                    // path — 1.0.40 proved AppKit aborts otherwise): hop
                    // before touching the session.
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        guard let image else {
                            self.screenshotStatus = "Couldn't capture that window."
                            return
                        }
                        self.openAnnotateSession(base: image)
                    }
                }
            }
            picker.start()
        } else {
            screenshotStatus = "Window capture needs macOS 14."
        }
    }

    /// Full-screen path: the mouse display, no overlay, straight to editor.
    private func captureFullScreenIntoEditor() {
        guard checkScreenRecordingPermission() else {
            requestScreenRecordingPermission()
            screenshotStatus = "Needs Screen Recording"
            return
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let screen, let displayID = macVisionDisplayID(for: screen) else {
            screenshotStatus = "Couldn't start capture."
            return
        }
        screenshotStatus = "Capturing…"
        macVisionCaptureDisplayPixels(displayID: displayID) { [weak self] image in
            // Callback thread varies by path (SCKit background vs legacy
            // sync): hop before the session, same contract as everywhere.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard let image else {
                    self.screenshotStatus = "Couldn't capture the display."
                    return
                }
                self.openAnnotateSession(base: image)
            }
        }
    }

    /// Repeat path: the last selected region, no overlay. Missing or stale
    /// (display gone) reads as a hint, never a silent no-op.
    func repeatLastRegion() {
        guard allowed(.repeatRegion) else { return }
        guard let (rect, displayID) = Self.storedRegion() else {
            // The decision only knows a region exists; an undecodable one still
            // has to say so rather than capture nothing.
            screenshotStatus = ScreenshotSessionMachine.noRegion
            return
        }
        guard checkScreenRecordingPermission() else {
            requestScreenRecordingPermission()
            screenshotStatus = "Needs Screen Recording"
            return
        }
        screenshotStatus = "Capturing…"
        macVisionCaptureDisplayPixels(displayID: displayID) { [weak self] full in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard let full,
                      let screen = NSScreen.screens.first(where: {
                          self.macVisionDisplayID(for: $0) == displayID
                      }),
                      let cropped = self.performAdvancedScreenCropping(
                          fullScreenImage: full, selectedRect: rect, screen: screen) else {
                    self.screenshotStatus = "Couldn't capture the saved region."
                    return
                }
                self.openAnnotateSession(base: cropped)
            }
        }
    }

    /// Region persistence (Tier-3): rect + display id, best-effort (a
    /// corrupt value reads as no region, recorded by the caller anyway).
    static func encodeRegion(rect: CGRect, displayID: CGDirectDisplayID) -> [Double] {
        [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height, Double(displayID)]
    }

    static func decodeRegion(_ values: [Double]) -> (rect: CGRect, displayID: CGDirectDisplayID)? {
        guard values.count == 5,
              values[2] > 20, values[3] > 20,
              values[4] > 0, values[4] < Double(UInt32.max) else { return nil }
        return (CGRect(x: values[0], y: values[1], width: values[2], height: values[3]),
                CGDirectDisplayID(values[4]))
    }

    private static func storedRegion(defaults: UserDefaults = .standard) -> (rect: CGRect, displayID: CGDirectDisplayID)? {
        guard let raw = defaults.array(forKey: screenshotLastRectKey) as? [Double] else { return nil }
        return decodeRegion(raw)
    }

    private static func storeRegion(rect: CGRect, displayID: CGDirectDisplayID,
                                    defaults: UserDefaults = .standard) {
        defaults.set(encodeRegion(rect: rect, displayID: displayID), forKey: screenshotLastRectKey)
    }

    /// Re-opens the editor on the last shot (no re-capture). Silent when
    /// empty (the button disables itself; commands stay quiet the same way
    /// a missing selection does).
    @discardableResult
    func annotateLastScreenshot() -> Bool {
        guard allowed(.annotateLast) else { return false }
        guard let image = lastScreenshotImage else {
            screenshotStatus = ScreenshotSessionMachine.noShot
            return false
        }
        openAnnotateSession(base: image)
        return true
    }

    /// Copies the last shot as PNG. Returns false when empty (caller shows
    /// its own honest state; nothing pastes on failure).
    @discardableResult
    func copyLastScreenshot() -> Bool {
        // Reason recorded for the pane, no notification: the palette command
        // already posts its own, and two toasts for one press is noise.
        guard let image = lastScreenshotImage, allowed(.copyLast, notify: false) else { return false }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        let ok = pb.setData(data, forType: .png)
        if ok {
            lastClipboardChangeCount = pb.changeCount
            lastClipboardContent = "image:\(data.count)"
        }
        return ok
    }

    private func openAnnotateSession(base: CGImage) {
        // Editor-off default: deliver copy/save directly (fire-and-forget
        // path for users who never mark up). Editor-on opens the window. Every
        // capture funnels through here now, Multi-Snap's combined shot
        // included, so the preference means what it says.
        guard ScreenshotSessionMachine.opensEditor(prefersEditor: Self.screenshotEditorOnCapture(),
                                                   composing: false) else {
            lastScreenshotImage = base
            screenshotStatus = "Ready"
            deliverScreenshot(base)
            return
        }
        // Single-editor invariant: this is the funnel every capture path ends
        // in, so the gate lives here instead of in each of its callers.
        guard allowed(.beginEditor) else { return }
        let session = AnnotateSession()
        session.onClose = { [weak self] in
            self?.annotateSession = nil
            self?.isAnnotateSessionLive = false
            self?.screenshotStatus = "Ready"
        }
        annotateSession = session
        isAnnotateSessionLive = true
        screenshotStatus = "Editing…"
        // Last-shot record (annotate-last + copy-last read this): every
        // editor open funnels through here, whatever captured it.
        lastScreenshotImage = base
        session.open(
            base: base,
            tool: Self.screenshotDefaultTool(),
            onOCR: { [weak self] image, completion in
                self?.performOCR(on: image, completion: completion)
            })
    }

    // MARK: - Multi-Snap (drag, drag, drag, done)
    //
    // Several areas, one image: the selector appears for ONE area, the HUD
    // floats between shots, and the editor opens ONCE at the end with the shots
    // already merged. See MultiSnapPlan for why the two earlier arrangements
    // (first shot opens the editor and each extra shot is a draggable layer; then
    // a selector held up for the whole loop over a dimmed frozen screen with its
    // pill hidden behind the overlay) were the things being complained about.

    @Published var isMultiSnapActive: Bool = false
    @Published var multiSnapStatus: String = "Ready"
    /// Shots in capture order. Bounded by MultiSnapPlan.maxShots: each one is a
    /// full-resolution bitmap, so an unbounded loop is an unbounded allocation.
    private var multiSnapShots: [CGImage] = []
    /// The selector for the area being dragged RIGHT NOW. Nil between shots,
    /// which is the whole point: the user gets their screen back.
    private var multiSnapCapture: SimpleSelectionOverlay?
    /// The loop's home between shots: count, preview, Add Area, Done.
    private var multiSnapHUD: MultiSnapHUDControl?
    /// Serializes the per-shot captures and the final composite: full-size
    /// pixel work, never on main.
    private let multiSnapQueue = DispatchQueue(label: "utilix.multisnap")

    /// Starts the loop: the HUD goes up first (it is the loop's home), then the
    /// selector for the first area. Every shot is captured from the display it
    /// was dragged on, with the same selector the plain region capture uses, so
    /// permissions and failure wording cannot drift between the two.
    func startMultiSnap() {
        guard allowed(.captureRegion) else { return }
        guard let screen = screenUnderPointer() else {
            screenshotStatus = "Couldn't start capture."
            return
        }
        multiSnapShots.removeAll()
        isMultiSnapActive = true
        multiSnapStatus = MultiSnapPlan.hudLine(shots: 0)
        screenshotStatus = "Multi-Snap"
        AppLog.append("multisnap start")
        showMultiSnapHUD(on: screen)
        addMultiSnapArea()
    }

    /// Arms the selector for ONE area. The selector closes as soon as the drag
    /// ends and the HUD takes over again, because holding a dimmed screen for the
    /// whole loop is what the user met as a frozen screen.
    func addMultiSnapArea() {
        guard isMultiSnapActive else { return }
        guard MultiSnapPlan.canAddShot(existing: multiSnapShots.count) else {
            // The limit is a fact, not a mystery: say it, and offer the finish.
            multiSnapStatus = MultiSnapPlan.limitReached
            AppNotifications.send(title: "Multi-Snap", body: MultiSnapPlan.limitReached,
                                  sound: false)
            return
        }
        guard let screen = screenUnderPointer() else { return }
        let overlay = SimpleSelectionOverlay { _ in }
        overlay.multiShot = true
        overlay.onShot = { [weak self] rect in
            // Screen back FIRST: the capture below runs on a background queue and
            // can take a moment, and leaving the user staring at a dimmed screen
            // for it is exactly the complaint this flow is built around.
            self?.closeMultiSnapArea()
            self?.collectMultiSnapShot(rect, screen: screen)
        }
        overlay.onCommit = { [weak self] in self?.finishMultiSnap() }
        overlay.onSessionCancel = { [weak self] in self?.cancelMultiSnap() }
        multiSnapCapture?.forceCleanup()
        multiSnapCapture = overlay
        multiSnapHUD?.setHidden(true)
        overlay.show(on: screen)
        AppLog.append("multisnap area armed shots=\(multiSnapShots.count)")
    }

    /// The area is done being selected (a drag, or the selector was dismissed):
    /// tear the overlay down and put the HUD back on top of the desktop.
    private func closeMultiSnapArea() {
        guard multiSnapCapture != nil else { return }
        multiSnapCapture?.forceCleanup()
        multiSnapCapture = nil
        multiSnapHUD?.setHidden(false)
        AppLog.append("multisnap area closed shots=\(multiSnapShots.count)")
    }

    /// Test/probe seam. "Multi-Snap freezes my screen after one snap" has to be
    /// told apart from "the second drag never reached the selector" and from
    /// "the HUD is behind the overlay", and those look identical on a screenshot:
    /// one line with the loop's state and the HUD's visibility settles it.
    var debugMultiSnapSnapshot: String {
        "multisnap active=\(isMultiSnapActive ? "yes" : "no")"
            + " shots=\(multiSnapShots.count)"
            + " selector=\(multiSnapCapture == nil ? "closed" : "up")"
            + " hudVisible=\((multiSnapHUD?.debugPanelIsVisible ?? false) ? "yes" : "no")"
            + " hudKeyable=\(multiSnapHUD?.debugPanelCanBecomeKey == true ? "yes" : "no")"
            + " hudIsKey=\(multiSnapHUD?.debugPanelIsKey == true ? "yes" : "no")"
            + " hudLine=\(multiSnapHUD?.debugShownText ?? "none")"
            + " \(multiSnapHUD?.debugGeometry ?? "no-hud")"
    }

    /// Probe seam: what the HUD's own hit testing says is at a screen point.
    func debugMultiSnapHUDHitTest(atScreen point: NSPoint) -> String {
        multiSnapHUD?.debugHitTest(atScreen: point) ?? "no-hud"
    }

    /// Probe seam: where the HUD's Add and Done buttons are, in screen
    /// coordinates, so the synthetic-event script clicks them for real instead of
    /// calling performClick. Whether a real click reaches them while this app is
    /// inactive is the entire question (the old pill could not be clicked at all).
    var debugMultiSnapHUDButtons: (add: NSPoint, done: NSPoint)? {
        multiSnapHUD?.debugButtonCenters
    }

    /// The display the user is on right now, which is where a surface they just
    /// asked for belongs. Same rule the plain capture and the selector use.
    private func screenUnderPointer() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
    }

    /// One completed drag: capture that area and add it to the composite. The
    /// thumbnail is built on the capture queue too: a full-resolution shot
    /// downscaled for the HUD's preview is pixel work, and main is busy painting
    /// the HUD the user is looking at.
    private func collectMultiSnapShot(_ rect: CGRect, screen: NSScreen) {
        guard isMultiSnapActive,
              MultiSnapPlan.canAddShot(existing: multiSnapShots.count),
              MultiSnapPlan.accepts(side: min(rect.width, rect.height)),
              let displayID = macVisionDisplayID(for: screen) else { return }
        multiSnapQueue.async { [weak self] in
            guard let self else { return }
            let shot = self.captureRegionFrame(displayID: displayID, rect: rect, screen: screen)
            let thumbnail = shot.flatMap { MultiSnapPlan.thumbnail($0) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isMultiSnapActive else { return }
                guard let shot else {
                    // The area was refused by the capture pipeline: say why, and
                    // keep the shots already taken rather than losing the loop.
                    AppLog.append("multisnap shot failed")
                    self.multiSnapStatus = self.checkScreenRecordingPermission()
                        ? Self.captureFailureReason()
                        : "Screen Recording is off. Grant it in Settings → Permissions."
                    AppNotifications.send(title: "Multi-Snap", body: self.multiSnapStatus, sound: false)
                    return
                }
                self.multiSnapShots.append(shot)
                let count = self.multiSnapShots.count
                self.multiSnapStatus = MultiSnapPlan.hudLine(shots: count)
                self.multiSnapHUD?.update(shots: count, thumbnail: thumbnail)
                AppLog.append("multisnap shot n=\(count) size=\(shot.width)x\(shot.height)")
                if !MultiSnapPlan.canAddShot(existing: count) {
                    // Say why the loop is ending rather than just closing on the
                    // user mid-drag.
                    AppNotifications.send(title: "Multi-Snap",
                                          body: MultiSnapPlan.limitReached, sound: false)
                    self.finishMultiSnap()
                }
            }
        }
    }

    /// Enter, the HUD's Done, or the shot limit: merge what was captured and
    /// hand it to the delivery path (the editor if that preference is on).
    func finishMultiSnap() {
        guard isMultiSnapActive else { return }
        isMultiSnapActive = false
        multiSnapCapture?.forceCleanup()
        multiSnapCapture = nil
        multiSnapHUD?.close()
        multiSnapHUD = nil
        let shots = multiSnapShots
        multiSnapShots.removeAll()
        AppLog.append("multisnap finish shots=\(shots.count)")
        guard let first = shots.first else {
            multiSnapStatus = MultiSnapPlan.nothingCaptured
            screenshotStatus = MultiSnapPlan.nothingCaptured
            return
        }
        let axis = AnnotateEditorView.multiSnapAxis()
        multiSnapStatus = MultiSnapPlan.finishing
        multiSnapQueue.async { [weak self] in
            guard let self else { return }
            var merged = first
            for shot in shots.dropFirst() {
                guard let next = MultiSnapComposer.merge(base: merged, shot: shot, axis: axis) else {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.multiSnapStatus = "Couldn't combine the shots — keeping the first one."
                        self.openAnnotateSession(base: merged)
                    }
                    return
                }
                merged = next
            }
            let result = merged
            let count = shots.count
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.multiSnapStatus = MultiSnapPlan.finished(shots: count, height: result.height)
                self.screenshotStatus = self.multiSnapStatus
                self.openAnnotateSession(base: result)
            }
        }
    }

    /// Esc or the HUD's dismissal: the shots are thrown away and nothing opens.
    func cancelMultiSnap() {
        guard isMultiSnapActive else { return }
        isMultiSnapActive = false
        multiSnapCapture?.forceCleanup()
        multiSnapCapture = nil
        multiSnapHUD?.close()
        multiSnapHUD = nil
        AppLog.append("multisnap cancel shots=\(multiSnapShots.count)")
        multiSnapShots.removeAll()
        multiSnapStatus = "Ready"
        screenshotStatus = "Ready"
    }

    /// Puts up the loop's home. Shown once per session and kept for it: the
    /// count, the preview and both exits live here between shots.
    private func showMultiSnapHUD(on screen: NSScreen) {
        let hud = MultiSnapHUDControl(screen: screen, textScale: textScaleFactor)
        hud.onAdd = { [weak self] in self?.addMultiSnapArea() }
        hud.onDone = { [weak self] in self?.finishMultiSnap() }
        hud.onCancel = { [weak self] in self?.cancelMultiSnap() }
        multiSnapHUD?.close()
        multiSnapHUD = hud
    }

    /// Tears down a live editor, scroll session or Multi-Snap loop (utility
    /// toggled off, app quitting).
    func stopScreenshot() {
        isMultiSnapActive = false
        multiSnapCapture?.forceCleanup()
        multiSnapCapture = nil
        multiSnapHUD?.close()
        multiSnapHUD = nil
        multiSnapShots.removeAll()
        multiSnapStatus = "Ready"
        scrollGeneration += 1
        isScrollCapturing = false
        scrollBase = nil
        scrollLastProfile = nil
        scrollIdleSteps = 0
        scrollReachedCap = false
        scrollFrameCount = 0
        hideScrollHUD()
        scrollStatus = "Ready"
        annotateSession?.close()
        annotateSession = nil
        isAnnotateSessionLive = false
        screenshotStatus = "Ready"
    }

    // MARK: - Scrolling capture (drag to extend)
    //
    // One gesture, one control: the user drags the handle under their selection
    // and the page scrolls exactly as far as they drag. Each step is posted at
    // the region's own location, the page is given time to settle, and the frame
    // is aligned against the committed strip (ScrollStitchEngine) and composited.
    // Letting go of the handle finishes into the annotation editor with whatever
    // accumulated; Esc throws it away. No Stop button, no timer, no stillness
    // rule: the drag already says how far and for how long.
    @Published var isScrollCapturing = false
    @Published var scrollStatus: String = "Ready"
    /// The strip being built (nil until the first frame lands).
    private var scrollBase: CGImage?
    private var scrollRect = CGRect.zero
    private var scrollScreen: NSScreen?
    private var scrollDisplayID: CGDirectDisplayID?
    /// Frames committed to the strip (drives the handle's readout).
    private var scrollFrameCount = 0
    /// The session's height cap, read once at start so the copy and the
    /// engine's bound cannot drift apart mid-session.
    private var scrollCap = ScreenshotSessionMachine.scrollMaxHeightDefault
    private var scrollLastProfile: [Float]? = nil
    /// The frame + pill on screen for the session (see ScrollHUDControl).
    private var scrollHUD: ScrollHUDControl?
    /// Serializes the session: pixels, profiles, and teardown all run here
    /// (never main, never concurrent with each other). The generation
    /// invalidates stragglers: finish/cancel/start bump it, passes abandon on
    /// mismatch, so a slow capture can never append into a new session.
    private let scrollQueue = DispatchQueue(label: "utilix.scroll")
    private var scrollGeneration = 0
    /// True while the session loop is running on `scrollQueue` (only ever one).
    private var scrollDraining = false
    /// Who drives the scroll, and how many steps the app has posted: the
    /// fallback rule needs that count to tell "this app will not scroll for us"
    /// from "the content ran out". Owned by `scrollQueue`.
    private var scrollMode: ScrollCaptureMode = .manual
    /// This session's frames (region-only, cached filter). Built at session
    /// start, used on `scrollQueue`, released when the session ends.
    private var scrollFrameSource: ScrollFrameSource?
    /// Session start (the time limit) and the last time the strip grew (manual
    /// mode's stillness rule). Both owned by `scrollQueue`.
    private var scrollSessionStart = Date()
    private var scrollLastGrowthAt = Date()
    /// Consecutive steps that produced no new rows: the honest end-of-content
    /// signal for the readout, and what the fallback rule counts (see
    /// ScrollCapturePlan.autoOutcome).
    private var scrollIdleSteps = 0
    /// Verdict tallies, counted in `publishScrollVerdict` (the one funnel every
    /// tick passes through) and logged once when the session ends. Without
    /// them, a report of "scrolling capture does not work" cannot be told
    /// apart from the three different things that look identical on screen:
    /// the page never moved, the app refused to scroll for us, or the frames
    /// could not be aligned.
    private var scrollGrewSteps = 0
    private var scrollUnalignedSteps = 0
    private var scrollUnchangedSteps = 0
    /// Shrinks when a step outruns the overlap (a smooth-scrolling view can move
    /// further than asked), grows back after clean steps. Never below
    /// ScrollCapturePlan.minStepScale.
    private var scrollStepScale: CGFloat = 1
    /// Height cap hit: the strip stops growing and the readout says why; the
    /// user's release still keeps everything captured so far.
    private var scrollReachedCap = false
    /// Primary-display height, resolved on main at session start: the origin the
    /// CoreGraphics global coordinate space hangs from, used to place each step
    /// at the region's own location (NSScreen frames are bottom-left based, the
    /// window server's are top-left based from there).
    private var scrollPrimaryHeight: CGFloat = 0
    /// Point-to-pixel scale of the captured display, read from the frame itself:
    /// a scaled display mode scrolls the pixels the stitcher works in.
    private var scrollPointPixelScale: CGFloat = 1
    /// Pixel height of one captured frame: the viewport the page moves under,
    /// and the thing a step has to be sized against. Distinct from the strip,
    /// which is every frame appended and therefore grows with the page.
    private var scrollViewportPixels: CGFloat = 0
    /// Whether the app scrolls the page for the user. Off by default: posted
    /// scroll events land in the app being captured and take the page away from
    /// whoever is reading it (the reported hijack). On means auto, which also
    /// needs Accessibility.
    ///
    /// Read through to `ScreenshotDefaults`, which owns the value (the pane, the
    /// popover and Settings all bind that object): a second copy here is exactly
    /// the drift this store was created to end. Sessions read it at start, and
    /// the surfaces that describe a session observe the store itself.
    var scrollAutoScroll: Bool { ScreenshotDefaults.shared.scrollAutoScroll }

    func startScrollCapture() {
        // Same single gate: a second session, or one while the editor is open,
        // is refused with the reason instead of vanishing silently.
        guard allowed(.startScroll) else { return }
        guard checkScreenRecordingPermission() else {
            requestScreenRecordingPermission()
            screenshotStatus = "Needs Screen Recording"
            AppNotifications.send(title: "Scrolling capture needs Screen Recording",
                                  body: "Grant it in Settings → Permissions, then retry.",
                                  sound: false)
            return
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let screen, let displayID = macVisionDisplayID(for: screen) else {
            screenshotStatus = "Couldn't start capture."
            return
        }
        // Who scrolls is decided here, once: the app drives only when the user
        // turned `scrollAutoScroll` on AND macOS actually lets it post events.
        // The grant is asked for at that moment (the same lazy, once-per-process
        // prompt every other gated feature uses; launch never prompts, and the
        // default user-driven mode never needs the grant at all). `&&` is load
        // bearing: nothing is prompted while the preference is off.
        let autoRequested = scrollAutoScroll
        let canScroll = autoRequested && AccessibilityPermission.ensureTrustedPrompt()
        let mode = ScrollCapturePlan.mode(autoScroll: autoRequested, trusted: canScroll)
        let primaryHeight = Self.primaryDisplayHeight()
        // A session that asked for auto and did not get the grant names the
        // permission, so the pane shows its callout (PermissionCallout matches on
        // the word) and the fix is one tap away instead of a sentence to act on
        // from memory. A session that never wanted auto does not nag about it.
        screenshotStatus = (autoRequested && !canScroll)
            ? ScrollCapturePlan.needsAccessibilityStatus
            : "Select the area to extend…"
        showScreenSelectionOverlay(
            on: screen,
            hint: ScrollCapturePlan.selectHint(mode: mode, autoRequested: autoRequested)
        ) { [weak self] rect in
            guard let self, let rect, rect.width >= 20, rect.height >= 20 else {
                self?.screenshotStatus = "Ready"
                return
            }
            self.scrollScreen = screen
            self.scrollDisplayID = displayID
            self.scrollRect = rect
            self.scrollFrameCount = 0
            self.scrollIdleSteps = 0
            self.scrollReachedCap = false
            self.scrollCap = ScreenshotSessionMachine.scrollMaxHeight()
            self.scrollBase = nil
            self.scrollLastProfile = nil
            self.scrollPrimaryHeight = primaryHeight
            self.scrollPointPixelScale = screen.backingScaleFactor
            self.isScrollCapturing = true
            self.scrollMode = mode
            // The frames come from one session-scoped source: the region only,
            // with the shareable-content lookup done once instead of once per
            // frame (ScrollFrameSource explains the cost that removes).
            self.scrollFrameSource = ScrollFrameSource(displayID: displayID,
                                                      region: rect,
                                                      screenFrame: screen.frame)
            self.scrollStatus = ScrollCapturePlan.openingLine(mode: mode)
            self.scrollGeneration += 1
            let generation = self.scrollGeneration
            // One line per session, facts only: which mode it started in (the
            // whole "does the page scroll for me" question) and how big the
            // region was. Everything else would be user content.
            AppLog.append("scroll start mode=" + (mode == .auto ? "auto" : "manual")
                          + " region=\(Int(rect.width))x\(Int(rect.height))")
            // Queue-owned counters are reset on the queue itself, so the loop
            // that follows always works from this session's numbers.
            self.scrollQueue.async { [weak self] in
                guard let self else { return }
                self.scrollDraining = false
                self.scrollSessionStart = Date()
                self.scrollLastGrowthAt = Date()
                self.scrollGrewSteps = 0
                self.scrollUnalignedSteps = 0
                self.scrollUnchangedSteps = 0
            }
            // The HUD goes up first, and the strip seeds behind it: the readout
            // is live from the first frame, and Stop is on screen before the
            // session starts moving anything.
            self.showScrollHUD(on: screen)
            self.scrollQueue.async { [weak self] in
                guard let self, generation == self.scrollGeneration else { return }
                self.driveScrollSession(generation: generation)
            }
        }
    }

    /// The mode a session would start in right now.
    ///
    /// One decision, read by every surface that describes a session before it
    /// exists (the pane hint, the popover hint, the overlay's instruction line),
    /// so none of them can promise something another one denies. Trust is read,
    /// not prompted for, here: describing a button must never be the thing that
    /// fires a permission dialog.
    var plannedScrollCaptureMode: ScrollCaptureMode {
        ScrollCapturePlan.mode(autoScroll: scrollAutoScroll,
                               trusted: scrollAutoScroll
                                   && AccessibilityPermission.isEffectivelyTrusted())
    }

    /// Height of the primary display, the origin of the CoreGraphics global
    /// coordinate space the window server routes events in.
    static func primaryDisplayHeight() -> CGFloat {
        (NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height
            ?? NSScreen.main?.frame.height) ?? 0
    }

    /// Finish: the strip opens in the annotation editor. A session with nothing
    /// in it (the page never moved, or every frame failed) says so instead of
    /// opening an editor on a capture the user never asked for. Reachable from
    /// the pill's Stop, Esc, the end-of-content rule, the height cap and the
    /// time limit, which is the point: there is always a way out.
    func stopScrollCapture(finalStatus: String? = nil) {
        scrollGeneration += 1
        scrollDraining = false
        hideScrollHUD()
        guard isScrollCapturing else { return }
        isScrollCapturing = false
        scrollFrameSource = nil
        scrollLastProfile = nil
        scrollIdleSteps = 0
        // One line per session, facts only, and the reason this exists: the
        // user's own exit passes no reason (the pill's Stop), while every
        // self-finish passes one, so `user=` says who ended it. With the verdict
        // tallies that separates "the page never moved" from "the app would not
        // scroll for us" from "the steps outran the stitch" from "it worked".
        AppLog.append("scroll end frames=\(scrollFrameCount)"
                      + " grew=\(scrollGrewSteps)"
                      + " unaligned=\(scrollUnalignedSteps)"
                      + " unchanged=\(scrollUnchangedSteps)"
                      + " height=\(scrollBase?.height ?? 0)"
                      + " user=\(finalStatus == nil ? "yes" : "no")")
        if let base = scrollBase {
            scrollBase = nil
            scrollStatus = finalStatus
                ?? ScreenshotSessionMachine.scrollFinishedStatus(frames: scrollFrameCount,
                                                                 stripHeight: base.height)
            openAnnotateSession(base: base)
        } else {
            scrollStatus = finalStatus ?? ScrollCapturePlan.nothingCaptured
            screenshotStatus = scrollStatus
        }
    }

    /// Esc, or the utility being switched off mid-session: the strip is thrown
    /// away and no editor opens. Nothing on screen survives the session.
    func cancelScrollCapture() {
        guard isScrollCapturing else { return }
        AppLog.append("scroll cancel frames=\(scrollFrameCount)")
        scrollGeneration += 1
        scrollDraining = false
        isScrollCapturing = false
        scrollFrameSource = nil
        scrollBase = nil
        scrollLastProfile = nil
        scrollIdleSteps = 0
        scrollReachedCap = false
        scrollFrameCount = 0
        scrollStatus = "Ready"
        screenshotStatus = "Ready"
        hideScrollHUD()
    }

    private func showScrollHUD(on screen: NSScreen) {
        let hud = ScrollHUDControl(region: scrollRect, screen: screen,
                                   textScale: textScaleFactor)
        hud.onStop = { [weak self] in self?.stopScrollCapture() }
        hud.onCancel = { [weak self] in self?.cancelScrollCapture() }
        scrollHUD?.close()
        scrollHUD = hud
        // The opening line is owned by the policy (openingLine decides what a
        // session's first sentence is). It used to say "Accessibility is off",
        // which was true of the old rule where manual ALWAYS meant a missing
        // grant; manual is now the normal mode, so that would be a lie for
        // everyone who simply did not ask the app to scroll for them.
        hud.show(ScrollCapturePlan.openingLine(mode: scrollMode), emphasize: false)
    }

    private func hideScrollHUD() {
        scrollHUD?.close()
        scrollHUD = nil
    }

    /// The whole session runs here, on `scrollQueue`, one step at a time: post a
    /// step (or wait for the user's own scrolling), wait for the page to settle,
    /// stitch, repeat. Seeds the strip on the first pass. One loop per session
    /// (`scrollDraining`), and the generation guard means a straggler from a
    /// finished session can never append into a new one.
    private func driveScrollSession(generation: Int) {
        guard generation == scrollGeneration, !scrollDraining else { return }
        guard scrollDisplayID != nil, let screen = scrollScreen else { return }
        scrollDraining = true
        defer { scrollDraining = false }
        let rect = scrollRect

        // Seed: the first frame is the strip (nothing to align it against).
        if scrollBase == nil {
            guard let first = captureScrollFrame() else {
                finishFromQueue(reason: Self.captureFailureReason())
                return
            }
            guard generation == scrollGeneration else { return }
            adoptFirstScrollFrame(first)
        }

        // Whoever scrolls, the loop is the same shape: reach new content, give
        // the page a moment to paint it, capture, stitch, decide whether to
        // continue. Only the source of the movement differs.
        if scrollMode == .manual {
            runManualScrollLoop(generation: generation)
            return
        }

        // What the last step was asked to move and what the page actually moved,
        // so the next one is sized from the measurement instead of from the wish
        // (an app that amplifies a step turns a half-viewport step into a jump
        // past the overlap, and then nothing can be stitched at all).
        var lastPostedStep = 0
        var lastAchievedStep: Int? = nil
        while generation == scrollGeneration, isScrollCapturing, !scrollReachedCap {
            // The step is the overlap contract, not a speed dial: never more than
            // half the VIEWPORT. It used to be sized from the strip, which is
            // every frame appended, so the step grew with the page and every step
            // after the first exceeded the window it had to overlap with.
            let step = ScrollCapturePlan.nextStepPixels(
                viewportPixelHeight: scrollViewportPixels,
                scale: scrollStepScale,
                lastPostedPixels: lastPostedStep,
                lastAchievedPixels: lastAchievedStep)
            postScrollStep(pixels: step, rect: rect, screen: screen)
            guard generation == scrollGeneration, isScrollCapturing else { return }
            guard let frame = waitForSettledFrame(generation: generation) else {
                finishFromQueue(reason: Self.captureFailureReason())
                return
            }
            guard generation == scrollGeneration, isScrollCapturing else { return }
            let outcome = stitchScrollFrame(frame)
            lastPostedStep = step
            switch outcome {
            case .grew(let pixels):
                scrollLastGrowthAt = Date()
                lastAchievedStep = pixels
            default:
                // No measurement to learn from (unmoved, unalignable, capped).
                lastAchievedStep = nil
            }
            if case .failed(let reason) = outcome {
                finishFromQueue(reason: reason)
                return
            }

            switch ScrollCapturePlan.autoOutcome(grownEver: scrollFrameCount > 1,
                                                idleSteps: scrollIdleSteps) {
            case .switchToManual:
                // Posting scrolls that do not move anything is the one failure
                // the user cannot see coming, so it is said out loud and the
                // session keeps the frames it has.
                scrollMode = .manual
                scrollIdleSteps = 0
                scrollLastGrowthAt = Date()
                publishScrollVerdict(.unchanged)
                AppLog.append("scroll switch manual frames=\(scrollFrameCount)")
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isScrollCapturing else { return }
                    self.scrollHUD?.show(ScrollCapturePlan.switchedToManual, emphasize: true)
                }
                runManualScrollLoop(generation: generation)
                return
            case .endOfContent:
                finishFromQueue(reason: ScrollCapturePlan.autoEnd)
                return
            case .keepScrolling:
                break
            }

            if scrollReachedCap {
                finishFromQueue(reason: ScrollCapturePlan.capped(scrollCap))
                return
            }
            if ScrollCapturePlan.exceedsTimeLimit(
                elapsed: Date().timeIntervalSince(scrollSessionStart)) {
                finishFromQueue(reason: ScrollCapturePlan.timeLimit)
                return
            }
            // Pause between steps: the page needs a moment to paint what the last
            // step revealed, or the next frame is captured mid-render.
            usleep(useconds_t(ScrollCapturePlan.autoPauseSeconds * 1_000_000))
        }
    }

    /// The user scrolls, we capture: Shottr's manual mode, used when the app
    /// will not scroll for us or the grant to post events is missing. Ends after
    /// the page has been still for a few seconds (the reader has stopped), on
    /// Stop/Esc, at the cap, or at the time limit, so it cannot run forever
    /// while nobody is scrolling.
    private func runManualScrollLoop(generation: Int) {
        while generation == scrollGeneration, isScrollCapturing, !scrollReachedCap {
            usleep(useconds_t(ScrollCapturePlan.manualPollSeconds * 1_000_000))
            guard generation == scrollGeneration, isScrollCapturing else { return }
            guard let frame = captureScrollFrame() else {
                continue
            }
            let outcome = stitchScrollFrame(frame)
            if case .grew = outcome { scrollLastGrowthAt = Date() }
            if case .failed(let reason) = outcome {
                finishFromQueue(reason: reason)
                return
            }
            if scrollReachedCap {
                finishFromQueue(reason: ScrollCapturePlan.capped(scrollCap))
                return
            }
            if ScrollCapturePlan.exceedsTimeLimit(
                elapsed: Date().timeIntervalSince(scrollSessionStart)) {
                finishFromQueue(reason: ScrollCapturePlan.timeLimit)
                return
            }
            // `hasGrown` is the difference between "the reader is thinking" and
            // "the reader is done": a strip that has only the seed frame has not
            // been scrolled yet, so it gets the longer grace before the session
            // decides nobody is coming (see manualStartGraceSeconds).
            if ScrollCapturePlan.manualShouldFinish(
                secondsSinceGrowth: Date().timeIntervalSince(scrollLastGrowthAt),
                hasGrown: scrollFrameCount > 1) {
                finishFromQueue(reason: scrollBase == nil
                                ? ScrollCapturePlan.nothingCaptured
                                : ScrollCapturePlan.manualEnd)
                return
            }
        }
    }

    /// Seeds the strip and sizes every later step to the frame's own pixels
    /// rather than to a nominal display scale.
    private func adoptFirstScrollFrame(_ frame: CGImage) {
        scrollBase = frame
        scrollViewportPixels = CGFloat(frame.height)
        scrollLastProfile = ScrollStitchEngine.rowProfile(frame)
        scrollFrameCount = 1
        if scrollRect.width > 0 { scrollPointPixelScale = CGFloat(frame.width) / scrollRect.width }
        publishScrollVerdict(.firstFrame)
    }

    /// Finishes from the queue (main owns the strip and the editor window).
    private func finishFromQueue(reason: String?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isScrollCapturing else { return }
            self.stopScrollCapture(finalStatus: reason)
        }
    }    /// One frame for the scrolling session (both of its modes use this).
    ///
    /// The session's own source owns the capture (ScrollFrameSource): the region
    /// alone, and the shareable-content lookup once per session rather than once
    /// per frame, which is what the settle poll used to multiply by ten.
    private func captureScrollFrame() -> CGImage? {
        scrollFrameSource?.grab()
    }

    /// One frame of a region of `displayID`, cropped out of a full-display grab.
    /// Multi-Snap's shots come from here; the scrolling session has its own
    /// source (above) because it captures repeatedly and pays for it.
    private func captureRegionFrame(displayID: CGDirectDisplayID, rect: CGRect,
                                    screen: NSScreen) -> CGImage? {
        var frame: CGImage?
        let group = DispatchGroup()
        group.enter()
        macVisionCaptureDisplayPixels(displayID: displayID) { [weak self] full in
            defer { group.leave() }
            guard let self, let full else { return }
            frame = self.performAdvancedScreenCropping(
                fullScreenImage: full, selectedRect: rect, screen: screen)
        }
        group.wait()

        return frame
    }

    /// Posts one step at the region's own location on screen: scroll events go
    /// to the window under the event's point, so the point is the content the
    /// user selected, not wherever the pointer has drifted to.
    private func postScrollStep(pixels: Int, rect: CGRect, screen: NSScreen) {
        ScrollEventPoster.postDown(
            pixels: max(1, pixels),
            at: ScrollEventPoster.postPoint(for: rect, screenFrame: screen.frame,
                                            primaryDisplayHeight: scrollPrimaryHeight))
    }

    /// Waits for the content to stop moving: capture until two frames in a row
    /// are identical, or the settle deadline passes (then the last frame is
    /// used — an unalignable one is retried on the next step rather than
    /// abandoning the session).
    private func waitForSettledFrame(generation: Int) -> CGImage? {
        var previousProfile: [Float]?
        var candidate: CGImage?
        let deadline = Date().addingTimeInterval(ScrollCapturePlan.settleTimeout)
        while Date() < deadline {
            usleep(ScrollCapturePlan.settlePollMicros)
            guard generation == scrollGeneration else { return nil }
            guard let frame = captureScrollFrame() else {
                return candidate
            }
            let profile = ScrollStitchEngine.rowProfile(frame)
            if let previous = previousProfile, !profile.isEmpty,
               ScrollStitchEngine.frameStill(previous, profile) {
                return frame
            }
            previousProfile = profile
            candidate = frame
        }
        return candidate
    }

    @discardableResult
    private func stitchScrollFrame(_ frame: CGImage) -> ScrollStitchOutcome {
        let cap = scrollCap
        let frameProfile = ScrollStitchEngine.rowProfile(frame)
        // The viewport is what a step is sized against, so it is read from the
        // frame rather than from the strip (which grows with the page).
        scrollViewportPixels = CGFloat(frame.height)
        guard frameProfile.count >= 16 else {
            return .failed(ScrollCapturePlan.captureFailed)
        }
        guard let base = scrollBase else {
            // First frame seeds the strip (no match needed).
            scrollBase = frame
            scrollLastProfile = frameProfile
            scrollFrameCount = 1
            publishScrollVerdict(.firstFrame)
            return .grew(pixels: 0)
        }
        // Stillness FIRST (periodic content aliases in the matcher — a still
        // screen must never append, no matter what matching says). With a drag
        // as the control, a page that does not move means the content ran out:
        // the handle says so and the user releases when they are done. It never
        // ends the session by itself.
        if let last = scrollLastProfile,
           ScrollStitchEngine.frameStill(last, frameProfile) {
            scrollIdleSteps += 1
            publishScrollVerdict(.unchanged)
            return .unchanged
        }
        // Chrome masks before matching: a pinned header and the scrollbar
        // strip repeat in every frame and drag the alignment (why MacShot's
        // ScrollFrameAnalyzer exists). The strip keeps its top copy of the
        // chrome; the appended tail drops the bands instead.
        var baseProfile = ScrollStitchEngine.rowProfile(base)
        var matchProfile = frameProfile
        if let last = scrollLastProfile {
            let frozen = ScrollStitchEngine.frozenTopRows(previous: last, current: frameProfile)
            if frozen > 0 {
                baseProfile = Array(baseProfile.dropFirst(frozen))
                matchProfile = Array(matchProfile.dropFirst(frozen))
            }
        }
        let perRow = ScrollStitchEngine.pixelsPerProfileRow(imageHeight: frame.height,
                                                            profileCount: frameProfile.count)
        // Scroll threshold in pixels, not rows: the old flat 8-row floor meant
        // a typical selection ignored scrolls under ~70-130px, so slow readers
        // were counted as stopped. ~6px is the noise floor.
        let minShift = ScrollStitchEngine.minShiftRows(forPixels: 6,
                                                       imageHeight: frame.height,
                                                       profileCount: frameProfile.count)
        guard let match = ScrollStitchEngine.matchOffset(base: baseProfile, frame: matchProfile,
                                                         minShiftRows: minShift) else {
            // Changed but unalignable (the step outran the overlap, or the
            // region has nothing to align on): append nothing. The next step
            // posts smaller instead of guessing, and the run keeps going.
            scrollStepScale = max(ScrollCapturePlan.minStepScale, scrollStepScale * 0.5)
            publishScrollVerdict(.unaligned)
            return .unaligned
        }
        // A match that claims almost the whole frame as new matched the pinned
        // chrome band against itself, not the content: appending it would
        // duplicate rows the strip already has (the ladder artifact). Hold
        // instead, and shrink the step in automatic mode.
        guard ScrollStitchEngine.plausibleAppend(newRows: match.newRows,
                                                profileCount: matchProfile.count) else {
            scrollStepScale = max(ScrollCapturePlan.minStepScale, scrollStepScale * 0.5)
            publishScrollVerdict(.unaligned)
            return .unaligned
        }
        let newPx = Int((Double(match.newRows) * perRow).rounded())
        guard newPx > 0 else {
            publishScrollVerdict(.unaligned)
            return .unaligned
        }
        // Scrollbar strip: slides on every frame, so it is copied out of the
        // tail (the strip keeps the first frame's clean copy at the top).
        let scrollbar = scrollLastProfile.map {
            ScrollStitchEngine.pixelsForColumns(
                ScrollStitchEngine.changingRightColumns(previous: $0, current: frameProfile),
                profileWidth: ScrollStitchEngine.profileWidth,
                pixelWidth: frame.width)
        } ?? 0
        guard let merged = ScrollStitchEngine.composite(base: base, frame: frame,
                                                        newPixels: newPx,
                                                        maxHeight: cap,
                                                        excludeRightPixels: scrollbar) else {
            // The cap is a real bound on memory, so the strip stops growing and
            // the pill says why. The session ends here with everything captured
            // up to the limit, rather than scrolling on into a strip that cannot
            // grow.
            scrollReachedCap = true
            publishScrollVerdict(.capped)
            return .capped
        }
        scrollBase = merged
        scrollIdleSteps = 0
        scrollFrameCount += 1
        scrollLastProfile = frameProfile
        // A step that landed cleanly is evidence the page keeps up with us: let
        // the step grow back toward the full half-region overlap.
        scrollStepScale = min(1, scrollStepScale * 1.25)
        publishScrollVerdict(.grew(pixels: newPx))
        return .grew(pixels: newPx)
    }

    /// Publishes one tick's meaning: the policy owns the words (unit-tested),
    /// and the pane and the on-screen handle both render it, so there is exactly
    /// one copy source and they can never disagree.
    private func publishScrollVerdict(_ verdict: ScreenshotSessionMachine.ScrollFrameVerdict) {
        switch verdict {
        case .grew: scrollGrewSteps += 1
        case .unaligned: scrollUnalignedSteps += 1
        case .unchanged: scrollUnchangedSteps += 1
        case .firstFrame, .capped: break
        }
        let state = ScreenshotSessionMachine.ScrollTickState(
            frameNumber: scrollFrameCount,
            stripHeight: scrollBase?.height ?? 0,
            idleSteps: scrollIdleSteps,
            maxHeight: scrollCap,
            mode: scrollMode)
        let status = ScreenshotSessionMachine.scrollStatus(verdict, state: state)
        let emphasize = scrollReachedCap
            || (scrollMode == .manual && ScrollCapturePlan.reachedEnd(idleSteps: scrollIdleSteps))
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scrollStatus = status
            // Same string on screen as in the pane: one copy source, so the pill
            // and the utility view cannot describe the session differently.
            self.scrollHUD?.show(status, emphasize: emphasize)
        }
    }
    @Published var isRulerActive: Bool = false
    @Published var lastRulerMeasurement: String? = nil
    /// Newest-first measurements, capped (audit R3). `lastRulerMeasurement`
    /// stays the newest one for the compact popover line.
    @Published var rulerMeasurements: [String] = []
    @Published var rulerMagnifier: Bool = true
    /// Why the loupe is missing, if it is. Cleared on every new session.
    @Published var rulerMagnifierError: String? = nil
    private var currentRulerOverlay: RulerOverlay?

    /// Opens the measure overlay on the display under the pointer.
    /// No-op while active or when the utility is off. Completion copies
    /// the WxH to the clipboard and notifies; cancel is silent.
    func startRuler() {
        guard isScreenRulerEnabled, !isRulerActive else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let screen else { return }
        isRulerActive = true
        rulerMagnifierError = nil
        AppLog.append("ruler start")
        let overlay = RulerOverlay { [weak self] measurement in
            guard let self else { return }
            self.isRulerActive = false
            self.currentRulerOverlay = nil
            guard let measurement else {
                AppLog.append("ruler cancel")
                return
            }
            let label = RulerEngine.copyText(measurement, scale: screen.backingScaleFactor)
            self.lastRulerMeasurement = label
            self.rulerMeasurements = RulerEngine.pushing(label, into: self.rulerMeasurements)
            self.copyToClipboard(label, addToHistory: false)
            AppLog.append("ruler measured")
            AppNotifications.send(title: label, body: "Copied to clipboard.", sound: false)
        }
        // Report a missing loupe instead of hiding it: the reason is almost
        // always the Screen Recording grant, and the pane carries the button
        // that opens the right pane (audit R2).
        overlay.onMagnifierUnavailable = { [weak self] in
            guard let self else { return }
            self.rulerMagnifier = false
            self.rulerMagnifierError = "The magnifier needs Screen Recording. Measuring still works without it."
        }
        currentRulerOverlay = overlay
        overlay.show(on: screen, magnifier: rulerMagnifier)
    }

    /// Tears down a live session (utility toggled off, app quitting).
    func stopRuler() {
        currentRulerOverlay?.forceCleanup()
        currentRulerOverlay = nil
        isRulerActive = false
    }
    
    // MARK: - Mac Vision Management
    @Published var isMacVisionCapturing: Bool = false
    @Published var lastMacVisionResult: String = "No text captured"
    /// Full recognized text of the last capture, for preview + Copy.
    @Published var lastMacVisionText: String = ""
    /// The 2-minute capture watchdog: cancellable work item (not a bare
    /// asyncAfter) so a finished capture stops its own timeout instead of
    /// firing cancel into a later, unrelated session.
    private var macVisionTimeout: DispatchWorkItem?
    /// Identity of the in-flight capture session: cancel/timeout nils it so
    /// late OCR results drop instead of overwriting the cancel message.
    private var macVisionSessionID: UUID?
    /// When true, captures append to the clipboard instead of replacing it.
    @Published var macVisionAppendToClipboard: Bool = false {
        didSet { if oldValue != macVisionAppendToClipboard { saveUtilitySettings() } }
    }
    /// OCR delivery layout (OcrPostprocess): keep breaks, de-hyphenate, stitch
    /// paragraphs. Persisted like the neighbouring append toggle (audit MV1);
    /// these used to reset to their defaults on every relaunch, silently.
    @Published var macVisionPostprocessOptions = OcrPostprocessOptions.defaults {
        didSet {
            guard oldValue != macVisionPostprocessOptions else { return }
            saveUtilitySettings()
        }
    }
    /// Capture mode: drag a rectangle, or read the whole display. Persisted
    /// like the neighbouring toggles; ⌥X follows this, it has no mode of
    /// its own. The agent tool always passes area explicitly.
    @Published var macVisionCaptureMode: MacVisionCaptureMode = .area {
        didSet { if oldValue != macVisionCaptureMode { saveUtilitySettings() } }
    }
    private var currentSelectionOverlay: SimpleSelectionOverlay?
    private var globalKeyMonitor: Any?
    /// The app that was frontmost when capture began. The overlay must activate
    /// Utilix to receive keyboard input, so we hand focus back to this app once
    /// the OCR finishes instead of leaving the user stranded in a menu-bar app.
    private var macVisionPreviousFrontmostApp: NSRunningApplication?
    
    // MARK: - Memory Limit Checks
    var canAddSnippet: Bool {
        return snippets.count < MAX_SNIPPETS
    }
    
    var snippetCountText: String {
        return "\(snippets.count)/\(MAX_SNIPPETS)"
    }
    
    var clipboardCountText: String {
        return "\(clipboardHistory.count)/\(clipboardHistoryLimit)"
    }
    
    var qrCodeCountText: String {
        return "\(qrCodes.count)/\(MAX_QR_CODES)"
    }
    
    var compressedFileCountText: String {
        return "\(compressedFiles.count)/\(MAX_COMPRESSED_FILES)"
    }
    
    // MARK: - Initialization
    override init() {
        super.init()

        // First-run truth: the Settings toggle defaults ON, so the backend
        // default must agree, bool(forKey:) reads false for a missing key,
        // which used to flash the toggle ON then OFF and never start the
        // monitor until the user toggled.
        UserDefaults.standard.register(defaults: [SnippetExpander.enabledKey: true])

        // Set up global crash protection first
        setupGlobalProtection()

        // Permissions are now handled by AppDelegate - no redundant checks needed

        // Migrate from UserDefaults to Application Support on first run
        memoryManager.migrateFromUserDefaults()
        
        loadUtilitySettings()
        // The edge-glow/window-snap managers publish rarely (toggle/snap
        // attempt) and their readers are narrow, forward so existing
        // `utilities.edgeGlowManager.*` readers refresh with no view changes.
        // ScreenRecorder is DELIBERATELY not forwarded: it ticks at 4Hz
        // while recording, and forwarding invalidated all 26 Utilities
        // observers 4x/sec. Recorder views observe it directly instead.
        edgeGlowManager.objectWillChange
            .sink { [weak self] in self?.forwardChangeToViews() }
            .store(in: &cancellables)
        windowSnapManager.objectWillChange
            .sink { [weak self] in self?.forwardChangeToViews() }
            .store(in: &cancellables)
        // Persist speed/indent choices debounced, not per slider tick: drags
        // fire dozens of didSets/sec and each one used to do a synchronous
        // backup-copy + atomic JSON write on main. The quit path flushes.
        autoTypingManager.onSettingsChanged = { [weak self] in
            self?.pendingSettingsSave?.cancel()
            let item = DispatchWorkItem { [weak self] in self?.saveUtilitySettings() }
            self?.pendingSettingsSave = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
        }
        loadColorPickerHistory()
        loadColorPalettes()
        // Store loads: JSON decode runs on a loader queue (each file decoded
        // synchronously on main at launch used to stack seconds on cold
        // start with large histories). @Published assignment hops to main.
        // Order note: clipboard loads like every other store now, the
        // monitor starts after, so no tick can interleave a half load.
        let loaderQueue = DispatchQueue(label: "utilix.launch.loads", qos: .utility)
        let loadGroup = DispatchGroup()
        func loadOffMain(_ work: @escaping () -> Void) {
            loadGroup.enter()
            loaderQueue.async { work(); loadGroup.leave() }
        }
        loadOffMain { [weak self] in
            let items = self?.memoryManager.loadSnippets() ?? []
            self?.launchLoadGroup.enter()
            DispatchQueue.main.async { [weak self] in
                self?.applyLoadedSnippets(items)
                self?.launchLoadGroup.leave()
            }
        }
        loadOffMain { [weak self] in
            let items = self?.memoryManager.loadQRCodes() ?? []
            self?.launchLoadGroup.enter()
            DispatchQueue.main.async { [weak self] in
                self?.applyLoadedQRCodes(items)
                self?.launchLoadGroup.leave()
            }
        }
        loadOffMain { [weak self] in
            let items = self?.memoryManager.loadCompressedFiles() ?? []
            self?.launchLoadGroup.enter()
            DispatchQueue.main.async { [weak self] in
                self?.applyLoadedCompressedFiles(items)
                self?.launchLoadGroup.leave()
            }
        }
        loadOffMain { [weak self] in
            let items = self?.memoryManager.loadRenameBatches() ?? []
            self?.launchLoadGroup.enter()
            DispatchQueue.main.async { [weak self] in
                self?.applyLoadedRenameBatches(items)
                self?.launchLoadGroup.leave()
            }
        }
        loadOffMain { [weak self] in
            let text = self?.persistence.loadTempNote() ?? ""
            self?.launchLoadGroup.enter()
            DispatchQueue.main.async { [weak self] in
                self?.applyLoadedTempNote(text)
                self?.launchLoadGroup.leave()
            }
        }
        loadOffMain { [weak self] in
            let loaded = self?.memoryManager.loadClipboardHistory() ?? []
            self?.launchLoadGroup.enter()
            DispatchQueue.main.async { [weak self] in
                self?.applyLoadedClipboardHistory(loaded)
                self?.launchLoadGroup.leave()
            }
        }
        // BOTH halves joined: loadGroup (decodes) then launchLoadGroup
        // (main-thread applies). The monitor tick must see applied state,
        // not an empty history waiting for its apply block.
        loadGroup.notify(queue: .main) { [weak self] in
            guard let self else { return }
            self.launchLoadGroup.notify(queue: .main) { [weak self] in
                self?.startClipboardMonitoring()
            }
        }
        startRealTimeMonitoring()
        // Deferred: the full Bundle/Workspace browser scan runs on browserQueue
        // anyway, but delaying it past window creation keeps launch
        // contention-free. Browser panes refresh on open regardless.
        browserQueue.asyncAfter(deadline: .now() + 5.0) { [weak self] in
            self?.performBrowserScan(reportDefaultChange: false)
        }
        setupBrowserAutoRefresh()
        loadShortcutPreferences()
        // System Spotlight index (commands + snippet titles), deferred past
        // window creation like the browser scan, best-effort, never blocking.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
            self?.refreshSpotlightIndex()
        }
        
        // Snippet expansion monitor (only starts when enabled + trusted).
        snippetExpander = SnippetExpander(utilities: self)
        if snippetExpander.isEnabled && AccessibilityPermission.isEffectivelyTrusted() {
            snippetExpander.start()
        }

        // Remember the last external app for "current app" actions (see
        // lastExternalFrontmostAppID). Queue is main: activation notices are
        // delivered there and bundleIdentifier reads stay thread-safe.
        // Tokens are retained: block-based observers MUST be removed in
        // deinit (a leaked Utilities kept firing into a dead graph).
        appActivateObserver = NotificationCenter.default.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let id = app.bundleIdentifier,
                  id != Bundle.main.bundleIdentifier else { return }
            self?.lastExternalFrontmostAppID = id
            self?.lastExternalFrontmostAppName = app.localizedName
        }

        // Wake from sleep: polls taken before sleep lie (battery %, trash
        // count, browsers, IP). Refresh once instead of waiting out each
        // timer interval.
        wakeObserver = NotificationCenter.default.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.batteryMonitorQueue.async { self.updateBatteryInfo() }
            self.trashMonitorQueue.async { self.updateTrashCount() }
            self.networkMonitorQueue.async { self.getLocalIP() }
            self.refreshBrowsers()
        }

        // Retention sweep on launch + daily (cheap date check inside).
        sweepExpiredClipboardItems()
        // Lock screen with opt-in: screensaver/sleep/lock clears secrets
        // from RAM and disk. Default off, surprising if enabled silently.
        // S7: screensaver/sleep alone misses lock-without-sleep (⌃⌘Q) and
        // fast-user-switch, the distributed screenIsLocked notification
        // covers those. Token retained + removed in deinit like the rest.
        sleepObserver = NotificationCenter.default.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.clipboardClearOnLock else { return }
            self.clearClipboardHistory()
        }
        screenLockObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.clipboardClearOnLock else { return }
            self.clearClipboardHistory()
        }
        
        pomodoro = PomodoroManager(utilities: self)

        // Debug-only: printStorageInfo re-decodes every store file (it just
        // finished loading them above), so never run it in release.
        #if DEBUG
        memoryManager.printStorageInfo()
        #endif
    }
    
    deinit {
        if let t = appActivateObserver { NotificationCenter.default.removeObserver(t) }
        if let t = wakeObserver { NotificationCenter.default.removeObserver(t) }
        if let t = sleepObserver { NotificationCenter.default.removeObserver(t) }
        if let t = screenLockObserver { DistributedNotificationCenter.default().removeObserver(t) }
        stopBrowserAutoRefresh()
        stopRealTimeMonitoring()
        cleanupGlobalEscapeMonitoring()
    }

    // MARK: - Snippet Expansion
    private(set) var snippetExpander: SnippetExpander!
    /// Last non-Utilix app to activate (bundle id + display name). Tracked
    /// because any Settings click makes Utilix frontmost, "current app"
    /// actions (exclude-from-expansion) need the app the user came from.
    private(set) var lastExternalFrontmostAppID: String? = nil
    private(set) var lastExternalFrontmostAppName: String? = nil
    // MARK: - Pomodoro
    private(set) var pomodoro: PomodoroManager!

    /// Toggle for expanding snippets while typing. Enabling is explicit
    /// intent: one-shot OS prompt on first enable without the grant (same
    /// as Auto-Type's Start), then start on grant or show the notice.
    func setSnippetExpansionEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: SnippetExpander.enabledKey)
        if enabled {
            if AccessibilityPermission.ensureTrustedPrompt() {
                snippetExpander.start()
            } else {
                snippetExpander.stop()
                showSnippetExpansionPermissionNotice()
            }
        } else {
            snippetExpander.stop()
        }
    }

    /// Re-check after the user returns from System Settings: granting
    /// Accessibility used to leave expansion off until a manual OFF→ON.
    /// Called on app-activate; starts only when enabled + trusted + stopped.
    func retrySnippetExpansionAfterActivation() {
        guard snippetExpander.shouldBeRunning,
              !snippetExpander.isRunning else { return }
        snippetExpander.start()
        print("✅ Snippet expansion auto-started after permission grant")
    }

    private func showSnippetExpansionPermissionNotice() {
        guard !UserDefaults.standard.bool(forKey: SnippetExpander.noticeKey) else { return }
        UserDefaults.standard.set(true, forKey: SnippetExpander.noticeKey)
        DispatchQueue.main.async { [weak self] in
            let alert = NSAlert()
            alert.messageText = "Snippet expansion needs Accessibility permission"
            alert.informativeText = "To expand snippets while you type, Utilix needs to send keystrokes to other apps. Grant Accessibility access, then toggle Snippet Expansion on again."
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Later")
            if alert.runModal() == .alertFirstButtonReturn {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
            }
            _ = self
        }
    }

    /// Adds the currently frontmost (non-Utilix) app to the expansion
    /// exclusion list.
    func excludeCurrentAppFromSnippetExpansion() {
        // The click itself makes Utilix frontmost, so "current" would always
        // be us (the old code silently no-op'd from Settings every time).
        // Exclude the last external app instead, the one the user was in
        // before opening Settings.
        guard let id = lastExternalFrontmostAppID,
              id != Bundle.main.bundleIdentifier else { return }
        SnippetExpander.addExcludedApp(id)
        snippetExpander?.resetBuffer()
    }

    func snippetExpansionExcludedApps() -> [String] {
        SnippetExpander.excludedAppIDs()
    }

    func clearSnippetExpansionExclusions() {
        SnippetExpander.clearExclusions()
        snippetExpander?.resetBuffer()
    }

    // MARK: - Color Picker History
    /// HEX strings of recently picked colors, newest first, capped at 24.
    @Published var colorPickerHistory: [String] = []
    private let colorHistoryKey = "utilix_color_picker_history"
    private let colorHistoryLimit = 24

    private func loadColorPickerHistory() {
        colorPickerHistory = Array((UserDefaults.standard.stringArray(forKey: colorHistoryKey) ?? []).prefix(colorHistoryLimit))
    }

    private func saveColorPickerHistory() {
        UserDefaults.standard.set(colorPickerHistory, forKey: colorHistoryKey)
    }

    func addColorToHistory(_ hex: String) {
        let normalized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        var history = colorPickerHistory.filter { $0 != normalized }
        history.insert(normalized, at: 0)
        colorPickerHistory = Array(history.prefix(colorHistoryLimit))
        saveColorPickerHistory()
    }

    func clearColorHistory() {
        colorPickerHistory = []
        saveColorPickerHistory()
    }

    // MARK: - Color Palettes (audit CP2)
    // `ColorPalette` (name + hexes + CSS variables export) was implemented
    // with no way in: the pane offered one flat, unnamed history grid. Named
    // palettes are user content, so they persist as JSON and a data reset
    // clears them (the key is in PersistenceService's resettable list).
    @Published var colorPalettes: [ColorPalette] = []
    private let colorPalettesKey = "utilix.colorPalettes"

    private func loadColorPalettes() {
        guard let data = UserDefaults.standard.data(forKey: colorPalettesKey),
              let decoded = try? JSONDecoder().decode([ColorPalette].self, from: data) else { return }
        colorPalettes = decoded
    }

    private func saveColorPalettes() {
        guard let data = try? JSONEncoder().encode(colorPalettes) else { return }
        UserDefaults.standard.set(data, forKey: colorPalettesKey)
    }

    /// Creates an empty named palette. False for a blank name or a duplicate,
    /// so the caller can say which one it was instead of adding a twin.
    @discardableResult
    func createColorPalette(named name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard !colorPalettes.contains(where: {
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }) else { return false }
        colorPalettes.append(ColorPalette(name: trimmed))
        saveColorPalettes()
        return true
    }

    func deleteColorPalette(_ id: UUID) {
        colorPalettes.removeAll { $0.id == id }
        saveColorPalettes()
    }

    func clearColorPalettes() {
        colorPalettes = []
        saveColorPalettes()
    }

    /// Adds a colour to a palette. False for an unknown id, invalid hex, or a
    /// colour the palette already holds (so the UI can say which).
    @discardableResult
    func addColor(_ hex: String, toPalette id: UUID) -> Bool {
        guard let index = colorPalettes.firstIndex(where: { $0.id == id }) else { return false }
        guard colorPalettes[index].add(hex) else { return false }
        saveColorPalettes()
        return true
    }

    /// Seeds a palette from the picked-colour history (oldest first), which is
    /// the one-tap way to turn a session's picks into a saved set.
    @discardableResult
    func createColorPaletteFromHistory(named name: String) -> Bool {
        guard createColorPalette(named: name), let id = colorPalettes.last?.id else { return false }
        for hex in colorPickerHistory.reversed() { _ = addColor(hex, toPalette: id) }
        return true
    }

    // MARK: - Permission Management
    // Note: Full Disk Access permissions are now handled centrally by AppDelegate
    // This ensures a single, consistent permission experience

    private func openSystemPreferencesPrivacy() {
        let script = """
        tell application "System Preferences"
            activate
            set current pane to pane "com.apple.preference.security"
            delay 1
            tell application "System Events"
                tell process "System Preferences"
                    click button "Privacy" of tab group 1 of window 1
                    delay 0.5
                    select row 29 of table 1 of scroll area 1 of tab group 1 of window 1
                end tell
            end tell
        end tell
        """

        // The script itself sleeps ~1.5s in delays, never run it on main.
        DispatchQueue.global(qos: .userInitiated).async {
            let appleScript = NSAppleScript(source: script)
            var error: NSDictionary?
            appleScript?.executeAndReturnError(&error)

            if error != nil {
                print("❌ Failed to open System Preferences: \(error!)")
                // Fallback: just open System Preferences
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")!)
            }
        }
    }
    
    /// Crash breadcrumb only. The old body also "cleaned up windows" through a
    /// manager whose registry was never populated (see MacVisionGuard), which is
    /// gone; there was never anything to close here.
    private func setupGlobalProtection() {
        NSSetUncaughtExceptionHandler { exception in
            print("🚨 Global Protection: Uncaught exception - \(exception)")
        }
    }
    
    // MARK: - Utility Settings Management
    /// Applies typed settings to live state. Single assignment point so the
    /// legacy-dict reader (AppSettings) and the UI can never disagree on
    /// defaults, clamps, or the fresh-install set again.
    private func apply(_ settings: AppSettings) {
        let clampedAppearance = settings.appearance.clamped
        popoverWidth = CGFloat(clampedAppearance.popoverWidth)
        popoverHeight = CGFloat(clampedAppearance.popoverHeight)
        textScaleFactor = CGFloat(clampedAppearance.textScale)
        menuBarLiveTitle = settings.appearance.menuBarLiveTitle

        clipboardHistoryLimit = min(max(settings.clipboard.historyLimit, 5), 500)
        clipboardIgnoredApps = settings.clipboard.ignoredApps
        clipboardIgnorePatterns = settings.clipboard.ignorePatterns
        clipboardRetainDays = min(max(settings.clipboard.retainDays, 0), 365)
        clipboardCaptureImages = settings.clipboard.captureImages
        clipboardCaptureFiles = settings.clipboard.captureFiles
        clipboardCaptureRichText = settings.clipboard.captureRichText
        clipboardClearOnLock = settings.clipboard.clearOnLock
        clipboardRecordRemote = settings.clipboard.recordRemote
        compressOnCopy = settings.clipboard.compressOnCopy

        // Fresh-install set: everything ON except Calendar (opt-in so the
        // OS prompt fires on first pane open, never at launch). Existing
        // installs keep their persisted choices.
        isKeepAwakeEnabled = settings.toggles.keepAwake
        isClipboardHistoryEnabled = settings.toggles.clipboard
        isSnippetsEnabled = settings.toggles.snippets
        isQRGeneratorEnabled = settings.toggles.qrGenerator
        isTempNoteEnabled = settings.toggles.tempNote
        isEmojiEnabled = settings.toggles.emoji
        isDevToolsEnabled = settings.toggles.devTools
        isColorPickerEnabled = settings.toggles.colorPicker
        isPomodoroEnabled = settings.toggles.pomodoro
        isAutoTypingEnabled = settings.toggles.autoTyping
        isWindowSnapEnabled = settings.toggles.windowSnap
        isGIFRecorderEnabled = settings.toggles.gifRecorder
        isScreenRulerEnabled = settings.toggles.screenRuler
        isSystemMonitorEnabled = settings.toggles.systemMonitor
        isScreenshotEnabled = settings.toggles.screenshot
        autoTypingManager.keyDelayMs = settings.autoType.keyDelayMs
        autoTypingManager.startDelaySec = settings.autoType.startDelaySec
        autoTypingManager.clearAutoIndent = settings.autoType.clearAutoIndent
        // NOTE: utilix_edgeglow_enabled is deliberately not read: Desktop
        // Switch state lives in edgeGlowManager (EdgeGlow.enabled).
        isMacVisionEnabled = settings.toggles.macVision
        isTranslateEnabled = settings.toggles.translate
        isCalendarEnabled = settings.toggles.calendar
        // Set directly: the didSet re-saves, and we are inside a load.
        macVisionAppendToClipboard = settings.macVisionAppendToClipboard
        macVisionPostprocessOptions = OcrPostprocessOptions(
            keepLineBreaks: settings.macVisionKeepLineBreaks,
            dehyphenate: settings.macVisionDehyphenate,
            stitchParagraphs: settings.macVisionStitchParagraphs)
        // Set directly: the didSet re-saves, and we are inside a load.
        macVisionCaptureMode = settings.macVisionCaptureMode
        isSpeedTestEnabled = settings.toggles.speedTest
        isDefaultBrowserEnabled = settings.toggles.defaultBrowser
        isEmptyTrashEnabled = settings.toggles.emptyTrash
        isFileCompressorEnabled = settings.toggles.fileCompressor
        isBatchRenameEnabled = settings.toggles.batchRename

        // Default disabled utilities for new users
        isBatteryHealthEnabled = settings.toggles.batteryHealth
        isNetworkMonitorEnabled = settings.toggles.networkMonitor
        isPublicIPEnabled = settings.toggles.publicIP
        interfaceMode = InterfaceMode.decode(settings.interfaceModeRaw)
    }

    /// Snapshots live state back to typed settings (same keys load reads).
    private func currentAppSettings() -> AppSettings {
        var s = AppSettings()
        s.appearance = AppearanceSettings(
            popoverWidth: Double(popoverWidth),
            popoverHeight: Double(popoverHeight),
            textScale: Double(textScaleFactor),
            menuBarLiveTitle: menuBarLiveTitle
        )
        s.clipboard = ClipboardSettings(
            historyLimit: clipboardHistoryLimit,
            ignoredApps: clipboardIgnoredApps,
            ignorePatterns: clipboardIgnorePatterns,
            retainDays: clipboardRetainDays,
            captureImages: clipboardCaptureImages,
            captureFiles: clipboardCaptureFiles,
            captureRichText: clipboardCaptureRichText,
            clearOnLock: clipboardClearOnLock,
            recordRemote: clipboardRecordRemote,
            compressOnCopy: compressOnCopy
        )
        s.toggles = FeatureToggles(
            keepAwake: isKeepAwakeEnabled,
            clipboard: isClipboardHistoryEnabled,
            snippets: isSnippetsEnabled,
            qrGenerator: isQRGeneratorEnabled,
            tempNote: isTempNoteEnabled,
            emoji: isEmojiEnabled,
            devTools: isDevToolsEnabled,
            colorPicker: isColorPickerEnabled,
            pomodoro: isPomodoroEnabled,
            autoTyping: isAutoTypingEnabled,
            windowSnap: isWindowSnapEnabled,
            gifRecorder: isGIFRecorderEnabled,
            screenRuler: isScreenRulerEnabled,
            systemMonitor: isSystemMonitorEnabled,
            screenshot: isScreenshotEnabled,
            macVision: isMacVisionEnabled,
            translate: isTranslateEnabled,
            calendar: isCalendarEnabled,
            speedTest: isSpeedTestEnabled,
            defaultBrowser: isDefaultBrowserEnabled,
            emptyTrash: isEmptyTrashEnabled,
            fileCompressor: isFileCompressorEnabled,
            batchRename: isBatchRenameEnabled,
            batteryHealth: isBatteryHealthEnabled,
            networkMonitor: isNetworkMonitorEnabled,
            publicIP: isPublicIPEnabled
        )
        s.autoType = AutoTypeSettings(
            keyDelayMs: autoTypingManager.keyDelayMs,
            startDelaySec: autoTypingManager.startDelaySec,
            clearAutoIndent: autoTypingManager.clearAutoIndent
        )
        s.macVisionAppendToClipboard = macVisionAppendToClipboard
        s.macVisionKeepLineBreaks = macVisionPostprocessOptions.keepLineBreaks
        s.macVisionDehyphenate = macVisionPostprocessOptions.dehyphenate
        s.macVisionStitchParagraphs = macVisionPostprocessOptions.stitchParagraphs
        s.macVisionCaptureMode = macVisionCaptureMode
        s.interfaceModeRaw = interfaceMode.rawValue
        return s
    }

    private func loadUtilitySettings() {
        // Typed load: PersistenceService migrates the legacy
        // `utilix_macvision_last` user-data key to its own file ONE time,
        // then settings carry prefs only (de-overlap).
        let (settings, capture) = persistence.loadAppSettings()
        apply(settings)
        loadSpeedRuns()
        // Last capture survives relaunch (capped 64KB) so Translate/Note
        // handoff works after quit. Previously session-only, then a settings
        // key, now its own Tier 2 file with identical behavior.
        if !capture.isEmpty {
            lastMacVisionText = capture
            lastMacVisionResult = lastMacVisionText.isEmpty ? "No text captured" : "Restored last capture"
        }

        // Log the loaded settings for debugging
        let enabledCount = [isKeepAwakeEnabled, isClipboardHistoryEnabled, isSnippetsEnabled,
                           isQRGeneratorEnabled, isTempNoteEnabled, isAutoTypingEnabled, isMacVisionEnabled, isSpeedTestEnabled, isDefaultBrowserEnabled, isEmptyTrashEnabled,
                           isBatteryHealthEnabled, isNetworkMonitorEnabled,
                           isPublicIPEnabled].filter { $0 }.count
        print("⚙️ Loaded utility settings: \(enabledCount) utilities enabled")

        // Quarantine: a corrupt primary+backup must never be overwritten by
        // defaults on launch (one bad cycle used to erase history). The user
        // recovers via Export/Reset; the next explicit change re-enables save.
        if memoryManager.corruptStores.isEmpty {
            // Save settings immediately to ensure they persist (in case this is first run)
            saveUtilitySettings()
        } else {
            print("⚠️ Quarantined corrupt stores \(memoryManager.corruptStores), skipping first-run save")
        }
    }

    private func saveUtilitySettings() {
        // Typed save: same flat on-disk keys as before (plus schema key),
        // minus the migrated user-data key. Unknown keys preserved verbatim
        // by the service (forward-compat).
        persistence.saveAppSettings(currentAppSettings())
        // Notify popover to update size
        FeatureRouter.post(.popoverAppearanceChanged)
    }

    // MARK: - Tiered Reset (per-feature Clear + 3-way Reset UX)
    //
    // Removal contract (Phase 1 taxonomy): settings and user data never
    // overlap, so each reset touches exactly its tier. Disk goes through
    // PersistenceService (file+backup+payloads per store); in-memory
    // @Published state clears WITHOUT triggering didSet re-saves (every
    // store setter debounces a disk write, a naive `snippets = []` would
    // re-save what clear just deleted, and `saveUtilitySettings` after a
    // data reset would resurrect nothing but must still not run).

    /// Settings-only: prefs back to defaults, ALL user data untouched.
    /// Behavior: same toggles/appearance a fresh install shows; histories
    /// keep every item. Cannot lose data by construction (no store touched).
    /// Also clears Tier-3 ephemeral prefs (shortcuts, palette chrome,
    /// per-feature knobs, AI generation prefs, EdgeGlow) so "Reset
    /// Settings" actually resets the Settings surface. AI secrets vault,
    /// one-time markers, and the update last-check row survive (disclosed
    /// in the confirm dialog). Desktop Switch panels follow the cleared
    /// EdgeGlow state (see resetEdgeGlowState).
    func resetSettingsToDefaults() {
        // Silence didSet re-saves while we assign the full default set.
        isLoadingData = true
        apply(.defaults)
        // Shortcut masters are Tier-3 disk keys outside apply(): reset them
        // in memory too, or the rows lie until relaunch.
        shortcutsEnabled = true
        macVisionShortcutEnabled = true
        translateShortcutEnabled = true
        windowSnapShortcutEnabled = true
        isLoadingData = false
        saveUtilitySettings()
        PersistenceService.clearResettableEphemeralKeys()
        // The screenshot defaults live in their own shared store (two surfaces
        // render from it), and the destinations keys were just cleared: re-read
        // them, or the palette and Settings keep showing the folder that was
        // reset away. This is also the reset half of the folder's lifecycle
        // (choose -> remember -> reset -> default).
        ScreenshotDefaults.shared.reloadFromDefaults()
        resetEdgeGlowState()
        // Re-apply: apply(.defaults) ran before the ephemeral clear, and
        // @Published inits may have re-seeded Tier-1-adjacent state.
        apply(.defaults)
        saveUtilitySettings()
        print("⚙️ Settings reset to defaults (user data kept)")
    }

    /// Returns Desktop Switch to factory state (disabled, default color /
    /// thickness / actions) and tears down live panels. Part of settings
    /// reset: EdgeGlow is Tier-3 state the Tier-1 apply() never touches.
    private func resetEdgeGlowState() {
        edgeGlowManager.resetToDefaults()
    }

    /// Data-only: every user-data store cleared from disk + memory,
    /// settings untouched. AI secrets vault kept (Tier 0 needs its own
    /// explicit action under AI Settings, rows + DEK sidecar together).
    func resetUserData() {
        persistence.resetUserDataOnly()
        sweepCompressedOutputs()
        sweepFinishedRecordings()
        // Memory mirrors disk. didSet saves are suppressed: the files are
        // already gone and re-saving empties is pointless I/O (and for
        // clipboard would race the cancelled pending write).
        isLoadingData = true
        clipboardHistory = []
        snippets = []
        qrCodes = []
        compressedFiles = []
        renameBatches = []
        tempNoteContent = ""
        lastMacVisionText = ""
        lastMacVisionResult = "No text captured"
        // Cancel queued debounce AND join running stale writes BEFORE the
        // memory above is assigned: a stale in-flight snapshot finishing
        // after the disk wipe would otherwise resurrect deleted data.
        persistencePipeline.cancelAll()
        persistencePipeline.drain()
        isLoadingData = false
        print("🗑️ User data erased (settings kept)")
    }

    /// Everything: data + settings. AI secrets vault kept (explicit).
    func resetEverything() {
        resetUserData()
        resetSettingsToDefaults()
        print("🗑️ Everything erased (AI secrets vault kept)")
    }
    
    func updatePopoverAppearance(width: CGFloat, height: CGFloat, textScale: CGFloat) {
        // Live-update the UI immediately, but debounce the disk write +
        // resize notification: slider drags fire dozens of ticks/sec and each
        // one previously triggered a settings save + animated popover resize.
        // Clamped to the slider ranges: programmatic callers must not persist
        // out-of-range geometry (the load path clamps too).
        let w = min(max(width, CGFloat(AppearanceSettings.widthRange.lowerBound)),
                    CGFloat(AppearanceSettings.widthRange.upperBound))
        let h = min(max(height, CGFloat(AppearanceSettings.heightRange.lowerBound)),
                    CGFloat(AppearanceSettings.heightRange.upperBound))
        let s = min(max(textScale, CGFloat(AppearanceSettings.textScaleRange.lowerBound)),
                    CGFloat(AppearanceSettings.textScaleRange.upperBound))
        var changed = false
        if popoverWidth != w { popoverWidth = w; changed = true }
        if popoverHeight != h { popoverHeight = h; changed = true }
        if textScaleFactor != s { textScaleFactor = s; changed = true }
        guard changed else { return }
        pendingAppearanceSave?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.saveUtilitySettings() }
        pendingAppearanceSave = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }
    
    func toggleUtility(_ utility: UtilitySection) {
        switch utility {
        case .keepAwake:
            isKeepAwakeEnabled.toggle()
            if !isKeepAwakeEnabled {
                stopKeepAwake()
                currentKeepAwakeDuration = nil
                isKeepAwakeActive = false
            }
        case .clipboardHistory:
            isClipboardHistoryEnabled.toggle()
            if isClipboardHistoryEnabled {
                startClipboardMonitoring()
            } else {
                clipboardTimer?.invalidate()
                clipboardTimer = nil
            }
        case .snippets:
            isSnippetsEnabled.toggle()
            // The utility is the master switch for the feature: disabling it
            // used to hide the pane while the global keystroke monitor kept
            // rewriting typing system-wide (audit C2). Enabling restarts only
            // when the expansion preference and Accessibility are both on.
            if isSnippetsEnabled {
                if snippetExpander.shouldBeRunning { snippetExpander.start() }
            } else {
                snippetExpander.stop()
            }
        case .qrGenerator:
            isQRGeneratorEnabled.toggle()
        case .fileCompressor:
            isFileCompressorEnabled.toggle()
        case .batchRename:
            isBatchRenameEnabled.toggle()
        case .tempNote:
            isTempNoteEnabled.toggle()
        case .emoji:
            isEmojiEnabled.toggle()
        case .devTools:
            isDevToolsEnabled.toggle()
        case .colorPicker:
            isColorPickerEnabled.toggle()
        case .pomodoro:
            isPomodoroEnabled.toggle()
            if !isPomodoroEnabled {
                pomodoro.pause()
            }
        case .autoTyping:
            isAutoTypingEnabled.toggle()
            // Stop any ongoing typing when disabled
            if !isAutoTypingEnabled {
                autoTypingManager.stopTyping()
            }
        case .windowSnap:
            isWindowSnapEnabled.toggle()
        case .screenRuler:
            isScreenRulerEnabled.toggle()
            if !isScreenRulerEnabled {
                stopRuler()
            }
        case .systemMonitor:
            isSystemMonitorEnabled.toggle()
        case .screenshot:
            isScreenshotEnabled.toggle()
            if !isScreenshotEnabled {
                stopScreenshot()
            }
        case .gifRecorder:
            isGIFRecorderEnabled.toggle()
            if !isGIFRecorderEnabled {
                screenRecorder.teardown()
            }
        case .edgeGlow:
            // Single source: the manager owns overlays, persistence, and UI.
            edgeGlowManager.setEnabled(!edgeGlowManager.edgeGlowEnabled)
        case .macVision:
            isMacVisionEnabled.toggle()
        case .translate:
            isTranslateEnabled.toggle()
        case .calendar:
            isCalendarEnabled.toggle()

        case .batteryHealth:
            isBatteryHealthEnabled.toggle()
        case .networkMonitor:
            isNetworkMonitorEnabled.toggle()
        case .publicIP:
            isPublicIPEnabled.toggle()
        case .speedTest:
            isSpeedTestEnabled.toggle()
        case .defaultBrowser:
            isDefaultBrowserEnabled.toggle()
        case .emptyTrash:
            isEmptyTrashEnabled.toggle()
        }
        // Automatically save user preferences when utilities are toggled
        saveUtilitySettings()
        // Enabled set feeds the Spotlight index (commands gained/lost).
        refreshSpotlightIndex()
        // ...and the palette rank memo (an enable swap that keeps the
        // count constant must still invalidate an open palette).
        PaletteCommand.bumpSettingsRevision()
        print("⚙️ Utility '\(utility)' toggled - settings saved to memory")
    }
    
    func isUtilityEnabled(_ utility: UtilitySection) -> Bool {
        switch utility {
        case .keepAwake: return isKeepAwakeEnabled
        case .clipboardHistory: return isClipboardHistoryEnabled
        case .snippets: return isSnippetsEnabled
        case .qrGenerator: return isQRGeneratorEnabled
        case .fileCompressor: return isFileCompressorEnabled
        case .batchRename: return isBatchRenameEnabled
        case .tempNote: return isTempNoteEnabled
        case .emoji: return isEmojiEnabled
        case .devTools: return isDevToolsEnabled
        case .colorPicker: return isColorPickerEnabled
        case .pomodoro: return isPomodoroEnabled
        case .autoTyping: return isAutoTypingEnabled
        case .windowSnap: return isWindowSnapEnabled
        case .screenRuler: return isScreenRulerEnabled
        case .systemMonitor: return isSystemMonitorEnabled
        case .screenshot: return isScreenshotEnabled
        case .gifRecorder: return isGIFRecorderEnabled
        case .edgeGlow: return edgeGlowManager.edgeGlowEnabled
        case .macVision: return isMacVisionEnabled
        case .translate: return isTranslateEnabled
        case .calendar: return isCalendarEnabled

        case .batteryHealth: return isBatteryHealthEnabled
        case .networkMonitor: return isNetworkMonitorEnabled
        case .publicIP: return isPublicIPEnabled
        case .speedTest: return isSpeedTestEnabled
        case .defaultBrowser: return isDefaultBrowserEnabled
        case .emptyTrash: return isEmptyTrashEnabled
        }
    }
    
    // MARK: - Keep Awake Functions
    /// The held power assertion (see KeepAwakeEngine). One object, one hold:
    /// the kernel releases it when the process dies, so there is nothing to
    /// sweep at launch and no way to leave a Mac awake with no app behind it.
    private let keepAwakeAssertion = KeepAwakeAssertion()
    /// Re-arm timer for the capped Forever session (see timeoutSeconds):
    /// while the app lives it renews the 24h hold before expiry; when the
    /// app dies the timer dies with it and the hold lapses on its own.
    private var keepAwakeRearmTimer: Timer? = nil
    /// Release timer for a timed hold (10/30/60). The assertion has no timeout
    /// of its own, so this is what ends the session and says so.
    private var keepAwakeExpiryTimer: Timer? = nil

    /// Starts or toggles a sleep-prevention session.
    ///
    /// Pressing the duration that is already running stops it; any other press
    /// replaces it (`KeepAwakePlan.action`). Every path ends in exactly one
    /// hold, because `acquire` replaces rather than stacks.
    func keepAwake(duration: KeepAwakeDuration) {
        switch KeepAwakePlan.action(for: duration,
                                    current: currentKeepAwakeDuration,
                                    active: isKeepAwakeActive) {
        case .stop:
            stopKeepAwake()
            return
        case .start, .restart:
            break
        }

        stopKeepAwake()

        guard keepAwakeAssertion.acquire() else {
            // The kernel refused the assertion. Say so instead of showing an
            // active session the machine does not have.
            currentKeepAwakeDuration = nil
            isKeepAwakeActive = false
            AppLog.append("keepawake assertion refused")
            AppNotifications.send(title: "Keep Awake failed",
                                  body: "macOS declined the sleep assertion. Try again.",
                                  sound: false)
            return
        }

        currentKeepAwakeDuration = duration
        isKeepAwakeActive = true
        AppLog.append("keepawake start \(duration.displayName)")

        if let interval = KeepAwakePlan.expiryInterval(for: duration) {
            // Timed hold: release it here, on the main thread, through the same
            // path a manual stop takes, so the UI and the assertion can never
            // disagree about whether the Mac is being held awake.
            keepAwakeExpiryTimer?.invalidate()
            keepAwakeExpiryTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
                guard let self, self.isKeepAwakeActive else { return }
                let name = self.currentKeepAwakeDuration?.displayName
                self.stopKeepAwake()
                if let name {
                    AppNotifications.send(title: "Keep Awake ended",
                                          body: "\(name) elapsed, sleep restored.",
                                          sound: false)
                }
            }
        } else if let delay = KeepAwakePlan.rearmDelay(for: duration) {
            // Forever is a capped hold renewed while the app lives, so a
            // forgotten session cannot outlast the cap.
            keepAwakeRearmTimer?.invalidate()
            keepAwakeRearmTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                guard let self, self.currentKeepAwakeDuration == .forever, self.isKeepAwakeActive else { return }
                self.keepAwake(duration: .forever)
            }
        }
    }

    func stopKeepAwake() {
        keepAwakeRearmTimer?.invalidate()
        keepAwakeRearmTimer = nil
        keepAwakeExpiryTimer?.invalidate()
        keepAwakeExpiryTimer = nil
        if keepAwakeAssertion.isHeld {
            keepAwakeAssertion.release()
            AppLog.append("keepawake stop")
        }
        currentKeepAwakeDuration = nil
        isKeepAwakeActive = false
    }
    
    // MARK: - Full Disk Access status (single truth, G2)

    // MARK: - Full Disk Access Auto-Add Trigger
    /// Attempting to read a protected file makes tccd CREATE our row in the
    /// FDA list (toggle OFF), so first-launch onboarding only asks the user
    /// to slide, never to + add manually. Proven on Tahoe via the tccd log:
    /// denied read → `TCCDEvent type=Create,
    /// service=kTCCServiceSystemPolicyAllFiles`. Nonexistent files just cost
    /// an ENOENT, so no existence gating is needed.
    static let fullDiskAccessProbeRelativePaths = [
        "Library/Safari/Bookmarks.plist",
        "Library/Messages/chat.db",
        "Library/Mail/V10/MailData/Envelope Index",
    ]

    /// Attempts the trigger reads. Synchronous and cheap (1 byte each via
    /// FileHandle, closed via defer). Never throws, never prompts, never
    /// spawns subprocesses and never resets TCC: subprocess reads attribute
    /// to the CHILD binary, and a reset here would wipe a live grant
    /// (resetting is reset-permissions.sh's job only). Returns the attempted
    /// count as a test seam. Unit-tested.
    @discardableResult
    static func attemptFullDiskAccessTrigger(homeURL: URL = FileManager.default.homeDirectoryForCurrentUser) -> Int {
        var attempted = 0
        for relative in fullDiskAccessProbeRelativePaths {
            attempted += 1
            let url = homeURL.appendingPathComponent(relative)
            if let handle = try? FileHandle(forReadingFrom: url) {
                defer { try? handle.close() }
                _ = try? handle.read(upToCount: 1)
            }
            // Denial IS the trigger (tccd creates our list row); a missing
            // file or an already-granted read needs nothing further.
        }
        return attempted
    }

    // MARK: - Clipboard History
    /// Own serial queue for clipboard file work (payload encode/write,
    /// orphan sweeps, trim deletes). Never main, never shared with monitors:
    /// image bursts used to stall both the UI and the monitor legs.
    private let clipboardWorkQueue = DispatchQueue(label: "utilix.clipboard.work", qos: .utility)
    private func startClipboardMonitoring() {
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.checkClipboard()
        }
    }
    
    // MARK: - Real-time Monitoring
    /// Per-leg background queues for polling work that must never block the
    /// main thread (subprocess spawning, file enumeration, network probes).
    /// One queue per leg (not one shared serial queue): the old single
    /// `monitorQueue` head-of-line stalled every leg behind the slowest ,
    /// a hung ifconfig fallback chain (~4 interfaces × 20s watchdog) could
    /// starve battery (30s) / trash (10s) / network (15s) polls for over a
    /// minute. A slow leg now only delays itself.
    /// Timers still fire on the main RunLoop, but they only hop here; all
    /// @Published mutations hop back to main inside each updater.
    private let batteryMonitorQueue = DispatchQueue(label: "utilix.monitors.battery", qos: .utility)
    private let trashMonitorQueue = DispatchQueue(label: "utilix.monitors.trash", qos: .utility)
    /// Internal, not private: the network diagnostics moved to their own file
    /// (architecture stage 1) and the same queue has to reach both. Visibility
    /// only, no behaviour change.
    let networkMonitorQueue = DispatchQueue(label: "utilix.monitors.network", qos: .utility)

    /// Runs a subprocess with a hard timeout. Delegates to the shared Core
    /// runner so future monitor services don't route through this store.
    /// Throws on launch failure or watchdog timeout (callers fall back).
    /// Returns stdout (runner drains before joining — no pipe deadlock).
    /// Internal for the same reason as `networkMonitorQueue`: the on-demand
    /// network probes live in NetworkDiagnostics.swift now.
    @discardableResult
    func runMonitorProcess(_ process: Process, timeout: TimeInterval = 20) throws -> Data {
        try MonitorProcess.run(process, timeout: timeout)
    }

    private func startRealTimeMonitoring() {
        // Each leg snapshots its enabled flag on the timer thread (main) and
        // skips when the utility is off, panes refresh on open regardless,
        // so disabled features cost zero subprocess spawns.
        // Battery monitoring - update every 30 seconds
        batteryMonitorTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            guard let self, self.isBatteryHealthEnabled else { return }
            self.batteryMonitorQueue.async { self.updateBatteryInfo() }
        }

        // Trash monitoring - update every 10 seconds
        trashMonitorTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            guard let self, self.isEmptyTrashEnabled else { return }
            self.trashMonitorQueue.async { self.updateTrashCount() }
        }

        // Network monitoring - the local IP refreshes every 15 seconds, but
        // the expensive parts of this leg are decoupled from that tick (audit
        // batch 4): the ping/DNS probe runs every 4th tick (60 s) and the
        // public-IP request every 10th (150 s), because a latency number, a DNS
        // server list and an ISP address do not need refreshing four times a
        // minute. Both still run immediately when they have never succeeded.
        networkMonitorTimer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            // Snapshot main-bound flag on the timer thread (main) to avoid
            // racing @Published state from the background queue.
            let includePublicIP = self.isPublicIPEnabled
            guard self.isNetworkMonitorEnabled || includePublicIP else { return }
            self.networkTickCount += 1
            let firstPublicIPFetch = self.publicIPFetchedAt == nil
            let probePing = self.isNetworkMonitorEnabled && self.networkTickCount % 4 == 0
            let fetchIP = includePublicIP && (self.networkTickCount % 10 == 0 || firstPublicIPFetch)
            self.networkMonitorQueue.async {
                self.updateNetworkInfo(includePublicIP: fetchIP)
                // Ping/DNS probe rides the same leg (C6): cheap subprocesses
                // with the shared watchdog, skipped when the pane is off.
                if probePing {
                    self.updatePingAndDNS()
                }
            }
        }

        // Calendar meetings - refresh every 5 minutes (cheap EventKit fetch,
        // gated like every other leg). External edits (Calendar.app) arrive
        // via EKEventStoreChanged → debounced refetch (Apple TN3153: refetch
        // on store change); observer torn down with the monitor timer.
        calendarMonitorTimer = Timer.scheduledTimer(withTimeInterval: 300.0, repeats: true) { [weak self] _ in
            guard let self, self.isCalendarEnabled else { return }
            self.refreshMeetings()
        }
        startCalendarStoreObserver()
        // Day-boundary freshness: countdowns/sections go stale at midnight
        // (a "Tomorrow" section becomes "Today"), after sleep (5-min tick
        // may have been missed), or on timezone travel. One-shot midnight
        // timer (re-armed per fire), wake + clock-change refetch. Teardown
        // with the monitor timer; monitors must never leak.
        scheduleCalendarMidnightRefresh()
        calendarWakeObserver = NotificationCenter.default.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isCalendarEnabled else { return }
            self.refreshMeetings()
        }
        calendarClockObserver = NotificationCenter.default.addObserver(
            forName: .NSSystemClockDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isCalendarEnabled else { return }
            self.refreshMeetings()
        }

        // Initial updates (off main so launch never beachballs on
        // system_profiler / osascript / ifconfig). Same per-leg queues.
        // The public-IP flag is read LOCALLY (init runs on the main thread;
        // the timer snapshots on main too) — never main.sync, which wedges
        // the leg inside a modal runloop.
        batteryMonitorQueue.async { [weak self] in self?.updateBatteryInfo() }
        trashMonitorQueue.async { [weak self] in self?.updateTrashCount() }
        networkMonitorQueue.async { [weak self] in
            guard let self else { return }
            self.updateNetworkInfo(includePublicIP: self.isPublicIPEnabled)
        }

        print("✅ Real-time monitoring started")
    }
    
    private func stopRealTimeMonitoring() {
        batteryMonitorTimer?.invalidate()
        batteryMonitorTimer = nil
        
        trashMonitorTimer?.invalidate()
        trashMonitorTimer = nil
        
        networkMonitorTimer?.invalidate()
        networkMonitorTimer = nil

        calendarMonitorTimer?.invalidate()
        calendarMonitorTimer = nil

        calendarMidnightTimer?.invalidate()
        calendarMidnightTimer = nil
        if let t = calendarWakeObserver { NotificationCenter.default.removeObserver(t) }
        calendarWakeObserver = nil
        if let t = calendarClockObserver { NotificationCenter.default.removeObserver(t) }
        calendarClockObserver = nil

        stopCalendarStoreObserver()

        print("🛑 Real-time monitoring stopped")
    }
    
    private func checkClipboard() {
        // Only monitor clipboard if the utility is enabled
        guard isClipboardHistoryEnabled else { return }
        let pasteboard = NSPasteboard.general
        let changeCount = pasteboard.changeCount
        // Timed pause: swallow copies but advance the baseline so unpausing
        // doesn't backfill everything copied while paused.
        if isClipboardPaused {
            lastClipboardChangeCount = changeCount
            if let content = pasteboard.string(forType: .string) {
                lastClipboardContent = content
            }
            return
        }
        // Privacy gate: password managers, concealed types, user-ignored apps.
        let types = pasteboard.types ?? []
        let frontID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if ClipboardIgnore.shouldIgnore(appID: frontID, types: types, ignoredApps: Set(clipboardIgnoredApps)) {
            lastClipboardChangeCount = changeCount
            if let content = pasteboard.string(forType: .string) {
                lastClipboardContent = content
            }
            return
        }
        // Universal Clipboard (Handoff from iPhone/iPad) when toggled off.
        if !clipboardRecordRemote, ClipboardIgnore.isRemoteClipboard(types: types) {
            lastClipboardChangeCount = changeCount
            if let content = pasteboard.string(forType: .string) {
                lastClipboardContent = content
            }
            return
        }
        guard changeCount != lastClipboardChangeCount else { return }
        lastClipboardChangeCount = changeCount
        // One-shot skip (menu-bar "Skip next"): swallow this copy, advance
        // baselines, auto-clear. Consumed on real change only, so arming it
        // with no intervening copy keeps it armed.
        if skipNextClipboardCapture {
            skipNextClipboardCapture = false
            if let content = pasteboard.string(forType: .string) {
                lastClipboardContent = content
            }
            return
        }
        // Daily expiry drip (launch sweep covers cold start; this covers
        // weeks-long uptimes with one cheap date compare per new copy).
        if Date().timeIntervalSince(lastExpirySweep) > 86400 {
            lastExpirySweep = Date()
            sweepExpiredClipboardItems()
        }

        // Snapshot pasteboard bytes on main (AppKit-touching reads), decode
        // + classify off-main: TIFF/PNG bytes + RTF parse used to run here,
        // freezing the palette on screenshot/office bursts. Snapshot is cheap
        // (changeCount already told us something is new); the queue decides.
        let snapshot = ClipboardSnapshot(
            files: clipboardCaptureFiles ? Self.clipboardFilePaths(pasteboard, types: types) : nil,
            tiff: clipboardCaptureImages ? pasteboard.data(forType: .tiff) : nil,
            png: clipboardCaptureImages ? pasteboard.data(forType: .png) : nil,
            rtf: clipboardCaptureRichText ? pasteboard.data(forType: .rtf) : nil,
            string: pasteboard.string(forType: .string),
            frontID: frontID,
            gif: types.contains { $0.rawValue.localizedCaseInsensitiveContains("gif") },
            changeCount: changeCount,
            ignorePatterns: ClipboardIgnore.CompiledPatterns(clipboardIgnorePatterns)
        )
        clipboardWorkQueue.async { [weak self] in
            self?.classifyClipboardSnapshot(snapshot)
        }
    }

    /// Main-thread pasteboard snapshot (cheap reads only, no decode/parse).
    /// Everything expensive happens in classifyClipboardSnapshot on the work
    /// queue. Plain struct (Sendable-safe by construction: Data/String only).
    private struct ClipboardSnapshot {
        var files: [URL]?
        var tiff: Data?
        var png: Data?
        var rtf: Data?
        var string: String?
        var frontID: String?
        /// True when a GIF flavor is on the board (animation lives there;
        /// on-the-fly compression must never flatten it to a still).
        var gif: Bool
        /// Pasteboard changeCount observed at poll time (main thread).
        /// The rewrite stands down unless the board still shows this count:
        /// a newer user copy in between must win over our shrink.
        var changeCount: Int
        var ignorePatterns: ClipboardIgnore.CompiledPatterns
    }

    /// Reads file URLs off the pasteboard with the .fileURL gate the old
    /// inline path used (never silently swallowed). Capped like before.
    private static func clipboardFilePaths(_ pasteboard: NSPasteboard,
                                           types: [NSPasteboard.PasteboardType]) -> [URL]? {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
              !urls.isEmpty, types.contains(.fileURL) else { return nil }
        return Array(urls.prefix(Self.maxClipboardFiles))
    }

    /// Off-main classification: same priority + fall-through as the old
    /// inline path (files → image → RTF → plain text; disabled types fall
    /// through, never swallowed). Only history mutation hops to main.
    private func classifyClipboardSnapshot(_ snapshot: ClipboardSnapshot) {
        // Rich capture priority (Raycast/Maccy parity): files → image →
        // RTF → plain text. Disabled types fall through to the next branch
        // (never silently swallowed), same order as the old inline path.
        if let urls = snapshot.files, !urls.isEmpty {
            let paths = urls.map(\.path)
            let joined = paths.joined(separator: "\n")
            DispatchQueue.main.async { [weak self] in
                self?.lastClipboardContent = joined
                self?.insertRichClipboardItem(ClipboardItem(text: joined, payload: .file,
                                                            sourceApp: snapshot.frontID))
            }
            return
        }
        if let tiff = snapshot.tiff, let image = NSImage(data: tiff) {
            // Decode here (off-main), not on the poll: the old code decoded
            // full TIFF bytes on main before hopping to the work queue.
            DispatchQueue.main.async { [weak self] in
                self?.lastClipboardContent = "image:\(tiff.count)"
            }
            addImageToHistory(image, sourceApp: snapshot.frontID)
            maybeCompressPasteboard(image: image, originalBytes: tiff.count,
                                    pointSize: image.size, animated: snapshot.gif,
                                    observedCount: snapshot.changeCount)
            return
        }
        if let png = snapshot.png, let image = NSImage(data: png) {
            DispatchQueue.main.async { [weak self] in
                self?.lastClipboardContent = "image:\(png.count)"
            }
            addImageToHistory(image, sourceApp: snapshot.frontID)
            maybeCompressPasteboard(image: image, originalBytes: png.count,
                                    pointSize: image.size, animated: snapshot.gif,
                                    observedCount: snapshot.changeCount)
            return
        }
        if let rtf = snapshot.rtf,
           let attr = NSAttributedString(rtf: rtf, documentAttributes: nil) {
            let plain = attr.string
            guard !plain.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                self?.lastClipboardContent = plain
            }
            addRTFToHistory(rtf: rtf, plain: plain, sourceApp: snapshot.frontID)
            return
        }
        guard let content = snapshot.string,
              content != lastClipboardContent,
              !content.isEmpty else { return }
        // Content patterns (user regexes, pre-compiled): swallow matches,
        // baseline on.
        if snapshot.ignorePatterns.matches(content) {
            DispatchQueue.main.async { [weak self] in
                self?.lastClipboardContent = content
            }
            return
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lastClipboardContent = content
            // Use the proper function that saves to UserDefaults
            self.addToClipboardHistory(content, sourceApp: snapshot.frontID)
            print("📋 Added item to clipboard history")
        }
    }

    /// Insert a prebuilt rich item (dedupe by payload+text, pins-first trim).
    /// Single-assignment: the whole insert+trim+sort lands in one
    /// @Published write (see trimmedToLimit).
    private func insertRichClipboardItem(_ item: ClipboardItem) {
        var next = clipboardHistory
        if let index = next.firstIndex(where: { $0.payload == item.payload && $0.text == item.text }) {
            next[index].lastUsed = Date()
        } else {
            next.insert(item, at: 0)
        }
        let (kept, orphaned, removed) = Self.trimmedToLimit(next, limit: clipboardHistoryLimit)
        if removed > 0 {
            print("📋 Memory limit reached: Removed \(removed) oldest clipboard items")
            removePayloadFiles(orphaned)
        }
        clipboardHistory = Self.sortedByRecency(kept)
        scheduleClipboardSave()
    }

    /// Downscale long edge to 1600px, PNG-encode (JPEG fallback), cap 5MB.
    /// Off-main pipeline: encode + atomic write happen on the clipboard
    /// queue; only the history mutation hops to main. Callers (1s poll,
    /// snippet-from-image) invoke from any thread.
    func addImageToHistory(_ image: NSImage, sourceApp: String?) {
        // Snapshot AppKit-touching state up front (size is read on the
        // caller's thread, historically main from the pasteboard poll).
        let snapshot = image
        clipboardWorkQueue.async { [weak self] in
            guard let self else { return }
            guard let payload = ClipboardImageCodec.encode(snapshot) else {
                print("📋 Skipped unencodable or oversized image")
                return
            }
            guard let name = ClipboardImageCodec.write(payload, to: self.clipboardPayloadsURL) else {
                print("📋 Image payload save failed")
                return
            }
            let summary = "Image \(payload.pixelWidth)×\(payload.pixelHeight)"
            let item = ClipboardItem(text: summary, payload: .image, fileRef: name, sourceApp: sourceApp)
            DispatchQueue.main.async { [weak self] in
                self?.insertRichClipboardItem(item)
            }
        }
    }

    // MARK: - On-the-fly image compression (opt-in pasteboard rewrite)
    //
    // When compressOnCopy is on, a pasted image bigger than the history
    // codec cap is downscaled IN PLACE so what pastes matches what history
    // stores. Same work queue as classification (never main), same codec,
    // same ignore gates (this only runs for snapshots that already passed
    // ClipboardIgnore). GIF flavors never touch this path (animation would
    // flatten to a still). Silent by design: no notification per paste, the
    // history row is the receipt. Loop-proof: baselines advance
    // synchronously with the rewrite on main, so the next poll sees our own
    // write as already recorded.

    /// Minimum source bytes before a rewrite is worth the churn.
    static let onTheFlyMinBytes = 200 * 1024

    /// Pure decision (unit-tested): animated never, small never, at-or-under
    /// the codec cap never (nothing to gain), everything else rewrites.
    static func shouldCompressOnCopy(originalBytes: Int, pointWidth: CGFloat,
                                     pointHeight: CGFloat, isAnimated: Bool) -> Bool {
        guard !isAnimated else { return false }
        guard originalBytes > onTheFlyMinBytes else { return false }
        guard max(pointWidth, pointHeight) > ClipboardImageCodec.maxLongEdge else { return false }
        return true
    }

    private func maybeCompressPasteboard(image: NSImage, originalBytes: Int,
                                         pointSize: NSSize, animated: Bool,
                                         observedCount: Int) {
        guard compressOnCopy else { return }
        guard Self.shouldCompressOnCopy(originalBytes: originalBytes,
                                        pointWidth: pointSize.width,
                                        pointHeight: pointSize.height,
                                        isAnimated: animated) else { return }
        // Runs on clipboardWorkQueue already (caller is classify, off-main).
        guard let payload = ClipboardImageCodec.encode(image),
              let shrunken = NSImage(data: payload.data) else { return }
        // No win (already at cap): leave the board alone.
        guard payload.data.count < originalBytes else { return }
        let marker = "image:\(payload.data.count)"
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let pb = NSPasteboard.general
            // A newer user copy landed while we shrank: it wins, we stand
            // down (its own pipeline handles it). Without this guard a
            // slow shrink could clobber a fresh copy.
            guard pb.changeCount == observedCount else { return }
            pb.clearContents()
            pb.writeObjects([shrunken])
            self.lastClipboardChangeCount = pb.changeCount
            self.lastClipboardContent = marker
        }
    }

    func addRTFToHistory(rtf: Data, plain: String, sourceApp: String?) {
        guard rtf.count <= Self.maxClipboardItemBytes else {
            print("📋 Skipped oversized RTF (\(rtf.count) bytes)")
            return
        }
        // Atomic write off-main (same clipboard queue as images): a large
        // RTF used to block the main thread on file I/O.
        let snapshot = rtf
        clipboardWorkQueue.async { [weak self] in
            guard let self else { return }
            let name = "rtf-\(UUID().uuidString.prefix(8)).rtf"
            do {
                try snapshot.write(to: self.clipboardPayloadsURL.appendingPathComponent(name), options: .atomic)
            } catch {
                print("📋 RTF payload save failed: \(error)")
                return
            }
            let item = ClipboardItem(text: plain, payload: .rtf, fileRef: name, sourceApp: sourceApp)
            DispatchQueue.main.async { [weak self] in
                self?.insertRichClipboardItem(item)
            }
        }
    }

    /// Restore a rich item to the pasteboard (images/files/RTF/text).
    func copyClipboardItem(_ item: ClipboardItem) {        let pb = NSPasteboard.general
        pb.clearContents()
        switch item.payload {
        case .text:
            pb.setString(item.text, forType: .string)
            lastClipboardContent = item.text
        case .file:
            let urls = item.filePaths.map { NSURL(fileURLWithPath: $0) }
            pb.writeObjects(urls)
            lastClipboardContent = item.text
        case .image:
            if let ref = item.fileRef,
               let data = try? Data(contentsOf: clipboardPayloadsURL.appendingPathComponent(ref)),
               let image = NSImage(data: data) {
                pb.writeObjects([image])
            } else {
                pb.setString(item.richSummary, forType: .string)
            }
            lastClipboardContent = "image:\(item.id.uuidString)"
        case .rtf:
            if let ref = item.fileRef,
               let data = try? Data(contentsOf: clipboardPayloadsURL.appendingPathComponent(ref)) {
                pb.setData(data, forType: .rtf)
                pb.setString(item.text, forType: .string)
            } else {
                pb.setString(item.text, forType: .string)
            }
            lastClipboardContent = item.text
        }
        lastClipboardChangeCount = pb.changeCount
        if clipboardHistory.firstIndex(where: { $0.id == item.id }) != nil {
            if let idx = clipboardHistory.firstIndex(where: { $0.id == item.id }) {
                clipboardHistory[idx].lastUsed = Date()
                sortClipboardByRecency()
                scheduleClipboardSave()
            }
        }
    }

    /// Paste item as plain text (RTF/HTML stripped; images/files paste a
    /// summary line so the action never silently no-ops). The result
    /// tells the caller whether to hide (pasting / copied on purpose)
    /// or stay open showing pasteNotice (blocked).
    @discardableResult
    func pasteClipboardItemAsPlain(_ item: ClipboardItem,
                                   copyOnly: Bool = false) -> PastePickResult {
        let plain: String
        switch item.payload {
        case .text, .rtf: plain = item.text
        case .image: plain = item.richSummary
        case .file: plain = item.filePaths.joined(separator: "\n")
        }
        copyToClipboard(plain, addToHistory: false)
        return beginPasteBack(copyOnly: copyOnly)
    }

    /// Edit a text/rtf item's plain text in place (256KB guard, history saved).
    /// Returns false when unknown id, blank, oversize, or non-text payload.
    @discardableResult
    func editClipboardItem(id: UUID, newText: String) -> Bool {
        guard let idx = clipboardHistory.firstIndex(where: { $0.id == id }) else { return false }
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= Self.maxClipboardItemBytes else { return false }
        guard clipboardHistory[idx].payload == .text || clipboardHistory[idx].payload == .rtf else { return false }
        clipboardHistory[idx].text = trimmed
        clipboardHistory[idx].lastUsed = Date()
        sortClipboardByRecency()
        scheduleClipboardSave()
        return true
    }

    /// Merge-append (Alfred Cmd+C+C pattern): appends `text` to the item's
    /// text with a blank-line separator. Returns false when unknown id,
    /// blank input, oversize join, or non-text payload.
    @discardableResult
    func appendToClipboardItem(id: UUID, text: String) -> Bool {
        guard let idx = clipboardHistory.firstIndex(where: { $0.id == id }) else { return false }
        guard clipboardHistory[idx].payload == .text || clipboardHistory[idx].payload == .rtf else { return false }
        guard let joined = ClipAppend.join(
            existing: clipboardHistory[idx].text, new: text, cap: Self.maxClipboardItemBytes) else {
            return false
        }
        clipboardHistory[idx].text = joined
        clipboardHistory[idx].lastUsed = Date()
        sortClipboardByRecency()
        scheduleClipboardSave()
        return true
    }

    /// One-key clip -> permanent snippet (Alfred Cmd+S pattern). Returns
    /// false for non-text payloads, blank, oversize, or a full library.
    @discardableResult
    func saveClipboardItemAsSnippet(id: UUID) -> Bool {
        guard let item = clipboardHistory.first(where: { $0.id == id }) else { return false }
        guard item.payload == .text || item.payload == .rtf else { return false }
        let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return sendToSnippet(trimmed)
    }

    /// Paste a transform variant of the item (upper/JSON-pretty/…). When
    /// the transform does not apply, nothing is copied or pasted and the
    /// caller stays open showing pasteNotice (never pastes garbage).
    @discardableResult
    func pasteClipboardItemTransformed(_ item: ClipboardItem, transform: ClipTransform,
                                       copyOnly: Bool = false) -> PastePickResult {
        guard item.payload == .text || item.payload == .rtf,
              let out = transform.apply(item.text) else {
            pasteNoticeKind = .other
            pasteNoticeAction = nil
            pasteNotice = "That transform does not apply to this item, "
                + "so nothing was copied or pasted."
            return .blockedNotice
        }
        copyToClipboard(out, addToHistory: false)
        return beginPasteBack(copyOnly: copyOnly)
    }

    func resetPasteSequence() {
        pasteQueue.reset()
        pasteQueue.lastCount = clipboardHistory.count
    }

    /// Next item for sequential paste (most-recent-first, 30s window).
    /// Resets when expired or history changes length. Rules in SequentialQueue.
    func nextSequentialPasteItem() -> ClipboardItem? {
        guard let position = pasteQueue.next(count: clipboardHistory.count) else { return nil }
        return clipboardHistory[position]
    }

    /// Non-consuming peek for honest disabled state: the footer disables
    /// "Paste next" only when the queue is truly exhausted, not merely when
    /// history is non-empty (a spent queue on a full history used to no-op
    /// silently). Reads a copy so the cursor never advances.
    /// `sequentialPasteReadout` uses the same probe, so the label and the
    /// enabled state cannot disagree.
    func hasSequentialPasteItem(now: Date = Date()) -> Bool {
        var probe = pasteQueue
        guard let position = probe.next(count: clipboardHistory.count, now: now) else { return false }
        return clipboardHistory.indices.contains(position)
    }

    /// Send-to bus v1: append plain text to Temp Note / create text snippet.
    /// Returns false when payload is rich without sendable text.
    @discardableResult
    func sendToTempNote(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let combined = tempNoteContent.isEmpty ? trimmed : tempNoteContent + "\n" + trimmed
        guard combined.utf8.count <= Self.maxTempNoteBytes else { return false }
        tempNoteContent = combined
        return true
    }

    @discardableResult
    func sendToSnippet(_ text: String, title: String? = nil) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let autoTitle = title ?? String(trimmed.prefix(20))
        return addSnippet(title: autoTitle, content: trimmed)
    }

    @discardableResult
    func sendClipboardItem(_ item: ClipboardItem, to target: SendTarget) -> Bool {
        guard target.accepts(item.payload) else { return false }
        let source = OutputSource(utilityID: "clipboard", label: "Clipboard", itemID: item.id.uuidString)
        return routeOutput(item.text, to: target, source: source)
    }

    /// Send-to bus v2: routes plain text to any SendTarget, records a
    /// receipt for back-link UI. Validated by OutputRouter (blank/oversize/
    /// unknown rejected with false; callers surface the reason via
    /// OutputRouter.rejectionReason when they need the message).
    /// Draft targets (autoType/translate/devTools) write the shared drafts
    /// the panes consume on open (see autoTypeDraftText etc.); callers that
    /// show a pane MUST navigate there (openPalette utility deep-link),
    /// otherwise the receipt lies about a delivery the user never sees.
    @discardableResult
    func routeOutput(_ text: String, to target: SendTarget, source: OutputSource) -> Bool {
        let known = SendTarget.allCases.map(\.rawValue)
        guard OutputRouter.rejectionReason(text: text, targetID: target.rawValue, knownTargets: known) == nil else {
            return false
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ok: Bool
        switch target {
        case .tempNote: ok = sendToTempNote(trimmed)
        case .snippet: ok = sendToSnippet(trimmed)
        case .autoType:
            guard trimmed.utf8.count <= Self.maxClipboardItemBytes else { return false }
            autoTypeDraftText = trimmed
            ok = true
        case .translate:
            guard trimmed.utf8.count <= Self.maxClipboardItemBytes else { return false }
            translateDraftText = trimmed
            ok = true
        case .devTools:
            guard trimmed.utf8.count <= Self.maxClipboardItemBytes else { return false }
            devToolsDraftText = trimmed
            ok = true
        }
        if ok {
            lastSendReceipt = OutputRouter.receipt(
                source: source, targetID: target.rawValue, targetLabel: target.displayName)
        }
        return ok
    }

    /// Pause recording for `minutes` (session-only). Copies during pause
    /// update the baseline but are never stored.
    func pauseClipboardHistory(minutes: Int) {
        clipboardPauseUntil = Date().addingTimeInterval(TimeInterval(minutes * 60))
        scheduleClipboardPauseExpiry()
    }

    /// Readout for the sequential-paste button: where the queue is, or nil when
    /// it is spent. "Paste next (3 of 12)" tells the user the queue exists and
    /// how far in they are (audit C7).
    func sequentialPasteReadout() -> String? {
        // Probe copy: `next` advances the cursor, and a label must never move it.
        var probe = pasteQueue
        guard let position = probe.next(count: clipboardHistory.count),
              clipboardHistory.indices.contains(position) else { return nil }
        return "Paste next (\(position + 1) of \(clipboardHistory.count))"
    }

    func resumeClipboardHistory() {
        clipboardPauseUntil = nil
        clipboardPauseExpiryTimer?.invalidate()
        clipboardPauseExpiryTimer = nil
    }

    /// Fires exactly when the pause ends and clears the deadline, so
    /// `isClipboardPaused` and every banner that reads it flip together
    /// instead of the deadline quietly expiring under a "Paused" label
    /// (audit C3: the state was evaluated at read time with nothing to
    /// republish it).
    private func scheduleClipboardPauseExpiry() {
        clipboardPauseExpiryTimer?.invalidate()
        guard let until = clipboardPauseUntil else { return }
        let timer = Timer(timeInterval: max(0.5, until.timeIntervalSinceNow),
                          repeats: false) { [weak self] _ in
            guard let self else { return }
            self.clipboardPauseExpiryTimer = nil
            if let deadline = self.clipboardPauseUntil, deadline <= Date() {
                self.clipboardPauseUntil = nil
                print("⏸️ Clipboard pause ended, recording resumed")
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        clipboardPauseExpiryTimer = timer
    }

    func setClipboardIgnoredApps(_ ids: [String]) {
        clipboardIgnoredApps = ids
        saveUtilitySettings()
    }

    /// Content-pattern list (validated by caller via ClipboardIgnore).
    func setClipboardIgnorePatterns(_ patterns: [String]) {
        clipboardIgnorePatterns = patterns
        saveUtilitySettings()
    }

    /// Removes unpinned items older than `clipboardRetainDays` (0 = forever).
    /// Payload files of evicted items are deleted off-main. Runs on init +
    /// daily. Tombstone-aware (see trimClipboardToLimit): expiry racing an
    /// Undo banner must not reap restorable bytes.
    func sweepExpiredClipboardItems(now: Date = Date()) {
        guard clipboardRetainDays > 0 else { return }
        let cutoff = now.addingTimeInterval(TimeInterval(-clipboardRetainDays * 24 * 3600))
        let expired = clipboardHistory.filter { !$0.isPinned && $0.createdAt < cutoff }
        guard !expired.isEmpty else { return }
        let ids = Set(expired.map(\.id))
        clipboardHistory.removeAll { ids.contains($0.id) }
        removePayloadFiles(Set(expired.compactMap(\.fileRef)))
        scheduleClipboardSave()
        print("📋 Expired \(expired.count) clipboard items older than \(clipboardRetainDays)d")
    }

    func setClipboardRetainDays(_ days: Int) {
        clipboardRetainDays = min(max(days, 0), 365)
        sweepExpiredClipboardItems()
        saveUtilitySettings()
    }

    /// Capture-scope toggles (Settings switches). Persisted immediately.
    func setClipboardCapture(images: Bool? = nil, files: Bool? = nil, richText: Bool? = nil, clearOnLock: Bool? = nil, recordRemote: Bool? = nil, compressOnCopy: Bool? = nil) {
        if let images { clipboardCaptureImages = images }
        if let files { clipboardCaptureFiles = files }
        if let richText { clipboardCaptureRichText = richText }
        if let clearOnLock { clipboardClearOnLock = clearOnLock }
        if let recordRemote { clipboardRecordRemote = recordRemote }
        if let compressOnCopy { self.compressOnCopy = compressOnCopy }
        saveUtilitySettings()
    }

    /// Menu-bar live title toggle (Settings switch). Persisted immediately.
    func setMenuBarLiveTitle(_ enabled: Bool) {
        menuBarLiveTitle = enabled
        saveUtilitySettings()
    }

    /// System Spotlight index (commands + snippet TITLES only, S7: bodies
    /// used to leak the first 80 chars of every snippet into the OS index,
    /// outside the sandbox and past in-app resets). Best-effort: failures
    /// never surface. Called on launch, snippet CRUD, and toggles, never
    /// per keystroke.
    func refreshSpotlightIndex() {
        let cmds = UtilitySection.displayOrder
            .filter { isUtilityEnabled($0) }
            .map { section in
                SpotlightIndex.Entry(
                    identifier: "cmd:" + section.paletteUtilityID,
                    title: section.displayName,
                    subtitle: "Utilix utility",
                    keywords: section.searchKeywords.components(separatedBy: " ")
                )
            }
        let snips = snippets.prefix(50).map { snip in
            SpotlightIndex.Entry(
                identifier: "snip:" + snip.id.uuidString,
                title: snip.title,
                // S7: title only, bodies stay inside the app sandbox.
                subtitle: "Utilix snippet",
                keywords: []
            )
        }
        SpotlightIndex.refresh(commands: cmds, snippets: Array(snips))
    }
    
    func copyToClipboard(_ text: String, addToHistory: Bool = true) {
        // Respect the master switch: direct copies must not repopulate
        // history while the utility is off (monitor already guards).
        let shouldStore = addToHistory && isClipboardHistoryEnabled && !isClipboardPaused
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        // Sync the monitor baseline: without this the 1s checkClipboard tick
        // sees our own write as "new" and re-adds it (timestamp churn +
        // redundant disk saves on every copy).
        lastClipboardContent = text
        lastClipboardChangeCount = pasteboard.changeCount

        // Transient copies (emoji pick, color hex, dev-tool result preview)
        // should reach the pasteboard without spamming history. Default true
        // preserves historic behavior for explicit user copies.
        if shouldStore {
            // Automatically add to clipboard history for tracking
            addToClipboardHistory(text)
        }
        
        print("Copied text to clipboard")
    }
    
    // Enhanced copy and paste for different snippet types
    func copySnippetToClipboard(_ snippet: Snippet) {
        writeSnippetToPasteboard(content: snippet.content, type: snippet.type,
                                 historyText: snippet.displayContent)
    }

    /// Writes snippet content to the pasteboard, sniffing RTF/HTML/URL
    /// shape for text. Shared by plain copy and by picks, which pass
    /// token-resolved content so {date}/{clipboard}/{cursor} never land
    /// literally in the target app.
    private func writeSnippetToPasteboard(content: String, type: SnippetType,
                                          historyText: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        switch type {
        case .text:
            // Handle all text content (rich text, URLs, links, everything)
            // Try to handle as rich text first if it looks like RTF data
            if content.hasPrefix("{\\rtf") || content.contains("\\rtf1") {
                if let rtfData = content.data(using: .utf8) {
                    pasteboard.setData(rtfData, forType: .rtf)
                    // Also set plain text fallback
                    if let attributedString = NSAttributedString(rtf: rtfData, documentAttributes: nil) {
                        pasteboard.setString(attributedString.string, forType: .string)
                    }
                } else {
                    pasteboard.setString(content, forType: .string)
                }
            } else if content.contains("<html>") || content.contains("<HTML>") {
                // Handle HTML content
                pasteboard.setString(content, forType: .html)
                pasteboard.setString(content, forType: .string)
            } else if content.contains("http://") || content.contains("https://") {
                // Handle URLs
                pasteboard.setString(content, forType: .string)
                // Also set as URL if it's a single URL
                let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
                if URL(string: trimmedContent) != nil {
                    pasteboard.setString(trimmedContent, forType: .URL)
                }
            } else {
                // Handle as plain text (supports bold, italic, everything)
                pasteboard.setString(content, forType: .string)
            }

        case .image:
            // Handle image content
            if let imageData = Data(base64Encoded: content),
               let image = NSImage(data: imageData) {
                pasteboard.writeObjects([image])
            }
        }

        // Text snippets go to history; image snippets must NOT write their
        // placeholder into history (non-pasteable noise that polluted the
        // list, audit P0). Images are pasteboard-only for now until
        // clipboard gains rich types.
        if type == .text {
            addToClipboardHistory(historyText)
        }

        // S7: same baseline sync as copyToClipboard, without it the 1s tick
        // re-ingested our own snippet write as a new copy.
        lastClipboardContent = pasteboard.string(forType: .string) ?? historyText
        lastClipboardChangeCount = pasteboard.changeCount

        print("Copied \(type.displayName) snippet to clipboard")
    }

    private func createTemporaryFile(data: Data, fileName: String) -> URL {
        let tempDir = FileManager.default.temporaryDirectory
        let tempFile = tempDir.appendingPathComponent(fileName)
        
        do {
            try data.write(to: tempFile)
            return tempFile
        } catch {
            print("❌ Failed to create temporary file: \(error)")
            return tempDir.appendingPathComponent("temp_file")
        }
    }
    
    // MARK: - Pick = paste back (clipboard, snippets, plain text)
    //
    // One sequence for every pick, from the palette and the menu-bar
    // dropdown alike: the caller writes the pasteboard first (rich
    // payloads stay rich, nothing is rewritten as plain text behind the
    // user's back), then beginPasteBack decides. Pasting means the
    // caller hides its UI immediately and the engine posts Cmd+V once
    // the target app is frontmost. Blocked means the caller stays open
    // showing pasteNotice. Option picks copy only.

    /// Clipboard pick: restore the item (text/RTF/image/files) to the
    /// pasteboard, then paste it into the app the user came from.
    @discardableResult
    func pasteClipboardPick(_ item: ClipboardItem,
                            copyOnly: Bool = false) -> PastePickResult {
        copyClipboardItem(item)
        return beginPasteBack(copyOnly: copyOnly)
    }

    /// Snippet pick: resolve tokens exactly like typed expansion does
    /// ({date}, {clipboard} read before we overwrite the pasteboard,
    /// {cursor} becomes a caret walk-back after the paste), write the
    /// result, then paste. This is pasteboard + Cmd+V, not the typing
    /// engine: expandSnippet refuses a zero backspace count by design.
    @discardableResult
    func pasteSnippetPick(_ snippet: Snippet,
                          copyOnly: Bool = false) -> PastePickResult {
        guard snippet.type == .text else {
            copySnippetToClipboard(snippet)
            return beginPasteBack(copyOnly: copyOnly)
        }
        let resolved = SnippetPickText.resolve(
            content: snippet.content,
            clipboardText: NSPasteboard.general.string(forType: .string))
        writeSnippetToPasteboard(content: resolved.text, type: .text,
                                 historyText: resolved.text)
        return beginPasteBack(copyOnly: copyOnly,
                              cursorBackCount: resolved.cursorBackCount)
    }

    /// Plain-text pick (emoji, translate result): write, then paste.
    @discardableResult
    func pastePlainTextPick(_ text: String, copyOnly: Bool = false,
                            addToHistory: Bool = false) -> PastePickResult {
        copyToClipboard(text, addToHistory: addToHistory)
        return beginPasteBack(copyOnly: copyOnly)
    }

    /// The shared decision + engine start. The pasteboard must already
    /// hold the pick when this runs, so every refusal still leaves the
    /// item ready for a manual Cmd+V.
    @discardableResult
    func beginPasteBack(copyOnly: Bool,
                        cursorBackCount: Int = 0) -> PastePickResult {
        if copyOnly {
            clearPasteNotice()
            return .copiedOnly
        }
        let target = resolvePasteTarget()
        switch PasteBack.decide(
            hasTarget: target != nil,
            postEventAccess: CGPreflightPostEventAccess(),
            secureInput: IsSecureEventInputEnabled()) {
        case .paste:
            guard let target else { return .copiedOnly }
            clearPasteNotice()
            pasteBackEngine.start(target: target,
                                  cursorBackCount: cursorBackCount) { [weak self] notice in
                self?.showPasteNotice(notice)
                AppNotifications.send(title: "Copied, not pasted",
                                      body: notice.text, sound: false,
                                      category: .permissions)
            }
            return .pasting
        case .noTarget:
            // Utilix itself was frontmost and nothing was captured:
            // copy mode. The caller hides like a normal copy.
            clearPasteNotice()
            return .copiedOnly
        case .secureInput:
            let holder = PasteBack.secureInputHolderName()
            let shown = showPasteNotice(PasteNoticeContent(
                text: "Copied. Secure Input is on"
                    + (holder.map { " in \($0)" } ?? "") + ". Press Cmd+V.",
                kind: .secureInput, action: nil))
            return shown ? .blockedNotice : .copiedOnly
        case .permissionMissing:
            // Live reads, never cached: PostEvent gates the post, AX
            // trust tells us whether this is a missing grant or the
            // frozen-verdict restart case, and the bundle path tells us
            // if this is a test copy that must not be granted anything.
            let notice = PasteBack.permissionNotice(
                axTrusted: AccessibilityPermission.isTrusted(),
                bundlePath: Bundle.main.bundlePath)
            if notice.kind != .testCopy, !didRequestPostEventAccess {
                didRequestPostEventAccess = true
                _ = CGRequestPostEventAccess()
            }
            return showPasteNotice(notice) ? .blockedNotice : .copiedOnly
        }
    }

    /// The app a pick pastes into: the frontmost app when that is a real
    /// other app (palette path, focus never left it), otherwise the app
    /// captured before the popover/palette opened (popover path).
    private func resolvePasteTarget() -> NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication
        guard let targetID = PasteBack.targetID(
            frontmostID: front?.bundleIdentifier,
            ownID: Bundle.main.bundleIdentifier,
            capturedID: autoTypingManager.pasteTargetBundleID)
        else { return nil }
        if front?.bundleIdentifier == targetID {
            return front
        }
        if let pid = autoTypingManager.pasteTargetPID,
           let captured = NSRunningApplication(processIdentifier: pid),
           !captured.isTerminated,
           captured.bundleIdentifier == targetID {
            return captured
        }
        return NSRunningApplication
            .runningApplications(withBundleIdentifier: targetID)
            .first(where: { !$0.isTerminated })
    }

    // Enhanced method to add content to clipboard history (like native macOS clipboard)
    func addToClipboardHistory(_ text: String, sourceApp: String? = nil) {
        // Single-item byte cap: a 100MB log copy used to explode
        // clipboard_history.json, stall debounced saves, and OOM relaunch.
        // Skipped loudly instead of stored truncated (a truncated paste
        // would silently corrupt the user's data).
        guard text.utf8.count <= Self.maxClipboardItemBytes else {
            print("📋 Skipped oversized clipboard item (\(text.utf8.count) bytes > \(Self.maxClipboardItemBytes))")
            return
        }
        let now = Date()
        var next = clipboardHistory
        if let index = next.firstIndex(where: { $0.payload == .text && $0.text == text }) {
            next[index].text = text
            next[index].lastUsed = now
            if let sourceApp { next[index].sourceApp = sourceApp }
        } else {
            next.insert(ClipboardItem(text: text, lastUsed: now, sourceApp: sourceApp), at: 0)
        }

        // Keep only the last N items (limit is user-set). Pinned items survive
        // trimming and are re-appended so a pin is never silently lost, but
        // the cap still holds: unpinned fill only what's left after pins, so
        // 50 pins on a 100-limit yields 50 pins + 50 recent, never 150.
        // Single-assignment below: insert + trim + sort land in one
        // @Published write (see trimmedToLimit).
        let (kept, orphaned, removed) = Self.trimmedToLimit(next, limit: clipboardHistoryLimit)
        if removed > 0 {
            print("📋 Memory limit reached: Removed \(removed) oldest clipboard items")
            removePayloadFiles(orphaned)
        }
        clipboardHistory = Self.sortedByRecency(kept)
        scheduleClipboardSave()
    }

    /// Pure trim core: pins survive, unpinned fill the remainder, evicted
    /// fileRefs + removed count reported for the caller to sweep/log.
    /// No observation, no I/O — callers assign once and sweep after, so a
    /// copy costs exactly one @Published write (insert + trim + sort used
    /// to invalidate up to three times per copy, rebuilding the palette
    /// list each time).
    nonisolated static func trimmedToLimit(_ history: [ClipboardItem], limit: Int) -> (kept: [ClipboardItem], evictedRefs: Set<String>, removed: Int) {
        guard history.count > limit else { return (history, [], 0) }
        let pinned = history.filter { $0.isPinned }
        let unpinned = history.filter { !$0.isPinned }
        let unpinnedKept = Array(unpinned.prefix(max(0, limit - pinned.count)))
        let keptIDs = Set((pinned + unpinnedKept).map(\.id))
        let evicted = history.filter { !keptIDs.contains($0.id) }
        return (pinned + unpinnedKept, Set(evicted.compactMap(\.fileRef)), history.count - limit)
    }

    /// Pure recency sort: pins first, then lastUsed desc. No observation.
    nonisolated static func sortedByRecency(_ history: [ClipboardItem]) -> [ClipboardItem] {
        history.sorted {
            if $0.isPinned != $1.isPinned { return $0.isPinned }
            return $0.lastUsed > $1.lastUsed
        }
    }

    /// Shared trim (text + rich inserts). Evicted payload files are removed
    /// off-main so trimming never orphans bytes under clipboard_payloads/
    /// and never blocks the UI on file I/O. Tombstoned refs (deleted but
    /// Undo-live, see registerUndoDelete) are SKIPPED: their bytes still
    /// belong to a restorable entry.
    private func trimClipboardToLimit() {
        let (kept, orphaned, removed) = Self.trimmedToLimit(clipboardHistory, limit: clipboardHistoryLimit)
        guard removed > 0 else { return }
        clipboardHistory = kept
        removePayloadFiles(orphaned)
        print("📋 Memory limit reached: Removed \(removed) oldest clipboard items")
    }

    /// Pinned items first, then everything else most-recently-used first.
    private func sortClipboardByRecency() {
        clipboardHistory = Self.sortedByRecency(clipboardHistory)
    }

    /// Pin or unpin an item. Pinned items stay on top and survive trimming.
    func togglePin(_ item: ClipboardItem) {
        guard let index = clipboardHistory.firstIndex(where: { $0.id == item.id }) else { return }
        clipboardHistory[index].isPinned.toggle()
        clipboardHistory[index].lastUsed = Date()
        sortClipboardByRecency()
        scheduleClipboardSave()
    }
    
    func clearClipboardHistory() {
        clipboardHistory.removeAll()
        // Join stale writes before the wipe, not after: the wipe must be
        // the LAST write. (Async fire-and-forget here used to let a queued
        // stale snapshot land after the clear and resurrect entries.)
        persistencePipeline.cancel(key: PersistKey.clipboard)
        persistencePipeline.drain()
        sweepClipboardPayloadOrphans(referenced: [])
        memoryManager.clearClipboardHistory()
    }

    /// Payload bytes live under Application Support/clipboard_payloads/.
    /// JSON stores only the filename (never base64) so history stays small.
    var clipboardPayloadsURL: URL {
        let url = memoryManager.appSupportURL.appendingPathComponent("clipboard_payloads")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Delete payload files no longer referenced by any history item.
    /// Off-main by contract: callers hop here with a snapshot. Safe to call
    /// after deletes/trims/loads. Tombstone-aware: the tombstoned refs of a
    /// live Undo banner are unioned back into `referenced`, so the sweep
    /// can never reap restorable bytes even when the caller snapshotted
    /// before the delete (the expiry path passes post-delete live refs).
    func sweepClipboardPayloadOrphans(referenced: Set<String>? = nil) {
        // Snapshot refs on the caller's thread (usually main @Published
        // state), then do file I/O on the work queue. A nil snapshot means
        // "read live" (legacy callers already off-main, e.g. clear path).
        var refs = referenced ?? Set(clipboardHistory.compactMap(\.fileRef))
        refs.formUnion(payloadTombstones)
        let final = refs
        clipboardWorkQueue.async { [weak self] in
            guard let self else { return }
            self.persistence.sweepClipboardPayloads(referenced: final)
        }
    }

    /// Preferred delete: stable across duplicate texts (Phase B).
    /// The payload file is TOMBSTONED, not deleted: Undo within 5s restores
    /// the entry with its bytes intact; expiry sweeps it (see
    /// registerUndoDelete). The old code deleted the file immediately, so
    /// Undo restored a dead entry (placeholder / failed paste).
    func deleteClipboardItem(id: UUID) {
        guard let index = clipboardHistory.firstIndex(where: { $0.id == id }) else { return }
        let item = clipboardHistory[index]
        clipboardHistory.remove(at: index)
        scheduleClipboardSave()
        print("📋 Deleted item from clipboard history")
        let ref: Set<String> = item.fileRef.map { [$0] } ?? []
        registerUndoDelete(label: "Clip deleted", restore: { [weak self] in
            guard let self else { return }
            self.clipboardHistory.insert(item, at: min(index, self.clipboardHistory.count))
            self.scheduleClipboardSave()
        }, preservePayloadRefs: ref)
    }
    
    func deleteClipboardItem(_ text: String) {
        // Legacy text-keyed entry: remove the FIRST match only (the old
        // removeAll wiped every duplicate but undo restored one, P0).
        // New code should call deleteClipboardItem(id:).
        guard let index = clipboardHistory.firstIndex(where: { $0.text == text }) else { return }
        deleteClipboardItem(id: clipboardHistory[index].id)
    }

    /// Change how many clipboard entries are kept, trimming older items if the
    /// user lowers the limit.
    func setClipboardHistoryLimit(_ limit: Int) {
        let clamped = min(max(limit, 5), 500)
        guard clamped != clipboardHistoryLimit else { return }
        clipboardHistoryLimit = clamped
        if clipboardHistory.count > clamped {
            // Pin-aware like trimClipboardToLimit (prefix used to drop pins
            // and orphan payload files). Deletes hop to the work queue.
            let pinned = clipboardHistory.filter { $0.isPinned }
            let unpinned = clipboardHistory.filter { !$0.isPinned }
            let unpinnedKept = Array(unpinned.prefix(max(0, clamped - pinned.count)))
            let keptIDs = Set((pinned + unpinnedKept).map(\.id))
            let evicted = clipboardHistory.filter { !keptIDs.contains($0.id) }
            clipboardHistory = pinned + unpinnedKept
            // Tombstone-aware (see trimClipboardToLimit): a limit change
            // racing an Undo banner must not reap restorable bytes.
            removePayloadFiles(Set(evicted.compactMap(\.fileRef)))
            scheduleClipboardSave()
        }
        saveUtilitySettings()
    }
    
    func saveClipboardHistory() {
        // Quit/terminate path: cancel the debounced write, join the running
        // one, and persist now so no recent copy is lost to a stale write.
        persistencePipeline.cancel(key: PersistKey.clipboard)
        persistencePipeline.drain()
        memoryManager.saveClipboardHistory(clipboardHistory)
    }
    
    // MARK: - Enhanced Snippets Management
    func addSnippet(title: String, content: String) -> Bool {
        return addSnippet(title: title, type: .text, content: content)
    }
    
    func addSnippet(title: String, content: String, abbreviation: String?) -> Bool {
        return addSnippet(title: title, type: .text, content: content, abbreviation: abbreviation)
    }
    
    func addSnippet(title: String, type: SnippetType, content: String, abbreviation: String? = nil, metadata: SnippetMetadata = SnippetMetadata()) -> Bool {
        // Same bar as updateSnippet: trimmed, non-blank title and content,
        // plus unambiguous abbreviations. Pure + unit-tested.
        guard Snippet.isValidNew(title: title, content: content,
                                 abbreviation: abbreviation, against: snippets) else {
            return false
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        // Check if we've reached the maximum number of snippets
        if snippets.count >= MAX_SNIPPETS {
            print("📝 Snippet limit reached: Cannot add more than \(MAX_SNIPPETS) snippets")
            return false
        }

        let snippet = Snippet(title: cleanTitle, type: type, content: cleanContent, abbreviation: abbreviation, metadata: metadata)
        snippets.append(snippet)
        // The @Published property will automatically call saveSnippetsToAppStorage() via didSet
        // (S8: title is user content, count only.)
        print("📝 Added \(type.displayName) snippet (Total: \(snippets.count)/\(MAX_SNIPPETS))")
        return true
    }
    
    // Enhanced snippet creation from clipboard
    func addSnippetFromClipboard(title: String) -> Bool {
        let pasteboard = NSPasteboard.general
        
        // Check for different content types in order of preference
        if let image = pasteboard.readObjects(forClasses: [NSImage.self], options: nil)?.first as? NSImage {
            // Handle image
            if let tiffData = image.tiffRepresentation,
               let bitmapRep = NSBitmapImageRep(data: tiffData),
               let pngData = bitmapRep.representation(using: .png, properties: [:]) {
                let base64Content = pngData.base64EncodedString()
                let metadata = SnippetMetadata(
                    fileName: "clipboard_image.png",
                    fileSize: formatFileSize(pngData.count),
                    mimeType: "image/png"
                )
                return addSnippet(title: title, type: .image, content: base64Content, metadata: metadata)
            }
        } else if let richTextData = pasteboard.data(forType: .rtf) {
            // Handle rich text - convert to RTF string and store as text
            if let rtfString = String(data: richTextData, encoding: .utf8) {
                return addSnippet(title: title, type: .text, content: rtfString)
            } else {
                // Fallback to plain text representation
                if let attributedString = NSAttributedString(rtf: richTextData, documentAttributes: nil) {
                    return addSnippet(title: title, type: .text, content: attributedString.string)
                }
            }
        } else if let htmlString = pasteboard.string(forType: .html) {
            // Handle HTML content as text
            return addSnippet(title: title, type: .text, content: htmlString)
        } else if let plainText = pasteboard.string(forType: .string) {
            // Handle plain text (includes URLs, everything)
            return addSnippet(title: title, type: .text, content: plainText)
        }
        
        print("❌ No supported content found in clipboard")
        return false
    }
    

    
    // Enhanced snippet creation from image
    func addSnippetFromImage(image: NSImage, title: String) -> Bool {
        if let tiffData = image.tiffRepresentation,
           let bitmapRep = NSBitmapImageRep(data: tiffData),
           let pngData = bitmapRep.representation(using: .png, properties: [:]) {
            let base64Content = pngData.base64EncodedString()
            let metadata = SnippetMetadata(
                fileName: "\(title).png",
                fileSize: formatFileSize(pngData.count),
                mimeType: "image/png"
            )
            return addSnippet(title: title, type: .image, content: base64Content, metadata: metadata)
        }
        print("❌ Failed to convert image to PNG")
        return false
    }
    
    // MARK: - AppStorage Functions
    private func saveSnippetsToAppStorage() {
        memoryManager.saveSnippets(snippets)
        print("📋 Saved \(snippets.count) snippets to Application Support")
    }
    
    private func loadSnippetsFromAppStorage() {
        isLoadingData = true
        let loadedSnippets = memoryManager.loadSnippets()
        applyLoadedSnippets(loadedSnippets)
        isLoadingData = false
    }

    /// Main-thread apply half of the snippet load (decode happens on the
    /// launch loader queue). Same caps + logs as the old sync path.
    /// IMPORTANT: no truncation re-save here. prefix() only bounds the
    /// in-memory list; persisting the truncated list would permanently
    /// delete entries from a legacy over-limit file on next launch. If the
    /// user then ADDS an entry, didSet saves the (bounded) live list — that
    /// is an explicit user mutation, not a silent launch trim.
    private func applyLoadedSnippets(_ loadedSnippets: [Snippet]) {
        snippets = Array(loadedSnippets.prefix(MAX_SNIPPETS))
        if loadedSnippets.count > MAX_SNIPPETS {
            print("📝 Snippet limit enforced in memory: showing \(MAX_SNIPPETS) out of \(loadedSnippets.count) snippets (disk untouched until you edit)")
        }
        print("📋 Loaded \(snippets.count) snippets from Application Support")
    }
    
    // Helper functions
    private func formatFileSize(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }
    
    private func getMimeType(for url: URL) -> String {
        let pathExtension = url.pathExtension.lowercased()
        switch pathExtension {
        case "pdf": return "application/pdf"
        case "doc", "docx": return "application/msword"
        case "txt": return "text/plain"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "html", "htm": return "text/html"
        case "css": return "text/css"
        case "js": return "application/javascript"
        case "json": return "application/json"
        case "xml": return "application/xml"
        case "zip": return "application/zip"
        case "rar": return "application/x-rar-compressed"
        default: return "application/octet-stream"
        }
    }
    
    func deleteSnippet(_ snippet: Snippet) {
        let index = snippets.firstIndex { $0.id == snippet.id }
        snippets.removeAll { $0.id == snippet.id }
        // The @Published property will automatically call saveSnippetsToAppStorage() via didSet
        if let index {
            registerUndoDelete(label: "Snippet deleted") { [weak self] in
                self?.snippets.insert(snippet, at: min(index, self?.snippets.count ?? 0))
            }
        }
    }

    /// Edits a text snippet in place: identity, type, metadata, and usage
    /// history survive, so expansion triggers keep working. No-op when the id
    /// is unknown or the title/content are blank.
    func updateSnippet(id: UUID, title: String, content: String, abbreviation: String?) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, !cleanContent.isEmpty,
              let existing = snippets.first(where: { $0.id == id }),
              existing.type == .text else { return }
        // Edits must clear the same bar as creation (minus self): an edited
        // duplicate abbreviation used to make expansion nondeterministic.
        let cleanAbbr = abbreviation?.trimmingCharacters(in: .whitespacesAndNewlines)
        let abbr: String? = (cleanAbbr?.isEmpty ?? true) ? nil : cleanAbbr
        guard Snippet.isValidNew(title: cleanTitle, content: cleanContent,
                                 abbreviation: abbr,
                                 against: snippets.filter({ $0.id != id })) else { return }
        snippets = snippets.map { snippet in
            guard snippet.id == id else { return snippet }
            return Snippet(id: snippet.id, title: cleanTitle, type: snippet.type,
                           content: cleanContent, abbreviation: abbr,
                           metadata: snippet.metadata, createdAt: snippet.createdAt,
                           lastUsed: snippet.lastUsed)
        }
        // @Published assignment persists via didSet; the expander reads
        // snippets live, so new abbreviations take effect immediately.
    }
    
    func clearAllSnippets() {
        snippets.removeAll()
        // The @Published property will automatically call saveSnippetsToAppStorage() via didSet
    }
    
    private func saveSnippets() {
        memoryManager.saveSnippets(snippets)
    }
    

    
    // MARK: - QR Code Management
    private func saveQRCodesToAppStorage() {
        memoryManager.saveQRCodes(qrCodes)
        print("📱 Saved \(qrCodes.count) QR codes to Application Support")
    }
    
    private func saveCompressedFilesToAppStorage() {
        memoryManager.saveCompressedFiles(compressedFiles)
        print("🗜️ Saved \(compressedFiles.count) compressed files to Application Support")
    }
    
    private func loadQRCodesFromAppStorage() {
        isLoadingData = true
        let loadedQRCodes = memoryManager.loadQRCodes()
        applyLoadedQRCodes(loadedQRCodes)
        isLoadingData = false
    }

    /// Main-thread apply half of the QR load (decode off-main at launch).
    /// In-memory cap only (never a launch re-save — see applyLoadedSnippets).
    private func applyLoadedQRCodes(_ loadedQRCodes: [QRCode]) {
        let limitedQRCodes = Array(loadedQRCodes.prefix(MAX_QR_CODES))

        // Set qrCodes directly to avoid triggering didSet during load
        self.qrCodes = limitedQRCodes

        if loadedQRCodes.count > MAX_QR_CODES {
            print("📱 QR code limit enforced in memory: showing \(MAX_QR_CODES) out of \(loadedQRCodes.count) QR codes (disk untouched until you edit)")
        }
        print("📱 Loaded \(qrCodes.count) QR codes from Application Support")

        // (Loaded QR codes are not echoed to the log: titles/content are user data)
    }

    private func loadRenameBatchesFromAppStorage() {
        isLoadingData = true
        applyLoadedRenameBatches(memoryManager.loadRenameBatches())
        isLoadingData = false
    }

    /// Main-thread apply half of the rename-batch load.
    /// In-memory cap only (never a launch re-save — see applyLoadedSnippets).
    private func applyLoadedRenameBatches(_ loaded: [RenameBatch]) {
        renameBatches = Array(loaded.prefix(Self.maxRenameBatches))
        print("📝 Loaded \(renameBatches.count) rename batches from Application Support")
    }

    /// Same-volume move with APFS case-only support (temp hop). Throws ,
    /// callers collect per-item errors so one failure never aborts a batch.
    private func moveRenameItem(from: URL, to newURL: URL, caseOnly: Bool) throws {
        if caseOnly {
            let tmp = from.deletingLastPathComponent()
                .appendingPathComponent(UUID().uuidString + ".rename-tmp")
            try FileManager.default.moveItem(at: from, to: tmp)
            try FileManager.default.moveItem(at: tmp, to: newURL)
        } else {
            try FileManager.default.moveItem(at: from, to: newURL)
        }
    }

    /// Executes a conflict-free plan (the UI disables Apply while any row is
    /// blocked). Same-directory moves only in v1. Successes persist a
    /// reverse-log batch and arm the 5s undo banner; per-item errors return
    /// for the inline banner.
    /// Applies a rename plan one file at a time on a utility queue. `progress`
    /// reports (done, total) before each move and `isCancelled` is checked
    /// between items, so a 400-file batch can say where it is and be stopped
    /// without abandoning a half-renamed file (audit BR4).
    func applyRenameBatch(plan: [RenameItem], ruleSummary: String,
                          progress: ((Int, Int) -> Void)? = nil,
                          isCancelled: (() -> Bool)? = nil,
                          completion: @escaping (RenameBatchOutcome) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var errors: [String] = []
            var applied: [(old: String, new: String)] = []
            var cancelled = false
            let total = plan.count
            for (index, item) in plan.enumerated() {
                if isCancelled?() == true {
                    cancelled = true
                    break
                }
                progress?(index, total)
                do {
                    try self.moveRenameItem(from: item.oldURL, to: item.newURL,
                                           caseOnly: item.needsTempHop)
                    applied.append((item.oldURL.path, item.newURL.path))
                } catch {
                    errors.append("\(item.oldURL.lastPathComponent): \(error.localizedDescription)")
                }
            }
            let batch = RenameBatch(ruleSummary: ruleSummary, pairs: applied)
            DispatchQueue.main.async { [weak self] in
                if !applied.isEmpty {
                    self?.renameBatches.insert(batch, at: 0)
                    self?.renameBatches = Array((self?.renameBatches ?? []).prefix(Self.maxRenameBatches))
                    self?.registerUndoDelete(label: "Renamed \(applied.count) files") { [weak self] in
                        if let batch = self?.renameBatches.first(where: { $0.id == batch.id }) {
                            self?.undoRenameBatch(batch)
                        }
                    }
                }
                completion(RenameBatchOutcome(errors: errors,
                                              applied: applied.count,
                                              cancelled: cancelled))
            }
        }
    }

    /// Re-applies a batch in reverse (new → old). Pairs whose current state
    /// no longer matches (user moved things since) are skipped, never forced.
    ///
    /// A pair that FAILS is kept, reported, and stays in the log (audit BR1).
    /// The old version used `try?`, discarded the error and removed the batch
    /// anyway, so a read-only volume, a locked file or a missing parent made
    /// the Undo row vanish while the files kept their new names, with nothing
    /// anywhere saying so.
    func undoRenameBatch(_ batch: RenameBatch) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var failed: [[String]] = []
            var skipped = 0
            for pair in batch.pairs.reversed() {
                guard pair.count == 2 else { continue }
                let current = URL(fileURLWithPath: pair[1])
                let restore = URL(fileURLWithPath: pair[0])
                guard FileManager.default.fileExists(atPath: current.path) else {
                    skipped += 1
                    continue
                }
                let caseOnly = current.path.lowercased() == restore.path.lowercased()
                if !caseOnly && FileManager.default.fileExists(atPath: restore.path) {
                    skipped += 1
                    continue
                }
                do {
                    try self.moveRenameItem(from: current, to: restore, caseOnly: caseOnly)
                } catch {
                    failed.append(pair)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if failed.isEmpty {
                    self.renameBatches.removeAll { $0.id == batch.id }
                    if skipped > 0 {
                        self.renameError = "\(skipped) file\(skipped == 1 ? "" : "s") skipped, they moved or the old name is taken again."
                    }
                } else {
                    // Keep only what still needs undoing, so the menu's next
                    // click retries the failure instead of redoing the rest.
                    let remainder = RenameBatch(
                        id: batch.id, createdAt: batch.createdAt,
                        ruleSummary: batch.ruleSummary,
                        pairs: failed.map { (old: $0[0], new: $0[1]) })
                    if let index = self.renameBatches.firstIndex(where: { $0.id == batch.id }) {
                        self.renameBatches[index] = remainder
                    }
                    var message = "\(failed.count) file\(failed.count == 1 ? "" : "s") could not be renamed back, they may be in use or read-only."
                    if skipped > 0 { message += " \(skipped) more were skipped." }
                    self.renameError = message
                }
            }
        }
    }

    private func loadCompressedFilesFromAppStorage() {
        isLoadingData = true
        applyLoadedCompressedFiles(memoryManager.loadCompressedFiles())
        isLoadingData = false
    }

    /// Main-thread apply half of the compressed-file load.
    /// In-memory cap only (never a launch re-save — see applyLoadedSnippets).
    private func applyLoadedCompressedFiles(_ loadedFiles: [CompressedFile]) {
        compressedFiles = Array(loadedFiles.prefix(MAX_COMPRESSED_FILES))
        if loadedFiles.count > MAX_COMPRESSED_FILES {
            print("🗜️ Compressed file limit enforced in memory: showing \(MAX_COMPRESSED_FILES) out of \(loadedFiles.count) files (disk untouched until you edit)")
        }
        print("🗜️ Loaded \(compressedFiles.count) compressed files from Application Support")
    }
    
    func addQRCode(title: String, content: String) {
        guard qrCodes.count < MAX_QR_CODES else {
            print("📱 QR code limit reached (\(MAX_QR_CODES))")
            return
        }
        
        let qrCode = QRCode(title: title, content: content)
        qrCodes.append(qrCode)
        print("📱 Added QR code: \(title)")
    }
    
    func addQRCodeWithGeneration(title: String, content: String, completion: @escaping (Bool) -> Void) {
        // Read the logo path on main (the property is main-bound), decode it on
        // the render queue with the rest of the pixel work.
        let logoPath = qrLogoPath
        // CIFilter + PNG encode happens off-main; model mutation + completion
        // hop back to main (Utilities is main-bound).
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                DispatchQueue.main.async {
                    self.qrError = "Enter some text or a link first."
                    completion(false)
                }
                return
            }
            if self.qrCodes.count >= self.MAX_QR_CODES {
                DispatchQueue.main.async {
                    self.qrError = "QR limit reached (\(self.MAX_QR_CODES)). Delete one first."
                    completion(false)
                }
                return
            }
            // One call renders the matrix and encodes the PNG at the size the
            // pane is set to (QREngine). The old path generated an image at a
            // fixed 8x and then round-tripped it through TIFF to get PNG bytes.
            let style = QRStyle()
            let logo = logoPath.flatMap { QREngine.logo(fromFileAt: URL(fileURLWithPath: $0)) }
            guard let pngData = QREngine.pngData(for: content, style: style, logo: logo) else {
                AppLog.append("qr generation failed at level \(style.level.rawValue)")
                DispatchQueue.main.async {
                    // The one reason this happens in practice is capacity, so
                    // name it and say what to do about it.
                    self.qrError = "That is too much data for level \(style.level.rawValue). Shorten the content or drop the correction level."
                    completion(false)
                }
                return
            }

            // Create QR code with image data - use content as title if title is empty, limit to 12 chars
            let rawTitle = title.isEmpty ? String(content.prefix(MAX_QR_TITLE_LENGTH)) : title
            let displayTitle = String(rawTitle.prefix(MAX_QR_TITLE_LENGTH))
            var qrCode = QRCode(title: displayTitle, content: content)
            qrCode.qrImageData = pngData

            DispatchQueue.main.async { [weak self] in
                guard let self else { completion(false); return }
                // Add to the beginning like snippets
                self.qrCodes.insert(qrCode, at: 0)

                // Only remove if we exceed the limit (like snippets do)
                if self.qrCodes.count > MAX_QR_CODES {
                    self.qrCodes = Array(self.qrCodes.prefix(MAX_QR_CODES))
                }

                self.qrError = nil
                completion(true)
            }
        }
    }
    
    /// Renders a code with the pane's current settings (level, export size,
    /// quiet zone). Off-main callers only; exported for the tests' convenience
    /// through QREngine directly.
    func generateQRCode(from string: String) -> NSImage? {
        QREngine.image(for: string)
    }

    /// The decoded logo the pane is set to, read fresh so a file replaced on
    /// disk is picked up. Nil when unset or unreadable (the caller reports the
    /// unreadable case, it is not silent here).
    func currentQRLogo() -> QRLogo? {
        guard let path = qrLogoPath else { return nil }
        return QREngine.logo(fromFileAt: URL(fileURLWithPath: path))
    }

    /// Sets or clears the inset logo, keeping the persisted value and the stored
    /// thumbnails in step (the thumbnail did not follow a settings change before,
    /// audit QR P3).
    func setQRLogo(path: String?) {
        qrLogoPath = path
    }

    /// Folder picker for the logo file. The panel owns the choice; this only
    /// records it, so cancelling changes nothing.
    func chooseQRLogo() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .gif]
        panel.prompt = "Use Logo"
        panel.message = "Pick a square-ish PNG or JPEG. It is inset into every code you generate from now on."
        UtilixPanelPresenter.present(panel) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            guard QREngine.logo(fromFileAt: url) != nil else {
                DispatchQueue.main.async {
                    self?.qrError = "Couldn't read that image. Use a PNG or JPEG and try again."
                }
                return
            }
            DispatchQueue.main.async { self?.qrLogoPath = url.path }
        }
    }

    /// Re-renders every stored thumbnail at the current level, size, quiet zone
    /// and logo, so the row a user clicks matches what they export.
    func refreshQRCodeThumbnails() {
        let codes = qrCodes
        guard !codes.isEmpty else { return }
        let style = QRStyle()
        let logoPath = qrLogoPath
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let logo = logoPath.flatMap { QREngine.logo(fromFileAt: URL(fileURLWithPath: $0)) }
            let rendered = codes.map { code -> (UUID, Data?) in
                (code.id, QREngine.pngData(for: code.content, style: style, logo: logo))
            }
            guard rendered.contains(where: { $0.1 != nil }) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let byID = Dictionary(uniqueKeysWithValues: rendered)
                self.qrCodes = self.qrCodes.map { code in
                    guard let data = byID[code.id] ?? nil else { return code }
                    var updated = code
                    updated.qrImageData = data
                    return updated
                }
            }
        }
    }

    /// "Save all": one folder, every code as PNG and SVG, one report. The old
    /// path needed two panels per code (audit QR P2).
    func exportAllQRCodes(includeSVG: Bool = true) {
        guard !qrCodes.isEmpty else {
            qrError = "There are no codes to save yet."
            return
        }
        guard !isExportingAllQRCodes else { return }
        let style = QRStyle()
        let logo = currentQRLogo()
        let codes = qrCodes

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Save All"
        panel.message = "Choose a folder for \(codes.count) code\(codes.count == 1 ? "" : "s")"

        UtilixPanelPresenter.present(panel) { [weak self] response in
            guard response == .OK, let folder = panel.url else { return }
            guard let self else { return }
            self.isExportingAllQRCodes = true
            self.qrError = nil
            self.qrBatchExportReport = nil

            DispatchQueue.global(qos: .userInitiated).async {
                var failures: [String] = []
                var written = 0

                let pngStems = codes.map { QREngine.filenameStem(title: $0.title, content: $0.content, style: style) }
                let pngNames = QREngine.uniqueFilenames(stems: pngStems, fileExtension: "png")
                for (code, name) in zip(codes, pngNames) {
                    guard let data = QREngine.pngData(for: code.content, style: style, logo: logo) else {
                        failures.append("\(code.title): could not render")
                        continue
                    }
                    do {
                        try data.write(to: folder.appendingPathComponent(name))
                        written += 1
                    } catch {
                        failures.append("\(name): \(error.localizedDescription)")
                    }
                }

                if includeSVG {
                    let svgStems = codes.map { QREngine.filenameStem(title: $0.title, content: $0.content, style: style) }
                    let svgNames = QREngine.uniqueFilenames(stems: svgStems, fileExtension: "svg")
                    for (code, name) in zip(codes, svgNames) {
                        guard let svg = QREngine.svgString(for: code.content, style: style, logo: logo) else {
                            failures.append("\(code.title): could not render SVG")
                            continue
                        }
                        do {
                            try svg.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
                            written += 1
                        } catch {
                            failures.append("\(name): \(error.localizedDescription)")
                        }
                    }
                }

                let report = QRBatchExportReport(folderPath: folder.path,
                                                 fileCount: written,
                                                 failures: failures)
                DispatchQueue.main.async {
                    self.isExportingAllQRCodes = false
                    self.qrBatchExportReport = report
                    self.qrLastExportPath = folder.path
                    if !failures.isEmpty {
                        self.qrError = "\(failures.count) file\(failures.count == 1 ? "" : "s") could not be written: \(failures.prefix(2).joined(separator: "; "))"
                    }
                }
            }
        }
    }

    /// Saves an existing code as vector SVG at the current settings. Same
    /// failure contract as the PNG path: the reason lands in `qrError`.
    func downloadQRCodeSVG(_ qrCode: QRCode) {
        let style = QRStyle()
        guard let svg = QREngine.svgString(for: qrCode.content, style: style, logo: currentQRLogo()) else {
            qrError = "Couldn't build an SVG for this code. Try regenerating it."
            return
        }
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.svg]
        savePanel.nameFieldStringValue =
            QREngine.filenameStem(title: qrCode.title, content: qrCode.content, style: style) + ".svg"
        savePanel.title = "Save QR Code as SVG"
        savePanel.message = "Vector output: prints and scales without blur at level \(style.level.rawValue)"

        UtilixPanelPresenter.present(savePanel) { [weak self] response in
            guard response == .OK, let url = savePanel.url else { return }
            do {
                try svg.write(to: url, atomically: true, encoding: .utf8)
                DispatchQueue.main.async { self?.qrLastExportPath = url.path }
            } catch {
                DispatchQueue.main.async {
                    self?.qrError = "Couldn't save there (\(error.localizedDescription)). Pick another location."
                }
            }
        }
    }
    
    func deleteQRCode(_ qrCode: QRCode) {
        let index = qrCodes.firstIndex { $0.id == qrCode.id }
        qrCodes.removeAll { $0.id == qrCode.id }
        QRCode.evictThumbnail(id: qrCode.id)
        // (S8: title is user content, count only.)
        print("📱 Deleted QR code (Total: \(qrCodes.count))")
        if let index {
            registerUndoDelete(label: "QR code deleted") { [weak self] in
                self?.qrCodes.insert(qrCode, at: min(index, self?.qrCodes.count ?? 0))
            }
        }
    }
    
    func clearAllQRCodes() {
        qrCodes.removeAll()
        QRCode.evictAllThumbnails()
        print("📱 Cleared all QR codes")
    }
    
    func addCompressedFile(_ file: CompressedFile) {
        guard compressedFiles.count < MAX_COMPRESSED_FILES else {
            print("🗜️ Compressed file limit reached (\(MAX_COMPRESSED_FILES))")
            return
        }
        
        compressedFiles.insert(file, at: 0)
        print("🗜️ Added compressed file: \(file.title)")
    }
    
    func deleteCompressedFile(_ file: CompressedFile) {
        let index = compressedFiles.firstIndex { $0.id == file.id }
        compressedFiles.removeAll { $0.id == file.id }
        // Remove the backing file so AppSupport doesn't leak orphans; Undo
        // restores the model row only if the file still exists (re-created
        // files are not resurrected, the bytes are gone).
        try? FileManager.default.removeItem(atPath: file.filePath)
        print("🗜️ Deleted compressed file: \(file.title)")
        if let index {
            registerUndoDelete(label: "File removed") { [weak self] in
                self?.compressedFiles.insert(file, at: min(index, self?.compressedFiles.count ?? 0))
            }
        }
    }
    
    func clearAllCompressedFiles() {
        let paths = compressedFiles.map(\.filePath)
        compressedFiles.removeAll()
        for path in paths {
            try? FileManager.default.removeItem(atPath: path)
        }
        print("🗜️ Cleared all compressed files")
    }

    /// S6: backing-file sweep for reset paths. clearAllCompressedFiles above
    /// deletes bytes per row, but the SQLite/data reset only clears the
    /// table, without this the bytes orphaned on every Erase (S6 audit).
    func sweepCompressedOutputs() {
        let dir = memoryManager.appSupportURL
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.contains("_utilix_") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// S6: finished recording outputs for reset paths (see
    /// ScreenRecorder.sweepFinishedOutputs, finished GIF/MP4 lived forever).
    func sweepFinishedRecordings() {
        screenRecorder.sweepFinishedOutputs()
    }
    
    // MARK: - File Compression
    /// - Parameters format/maxLongEdge/stripEXIF: convert step (defaults keep
    ///   the historic shrink-to-JPEG behavior, so existing callers/tests hold).
    func compressFile(_ url: URL, quality: Int, format: ImageTargetFormat = .jpeg,
                      maxLongEdge: Int? = nil, stripEXIF: Bool = true,
                      onFailure: ((String) -> Void)? = nil,
                      completion: @escaping (CompressedFile?) -> Void) -> Bool {
        print("🗜️ Starting file compression: \(url.lastPathComponent)")

        // Early errors run on the caller's (background) queue: @Published
        // writes must hop to main like the rest of the pipeline does.
        // `onFailure` carries the same sentence out synchronously, because the
        // completion runs before the `compressError` main-hop lands and a batch
        // needs the reason per file (audit FC5).
        func fail(_ message: String) -> Bool {
            print("❌ \(message)")
            DispatchQueue.main.async { [weak self] in self?.compressError = message }
            onFailure?(message)
            completion(nil)
            return false
        }

        // Check file size limit (50MB for images/PDFs)
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let fileSize = attributes[.size] as? Int64 ?? 0
            let maxSize: Int64 = 50 * 1024 * 1024 // 50MB

            if fileSize > maxSize {
                return fail("That file is over 50MB, too large to compress.")
            }
        } catch {
            return fail("Couldn't read that file. Try another one.")
        }

        // Determine file type and compress accordingly
        guard let fileType = determineFileType(url) else {
            return fail("Only images and PDFs can be compressed.")
        }

        // Animated GIFs would silently flatten to frame 0 (ImageIO index 0).
        // Refuse honestly rather than destroy animation without warning.
        if url.pathExtension.lowercased() == "gif", Self.isAnimatedGIF(url) {
            return fail("Animated GIFs aren't supported, only the first frame would be kept.")
        }

        if compressedFiles.count >= MAX_COMPRESSED_FILES {
            return fail("History is full (\(MAX_COMPRESSED_FILES)). Delete one first.")
        }
        DispatchQueue.main.async { [weak self] in self?.compressError = nil }
        
        print("🗜️ Compressing as: \(fileType.displayName)")
        
        switch fileType {
        case .image:
            return compressImage(url, quality: quality, format: format,
                                   maxLongEdge: maxLongEdge, stripEXIF: stripEXIF,
                                   completion: completion)
        case .pdf:
            return compressPDF(url, quality: quality, completion: completion)
        }
    }
    
    func determineFileType(_ url: URL) -> CompressedFileType? {
        let pathExtension = url.pathExtension.lowercased()
        
        print("🔍 Determining file type for: \(url.lastPathComponent) (extension: \(pathExtension))")
        
        switch pathExtension {
        case "jpg", "jpeg", "png", "gif", "bmp", "tiff", "webp", "heic", "heif":
            print("📷 Detected as IMAGE")
            return .image
        case "pdf":
            print("📄 Detected as PDF")
            return .pdf
        default:
            print("❌ Unsupported file type: \(pathExtension)")
            return nil // Return nil for unsupported types
        }
    }
    
    func isFileTypeSupported(_ url: URL) -> Bool {
        return determineFileType(url) != nil
    }
    
    private func compressImage(_ url: URL, quality: Int, format: ImageTargetFormat,
                               maxLongEdge: Int?, stripEXIF: Bool,
                               completion: @escaping (CompressedFile?) -> Void) -> Bool {
        // Decode (orientation-normalized) + resize + encode off-main; only
        // the model insert + completion hop back to main. Returns true = started.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else {
                DispatchQueue.main.async { completion(nil) }
                return
            }

            // Get original file size
            let originalSize = self.getFileSize(url)

            // Convert via native ImageIO (format/resize/EXIF per options).
            let options = ImageConvertOptions(format: format, quality: quality,
                                              maxLongEdge: maxLongEdge, stripEXIF: stripEXIF)
            guard let compressedData = ImageConvert.convert(url: url, options: options) else {
                print("❌ Failed to convert image")
                DispatchQueue.main.async {
                    self.compressError = "Couldn't process that image."
                    completion(nil)
                }
                return
            }

            // Save converted file (file I/O off-main). Nil = disk failure;
            // saveCompressedFile already surfaced compressError.
            guard let compressedURL = self.saveCompressedFile(compressedData, originalName: url.lastPathComponent, fileExtension: format.fileExtension) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }

            // Create compressed file record
            let title = String(url.deletingPathExtension().lastPathComponent.prefix(12))
            let compressedFile = CompressedFile(
                title: title,
                originalFileName: url.lastPathComponent,
                originalFileSize: originalSize,
                compressedFileSize: Int64(compressedData.count),
                quality: quality,
                fileType: .image,
                filePath: compressedURL.path
            )

            DispatchQueue.main.async { [weak self] in
                self?.compressError = nil
                self?.addCompressedFile(compressedFile)
                completion(compressedFile)
            }
        }
        return true
    }
    
    private func compressPDF(_ url: URL, quality: Int, completion: @escaping (CompressedFile?) -> Void) -> Bool {
        print("🗜️ Starting PDF compression: \(url.lastPathComponent) with quality: \(quality)%")
        let originalSize = getFileSize(url)

        // Page-count gate runs synchronously (cheap metadata read): a 500-
        // page PDF refuses immediately instead of after a background hop.
        // NOTE: PDFDocument(url:) parses lazily, so this costs one header
        // read, not a full decode.
        guard let probe = PDFDocument(url: url) else {
            print("❌ Failed to load PDF document")
            compressError = "Couldn't open that PDF."
            completion(nil)
            return false
        }
        // NSImage lockFocus/page.draw are main-thread-affine, so the raster
        // loop stays on main for correctness. Bound the worst case: very long
        // PDFs would otherwise freeze the UI for many seconds. Callers show
        // progress (isCompressingFile in the palette), and the 30s watchdog
        // below bails with an honest error instead of hanging.
        let maxPages = 100
        guard probe.pageCount <= maxPages else {
            print("❌ PDF has \(probe.pageCount) pages (limit \(maxPages)), refusing to block UI")
            compressError = "That PDF has \(probe.pageCount) pages (limit \(maxPages))."
            completion(nil)
            return false
        }

        // Hop off-main for the LOAD (full decode can take seconds on a dense
        // PDF), then raster on main where AppKit requires it. The caller
        // already shows isCompressingFile progress.
        let pdfURL = url
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            guard let pdfDocument = PDFDocument(url: pdfURL) else {
                DispatchQueue.main.async {
                    self.compressError = "Couldn't open that PDF."
                    completion(nil)
                }
                return
            }
            DispatchQueue.main.async {
                self.rasterCompressedPDF(pdfDocument, sourceURL: pdfURL,
                                         originalSize: originalSize,
                                         quality: quality, completion: completion)
            }
        }
        return true
    }

    /// Main-thread raster half of PDF compression (AppKit lockFocus/page.draw
    /// affinity). Bounded by the 100-page gate + 30s watchdog: worst case is
    /// a bounded freeze with progress shown, never an open-ended hang.
    private func rasterCompressedPDF(_ pdfDocument: PDFDocument, sourceURL url: URL,
                                     originalSize: Int64, quality: Int,
                                     completion: @escaping (CompressedFile?) -> Void) {
        // Create a new PDF document for compression
        let compressedPDF = PDFDocument()

        // Calculate compression settings based on quality
        let imageQuality = Double(quality) / 100.0
        let maxImageSize = quality > 80 ? 2048 : (quality > 60 ? 1024 : 512)

        print("🗜️ PDF compression settings - Image quality: \(imageQuality), Max size: \(maxImageSize)")
        
        // Process each page (autoreleasepool per page bounds peak memory ,
        // each rasterized page is otherwise retained until the loop ends).
        // Time watchdog (page count bounds pages, not seconds, dense pages
        // rasterize slowly): bail with an honest error past 30s on-main.
        let rasterDeadline = Date().addingTimeInterval(30)
        for pageIndex in 0..<pdfDocument.pageCount {
            if Date() > rasterDeadline {
                print("❌ PDF raster exceeded 30s, aborting to unfreeze UI")
                compressError = "That PDF is too dense to compress in time, try a smaller one."
                completion(nil)
                return
            }
            autoreleasepool {
                guard let page = pdfDocument.page(at: pageIndex) else { return }

            // Get page bounds
            let pageBounds = page.bounds(for: .mediaBox)
            
            // Create a temporary image of the page for compression
            let pageImage = NSImage(size: pageBounds.size)
            pageImage.lockFocus()
            
            // Draw the page content
            if let context = NSGraphicsContext.current?.cgContext {
                page.draw(with: .mediaBox, to: context)
            }
            pageImage.unlockFocus()
            
            // Compress the page image
            if let tiffData = pageImage.tiffRepresentation,
               let bitmapRep = NSBitmapImageRep(data: tiffData),
               let compressedImageData = bitmapRep.representation(using: .jpeg, properties: [.compressionFactor: imageQuality]) {
                
                // Create compressed image
                if let compressedImage = NSImage(data: compressedImageData) {
                    // Resize if needed
                    let finalImage = resizeImageIfNeeded(compressedImage, maxSize: maxImageSize)
                    
                    // Add to compressed PDF
                    if let imagePage = PDFPage(image: finalImage) {
                        compressedPDF.insert(imagePage, at: pageIndex)
                    }
                }
            }
            }
        }
        
        // Save compressed PDF to a unique path (no placeholder write: the old
        // Data() write created an empty file that a failed PDF.write then left
        // behind as a bogus history entry).
        let pdfName = "\(url.deletingPathExtension().lastPathComponent)_utilix_\(UUID().uuidString.prefix(8)).pdf"
        let compressedURL = memoryManager.appSupportURL.appendingPathComponent(pdfName)
        
        guard compressedPDF.write(to: compressedURL) else {
            print("❌ Failed to save compressed PDF")
            compressError = "Couldn't save the compressed PDF."
            completion(nil)
            return
        }

        let compressedSize = getFileSize(compressedURL)

        let title = String(url.deletingPathExtension().lastPathComponent.prefix(12))
        let compressedFile = CompressedFile(
            title: title,
            originalFileName: url.lastPathComponent,
            originalFileSize: originalSize,
            compressedFileSize: compressedSize,
            quality: quality,
            fileType: .pdf,
            filePath: compressedURL.path
        )

        print("✅ PDF compressed: \(originalSize) → \(compressedSize) bytes (\(Int((1 - Double(compressedSize) / Double(originalSize)) * 100))% reduction)")
        compressError = nil
        addCompressedFile(compressedFile)
        completion(compressedFile)
    }
    
    private func resizeImageIfNeeded(_ image: NSImage, maxSize: Int) -> NSImage {
        let originalSize = image.size
        let maxDimension = CGFloat(maxSize)
        
        if originalSize.width <= maxDimension && originalSize.height <= maxDimension {
            return image
        }
        
        let scale = min(maxDimension / originalSize.width, maxDimension / originalSize.height)
        let newSize = NSSize(width: originalSize.width * scale, height: originalSize.height * scale)
        
        let resizedImage = NSImage(size: newSize)
        resizedImage.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: newSize))
        resizedImage.unlockFocus()
        
        return resizedImage
    }
    

    
    private func getFileSize(_ url: URL) -> Int64 {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            return attributes[.size] as? Int64 ?? 0
        } catch {
            return 0
        }
    }
    
    private func saveCompressedFile(_ data: Data, originalName: String, fileExtension: String) -> URL? {
        // Unique names: the old deterministic "<base>_utilix.<ext>" silently
        // overwrote previous outputs (a.png + a.jpg → same path) while both
        // history rows pointed at one file. UUID suffix keeps every output.
        let url = URL(fileURLWithPath: originalName)
        let base = url.deletingPathExtension().lastPathComponent
        let safeBase = base.isEmpty ? "file" : base
        let fileName = "\(safeBase)_utilix_\(UUID().uuidString.prefix(8)).\(fileExtension)"
        let fileURL = memoryManager.appSupportURL.appendingPathComponent(fileName)
        
        do {
            // Atomic write: a crash mid-write must not leave partial bytes
            // that a history row then claims are complete.
            try data.write(to: fileURL, options: .atomic)
            print("✅ Saved compressed file: \(fileName)")
            return fileURL
        } catch {
            print("❌ Failed to save compressed file: \(error)")
            DispatchQueue.main.async { [weak self] in
                self?.compressError = "Couldn't save the compressed file."
            }
            return nil
        }
    }

    /// True when a GIF has >1 frame. Runs synchronously; callers already hop
    /// off-main for image work, and the palette gate runs before dispatch.
    static func isAnimatedGIF(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 1
    }
    
    private func compressData(_ data: Data) throws -> Data {
        // Use Compression framework for data compression
        let sourceSize = data.count
        let destinationSize = sourceSize + 64 // Add some buffer
        
        var destination = Data(count: destinationSize)
        
        let result = data.withUnsafeBytes { sourcePtr in
            destination.withUnsafeMutableBytes { destPtr in
                compression_encode_buffer(
                    destPtr.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    destinationSize,
                    sourcePtr.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    sourceSize,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        
        if result > 0 {
            destination.count = result
            return destination
        } else {
            throw NSError(domain: "CompressionError", code: -1, userInfo: [NSLocalizedDescriptionKey: "Compression failed"])
        }
    }
    
    func downloadCompressedFile(_ file: CompressedFile) {
        let savePanel = NSSavePanel()
        // Suggest the ACTUAL converted extension (from filePath), not the
        // source extension, png→jpg used to suggest a wrong .png name (P0).
        // Both the type filter and the name come off CompressedFile, so this
        // panel and the batch save can never suggest different names.
        if let type = UTType(filenameExtension: file.outputExtension) {
            savePanel.allowedContentTypes = [type]
        } else {
            savePanel.allowedContentTypes = [.data]
        }
        savePanel.nameFieldStringValue = file.suggestedSaveName
        savePanel.title = "Save Compressed File"
        savePanel.message = "Choose where to save the compressed file"
        
        // Sheet on the topmost Utilix window (UtilixPanelPresenter): an
        // app-modal panel renders behind the .popUpMenu palette.
        UtilixPanelPresenter.present(savePanel) { [weak self] response in
            if response == .OK, let url = savePanel.url {
                do {
                    let fileURL = URL(fileURLWithPath: file.filePath)
                    // Replace-or-create in one step: the old remove-then-copy
                    // deleted the user's existing file before the copy could
                    // fail, so a failed save destroyed the file it overwrote.
                    try AtomicFileCopy.replace(destination: url, withContentsOf: fileURL)
                    print("✅ Compressed file saved to: \(url.path)")
                } catch {
                    print("❌ Failed to save compressed file: \(error)")
                    DispatchQueue.main.async {
                        self?.compressError = "Couldn't save there, pick another location."
                    }
                }
            }
        }
    }
    
    /// The one compression batch runner. Sequential by construction (one
    /// convert at a time: ImageIO spikes memory per file, and the pane already
    /// documented that as the reason for its drain while the Finder service ran
    /// up to five at once), cancellable between files, and honest about
    /// per-file failures instead of a bare tally. Both entry points go through
    /// here, so the same action taken from Finder and from the palette behaves
    /// identically (audit FC5).
    ///
    /// One batch app-wide: a service batch and a pane batch used to be free to
    /// race the history cap. Returns false when a batch is already running or
    /// the list is empty, and the caller says so.
    @discardableResult
    func runCompressionBatch(_ urls: [URL],
                             settings: CompressionSettings,
                             progress: @escaping (Int, Int) -> Void = { _, _ in },
                             isCancelled: @escaping () -> Bool = { false },
                             completion: @escaping (CompressionBatchOutcome) -> Void) -> Bool {
        guard !isCompressionBatchRunning, !urls.isEmpty else { return false }
        isCompressionBatchRunning = true
        let total = urls.count
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var outcome = CompressionBatchOutcome()
            for (index, url) in urls.enumerated() {
                if isCancelled() { break }
                DispatchQueue.main.async { progress(index, total) }
                // Wait for the completion rather than chaining from it: the
                // completion is delivered on the main queue, so chaining would
                // run the next file's synchronous size check on main. One
                // parked thread for the length of a bounded batch is the
                // cheaper trade, and the timeout means a wedged convert cannot
                // hold the batch forever.
                let finished = DispatchSemaphore(value: 0)
                var failure: String?
                _ = self.compressFile(url,
                                      quality: settings.quality,
                                      format: settings.format,
                                      maxLongEdge: settings.maxLongEdge,
                                      stripEXIF: settings.stripEXIF,
                                      onFailure: { failure = $0 }) { file in
                    if file != nil { outcome.completed += 1 }
                    finished.signal()
                }
                _ = finished.wait(timeout: .now() + 120)
                outcome.attempted += 1
                if failure == nil, !FileManager.default.fileExists(atPath: url.path) {
                    failure = "That file couldn't be read."
                }
                if let failure { outcome.errors.append("\(url.lastPathComponent): \(failure)") }
            }
            DispatchQueue.main.async {
                self.isCompressionBatchRunning = false
                completion(outcome)
            }
        }
        return true
    }

    /// Batch delivery: writes every result row into one folder instead of one
    /// Save panel per file (audit FC4). Runs off-main; `progress` names the file
    /// about to be written and `isCancelled` stops it between files, keeping
    /// what was already written. Never overwrites: a name already in the folder
    /// (or written earlier in this same batch) gets the " (2)" suffix rule, so
    /// the folder the user picked is added to rather than clobbered.
    func saveAllCompressedFiles(to directory: URL,
                                progress: ((String) -> Void)? = nil,
                                isCancelled: (() -> Bool)? = nil) -> (saved: Int, failed: Int) {
        let rows = compressedFiles
        let taken = Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
        // The whole name plan is computed first (pure rule), so the copy loop
        // cannot disagree with the tested never-overwrite contract.
        let names = CompressorEngine.batchSaveNames(rows.map(\.suggestedSaveName), taken: taken)
        var saved = 0
        var failed = 0
        for (row, name) in zip(rows, names) {
            if isCancelled?() == true { break }
            let source = URL(fileURLWithPath: row.filePath)
            progress?(name)
            do {
                try AtomicFileCopy.replace(destination: directory.appendingPathComponent(name),
                                           withContentsOf: source)
                saved += 1
            } catch {
                failed += 1
            }
        }
        return (saved, failed)
    }

    // MARK: - Temp Note Management
    private func saveTempNoteToAppStorage() {
        persistence.saveTempNote(tempNoteContent)
        print("📝 Saved temp note (length: \(tempNoteContent.count))")
        // (Temp note body intentionally not logged: user content)
    }

    private func loadTempNoteFromAppStorage() {
        isLoadingData = true
        let text = persistence.loadTempNote()
        if let versions = Self.loadTempNoteVersions() {
            tempNoteVersions = versions
        }
        if text.isEmpty {
            applyLoadedTempNote("")
            print("📝 No temp note found, starting fresh")
        } else {
            applyLoadedTempNote(text)
            print("📝 Loaded temp note (length: \(tempNoteContent.count))")
            // (Temp note body intentionally not logged: user content)
        }
        isLoadingData = false
    }

    /// Main-thread apply half of the temp-note load.

    /// Main-thread apply half of the temp-note load.
    private func applyLoadedTempNote(_ text: String) {
        tempNoteContent = text
    }
    
    func clearTempNote() {
        let previous = tempNoteContent
        guard !previous.isEmpty else { return }
        tempNoteContent = ""
        // Undoable: Clear used to say "can't be undone" and mean it (P0).
        registerUndoDelete(label: "Note cleared") { [weak self] in
            self?.tempNoteContent = previous
        }
        print("📝 Cleared temp note")
    }

    /// Loads persisted clips into memory, capped to the user's limit. (Kept:
    /// this lived between the deleted legacy-window show functions.)
    private func loadClipboardHistory() {
        applyLoadedClipboardHistory(memoryManager.loadClipboardHistory())
    }

    /// Main-thread apply half of the clipboard load (decode off-main).
    /// In-memory cap only (never a launch re-save — see applyLoadedSnippets).
    private func applyLoadedClipboardHistory(_ loadedHistory: [ClipboardItem]) {
        // Ensure loaded history doesn't exceed the configured limit
        clipboardHistory = Array(loadedHistory.prefix(clipboardHistoryLimit))
        if loadedHistory.count > clipboardHistoryLimit {
            print("📋 Clipboard limit enforced in memory: showing \(clipboardHistoryLimit) out of \(loadedHistory.count) items (disk untouched until you copy)")
        }
        print("📋 Loaded \(clipboardHistory.count) clipboard items")
    }

    /// Copies a QR image to the clipboard. (Kept: lived between the deleted
    /// legacy-window show functions; called by the palette QR rows.)
    /// S7: syncs the monitor baselines like copyToClipboard, without this
    /// the 1s tick re-ingested our own write as a new copy.
    func copyQRCodeToClipboard(_ qrCode: QRCode) {
        guard let imageData = qrCode.qrImageData,
              let nsImage = NSImage(data: imageData) else {
            print("❌ No QR image data available for clipboard")
            return
        }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        if pasteboard.writeObjects([nsImage]) {
            print("✅ Copied QR code image to clipboard")
            lastClipboardContent = "qr-image:\(qrCode.id.uuidString)"
            lastClipboardChangeCount = pasteboard.changeCount
        } else {
            print("❌ Failed to copy QR code image to clipboard")
        }
    }

    /// Saves a QR image via NSSavePanel. Failures surface in qrError (the old
    /// print-only path left users staring at a picked location with nothing
    /// happening); success is the panel closing on the saved file.
    /// Saves the code as PNG. Re-renders from the content at the pane's current
    /// size instead of dumping the stored thumbnail, so choosing 1024px actually
    /// produces 1024px (the stored image stays the list thumbnail).
    func downloadQRCode(_ qrCode: QRCode) {
        let style = QRStyle()
        guard let pngData = QREngine.pngData(for: qrCode.content, style: style, logo: currentQRLogo()) else {
            qrError = "Couldn't render this code at level \(style.level.rawValue). Lower the level and try again."
            return
        }
        let stem = QREngine.filenameStem(title: qrCode.title, content: qrCode.content, style: style)

        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.png]
        savePanel.nameFieldStringValue = stem + ".png"
        savePanel.title = "Save QR Code"
        savePanel.message = "PNG, level \(style.level.rawValue), up to \(style.exportSize.label)"

        UtilixPanelPresenter.present(savePanel) { [weak self] response in
            guard response == .OK, let url = savePanel.url else { return }
            do {
                try pngData.write(to: url)
                DispatchQueue.main.async { self?.qrLastExportPath = url.path }
            } catch {
                DispatchQueue.main.async {
                    self?.qrError = "Couldn't save there (\(error.localizedDescription)). Pick another location."
                }
            }
        }
    }

    func showMoreTrashDetails() {
        // Open Trash directly in Finder - much simpler and faster!
        print("🗑️ Opening Trash in Finder...")
        
        // Use NSWorkspace directly - more reliable than Process
        DispatchQueue.main.async {
            let homeDirectory = NSHomeDirectory()
            let trashPath = homeDirectory + "/.Trash"
            let trashURL = URL(fileURLWithPath: trashPath)
            
            print("🗑️ Trash path: \(trashPath)")
            
            if NSWorkspace.shared.open(trashURL) {
                print("✅ Trash opened in Finder successfully")
            } else {
                print("❌ Failed to open Trash with NSWorkspace")

                // Fallback: try with Process
                DispatchQueue.global(qos: .background).async {
                    let process = Process()
                    process.launchPath = "/usr/bin/open"
                    process.arguments = ["-a", "Finder", trashPath]

                    do {
                        try process.run()
                        process.waitUntilExit()
                        print("✅ Trash opened in Finder with Process fallback")
                    } catch {
                        print("❌ Failed to open Trash with Process: \(error)")
                    }
                }
            }
        }
    }
    

    



    
    // MARK: - Battery Functions
    /// Health fields barely move (cycle count changes weekly), so the registry
    /// walk runs on this interval instead of every tick. The 30 s tick now
    /// reads percentage/charging/time-left in-process (audit batch 4).
    private static let batteryHealthInterval: TimeInterval = 600
    private var lastBatteryHealthRead = Date.distantPast

    private var lastBatteryProfilerRead = Date.distantPast

    func updateBatteryInfo() {
        let includeHealth = Date().timeIntervalSince(lastBatteryHealthRead) > Self.batteryHealthInterval
        if let snapshot = BatteryReader.snapshot(includeHealth: includeHealth) {
            if includeHealth {
                lastBatteryHealthRead = Date()
                // The registry does not expose the condition word (and on
                // some macOS versions not the capacity figures either).
                // Apple's own profiler figures fill the gap, read at most
                // once a minute and only while a field is missing, so the
                // pane never sits on a fabricated 0% or a guessed health.
                let incomplete = snapshot.maximumCapacityPercent == nil
                    || snapshot.condition == nil
                if incomplete,
                   Date().timeIntervalSince(lastBatteryProfilerRead) > 60 {
                    lastBatteryProfilerRead = Date()
                    refreshBatteryHealthFromProfiler()
                }
            }
            applyBatterySnapshot(snapshot)
            return
        }
        // Nothing readable in-process (no power source at all, or a probe
        // failure): the subprocess path stays as the fallback it always was.
        let process = Process()
        process.launchPath = "/usr/sbin/system_profiler"
        process.arguments = ["SPPowerDataType"]

        let pipe = Pipe()
        process.standardOutput = pipe

        do {
            let data = try runMonitorProcess(process)

            let output = String(data: data, encoding: .utf8) ?? ""

            // Parse the output using the new logic
            parseBatteryInfoFromOutput(output)
            
        } catch {
            print("Failed to get battery info: \(error)")
            // Fallback to pmset for basic info
            getBatteryInfoFromPmset()
        }
    }

    /// Nothing readable from any source (BA1): the pane used to sit on
    /// "Checking battery…" forever with no reason and no refresh. This marks
    /// the poll as attempted so the pane can show the failure and its retry.
    private func reportBatteryUnreadable() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !self.batteryHasPolled { self.batteryHasPolled = true }
            self.batteryError = "Couldn't read the battery. Try Refresh."
        }
    }
    
    /// One profiler read for the health fields only. Runs on the battery
    /// monitor queue; parsing hops to main like the fallback path.
    private func refreshBatteryHealthFromProfiler() {
        let process = Process()
        process.launchPath = "/usr/sbin/system_profiler"
        process.arguments = ["SPPowerDataType"]
        let pipe = Pipe()
        process.standardOutput = pipe
        do {
            let data = try runMonitorProcess(process)
            parseBatteryInfoFromOutput(String(data: data, encoding: .utf8) ?? "")
        } catch {
            print("Failed to get battery health from profiler: \(error)")
        }
    }

    private func parseBatteryInfoFromOutput(_ output: String) {
        // Parse off-main; hop once and assign only changed values so the
        // 30s poll doesn't invalidate every observer when nothing moved.
        let parsed = BatteryReader.parseProfiler(output)
        let percentage = parsed.percentage
        let cycles = parsed.cycles
        let capacity = parsed.capacity
        let condition = parsed.condition
        let charging = parsed.charging

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let percentage, percentage != self.batteryPercentage { self.batteryPercentage = percentage }
            if let cycles, cycles != self.batteryCycles { self.batteryCycles = cycles }
            if let capacity, capacity != self.batteryMaximumCapacity { self.batteryMaximumCapacity = capacity }
            if let condition, condition != self.batteryStatus { self.batteryStatus = condition }
            if let charging, charging != self.batteryIsCharging { self.batteryIsCharging = charging }
            // Feed the trend ring (C6): BatteryTrend.append enforces the
            // 15-min spacing + 7-day cap, so rapid polls collapse cheaply.
            if let percentage, let charging {
                self.batterySamples = BatteryTrend.append(
                    self.batterySamples,
                    BatterySample(date: Date(), percent: Double(percentage), charging: charging))
            }
            self.batteryError = nil
            // Desktops/VMs report no State of Charge: remember that so the
            // pane shows "No battery" instead of a fabricated 0% Live.
            let present = percentage != nil
            if present != self.batteryIsPresent { self.batteryIsPresent = present }
            if !self.batteryHasPolled { self.batteryHasPolled = true }
        }
    }

    /// Main-thread apply of a native read: only changed values are assigned so
    /// the 30 s tick does not invalidate every observer when nothing moved.
    private func applyBatterySnapshot(_ snapshot: BatteryReader.Snapshot) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if snapshot.percentage != self.batteryPercentage {
                self.batteryPercentage = snapshot.percentage
            }
            if snapshot.isCharging != self.batteryIsCharging {
                self.batteryIsCharging = snapshot.isCharging
            }
            if snapshot.isOnAC != self.batteryIsOnAC { self.batteryIsOnAC = snapshot.isOnAC }
            if let minutes = snapshot.minutesRemaining {
                if minutes != self.batteryTimeRemaining { self.batteryTimeRemaining = minutes }
            }
            if let cycles = snapshot.cycleCount, cycles != self.batteryCycles {
                self.batteryCycles = cycles
            }
            if let capacity = snapshot.maximumCapacityPercent,
               capacity != self.batteryMaximumCapacity {
                self.batteryMaximumCapacity = capacity
            }
            if let condition = snapshot.condition, condition != self.batteryStatus {
                self.batteryStatus = condition
            }
            if let temperature = snapshot.temperatureCelsius,
               temperature != self.batteryTemperature {
                self.batteryTemperature = temperature
            }
            if !self.batteryIsPresent { self.batteryIsPresent = true }
            if !self.batteryHasPolled { self.batteryHasPolled = true }
            self.batteryError = nil
            self.batterySamples = BatteryTrend.append(
                self.batterySamples,
                BatterySample(date: Date(), percent: Double(snapshot.percentage),
                              charging: snapshot.isCharging))
        }
    }

    private func getBatteryInfoFromPmset() {
        let process = Process()
        process.launchPath = "/usr/bin/pmset"
        process.arguments = ["-g", "batt"]

        let pipe = Pipe()
        process.standardOutput = pipe

        do {
            let data = try runMonitorProcess(process)

            let output = String(data: data, encoding: .utf8) ?? ""

            // Parse percentage from pmset output
            var parsed = false
            if let range = output.range(of: "\\d+%", options: .regularExpression) {
                parsed = true
                let percentageStr = String(output[range])
                let percentage = Int(percentageStr.replacingOccurrences(of: "%", with: "")) ?? 0
                // pmset states: "charging", "discharging", "charged", "finishing charge".
                let lower = output.lowercased()
                let charging = lower.contains("charging") && !lower.contains("discharging")

                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if percentage != self.batteryPercentage { self.batteryPercentage = percentage }
                    if charging != self.batteryIsCharging { self.batteryIsCharging = charging }
                    if !self.batteryIsPresent { self.batteryIsPresent = true }
                    if !self.batteryHasPolled { self.batteryHasPolled = true }
                    self.batteryError = nil
                }
            }
            if !parsed {
                self.reportBatteryUnreadable()
            }
        } catch {
            print("Failed to get battery info from pmset: \(error)")
            reportBatteryUnreadable()
        }
    }

    // MARK: - Network Functions
    /// One poll of the whole leg. All three probes fan out and publish
    /// independently — the old code ran en0 → en1 → en2 → wlan0 → wifi0 →
    /// ping → DNS serially (up to 4×20s watchdogs = 80s+ of stale IP/ping
    /// on offline/VPN Macs) and read the public-IP flag via
    /// DispatchQueue.main.sync, which wedged the leg whenever main sat in
    /// a modal runloop. Callers snapshot isPublicIPEnabled on main (the
    /// timer already does); there is no main-thread read anywhere here.
    func updateNetworkInfo(includePublicIP: Bool) {
        probeLocalIP()
        if includePublicIP {
            fetchPublicIP()
        }
    }

    /// Candidate interfaces in priority order (en0 = primary Wi-Fi/ethernet
    /// on virtually all Macs; the rest cover USB/VPN/legacy Wi-Fi). Pinned
    /// by test (reordering changes which IP wins on multi-homed Macs).
    static let networkProbeInterfaces = ["en0", "en1", "en2", "wlan0", "wifi0"]
    /// Per-interface subprocess budget. The leg timer fires every 15s, so a
    /// single poll must settle well inside that (5×6s concurrent ≈ 6s wall).
    /// Pure constant (unit-tested bound).
    static let networkProbeTimeout: TimeInterval = 6

    /// First `inet x.x.x.x` in ifconfig output, nil when the interface is
    /// down/absent. Pure (unit-tested): the probe fan-out shares it.
    static func parseLocalIP(from ifconfigOutput: String) -> String? {
        guard let range = ifconfigOutput.range(of: "inet \\d+\\.\\d+\\.\\d+\\.\\d+",
                                               options: .regularExpression) else { return nil }
        return String(ifconfigOutput[range]).replacingOccurrences(of: "inet ", with: "")
    }

    /// Picks the winner from per-interface results IN PROBE ORDER (not
    /// arrival order): concurrent probes finish nondeterministically, but
    /// en0 must beat en1 every poll or the row flaps between Wi-Fi and VPN
    /// addresses. Nil when no interface has an address. Pure (unit-tested).
    static func preferredInterfaceResult(_ results: [(interface: String, ip: String?)]) -> (interface: String, ip: String)? {
        for result in results where result.ip != nil {
            return (result.interface, result.ip!)
        }
        return nil
    }

    /// Probes every candidate interface CONCURRENTLY and publishes the
    /// highest-priority hit (one main hop, change-guarded). The old serial
    /// fallback chain (checkOtherNetworkInterfaces) ran up to 4×20s
    /// watchdogs back-to-back and starved ping/DNS behind it; concurrent
    /// probes settle in one timeout budget and priority comes from probe
    /// ORDER, not arrival order (no row flapping on multi-homed Macs).
    private func probeLocalIP() {
        let interfaces = Self.networkProbeInterfaces
        let group = DispatchGroup()
        let lock = NSLock()
        var hits: [String: String] = [:]
        for interface in interfaces {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                defer { group.leave() }
                let process = Process()
                process.launchPath = "/sbin/ifconfig"
                process.arguments = [interface]
                guard let data = try? MonitorProcess.run(process, timeout: Self.networkProbeTimeout),
                      let output = String(data: data, encoding: .utf8),
                      let ip = Self.parseLocalIP(from: output) else { return }
                lock.lock()
                hits[interface] = ip
                lock.unlock()
            }
        }
        // Publish from the gather, never block the leg queue: notify fires
        // when the slowest probe settles (≤ one timeout budget).
        group.notify(queue: networkMonitorQueue) { [weak self] in
            guard let self else { return }
            lock.lock()
            let ordered = interfaces.map { ($0, hits[$0]) }
            lock.unlock()
            if let winner = Self.preferredInterfaceResult(ordered) {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if winner.ip != self.localIP { self.localIP = winner.ip }
                    if winner.interface != self.networkInterface { self.networkInterface = winner.interface }
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if self.localIP != "Not connected" { self.localIP = "Not connected" }
                    if self.networkInterface != "none" { self.networkInterface = "none" }
                }
            }
        }
    }

    /// Ping + DNS probe for the Network pane (C6): `ping -c2 -t3` the
    /// gateway-less default (1.1.1) + `scutil --dns` resolvers, parsed by
    /// NetDiagEngine. Runs on the network leg queue (never main), results
    /// hop to main with change-guards like every other monitor.
    func updatePingAndDNS() {
        let ping = Process()
        ping.launchPath = "/sbin/ping"
        ping.arguments = ["-c", "2", "-t", "3", "1.1.1.1"]
        let pingPipe = Pipe()
        ping.standardOutput = pingPipe
        ping.standardError = FileHandle.nullDevice
        var summary: String? = nil
        if let data = try? runMonitorProcess(ping, timeout: 10) {
            let out = String(data: data, encoding: .utf8) ?? ""
            let stats = NetDiagEngine.parsePing(out)
            if stats.avgMs != nil { summary = NetDiagEngine.summary(stats) }
        }
        let dns = Process()
        dns.launchPath = "/usr/sbin/scutil"
        dns.arguments = ["--dns"]
        let dnsPipe = Pipe()
        dns.standardOutput = dnsPipe
        dns.standardError = FileHandle.nullDevice
        var servers: [String] = []
        if let data = try? runMonitorProcess(dns, timeout: 10) {
            let out = String(data: data, encoding: .utf8) ?? ""
            servers = NetDiagEngine.parseDNSServers(out)
        }
        DispatchQueue.main.async { [weak self, summary, servers] in
            guard let self else { return }
            if self.pingSummary != summary { self.pingSummary = summary }
            if self.dnsServers != servers { self.dnsServers = servers }
        }
    }
    
    func getLocalIP() {
        // Legacy serial entry (manual Refresh buttons): kept as a thin alias
        // over the concurrent probe so both paths share one priority rule.
        // No in-function subprocess code — the old en0-then-fallback-chain
        // (4×20s watchdogs) is deleted, not dual-maintained.
        probeLocalIP()
    }

    /// Manual Refresh entry point (palette Enter + both Refresh buttons):
    /// the probe fans out off-main, so UI callers go through here instead
    /// of the main thread. All @Published writes hop to main internally.
    func refreshLocalIP() {
        networkMonitorQueue.async { [weak self] in self?.getLocalIP() }
    }

    // MARK: - System Monitor (CPU/RAM/disk/net/thermal glance)
    //
    // Documented sources only (top/ps/df stdout + getifaddrs + thermal
    // proxy): one `top` spawn yields CPU + RAM, df + ps alongside, no SMC
    // reads anywhere. Polled ONLY while the pane is visible (the pane owns
    // an 8s ticker + Refresh; nothing runs when closed — zero idle cost).
    // Change-guarded main hops like every other monitor.
    @Published var sysCPUPercent: Double? = nil
    @Published var sysMemUsedGB: Double = 0
    @Published var sysMemTotalGB: Double = 0
    @Published var sysDiskUsedPercent: Int? = nil
    @Published var sysDiskAvailable: String? = nil
    @Published var sysNetUp: String = "-"
    @Published var sysNetDown: String = "-"
    @Published var sysThermal: String = "Normal"
    @Published var sysTopProcesses: [SysMonitorEngine.TopProcess] = []
    private let sysMonitorQueue = DispatchQueue(label: "utilix.monitors.system", qos: .utility)
    private var sysLastNetCounters: (up: UInt64, down: UInt64)? = nil
    private var sysLastNetAt: Date? = nil

    /// getifaddrs byte counters summed over up, non-loopback interfaces.
    /// Thin libc walk (no spawn, no permission); nil when unreadable.
    private static func interfaceByteCounters() -> (up: UInt64, down: UInt64)? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var up: UInt64 = 0
        var down: UInt64 = 0
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let flags = current.pointee.ifa_flags
            let isUp = (flags & UInt32(IFF_UP)) != 0 && (flags & UInt32(IFF_LOOPBACK)) == 0
            if isUp, let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_LINK),
               let data = current.pointee.ifa_data {
                let stats = data.assumingMemoryBound(to: if_data.self).pointee
                down += UInt64(stats.ifi_ibytes)
                up += UInt64(stats.ifi_obytes)
            }
            cursor = current.pointee.ifa_next
        }
        return (up, down)
    }

    /// One sampling pass (pane ticker + Refresh call this; never main).
    ///
    /// CPU, memory, disk and the process list are read from the kernel in-process
    /// (SystemSampler). This used to spawn `top`, `df` and `ps` on every tick,
    /// which measured the cost of starting `top` more than the machine (audit
    /// batch 4 removed the same pattern from the battery leg). Network counters
    /// were always native (getifaddrs) and stay that way.
    func updateSystemMonitor() {
        let sample = SystemSampler.shared.sample()
        let cpu = sample.cpuPercent
        let mem = SysMonitorEngine.MemoryInfo(usedGB: sample.memoryUsedGB,
                                              totalGB: sample.memoryTotalGB)
        let disk = (usedPercent: sample.diskUsedPercent,
                    available: sample.diskAvailableBytes.map(SysMonitorEngine.byteText))
        let top = sample.topProcesses
        let counters = Self.interfaceByteCounters()
        let now = Date()
        var upStr: String? = nil
        var downStr: String? = nil
        if let counters, let last = sysLastNetCounters, let lastAt = sysLastNetAt,
           let rates = SysMonitorEngine.throughput(prevBytes: last, prevAt: lastAt,
                                                   curBytes: counters, curAt: now) {
            upStr = SysMonitorEngine.rateString(rates.up)
            downStr = SysMonitorEngine.rateString(rates.down)
        }
        if let counters {
            sysLastNetCounters = counters
            sysLastNetAt = now
        }
        let thermal = SysMonitorEngine.thermalLabel(ProcessInfo.processInfo.thermalState)
        let cpuRounded = cpu.map { ($0 * 10).rounded() / 10 }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.sysCPUPercent != cpuRounded { self.sysCPUPercent = cpuRounded }
            if self.sysMemUsedGB != mem.usedGB { self.sysMemUsedGB = mem.usedGB }
            if self.sysMemTotalGB != mem.totalGB { self.sysMemTotalGB = mem.totalGB }
            if self.sysDiskUsedPercent != disk.usedPercent { self.sysDiskUsedPercent = disk.usedPercent }
            if self.sysDiskAvailable != disk.available { self.sysDiskAvailable = disk.available }

            if let upStr, self.sysNetUp != upStr { self.sysNetUp = upStr }
            if let downStr, self.sysNetDown != downStr { self.sysNetDown = downStr }
            if self.sysThermal != thermal { self.sysThermal = thermal }
            if self.sysTopProcesses != top { self.sysTopProcesses = top }
        }
    }

    /// Manual Refresh entry (pane button + palette Enter): fans out
    /// off-main like every other manual probe.
    func refreshSystemMonitor() {
        sysMonitorQueue.async { [weak self] in self?.updateSystemMonitor() }
    }

    // MARK: - On-demand network diagnostics
    //
    // The probes live in NetworkDiagnostics.swift (same type, different file).
    // The two @Published properties below stay here: a stored property cannot
    // be declared in an extension.
    @Published var diagRunning = false
    @Published var diagOutput: String? = nil

    func updateLocalIP() {
        getLocalIP()
    }

    func fetchPublicIP() {
        guard let url = URL(string: "https://api.ipify.org") else { return }

        // 8s timeout: the shared session's 60s default used to leave the pane
        // on "Checking…" for a full minute offline.
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 8
        URLSession(configuration: config).dataTask(with: url) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let data, let ip = String(data: data, encoding: .utf8),
                   !ip.isEmpty, ip.count <= 45 {
                    let next = ip.trimmingCharacters(in: .whitespacesAndNewlines)
                    if self.publicIP != next { self.publicIP = next }
                    self.publicIPFetchedAt = Date()
                    self.lastKnownPublicIP = next
                    self.publicIPError = nil
                } else {
                    // Keep the last value that worked and say WHY it failed,
                    // instead of overwriting a real address with "Unavailable"
                    // and no explanation (audit NE1).
                    let status = (response as? HTTPURLResponse)?.statusCode
                    if self.lastKnownPublicIP != nil {
                        self.publicIP = self.lastKnownPublicIP ?? "Unavailable"
                    } else if self.publicIP == "Loading..." {
                        self.publicIP = "Unavailable"
                    }
                    if let error {
                        self.publicIPError = "Couldn't reach ipify.org: \(error.localizedDescription)"
                    } else if let status, status != 200 {
                        self.publicIPError = "ipify.org answered HTTP \(status)."
                    } else {
                        self.publicIPError = "ipify.org answered with something that is not an address."
                    }
                }
            }
        }.resume()
    }

    /// Manual retry for the public IP (the pane's Refresh and the error row's
    /// button), so the user does not have to wait for the 150 s tick.
    func retryPublicIP() {
        publicIPError = nil
        networkMonitorQueue.async { self.fetchPublicIP() }
    }

    // MARK: - Exchange Rates (palette currency converter)
    // Live rates for the palette's in-search currency conversion. Cached in
    // UserDefaults as {fetchedAt, rates}, never touches the keychain and is
    // only a read cache for a free public endpoint. Falls back to the engine's
    // embedded snapshot when no fresh cache exists; such results are labeled
    // approximate in the UI.

    private static let fxCacheKey = "utilix_fx_rates_cache_v1"
    private static let fxFreshWindow: TimeInterval = 7 * 24 * 3600
    private static let fxRefreshInterval: TimeInterval = 24 * 3600
    /// In-memory memo of the FX cache (parsed once, not per keystroke):
    /// the palette's converter path reads this on every body eval.
    private var fxMemo: (at: Date, rates: [String: Double], isLive: Bool)?
    /// In-flight FX refresh (no stacked dataTasks from rapid shows+Retry).
    private var fxRefreshInFlight = false

    /// Rates for palette conversions plus whether they came from a live fetch
    /// (fresh cache) rather than the offline snapshot. Memoized per process
    /// run of identical cache bytes (5-min TTL), the old code re-read +
    /// re-parsed UserDefaults JSON on every palette body eval.
    func cachedFXRates() -> (rates: [String: Double], isLive: Bool) {
        guard let data = UserDefaults.standard.data(forKey: Self.fxCacheKey) else {
            fxMemo = nil
            return (ConverterEngine.fallbackRatesUSD, false)
        }
        // Cheap identity: byte count + prefix hash avoids re-parsing when
        // the cache hasn't changed (it changes at most daily).
        if let memo = fxMemo,
           Date().timeIntervalSince(memo.at) < 300,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let fetched = obj["fetchedAt"] as? Double,
           Date().timeIntervalSince1970 - fetched < Self.fxFreshWindow {
            return (memo.rates, memo.isLive)
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fetched = obj["fetchedAt"] as? Double,
              let rates = obj["rates"] as? [String: Double],
              !rates.isEmpty,
              Date().timeIntervalSince1970 - fetched < Self.fxFreshWindow else {
            fxMemo = nil
            return (ConverterEngine.fallbackRatesUSD, false)
        }
        fxMemo = (at: Date(), rates: rates, isLive: true)
        return (rates, true)
    }

    /// Human age of the cached rates for the UI ("rates 3d old · Retry").
    /// Nil when fresh (<24h), nothing to explain then.
    func fxCacheAgeText() -> String? {
        guard let data = UserDefaults.standard.data(forKey: Self.fxCacheKey),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fetched = obj["fetchedAt"] as? Double else { return nil }
        let age = Date().timeIntervalSince1970 - fetched
        guard age >= Self.fxRefreshInterval else { return nil }
        let days = Int(age / 86400)
        if days >= 1 {
            return days == 1 ? "rates 1d old" : "rates \(days)d old"
        }
        let hours = Int(age / 3600)
        return hours <= 1 ? "rates 1h old" : "rates \(hours)h old"
    }

    /// Fetches live rates at most once a day. Safe to call on every palette
    /// show: it no-ops while a fresh cache exists.
    func refreshExchangeRatesIfStale() {
        refreshExchangeRates(force: false)
    }

    /// Forced refresh for the rates-age Retry affordance (bypasses the 24h
    /// gate; the 7-day freshness window still decides live vs snapshot).
    /// Single-flight: rapid palette shows + Retry taps share one dataTask.
    func refreshExchangeRates(force: Bool) {
        if !force,
           let data = UserDefaults.standard.data(forKey: Self.fxCacheKey),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let fetched = obj["fetchedAt"] as? Double,
           Date().timeIntervalSince1970 - fetched < Self.fxRefreshInterval {
            return
        }
        guard !fxRefreshInFlight else { return }
        fxRefreshInFlight = true
        guard let url = URL(string: "https://open.er-api.com/v6/latest/USD") else {
            fxRefreshInFlight = false
            return
        }
        // 15s ceiling: the shared session's 60s default used to hang the
        // single-flight flag (and the Retry row) for a full minute offline.
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 15
        URLSession(configuration: config).dataTask(with: url) { [weak self] data, response, _ in
            guard let self else { return }
            defer { self.fxRefreshInFlight = false }
            guard let data else { return }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ratesRaw = obj["rates"] as? [String: Any] else { return }
            var rates: [String: Double] = [:]
            for (code, v) in ratesRaw where code.count == 3 {
                if let d = v as? Double { rates[code.lowercased()] = d }
            }
            rates["usd"] = 1.0
            guard !rates.isEmpty else { return }
            let payload: [String: Any] = ["fetchedAt": Date().timeIntervalSince1970, "rates": rates]
            if let data = try? JSONSerialization.data(withJSONObject: payload) {
                UserDefaults.standard.set(data, forKey: Self.fxCacheKey)
            }
            DispatchQueue.main.async {
                self.fxRatesUpdatedAt = Date()
            }
        }.resume()
    }
    
    // MARK: - Speed Test
    /// Run token. Every callback from a finished run checks it before writing
    /// anything, so Stop and Re-run cannot be overwritten by a leg whose
    /// callback was already in flight (the transport is cancelled, but a
    /// progress block already queued on main still arrives).
    private var speedTestGeneration = 0
    /// The in-flight runner for the current generation. Cancel drops its
    /// URLSession tasks; there is no child process to kill, so Stop unsticks on
    /// the spot instead of waiting out a blocked `waitUntilExit`.
    private var activeSpeedTestRunner: SpeedTestRunner? = nil
    /// When the current run started: finishes past 15s notify (the user
    /// navigated away, the pane they left shows nothing otherwise).
    private var speedTestStartDate: Date? = nil
    /// Which stage is running ("Measuring latency", "Testing download",
    /// "Testing upload"), nil when idle. The pane shows this plus elapsed
    /// seconds instead of one static "Testing…" (audit SP1).
    @Published var speedTestPhase: String? = nil
    /// When the current run started, for the pane's elapsed readout.
    @Published var speedTestStartedAt: Date? = nil
    /// 0...1 across the whole run: the pane draws a real progress bar, which a
    /// curl child could not provide at all.
    @Published var speedTestFraction: Double = 0
    /// Throughput of the leg in flight, nil while it is warming up. Live
    /// feedback is what makes a 20-second run bearable.
    @Published var speedTestLiveMbps: Double? = nil
    /// Plain-language reason the last run did not measure anything (SP1: the
    /// pane used to show "Test failed" with no cause and no next step).
    @Published var speedTestError: String? = nil

    /// Stops a running test: the transport is cancelled, the UI unsticks now,
    /// and any progress or result still in flight is dropped by the generation
    /// check.
    func cancelSpeedTest() {
        speedTestGeneration += 1
        activeSpeedTestRunner?.cancel()
        activeSpeedTestRunner = nil
        isSpeedTestRunning = false
        speedTestPhase = nil
        speedTestStartedAt = nil
        speedTestStartDate = nil
        speedTestFraction = 0
        speedTestLiveMbps = nil
        speedTestError = nil
        lastSpeedTest = "Cancelled"
        lastUploadTest = "Cancelled"
    }

    func runSpeedTest() {
        guard !isSpeedTestRunning else { return }
        speedTestGeneration += 1
        let generation = speedTestGeneration
        speedTestStartDate = Date()
        speedTestStartedAt = speedTestStartDate
        speedTestPhase = SpeedTestPhase.latency.label
        speedTestFraction = 0
        speedTestLiveMbps = nil
        speedTestError = nil
        isSpeedTestRunning = true
        lastSpeedTest = "Testing..."
        lastUploadTest = "Testing..."
        // Cleared, not left over: the stat boxes and the gauge read these, and a
        // fresh run showing the previous run's numbers as if they were current
        // is worse than showing none (they read "-" until the legs report).
        lastDownloadMbps = 0
        lastUploadMbps = 0
        lastPingMs = 0

        let runner = SpeedTestRunner()
        activeSpeedTestRunner = runner
        runner.start(progress: { [weak self] progress in
            guard let self, self.speedTestGeneration == generation else { return }
            self.speedTestPhase = progress.phase.label
            self.speedTestFraction = progress.fraction
            self.speedTestLiveMbps = progress.liveMbps
        }, finish: { [weak self] outcome in
            guard let self, self.speedTestGeneration == generation else { return }
            self.activeSpeedTestRunner = nil
            self.isSpeedTestRunning = false
            self.speedTestPhase = nil
            self.speedTestStartedAt = nil
            self.speedTestLiveMbps = nil
            self.speedTestFraction = 0

            switch outcome {
            case .cancelled:
                // cancelSpeedTest already wrote the Cancelled state.
                break
            case .failed(let reason):
                self.speedTestError = reason
                self.lastSpeedTest = "Test failed"
                self.lastUploadTest = "Test failed"
                AppLog.append("speedtest failed")
            case .completed(let result):
                self.speedTestError = nil
                if let down = result.downMbps {
                    self.lastDownloadMbps = down
                    self.lastSpeedTest = String(format: "%.1f Mbps", down)
                } else {
                    self.lastDownloadMbps = 0
                    self.lastSpeedTest = "Test failed"
                }
                if let up = result.upMbps {
                    self.lastUploadMbps = up
                    self.lastUploadTest = String(format: "%.1f Mbps", up)
                } else {
                    self.lastUploadMbps = 0
                    self.lastUploadTest = "Test failed"
                }
                if let ping = result.pingMs { self.lastPingMs = ping }
                // Completed runs only: a cancelled or failed run never reaches
                // here, so history never logs a failure as a result.
                self.recordSpeedRun(downMbps: result.downMbps ?? 0,
                                    upMbps: result.upMbps ?? 0,
                                    pingMs: result.pingMs.map(Double.init))
            }

            // Long background run: the surface that started it is likely closed,
            // say so once instead of finishing silently. Gated by the user's
            // notification preference inside send.
            if let start = self.speedTestStartDate,
               Date().timeIntervalSince(start) > 15 {
                AppNotifications.send(title: "Speed test finished",
                                      body: "Down \(self.lastSpeedTest) · Up \(self.lastUploadTest)",
                                      sound: false)
            }
            self.speedTestStartDate = nil
        })
    }


    
    // MARK: - Speed history (last-30 runs, Tier-3 JSON)

    private static let speedHistoryKey = "utilix.speedHistory"

    private func loadSpeedRuns() {
        guard let data = UserDefaults.standard.data(forKey: Self.speedHistoryKey),
              let runs = try? JSONDecoder().decode([SpeedRun].self, from: data) else { return }
        speedRuns = runs
    }

    private func persistSpeedRuns() {
        guard let data = try? JSONEncoder().encode(speedRuns) else { return }
        UserDefaults.standard.set(data, forKey: Self.speedHistoryKey)
    }

    /// Records a completed run (cancelled/failed runs never reach here:
    /// callers gate on non-empty results). Cap + persist via didSet.
    private func recordSpeedRun(downMbps: Double, upMbps: Double, pingMs: Double?) {
        speedRuns = SpeedHistory.append(speedRuns,
                                        SpeedRun(date: Date(), downMbps: downMbps,
                                                 upMbps: upMbps, pingMs: pingMs))
    }

    /// Drops the run history (popover + palette surfaces). The last-result
    /// readout is untouched — history and latest are separate stores.
    func clearSpeedRuns() {
        speedRuns = []
    }

    // MARK: - Translate command runner (palette actions)
    //
    // Fills the session, opens the translate pane, and runs with the
    // current key/provider (mirrors the Services flow in AppDelegate,
    // which stays untouched). Empty input refuses with status text,
    // never a silent run. Palette stays open: progress lives in the pane.
    func runTranslateCommand(text: String, mode: TranslateMode) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard isTranslateEnabled else { return }
        guard APIKeyManager.shared.ensureUnlockedForChat() else {
            translateSession.sourceText = trimmed
            translateSession.mode = mode
            translateSession.error = "The vault is locked. Send a chat message once to unlock, or add a key in Settings → AI."
            CommandPaletteController.shared?.openPalette(at: .translate)
            return
        }
        translateSession.sourceText = trimmed
        translateSession.mode = mode
        translateSession.error = nil
        translateSession.onComplete = nil
        CommandPaletteController.shared?.openPalette(at: .translate)
        translateSession.run(apiKey: APIKeyManager.shared.currentAPIKey,
                             provider: APIKeyManager.shared.currentProvider ?? .openAI)
    }

    // MARK: - DevTools command runner (palette actions)
    //
    // Runs one registry tool over the clipboard, copies the result, and
    // notifies (truncated): commands have no result surface, so copy +
    // notify IS the output. Empty clipboard and tool errors refuse with
    // honest notifications, never silent no-ops. Pasteboard injectable so
    // tests prove the contract on a throwaway board (never .general).
    func runDevToolOnClipboard(toolID: String, pasteboard: NSPasteboard = .general) {
        guard let tool = DevTools.tools.first(where: { $0.id == toolID }) else { return }
        guard let input = pasteboard.string(forType: .string)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !input.isEmpty else {
            AppNotifications.send(title: tool.title, body: "Clipboard is empty.", sound: false)
            return
        }
        do {
            let output = try tool.run(input)
            copyToClipboard(output, addToHistory: false)
            AppNotifications.send(title: tool.title,
                                  body: String(output.prefix(120)),
                                  sound: false)
        } catch {
            AppNotifications.send(title: tool.title, body: error.localizedDescription, sound: false)
        }
    }

    // MARK: - Trash Management
    /// Trash item count. ONE rule everywhere (audit TR2): the number of
    /// top-level entries in `~/.Trash`, which is what the badge, the palette row
    /// and the empty-trash confirmation all show. The Finder osascript count
    /// used to feed the confirmation (it counts items INSIDE folders too) while
    /// the 10s poll fed the badge, so the two could disagree about the same
    /// Trash. The osascript count is gone: it also fired an Automation prompt
    /// on a 10s cadence.
    ///
    /// The 10s tick no longer enumerates on every fire: `~/.Trash`'s
    /// modification date is one `stat`, and the enumeration only runs when it
    /// moved (audit batch 4: 8,640 directory listings a day for a number that
    /// usually does not change).
    func updateTrashCount(force: Bool = false) {
        let stamp = trashDirectoryStamp()
        if !force, let stamp, let last = lastTrashDirectoryStamp, stamp == last {
            return
        }
        lastTrashDirectoryStamp = stamp
        publishTrashCount(trashCountViaFileManager())
    }

    /// Modification date of `~/.Trash`, nil when unreadable (then the poll
    /// enumerates: an unreadable stamp must not hide a real change).
    private func trashDirectoryStamp() -> Date? {
        let trashURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".Trash")
        return try? trashURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private func trashCountViaFileManager() -> Int {
        let trashURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".Trash")
        do {
            return try FileManager.default.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: nil).count
        } catch {
            return 0
        }
    }

    private func publishTrashCount(_ count: Int) {
        DispatchQueue.main.async { [weak self] in
            if self?.trashItemCount != count { self?.trashItemCount = count }
        }
    }

    /// True while an empty-trash run is in flight: the button disables with
    /// progress instead of staying armed for concurrent double-runs.
    @Published var isEmptyingTrash: Bool = false
    /// Last `~/.Trash` modification date seen by the poll (see updateTrashCount).
    private var lastTrashDirectoryStamp: Date?
    /// Last empty-trash failure, surfaced as an inline banner (was print-only).
    @Published var emptyTrashError: String? = nil

    func emptyTrash() {
        // Finder AppleScript + file fallback both run on the trash leg: the
        // osascript round-trip blocks, and this is invoked from button taps.
        guard !isEmptyingTrash else { return }
        isEmptyingTrash = true
        emptyTrashError = nil
        trashMonitorQueue.async { [weak self] in
            self?.emptyTrashInBackground()
        }
    }

    /// Closes an empty-trash run. `attempted` is how many items we tried to
    /// remove, so a partial failure can name the leftovers instead of reading
    /// as a clean finish (audit TR1: "it finished" and "it finished except
    /// three files" looked identical).
    private func finishEmptyTrash(errorMessage: String? = nil, attempted: Int? = nil) {
        let remaining = trashCountViaFileManager()
        var message = errorMessage
        if message == nil, remaining > 0 {
            let total = attempted.map { " of \($0)" } ?? ""
            message = "\(remaining)\(total) item\(remaining == 1 ? "" : "s") stayed in the Trash, they may be in use or protected."
        }
        DispatchQueue.main.async { [weak self] in
            self?.isEmptyingTrash = false
            self?.emptyTrashError = message
            if self?.trashItemCount != remaining { self?.trashItemCount = remaining }
        }
        lastTrashDirectoryStamp = trashDirectoryStamp()
    }

    private func emptyTrashInBackground() {
        // Use AppleScript to empty trash (handles permissions better)
        let process = Process()
        process.launchPath = "/usr/bin/osascript"
        process.arguments = ["-e", "tell application \"Finder\" to empty trash"]

        do {
            try runMonitorProcess(process)

            finishEmptyTrash()
        } catch {
            print("Failed to empty trash: \(error)")
            // Fallback: delete trash contents via FileManager (the old
            // `/bin/rm -rf ~/.Trash/*` never worked, exec without a shell
            // passes the glob literally, and -rf on a glob is unsafe).
            let trashURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".Trash")
            var failed = 0
            var attempted = 0
            if let items = try? FileManager.default.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: nil) {
                attempted = items.count
                for item in items {
                    do {
                        try FileManager.default.removeItem(at: item)
                    } catch {
                        failed += 1
                    }
                }
            } else {
                finishEmptyTrash(errorMessage: "Couldn't empty the Trash, Finder may need permission. Try again from Finder.")
                return
            }
            // Per-item report, not just a boolean: some items can be locked
            // while others delete cleanly (audit TR1).
            finishEmptyTrash(errorMessage: failed > 0
                ? "Couldn't remove \(failed) of \(attempted) items, they may be in use or protected."
                : nil,
                attempted: attempted)
        }
    }

    /// Re-reads the trash count from any thread (hops to the trash leg).
    private func refreshTrashCountFromBackground() {
        updateTrashCount(force: true)
    }
    
    // MARK: - Calendar Meetings (MeetingBar-pattern glance + join)
    @Published var upcomingMeetings: [CachedMeeting] = []
    /// When the last EventKit fetch published rows. Surfaced in the agenda so
    /// a stale cache reads as stale instead of empty (audit batch 8).
    @Published var meetingsRefreshedAt: Date? = nil
    /// All-day entries collapsed out of the row list (own OOO days and
    /// subscribed-holiday entries alike): one hint line, never meeting rows.
    @Published var collapsedAllDay: [CachedMeeting] = []
    /// Calendars for the picker, rebuilt on every fetch (identifiers stable).
    @Published var calendarChoices: [CalendarChoice] = []
    /// Tier 3 ephemeral pref (same bucket as `utilix_calendar_show_all`):
    /// user-unchecked calendar identifiers. Seeded once with the
    /// subscribed/birthday calendars so the "holiday I never added" spam is
    /// off by default; later user choices win forever after.
    static let calendarExcludedIDsKey = "utilix_calendar_excluded_ids"
    var calendarExcludedIDs: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.calendarExcludedIDsKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: Self.calendarExcludedIDsKey) }
    }
    /// Picker toggle: persist the choice, then refetch so rows/hints follow.
    /// Must run on main (refreshMeetings hops to background itself).
    /// Toggling ON is explicit intent: it may request EventKit access.
    func setCalendarEnabled(_ id: String, enabled: Bool) {
        var excluded = calendarExcludedIDs
        if enabled { excluded.remove(id) } else { excluded.insert(id) }
        calendarExcludedIDs = excluded
        refreshMeetings(requestAccessIfNeeded: enabled)
    }

    // MARK: - Public holidays (Google ICS, no permission needed)
    //
    // EventKit mirroring can never *provide* holidays (absent subscription
    // → nothing to enable), so the "Holidays · <country>" feed comes from
    // Google's public holiday ICS (HolidayICS: verified ids, disk cache per
    // year, offline grace). Converted into ordinary all-day CachedMeetings
    // with the virtual HolidayICS.calendarID, so grouping, caps, dedup,
    // and the Calendars picker work unchanged. Gated on the master
    // calendar toggle but NEVER on EventKit permission (holidays need none):
    // refreshHolidays runs before the auth switch in refreshMeetings.
    static let holidayCountryKey = "utilix_holiday_country"
    /// API-holiday hints for the current 7-day window (merged by the views
    /// with collapsedAllDay; empty when excluded or unfetched).
    @Published var holidayMeetings: [CachedMeeting] = []
    @Published var holidayState: HolidayState = .idle
    private var holidayFetchTask: URLSessionDataTask?

    /// Stored country code (uppercased, map-verified). Default: device
    /// region when covered, else US. The setter refetches on real change.
    /// Must run on main (refreshHolidays hops to background itself).
    var holidayCountry: String {
        get {
            let stored = (UserDefaults.standard.string(forKey: Self.holidayCountryKey) ?? "").uppercased()
            if HolidayICS.country(code: stored) != nil { return stored }
            return HolidayICS.defaultCountryCode(regionCode: Locale.current.regionCode)
        }
        set {
            let code = newValue.uppercased()
            guard HolidayICS.country(code: code) != nil, code != holidayCountry else { return }
            UserDefaults.standard.set(code, forKey: Self.holidayCountryKey)
            refreshHolidays(force: true)
        }
    }

    func setHolidayCountry(_ code: String) { holidayCountry = code }

    private func holidayChoice() -> CalendarChoice {
        let code = holidayCountry
        let name = HolidayICS.country(code: code)?.name ?? code
        return CalendarChoice(id: HolidayICS.calendarID, title: "Holidays · \(name)", kind: .holiday)
    }

    static func holidayCacheURL(countryCode: String, year: Int, base: URL) -> URL {
        base.appendingPathComponent("Holidays/\(HolidayICS.cacheFileName(countryCode: countryCode, year: year))")
    }

    /// Holiday refresh: cache-first paint, revalidate when older than 7
    /// days or forced. Safe to call from every refresh path (ticks,
    /// midnight, store changes, manual Refresh): the cache hit is a fast
    /// local parse and publishes are guarded (no-op when unchanged).
    func refreshHolidays(force: Bool = false) {
        guard isCalendarEnabled else { return }
        // Capture main-state synchronously (background block must not touch
        // @Published while main writes it).
        let country = holidayCountry
        let ekHints = collapsedAllDay
        let excluded = calendarExcludedIDs.contains(HolidayICS.calendarID)
        let year = Calendar.current.component(.year, from: Date())
        let now = Date()
        let windowStart = Calendar.current.startOfDay(for: now)
        let windowEnd = windowStart.addingTimeInterval(7 * 24 * 3600)
        let cacheURL = Self.holidayCacheURL(countryCode: country, year: year,
                                            base: MemoryManager.shared.appSupportURL)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            // Excluded feed: clear now (instant toggle feedback), no network.
            if excluded {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.holidayFetchTask?.cancel()
                    self.holidayFetchTask = nil
                    if !self.holidayMeetings.isEmpty { self.holidayMeetings = [] }
                    if self.holidayState != .idle { self.holidayState = .idle }
                }
                return
            }
            let cachedICS = try? String(contentsOf: cacheURL, encoding: .utf8)
            if let cachedICS {
                self.publishHolidays(ics: cachedICS, country: country,
                                     windowStart: windowStart, windowEnd: windowEnd, ekHints: ekHints)
            } else {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if self.holidayState != .loading { self.holidayState = .loading }
                }
            }
            let mtime = (try? FileManager.default.attributesOfItem(atPath: cacheURL.path))?[.modificationDate] as? Date
            let stale = mtime.map { Date().timeIntervalSince($0) > 7 * 86400 } ?? true
            guard force || cachedICS == nil || stale,
                  let url = HolidayICS.feedURL(countryCode: country) else { return }
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.holidayFetchTask?.cancel()
                self.holidayFetchTask = URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
                    guard let self else { return }
                    let ok = (response as? HTTPURLResponse)?.statusCode == 200
                        && (data?.isEmpty == false)
                    guard ok, let data, let ics = String(data: data, encoding: .utf8),
                          ics.contains("BEGIN:VCALENDAR") else {
                        // Offline grace: a stale cache already painted above
                        // and stays .ready; only a cache-less first run fails.
                        if cachedICS == nil {
                            DispatchQueue.main.async { [weak self] in
                                self?.holidayState = .failed(message: "Couldn't load holidays. Check your connection and retry.")
                            }
                        }
                        return
                    }
                    try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(),
                                                             withIntermediateDirectories: true)
                    try? ics.write(to: cacheURL, atomically: true, encoding: .utf8)
                    self.publishHolidays(ics: ics, country: country,
                                         windowStart: windowStart, windowEnd: windowEnd, ekHints: ekHints)
                }
                self.holidayFetchTask?.resume()
            }
        }
    }

    /// Parse → window → dedupe vs system hints → guarded main publish.
    /// Runs on the fetch queue; hops only to publish.
    private func publishHolidays(ics: String, country: String,
                                 windowStart: Date, windowEnd: Date,
                                 ekHints: [CachedMeeting]) {
        let name = HolidayICS.country(code: country)?.name ?? country
        let days = HolidayICS.parse(ics)
        let api = HolidayICS.dropDuplicates(
            HolidayICS.meetings(days, countryCode: country, countryName: name,
                                from: windowStart, to: windowEnd),
            against: ekHints)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.holidayMeetings != api { self.holidayMeetings = api }
            let ready = HolidayState.ready(count: api.count)
            if self.holidayState != ready { self.holidayState = ready }
        }
    }
    /// True after an explicit deny: rows explain + link Settings instead of
    /// blanking. Never true before the first prompt.
    @Published var calendarAccessDenied: Bool = false
    @Published var calendarError: String? = nil
    /// Minutes before a meeting the nudge fires (0 = off). Persisted, and read
    /// by the reminder loop below; the window used to be hardcoded to five
    /// minutes (audit batch 6).
    static let meetingReminderKey = "utilix_meeting_reminder_minutes"

    @Published var meetingReminderLeadMinutes: Int = {
        let stored = UserDefaults.standard.object(forKey: Utilities.meetingReminderKey) as? Int
        return stored ?? 5
    }() {
        didSet {
            let clamped = max(0, min(meetingReminderLeadMinutes, 60))
            if clamped != meetingReminderLeadMinutes {
                meetingReminderLeadMinutes = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Self.meetingReminderKey)
        }
    }

    /// Event IDs already nudged (memory-only per launch).
    private var meetingNotifiedIDs: Set<String> = []
    /// Event IDs whose live link was auto-copied. SEPARATE from the nudge
    /// set: a meeting warned at T-5min must still auto-copy when it goes
    /// live, sharing one ledger silently swallowed the copy.
    private var meetingLinkCopiedIDs: Set<String> = []
    private lazy var eventStore = EKEventStore()
    /// EKEventStoreChanged observer + debounce work item (teardown in
    /// stopRealTimeMonitoring / cleanup, monitors must never leak).
    private var calendarStoreObserver: NSObjectProtocol?
    private var calendarStoreDebounce: DispatchWorkItem?
    /// Midnight rollover + wake/clock observers (same teardown contract).
    private var calendarMidnightTimer: Timer?
    private var calendarWakeObserver: NSObjectProtocol?
    private var calendarClockObserver: NSObjectProtocol?

    /// One-shot refetch at the next midnight boundary, re-armed per fire.
    /// Pure interval math (unit-tested); the timer itself lives on main.
    /// A repeating 24h timer would drift off midnight; one-shots never do.
    nonisolated static func secondsUntilNextMidnight(from now: Date = Date(),
                                                     calendar: Calendar = .current) -> TimeInterval {
        let startOfToday = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) else { return 86400 }
        return max(1, tomorrow.timeIntervalSince(now))
    }

    private func scheduleCalendarMidnightRefresh() {
        calendarMidnightTimer?.invalidate()
        let interval = Self.secondsUntilNextMidnight()
        calendarMidnightTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            guard let self else { return }
            if self.isCalendarEnabled { self.refreshMeetings() }
            self.scheduleCalendarMidnightRefresh()
        }
    }

    /// Observes external calendar edits (Apple TN3153: EventKit posts
    /// EKEventStoreChanged on grant + every outside edit) and refetches
    /// debounced at 1s so a save-burst can't stampede the fetch. Gated on
    /// the feature toggle and access state, the refetch re-checks both.
    private func startCalendarStoreObserver() {
        guard calendarStoreObserver == nil else { return }
        calendarStoreObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: eventStore, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.calendarStoreDebounce?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.refreshMeetings() }
            self.calendarStoreDebounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
        }
    }

    private func stopCalendarStoreObserver() {
        if let observer = calendarStoreObserver {
            NotificationCenter.default.removeObserver(observer)
            calendarStoreObserver = nil
        }
        calendarStoreDebounce?.cancel()
        calendarStoreDebounce = nil
    }

    /// Pure gate for the EventKit access request (unit-tested): background
    /// ticks must never prompt — only an explicit user action (Refresh tap,
    /// picker toggle-ON, deliberate pane open) may request. Reads
    /// authorizationStatus (sync, prompt-free); never requests here.
    nonisolated static func shouldRequestCalendarAccess(
        status: EKAuthorizationStatus, explicitIntent: Bool) -> Bool {
        status == .notDetermined && explicitIntent
    }

    /// Fetches today + tomorrow into upcomingMeetings (main-hop at the end).
    /// The EventKit access request fires ONLY when requestAccessIfNeeded is
    /// true (explicit Refresh tap, picker toggle-ON, pane open with intent):
    /// background ticks (5-min, midnight, wake, store-change) and passive
    /// appears must never prompt without user action — they refresh holidays
    /// (permission-free) and silently skip EventKit while undetermined.
    func refreshMeetings(requestAccessIfNeeded: Bool = false) {
        guard isCalendarEnabled else { return }
        // Holidays need no EventKit permission: refresh before the auth
        // switch so denied/undetermined grants still get public holidays.
        refreshHolidays()
        let store = eventStore
        let status = EKEventStore.authorizationStatus(for: .event)
        switch status {
        case .authorized, .fullAccess:
            fetchMeetings(into: store)
        case .notDetermined:
            guard Self.shouldRequestCalendarAccess(status: status,
                                                   explicitIntent: requestAccessIfNeeded) else { return }
            requestCalendarAccess(into: store)
        case .denied, .restricted, .writeOnly:
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.calendarAccessDenied = true
                self.calendarError = "Calendar access denied, grant it in System Settings → Privacy & Security → Calendars."
                // The picker still offers public holidays (no permission
                // needed for those); EventKit rows stay empty.
                let holidaysOnly = [self.holidayChoice()]
                if self.calendarChoices != holidaysOnly { self.calendarChoices = holidaysOnly }
            }
        @unknown default:
            break
        }
    }

    private func requestCalendarAccess(into store: EKEventStore) {
        if #available(macOS 14, *) {
            store.requestFullAccessToEvents { [weak self] granted, _ in
                guard let self else { return }
                if granted {
                    self.fetchMeetings(into: store)
                } else {
                    DispatchQueue.main.async {
                        self.calendarAccessDenied = true
                        self.calendarError = "Calendar access denied, grant it in System Settings → Privacy & Security → Calendars."
                    }
                }
            }
        } else {
            store.requestAccess(to: .event) { [weak self] granted, _ in
                guard let self else { return }
                if granted {
                    self.fetchMeetings(into: store)
                } else {
                    DispatchQueue.main.async {
                        self.calendarAccessDenied = true
                        self.calendarError = "Calendar access denied, grant it in System Settings → Privacy & Security → Calendars."
                    }
                }
            }
        }
    }

    /// Subscribed (Holidays) + birthday calendars, by identifier. Seeded as
    /// excluded ONCE, the "holiday I never added" spam is off by default,
    /// but every later user choice wins forever after.
    private func defaultExcludedCalendarIDs(in calendars: [EKCalendar]) -> Set<String> {
        Set(calendars.lazy
            .filter { $0.type == .subscription || $0.type == .birthday || $0.isSubscribed }
            .map(\.calendarIdentifier))
    }

    /// First fetch with no stored choice seeds the defaults. Runs on the
    /// fetch queue, UserDefaults is thread-safe, no main-hop needed.
    private func seededExcludedCalendarIDs(defaults: Set<String>) -> Set<String> {
        if UserDefaults.standard.object(forKey: Self.calendarExcludedIDsKey) == nil {
            calendarExcludedIDs = defaults
            return defaults
        }
        return calendarExcludedIDs
    }

    private func fetchMeetings(into store: EKEventStore) {
        // Start of today → +7 days on a background queue; a 7-day EventKit
        // fetch is milliseconds (Itsycal fetches month ranges the same way)
        // but must never run on main during popover expand.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let now = Date()
            let start = Calendar.current.startOfDay(for: now)
            let end = start.addingTimeInterval(7 * 24 * 3600)
            let calendars = store.calendars(for: .event)
            let defaultExcluded = self.defaultExcludedCalendarIDs(in: calendars)
            let options = MeetingFilterOptions(
                excludedCalendarIDs: self.seededExcludedCalendarIDs(defaults: defaultExcluded))
            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
            // Ended events are dropped, timed or all-day: a 9am standup must
            // not linger at 2pm reading "now" (countdownText says "now" for
            // anything started), and must never earn a "starting now" nudge.
            let events = store.events(matching: predicate)
                .filter { $0.endDate > now }
            // Same Ordering>Dedup>Active/deleted contract every other
            // feature follows: per-fetch sets, identity by eventIdentifier.
            var rows: [CachedMeeting] = []
            var hints: [CachedMeeting] = []
            var externalIDs: [String: String] = [:]
            for event in events {
                let declined = event.attendees?.contains {
                    $0.isCurrentUser && $0.participantStatus == .declined
                } ?? false
                let tentative = event.attendees?.contains {
                    $0.isCurrentUser && ($0.participantStatus == .tentative || $0.participantStatus == .pending)
                } ?? false
                if let ext = event.calendarItemExternalIdentifier, !ext.isEmpty {
                    externalIDs[event.eventIdentifier] = ext
                }
                // Attendee names for the row detail line (cap 3, names only,
                // never emails; current user excluded).
                let attendeeNames = Array((event.attendees ?? [])
                    .filter { !$0.isCurrentUser }
                    .compactMap { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .prefix(3))
                let location = event.location?.trimmingCharacters(in: .whitespacesAndNewlines)
                // Calendar dot color (Itsycal parity): CGColor → sRGB hex,
                // nil when unconvertible (row falls back to no dot).
                let colorHex: String? = {
                    guard let nsColor = NSColor(cgColor: event.calendar.cgColor) else { return nil }
                    return ColorPickerPane.hexString(of: nsColor)
                }()
                switch MeetingAgenda.visibility(
                    isAllDay: event.isAllDay,
                    isDeclined: declined,
                    isCancelled: event.status == .canceled,
                    calendarID: event.calendar.calendarIdentifier,
                    options: options) {
                case .hidden: continue
                case .allDayHint:
                    hints.append(CachedMeeting(
                        eventID: event.eventIdentifier,
                        title: event.title ?? "(No title)",
                        start: event.startDate, end: event.endDate,
                        joinURL: nil,
                        calendarTitle: event.calendar.title,
                        calendarID: event.calendar.calendarIdentifier,
                        calendarColorHex: colorHex,
                        location: nil,
                        attendeeNames: [],
                        isTentative: false,
                        isAllDay: true,
                        timeZoneIdentifier: event.timeZone?.identifier))
                case .row:
                    rows.append(CachedMeeting(
                        eventID: event.eventIdentifier,
                        title: event.title ?? "(No title)",
                        start: event.startDate, end: event.endDate,
                        joinURL: CalendarMeetings.joinLink(
                            location: event.location,
                            notes: event.notes,
                            url: event.url),
                        calendarTitle: event.calendar.title,
                        calendarID: event.calendar.calendarIdentifier,
                        calendarColorHex: colorHex,
                        location: location?.isEmpty == true ? nil : location,
                        attendeeNames: attendeeNames,
                        isTentative: tentative,
                        isAllDay: false,
                        timeZoneIdentifier: event.timeZone?.identifier))
                }
            }
            // Dato rule: collapse cross-calendar duplicates (same meeting
            // synced to two accounts) before ordering + capping.
            let uniqueRows = MeetingAgenda.deduplicated(rows, externalIDs: externalIDs)
            // Glance order (live first): the old raw start-sort let a live
            // meeting hide behind a row whose countdown said "all day".
            let orderedRows = Array(MeetingAgenda.ordered(uniqueRows, now: now).prefix(40))
            let hintRows = Array(hints.sorted { $0.start < $1.start }.prefix(14))
            let choices = calendars
                .map { cal -> CalendarChoice in
                    let kind: CalendarChoice.Kind
                    if cal.type == .birthday { kind = .birthday }
                    else if cal.type == .subscription || cal.isSubscribed { kind = .subscribed }
                    else { kind = .regular }
                    return CalendarChoice(id: cal.calendarIdentifier, title: cal.title, kind: kind)
                }
                .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
                + [self.holidayChoice()]
            DispatchQueue.main.async {
                // Guarded publish: a 5-min tick with identical meetings used
                // to invalidate all 26 Utilities observers for nothing.
                if self.upcomingMeetings != orderedRows {
                    self.upcomingMeetings = orderedRows
                }
                // A completed fetch is a fresh cache whether or not the rows
                // changed: the agenda says "Updated 4 min ago" off this, and
                // an identical re-fetch must still move the clock.
                self.meetingsRefreshedAt = Date()
                if self.collapsedAllDay != hintRows {
                    self.collapsedAllDay = hintRows
                }
                if self.calendarChoices != choices {
                    self.calendarChoices = choices
                }
                if self.calendarAccessDenied { self.calendarAccessDenied = false }
                if self.calendarError != nil { self.calendarError = nil }
                // 5-minute warning, once per event per launch (MeetingBar
                // parity): refresh fires on pane-open + 5-min tick, so the
                // window naturally lands without its own timer. First sight
                // of a live meeting also auto-copies its join link, tracked
                // in its OWN ledger, the nudge insert above must not mark
                // the copy done, or warned meetings never auto-copy.
                for meeting in orderedRows where !meeting.isLive {
                    let mins = meeting.startsWithinMinutes
                    guard MeetingAgenda.shouldRemind(minutesUntilStart: mins,
                                                     leadMinutes: self.meetingReminderLeadMinutes,
                                                     alreadyNotified: self.meetingNotifiedIDs.contains(meeting.eventID))
                    else { continue }
                    self.meetingNotifiedIDs.insert(meeting.eventID)
                    // The category is what makes the nudge actionable: tapping it
                    // opens the Calendar pane, where Join is one keystroke. Without
                    // it the notification did nothing when clicked.
                    AppNotifications.send(title: meeting.title,
                                          body: MeetingAgenda.reminderBody(minutesUntilStart: mins),
                                          sound: false,
                                          category: .calendar)
                }
                for meeting in orderedRows where meeting.isLive {
                    guard let url = MeetingAgenda.autoCopyURL(
                        for: meeting, alreadyNotified: self.meetingLinkCopiedIDs) else { continue }
                    self.meetingLinkCopiedIDs.insert(meeting.eventID)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                }
            }
        }
    }

    // MARK: - Error Handling & Cleanup
    
    func cleanup() {
        print("🔄 Utilities cleanup initiated")
        // End keep-awake first: a quit must never leave a held assertion (the Mac
        // would stay awake until the timeout with no app left to stop it).
        stopKeepAwake()
        // A live capture must never outlive the app (SCKit keeps streaming
        // after the UI dies otherwise).
        screenRecorder.teardown()
        // Pinned screenshots are app-lifetime by design (they outlive the
        // editor session), so quit is the only place that closes them.
        PinnedScreenshotStore.shared.closeAll()
        stopCalendarStoreObserver()
        // Park WebKit BEFORE the flush + window close: in-flight provider
        // cookie/storage writes settle while the partition is still hot
        // (quit-time kill mid-write = relaunch logged-out everywhere).
        // parkAllPanes is @MainActor (WKWebView contract); cleanup runs on
        // main via applicationShouldTerminate/applicationWillTerminate, so
        // dispatch there instead of calling across the actor boundary.
        DispatchQueue.main.async {
            WebChatStore.shared.parkAllPanes()
        }
        flushPersistence()
        print("✅ Utilities cleanup completed")
    }
    
    func handleError(_ message: String, error: Error) {
        let errorMessage = """
        \(message)
        
        Error Details: \(error.localizedDescription)
        
        The operation failed but Utilix will continue running.
        """
        
        print("🚨 UTILITIES ERROR: \(message) - \(error)")
        
        DispatchQueue.main.async {
            // Simple error display
            let alert = NSAlert()
            alert.messageText = "Error"
            alert.informativeText = errorMessage
            alert.alertStyle = .warning
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }
    

    
    // MARK: - Default Browser Functions
    func refreshBrowsers() {
        browserQueue.async { [weak self] in
            self?.performBrowserScan(reportDefaultChange: false)
        }
    }
    
    /// Runs on `browserQueue` only. Scans once and hops to main to publish,
    /// so bundle discovery and the mappings table are never touched from two
    /// threads at once.
    private func performBrowserScan(reportDefaultChange: Bool) {
        guard !browserScanInFlight else { return }
        browserScanInFlight = true
        defer { browserScanInFlight = false }
        
        scanMappings = []
        let browsers = findInstalledBrowsers()
        let current = getCurrentDefaultBrowser()
        let mappings = Dictionary(scanMappings, uniquingKeysWith: { first, _ in first })
        let changed = reportDefaultChange && current != lastKnownDefaultBrowser
        if reportDefaultChange {
            lastKnownDefaultBrowser = current
        }
        
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.dynamicBrowserMappings = mappings
            // Guarded publish: the 5s poll used to invalidate all 26
            // Utilities observers even when nothing changed.
            if self.availableBrowsers != browsers {
                self.availableBrowsers = browsers
            }
            if reportDefaultChange {
                if changed && current != self.currentDefaultBrowser {
                    #if DEBUG
                    print("🎯 Default browser changed: \(self.currentDefaultBrowser ?? "None") → \(current ?? "None")")
                    #endif
                    self.currentDefaultBrowser = current
                    // A reported flip resolves any pending switch: confirmed
                    // (the pending browser won) or superseded (the user
                    // flipped elsewhere) — either way stop waiting for the
                    // dialog. "Keep …" dismissals flip nothing, so pending
                    // survives until its timeout instead.
                    if self.browserSwitchPending != nil {
                        self.browserSwitchPending = nil
                    }
                }
            } else {
                self.currentDefaultBrowser = current
            }
            // Per-poll chatter used to spam Console every 5s in release.
            #if DEBUG
            print("🔄 Browser refresh complete - Default: \(current ?? "None"), Available: \(browsers.count)")
            #endif
        }
    }
    
    private func setupBrowserAutoRefresh() {
        // Set up app activation observer. Named-target removal in
        // stopBrowserAutoRefresh covers these block observers too
        // (removeObserver(self, name:) matches any registration from self).
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            print("📱 App became active - refreshing browsers")
            self?.refreshBrowsers()
            // Returning from System Settings with a fresh Accessibility grant
            // auto-starts snippet expansion (no manual OFF→ON needed).
            self?.retrySnippetExpansionAfterActivation()
            self?.refreshPastePermissionNotice()
        }
        
        // Set up real-time Launch Services monitoring
        setupLaunchServicesMonitoring()
        
        print("✅ Browser auto-refresh setup complete")
    }
    
    private func setupLaunchServicesMonitoring() {
        guard !isMonitoringLaunchServices else { return }
        
        // Method 1: Monitor Launch Services directory for file system changes
        setupFileSystemMonitoring()
        
        // Method 2: Set up NSWorkspace notifications as backup
        setupWorkspaceNotifications()
        
        // Method 3: Lightweight polling as final fallback (every 5 seconds)
        setupLightweightPolling()
        
        isMonitoringLaunchServices = true
        print("👁️ Multi-layered Launch Services monitoring active")
    }
    
    private func setupFileSystemMonitoring() {
        let launchServicesPath = NSHomeDirectory() + "/Library/Preferences/com.apple.LaunchServices"
        let fileDescriptor = open(launchServicesPath, O_EVTONLY)
        
        guard fileDescriptor >= 0 else {
            print("⚠️ Could not monitor Launch Services directory, using backup methods")
            return
        }
        
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fileDescriptor,
            eventMask: [.write, .delete, .rename, .attrib],
            queue: DispatchQueue.global(qos: .background)
        )
        
        source.setEventHandler { [weak self] in
            print("📁 File system change in Launch Services detected")
            // Small delay to allow file operations to complete
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                self?.checkForDefaultBrowserChange()
            }
        }
        
        source.setCancelHandler {
            close(fileDescriptor)
        }
        
        source.resume()
        launchServicesMonitor = source
        print("✅ File system monitoring setup")
    }
    
    private func setupWorkspaceNotifications() {
        // Monitor for application launches/terminations which might affect default handlers
        NotificationCenter.default.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Check after a small delay to see if default changed
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self?.checkForDefaultBrowserChange()
            }
        }
        
        print("✅ Workspace notifications setup")
    }
    
    private func setupLightweightPolling() {
        // Final fallback, and now actually lightweight (audit batch 4): the tick
        // reads the HTTP handler only. It used to run findInstalledBrowsers()
        // plus a full mappings rebuild every 5 seconds, forever, for a value
        // that changes when the user changes it — which the three event paths
        // above (activate, app launch, Launch Services watch) already cover.
        browserRefreshTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            guard let self, self.isDefaultBrowserEnabled else { return }
            self.checkForDefaultBrowserChange()
        }

        print("✅ Lightweight polling setup (5s handler read)")
    }

    private func checkForDefaultBrowserChange() {
        // Runs on main (timer/workspace notifications), so the read is handed
        // to the serial browser queue instead of racing the background refresh.
        browserQueue.async { [weak self] in
            self?.performDefaultHandlerCheck()
        }
    }

    /// Bundle id the last cheap tick resolved, so an unchanged handler costs
    /// one Launch Services read and nothing else.
    private var lastKnownHandlerBundleId: String?

    /// Cheap tick: one Launch Services handler read, published only on change.
    /// A handler the mappings cannot name yet (a browser installed since the
    /// last full scan) escalates to the full scan, so the name is never stale
    /// or missing. Runs on `browserQueue`.
    private func performDefaultHandlerCheck() {
        guard let bundleId = currentDefaultBrowserBundleId() else { return }
        // Unchanged handler: no name resolution, no main hop, no publish.
        guard bundleId != lastKnownHandlerBundleId else { return }
        let known = DispatchQueue.main.sync { dynamicBrowserMappings.values.contains(bundleId) }
            || Self.staticBrowserBundleIds.values.contains(bundleId)
        guard known else {
            performBrowserScan(reportDefaultChange: true)
            return
        }
        lastKnownHandlerBundleId = bundleId
        let current = getDisplayNameForBundleId(bundleId)
        lastKnownDefaultBrowser = current
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if current != self.currentDefaultBrowser {
                self.currentDefaultBrowser = current
                // The pending-dialog resolver: a flip means the OS dialog was
                // confirmed or superseded, either way stop waiting.
                self.browserSwitchPending = nil
            }
        }
    }

    /// Bundle id of the current HTTP handler (nil when unreadable).
    private func currentDefaultBrowserBundleId() -> String? {
        guard let httpURL = URL(string: "http://example.com"),
              let defaultAppURL = NSWorkspace.shared.urlForApplication(toOpen: httpURL),
              let bundle = Bundle(url: defaultAppURL) else { return nil }
        return bundle.bundleIdentifier
    }
    
    private func stopBrowserAutoRefresh() {
        // Stop file system monitoring
        if let monitor = launchServicesMonitor {
            monitor.cancel()
            launchServicesMonitor = nil
            print("🛑 File system monitoring stopped")
        }

        // Stop polling timer
        browserRefreshTimer?.invalidate()
        browserRefreshTimer = nil
        print("🛑 Polling timer stopped")

        // Remove all observers (named-target removal matches the block
        // observers registered in setupBrowserAutoRefresh, R5).
        NotificationCenter.default.removeObserver(self, name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        print("🛑 Workspace notifications removed")

        isMonitoringLaunchServices = false
        print("✅ All browser monitoring stopped")
    }

    /// Re-arms browser monitoring after a settings reset cleared the
    /// feature toggle state. No-op while already monitoring (guard lives
    /// in setupLaunchServicesMonitoring); safe to call unconditionally
    /// from reset paths.
    func restartBrowserAutoRefreshIfNeeded() {
        guard !isMonitoringLaunchServices else { return }
        setupBrowserAutoRefresh()
    }
    
    private func findInstalledBrowsers() -> [String] {
        // Use modern NSWorkspace API to find browsers
        guard let httpURL = URL(string: "http://example.com") else {
            return ["Safari"]
        }

        let appURLs = NSWorkspace.shared.urlsForApplications(toOpen: httpURL)
        var browsers: [String] = []

        // Inverted single source (display names for bundle ids).
        let bundleToDisplayName = Dictionary(uniqueKeysWithValues:
            Self.staticBrowserBundleIds.map { ($1, $0) })
        
        for appURL in appURLs {
            if let bundle = Bundle(url: appURL),
               let bundleId = bundle.bundleIdentifier {
                
                // Try to get display name from our mapping
                if let displayName = bundleToDisplayName[bundleId] {
                    browsers.append(displayName)
                    // Store the reverse mapping for later use
                    self.storeBrowserMapping(displayName: displayName, bundleId: bundleId)
                    print("Found browser via NSWorkspace: \(displayName) (\(bundleId))")
                } else {
                    // For unknown bundle IDs, try to get app name from bundle
                    if let displayName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? 
                                       bundle.object(forInfoDictionaryKey: "CFBundleName") as? String {
                        browsers.append(displayName)
                        // Store the reverse mapping for setting as default later
                        self.storeBrowserMapping(displayName: displayName, bundleId: bundleId)
                        print("Found unknown browser: \(displayName) (\(bundleId))")
                    }
                }
            }
        }
        
        // Remove duplicates and sort
        browsers = Array(Set(browsers)).sorted()
        
        // Ensure Safari is always available as fallback
        if browsers.isEmpty {
            browsers = ["Safari"]
        }
        
        print("Total browsers found via NSWorkspace: \(browsers.count) - \(browsers)")
        return browsers
    }
    
    private func storeBrowserMapping(displayName: String, bundleId: String) {
        // Queue-local during the scan; published to the main-thread dictionary
        // in performBrowserScan's completion.
        scanMappings.append((displayName, bundleId))
    }
    
    private func getCurrentDefaultBrowser() -> String? {
        // Use modern NSWorkspace API to get current default browser
        guard let httpURL = URL(string: "http://example.com"),
              let defaultAppURL = NSWorkspace.shared.urlForApplication(toOpen: httpURL),
              let bundle = Bundle(url: defaultAppURL),
              let bundleId = bundle.bundleIdentifier else {
            print("Failed to get default HTTP handler")
            return nil
        }
        
        return getDisplayNameForBundleId(bundleId)
    }
    
    private func getDisplayNameForBundleId(_ bundleId: String) -> String {
        // First check this scan's discoveries, then a SNAPSHOT of the
        // main-thread dictionary (copied under no lock — this runs on
        // browserQueue and the live map is main-owned; iterating it here
        // was half the crash. A scan racing a publish may miss one fresh
        // pair and fall to the static table — self-heals next scan).
        let snapshot = DispatchQueue.main.sync { dynamicBrowserMappings }
        for (displayName, mappedBundleId) in scanMappings {
            if mappedBundleId == bundleId {
                print("🎯 Found display name for \(bundleId): \(displayName)")
                return displayName
            }
        }
        for (displayName, mappedBundleId) in snapshot {
            if mappedBundleId == bundleId {
                print("🎯 Found display name for \(bundleId): \(displayName)")
                return displayName
            }
        }

        // Then check static mappings (inverted single source).
        let staticBundleNames = Dictionary(uniqueKeysWithValues:
            Self.staticBrowserBundleIds.map { ($1, $0) })

        if let staticName = staticBundleNames[bundleId] {
            print("🎯 Found static name for \(bundleId): \(staticName)")
            return staticName
        }
        
        // Last resort: try to get app name from bundle
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId),
           let bundle = Bundle(url: appURL) {
            if let displayName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String {
                print("🎯 Found display name from bundle for \(bundleId): \(displayName)")
                return displayName
            }
            if let bundleName = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String {
                print("🎯 Found bundle name for \(bundleId): \(bundleName)")
                return bundleName
            }
        }
        
        print("⚠️ Fallback to bundle ID for: \(bundleId)")
        return bundleId
    }
    
    /// Last set-default-browser failure, shown inline in both browser panes
    /// (the LS calls used to fail print-only, clicking did nothing visible).
    @Published var browserError: String? = nil
    /// Browser awaiting the user's answer in macOS's system confirm dialog
    /// (LS returns "request sent", consent resolves later via the monitor).
    /// Cleared on confirm, on a flip elsewhere, on error, or after 90s
    /// (user dismissed with "Keep …"). Both panes show a pending row for it.
    @Published var browserSwitchPending: String? = nil
    /// Timeout guard: only the latest pending may clear itself. Main only
    /// (setDefaultBrowser + all publishes run on main by contract).
    private var browserPendingToken = UUID()

    func setDefaultBrowser(_ browserName: String) {
        print("🎯 Attempting to set default browser: \(browserName)")
        browserError = nil
        // A fresh tap replaces any pending switch (stale timeout included).
        browserPendingToken = UUID()
        browserSwitchPending = nil

        // Snapshot the mapping on MAIN (this runs on main from buttons AND
        // the agent tool): the filesystem fallback may run on browserQueue,
        // and the live dictionary must never be touched off-main (the
        // cross-thread read/write was a real EXC_BAD_ACCESS vector).
        let snapshot = dynamicBrowserMappings
        browserQueue.async { [weak self] in
            self?.setDefaultBrowserInBackground(browserName, snapshot: snapshot)
        }
    }

    /// browserQueue half of setDefaultBrowser: resolution (possibly slow
    /// Bundle/filesystem probing) + the LS call, error published on main.
    private func setDefaultBrowserInBackground(_ browserName: String, snapshot: [String: String]) {
        let bundleId = Self.bundleIdForDisplayName(browserName, dynamicMappings: snapshot)
        guard !bundleId.isEmpty else {
            print("❌ Could not find bundle ID for browser: \(browserName)")
            #if DEBUG
            print("📋 Available browsers: \(availableBrowsers)")
            #endif
            DispatchQueue.main.async { [weak self] in
                self?.browserError = "Couldn't find \(browserName), rescan and try again."
            }
            return
        }
        
        print("✅ Found bundle ID for \(browserName): \(bundleId)")
        
        // Verify the app actually exists at this bundle ID
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            print("✅ App verified at: \(appURL.path)")
        } else {
            print("⚠️ Warning: App not found for bundle ID: \(bundleId)")
        }
        
        // Simply call Launch Services API - let macOS handle everything (including the native dialog)
        let httpResult = LSSetDefaultHandlerForURLScheme("http" as CFString, bundleId as CFString)
        let httpsResult = LSSetDefaultHandlerForURLScheme("https" as CFString, bundleId as CFString)

        print("📡 Launch Services API results:")
        print("   HTTP: \(httpResult) (\(httpResult == 0 ? "SUCCESS" : "FAILED"))")
        print("   HTTPS: \(httpsResult) (\(httpsResult == 0 ? "SUCCESS" : "FAILED"))")

        let verdict = Self.browserSwitchVerdict(httpResult: httpResult, httpsResult: httpsResult)
        DispatchQueue.main.async { [weak self, browserName] in
            guard let self else { return }
            switch verdict {
            case .pendingConfirmation:
                // Either scheme accepted = the system dialog is (likely) up.
                // Consent resolves later; the monitor clears this on flip.
                print("🎉 Browser change request sent successfully - macOS dialog should appear")
                print("👁️ Launch Services monitor will detect the change automatically when user confirms")
                self.browserSwitchPending = browserName
                let token = UUID()
                self.browserPendingToken = token
                DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
                    guard let self, self.browserPendingToken == token,
                          self.browserSwitchPending == browserName else { return }
                    self.browserSwitchPending = nil
                }
            case .refused:
                // Both schemes rejected synchronously: no dialog will
                // appear (bad/stale bundle id — the copy says the fix).
                print("💥 Launch Services API failed - no dialog will appear")
                print("   This usually means the bundle ID is incorrect or the app isn't properly registered")
                self.browserSwitchPending = nil
                self.browserError = "macOS refused the switch for \(browserName). Open it once, then try again."
            }
        }
    }

    /// What an LS http/https result pair means. Either zero = macOS took
    /// the request and the confirm dialog decides (https-only calls are a
    /// known platform quirk that error while http succeeds — a split pair
    /// is pending, never refused). Both nonzero = rejected now, no dialog.
    /// Pure so the verdict never depends on timing (unit-tested).
    enum BrowserSwitchVerdict {
        case pendingConfirmation
        case refused
    }

    static func browserSwitchVerdict(httpResult: Int32, httpsResult: Int32) -> BrowserSwitchVerdict {
        (httpResult == 0 || httpsResult == 0) ? .pendingConfirmation : .refused
    }

    /// Well-known display-name → bundle-id table (single source; the scan's
    /// inline copy in findInstalledBrowsers must stay identical — pinned by
    /// test). Pure.
    static let staticBrowserBundleIds: [String: String] = [
        "Safari": "com.apple.Safari",
        "Chrome": "com.google.Chrome",
        "Edge": "com.microsoft.edgemac",
        "Firefox": "org.mozilla.firefox",
        "Brave": "com.brave.Browser",
        "Opera": "com.operasoftware.Opera",
        "Vivaldi": "com.vivaldi.Vivaldi",
        "Safari Technology Preview": "com.apple.SafariTechnologyPreview",
        "Arc": "company.thebrowser.Browser",
        "Tor Browser": "org.torproject.torbrowser",
        "Chromium": "org.chromium.Chromium",
    ]

    /// Resolution order: scan snapshot → static table → filesystem probe.
    /// Pure except the last-resort Bundle lookup (injectable via
    /// probeBundleId so the suite never touches the filesystem).
    /// NEVER reads the live dictionary: callers pass a main-thread
    /// snapshot (or [:] off-main) so the map is single-owner.
    /// Unit-tested (the cross-thread dictionary was the crash).
    static func bundleIdForDisplayName(_ displayName: String,
                                       dynamicMappings: [String: String] = [:],
                                       probeBundleId: (String) -> String? = Utilities.findBundleIdForApp) -> String {
        if let dynamic = dynamicMappings[displayName], !dynamic.isEmpty {
            return dynamic
        }
        if let staticId = staticBrowserBundleIds[displayName] {
            return staticId
        }
        return probeBundleId(displayName) ?? ""
    }

    /// Legacy entry kept for call-site compatibility: main-thread snapshot
    /// + static table, no filesystem probe (the probe now runs only on
    /// browserQueue via bundleIdForDisplayName). Never touches the live
    /// dictionary off-main — the crash was a main-thread write racing a
    /// browserQueue read; this path never writes at all.
    private func getBundleIdForDisplayName(_ displayName: String) -> String {
        Self.bundleIdForDisplayName(displayName, dynamicMappings: dynamicBrowserMappings,
                                    probeBundleId: { _ in nil })
    }

    /// Legacy filesystem probe (browserQueue only, via
    /// bundleIdForDisplayName's injectable seam — never call directly from
    /// main).
    private static func findBundleIdForApp(_ appName: String) -> String? {
        // Try common locations for applications
        let appPaths = [
            "/Applications/\(appName).app",
            "/System/Applications/\(appName).app",
            NSHomeDirectory() + "/Applications/\(appName).app"
        ]
        
        for appPath in appPaths {
            if let bundle = Bundle(path: appPath) {
                return bundle.bundleIdentifier
            }
        }
        
        // Try to find using NSWorkspace
        let workspace = NSWorkspace.shared
        if workspace.urlForApplication(withBundleIdentifier: "temp") != nil {
            // Get all applications
            if let apps = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: "/Applications"), 
                                                                       includingPropertiesForKeys: [.isApplicationKey], 
                                                                       options: [.skipsHiddenFiles]) {
                for appURL in apps {
                    if appURL.lastPathComponent.lowercased().contains(appName.lowercased().replacingOccurrences(of: " ", with: "")) {
                        if let bundle = Bundle(url: appURL) {
                            return bundle.bundleIdentifier
                        }
                    }
                }
            }
        }
        
        return nil
    }
    
    // MARK: - Mac Vision OCR Functions
    /// Synchronous pre-flight for the capture button: nil when capture can
    /// proceed, otherwise a human-readable reason. Lets callers surface
    /// permission/disabled states inline instead of failing silently.
    func macVisionAvailabilityError() -> String? {
        guard isMacVisionEnabled else {
            return "Mac Vision is disabled"
        }
        guard checkScreenRecordingPermission() else {
            return "Screen recording permission required. Grant it in System Settings > Privacy & Security > Screen Recording."
        }
        return nil
    }

    /// True when the ONLY Mac Vision blocker is Screen Recording (feature
    /// on, grant missing): the tap may fire the one-shot OS prompt.
    /// False covers toggled-off and granted states (no prompt wanted).
    /// Lets panes prompt-then-explain instead of explaining-only.
    func macVisionPermissionBlocked() -> Bool {
        Self.macVisionPermissionBlocked(isEnabled: isMacVisionEnabled,
                                        granted: checkScreenRecordingPermission())
    }

    /// Pure rule behind macVisionPermissionBlocked (unit-tested): prompt
    /// only for on-but-ungranted; toggled-off must never sheet.
    nonisolated static func macVisionPermissionBlocked(isEnabled: Bool, granted: Bool) -> Bool {
        isEnabled && !granted
    }

    /// What a Mac Vision summon means right now. One rule for every surface
    /// (⌥X, the palette row, the pane button): a capture already running
    /// means STOP. Pure so the rule is pinned by test, because each surface
    /// used to improvise — ⌥X was silently ignored mid-capture (the only exit
    /// was Esc) and the palette's command row never started OR stopped one.
    enum MacVisionToggle: Equatable { case start, stop }
    nonisolated static func macVisionToggle(isCapturing: Bool) -> MacVisionToggle {
        isCapturing ? .stop : .start
    }

    /// One-press Mac Vision for a surface that dismisses itself around the
    /// capture (palette command, menu row): starts a capture in the stored
    /// mode (or the explicit mode, when given) and reports a failure as a
    /// notification, because the surface that would have shown the reason
    /// inline is hidden by then. A cancel stays quiet (the user chose it)
    /// and success copies as usual.
    func startMacVisionCaptureAndReport(mode: MacVisionCaptureMode? = nil) {
        switch Self.macVisionToggle(isCapturing: isMacVisionCapturing) {
        case .stop:
            cancelMacVisionCapture()
            return
        case .start:
            break
        }
        if let unavailable = macVisionAvailabilityError() {
            if macVisionPermissionBlocked() { _ = Self.ensureScreenCapturePrompt() }
            AppNotifications.send(title: "Mac Vision", body: unavailable, sound: false)
            return
        }
        startMacVisionCapture(mode: mode) { [weak self] result in
            self?.reportMacVisionFailure(result)
        }
    }

    /// Failure reporting shared by the one-press paths: silent for success and
    /// for a cancel (the user chose it), a notification otherwise.
    nonisolated static func macVisionFailureMessage(for result: String) -> String? {
        guard !result.hasPrefix("✅") else { return nil }
        guard !result.localizedCaseInsensitiveContains("cancel") else { return nil }
        return result.replacingOccurrences(of: "❌ ", with: "")
    }

    func reportMacVisionFailure(_ result: String) {
        guard let body = Self.macVisionFailureMessage(for: result) else { return }
        AppNotifications.send(title: "Mac Vision", body: body, sound: false)
    }

    // MARK: - Summoning surface lifecycle
    //
    // The palette and the popover asked for this: a Mac Vision selection is the
    // user looking at their screen, so the surface that summoned it gets out of
    // the way BEFORE the overlay goes up, and comes back when the capture ends
    // (success, cancel or the 2-minute timeout), so the result lands on the pane
    // the user came from instead of on a closed panel. Each surface supplies its
    // own dismiss/restore closures, so this stays UI-free.

    /// A surface that steps aside for a selection and returns after it.
    struct MacVisionSurfaceReturn {
        let dismiss: () -> Void
        let restore: () -> Void
    }

    /// Held only while a surface-summoned capture is live. Nil for the hotkey,
    /// the menu row and the agent tool, which hide nothing.
    private var macVisionSurfaceReturn: MacVisionSurfaceReturn?

    /// Pure (unit-tested): a surface only steps aside when the capture will
    /// actually start. A refusal (no Screen Recording, or a capture already
    /// live) leaves the pane where it is, because that pane is what shows the
    /// reason.
    nonisolated static func macVisionDismissesSurface(availabilityError: String?,
                                                      isCapturing: Bool) -> Bool {
        availabilityError == nil && !isCapturing
    }

    /// Registers the surface to put back. Exposed for the tests and the probe:
    /// the lifecycle itself is a runtime property (it needs a real overlay).
    func registerMacVisionSurfaceReturn(_ surface: MacVisionSurfaceReturn?) {
        macVisionSurfaceReturn = surface
    }

    /// Mac Vision for a surface that gets out of the way (palette, popover).
    /// The dismiss runs before the overlay; the restore runs when the capture
    /// ends, whatever the outcome.
    func startMacVisionCapture(dismissingSurface dismiss: @escaping () -> Void,
                               restoringSurface restore: @escaping () -> Void,
                               mode: MacVisionCaptureMode? = nil,
                               completion: @escaping (String) -> Void = { _ in }) {
        let availability = macVisionAvailabilityError()
        guard Self.macVisionDismissesSurface(availabilityError: availability,
                                            isCapturing: isMacVisionCapturing) else {
            // Nothing to step aside for: either the reason is already on the
            // pane, or the pane's own toggle turns this press into a Stop.
            if let availability { completion(availability) }
            return
        }
        macVisionSurfaceReturn = MacVisionSurfaceReturn(dismiss: dismiss, restore: restore)
        dismiss()
        startMacVisionCapture(mode: mode, completion: completion)
    }

    func startMacVisionCapture(mode: MacVisionCaptureMode? = nil, completion: @escaping (String) -> Void) {
        if let unavailable = macVisionAvailabilityError() {
            completion(unavailable)
            return
        }
        // Nil means "whatever the user picked in Settings / the pane".
        let mode = mode ?? macVisionCaptureMode
        // Re-entrancy: double ⌥X / double-click used to stack overlays,
        // monitors, and timeouts, Esc then killed only the top one.
        guard !isMacVisionCapturing else {
            completion(mode == .fullScreen
                ? "A capture is already in progress, press Esc to cancel."
                : "A capture is already in progress, select an area or press Esc first.")
            return
        }
        
        print("🔥 Mac Vision: Starting OCR capture with comprehensive debugging")
        
        // Remember the app that owns the screen before the overlay steals
        // focus, so we can hand control back when capture finishes. Ignore
        // Utilix itself (palette/popover triggers) so we never "restore" to a
        // menu-bar app.
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.bundleIdentifier != Bundle.main.bundleIdentifier {
            macVisionPreviousFrontmostApp = frontmost
        }
        print("🔥 Mac Vision: Checking system requirements...")
        
        // Check screen recording permission first (TCC preflight: works
        // on fullscreen Spaces, unlike the old main-display pixel probe).
        // On deny, fire the system prompt too (it was staying buried) —
        // the inline string still tells where to flip it manually.
        guard checkScreenRecordingPermission() else {
            print("❌ Mac Vision: Screen recording permission not granted")
            requestScreenRecordingPermission()
            completion("Screen recording permission required. Please check System Settings > Privacy & Security > Screen Recording.")
            return
        }
        print("✅ Screen recording permission verified")
        
        // Test basic OCR functionality first
        testBasicOCRFunctionality { [weak self] isWorking in
            guard let self else { return }
            if !isWorking {
                completion("Vision framework OCR test failed - check system compatibility")
                return
            }
            
            print("✅ Basic OCR functionality verified")
        
            // Block quit while the capture is live.
            MacVisionGuard.begin()
            
            // Set up global escape key monitoring
            self.setupGlobalEscapeMonitoring()
            
            self.isMacVisionCapturing = true

            // Safety timeout for the whole operation (2 minutes). Stored so
            // completion cancels it: the old bare asyncAfter had no handle
            // and fired cancelMacVisionCapture into whatever ran next.
            let timeout = DispatchWorkItem { [weak self] in
                if self?.isMacVisionCapturing == true {
                    print("⏰ Mac Vision operation timed out after 2 minutes")
                    self?.cancelMacVisionCapture()
                }
            }
            self.macVisionTimeout?.cancel()
            self.macVisionTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: timeout)
            
            // Run everything in background to avoid blocking UI with proper cleanup.
            // Identity guard: a cancel/timeout owns its session, a late OCR
            // result after cancel must not overwrite "Capture cancelled"
            // with a stale success (or deliver text the user cancelled).
            let sessionID = UUID()
            self.macVisionSessionID = sessionID
            self.performScreenCaptureAndOCR(mode: mode) { [weak self] result in
                guard let self = self else {
                    print("❌ Mac Vision: Self deallocated during OCR")
                    return
                }

                // Ensure all cleanup happens on main thread
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }

                guard self.macVisionSessionID == sessionID else {
                    print("🔥 Mac Vision: late result after cancel/timeout, dropped")
                    return
                }
                self.macVisionSessionID = nil
                self.isMacVisionCapturing = false
                // Success owns its timeout: a finished capture must not
                // leave the watchdog armed for a later session.
                self.macVisionTimeout?.cancel()
                self.macVisionTimeout = nil
                self.lastMacVisionResult = result
                
                // Comprehensive cleanup for proper focus reset
                self.performCompleteMacVisionCleanup()
                
                print("🔥 Mac Vision: OCR capture completed - \(result)")
                    
                    // Add small delay to ensure all cleanup completes before completion
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                completion(result)
                    }
                }
            }
        }
    }
    
    // MARK: - Screen Recording Permission Management
    /// Preflight via the TCC API itself (proven pattern: session-replay
    /// apps, Remarc plan). The old CGDisplayCreateImage(main display)
    /// probe false-negatived off the main desktop — a fullscreen Space
    /// read as "denied" even with the grant, failing closed before
    /// ScreenCaptureKit (which IS fullscreen-capable) was ever reached.
    private func checkScreenRecordingPermission() -> Bool {
        if #available(macOS 10.15, *) {
            let granted = CGPreflightScreenCaptureAccess()
            if granted {
                print("✅ Screen recording permission granted (TCC preflight)")
            } else {
                print("❌ Screen recording permission not granted (TCC preflight)")
            }
            return granted
        }
        return true // Assume permission on older macOS versions
    }

    /// Process-local guard: the Screen Recording sheet, like the AX sheet,
    /// shows once per process — later denied taps go straight to guidance
    /// (the OS no-ops repeats anyway). Internal so tests can reset it.
    static var didRequestScreenCaptureThisProcess = false
    static func resetScreenCapturePromptGuardForTests() {
        didRequestScreenCaptureThisProcess = false
    }

    /// One-shot OS prompt (mirrors ensureTrustedPrompt): sheets at most
    /// once per process, then silent re-checks. Returns live preflight.
    /// Call lazily from capture features, never at launch.
    @discardableResult
    static func ensureScreenCapturePrompt() -> Bool {
        if #available(macOS 10.15, *) {
            if CGPreflightScreenCaptureAccess() { return true }
        } else {
            return true
        }
        guard !didRequestScreenCaptureThisProcess else { return false }
        didRequestScreenCaptureThisProcess = true
        if #available(macOS 10.15, *) {
            _ = CGRequestScreenCaptureAccess()
            return CGPreflightScreenCaptureAccess()
        }
        return true
    }

    /// Fires the system Screen Recording prompt (no-op when already
    /// decided — the inline string still tells where to flip it manually).
    /// Called on the denied path so the prompt actually appears instead of
    /// staying buried on another Space. One-shot per process (see above).
    private func requestScreenRecordingPermission() {
        _ = Self.ensureScreenCapturePrompt()
    }
    
    // The AppleScript that used to live here drove System Settings through UI
    // scripting (System Events clicking buttons by name): it needed
    // Accessibility itself, spent ~4s in scripted delays, and broke on every
    // System Settings redesign. Nothing called it — the denial paths deep-link
    // the pane instead (PermissionCallout), which is what the user needed from
    // it anyway.

    // MARK: - Global Key Monitoring for Mac Vision
    private func setupGlobalEscapeMonitoring() {
        cleanupGlobalEscapeMonitoring() // Clean up any existing monitor
        
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // ESC key
                print("🚨 Global ESC detected - cancelling Mac Vision capture")
                DispatchQueue.main.async {
                    self?.cancelMacVisionCapture()
                }
            }
        }
        print("✅ Global escape key monitoring enabled")
    }
    
    private func cleanupGlobalEscapeMonitoring() {
        if let monitor = globalKeyMonitor {
            NSEvent.removeMonitor(monitor)
            globalKeyMonitor = nil
            print("🧹 Global escape key monitoring disabled")
        }
    }
    
    private func performCompleteMacVisionCleanup() {
        print("🧹 Performing complete Mac Vision cleanup for focus reset...")
        
        // 1. Clean up global escape monitoring
        cleanupGlobalEscapeMonitoring()
        
        // 2. Release the quit block
        MacVisionGuard.end()
        
        // 3. Force cleanup any lingering overlays
        currentSelectionOverlay?.forceCleanup()
        currentSelectionOverlay = nil
        
        // 4. Reset all Mac Vision state flags
        isMacVisionCapturing = false
        
        // 5. Force focus reset by ensuring no window is key
        DispatchQueue.main.async {
            // Release any window focus that might be stuck
            if let keyWindow = NSApplication.shared.keyWindow {
                if keyWindow.className.contains("Selection") || keyWindow.className.contains("Overlay") {
                    keyWindow.resignKey()
                }
            }
            
            // Hand focus back to the app the user was in when they triggered
            // the capture, but ONLY when it is not already frontmost, and
            // never activate this app here.
            //
            // This block used to activate Utilix whenever no previous app had
            // been recorded, which is every capture started from the palette
            // or popover (this app was frontmost at the start, so nothing was
            // recorded). An activation is the one thing Apple warns takes the
            // user off a fullscreen Space (forum thread 826308, the same
            // finding the overlay recipe is built on), so a capture ending
            // could move the user off the Space the selector had just
            // respected. The overlay no longer activates this app, so there is
            // nothing to hand back either: whoever was frontmost stays there.
            let previousApp = self.macVisionPreviousFrontmostApp
            self.macVisionPreviousFrontmostApp = nil
            let frontmostID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            if let previousApp, !previousApp.isTerminated,
               previousApp.bundleIdentifier != frontmostID {
                previousApp.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            }
            
            print("✅ Focus and window state reset completed")
        }

        // 6. Put back the surface that stepped aside for the selection (the
        // palette or the popover). Deferred one tick so it lands after the
        // overlay teardown above and after the focus hand-back queued in step 5:
        // a palette ordered in before its overlay is gone would come up behind
        // it. Every ending restores - success, cancel and timeout - because the
        // user asked for that surface and a cancel must not strand them on an
        // empty desktop.
        if let surface = macVisionSurfaceReturn {
            macVisionSurfaceReturn = nil
            DispatchQueue.main.async { surface.restore() }
        }

        print("🧹 Complete Mac Vision cleanup finished")
    }
    
    /// Cancels an in-flight screen-area capture (popover Stop button, ⌥X
    /// toggle-off). Runs the full overlay/focus cleanup path.
    func cancelMacVisionCapture() {
        print("🚨 Cancelling Mac Vision capture...")

        // Disarm the watchdog: an explicit cancel owns the timeout (the
        // completion path does the same on success).
        macVisionTimeout?.cancel()
        macVisionTimeout = nil
        // Invalidate the session: a late OCR result after this point drops
        // (identity guard) instead of overwriting "Capture cancelled".
        // isMacVisionCapturing flips in cleanup so the next capture can start.
        macVisionSessionID = nil
        isMacVisionCapturing = false

        // Set cancellation result
        lastMacVisionResult = "Capture cancelled"
        
        // Use comprehensive cleanup for consistency
        performCompleteMacVisionCleanup()
        
        print("✅ Mac Vision capture cancelled successfully")
    }
    
    // MARK: - Debug and Test Functions
    func debugMacVision() {
        print("🧪 =====  MAC VISION DEBUG SESSION =====")
        print("🧪 isMacVisionEnabled: \(isMacVisionEnabled)")
        print("🧪 isMacVisionCapturing: \(isMacVisionCapturing)")
        print("🧪 lastMacVisionResult: '\(lastMacVisionResult)'")
        
        // Test Vision framework with a simple image
        testVisionFramework()
    }
    
    private func testVisionFramework() {
        print("🧪 Testing Vision framework with sample image...")
        
        // Create a simple test image with known text
        guard let testImage = createTestImageWithText() else {
            print("❌ Failed to create test image")
            return
        }
        
        print("✅ Test image created (\(testImage.width)x\(testImage.height))")
        
        performOCR(on: testImage) { result in
            if result.isEmpty {
                print("❌ Vision framework test FAILED - no text detected")
            } else {
                // S8: synthetic fixture text ("Hello Vision Test"), length
                // only, same rule as user OCR (never log recognized text).
                print("✅ Vision framework test PASSED (\(result.count) chars)")
            }
        }
    }
    
    private func createTestImageWithText() -> CGImage? {
        let size = CGSize(width: 300, height: 100)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        
        guard let context = CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            print("❌ Failed to create graphics context")
            return nil
        }
        
        // Fill with white background
        context.setFillColor(CGColor.white)
        context.fill(CGRect(origin: .zero, size: size))
        
        // Draw black text
        context.setFillColor(CGColor.black)
        context.setStrokeColor(CGColor.black)
        
        let text = "Hello Vision Test"
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 18, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black
        ]
        
        let attributedString = NSAttributedString(string: text, attributes: attributes)
        let line = CTLineCreateWithAttributedString(attributedString)
        
        context.textPosition = CGPoint(x: 50, y: 40)
        CTLineDraw(line, context)
        
        return context.makeImage()
    }
    
    /// Pure clipboard policy for Mac Vision: replace by default; append
    /// (blank line between) when the user chose Append. Unit-tested.
    static func macVisionCombineClipboard(existing: String?, newText: String, append: Bool) -> String {
        let current = (existing ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard append, !current.isEmpty else { return newText }
        return current + "\n\n" + newText
    }

    /// Sends recognized text to the clipboard per the Replace/Append
    /// setting, and keeps the full text for preview + Copy. The pasteboard
    /// is injectable so tests can prove the policy on a throwaway board.
    /// Returns false when there is nothing to deliver (blank after
    /// Raw OCR text of the last capture (pre-postprocess). Re-cleaned when
    /// the Text-cleanup toggles flip, so users can fix a capture without
    /// re-selecting the area. Session-only (the cleaned text persists).
    private var lastMacVisionRawText: String = ""

    /// Re-applies the current postprocess options to the last raw capture
    /// and re-delivers (preview + persisted capture; clipboard intentionally
    /// untouched, re-cleaning must never clobber what the user copied
    /// since). No-op without a raw capture.
    func applyMacVisionPostprocessToLastCapture() {
        guard !lastMacVisionRawText.isEmpty else { return }
        let cleaned = OcrPostprocess.process(lastMacVisionRawText, options: macVisionPostprocessOptions)
        guard Self.macVisionShouldDeliver(cleaned) else { return }
        lastMacVisionText = cleaned
        persistence.saveLastCapture(cleaned)
    }

    /// Delivers OCR text to preview + persistence + clipboard (see contract
    /// above). Stashes the raw text first so the Text-cleanup toggles can
    /// re-clean without a re-capture.
    @discardableResult
    func deliverMacVisionText(_ text: String, to pasteboard: NSPasteboard = .general) -> Bool {
        lastMacVisionRawText = text
        // OCR post-pass (OcrPostprocess): de-hyphenate + layout per the
        // user's break preference before anything is stored or copied, so
        // history, preview, and clipboard all see cleaned text.
        let cleaned = OcrPostprocess.process(text, options: macVisionPostprocessOptions)
        // Gate on the POSTPROCESSED string: the old code gated raw text,
        // then trim-to-empty still wiped the clipboard to "".
        guard Self.macVisionShouldDeliver(cleaned) else { return false }
        lastMacVisionText = cleaned
        // Tier 2 file (not settings): capture persists across relaunch
        // without rewriting prefs + 64KB on every capture.
        persistence.saveLastCapture(cleaned)
        let existing = pasteboard.string(forType: .string)
        let combined = Self.macVisionCombineClipboard(existing: existing, newText: cleaned,
                                                      append: macVisionAppendToClipboard)
        guard Self.writeMacVisionResult(combined, to: pasteboard) else { return false }
        // Full monitor-baseline sync (both halves, like copyToClipboard):
        // our own OCR write must not look "new" to the 1s checkClipboard
        // tick. The old code synced content only, leaning on the equality
        // fallback, a re-copy of identical text then re-added + re-saved.
        lastClipboardContent = combined
        lastClipboardChangeCount = pasteboard.changeCount
        addToClipboardHistory(combined)
        return true
    }

    /// Gate before any OCR text reaches the clipboard: blank results
    /// (empty or whitespace-only) are capture misses, never content, they
    /// must not wipe the user's real clipboard. Unit-tested.
    static func macVisionShouldDeliver(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The raw pasteboard write, kept static so tests can run the exact
    /// write path headlessly. Returns false when the pasteboard refuses
    /// (server/sandbox failure used to be silent). Unit-tested.
    @discardableResult
    static func writeMacVisionResult(_ combined: String, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(combined, forType: .string)
    }

    private func performScreenCaptureAndOCR(mode: MacVisionCaptureMode, completion: @escaping (String) -> Void) {
        print("🔥 Starting Enhanced Mac Vision OCR process...")
        print("🔥 Using Apple Vision Framework with coordinate fix")

        // Full screen names its display in the result, so the user knows
        // which display was read on a multi-display desk. Resolved here,
        // on the same beat as the capture below.
        let fullScreenDisplayName = mode == .fullScreen ? macVisionCaptureScreen().localizedName : nil

        // Step 1: capture. Area shows the selection UI; full screen grabs
        // the whole display with no overlay. Step 2 (OCR + delivery) is
        // the same either way, so both paths feed the one handler below.
        let captureStep: (@escaping (MacVisionCaptureOutcome) -> Void) -> Void =
            mode == .fullScreen ? captureFullScreenForOCR : captureScreenArea
        captureStep { outcome in
            guard case .image(let screenImage) = outcome else {
                // Cancelled (Esc/close/timeout) says exactly that — never
                // the permission string. Genuine failures keep it.
                DispatchQueue.main.async {
                    if case .cancelled = outcome {
                        print("❌ Capture cancelled by user")
                        completion("Capture cancelled.")
                    } else {
                        print("❌ Failed to capture screen area")
                        completion(mode == .fullScreen
                            ? "Screen capture failed. Please ensure you have screen recording permission and try again."
                            : "Screen capture failed. Please ensure you have screen recording permission and try selecting a valid area.")
                    }
                }
                return
            }
            
            // Validate captured image dimensions
            let imageSize = CGSize(width: screenImage.width, height: screenImage.height)
            print("✅ Screen area captured successfully - Size: \(imageSize)")
            
            if screenImage.width < 20 || screenImage.height < 20 {
                print("❌ Captured image too small for reliable OCR")
                DispatchQueue.main.async {
                    completion("Selected area too small. Please select a larger area containing text.")
                }
                return
            }
            
            print("🔍 Starting Vision Framework text recognition...")
            
            // Step 2: Perform OCR on the captured image using Apple Vision Framework
            self.performOCR(on: screenImage) { recognizedText in
                DispatchQueue.main.async {
                    // Gate on the DELIVERED string (postprocessed): the raw
                    // gate used to pass, then trim-to-empty still overwrote
                    // the clipboard. deliverMacVisionText re-checks and
                    // returns false for blank-or-refused (never toasts ok).
                    let cleaned = OcrPostprocess.process(recognizedText, options: self.macVisionPostprocessOptions)
                    if Self.macVisionShouldDeliver(cleaned) {
                        print("✅ Vision OCR completed successfully (\(cleaned.count) characters)")
                        // (Preview text intentionally not logged: screen OCR
                        // can be passwords/messages, S8.)

                        // Step 3: Clipboard per the Replace/Append setting
                        // (plus full text kept for preview + Copy).
                        if self.deliverMacVisionText(recognizedText) {
                            // Provide concise success feedback for on-screen toast
                            let charCount = cleaned.count
                            let how = self.macVisionAppendToClipboard ? "appended to" : "copied to"
                            let whereFrom = fullScreenDisplayName.map { " · Full screen: \($0)" } ?? ""
                            completion("✅ Text \(how) clipboard (\(charCount) characters)\(whereFrom)")
                        } else {
                            print("❌ Clipboard refused the OCR text")
                            completion("❌ Recognized text, but the clipboard refused it, try Copy from the preview.")
                        }
                    } else {
                        print("❌ Vision OCR completed but no text detected")
                        // Fresh miss clears EVERYTHING, including the raw
                        // text + persisted capture: otherwise flipping a
                        // Text-cleanup toggle re-applies the previous
                        // success's raw and resurrects it under a "No text
                        // found" UI (ghost), including across relaunch.
                        self.lastMacVisionRawText = ""
                        self.persistence.clearLastCapture()
                        self.lastMacVisionText = ""
                        self.lastMacVisionResult = "No text found"
                        // Non-English text with the default en+locale set
                        // reads as empty: point at the All-languages toggle
                        // (Mac Vision pane) instead of a dead end.
                        let langHint = UserDefaults.standard.bool(forKey: "utilix_macvision_all_languages")
                            ? "" : " (non-English? turn on All languages in the Mac Vision pane)"
                        completion(mode == .fullScreen
                            ? "❌ No text found on this display\(langHint)"
                            : "❌ No text found - try selecting clearer text\(langHint)")
                    }
                }
            }
        }
    }
    
    private func captureScreenArea(completion: @escaping (MacVisionCaptureOutcome) -> Void) {
        print("📸 Starting screen area selection...")

        // Create a screen capture overlay for area selection
        captureScreenAreaWithSelection(completion: completion)
    }

    /// Full-screen OCR input: the whole display, OCR-ready. Same upscale
    /// step as the area path (a no-op once the long edge is already
    /// >= 2000px), so a small display still reaches Vision at a readable
    /// size. Pure pixels in/out, pinned by MacVisionTests.
    static func macVisionFullScreenImage(_ image: CGImage) -> CGImage {
        upscaleForOCR(image)
    }

    /// Full-screen capture: no overlay, no crop, no stored region. The
    /// display under the pointer is grabbed whole (same SCKit path as the
    /// area capture, so it works on fullscreen Spaces and any desktop) and
    /// handed to Vision as-is. Completion on main, like the area path.
    private func captureFullScreenForOCR(completion: @escaping (MacVisionCaptureOutcome) -> Void) {
        print("📸 Starting full-screen capture...")
        let screen = macVisionCaptureScreen()
        guard let displayID = macVisionDisplayID(for: screen) else {
            print("❌ Failed to resolve display ID for full-screen capture")
            completion(.failed)
            return
        }
        macVisionCaptureDisplayPixels(displayID: displayID) { image in
            guard let image else {
                DispatchQueue.main.async { completion(.failed) }
                return
            }
            let ocrReady = Self.macVisionFullScreenImage(image)
            DispatchQueue.main.async { completion(.image(ocrReady)) }
        }
    }
    
    // MARK: - Mac Vision Display Capture (everywhere)
    /// Pixel capture for the Mac Vision pipeline. ScreenCaptureKit reads from
    /// the compositor (the same path as Apple's screenshot UI and tools like
    /// sadopc/ScreenCapture), so it works on fullscreen Spaces, any desktop,
    /// and every display, everywhere CGDisplayCreateImage returns wallpaper
    /// or fails. DRM video (FairPlay/Netflix/Apple TV) stays black by OS
    /// design; no API can capture it.
    private func macVisionCaptureDisplayPixels(displayID: CGDirectDisplayID, completion: @escaping (CGImage?) -> Void) {
        if #available(macOS 14.0, *) {
            macVisionCaptureViaScreenshotKit(displayID: displayID, completion: completion)
        } else {
            // macOS 13: no one-shot SCKit API; keep the legacy direct path
            // (works on the main desktop, not fullscreen Spaces).
            completion(CGDisplayCreateImage(displayID))
        }
    }

    @available(macOS 14.0, *)
    private func macVisionCaptureViaScreenshotKit(displayID: CGDirectDisplayID, completion: @escaping (CGImage?) -> Void) {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
            guard error == nil, let content = content else {
                print("❌ Mac Vision: shareable content failed: \(error?.localizedDescription ?? "?")")
                completion(nil)
                return
            }
            guard let scDisplay = content.displays.first(where: { $0.displayID == displayID })
                    ?? content.displays.first else {
                print("❌ Mac Vision: display \(displayID) not in shareable content")
                completion(nil)
                return
            }
            // Exclude our own windows (palette, popover, Settings, overlay):
            // without this a capture taken while Utilix UI is visible OCRs
            // our own sidebar/buttons straight into the user's clipboard.
            let ownPID = NSRunningApplication.current.processIdentifier
            let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownPID }
            let filter = SCContentFilter(display: scDisplay, excludingWindows: ownWindows)
            let config = SCStreamConfiguration()
            // Same rule as the window path: rect × point scale, not a raw mode
            // size (CGDisplayPixels* disagrees with the filter on scaled modes).
            let size = CaptureGeometry.outputPixelSize(
                contentRect: filter.contentRect,
                pointPixelScale: CGFloat(filter.pointPixelScale))
            config.width = size.width
            config.height = size.height
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.colorSpaceName = CGColorSpace.sRGB
            config.showsCursor = false
            if #available(macOS 14.2, *) {
                config.captureResolution = .best
            }
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
                if let error = error {
                    print("❌ Mac Vision: SCKit capture failed: \(error.localizedDescription)")
                    completion(nil)
                    return
                }
                guard let image = image else {
                    print("❌ Mac Vision: SCKit returned no image")
                    completion(nil)
                    return
                }
                print("✅ Mac Vision: SCKit captured \(image.width) x \(image.height)")
                completion(image)
            }
        }
    }

    /// Pixel-only screen selection (no OCR): overlay → SCKit pixels → crop.
    /// Extracted from the Mac Vision path so chat screenshots share the
    /// exact same selector, settle beat, and compositor capture. The OCR
    /// path calls this, then enhances for text recognition; chat callers
    /// take the raw crop for vision models. Completion on main; nil means
    /// cancelled/failed (caller must still restore its UI).
    /// Capture outcome: distinguishes user-cancelled (Esc, close, timeout
    /// abandonment) from genuine failures, so surfaces never blame screen
    /// recording permission for an Esc press.
    enum MacVisionCaptureOutcome {
        case image(CGImage)
        case cancelled
        case failed
    }

    func captureSelectedPixels(completion: @escaping (MacVisionCaptureOutcome) -> Void) {
        // Preflight here, not just at the Mac Vision gate: chat screenshots
        // arrive through this path directly. Denied → fire the system prompt
        // once, then fail into the existing inline errors via nil.
        guard checkScreenRecordingPermission() else {
            print("❌ Screen capture preflight denied, prompting once")
            requestScreenRecordingPermission()
            completion(.failed)
            return
        }
        // Pick the display the user is actually looking at: the one under the
        // pointer, else the display hosting our key window, else the main
        // display. The overlay, capture, and crop all stay on THIS screen:
        // the selection rect is overlay-view-local, so only this display's
        // pixels agree with it (re-resolving post-drag splits them).
        let screen = macVisionCaptureScreen()
        guard macVisionDisplayID(for: screen) != nil else {
            print("❌ Failed to resolve display ID for capture")
            completion(.failed)
            return
        }

        // Create a screen selection overlay with async callback
        showScreenSelectionOverlay(on: screen) { selectedRect in
            guard let selectedRect = selectedRect else {
                // Overlay dismissed (Esc, close, timeout): user-cancelled,
                // never a permission/are failure.
                print("❌ Capture cancelled (no area selected)")
                completion(.cancelled)
                return
            }

            // Capture + crop on the OVERLAY's screen, never a re-resolved
            // one: selectedRect is overlay-view-local, so only that
            // display's pixels agree with it. A post-drag re-resolve
            // captures display B while the rect describes display A.
            guard let displayID = self.macVisionDisplayID(for: screen) else {
                print("❌ Failed to resolve display ID after selection")
                completion(.failed)
                return
            }

            // Repeat-region record (screenshot feature reads this): the last
            // selected region + display, whichever feature selected it. An
            // OCR/chat selection overwriting it is correct — it IS the last
            // region the user drew.
            Self.storeRegion(rect: selectedRect, displayID: displayID)

            // Give the overlay a beat to finish its exit animation before we
            // grab pixels, so Utilix's own UI never appears in the shot.
            // Capture goes through ScreenCaptureKit (compositor read) so it
            // works on fullscreen Spaces and any desktop, not just the main
            // desktop like the legacy direct path.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                self.macVisionCaptureDisplayPixels(displayID: displayID) { fullScreenImage in
                    // SCKit answers on a background XPC queue (NOT main):
                    // hop back before touching completion. Every caller
                    // (OCR delivery, annotation windows, chat vision)
                    // assumes main, and AppKit window creation off-main
                    // aborts (1.0.40 screenshot crash:
                    // _CFBundleGetValueForInfoKey inside NSPanel init).
                    // Cropping stays on this background thread (full-res
                    // CG work); only the completion hops.
                    guard let fullScreenImage = fullScreenImage else {
                        DispatchQueue.main.async {
                            print("❌ Failed to capture screen - likely missing screen recording permission (check preferences)")
                            completion(.failed)
                        }
                        return
                    }

                    // Advanced multi-stage coordinate transformation pipeline
                    guard let precisionCroppedImage = self.performAdvancedScreenCropping(
                        fullScreenImage: fullScreenImage,
                        selectedRect: selectedRect,
                        screen: screen
                    ) else {
                        DispatchQueue.main.async {
                            print("❌ Advanced precision cropping failed")
                            completion(.failed)
                        }
                        return
                    }

                    DispatchQueue.main.async {
                        completion(.image(precisionCroppedImage))
                    }
                }
            }
        }
    }

    private func captureScreenAreaWithSelection(completion: @escaping (MacVisionCaptureOutcome) -> Void) {
        captureSelectedPixels { [weak self] outcome in
            guard case .image(let cropped) = outcome else {
                // .cancelled / .failed pass through untouched.
                completion(outcome)
                return
            }
            _ = self // keep the capture pipeline owned without an unused bind

            // TextSniper-shape input: clean high-res pixels, nothing else.
            // Upscale small crops to a ~2000px long edge (Lanczos) so small
            // UI text reaches Vision at a readable size; skip when already
            // large. The old sharpen→contrast→denoise chain smeared edges
            // and clipped faint/dark-mode text, deleted, not tuned.
            let ocrReady = Self.upscaleForOCR(cropped)

            print("✅ Advanced precision capture completed successfully")
            print("📏 OCR-ready image size: \(ocrReady.width) x \(ocrReady.height)")

            completion(.image(ocrReady))
        }
    }

    /// Upscales a crop so its long edge reaches ~2000px (Apple's effective
    /// guidance for small-text Vision accuracy), Lanczos via Core Image.
    /// No-ops on already-large crops. Pure pixels in/out, safe anywhere.
    /// Static so unit tests prove the long-edge math headlessly.
    static func upscaleForOCR(_ image: CGImage, targetLongEdge: CGFloat = 2000) -> CGImage {
        upscaleForOCR(image, targetLongEdge: targetLongEdge, maxScale: 8)
    }

    /// Capped Lanczos upscale (see above). maxScale kills the pathological
    /// blowups: a 10px sliver at 200x is ringing halos, not text — the
    /// halos then read as glyphs or tank confidence into a miss.
    static func upscaleForOCR(_ image: CGImage, targetLongEdge: CGFloat, maxScale: CGFloat) -> CGImage {
        let long = max(CGFloat(image.width), CGFloat(image.height))
        guard long > 0, long < targetLongEdge else { return image }
        let scale = min(targetLongEdge / long, maxScale)
        // Lanczos upscale via CILanczosScaleTransform (k=1: pure scale).
        let ci = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CILanczosScaleTransform") else { return image }
        filter.setValue(ci, forKey: kCIInputImageKey)
        filter.setValue(scale, forKey: kCIInputScaleKey)
        filter.setValue(1.0, forKey: kCIInputAspectRatioKey)
        guard let out = filter.outputImage else { return image }
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let rendered = context.createCGImage(out, from: out.extent) else { return image }
        return rendered
    }
    
    // MARK: - Mac Vision Display Resolution
    /// The display to run Mac Vision on: the one under the pointer, falling
    /// back to the display hosting Utilix's key window, then the main display.
    private func macVisionCaptureScreen() -> NSScreen {
        let screens = NSScreen.screens
        let mouse = NSEvent.mouseLocation
        if let screen = screens.first(where: { $0.frame.contains(mouse) }) {
            return screen
        }
        if let keyScreen = NSApp.keyWindow?.screen ?? NSApp.mainWindow?.screen {
            return keyScreen
        }
        return screens.first ?? NSScreen.main ?? NSScreen()
    }
    
    /// Resolve the CGDirectDisplayID backing an NSScreen.
    private func macVisionDisplayID(for screen: NSScreen) -> CGDirectDisplayID? {
        if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return CGDirectDisplayID(number.uint32Value)
        }
        return CGMainDisplayID()
    }
    
    // MARK: - Advanced Precision Screen Cropping
    /// Overlay rect (display-local AppKit points, bottom-left origin) →
    /// CGImage pixels (top-left origin). Scale is per-axis from the actual
    /// captured pixels vs the screen's point frame, NOT backingScaleFactor,
    /// which breaks under scaled ("Looks like…"), fractional, or rotated
    /// display modes. Intersect-or-nil: a selection fully outside the image
    /// is a miss, not a 10px sliver.
    static func cropRectForSelection(fullImageSize: CGSize, selectedRect: CGRect,
                                     screenFrame: CGRect) -> CGRect? {
        guard screenFrame.width > 0, screenFrame.height > 0 else { return nil }
        let scaleX = fullImageSize.width / screenFrame.width
        let scaleY = fullImageSize.height / screenFrame.height
        // Contract: selectedRect is OVERLAY-VIEW-LOCAL (origin at the
        // overlay's bottom-left), which already IS display-local because the
        // overlay exactly covers its display. Never add or subtract the
        // screen origin here: on the main display origin is (0,0) so either
        // way works, but on a secondary display at x=1512/y=±1080 a
        // subtract shifts the crop off the selection (the old code did
        // exactly that — main-display-only OCR). Only the size scales.
        let scaled = CGRect(x: selectedRect.origin.x * scaleX, y: selectedRect.origin.y * scaleY,
                            width: selectedRect.width * scaleX,
                            height: selectedRect.height * scaleY)
        // Flip AppKit bottom-left → CG top-left.
        let flipped = CGRect(x: scaled.origin.x,
                             y: fullImageSize.height - scaled.maxY,
                             width: scaled.width, height: scaled.height)
        let bounds = CGRect(origin: .zero, size: fullImageSize)
        let hit = flipped.intersection(bounds)
        guard hit.width >= 10, hit.height >= 10, !hit.isNull else { return nil }
        return hit.integral
    }

    private func performAdvancedScreenCropping(fullScreenImage: CGImage, selectedRect: CGRect, screen: NSScreen) -> CGImage? {
        print("🎯 Performing advanced precision screen cropping...")

        guard let crop = Self.cropRectForSelection(
            fullImageSize: CGSize(width: fullScreenImage.width, height: fullScreenImage.height),
            selectedRect: selectedRect, screenFrame: screen.frame) else {
            print("❌ Selection misses the captured image or is too small")
            return nil
        }
        print("📏 Crop rect: \(crop)")

        // Perform the precision crop
        return fullScreenImage.cropping(to: crop)
    }
    
    // MARK: - Advanced Image Enhancement for OCR
    private func enhanceImageForOCR(_ image: CGImage) -> CGImage {
        print("🎨 Applying advanced image enhancement for OCR accuracy...")
        
        let ciImage = CIImage(cgImage: image)
        let context = CIContext(options: [
            .useSoftwareRenderer: false,
            .priorityRequestLow: false
        ])
        
        var processedImage = ciImage
        
        // Advanced preprocessing pipeline for better OCR
        
        // 1. Sharpen for better text edge detection
        if let sharpenFilter = CIFilter(name: "CIUnsharpMask") {
            sharpenFilter.setValue(processedImage, forKey: kCIInputImageKey)
            sharpenFilter.setValue(0.8, forKey: kCIInputIntensityKey)
            sharpenFilter.setValue(2.0, forKey: kCIInputRadiusKey)
            
            if let output = sharpenFilter.outputImage {
                processedImage = output
                print("✅ Applied sharpening filter")
            }
        }
        
        // 2. Enhanced contrast and brightness optimization
        if let contrastFilter = CIFilter(name: "CIColorControls") {
            contrastFilter.setValue(processedImage, forKey: kCIInputImageKey)
            contrastFilter.setValue(1.3, forKey: kCIInputContrastKey)      // Higher contrast for text
            contrastFilter.setValue(1.0, forKey: kCIInputSaturationKey)    // Maintain saturation
            contrastFilter.setValue(0.1, forKey: kCIInputBrightnessKey)    // Slight brightness boost
            
            if let output = contrastFilter.outputImage {
                processedImage = output
                print("✅ Applied enhanced contrast and brightness")
            }
        }
        
        // 3. Noise reduction for cleaner text recognition
        if let noiseFilter = CIFilter(name: "CINoiseReduction") {
            noiseFilter.setValue(processedImage, forKey: kCIInputImageKey)
            noiseFilter.setValue(0.02, forKey: "inputNoiseLevel")
            noiseFilter.setValue(0.4, forKey: "inputSharpness")
            
            if let output = noiseFilter.outputImage {
                processedImage = output
                print("✅ Applied noise reduction")
            }
        }
        
        // Render the final enhanced image
        guard let finalCGImage = context.createCGImage(processedImage, from: processedImage.extent) else {
            print("⚠️ Failed to render enhanced image, returning original")
            return image
        }
        
        print("✅ Advanced image enhancement completed")
        return finalCGImage
    }
    
    private func showScreenSelectionOverlay(on screen: NSScreen, hint: String? = nil, completion: @escaping (CGRect?) -> Void) {
        print("🖱️ Starting native-style screen area selection on \(screen.localizedName)...")

        // Use a simple approach that mimics native screenshot selection
        showNativeStyleSelection(on: screen, hint: hint, completion: completion)
    }

    private func showNativeStyleSelection(on screen: NSScreen, hint: String? = nil, completion: @escaping (CGRect?) -> Void) {
        print("🔥 showNativeStyleSelection called for \(screen.localizedName)")
        
        // Use proper async callback pattern instead of semaphore blocking
        DispatchQueue.main.async { [weak self] in
            print("🔥 On main thread, creating overlay...")
            
            // Clean up any existing overlay first
            self?.currentSelectionOverlay = nil
            
            // Create a simple selection overlay that works like native screenshot
            let overlay = SimpleSelectionOverlay { [weak self] rect in
                print("🔥 SimpleSelectionOverlay completion handler called with: \(rect?.debugDescription ?? "nil")")
                
                // Clean up the overlay reference
                self?.currentSelectionOverlay = nil
                
                // Call the completion handler
                completion(rect)
            }
            
            // Keep a strong reference to prevent deallocation
            self?.currentSelectionOverlay = overlay
            if let hint { overlay.hintText = hint }
            print("🔥 Calling overlay.show(on: \(screen.localizedName))...")
            overlay.show(on: screen)
            
            // Add a timeout mechanism (60 seconds) in case user never makes selection
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
                if self?.currentSelectionOverlay === overlay {
                    print("⏰ Selection timed out after 60 seconds")
                    // Force-close the overlay so its own completion fires once
                    // (it also cleans up the window + cursor).
                    overlay.forceCleanup()
                }
            }
        }
    }
    
    /// OCR entry shared with the screenshot editor (was Mac-Vision-only):
    /// image in, recognized text out, main-thread completion.
    func performOCR(on image: CGImage, completion: @escaping (String) -> Void) {
        Self.macVisionRecognizeText(in: image, completion: completion)
    }

    // MARK: - Clipboard image → text (OCR)
    //
    // The history holds image copies, and until now the only way to get text
    // out of one was to copy it again and run Mac Vision over the screen. The
    // pixels → text half is the same Vision pipeline as Mac Vision; what is new
    // here is reading the stored payload and reporting every outcome.

    /// Bitmap for stored clipboard image bytes. Static and pure, so the
    /// image-bytes → text path is testable without a Utilities instance.
    static func clipboardImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Reads the text out of a stored image item. Every early exit sets a
    /// sentence the pane shows; a refusal is never a dead button.
    func extractTextFromClipboardItem(_ item: ClipboardItem) {
        guard item.payload == .image else {
            clipboardOCRStatus = "Only image items have text to read."
            return
        }
        guard let ref = item.fileRef else {
            clipboardOCRStatus = "That image is no longer stored. Copy it again to re-capture it."
            return
        }
        let url = clipboardPayloadsURL.appendingPathComponent(ref)
        clipboardOCRText = nil
        clipboardOCRStatus = "Reading text…"
        // File read, decode and Vision all off-main (the payload can be a
        // multi-megabyte screenshot).
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let data = try? Data(contentsOf: url), let image = Self.clipboardImage(data) else {
                DispatchQueue.main.async {
                    self?.clipboardOCRStatus = "Couldn't open the stored image. Copy it again to re-capture it."
                }
                return
            }
            Self.macVisionRecognizeText(in: image) { text in
                let recognized = text.trimmingCharacters(in: .whitespacesAndNewlines)
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard !recognized.isEmpty else {
                        self.clipboardOCRStatus = "No text found in that image."
                        return
                    }
                    self.clipboardOCRStatus = nil
                    self.clipboardOCRText = recognized
                }
            }
        }
    }

    /// Headless-testable OCR entry point: pure pixels in, recognized text
    /// out. No instance state (monitors, settings, pasteboard) is touched,
    /// so unit tests can run the real Vision pipeline without a Utilities().
    /// Covered end-to-end by MacVisionTests (render → recognize → deliver).
    static func macVisionRecognizeText(in image: CGImage, completion: @escaping (String) -> Void) {
        print("🎯 Starting Advanced Precision OCR on captured image...")
        print("🔍 Image size: \(image.width) x \(image.height)")

        // Advanced multi-pass OCR for maximum accuracy
        performAdvancedMultiPassOCR(on: image) { recognizedText in
            completion(recognizedText)
        }
    }

    // MARK: - QR / Barcode Decode (Vision, offline)
    /// Decodes QR payloads in an image (scan-from-file/paste complement to
    /// generation). Mirrors the OCR handler shape: off-main Vision work,
    /// main-thread completion. QR-only symbology keeps false positives out.
    static func decodeQRCodes(in image: CGImage, completion: @escaping ([String]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            var payloads: [String] = []
            do {
                try handler.perform([request])
                for observation in request.results ?? [] {
                    if let payload = observation.payloadStringValue, !payload.isEmpty,
                       !payloads.contains(payload) {
                        payloads.append(payload)
                    }
                }
            } catch {
                print("⚠️ QR decode failed: \(error)")
            }
            let out = payloads
            DispatchQueue.main.async {
                completion(out)
            }
        }
    }

    /// Loads the first frame of an image file as CGImage (PNG/JPEG/etc via
    /// ImageIO, no camera involved).
    static func cgImageFromFile(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
    
    // MARK: - TextSniper-shape OCR: single accurate pass
    /// One `.accurate` request over clean high-res pixels, the same stack
    /// TextSniper/OpenTextGrabber/Cheese! OCR all wrap (Apple Vision
    /// on-device; raw accuracy is comparable by definition). The old
    /// accurate+fast two-pass + max-confidence vote is deleted: the fast
    /// pass ~never beat accurate on confidence but cost ~2x latency, and a
    /// confident fast misread could beat the accurate pass outright.
    private static func performAdvancedMultiPassOCR(on image: CGImage, completion: @escaping (String) -> Void) {
        print("🔍 Performing single-pass accurate OCR...")

        // Run OCR on a background queue with higher priority for user-initiated tasks
        DispatchQueue.global(qos: .userInitiated).async {
            performSingleOCRPass(on: image, passName: "Accurate", configuration: { request in
                request.recognitionLevel = .accurate
                // Verbatim mode (codes/URLs/SKUs): correction OFF + tight
                // languages so "0/O", "1/l" survive pixel-faithful.
                // Default prose mode keeps correction ON.
                let verbatim = UserDefaults.standard.bool(forKey: "utilix_macvision_verbatim")
                request.usesLanguageCorrection = !verbatim
                // Small-text floor: 0.01 catches UI text without the 0.008
                // noise dragnet (false positives + latency).
                request.minimumTextHeight = 0.01

                if verbatim {
                    request.recognitionLanguages = ["en-US"]
                    if #available(macOS 13.0, *) {
                        request.automaticallyDetectsLanguage = false
                    }
                } else if #available(macOS 13.0, *) {
                    // "All languages" opt-in keeps the wide 17-list +
                    // auto-detect; default is en + system locale (faster,
                    // fewer hallucinations, Apple WWDC22 guidance).
                    if UserDefaults.standard.bool(forKey: "utilix_macvision_all_languages") {
                        request.automaticallyDetectsLanguage = true
                        request.recognitionLanguages = ["en-US", "en-GB", "zh-Hans", "zh-Hant", "es", "fr", "de", "ja", "ko", "ar", "ru", "pt", "it", "nl", "hi", "th", "vi"]
                    } else {
                        request.automaticallyDetectsLanguage = false
                        var langs = ["en-US"]
                        if let locale = Locale.preferredLanguages.first, !locale.hasPrefix("en") {
                            langs.append(locale)
                        }
                        request.recognitionLanguages = langs
                    }
                } else {
                    request.recognitionLanguages = ["en-US", "en-GB"]
                }

                // Default/current revision: pinning Rev3 blocks newer models.
            }) { result, confidence in
                DispatchQueue.main.async {
                    print("🎯 Single-pass OCR completed (confidence \(confidence), \(result.count) chars)")
                    completion(result)
                }
            }
        }
    }
    
    // MARK: - Single OCR Pass with Custom Configuration
    private static func performSingleOCRPass(
        on image: CGImage,
        passName: String,
        configuration: (VNRecognizeTextRequest) -> Void,
        completion: @escaping (String, Float) -> Void
    ) {
        print("🔍 OCR Pass: \(passName)")
        
        let request = VNRecognizeTextRequest { request, error in
                    if let error = error {
                print("❌ \(passName) error: \(error.localizedDescription)")
                completion("", 0.0)
                        return
                    }
                    
                    guard let observations = request.results as? [VNRecognizedTextObservation] else {
                print("❌ \(passName): No observations found")
                completion("", 0.0)
                        return
                    }
                    
            print("✅ \(passName): Found \(observations.count) text observations")
                    
                    if observations.isEmpty {
                completion("", 0.0)
                        return
                    }
                    
            // Use advanced spatial processing with confidence tracking
            let (text, avgConfidence) = processTextObservationsWithConfidence(
                observations, 
                imageSize: CGSize(width: image.width, height: image.height)
            )
            
            completion(text, avgConfidence)
        }
        
        // Apply the custom configuration
        configuration(request)
        
        // Enhanced image handler with optimized options
        let imageOptions: [VNImageOption: Any] = [
            .properties: [:]
        ]
        
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: imageOptions)
        
        do {
            try handler.perform([request])
        } catch {
            print("❌ \(passName) failed to perform: \(error.localizedDescription)")
            completion("", 0.0)
        }
    }
    
    // MARK: - Advanced Text Processing with Confidence Tracking
    private static func processTextObservationsWithConfidence(_ observations: [VNRecognizedTextObservation], imageSize: CGSize) -> (String, Float) {
        print("🔤 Processing \(observations.count) observations with confidence tracking...")
        
        var textBlocks: [(text: String, rect: CGRect, confidence: Float)] = []
        var totalConfidence: Float = 0.0
        var validObservations = 0
        
        for (index, observation) in observations.enumerated() {
            // Get multiple candidates for better accuracy
            let candidates = observation.topCandidates(3)  // Get top 3 candidates

            guard let bestCandidate = candidates.first else { continue }

            // Confidence floor 0.25: the old adaptive 0.2/0.4 gate silently
            // ate short text (codes, single digits, CJK fragments), exactly
            // "I can see it, app says nothing". Uncertain blocks still
            // deliver; nothing below the floor is worth pasting.
            // (S8: block text intentionally not logged, screen OCR can be
            // passwords/messages; counts + confidence only.)
            let confidenceFloor: Float = 0.25
            guard bestCandidate.confidence >= confidenceFloor else {
                print("📝 Skipping low-confidence text block \(index) (conf: \(bestCandidate.confidence))")
                continue
            }
            
            // Convert Vision's normalized coordinates with precision
            let imageRect = CGRect(
                x: observation.boundingBox.origin.x * imageSize.width,
                y: (1.0 - observation.boundingBox.maxY) * imageSize.height,
                width: observation.boundingBox.width * imageSize.width,
                height: observation.boundingBox.height * imageSize.height
            )
            
            textBlocks.append((
                text: bestCandidate.string,
                rect: imageRect,
                confidence: bestCandidate.confidence
            ))
            
            totalConfidence += bestCandidate.confidence
            validObservations += 1
        }
        
        // Advanced spatial sorting with confidence weighting
        textBlocks.sort { block1, block2 in
            let lineTolerance: CGFloat = 8  // Tight tolerance for precision
            
            // Primary sort: Y position (top to bottom)
            if abs(block1.rect.minY - block2.rect.minY) > lineTolerance {
                return block1.rect.minY < block2.rect.minY
            }
            
            // Secondary sort: X position (left to right)
            if abs(block1.rect.minX - block2.rect.minX) > 5 {
                return block1.rect.minX < block2.rect.minX
            }
            
            // Tertiary sort: confidence (higher first)
            return block1.confidence > block2.confidence
        }
        
        // Advanced line grouping with confidence-based validation
        var textLines: [[String]] = []
        var currentLine: [String] = []
        var lastY: CGFloat = -1
        let lineThreshold: CGFloat = 12
        
        for block in textBlocks {
            if lastY == -1 || abs(block.rect.minY - lastY) <= lineThreshold {
                currentLine.append(block.text)
            } else {
                if !currentLine.isEmpty {
                    textLines.append(currentLine)
                }
                currentLine = [block.text]
            }
            lastY = block.rect.minY
        }
        
        if !currentLine.isEmpty {
            textLines.append(currentLine)
        }
        
        let result = textLines.map { line in
            line.joined(separator: " ")
        }.joined(separator: "\n")
        
        let averageConfidence = validObservations > 0 ? totalConfidence / Float(validObservations) : 0.0
        
        print("🎯 Advanced processing complete:")
        print("   • \(textBlocks.count) text blocks, \(textLines.count) lines")
        print("   • Average confidence: \(averageConfidence)")
        
        return (result.trimmingCharacters(in: .whitespacesAndNewlines), averageConfidence)
    }
    
    // MARK: - Multi-Pass Result Combination
    /// Kept for binary/test compatibility: single-pass pipeline produces one
    /// result, so this is now first-non-empty (was max-confidence vote over
    /// two passes, a confident fast misread could beat the accurate pass).
    private static func combineMultiPassResults(_ results: [(text: String, confidence: Float)]) -> String {
        print("🔗 Combining \(results.count) multi-pass OCR results...")

        guard !results.isEmpty else {
            print("❌ No results to combine")
            return ""
        }

        // If only one result, return it
        if results.count == 1 {
            return results.first!.text
        }

        // Single-pass world: first non-empty wins (ordered accurate-first).
        if let first = results.first(where: { !$0.text.isEmpty }) {
            print("✅ Selected result with confidence: \(first.confidence)")
            return first.text
        }
        return ""
    }
    
    // MARK: - Image Preprocessing for Better OCR
    /// Dead (zero callers since the TextSniper-shape rebuild): the live path
    /// is upscaleForOCR (clean high-res pixels, no filtering). Stub kept so
    /// history stays searchable; do not revive - the contrast/sharpen/
    /// denoise chain smeared edges and clipped faint text.
    private static func preprocessImageForOCR(_ image: CGImage) -> CGImage? {
        image
    }

    // MARK: - Advanced Text Processing with Spatial Ordering
    /// Dead (zero callers): superseded by processTextObservationsWithConfidence
    /// (0.25 floor, 8/12px tolerances). Stub kept for history; do not revive.
    private static func processTextObservationsWithSpatialOrdering(_ observations: [VNRecognizedTextObservation], imageSize: CGSize) -> String {
        _ = observations
        _ = imageSize
        return ""
    }

    // MARK: - Debug Helpers
    // Debug image functions removed - no longer needed for production use
    
    // MARK: - OCR System Testing
    private func testBasicOCRFunctionality(completion: @escaping (Bool) -> Void) {
        print("🧪 Testing basic OCR functionality with synthetic text...")
        
        // Create a simple test image with clear text. If the synthetic image
        // can't be created, that says nothing about OCR itself, don't block
        // the user's capture over it.
        guard let testImage = Self.macVisionRenderTextImage("HELLO WORLD TEST") else {
            print("⚠️ OCR self-test skipped - could not create test image")
            completion(true)
            return
        }

        performOCR(on: testImage) { result in
            let isWorking = result.contains("HELLO") || result.contains("WORLD") || result.contains("TEST")
            // S8: synthetic fixture, verdict only, never the text.
            print("🧪 OCR self-test working: \(isWorking)")

            if !isWorking {
                print("❌ Basic OCR test failed - Vision framework may not be working properly")
            }

            completion(isWorking)
        }
    }
    
    /// Synthetic-text renderer for the OCR self-test and unit tests:
    /// black 32pt text on white, large enough for Vision's minimum height.
    /// Static (no instance state) so MacVisionTests can render headlessly.
    static func macVisionRenderTextImage(_ text: String) -> CGImage? {
        let size = CGSize(width: 400, height: 150)

        // Create image using Core Graphics (macOS compatible)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }

        guard let context = CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        
        // Fill with white background
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(origin: .zero, size: size))
        
        // Draw black text
        context.setFillColor(NSColor.black.cgColor)
        
        // Create attributed string for text
        let font = NSFont.systemFont(ofSize: 32, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black
        ]
        
        let attributedString = NSAttributedString(string: text, attributes: attributes)
        let line = CTLineCreateWithAttributedString(attributedString)
        
        context.textPosition = CGPoint(x: 20, y: 60)
        CTLineDraw(line, context)

        return context.makeImage()
    }
    
    // MARK: - Additional Debug Helpers for Mac Vision
    private func debugCoordinates(selectedRect: CGRect, fullScreenSize: CGSize) {
        print("🔍 COORDINATE DEBUG ANALYSIS:")
        print("   📱 Full screen size: \(fullScreenSize)")
        print("   📱 Selected area: \(selectedRect)")
        print("   📱 Selection as percentage of screen:")
        print("      X: \(selectedRect.origin.x / fullScreenSize.width * 100)% - \((selectedRect.origin.x + selectedRect.width) / fullScreenSize.width * 100)%")
        print("      Y: \(selectedRect.origin.y / fullScreenSize.height * 100)% - \((selectedRect.origin.y + selectedRect.height) / fullScreenSize.height * 100)%")
        
        // Validate coordinates are sensible
        if selectedRect.origin.x < 0 || selectedRect.origin.y < 0 {
            print("⚠️  WARNING: Selected area has negative origin!")
        }
        
        if selectedRect.origin.x + selectedRect.width > fullScreenSize.width ||
           selectedRect.origin.y + selectedRect.height > fullScreenSize.height {
            print("⚠️  WARNING: Selected area extends beyond screen bounds!")
        }
        
        if selectedRect.width < 50 || selectedRect.height < 20 {
            print("⚠️  WARNING: Selected area is very small - OCR may struggle!")
        }
    }
    

    
    // MARK: - Shortcut Preferences
    //
    // Every combo lives in ShortcutRegistry now (audit/13-dynamic-shortcuts.md).
    // These properties stay because the views, the status tooltip and the
    // palette controller read them, but the four family booleans are FACADES
    // over the registry store: one place writes a key, one place resolves it,
    // and the toggles that used to be the only "dynamic" part are now just the
    // enabled state of entries.
    @Published var shortcutsEnabled: Bool = true
    /// Bumped on any shortcut write. The facades are computed values, so this is
    /// what tells SwiftUI and the registrar that the table moved.
    @Published private(set) var shortcutRevision: Int = 0
    /// Last registration pass, per entry id. The rows render this, so "another
    /// app owns this combo" is visible instead of console-only.
    @Published var shortcutStatus: [String: ShortcutStatus] = [:]
    /// How many snap hotkeys actually registered (conflicts with
    /// Rectangle/Magnet disable individuals, surfaced in Settings).
    @Published var snapHotkeysRegistered: Int = 0
    @Published var snapHotkeysExpected: Int = 0

    /// The user's changes, as stored.
    var shortcutOverrides: [String: ShortcutOverride] { ShortcutStore.load() }

    /// One entry, resolved (definition + user's changes + resulting key).
    func resolvedShortcut(_ id: String) -> ResolvedShortcut? {
        ShortcutRegistry.resolvedAll(utilities: self).first { $0.definition.id == id }
    }

    func isShortcutEnabled(_ id: String) -> Bool {
        ShortcutStore.load()[id]?.enabled ?? true
    }

    func setShortcutEnabled(_ enabled: Bool, id: String) {
        var table = ShortcutStore.load()
        var override = table[id] ?? ShortcutOverride()
        override.enabled = enabled
        table[id] = override
        ShortcutStore.save(table)
        shortcutChanged()
    }

    /// The recorder's write path, for every entry on every surface.
    func setShortcutCombo(_ combo: PaletteHotkey, id: String) {
        var table = ShortcutStore.load()
        var override = table[id] ?? ShortcutOverride()
        override.combo = combo
        override.cleared = false
        override.enabled = true
        table[id] = override
        ShortcutStore.save(table)
        shortcutChanged()
    }

    /// Explicitly unbound: never falls back to the shipped default, not after a
    /// relaunch and not after a future default change.
    func clearShortcut(_ id: String) {
        var table = ShortcutStore.load()
        var override = table[id] ?? ShortcutOverride()
        override.combo = nil
        override.cleared = true
        table[id] = override
        ShortcutStore.save(table)
        shortcutChanged()
    }

    /// Back to the shipped default (drops the entry's override entirely).
    func resetShortcut(_ id: String) {
        var table = ShortcutStore.load()
        table.removeValue(forKey: id)
        ShortcutStore.save(table)
        shortcutChanged()
    }

    func resetAllShortcuts() {
        ShortcutStore.save([:])
        shortcutChanged()
    }

    /// Unbind everything without forgetting which entries exist: each keeps its
    /// enabled state, none keeps a combo.
    func clearAllShortcuts() {
        var next: [String: ShortcutOverride] = [:]
        for (id, override) in ShortcutStore.load() {
            next[id] = ShortcutOverride(combo: nil, cleared: true, enabled: override.enabled)
        }
        ShortcutStore.save(next)
        shortcutChanged()
    }

    private func shortcutChanged() {
        shortcutRevision &+= 1
        FeatureRouter.post(.shortcutSettingsChanged)
    }

    func getShortcutsSettings() -> (allEnabled: Bool, macVision: Bool, translate: Bool, windowSnap: Bool) {
        return (shortcutsEnabled, macVisionShortcutEnabled, translateShortcutEnabled, windowSnapShortcutEnabled)
    }

    func toggleShortcuts() {
        shortcutsEnabled.toggle()
        UserDefaults.standard.set(shortcutsEnabled, forKey: "shortcutsEnabled")
        // Notify AppDelegate to refresh shortcuts
        FeatureRouter.post(.shortcutSettingsChanged)
    }

    /// Mac Vision's key. ON by default, as before; the combo itself now comes
    /// from ShortcutRegistry instead of a literal keycode in AppDelegate.
    var macVisionShortcutEnabled: Bool {
        get { isShortcutEnabled(ShortcutRegistry.macVisionID) }
        set { setShortcutEnabled(newValue, id: ShortcutRegistry.macVisionID) }
    }

    var translateShortcutEnabled: Bool {
        get { isShortcutEnabled(ShortcutRegistry.translateID) }
        set { setShortcutEnabled(newValue, id: ShortcutRegistry.translateID) }
    }

    /// Armed by default now (owner's decision, plan section X): macOS owns
    /// ⇧⌘3/4/5 and this never shadows them.
    var screenshotShortcutEnabled: Bool {
        get { isShortcutEnabled(ShortcutRegistry.screenshotID) }
        set { setShortcutEnabled(newValue, id: ShortcutRegistry.screenshotID) }
    }

    /// The snap family's master switch. It now lives on each snap entry, so this
    /// asks and writes the whole family (the Settings row is still one toggle).
    var windowSnapShortcutEnabled: Bool {
        get {
            let table = ShortcutStore.load()
            return SnapAction.allCases
                .filter { $0.carbonKey != nil }
                .contains { (table[ShortcutRegistry.snapID($0)]?.enabled ?? true) }
        }
        set {
            var table = ShortcutStore.load()
            for action in SnapAction.allCases where action.carbonKey != nil {
                let id = ShortcutRegistry.snapID(action)
                var override = table[id] ?? ShortcutOverride()
                override.enabled = newValue
                table[id] = override
            }
            ShortcutStore.save(table)
            shortcutChanged()
        }
    }

    func toggleMacVisionShortcut() { macVisionShortcutEnabled.toggle() }
    func toggleTranslateShortcut() { translateShortcutEnabled.toggle() }
    func toggleScreenshotShortcut() { screenshotShortcutEnabled.toggle() }
    func toggleWindowSnapShortcut() { windowSnapShortcutEnabled.toggle() }

    /// Remappable palette summon. It is the `palette.summon` entry, so there is
    /// one place a key lives; @Published so the controller and the Settings row
    /// re-register and re-render live. The notification name is the legacy one
    /// because that is what the controller observes (nothing to rename).
    @Published var paletteHotkey: PaletteHotkey =
        ShortcutRegistry.resolvedCombo(ShortcutRegistry.paletteSummonID) ?? .default {
        didSet {
            var table = ShortcutStore.load()
            var override = table[ShortcutRegistry.paletteSummonID] ?? ShortcutOverride()
            // ⌘Space is the shipped default: storing it would freeze today's
            // default against a future one, so the default keeps no override.
            override.combo = paletteHotkey == .default ? nil : paletteHotkey
            override.cleared = false
            override.enabled = true
            table[ShortcutRegistry.paletteSummonID] = override
            ShortcutStore.save(table)
            shortcutRevision &+= 1
            NotificationCenter.default.post(
                name: NSNotification.Name("CommandPaletteHotkeyChanged"), object: nil)
        }
    }

    /// Records a new summon combo (Settings recorder): validates first, so
    /// an invalid combo is a no-op returning its reason instead of a stuck
    /// recorder. Returns nil on success (controller re-registers via didSet).
    @discardableResult
    func setPaletteHotkey(keyCode: Int, modifiers: UInt32) -> String? {
        if let reason = PaletteHotkey.validationError(keyCode: keyCode, modifiers: modifiers) {
            return reason
        }
        paletteHotkey = PaletteHotkey(keyCode: keyCode, modifiers: modifiers)
        return nil
    }

    /// Restores ⌘Space (Settings "Reset" affordance).
    func resetPaletteHotkey() {
        paletteHotkey = .default
    }

    /// Called once from init: move the pre-registry storage onto the entry
    /// table (idempotent), then check the prerequisites off-main. The Focus
    /// entry stays unregistered until its Shortcuts shortcut exists, so it can
    /// never capture a combo and do nothing.
    private func loadShortcutPreferences() {
        ShortcutMigration.runIfNeeded()
        ShortcutPrerequisites.shared.refresh()
        if let stored = UserDefaults.standard.object(forKey: "shortcutsEnabled") as? Bool {
            shortcutsEnabled = stored
        }
    }
}

  // MARK: - Simple Selection Overlay (Native-Style)
// Borderless NSWindows refuse key status by default, which logged
// "makeKeyWindow ... returned NO from canBecomeKeyWindow" on every capture
// and starved the Esc path of keyboard input. Subclass opts in, matching
// CommandPalettePanel.
// KeyableBorderlessWindow lived here: a plain NSWindow that could become key,
// used by the capture overlays. Ordering one front activates the app, which is
// what moved the user off a fullscreen Space. Replaced by OverlayPanel (a
// non-activating NSPanel) in Core/PanelPresentation.swift.

 class SimpleSelectionOverlay: NSObject {
     /// Every display gets a panel for the length of the session: the one being
     /// selected on, plus dim panels on the others that swallow the click and
     /// cancel (see NativeSelectionView.cancelsOnMouseDown). Before this, a
     /// click on any other display went straight through to whatever app sits
     /// behind it while the user believed they were selecting.
     private var overlayWindows: [NSWindow] = []
     private var completionHandler: ((CGRect?) -> Void)?
     private var isActive: Bool = false
     private var targetScreen: NSScreen?
     private var timeoutWorkItem: DispatchWorkItem?
     /// Multi-Snap: the selector reports each shot and stays up, ending only on
     /// Enter (keep), Esc or a right-click (discard). See MultiSnapPlan.
     var multiShot = false
     var onShot: ((CGRect) -> Void)?
     var onCommit: (() -> Void)?
     var onSessionCancel: (() -> Void)?
     /// Forwarded to the selection views' instruction line.
     var hintText: String = "Drag to select an area"
     
     init(completion: @escaping (CGRect?) -> Void) {
         self.completionHandler = completion
         super.init()
     }
     
         func show(on screen: NSScreen) {
        guard !isActive else { return }
        targetScreen = screen
        isActive = true
        createOverlays(selectingOn: screen)

        // Safety timeout: a selection left open forever is an unattended app
        // holding a screen-covering window. Cancellable, so a completed
        // session does not leave this block scheduled behind it.
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive else { return }
            // Multi-Snap keeps what it has: a session that times out after
            // three shots must not throw them away because the user walked off.
            self.multiShot ? self.endMultiShotSession(keep: true) : self.complete(with: nil)
        }
        timeoutWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: work)
    }

    /// Resolve the CGDirectDisplayID backing an NSScreen (identity for the
    /// display comparisons below; NSScreen instances are not guaranteed
    /// pointer-stable across calls).
    static func displayID(of screen: NSScreen?) -> CGDirectDisplayID? {
        guard let screen else { return nil }
        if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return CGDirectDisplayID(number.uint32Value)
        }
        return nil
    }

    /// NSScreen.frame (AppKit, origin bottom-left at the *primary* display's
    /// bottom-left, negative for displays left of or below it) → the global
    /// rect CGWindowListCreateImage expects (origin top-left at the primary
    /// display's top-left). On a secondary display the y is not a negation:
    /// it is measured from the primary display's top edge.
    static func coreGraphicsRect(for screen: NSScreen) -> CGRect? {
        let frame = screen.frame
        guard frame.width > 1, frame.height > 1 else { return nil }
        let primaryHeight = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height
            ?? NSScreen.main?.frame.height
        guard let primaryHeight else { return nil }
        return CGRect(x: frame.origin.x,
                      y: primaryHeight - frame.origin.y - frame.height,
                      width: frame.width,
                      height: frame.height)
    }
     
     /// Builds one panel per display and keys the selecting one.
     private func createOverlays(selectingOn screen: NSScreen) {
         let screens = NSScreen.screens.isEmpty ? [screen] : NSScreen.screens
         let activeID = Self.displayID(of: screen) ?? Self.displayID(of: screens.first)
         let activeName = screens.first { Self.displayID(of: $0) == activeID }?.localizedName
             ?? screen.localizedName

         // No activation here, on purpose. Activating this app is what made
         // macOS leave the fullscreen Space the user summoned the selector
         // from, so the overlay appeared on a desktop instead (Apple DTS,
         // forum thread 826308 — see OverlayPresentation). The panels below
         // are non-activating and join every Space, so they composite over
         // the fullscreen window where the user already is.
         for display in screens {
             let isActiveDisplay = Self.displayID(of: display) == activeID
             _ = createPanel(on: display, activeDisplayName: activeName,
                             base: hintText, displayCount: screens.count,
                             isActiveDisplay: isActiveDisplay)
         }

         // Change cursor to crosshair (the view also claims it via a cursor
         // rect, so it survives a mouse move before the first reset pass).
         NSCursor.crosshair.set()
     }

     private func createPanel(on screen: NSScreen, activeDisplayName: String, base: String,
                              displayCount: Int, isActiveDisplay: Bool) -> NSWindow {
         let frame = screen.frame
         // Only the selecting display takes key status (Esc/Enter); the dim
         // panels on the other displays refuse it by design. The window is
         // transparent rather than black 0.25 because the view paints the dim
         // and punches the selection out of it with a .copy fill: the old 25%
         // window background sat underneath that hole, so the "cleared"
         // selection was still a quarter dark.
         let window = OverlayPresentation.makeOverlayPanel(contentRect: frame,
                                                          keyable: isActiveDisplay)

         let selectionView = NativeSelectionView(frame: NSRect(origin: .zero, size: frame.size))
         selectionView.cancelsOnMouseDown = !isActiveDisplay
         selectionView.hintText = isActiveDisplay
             ? SelectionOverlayGeometry.selectionHint(base: base,
                                                      activeDisplayName: activeDisplayName,
                                                      displayCount: displayCount)
             : SelectionOverlayGeometry.inactiveDisplayHint(activeDisplayName: activeDisplayName)
         selectionView.pointPixelScale = screen.backingScaleFactor
         if multiShot {
             // Multi-Snap: one drag is one shot, and the selector stays up.
             selectionView.multiShot = true
             selectionView.onShot = { [weak self] rect in self?.onShot?(rect) }
             selectionView.onCommit = { [weak self] in self?.endMultiShotSession(keep: true) }
             selectionView.onSessionCancel = { [weak self] in self?.endMultiShotSession(keep: false) }
         } else {
             selectionView.onSelectionComplete = { [weak self] rect in
                 self?.complete(with: rect)
             }
         }
         window.contentView = selectionView
         overlayWindows.append(window)
         // orderFrontRegardless, not orderFront: the app is not active while
         // the selector is up, and a plain orderFront is ignored for an
         // inactive app.
         OverlayPresentation.present(window)
         if isActiveDisplay { readDisplayScale(view: selectionView, window: window, screen: screen) }
         return window
     }

     /// The display's real points→pixels scale, read on a background queue from
     /// the display as it actually comes back.
     ///
     /// Why not `backingScaleFactor`: a scaled "Looks like 1512 × 982" mode
     /// reports 2× while a capture returns native pixels, so the live readout
     /// would promise dimensions the saved file does not have. The read has to
     /// exclude the overlay panel by window number (the pre-14 equivalent of
     /// SCContentFilter(excludingWindows:), and the only call that can exclude
     /// one window rather than a whole app), so it measures the screen and not
     /// our own dim. Deprecated in macOS 14 but functional, and macOS 13 — where
     /// ScreenCaptureKit has no one-shot capture — has nothing else. The image
     /// is discarded immediately: only the scale is kept, so the overlay no
     /// longer holds a full-screen bitmap (it fed the loupe, which is gone).
     /// Failure is silent on purpose: this only refines a number.
     private func readDisplayScale(view: NativeSelectionView, window: NSWindow, screen: NSScreen) {
         let number = CGWindowID(window.windowNumber)
         guard number > 0, let cgRect = Self.coreGraphicsRect(for: screen) else { return }
         let pointWidth = screen.frame.size.width
         DispatchQueue.global(qos: .userInitiated).async { [weak self] in
             let image = CGWindowListCreateImage(cgRect, .optionOnScreenBelowWindow,
                                                 number, [.bestResolution, .boundsIgnoreFraming])
             let scale = image.flatMap { img -> CGFloat? in
                 guard img.width > 1, pointWidth > 1 else { return nil }
                 return CGFloat(img.width) / pointWidth
             }
             DispatchQueue.main.async {
                 guard let self, self.isActive, let scale else { return }
                 view.adoptDisplayScale(scale)
             }
         }
     }
     
         private func complete(with rect: CGRect?) {
        guard isActive else { return }
        isActive = false
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil

        DispatchQueue.main.async { [weak self] in
            self?.cleanup()
            self?.completionHandler?(rect)
            self?.completionHandler = nil
        }
    }

     /// Ends a Multi-Snap session: teardown first on every path, then the one
     /// callback that matches whether the shots were kept.
     private func endMultiShotSession(keep: Bool) {
         guard isActive else { return }
         isActive = false
         timeoutWorkItem?.cancel()
         timeoutWorkItem = nil
         DispatchQueue.main.async { [weak self] in
             self?.cleanup()
             if keep { self?.onCommit?() } else { self?.onSessionCancel?() }
             self?.onShot = nil
             self?.onCommit = nil
             self?.onSessionCancel = nil
         }
     }

     /// Updates the instruction line on every display's overlay (the count of
     /// shots lives there: it is the only place the loop's state can be seen).
     func setHint(_ text: String) {
         for window in overlayWindows {
             (window.contentView as? NativeSelectionView)?.hintText = text
             (window.contentView as? NativeSelectionView)?.needsDisplay = true
         }
     }

         private func cleanup() {
        NSCursor.arrow.set()
        for window in overlayWindows {
            window.orderOut(nil)
            window.close()
        }
        overlayWindows.removeAll()
    }
    
    // Force cleanup method for external use
    func forceCleanup() {
        isActive = false
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        cleanup()
        completionHandler?(nil)
        completionHandler = nil
    }
 }

 // MARK: - Native Selection View
 //
 // Inherits FirstMouseView: the overlay is shown without activating the app, so
 // without that override the first drag after summoning the selector is eaten by
 // AppKit's click-to-key handling and only the second one selects. See the note
 // on FirstMouseView in PanelPresentation.swift.
 class NativeSelectionView: FirstMouseView {
     var onSelectionComplete: ((CGRect?) -> Void)?
     /// Multi-Snap: each completed drag reports one shot and the selector stays
     /// up for the next area, so the loop never leaves the overlay.
     var multiShot = false
     /// One shot, reported per completed drag. The rect is display-local points.
     var onShot: ((CGRect) -> Void)?
     /// Enter, or the pill's Done: keep every shot and finish.
     var onCommit: (() -> Void)?
     /// Esc, or a right-click: throw the session away.
     var onSessionCancel: (() -> Void)?
     /// Overlay instruction line (top-center). Scroll capture explains the
     /// scrolling half; plain screenshots just say select.
     var hintText: String = "Drag to select an area"
     
     /// Dim panels on the displays that are not being selected on: a mouse-down
     /// there cancels the session rather than falling through to the app behind.
     var cancelsOnMouseDown = false
     /// Display points → capture pixels, for the live readout. Starts at the
     /// screen's backing scale and is replaced with the value derived from the
     /// loupe snapshot when it lands (a scaled "Looks like 1512 × 982" mode
     /// reports 2× while the capture comes back at native pixels).
     var pointPixelScale: CGFloat = 1

     private var startPoint: NSPoint = .zero
     private var currentPoint: NSPoint = .zero
     private var isSelecting: Bool = false
     private var selectionRect: NSRect = .zero
     
     override init(frame frameRect: NSRect) {
         super.init(frame: frameRect)
         setupView()
     }
     
     required init?(coder: NSCoder) {
         super.init(coder: coder)
         setupView()
     }

    /// The display's real points→pixels scale, measured from a snapshot of the
    /// display rather than assumed from `backingScaleFactor` (a scaled "Looks
    /// like 1512 × 982" mode reports 2× while the capture comes back at native
    /// pixels, and the readout has to agree with the file it will save).
    func adoptDisplayScale(_ scale: CGFloat) {
        guard scale.isFinite, scale > 0 else { return }
        pointPixelScale = scale
    }
     
         private func setupView() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        // Painted canvas text is invisible to VoiceOver, so the instruction and
        // the live size are exposed as this element's label and value.
        setAccessibilityRole(.group)
        setAccessibilityElement(true)
    }

    /// Crosshair inside the overlay; the window-level NSCursor.set() at show
    /// covers the beat before the first reset pass.
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }
     
     override var acceptsFirstResponder: Bool { return true }
     
         override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        setAccessibilityLabel(hintText)
        setAccessibilityHelp("Press Escape to cancel, Return to confirm.")
        if window != nil { announce(hintText) }
    }

    /// VoiceOver announcement (not a live region): the instruction once when
    /// the overlay appears, and the finished size once when the drag ends. The
    /// per-tick size is exposed as the accessibility value instead, so a reader
    /// can query it without being talked over on every mouse move.
    private func announce(_ text: String) {
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: text,
                                        .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
    
    override func rightMouseDown(with event: NSEvent) {
        guard !cancelsOnMouseDown else { return }
        isSelecting = false
        if multiShot {
            DispatchQueue.main.async { [weak self] in self?.onSessionCancel?() }
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.onSelectionComplete?(nil)
        }
    }
    
    /// The overlay's own record of what it received. Release-visible and one
    /// line per gesture, because the reported failure ("the first drag does
    /// nothing") cannot be told apart from "the app never got the click"
    /// without it: this line exists exactly when a mouse-down arrived.
    private static func note(_ event: String) { AppLog.append("selector \(event)") }

    override func mouseDown(with event: NSEvent) {
        NativeSelectionView.note("down")
        if cancelsOnMouseDown {
            // Deliberate: a click outside the selection cancels, the same as
            // the system screenshot UI. This panel exists so the click lands
            // here instead of in whatever app sits behind it.
            DispatchQueue.main.async { [weak self] in
                self?.onSelectionComplete?(nil)
            }
            return
        }
        startPoint = convert(event.locationInWindow, from: nil)
        currentPoint = startPoint
        isSelecting = true
        selectionRect = NSRect(origin: startPoint, size: .zero)
        needsDisplay = true
    }
    
    override func mouseDragged(with event: NSEvent) {
        guard isSelecting else { return }
        
        currentPoint = convert(event.locationInWindow, from: nil)
        
        let minX = min(startPoint.x, currentPoint.x)
        let minY = min(startPoint.y, currentPoint.y)
        let maxX = max(startPoint.x, currentPoint.x)
        let maxY = max(startPoint.y, currentPoint.y)
        
        selectionRect = NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        needsDisplay = true
    }
    
             override func mouseUp(with event: NSEvent) {
        guard isSelecting else { return }
        isSelecting = false
        
        // The overlay window exactly covers its display, so the view's own
        // coordinates ARE the display-local points (bottom-left origin) that
        // the capture pipeline expects. No global conversion needed.
        let localRect = clampedSelectionRect()
        
        // Multi-Snap: a completed drag is one shot and the selector re-arms
        // itself. A click (or a sliver) is NOT a cancel here: it is a stray
        // click, and throwing away three shots because of one would be the
        // editor-era behavior this replaced. Screenshots of a sliver are
        // refused by the capture pipeline anyway.
        if multiShot {
            // A CLICK finishes the loop (same as Enter): the common case is one
            // area, and needing a keystroke after the drag would make the
            // ordinary single shot a two-step action. A click is the natural
            // "done" gesture, and it is deliberately not a discard: losing three
            // shots to a stray click is what the old editor flow felt like.
            guard localRect.width > 10, localRect.height > 10 else {
                NativeSelectionView.note("click finishes")
                DispatchQueue.main.async { [weak self] in self?.onCommit?() }
                return
            }
            NativeSelectionView.note("shot \(Int(localRect.width))x\(Int(localRect.height))")
            announce(SelectionOverlayGeometry.selectionReadout(rect: localRect,
                                                               pointPixelScale: pointPixelScale))
            // Clear the drawn rect so the next drag starts from a blank overlay
            // instead of extending the shot just taken.
            selectionRect = .zero
            startPoint = .zero
            currentPoint = .zero
            needsDisplay = true
            DispatchQueue.main.async { [weak self] in
                self?.onShot?(localRect)
            }
            return
        }

        // A click, or a sliver, is a cancel: cropRectForSelection refuses
        // anything under 10px anyway, so accepting one would only deliver a
        // "selection misses the captured image" failure the user cannot act on.
        guard localRect.width > 10, localRect.height > 10 else {
            NativeSelectionView.note("click cancels")
            DispatchQueue.main.async { [weak self] in
                self?.onSelectionComplete?(nil)
            }
            return
        }
        NativeSelectionView.note("drag \(Int(localRect.width))x\(Int(localRect.height))")
        announce(SelectionOverlayGeometry.selectionReadout(rect: localRect,
                                                           pointPixelScale: pointPixelScale))
        DispatchQueue.main.async { [weak self] in
            self?.onSelectionComplete?(localRect)
        }
    }
    
             override func keyDown(with event: NSEvent) {
        // Multi-Snap owns the keys differently: Esc throws the loop away,
        // Enter keeps every shot, and neither has anything to do with the
        // rectangle currently drawn (which is already captured by the time the
        // user can reach Enter).
        if multiShot {
            if event.keyCode == 53 {
                DispatchQueue.main.async { [weak self] in self?.onSessionCancel?() }
            } else if event.keyCode == 36 || event.keyCode == 76 { // Return / keypad Enter
                DispatchQueue.main.async { [weak self] in self?.onCommit?() }
            }
            return
        }
        if event.keyCode == 53 { // ESC key
            isSelecting = false
            DispatchQueue.main.async { [weak self] in
                self?.onSelectionComplete?(nil)
            }
        } else if event.keyCode == 36 { // Return/Enter - confirm what is drawn
            guard isSelecting, selectionRect.width > 10, selectionRect.height > 10 else { return }
            let localRect = clampedSelectionRect()
            isSelecting = false
            announce(SelectionOverlayGeometry.selectionReadout(rect: localRect,
                                                               pointPixelScale: pointPixelScale))
            DispatchQueue.main.async { [weak self] in
                self?.onSelectionComplete?(localRect)
            }
        }
    }
    
    /// Clamp the drag rect into the view (display-local) bounds and normalize
    /// negative widths/heights from reversed drags.
    private func clampedSelectionRect() -> CGRect {
        var r = selectionRect.standardized
        r = r.intersection(bounds)
        return r
    }
     
         override func draw(_ dirtyRect: NSRect) {
         super.draw(dirtyRect)
         
         // Fill entire background with semi-transparent black
         NSColor.black.withAlphaComponent(0.25).setFill()
         bounds.fill()
         drawHint()

         guard isSelecting, selectionRect.width > 0, selectionRect.height > 0 else { return }

         // Punch the selection out of the dim. The panel behind this view is
         // transparent (see createPanel), so .copy really does reveal the
         // screen: with the old black 0.25 window background underneath, the
         // "cleared" selection stayed a quarter dark and never looked like the
         // real thing.
         NSColor.clear.setFill()
         selectionRect.fill(using: .copy)

         // Draw dashed border like native screenshot
         NSColor.white.setStroke()
         let dashedPath = NSBezierPath(rect: selectionRect)
         dashedPath.lineWidth = 2.0
         dashedPath.setLineDash([5.0, 3.0], count: 2, phase: 0.0)
         dashedPath.stroke()

         drawCornerHandles()
         // Live numbers, no magnifier: the size badge says what will be saved
         // and the pointer badge says which pixel the pointer is on. The owner
         // asked for the loupe out ("it shows a magnifier kind of thing, can we
         // remove that") and for the cursor location instead, the way TextSniper
         // shows it.
         drawReadout()
         drawCursorReadout(at: currentPoint)
         setAccessibilityValue(SelectionOverlayGeometry.selectionReadout(
             rect: selectionRect, pointPixelScale: pointPixelScale))
     }

    /// Instruction line (the #1 confusion: the box is a fixed camera, the page
    /// moves under it — you scroll AFTER selecting, not during). Per-flow
    /// wording is set by the owner; the dim panels get the "select on <display>"
    /// copy. Drawn on its own backdrop, because white text over a 25% dim is
    /// unreadable over a white page.
    private func drawHint() {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (hintText as NSString).size(withAttributes: attrs)
        let point = NSPoint(x: (bounds.width - size.width) / 2,
                            y: bounds.height - size.height - 40)
        let backdrop = NSRect(x: point.x - 12, y: point.y - 6,
                              width: size.width + 24, height: size.height + 12)
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: backdrop, xRadius: 8, yRadius: 8).fill()
        (hintText as NSString).draw(at: point, withAttributes: attrs)
    }

    /// Live drag dimensions, in pixels and (on a scaled display) points.
    private func drawReadout() {
        let text = SelectionOverlayGeometry.selectionReadout(rect: selectionRect,
                                                            pointPixelScale: pointPixelScale)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let badgeSize = CGSize(width: textSize.width + 20, height: textSize.height + 10)
        let origin = SelectionOverlayGeometry.readoutOrigin(selectionRect: selectionRect,
                                                           bounds: bounds,
                                                           readoutSize: badgeSize)
        let badge = NSRect(origin: origin, size: badgeSize)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 6, yRadius: 6).fill()
        (text as NSString).draw(at: NSPoint(x: badge.minX + 10, y: badge.minY + 5),
                                withAttributes: attrs)
    }

    /// The pointer's own location, as the pixel it is over, in a small badge
    /// that follows it. Only while dragging, and never inside the selection.
    ///
    /// This replaces the 3× loupe. The owner's report: "while dragging it shows
    /// a magnifier kind of thing, can we remove that, I don't like that — you
    /// can use cursor location as TextSniper uses". TextSniper's capture mode is
    /// a crosshair over a dimmed screen with no magnifier (its own docs and
    /// reviews describe only the crosshair), while the loupe was there because
    /// macOS ⌘⇧4 draws one. The pixel-precision question is still answered: the
    /// numbers say exactly which pixel the pointer is on, and the size badge
    /// says what the capture will contain.
    private func drawCursorReadout(at cursor: CGPoint) {
        let text = SelectionOverlayGeometry.cursorReadout(
            point: cursor,
            displayHeight: bounds.height,
            pointPixelScale: pointPixelScale)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let badgeSize = CGSize(width: textSize.width + 16, height: textSize.height + 8)
        let origin = SelectionOverlayGeometry.cursorBadgeOrigin(cursor: cursor,
                                                               badgeSize: badgeSize,
                                                               bounds: bounds)
        let badge = NSRect(origin: origin, size: badgeSize)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 6, yRadius: 6).fill()
        (text as NSString).draw(at: NSPoint(x: badge.minX + 8, y: badge.minY + 4),
                                withAttributes: attrs)
    }
    
    private func drawCornerHandles() {
        NSColor.white.setFill()
        let handleSize: CGFloat = 6
        
        let corners = [
            NSPoint(x: selectionRect.minX, y: selectionRect.minY),
            NSPoint(x: selectionRect.maxX, y: selectionRect.minY),
            NSPoint(x: selectionRect.minX, y: selectionRect.maxY),
            NSPoint(x: selectionRect.maxX, y: selectionRect.maxY)
        ]
        
        for corner in corners {
            let handle = NSRect(
                x: corner.x - handleSize/2,
                y: corner.y - handleSize/2,
                width: handleSize,
                height: handleSize
            )
            NSBezierPath(ovalIn: handle).fill()
        }
    }
    
}





// MARK: - Mac Vision guard
//
// Replaces GlobalWindowManager, which read like a window authority and was not
// one: its registry was never populated (registerWindow had no callers, and its
// companion WindowManager's createWindow had none either), so every
// closeAllWindows() call site was a no-op that made the code look as if windows
// were being managed there. Worse, registerWindow pushed `.transient` onto a
// window's collectionBehavior, the kind of silent Space-behavior mutation this
// codebase cannot afford. The one live responsibility was blocking quit while
// OCR runs, so that flag is all that survives, under a name that says so.
enum MacVisionGuard {
    private static let lock = NSLock()
    private static var active = false

    /// Capture started: quitting now would kill the capture in progress.
    static func begin() {
        lock.lock()
        active = true
        lock.unlock()
    }

    /// Capture finished (every exit path, cancel included): normal quit rules.
    static func end() {
        lock.lock()
        active = false
        lock.unlock()
    }

    static var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }
}


// MARK: - Supporting Types
enum KeepAwakeDuration: CaseIterable {
    case tenMinutes
    case thirtyMinutes
    case oneHour
    case forever

    /// Idle timeout per duration. Forever is NOT unbounded: an uncapped
    /// a runaway session holding the Mac awake indefinitely. The assertion
    /// dies with the process, so a crash cannot outlive it; the cap still
    /// bounds how long a session runs before the user sees it again, and the
    /// re-arm timer silently renews while the app lives, so a live "Forever"
    /// never lapses. Pure (unit-tested): every case must map to a value.
    var timeoutSeconds: TimeInterval? {
        switch self {
        case .tenMinutes: return 600
        case .thirtyMinutes: return 1800
        case .oneHour: return 3600
        case .forever: return 24 * 3600
        }
    }
    
    var displayName: String {
        switch self {
        case .tenMinutes: return "10 Minutes"
        case .thirtyMinutes: return "30 Minutes"
        case .oneHour: return "1 Hour"
        case .forever: return "Forever"
        }
    }
    
    var shortName: String {
        switch self {
        case .tenMinutes: return "10m"
        case .thirtyMinutes: return "30m"
        case .oneHour: return "1h"
        case .forever: return "∞"
        }
    }
    
    var iconName: String {
        switch self {
        case .tenMinutes: return "clock"
        case .thirtyMinutes: return "clock.circle"
        case .oneHour: return "clock.circle.fill"
        case .forever: return "infinity"
        }
    }
}

// MARK: - Enhanced Snippet System
enum SnippetType: String, CaseIterable, Codable {
    case text = "text"
    case image = "image"
    
    var displayName: String {
        switch self {
        case .text: return "Text"
        case .image: return "Image"
        }
    }
    
    var icon: String {
        switch self {
        case .text: return "doc.text"
        case .image: return "photo"
        }
    }
    
    var description: String {
        switch self {
        case .text: return "Text content (rich text, URLs, links, bold, italic, everything)"
        case .image: return "Image files (PNG, JPEG, etc.)"
        }
    }
}

struct Snippet: Identifiable, Codable {
    let id: UUID
    let title: String
    let type: SnippetType
    let content: String // Base64 encoded content for binary data
    let metadata: SnippetMetadata
    let createdAt: Date
    let lastUsed: Date?

    /// Central creation bar (mirrors updateSnippet): trimmed non-blank title
    /// and content, plus case-insensitively unique abbreviations so the
    /// expander can never go nondeterministic. Pure, unit-tested.
    static func isValidNew(title: String, content: String, abbreviation: String?,
                           against existing: [Snippet]) -> Bool {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, !cleanContent.isEmpty else { return false }
        guard cleanContent.utf8.count <= Utilities.maxSnippetContentBytes else { return false }
        if let abbrev = abbreviation?.trimmingCharacters(in: .whitespacesAndNewlines),
           !abbrev.isEmpty,
           existing.contains(where: { $0.abbreviation?.lowercased() == abbrev.lowercased() }) {
            return false
        }
        return true
    }
    /// Optional expansion trigger (e.g. `;;email`). Optional so histories
    /// saved before this field existed still decode cleanly.
    let abbreviation: String?
    
    init(title: String, type: SnippetType, content: String, abbreviation: String? = nil, metadata: SnippetMetadata = SnippetMetadata()) {
        self.id = UUID()
        self.title = title
        self.type = type
        self.content = content
        self.metadata = metadata
        self.createdAt = Date()
        self.lastUsed = nil
        let trimmed = abbreviation?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.abbreviation = (trimmed?.isEmpty ?? true) ? nil : trimmed
    }
    
    // Convenience initializer for backward compatibility
    init(title: String, content: String) {
        self.init(title: title, type: .text, content: content)
    }

    init(title: String, content: String, abbreviation: String?) {
        self.init(title: title, type: .text, content: content, abbreviation: abbreviation)
    }

    /// Editing initializer: preserves identity, type, metadata, and history
    /// so an edit never duplicates the snippet or loses its expansion stats.
    init(id: UUID, title: String, type: SnippetType, content: String, abbreviation: String?, metadata: SnippetMetadata, createdAt: Date, lastUsed: Date?) {
        self.id = id
        self.title = title
        self.type = type
        self.content = content
        self.metadata = metadata
        self.createdAt = createdAt
        self.lastUsed = lastUsed
        let trimmed = abbreviation?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.abbreviation = (trimmed?.isEmpty ?? true) ? nil : trimmed
    }
    
    // Helper methods for different content types
    var displayContent: String {
        switch type {
        case .text:
            return content
        case .image:
            return "📷 Image (\(metadata.fileSize ?? "Unknown size"))"
        }
    }
    
    var previewContent: String {
        switch type {
        case .text:
            return String(content.prefix(100)) + (content.count > 100 ? "..." : "")
        case .image:
            return "📷 Image"
        }
    }

    /// Import merge: incoming wins per id, live-only entries survive.
    /// Empty replaces (explicit emptiness — see MemoryManager.importData).
    static func merge(_ incoming: [Snippet], into live: [Snippet]) -> [Snippet] {
        guard !incoming.isEmpty else { return [] }
        var byID = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })
        for item in incoming { byID[item.id] = item }
        return Array(byID.values)
    }
}

struct SnippetMetadata: Codable {
    var fileName: String?
    var fileSize: String?
    var mimeType: String?
    var language: String? // For code snippets
    var tags: [String]?
    var description: String?
    
    init(fileName: String? = nil, fileSize: String? = nil, mimeType: String? = nil, language: String? = nil, tags: [String]? = nil, description: String? = nil) {
        self.fileName = fileName
        self.fileSize = fileSize
        self.mimeType = mimeType
        self.language = language
        self.tags = tags
        self.description = description
    }
}


// MARK: - Compressed File Models
struct CompressedFile: Identifiable, Codable {
    let id: UUID
    let title: String
    let originalFileName: String
    let originalFileSize: Int64
    let compressedFileSize: Int64
    let compressionRatio: Double
    let quality: Int
    let fileType: CompressedFileType
    let filePath: String
    let createdAt: Date
    
    init(title: String, originalFileName: String, originalFileSize: Int64, compressedFileSize: Int64, quality: Int, fileType: CompressedFileType, filePath: String) {
        self.id = UUID()
        self.title = title
        self.originalFileName = originalFileName
        self.originalFileSize = originalFileSize
        self.compressedFileSize = compressedFileSize
        // Guard div-by-zero: getFileSize returns 0 on error, which used to
        // yield inf/nan ratios and "inf% smaller" rows.
        self.compressionRatio = originalFileSize > 0 ? Double(compressedFileSize) / Double(originalFileSize) : 1.0
        self.quality = quality
        self.fileType = fileType
        self.filePath = filePath
        self.createdAt = Date()
    }
    
    var displayContent: String {
        return "\(formatFileSize(originalFileSize)) → \(formatFileSize(compressedFileSize))"
    }

    /// Extension the output actually carries. Read from `filePath`, never the
    /// source name: a png→jpg conversion used to suggest a .png filename (P0).
    var outputExtension: String {
        let actual = URL(fileURLWithPath: filePath).pathExtension
        return actual.isEmpty ? URL(fileURLWithPath: originalFileName).pathExtension : actual
    }

    /// The filename the single-file Save panel suggests. Batch save reuses this
    /// rule so one file saved alone and the same file saved in a batch land
    /// with the same name (audit FC4).
    var suggestedSaveName: String {
        let base = (originalFileName as NSString).deletingPathExtension
        return outputExtension.isEmpty ? "\(base)_utilix" : "\(base)_utilix.\(outputExtension)"
    }
    
    var previewContent: String {
        return "\(Int((1 - compressionRatio) * 100))% smaller"
    }

    /// Import merge: incoming wins per id, live-only entries survive.
    /// Empty replaces (explicit emptiness — see MemoryManager.importData).
    static func merge(_ incoming: [CompressedFile], into live: [CompressedFile]) -> [CompressedFile] {
        guard !incoming.isEmpty else { return [] }
        var byID = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })
        for item in incoming { byID[item.id] = item }
        return Array(byID.values)
    }
    
    private func formatFileSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}

enum CompressedFileType: String, CaseIterable, Codable {
    case image = "image"
    case pdf = "pdf"
    
    var displayName: String {
        switch self {
        case .image: return "Image"
        case .pdf: return "PDF"
        }
    }
    
    var icon: String {
        switch self {
        case .image: return "photo"
        case .pdf: return "doc.text"
        }
    }
}

// MARK: - QR Code Models
struct QRCode: Identifiable, Codable {
    let id: UUID
    let title: String
    let content: String // URL or text content
    var qrImageData: Data? // Base64 encoded QR code image
    let createdAt: Date
    let lastUsed: Date?

    /// Decoded-image cache so SwiftUI rows don't run `NSImage(data:)` on
    /// every body evaluation. NSCache evicts under memory pressure.
    /// Note: `NSImage` is not Sendable; all access happens on main (view
    /// rendering + delete paths which originate from UI actions).
    nonisolated(unsafe) private static let imageCache = NSCache<NSString, NSImage>()

    init(title: String, content: String, qrImageData: Data? = nil) {
        self.id = UUID()
        self.title = title
        self.content = content
        self.qrImageData = qrImageData
        self.createdAt = Date()
        self.lastUsed = nil
    }

    /// Cached decode for list thumbnails. Call only from main.
    func cachedThumbnail() -> NSImage? {
        let key = id.uuidString as NSString
        if let hit = Self.imageCache.object(forKey: key) { return hit }
        guard let data = qrImageData, let image = NSImage(data: data) else { return nil }
        Self.imageCache.setObject(image, forKey: key)
        return image
    }

    static func evictThumbnail(id: UUID) {
        imageCache.removeObject(forKey: id.uuidString as NSString)
    }

    static func evictAllThumbnails() {
        imageCache.removeAllObjects()
    }

    /// Import merge: incoming wins per id, live-only entries survive.
    /// Empty replaces (explicit emptiness — see MemoryManager.importData).
    static func merge(_ incoming: [QRCode], into live: [QRCode]) -> [QRCode] {
        guard !incoming.isEmpty else { return [] }
        var byID = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })
        for item in incoming { byID[item.id] = item }
        return Array(byID.values)
    }
    
    var displayContent: String {
        return content
    }
    
    var previewContent: String {
        return String(content.prefix(50)) + (content.count > 50 ? "..." : "")
    }
}

// MARK: - Edge Action Enum

enum EdgeAction: Int, CaseIterable {
    case disabled = 0
    case previousDesktop = 1
    case nextDesktop = 2
    case missionControl = 3
    
    var displayName: String {
        switch self {
        case .disabled:
            return "Disabled"
        case .previousDesktop:
            return "Previous Desktop"
        case .nextDesktop:
            return "Next Desktop"
        case .missionControl:
            return "Mission Control"
        }
    }
    
    var iconName: String {
        switch self {
        case .disabled:
            return "minus.circle"
        case .previousDesktop:
            return "chevron.left.circle"
        case .nextDesktop:
            return "chevron.right.circle"
        case .missionControl:
            return "square.grid.3x3"
        }
    }
}

// MARK: - Auto Typing Manager

/// Typing speed presets. Delays are uniform per character, the old maze
/// of per-glyph multipliers (up to ~175ms/char) is what made typing feel
/// stuttery. Floor is 5ms, not lower: at 2ms gaps Chromium reorders adjacent
/// synthetic key events under load (observed live: `    def` arriving as
/// `   d ef`, the 4th indent space processed after the `d`). 5ms still
/// types ~150 chars/sec; correctness beats raw speed no human can follow.
/// Kept for migrating stored tier settings to slider milliseconds.
enum AutoTypeSpeed: String, CaseIterable {
    case relaxed, normal, fast

    var displayName: String {
        switch self {
        case .relaxed: return "Relaxed"
        case .normal: return "Normal"
        case .fast: return "Fast"
        }
    }

    /// Slider milliseconds this tier maps to on first launch after the
    /// slider replaced the segmented picker.
    var migratedKeyDelayMs: Double {
        switch self {
        case .relaxed: return 15
        case .normal: return 7
        case .fast: return 5
        }
    }

    var perCharDelay: Double {
        migratedKeyDelayMs / 1000.0
    }
}

/// Pure typing plan: normalization + line split, zero events. Unit-tested
/// in AutoTypingTests. Leading indentation is sacred (typed verbatim);
/// trailing whitespace per line is stripped (cleaning method from
/// aashish-shukla/Autotyper-for-MacOS).
struct AutoTypePlan {
    let lines: [String]
    /// Characters plus one Enter per line break, matches posted events.
    let totalChars: Int

    init(text: String) {
        var normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        normalized = normalized.replacingOccurrences(of: "\r", with: "\n")
        // Tabs expand to spaces (reference auto_type.py deletes them outright;
        // expanding keeps visual indent while never emitting a Tab keypress,
        // which can jump focus in forms and chats).
        normalized = normalized.replacingOccurrences(of: "\t", with: "    ")
        var split = normalized.components(separatedBy: "\n")
        // A trailing newline terminates the last line; it isn't a new blank one.
        if split.count > 1, split.last?.isEmpty == true { split.removeLast() }
        lines = split.map {
            $0.replacingOccurrences(of: "[ \\t]+$", with: "", options: .regularExpression)
        }
        totalChars = lines.reduce(0) { $0 + $1.count } + max(0, lines.count - 1)
    }
}

/// UTF-16 code units for one scalar, for the unicode typing fallback.
func autoTypeUTF16Units(for scalar: Unicode.Scalar) -> [UniChar] {
    let value = scalar.value
    if value < 0x10000 { return [UniChar(value)] }
    let v = value - 0x10000
    return [UniChar(0xD800 + (v >> 10)), UniChar(0xDC00 + (v & 0x3FF))]
}

/// Sink for synthetic key events. Production posts to the HID tap; firing
/// tests swap in a recorder, so the entire run loop, order, Enters,
/// indent wipes, unicode, cancellation, executes headlessly without ever
/// touching the user's focused app.
protocol AutoTypeEventSink {
    func postKey(keyCode: CGKeyCode, flags: CGEventFlags, keyDown: Bool)
    /// Unicode carrier event (down AND up carry the same units, the
    /// AutoKeyer/Hammerspoon pattern; a mismatched up breaks some editors).
    func postUnicode(_ units: [UniChar], keyDown: Bool)
}

/// Production sink: all CGEvent construction lives here.
/// One CGEventSource is reused for the whole run (espanso passes NULL per
/// event, but reuse is strictly stronger: ordering across a shared source
/// is guaranteed and nothing leaks per keystroke, SO 51662245). Posted
/// serially to the HID tap from the typing queue, never concurrent.
final class CGEventSink: AutoTypeEventSink {
    private var source: CGEventSource?

    private func sharedSource() -> CGEventSource? {
        if let source { return source }
        // hidSystemState blends with physical input (quietclip guide);
        // private state would ignore keys the user holds mid-run.
        guard let fresh = CGEventSource(stateID: .hidSystemState) else { return nil }
        source = fresh
        return fresh
    }

    func postKey(keyCode: CGKeyCode, flags: CGEventFlags, keyDown: Bool) {
        guard let source = sharedSource(),
              let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: keyDown) else { return }
        event.flags = flags
        if keyCode == 0x00 {
            event.setIntegerValueField(.keyboardEventKeycode, value: 0)
        }
        event.post(tap: .cghidEventTap)
    }

    func postUnicode(_ units: [UniChar], keyDown: Bool) {
        // Carrier Space (espanso native.mm): the Unicode string overrides
        // the keycode, so layout never matters; down and up carry the same
        // payload (explicit up, espanso #159, some apps ignore lone downs).
        guard let source = sharedSource(),
              let event = CGEvent(keyboardEventSource: source, virtualKey: 0x31, keyDown: keyDown) else { return }
        units.withUnsafeBufferPointer { buf in
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: buf.baseAddress)
        }
        event.post(tap: .cghidEventTap)
    }
}

class AutoTypingManager: ObservableObject {
    @Published var isTyping = false
    @Published var showCountdown = false
    @Published var countdownText = ""
    /// Milliseconds between keystrokes, set by slider (1-50, default 12).
    /// Clamped in didSet so loaded/slider values stay in range. Default 12:
    /// unicode-first typing has no modifier channel to reorder, but coding
    /// targets (Chromium/Electron pipelines) still deserve real gaps ,
    /// accuracy over speed no human can follow.
    @Published var keyDelayMs: Double = 12 {
        didSet {
            let clamped = min(max(keyDelayMs, 1), 50)
            if clamped != keyDelayMs {
                keyDelayMs = clamped
                onSettingsChanged?()
            } else if oldValue != keyDelayMs {
                onSettingsChanged?()
            }
        }
    }
    /// Seconds to wait after Start before the first keystroke, set by
    /// slider (0-10 in 0.5s steps, default 3). 0 skips the countdown.
    @Published var startDelaySec: Double = 3 {
        didSet {
            let clamped = min(max(startDelaySec, 0), 10)
            if clamped != startDelaySec {
                startDelaySec = clamped
                onSettingsChanged?()
            } else if oldValue != startDelaySec {
                onSettingsChanged?()
            }
        }
    }
    /// The app to type into, captured when the palette/popover OPENS (at
    /// Start time our own UI is frontmost, so capturing then is too late).
    /// Chained Utilix UI (popover → palette) never overwrites: captures
    /// skip our own bundle id.
    var targetAppBundleID: String?
    var targetAppName: String?
    /// The app a clipboard/snippet pick pastes back into, captured when
    /// the palette/popover opens. Separate from the auto-type target:
    /// a fresh show while Utilix itself is frontmost clears this one
    /// (copy only) instead of pasting into a stale app from hours ago,
    /// while auto-type keeps its keep-last-target behavior.
    var pasteTargetBundleID: String?
    var pasteTargetPID: pid_t?
    var pasteTargetName: String?
    @Published var clearAutoIndent = true {
        didSet { if oldValue != clearAutoIndent { onSettingsChanged?() } }
    }
    @Published var typedCount = 0
    @Published var totalCount = 0
    @Published var currentLine = 0
    @Published var totalLines = 0
    @Published var statusMessage = ""
    /// FIFO of waiting runs (Start-while-busy enqueues, the finish path
    /// drains in order). Session-only: jobs hold full text, never persisted.
    @Published var pendingJobs: [AutoTypeJob] = []
    static let maxQueuedJobs = 10
    /// Remainder of a run stopped mid-way (line boundary resume), nil when
    /// nothing is suspended. Session-only like the queue.
    @Published var resumeText: String? = nil
    var resumeLine: Int = 0
    /// Full text of the live run (resume source on stop/cancel).
    private var activeJobText: String? = nil
    /// Fired (debounced by Utilities) so speed/indent choices persist.
    var onSettingsChanged: (() -> Void)?

    private var countdownTimer: Timer?
    private var typingQueue = DispatchQueue(label: "typing.queue", qos: .userInitiated)
    // Generation token: every run captures the current value and checks it
    // before each character and each 5ms sleep slice. stopTyping() /
    // cancelRun() bump it, so a stale loop exits at its next check instead
    // of typing to the end, this was the "can't stop it" bug: the old
    // loop slept in uninterruptible Thread.sleeps and never checked anything.
    // Lock-guarded because bumps happen on main, reads on typingQueue.
    private let generationLock = NSLock()
    private var _generation = 0
    private var abortMonitor: Any?
    /// Swappable event destination (recorder in tests). Internal for tests.
    var eventSink: AutoTypeEventSink = CGEventSink()
    /// Swappable corner check: the real one must run off-main (it syncs to
    /// main for NSScreen/NSEvent); tests stub it to avoid the hop.
    /// Internal for tests.
    var mouseCornerCheck: () -> Bool = AutoTypingManager.realMouseInCorner
    /// Swappable trust check: the real one prompts once per process;
    /// tests stub it so a headless CI Mac without an Accessibility grant
    /// can still exercise the expansion path. Internal for tests.
    var accessibilityTrustCheck: () -> Bool = { AccessibilityPermission.ensureTrustedPrompt() }

    // Internal: firing tests mint generations to drive the loop directly.
    func bumpGeneration() -> Int {
        generationLock.lock()
        defer { generationLock.unlock() }
        _generation += 1
        return _generation
    }

    // Internal: firing tests assert staleness after stopTyping().
    func isCurrent(_ gen: Int) -> Bool {
        generationLock.lock()
        defer { generationLock.unlock() }
        return gen == _generation
    }

    // MARK: - Typing target focus
    // The classic "cursor blinks but nothing lands" bug: opening the palette
    // or popover makes Utilix frontmost, and closing it leaves our app active
    // with no key window, synthetic keys then go nowhere. So the open paths
    // capture the previously-front app, and Start hands focus back before
    // the first keystroke. Must run on main (NSWorkspace.frontmostApplication).

    /// Remembers the app to type/paste into. Called when the
    /// palette/popover OPENS, before anything shows: at pick/Start time
    /// our own UI may be frontmost, too late to capture.
    /// `keepCapturedPasteTarget` marks chained shows (popover into
    /// palette, translate hotkey) where the earlier capture stands.
    func captureTargetApp(keepCapturedPasteTarget: Bool = false) {
        let front = NSWorkspace.shared.frontmostApplication
        let ownID = Bundle.main.bundleIdentifier
        let capturedID = PasteBack.capturedTargetID(
            frontmostID: front?.bundleIdentifier, ownID: ownID,
            previousID: pasteTargetBundleID,
            keepPreviousIfSelf: keepCapturedPasteTarget)
        pasteTargetBundleID = capturedID
        if let capturedID, let front, front.bundleIdentifier == capturedID {
            // Fresh capture of a real other app: refresh pid/name too,
            // the same bundle may have relaunched since the last capture.
            pasteTargetPID = front.processIdentifier
            pasteTargetName = front.localizedName
        } else if capturedID == nil {
            pasteTargetPID = nil
            pasteTargetName = nil
        }
        // Chained show keeping the earlier capture: pid/name stand.
        // Auto-type target: chained Utilix UI never overwrites, and a
        // show from inside Utilix keeps the last real app.
        guard let front, front.bundleIdentifier != ownID else { return }
        targetAppBundleID = front.bundleIdentifier
        targetAppName = front.localizedName
    }

    /// Pure decision: restore only when we captured a real other app that
    /// isn't already frontmost. Unit-tested.
    static func shouldRestoreTarget(capturedID: String?, currentID: String?, ownID: String?) -> Bool {
        guard let capturedID, !capturedID.isEmpty, capturedID != ownID else { return false }
        return currentID != capturedID
    }

    /// Hands focus back to the captured app. Returns true when an
    /// activation was issued; false means "already there or nothing to do".
    @discardableResult
    func restoreTargetApp() -> Bool {
        guard Self.shouldRestoreTarget(
            capturedID: targetAppBundleID,
            currentID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            ownID: Bundle.main.bundleIdentifier),
            let id = targetAppBundleID,
            let app = NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .first(where: { !$0.isTerminated })
        else { return false }
        app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        return true
    }

    /// Countdown ticks for a start delay: rounded, never negative.
    /// Unit-tested (0 skips the countdown entirely).
    static func countdownTicks(forStartDelay sec: Double) -> Int {
        max(0, Int(sec.rounded()))
    }

    func startTypingFromClipboard() {
        guard let clipboardText = NSPasteboard.general.string(forType: .string),
              !clipboardText.isEmpty else {
            statusMessage = "Nothing to type, the clipboard has no text."
            return
        }
        startTyping(text: clipboardText)
    }

    /// Types edited/arbitrary text (the palette panel's draft). Clipboard
    /// path funnels through here too.
    func startTyping(text: String) {
        let job = AutoTypeJob(text: text, bundleID: targetAppBundleID)
        // Busy means queue, not refuse: a second Start over a live run used
        // to either restart from the top or refuse outright. Now it waits
        // its turn and the finish path drains in order.
        if isTyping || showCountdown {
            // Cap the FIFO: jobs hold full text, an unbounded queue is a
            // memory sink behind a held-down hotkey. 10 deep refuses
            // honestly instead of growing silently.
            guard pendingJobs.count < Self.maxQueuedJobs else {
                statusMessage = "Queue is full (\(Self.maxQueuedJobs)), wait for the current run first."
                return
            }
            pendingJobs.append(job)
            statusMessage = "Queued (#\(pendingJobs.count)), the current run continues first."
            return
        }
        runJob(job)
    }

    /// Resumes a run stopped mid-way (Esc/⌃/corner/Stop): retypes from the
    /// stop line, not the top. No-op when nothing was suspended or busy.
    func resumeTyping() {
        guard let rest = resumeText, !rest.isEmpty, !isTyping, !showCountdown else { return }
        resumeText = nil
        runJob(AutoTypeJob(text: rest, bundleID: targetAppBundleID))
    }

    func cancelQueuedJob(id: UUID) {
        pendingJobs.removeAll { $0.id == id }
        statusMessage = pendingJobs.isEmpty ? "Queue cleared." : "Removed, \(pendingJobs.count) queued."
    }

    func clearQueue() {
        pendingJobs.removeAll()
        statusMessage = "Queue cleared."
    }

    /// Slow-target floor: the user's slider setting, raised to the
    /// built-in browser/VM preset when typing into one. Never lowers.
    static func effectiveKeyDelayMs(setting: Double, bundleID: String?) -> Double {
        max(setting, Double(AutoTypeQueue.defaultDelayMs(forBundleID: bundleID)))
    }

    private func runJob(_ job: AutoTypeJob) {
        // A fresh run supersedes any suspended resume (it was for older
        // text); the queue keeps waiting its turn.
        resumeText = nil
        let plan = AutoTypePlan(text: job.text)
        guard plan.totalChars > 0 else {
            statusMessage = "Nothing to type, the text is empty."
            return
        }
        // Honest failure instead of silent nothing: without Accessibility,
        // macOS drops every synthetic keystroke. Prompt once per launch;
        // the status line carries repeats (both UIs show it).
        guard isAccessibilityTrusted(prompt: true) else {
            statusMessage = "Needs Accessibility permission, allow \(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "this app") in System Settings → Privacy & Security → Accessibility, then Start again."
            return
        }
        // Two more silent-drop causes, checked before the countdown so the
        // user never waits 3s for nothing: Secure Input (any process holding
        // it, password fields, some browsers, eats synthetic keys
        // session-wide) and revoked event-post access (Sequoia remove/re-add
        // case: AX can read trusted while posting stays dead).
        if IsSecureEventInputEnabled() {
            statusMessage = "Secure Input is on (a password field or another app holds it), synthetic keys are blocked system-wide. Focus a normal field and Start again."
            return
        }
        if !CGPreflightPostEventAccess() {
            statusMessage = "Event-post access is off, remove and re-add Utilix in System Settings → Privacy & Security → Accessibility, then Start again."
            return
        }
        stopTyping()
        activeJobText = job.text
        let gen = bumpGeneration()
        let delay = Self.effectiveKeyDelayMs(setting: keyDelayMs, bundleID: job.bundleID) / 1000.0
        let clearIndent = clearAutoIndent
        totalCount = plan.totalChars
        typedCount = 0
        totalLines = plan.lines.count
        currentLine = 0
        // Focus first: our palette/popover stole it when it opened. Without
        // this the run types into the void while the editor cursor blinks.
        let restored = restoreTargetApp()
        let whereText = if let name = targetAppName, restored { " into \(name)" } else { "" }
        statusMessage = "Get ready, typing \(plan.totalChars) characters\(whereText)…"
        startCountdown(generation: gen) { [weak self] in
            guard let self = self else { return }
            self.typingQueue.async { [weak self] in
                guard let self = self else { return }
                guard self.sleepCancellable(0.4, generation: gen) else { return }
                let typed = self.typePlanLines(plan, generation: gen,
                                               charDelay: delay, clearIndent: clearIndent)
                self.finishRun(generation: gen, typed: typed, completion: nil)
            }
        }
    }

    /// Split out so tests can probe trust without popping the system
    /// prompt on the user's screen (prompt:false never prompts).
    /// Delegates to the single AccessibilityPermission truth (formal OR
    /// functional, so ad-hoc-signed builds don't false-negative).
    func isAccessibilityTrusted(prompt: Bool) -> Bool {
        if prompt {
            return AccessibilityPermission.ensureTrustedPrompt()
        }
        return AccessibilityPermission.isEffectivelyTrusted()
    }

    private func startCountdown(generation gen: Int, completion: @escaping () -> Void) {
        var count = Self.countdownTicks(forStartDelay: startDelaySec)
        // Zero start delay: no countdown UI, straight to typing (the caller
        // already settled 0.4s so focus lands before the first key).
        guard count > 0 else {
            showCountdown = false
            isTyping = true
            installAbortMonitor(generation: gen)
            completion()
            return
        }
        showCountdown = true
        let name = targetAppName
        countdownText = Self.countdownLine(count: count, appName: name)

        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self = self else {
                timer.invalidate()
                return
            }
            // Stopped mid-countdown: never fire the run.
            guard self.isCurrent(gen) else {
                timer.invalidate()
                return
            }

            if count > 0 {
                self.countdownText = Self.countdownLine(count: count, appName: self.targetAppName)
                count -= 1
            } else {
                timer.invalidate()
                self.showCountdown = false
                self.isTyping = true
                self.installAbortMonitor(generation: gen)
                completion()
            }
        }
    }

    /// One countdown line, naming the target app when known so the user can
    /// see at a glance where the keys will land. Unit-tested.
    static func countdownLine(count: Int, appName: String?) -> String {
        if let appName, !appName.isEmpty {
            return "Typing into \(appName) in \(count)…"
        }
        return "Starting in \(count)…"
    }

    /// Stops everything NOW: countdown, typing loop, snippet expansion.
    /// The loop notices at its next character or 5ms sleep slice (<10ms).
    func stopTyping() {
        // Manual Stop suspends for resume (same as Esc/⌃/corner): the
        // remainder is kept at the stop line. Programmatic stops between
        // runs (runJob's pre-start reset, queue drain) aren't live runs,
        // so they suspend nothing.
        let wasLive = isTyping || showCountdown
        if wasLive { suspendForResume() }
        activeJobText = nil
        _ = bumpGeneration()
        countdownTimer?.invalidate()
        countdownTimer = nil
        removeAbortMonitor()
        showCountdown = false
        isTyping = false
        countdownText = ""
    }

    /// Keeps the untyped remainder (line boundary) for Resume. Main thread
    /// only (writes @Published state). Nil remainder (stopped on the last
    /// line) suspends nothing.
    private func suspendForResume() {
        guard let body = activeJobText,
              let rest = AutoTypeQueue.retryFrom(text: body, line: currentLine),
              !rest.isEmpty else { return }
        resumeText = rest
        resumeLine = currentLine
    }

    private func cancelRun(generation gen: Int, reason: String) {
        guard isCurrent(gen) else { return }
        _ = bumpGeneration()
        removeAbortMonitor()
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.suspendForResume()
            self.activeJobText = nil
            self.countdownTimer?.invalidate()
            self.countdownTimer = nil
            self.showCountdown = false
            self.isTyping = false
            self.statusMessage = "\(reason), stopped at line \(self.currentLine)/\(self.totalLines)."
        }
    }

    /// Expands a snippet in the frontmost app: backspaces `backspaceCount`
    /// characters (the typed abbreviation), then types `text` via synthetic
    /// key events. Never touches the clipboard. `completion` runs on the main
    /// thread when typing finishes or is stopped. Fill-in tokens
    /// (`{date}/{time}/{datetime}/{clipboard}/{cursor}`) are NOT resolved
    /// here, callers resolve via `SnippetTokenResolver` first; a literal
    /// cursor sentinel in `text` is honored (stripped, caret moved back).
    func expandSnippet(backspaceCount: Int, text: String, completion: (() -> Void)? = nil) {
        // Abbreviation typed while untrusted: one-shot OS prompt, then run
        // or drop silently (sheet appears at most once per process; later
        // matches fail closed until the grant lands).
        guard accessibilityTrustCheck() else {
            DispatchQueue.main.async { completion?() }
            return
        }
        let rawPlan = AutoTypePlan(text: text)
        // Caret sentinel (see SnippetTokenResolver): locate post-
        // normalization (tab expansion/trailing-strip shift offsets), strip
        // it, and re-plan so counts match posted events exactly.
        let (strippedLines, cursorBack) = Self.stripCursorSentinel(rawPlan.lines)
        let plan = AutoTypePlan(text: strippedLines.joined(separator: "\n"))
        guard backspaceCount > 0, plan.totalChars > 0, plan.totalChars <= 5000 else {
            DispatchQueue.main.async { completion?() }
            return
        }
        stopTyping()
        let gen = bumpGeneration()
        let delay = keyDelayMs / 1000.0
        let clearIndent = clearAutoIndent
        isTyping = true
        totalCount = plan.totalChars
        typedCount = 0
        totalLines = plan.lines.count
        currentLine = 0
        installAbortMonitor(generation: gen)
        typingQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion?() }
                return
            }
            // Let the key event that triggered the match settle.
            guard self.sleepCancellable(0.08, generation: gen) else {
                self.finishRun(generation: gen, typed: 0, completion: completion)
                return
            }
            for _ in 0..<backspaceCount {
                guard self.isCurrent(gen) else {
                    self.finishRun(generation: gen, typed: 0, completion: completion)
                    return
                }
                self.pressBackspace()
                guard self.sleepCancellable(0.03, generation: gen) else {
                    self.finishRun(generation: gen, typed: 0, completion: completion)
                    return
                }
            }
            guard self.sleepCancellable(0.1, generation: gen) else {
                self.finishRun(generation: gen, typed: 0, completion: completion)
                return
            }
            let typed = self.typePlanLines(plan, generation: gen,
                                           charDelay: delay, clearIndent: clearIndent)
            // Caret reposition (Espanso `$|$` behavior): Left-arrow back over
            // the suffix typed after `{cursor}`. Newline crossings cost one
            // press each (already counted in cursorBack).
            if cursorBack > 0, self.isCurrent(gen) {
                for _ in 0..<cursorBack {
                    guard self.isCurrent(gen) else { break }
                    self.pressLeftArrow()
                    guard self.sleepCancellable(0.015, generation: gen) else { break }
                }
            }
            self.finishRun(generation: gen, typed: typed, completion: completion)
        }
    }

    /// Shared line loop for startTyping/expandSnippet. Returns the typed
    /// count; bails at the first stale-generation check when stopped.
    /// Internal: firing tests drive it directly with a recording sink.
    @discardableResult
    func typePlanLines(_ plan: AutoTypePlan, generation gen: Int,
                       charDelay: Double, clearIndent: Bool) -> Int {
        var typed = 0
        DispatchQueue.main.async { [weak self] in self?.totalLines = plan.lines.count }
        for (index, line) in plan.lines.enumerated() {
            guard isCurrent(gen) else { return typed }
            // pyautogui-style failsafe (asweigart/pyautogui): flinging the
            // mouse into any screen corner aborts the run. Checked per line.
            if mouseCornerCheck() {
                cancelRun(generation: gen, reason: "Mouse in corner")
                return typed
            }
            setProgress(line: index + 1, typed: typed)
            for char in line {
                guard isCurrent(gen) else { return typed }
                typeCharacter(String(char))
                typed += 1
                if typed % 16 == 0 { setProgress(line: index + 1, typed: typed) }
                guard sleepCancellable(charDelay, generation: gen) else { return typed }
            }
            // Press soft newline after each line (except the last line)
            if index < plan.lines.count - 1 {
                pressNewline()
                typed += 1
                // IDE auto-indent bypass (method: 0xmaster7/Mac-Auto-Typer):
                // Return makes strict editors insert their own indent; wait
                // for it to land, wipe it with ⌘⌫ (deletes backward to line
                // start, the cursor is on a fresh line, so only the
                // editor's indent can be there), then type the line's real
                // indent ourselves. Net result: code lands exactly as copied.
                if clearIndent {
                    guard sleepCancellable(0.08, generation: gen) else { return typed }
                    clearLineIndent()
                    guard sleepCancellable(0.03, generation: gen) else { return typed }
                } else {
                    guard sleepCancellable(charDelay * 2, generation: gen) else { return typed }
                }
            }
        }
        return typed
    }

    /// Sleeps in 5ms slices so Stop/Esc/⌃/corner aborts land in <10ms even
    /// mid-delay. Returns false when the run was cancelled.
    /// Internal: firing tests drive timing-sensitive paths through it.
    func sleepCancellable(_ interval: TimeInterval, generation gen: Int) -> Bool {
        var remaining = interval
        while remaining > 0 {
            if !isCurrent(gen) { return false }
            Thread.sleep(forTimeInterval: min(remaining, 0.005))
            remaining -= 0.005
        }
        return isCurrent(gen)
    }

    private func setProgress(line: Int, typed: Int) {
        DispatchQueue.main.async { [weak self] in
            self?.currentLine = line
            self?.typedCount = typed
        }
    }

    private func finishRun(generation gen: Int, typed: Int, completion: (() -> Void)?) {
        // A newer run owns the UI now; just hand back control.
        guard isCurrent(gen) else {
            DispatchQueue.main.async { completion?() }
            return
        }
        removeAbortMonitor()
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.isTyping = false
            self.typedCount = typed
            self.currentLine = self.totalLines
            self.activeJobText = nil
            // Drain in order: the next queued job starts with the same
            // guards (trust, Secure Input, focus), so a dead target refuses
            // honestly instead of typing into the void.
            if let next = self.pendingJobs.first {
                self.pendingJobs.removeFirst()
                self.statusMessage = "Done, \(typed) characters in \(self.totalLines) lines. Starting queued job…"
                self.runJob(next)
                return
            }
            self.statusMessage = "Done, \(typed) characters in \(self.totalLines) lines."
            completion?()
        }
    }

    // Triple abort that works even with our UI closed (the palette hides on
    // Start so focus returns to the target app):
    // 1. Esc key, global keyDown monitor (the key still reaches the app).
    // 2. Hold ⌃ Control, abort gesture from shalamand3r/AutoKeyer: a lone
    //    Control press does nothing in editors, so it's side-effect free.
    // 3. Mouse-corner failsafe, see typePlanLines.
    private func installAbortMonitor(generation gen: Int) {
        removeAbortMonitor()
        abortMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self = self, self.isCurrent(gen), self.isTyping else { return }
            if event.type == .keyDown, event.keyCode == 53 {
                self.cancelRun(generation: gen, reason: "Stopped with Esc")
            } else if event.type == .flagsChanged,
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .control {
                self.cancelRun(generation: gen, reason: "Stopped with ⌃")
            }
        }
    }

    private func removeAbortMonitor() {
        if let monitor = abortMonitor {
            NSEvent.removeMonitor(monitor)
            abortMonitor = nil
        }
    }

    /// pyautogui FAILSAFE port: true when the cursor sits in any corner of
    /// any screen (±2pt). Runs on main via sync, call only off-main.
    private static func realMouseInCorner() -> Bool {
        var cornered = false
        DispatchQueue.main.sync {
            let p = NSEvent.mouseLocation
            cornered = NSScreen.screens.contains { screen in
                let f = screen.frame
                return [
                    CGPoint(x: f.minX, y: f.minY),
                    CGPoint(x: f.maxX, y: f.minY),
                    CGPoint(x: f.minX, y: f.maxY),
                    CGPoint(x: f.maxX, y: f.maxY),
                ].contains { abs($0.x - p.x) < 2 && abs($0.y - p.y) < 2 }
            }
        }
        return cornered
    }

    private func typeCharacter(_ character: String) {
        // Unicode-first for ALL text (espanso/AutoKeyer/Hammerspoon
        // consensus): one scalar run per down/up pair on a dummy carrier,
        // flags 0. Capitals and symbols need no Shift, so the modifier
        // channel, where Chromium reorders adjacent pairs, stays silent.
        // The whole grapheme cluster rides one event (combining marks no
        // longer drop their base). Real keycodes remain for navigation and
        // chords only (Return/Tab/Esc/arrows/Backspace/Cmd-*).
        let units = character.unicodeScalars.flatMap { autoTypeUTF16Units(for: $0) }
        guard !units.isEmpty else { return }
        eventSink.postUnicode(units, keyDown: true)
        usleep(5000)
        eventSink.postUnicode(units, keyDown: false)
    }

    private func postKey(keyCode: CGKeyCode, flags: CGEventFlags) {
        // Pacing lives with the caller (uniform speed + cancellable sleeps);
        // the event itself needs a complete down/up pair. 5ms, not less:
        // with near-zero down→up gaps Chromium inverts adjacent pairs
        // (the `   d ef` transposition), and separate sources made it worse.
        eventSink.postKey(keyCode: keyCode, flags: flags, keyDown: true)
        usleep(5000)
        eventSink.postKey(keyCode: keyCode, flags: flags, keyDown: false)
    }

    private func pressBackspace() {
        eventSink.postKey(keyCode: 0x33, flags: [], keyDown: true)
        usleep(15000)
        eventSink.postKey(keyCode: 0x33, flags: [], keyDown: false)
    }

    /// Plain Left arrow (0x7B, no modifiers, the Ctrl+arrow variants at the
    /// abort monitor switch Spaces and must never be used here). Repositions
    /// the caret after `{cursor}` expansions.
    private func pressLeftArrow() {
        eventSink.postKey(keyCode: 0x7B, flags: [], keyDown: true)
        usleep(15000)
        eventSink.postKey(keyCode: 0x7B, flags: [], keyDown: false)
    }

    /// Splits plan lines around the first cursor sentinel: returns
    /// sentinel-free lines plus Left-press count over the typed suffix
    /// (chars after the marker, one press per crossed newline). Pure ,
    /// unit-tested. No sentinel → `(lines, 0)`.
    static func stripCursorSentinel(_ lines: [String]) -> (lines: [String], backCount: Int) {
        let marker = SnippetTokenResolver.cursorSentinel
        guard let li = lines.firstIndex(where: { $0.contains(marker) }) else {
            return (lines, 0)
        }
        var stripped = lines
        let line = stripped[li]
        guard let mi = line.firstIndex(of: marker) else { return (lines, 0) }
        let afterInLine = line[line.index(after: mi)...].count
        let followingLines = stripped[(li + 1)...]
        let followingChars = followingLines.reduce(0) { $0 + $1.count }
        let newlineCrossings = lines.count - 1 - li
        stripped[li] = String(line[..<mi]) + String(line[line.index(after: mi)...])
        return (stripped, afterInLine + followingChars + newlineCrossings)
    }

    /// ⌘⌫, deletes backward to line start. Bracketed 4-event chord
    /// (Voicebox pattern): modifier-down carries its own flag, the key
    /// carries the union on down AND up, release carries nothing. Chromium
    /// derives modifier state from the modifier-down's flags, flag-only
    /// events without a real Cmd down/up misfire or leak there.
    private func clearLineIndent() {
        eventSink.postKey(keyCode: 0x37, flags: .maskCommand, keyDown: true)
        usleep(5000)
        eventSink.postKey(keyCode: 0x33, flags: .maskCommand, keyDown: true)
        usleep(5000)
        eventSink.postKey(keyCode: 0x33, flags: .maskCommand, keyDown: false)
        usleep(5000)
        eventSink.postKey(keyCode: 0x37, flags: [], keyDown: false)
    }

    // Soft newline: Shift+Return, never a bare Return. A bare Enter submits
    // in chats, search boxes, and single-line fields; Shift+Enter means
    // "newline, don't submit" in chats and behaves like Enter in editors.
    private func pressNewline() {
        eventSink.postKey(keyCode: 0x24, flags: .maskShift, keyDown: true)
        // Ensure enough delay for the key to register
        usleep(10000) // 10ms delay
        eventSink.postKey(keyCode: 0x24, flags: .maskShift, keyDown: false)
        // Additional delay after key up
        usleep(5000) // 5ms delay
    }
}

// MARK: - Edge Glow Manager

class EdgeGlowManager: NSObject, ObservableObject {
    // MARK: - Properties
    /// One left+right pair per screen (multi-monitor: every edge live).
    private var edgePanels: [(panel: EdgeOverlayPanel, isLeft: Bool)] = []
    /// Single source of truth for Desktop Switch (restored from disk, not
    /// forced off). Published so Utilities can forward changes to SwiftUI.
    @Published private(set) var isEnabled: Bool = false
    /// Last edge-click failure, shown inline in the DesktopSwitch tab +
    /// popover control (a denied click used to die console-only).
    @Published var edgeActionError: String? = nil
    
    // Edge glow settings
    private var glowColor: NSColor = .systemBlue
    private var glowThickness: CGFloat = 8.0
    private var leftAction: EdgeAction = .previousDesktop
    private var rightAction: EdgeAction = .nextDesktop
    
    // Animation properties
    private var pulseAnimation: CABasicAnimation?
    private var hoverAnimation: CABasicAnimation?
    
    // Permission tracking
    private var hasAccessibilityPermissions: Bool = false
    private var permissionCheckCompleted: Bool = false
    
    override init() {
        super.init()
        loadSettings()
        // Restore an enabled Desktop Switch through the normal enable path
        // (panels + permissions), not by flipping the flag bare. The row
        // stays visible in palette/popover/Settings regardless; the
        // screen-edge panels build only on explicit enable (stored true
        // restores). Permission prompting happens at first edge-click,
        // never here (check is silent). Overlay panels are only built
        // inside a real .app bundle: unit-test/CLI hosts must not order
        // windows front (it would create NSApplication.shared in a
        // headless process and pollute it).
        if UserDefaults.standard.object(forKey: "EdgeGlow.enabled") as? Bool ?? false,
           Bundle.main.bundleURL.pathExtension == "app" {
            setEnabled(true)
        }
        // Check permissions once at startup
        checkAndRequestPermissionsIfNeeded()
    }
    
    // MARK: - Public Interface
    
    func toggleEdgeGlow() {
        setEnabled(!isEnabled)
    }
    
    func setEnabled(_ enabled: Bool) {
        // Debounce rapid toggles for smooth UX
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if isEnabled {
            refreshPermissions()
            // Small delay to ensure window stack is ready before showing overlays
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                self.createEdgePanels()
            }
        } else {
            removeEdgePanels()
        }
        saveSettings()
    }
    

    
    func updateGlowColor(_ color: NSColor) {
        glowColor = color
        updatePanelAppearance()
        saveSettings()
    }
    
    func updateGlowThickness(_ thickness: CGFloat) {
        glowThickness = max(4.0, min(thickness, 20.0))
        updatePanelLayout()
        saveSettings()
    }
    
    func updateLeftAction(_ action: EdgeAction) {
        leftAction = action
        saveSettings()
        // Panels capture their action at init: rebuild while enabled so the
        // remap takes effect at once (a persisted-but-not-live remap reads
        // as broken). Disabled state needs no panels.
        if isEnabled { recreateEdgePanels() }
    }

    func updateRightAction(_ action: EdgeAction) {
        rightAction = action
        saveSettings()
        if isEnabled { recreateEdgePanels() }
    }

    /// Factory state for settings reset: disabled, default color /
    /// thickness / actions, no live panels. Persists the defaults so a
    /// relaunch converges without depending on who cleared what.
    func resetToDefaults() {
        removeEdgePanels()
        glowColor = .systemBlue
        glowThickness = 8.0
        leftAction = .previousDesktop
        rightAction = .nextDesktop
        isEnabled = false
        saveSettings()
    }

    /// Rebuilds live panels around the current color/thickness/actions.
    /// No-op while disabled (setEnabled recreates on the next enable).
    private func recreateEdgePanels() {
        guard isEnabled else { return }
        removeEdgePanels()
        createEdgePanels()
    }
    
    // MARK: - Panel Management
    
    private func createEdgePanels() {
        removeEdgePanels()

        // Every screen, not just main: the old NSScreen.main-only build
        // left multi-monitor users with a dead edge everywhere else.
        for screen in NSScreen.screens {
            let screenFrame = screen.frame
            let left = EdgeOverlayPanel(
                contentRect: NSRect(x: screenFrame.minX, y: screenFrame.minY,
                                    width: glowThickness, height: screenFrame.height),
                action: leftAction, manager: self)
            let right = EdgeOverlayPanel(
                contentRect: NSRect(x: screenFrame.maxX - glowThickness, y: screenFrame.minY,
                                    width: glowThickness, height: screenFrame.height),
                action: rightAction, manager: self)
            edgePanels.append((left, true))
            edgePanels.append((right, false))
        }
        guard !edgePanels.isEmpty else { return }

        updatePanelAppearance()
        startPulseAnimation()

        // Make panels visible
        for (panel, _) in edgePanels { panel.orderFrontRegardless() }
    }

    private func removeEdgePanels() {
        for (panel, _) in edgePanels { panel.close() }
        edgePanels.removeAll()
        stopAnimations()
    }

    private func updatePanelLayout() {
        guard isEnabled else { return }
        // Live screen per panel (no stale NSScreen.main): thickness-only
        // path, display reconfig rebuilds via recreateEdgePanels.
        for (panel, isLeft) in edgePanels {
            guard let screen = panel.screen else { continue }
            let screenFrame = screen.frame
            panel.setFrame(NSRect(
                x: isLeft ? screenFrame.minX : screenFrame.maxX - glowThickness,
                y: screenFrame.minY,
                width: glowThickness,
                height: screenFrame.height
            ), display: true)
        }
    }

    private func updatePanelAppearance() {
        for (panel, _) in edgePanels { panel.updateGlowAppearance(color: glowColor) }
    }
    
    // MARK: - Animations
    
    private func startPulseAnimation() {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 0.3
        animation.toValue = 0.7
        animation.duration = 2.0
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        
        for (panel, _) in edgePanels {
            panel.contentView?.layer?.add(animation, forKey: "pulseAnimation")
        }

        pulseAnimation = animation
    }

    private func stopAnimations() {
        for (panel, _) in edgePanels {
            panel.contentView?.layer?.removeAllAnimations()
        }
        pulseAnimation = nil
        hoverAnimation = nil
    }
    
    func onHoverBegan(panel: EdgeOverlayPanel) {
        // Brighten the panel on hover
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = panel.contentView?.layer?.opacity ?? 0.5
        animation.toValue = 1.0
        animation.duration = 0.2
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        
        panel.contentView?.layer?.add(animation, forKey: "hoverAnimation")
    }
    
    func onHoverEnded(panel: EdgeOverlayPanel) {
        // Return to normal opacity
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = panel.contentView?.layer?.opacity ?? 1.0
        animation.toValue = 0.5
        animation.duration = 0.3
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        
        panel.contentView?.layer?.add(animation, forKey: "hoverAnimation")
    }
    
    func onPanelClicked(action: EdgeAction) {
        performDesktopAction(action)
    }
    
    // MARK: - Desktop Actions
    
    private func performDesktopAction(_ action: EdgeAction) {
        print("🎯 Performing desktop action: \(action.displayName)")

        // Refresh permission state right before sending events
        refreshPermissions()

        if !hasAccessibilityPermissions {
            // First edge-click without the grant: one-shot OS prompt (same
            // path as Auto-Type's Start). ensureTrustedPrompt sheets at most
            // once per process; after a deny the surfaces explain + link.
            hasAccessibilityPermissions = AccessibilityPermission.ensureTrustedPrompt()
        }
        guard hasAccessibilityPermissions else {
            print("❌ Accessibility permissions not available - action skipped")
            edgeActionError = "Needs Accessibility permission — grant it in Settings → Permissions, then click the edge again."
            return
        }
        edgeActionError = nil

        switch action {
        case .previousDesktop:
            switchToPreviousDesktop()
        case .nextDesktop:
            switchToNextDesktop()
        case .missionControl:
            openMissionControl()
        case .disabled:
            break
        }
    }
    
    // AppleScript fallback using System Events (prompts for Automation permission once).
    // Fully async end to end: the old sync osascript + 12s semaphore wait
    // ran on the panel-click (main) thread and froze the UI on a hung
    // switch. AppleScript first, CGEvent fallback via completion.
    private func switchSpaceViaAppleScript(to direction: String, completion: @escaping (Bool) -> Void) {
        let keyCode: Int = (direction == "left") ? 123 : 124
        let script = "tell application \"System Events\" to key code \(keyCode) using control down"
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process()
            task.launchPath = "/usr/bin/osascript"
            task.arguments = ["-e", script]
            do {
                try MonitorProcess.run(task, timeout: 10)
                if task.terminationStatus == 0 {
                    print("✅ AppleScript space switch (\(direction)) sent")
                    completion(true)
                } else {
                    print("⚠️ AppleScript failed with status: \(task.terminationStatus)")
                    completion(false)
                }
            } catch {
                print("⚠️ AppleScript execution error: \(error)")
                completion(false)
            }
        }
    }
    
    private func switchToPreviousDesktop() {
        print("🚀 Attempting to switch to previous desktop...")

        // Prefer AppleScript (Automation permission). If it fails, fall back to CGEvent.
        // Both legs run off-main (see switchSpaceViaAppleScript): the panel
        // click returns at once, never frozen by a hung osascript.
        switchSpaceViaAppleScript(to: "left") { ok in
            if !ok { Self.postDesktopSwitchKeys(virtualKey: 123) }
        }

        print("✅ Desktop switch command sent (previous)")
    }

    private func switchToNextDesktop() {
        print("🚀 Attempting to switch to next desktop...")

        switchSpaceViaAppleScript(to: "right") { ok in
            if !ok { Self.postDesktopSwitchKeys(virtualKey: 124) }
        }

        print("✅ Desktop switch command sent (next)")
    }

    /// CGEvent Ctrl+arrow fallback. Posts from a background queue with short
    /// sleeps between taps (events need spacing; the sleeps must never run
    /// on main). Static: touches no instance state.
    private static func postDesktopSwitchKeys(virtualKey: CGKeyCode) {
        DispatchQueue.global(qos: .userInitiated).async {
            let source = CGEventSource(stateID: .hidSystemState)
            let controlDown = CGEvent(keyboardEventSource: source, virtualKey: 0x3B, keyDown: true)
            controlDown?.flags = .maskControl
            let arrowDown = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: true)
            arrowDown?.flags = .maskControl
            let arrowUp = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: false)
            arrowUp?.flags = .maskControl
            let controlUp = CGEvent(keyboardEventSource: source, virtualKey: 0x3B, keyDown: false)

            func post(_ e: CGEvent?, tap: CGEventTapLocation) {
                e?.post(tap: tap)
                Thread.sleep(forTimeInterval: 0.02)
            }
            post(controlDown, tap: .cghidEventTap)
            post(arrowDown, tap: .cghidEventTap)
            post(arrowUp, tap: .cghidEventTap)
            post(controlUp, tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.01)
            controlDown?.post(tap: .cgSessionEventTap)
            arrowDown?.post(tap: .cgSessionEventTap)
            arrowUp?.post(tap: .cgSessionEventTap)
            controlUp?.post(tap: .cgSessionEventTap)
        }
    }
    
    private func openMissionControl() {
        print("🚀 Opening Mission Control...")
        
        // Method 1: Try F3 key (Mission Control key)
        let source = CGEventSource(stateID: .hidSystemState)
        
        let f3Down = CGEvent(keyboardEventSource: source, virtualKey: 0x63, keyDown: true) // F3
        let f3Up = CGEvent(keyboardEventSource: source, virtualKey: 0x63, keyDown: false)
        
        f3Down?.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.01)
        f3Up?.post(tap: .cghidEventTap)
        
        print("✅ Mission Control command sent")
    }
    
    // MARK: - Settings Persistence
    
    private func loadSettings() {
        let defaults = UserDefaults.standard
        // Enabled state restores via init → setEnabled (full enable path).
        glowThickness = defaults.object(forKey: "EdgeGlow.thickness") as? CGFloat ?? 8.0
        
        // Load color
        if let colorData = defaults.data(forKey: "EdgeGlow.color"),
           let color = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: colorData) {
            glowColor = color
        }
        
        // Load actions
        if let leftActionRaw = defaults.object(forKey: "EdgeGlow.leftAction") as? Int,
           let leftActionEnum = EdgeAction(rawValue: leftActionRaw) {
            leftAction = leftActionEnum
        }
        
        if let rightActionRaw = defaults.object(forKey: "EdgeGlow.rightAction") as? Int,
           let rightActionEnum = EdgeAction(rawValue: rightActionRaw) {
            rightAction = rightActionEnum
        }
    }
    
    private func saveSettings() {
        let defaults = UserDefaults.standard
        defaults.set(isEnabled, forKey: "EdgeGlow.enabled")
        defaults.set(glowThickness, forKey: "EdgeGlow.thickness")
        defaults.set(leftAction.rawValue, forKey: "EdgeGlow.leftAction")
        defaults.set(rightAction.rawValue, forKey: "EdgeGlow.rightAction")
        
        // Save color
        if let colorData = try? NSKeyedArchiver.archivedData(withRootObject: glowColor, requiringSecureCoding: false) {
            defaults.set(colorData, forKey: "EdgeGlow.color")
        }
    }
    
    // MARK: - Public Getters
    
    var currentGlowColor: NSColor { glowColor }
    var currentGlowThickness: CGFloat { glowThickness }
    var currentLeftAction: EdgeAction { leftAction }
    var currentRightAction: EdgeAction { rightAction }
    var edgeGlowEnabled: Bool { isEnabled }
    /// Last-known Accessibility trust (refreshed on enable). Lets UI explain
    /// a silently dead glow instead of showing Active with no effect.
    var accessibilityTrusted: Bool { hasAccessibilityPermissions }
    
    // MARK: - Helper Methods
    
    private func sendKeyboardEvent(keyCode: CGKeyCode, flags: CGEventFlags) {
        print("⌨️ Attempting to send keyboard event: keyCode=\(keyCode), flags=\(flags)")
        
        guard let eventDown = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
              let eventUp = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else {
            print("❌ Failed to create keyboard events")
            return
        }
        
        eventDown.flags = flags
        eventUp.flags = flags
        
        print("⌨️ Posting key down event...")
        eventDown.post(tap: .cghidEventTap)
        
        // Small delay between key down and key up
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) {
            print("⌨️ Posting key up event...")
            eventUp.post(tap: .cghidEventTap)
        }
        
        print("✅ Sent keyboard event: keyCode=\(keyCode), flags=\(flags)")
    }
    
    private func checkAndRequestPermissionsIfNeeded() {
        // Silent posture read (never prompts): the Permissions tab owns the
        // grant UI. The old comment referenced startup prompts; those are
        // deleted along with the launch wizard.
        guard !permissionCheckCompleted else { return }

        permissionCheckCompleted = true
        hasAccessibilityPermissions = AccessibilityPermission.isEffectivelyTrusted()

        if hasAccessibilityPermissions {
            print("✅ Desktop Switch: Accessibility permissions available")
        } else {
            print("⚠️ Desktop Switch: Accessibility permissions needed - grant in Settings → Permissions")
        }
    }

    // Public method to manually refresh permissions (useful after user grants access)
    func refreshPermissions() {
        hasAccessibilityPermissions = AccessibilityPermission.isEffectivelyTrusted()
        if hasAccessibilityPermissions {
            print("✅ Accessibility permissions refreshed and available")
            edgeActionError = nil
        }
    }
}

// MARK: - Edge Overlay Panel

class EdgeOverlayPanel: NSPanel {
    // MARK: - Properties
    private let action: EdgeAction
    private weak var manager: EdgeGlowManager?
    private var trackingArea: NSTrackingArea?
    private var glowView: EdgeGlowRenderView?
    
    // MARK: - Initialization
    
    init(contentRect: NSRect, action: EdgeAction, manager: EdgeGlowManager) {
        self.action = action
        self.manager = manager
        
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        
        setupPanel()
        setupGlowView()
        setupTracking()
    }
    
    // MARK: - Panel Setup
    
    private func setupPanel() {
        // Make panel transparent and always on top
        self.isOpaque = false
        self.hasShadow = false
        self.backgroundColor = .clear
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        
        // Make panel ignore mouse events except for tracking
        self.ignoresMouseEvents = false
        
        // Note: canBecomeKey and canBecomeMain are read-only properties,
        // but the panel configuration should prevent this automatically
        
        // Make sure panel stays visible
        self.hidesOnDeactivate = false
    }
    
    private func setupGlowView() {
        let glowView = EdgeGlowRenderView(frame: self.contentView?.bounds ?? .zero)
        glowView.autoresizingMask = [.width, .height]
        
        // Enable layer backing for animations
        glowView.wantsLayer = true
        glowView.layer?.opacity = 0.5
        
        self.contentView = glowView
        self.glowView = glowView
    }
    
    private func setupTracking() {
        guard let contentView = self.contentView else { return }
        
        // Remove existing tracking area
        if let existingArea = trackingArea {
            contentView.removeTrackingArea(existingArea)
        }
        
        // Create new tracking area for the entire panel
        let area = NSTrackingArea(
            rect: contentView.bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        trackingArea = area
        contentView.addTrackingArea(area)
    }
    
    // MARK: - Public Methods
    
    func updateGlowAppearance(color: NSColor) {
        glowView?.updateGlowColor(color)
    }
    
    // MARK: - Mouse Events
    
    override func mouseEntered(with event: NSEvent) {
        manager?.onHoverBegan(panel: self)
    }
    
    override func mouseExited(with event: NSEvent) {
        manager?.onHoverEnded(panel: self)
    }
    
    override func mouseDown(with event: NSEvent) {
        print("🖱️ EdgeOverlayPanel: Mouse down detected on \(action.displayName) edge")
        // Trigger the desktop switching action
        manager?.onPanelClicked(action: action)
    }
    
    // MARK: - Layout Updates
    
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(frameRect, display: flag)
        setupTracking() // Recreate tracking area with new bounds
    }
}

// MARK: - Edge Glow Render View

class EdgeGlowRenderView: NSView {
    private var glowColor: NSColor = .systemBlue
    
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupView()
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupView()
    }
    
    private func setupView() {
        self.wantsLayer = true
    }
    
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    
    override func mouseDown(with event: NSEvent) {
        print("🖱️ EdgeGlowRenderView: Mouse down detected, forwarding to window")
        // Responder chain, NOT superview: as the window's contentView our
        // superview is nil, so the old forward consumed the click and the
        // panel never switched desktops. nextResponder is the panel.
        self.nextResponder?.mouseDown(with: event)
    }
    
    func updateGlowColor(_ color: NSColor) {
        glowColor = color
        needsDisplay = true
    }
    
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        
        let bounds = self.bounds
        
        // Create gradient for the glow effect
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let colors = [
            glowColor.withAlphaComponent(0.8).cgColor,
            glowColor.withAlphaComponent(0.4).cgColor,
            glowColor.withAlphaComponent(0.1).cgColor,
            glowColor.withAlphaComponent(0.0).cgColor
        ]
        
        guard let gradient = CGGradient(
            colorsSpace: colorSpace,
            colors: colors as CFArray,
            locations: [0.0, 0.3, 0.7, 1.0]
        ) else { return }
        
        // Determine gradient direction based on panel position
        let isLeftEdge = bounds.width <= bounds.height // Assume left if narrow and tall
        
        let startPoint: CGPoint
        let endPoint: CGPoint
        
        if isLeftEdge {
            // Left edge: glow extends rightward
            startPoint = CGPoint(x: bounds.minX, y: bounds.midY)
            endPoint = CGPoint(x: bounds.maxX, y: bounds.midY)
        } else {
            // Right edge: glow extends leftward
            startPoint = CGPoint(x: bounds.maxX, y: bounds.midY)
            endPoint = CGPoint(x: bounds.minX, y: bounds.midY)
        }
        
        // Draw the gradient
        context.drawLinearGradient(
            gradient,
            start: startPoint,
            end: endPoint,
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        
        // Add a subtle inner glow
        context.saveGState()
        context.setBlendMode(.overlay)
        context.setFillColor(glowColor.withAlphaComponent(0.2).cgColor)
        context.fill(bounds)
        context.restoreGState()
    }
    

}

