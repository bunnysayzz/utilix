import SwiftUI
import AppKit
import ApplicationServices
import CoreLocation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

// MARK: - UtilitySection palette helpers
private extension UtilitySection {
    /// Clipboard, Snippets and Emoji render an inline, searchable item list in
    /// their pane: the palette's search text filters those lists, so typing
    /// must not trigger a system-wide Spotlight search.
    var isSearchableDetail: Bool {
        self == .clipboardHistory || self == .snippets || self == .emoji
    }
}

// MARK: - Command Palette View
// Redefined premium dashboard with custom inline morphing transition animations.
// When clicking a tile, other tiles fade/collapse and the selected tile expands
// inline on the main page, creating a fluid, modern liquid morph effect!

struct CommandPaletteView: View {
    @ObservedObject var utilities: Utilities
    /// Observed so the AI global key can drive the mode from outside the view:
    /// `CommandPaletteController.switchToAIMode()` is what the key calls, and
    /// the view adopts it below.
    @ObservedObject var controller: CommandPaletteController
    
    // The page follows the fingers 1:1, hard-clamped to the strip ends.
    // Commit rules: past ~42% of the page width it flips, otherwise it springs
    // back. A flick commits even on short travel. Travel under the dead zone
    // is finger jitter, reset silently instead of animating a visible wobble.
    // Swipes into the empty side hold the edge still and reset silently —
    // no rubber-band, no re-commit wobble. Shared by the live drag and the
    // commit check so what you see is what gets judged.
    private static let pageCommitRatio: CGFloat = 0.42
    private static let pageFlickMinTravel: CGFloat = 0.08
    private static let pageDeadZone: CGFloat = 6
    /// Detail-list render page: bounded rows per pane with "show all"
    /// (Maccy-style). Filtering still scans everything; only row BUILD is
    /// capped, the per-row layout cost that froze 500-item histories.
    fileprivate static let detailRowPage = 100
    
    @State private var searchText = ""
    @State private var isAIMode = false
    @State private var spotlightResults: [SpotlightResult] = []
    /// True between schedule and arrival (drives the "Searching apps…"
    /// skeleton instead of flashing "No results" in the debounce gap).
    @State private var spotlightIsSearching: Bool = false
    /// Debounce + generation guard for spotlight: per-keystroke dir scans are
    /// coalesced to ~150ms and stale background results are dropped.
    @State private var spotlightWorkItem: DispatchWorkItem?
    @State private var spotlightGeneration = 0
    @State private var hoveredTile: String? = nil
    @State private var selectedIndex = 0
    
    // Core expansion state
    @State private var selectedTileId: String? = "keep_awake"
    @State private var selectedDetailIndex: Int = 0
    /// Hovered snippet row: pills appear on hover OR keyboard selection.
    /// The trailing slot is always reserved, so fading pills in never moves
    /// the text a single point. (Clipboard rows own their hover locally —
    /// parent-owned hover invalidated the whole list per pointer move.)
    @State private var hoveredSnippetIdx: Int? = nil
    @State private var isSidebarFocused = true
    /// Clipboard type filter (All/Text/Images/Files/Links). Search + type
    /// combine; resetted when leaving the pane (see onChange of tile).
    @State private var clipboardTypeFilter: ClipTypeFilter = .all
    /// ClipFilter criteria (app + since): nil/any matches everything, so
    /// the menus below are pure narrowing with honest "All" defaults.
    @State private var clipboardFilterApp: String? = nil
    @State private var clipboardFilterDays: Int? = nil
    /// Bounded detail renders (Maccy-style): clipboard/snippet lists render
    /// the first 100 matches with a "show all" affordance instead of all 500
    /// rows. Row count is the render cost that matters (regex + icons + text
    /// layout per row per body eval).
    @State private var clipboardRowLimit: Int = CommandPaletteView.detailRowPage
    @State private var snippetRowLimit: Int = CommandPaletteView.detailRowPage

    // MARK: - What's New banner state
    // Retained while the banner view exists below; no sender posts anymore
    // (silent updates), so these stay nil and the banner never shows.

    
    // Steam animation state
    @State private var steamOffset1: CGFloat = 0
    @State private var steamOffset2: CGFloat = 0
    @State private var steamOpacity: Double = 0.5
    
    // Laser scanning state
    @State private var scanLaserY: CGFloat = 0
    @State private var isLaserAnimating = false
    
    // Edge Glow configuration state
    @AppStorage("EdgeGlow.themeName") private var edgeGlowThemeName: String = "Ice Blizzard"
    @State private var edgeGlowWidthName: String = EdgeGlowWidth.medium.rawValue

    // Snippet Form states
    @State private var newSnippetTitle = ""
    @State private var newSnippetContent = ""
    @State private var newSnippetAbbreviation = ""
    @State private var isCreatingSnippet = false
    /// Non-nil while the form edits an existing snippet instead of creating.
    @State private var editingSnippetID: UUID?
    /// Inline validation message; the draft is never cleared on failure.
    @State private var snippetFormError: String? = nil

    // Inline QR composer states
    @State private var isQRComposerOpen = false
    @State private var qrNewTitle = ""
    @State private var qrNewContent = ""
    @State private var isGeneratingQR = false
    /// QR pane tab (Generate = existing composer+list; Scan = decode image).
    @State private var qrPaneTab: QRPaneTab = .generate
    @State private var showingQRScanPicker = false
    @State private var qrScanDragOver = false
    @State private var isScanningQR = false
    @State private var scannedQRPayloads: [String] = []
    @State private var qrScanError: String? = nil
    /// Code settings (S5): error-correction level, export size and quiet zone.
    /// Mirrors the persisted values (QRCorrectionLevel/QRExportSize/QRStyle),
    /// so the composer shows the same settings the export will use.
    @State private var qrLevel: QRCorrectionLevel = .selected
    @State private var qrExportSize: QRExportSize = .selected
    @State private var qrKeepsMargin: Bool = QRStyle.keptQuietZoneByDefault
    /// Wi-Fi builder disclosure + fields (fills composer content on Apply).
    @State private var isWiFiBuilderOpen = false
    @State private var wifiSSID = ""
    @State private var wifiPassword = ""
    @State private var wifiAuth: WiFiAuth = .wpa
    @State private var wifiHidden = false
    /// Typed-kind builders (QRTypedBuilders): one disclosure per kind,
    /// each Apply fills the composer content field. Text remains the
    /// default free-form path (no disclosure needed).
    @State private var qrKindURL = ""
    @State private var qrKindEmailTo = ""
    @State private var qrKindEmailSubject = ""
    @State private var qrKindEmailBody = ""
    @State private var qrKindSMSNumber = ""
    @State private var qrKindSMSBody = ""
    @State private var qrKindPhone = ""
    @State private var qrKindLat = ""
    @State private var qrKindLon = ""
    @State private var qrKindEventTitle = ""
    @State private var qrKindEventStart = ""
    @State private var qrKindEventEnd = ""
    @State private var qrKindEventLocation = ""
    @State private var qrKindContactName = ""
    @State private var qrKindContactPhone = ""
    @State private var qrKindContactEmail = ""

    private enum QRPaneTab: String, CaseIterable {
        case generate = "Generate"
        case scan = "Scan"
    }

    /// Per-payload Wi-Fi PSK reveal (S7: masked by default, the set holds
    /// revealed payload strings only while the pane is open).
    @State private var revealedWiFiPayloads: Set<String> = []

    /// Scanned Wi-Fi payload row: PSK masked by default with a reveal
    /// toggle (S7). Copy always copies the FULL payload (masked display
    /// must never truncate what lands on the clipboard).
    private struct WiFiPayloadRow: View {
        let payload: String
        let revealed: Bool
        let onToggleReveal: () -> Void
        let onCopy: () -> Void
        let onCreateCode: () -> Void

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text((WiFiQR.parse(payload)?.maskedPayload(revealed: revealed)) ?? payload)
                    .font(UXFont.mono())
                    .foregroundColor(UXColors.textPrimary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                HStack(spacing: 12) {
                    Button(revealed ? "Hide" : "Reveal") { onToggleReveal() }
                        .font(UXFont.captionEmphasis())
                        .foregroundColor(UXColors.accentWarning)
                        .buttonStyle(.plain)
                    Button("Copy") { onCopy() }
                        .font(UXFont.captionEmphasis())
                        .foregroundColor(UXColors.ember)
                        .buttonStyle(.plain)
                    Button("Create Code") { onCreateCode() }
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                        .buttonStyle(.plain)
                    Text("Wi-Fi config")
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.accentSuccess)
                }
            }
        }
    }

    // Inline file compressor states (settings persisted, see keys below).
    @State private var isFileComposerOpen = false
    @State private var compressQuality: Double = UserDefaults.standard.object(forKey: "utilix_compress_quality") as? Double ?? 80
    /// Convert step: target format (writers gated at runtime, VMs may lack
    /// HEIC/WebP), long-edge cap (0 = original size), EXIF/GPS strip.
    @State private var compressFormat: ImageTargetFormat = ImageTargetFormat(rawValue: UserDefaults.standard.string(forKey: "utilix_compress_format") ?? "jpeg") ?? .jpeg
    @State private var compressMaxEdge: Int = UserDefaults.standard.object(forKey: "utilix_compress_edge") as? Int ?? 0
    @State private var compressStripEXIF: Bool = UserDefaults.standard.object(forKey: "utilix_compress_stripexif") as? Bool ?? true
    /// Staged queue (multi-drop/pick, capped by history room). Replaces the
    /// old single-file slot (multi-drop silently kept one).
    @State private var compressQueue: [URL] = []
    @State private var isCompressingFile = false
    /// Completions this batch (done-notification tally on drain).
    @State private var compressBatchDone = 0
    /// Files the batch started with, so the running control can say "3 of 5"
    /// and a stop can say how far it got (audit FC3).
    @State private var compressBatchTotal = 0
    /// Cancel flag for the running batch: the drain checks it between files.
    @State private var compressCancel: WorkCancellation? = nil
    /// Batch outcome line (compressed / stopped). Separate from compressError:
    /// stopping is not a failure and must not wear an error banner (audit FC3).
    @State private var compressBatchNote: String? = nil
    /// Save All (audit FC4) in flight: its own flag and note, so a batch save
    /// and a compression batch never share state.
    @State private var compressSaveJob: WorkCancellation? = nil
    @State private var compressSaveNote: String? = nil
    @State private var compressDragOver = false
    @State private var showingFilePicker = false

    // Inline PDF Toolkit states (mode inside the compressor composer).
    // Staged files (PDFs + images, capped like the compress queue),
    // rotation/split/reorder outputs save beside the source via Save panel.
    @State private var compressMode = 0 // 0 = Compress, 1 = PDF Tools
    @State private var pdfStaged: [URL] = []
    @State private var pdfDragOver = false
    @State private var showingPDFPicker = false
    @State private var pdfWorking = false
    @State private var pdfError: String? = nil
    @State private var pdfSplitRanges = ""
    @State private var pdfPageOrder: [Int] = []
    @State private var pdfPageCount = 0
    // EXIF inspector state (first staged image; refreshed on queue change).
    @State private var exifRows: [ExifEngine.Row] = []
    @State private var exifFile: URL? = nil
    @State private var exifError: String? = nil
    @State private var exifCoordinate: CLLocationCoordinate2D? = nil
    // Archive mode state (any files/folders; archives extract in place).
    @State private var archiveStaged: [URL] = []
    @State private var archiveDragOver = false
    @State private var showingArchivePicker = false
    @State private var archiveWorking = false
    @State private var archiveError: String? = nil
    @State private var archiveListing: String? = nil
    /// Live progress of a running create/extract (0...1) and the entry it is on.
    /// The CLI version could only say "working"; this is why the zip path moved
    /// onto ZIPFoundation.
    @State private var archiveProgress: Double = 0
    @State private var archiveProgressLabel: String? = nil
    /// Cancel handle for the running job.
    @State private var archiveJob: WorkCancellation? = nil

    // Inline batch-rename states. Files cap at 1,000 (v1 honesty: preview
    // stays instant, no main-thread crawl on giant drops).
    static let maxRenameFiles = 1000
    @State private var isRenameComposerOpen = false
    @State private var renameFiles: [URL] = []
    /// Files the running batch started with and how many it has reached, so a
    /// long apply can say "12 of 400" instead of showing a bare spinner
    /// (audit BR4).
    @State private var renameBatchTotal = 0
    @State private var renameBatchDone = 0
    @State private var renameCancel: WorkCancellation? = nil
    /// Batch outcome line. Separate from renameError: a stop is not a failure.
    @State private var renameBatchNote: String? = nil
    @State private var renameRuleDrafts: [RenameRuleDraft] = [RenameRuleDraft(kind: .replace)]
    @State private var renameApplying = false
    @State private var renameConfirming = false
    @State private var renameDragOver = false
    @State private var showingRenamePicker = false

    // Auto-type draft: editable here before firing. Prefilled from the
    // clipboard on first open; the manager owns speed/indent/progress.
    @State private var autoTypeDraft = ""
    @State private var autoTypeDraftLoaded = false
    @State private var macVisionCopiedFlash = false
    /// Inline capture pre-flight error (denied/disabled), no silent dismiss.
    @State private var macVisionPaneError: String? = nil
    /// Enter-key primary triggers for the shared sub-panes (Pomodoro toggle,
    /// color pick, devtools run). Plain Ints, increment to fire.
    @State private var pomodoroPrimaryToken = 0
    @State private var colorPickerPrimaryToken = 0
    @State private var devToolsPrimaryToken = 0
    @State private var translatePrimaryToken = 0
    
    @FocusState private var isSearchFocused: Bool
    /// QR composer retry: failure keeps the composer open with the caret back
    /// in the content field (used to require reopening manually).
    @FocusState private var isQRContentFocused: Bool
    @Namespace private var modeSwitchNS
    @State private var aiGlowPhase = false
    // Live horizontal drag distance while the user swipes between pages.
    @State private var pageDragTranslation: CGFloat = 0
    // Row currently showing the green “Copied” state before the palette closes.
    @State private var copiedClipboardItem: String? = nil
    @State private var copiedSnippetItem: UUID? = nil
    // ⌘K action menu selection (index into the open menu's items).
    @State private var actionMenuTarget: ActionMenuTarget? = nil
    @State private var selectedActionIndex: Int = 0
    // Clipboard edit sheet (text/rtf only): id + draft + inline error.
    // Images/files have no editable text, pencil hidden for them.
    @State private var editingClipboardID: UUID? = nil
    @State private var editingClipboardText: String = ""
    @State private var editingClipboardError: String? = nil
    // Temp-note footer feedback: copy flash + destructive-clear confirm.
    @State private var noteCopiedFlash = false
    @State private var showingNoteClearConfirm = false
    /// Compact bug-report popover (footer bug icon + "Report a Bug"
    /// command). Bug-only fast path; the full Bug/Idea card stays in
    /// Settings → About. Bracketed as modal while open (resign-key must
    /// not dismiss the palette mid-report) and closed first on Esc.
    @State private var showingFeedbackPopover = false    // Converter row currently showing the green “Copied” flash.
    @State private var flashedConverterQuery: String? = nil
    // Destructive wipes confirm first (clipboard history, Trash).
    @State private var showingClearHistoryConfirm = false
    @State private var showingPaletteEmptyTrashConfirm = false
    @State private var paletteEmptyTrashCount = 0
    
    // MARK: - Ambient Dock Support
    // The dock mirrors the menu-bar dropdown: every utility the user enabled
    // in Settings → Utilities appears here, in the same order, with the same
    // canonical name/icon. Disabled utilities disappear from both places at
    // once. (The string `id` is only kept for palette search-command routing.)
    private struct DockUtility: Identifiable {
        let id: String
        let section: UtilitySection
        let name: String
        let icon: String
        let color: Color
    }
    
    private var utilityItems: [DockUtility] {
        UtilitySection.displayOrder
            .filter { utilities.isUtilityEnabled($0) }
            .map { section in
                DockUtility(
                    id: section.paletteUtilityID,
                    section: section,
                    name: section.displayName,
                    icon: section.symbolName,
                    color: Self.tint(for: section)
                )
            }
    }
    
    private var selectedSection: UtilitySection? {
        utilityItems.first(where: { $0.id == selectedTileId })?.section
    }

    /// After a successful Send-to (receipt-bearing store write or shared
    /// draft), jump the pane to the destination so the delivered text is
    /// visible. Drafts (autoType/translate/devTools) are consumed on open;
    /// note/snippet are live stores. No-op in menu-bar-only mode.
    private func navigateToSendTarget(_ target: SendTarget) {
        let section: UtilitySection
        switch target {
        case .tempNote: section = .tempNote
        case .snippet: section = .snippets
        case .autoType: section = .autoTyping
        case .translate: section = .translate
        case .devTools: section = .devTools
        }
        guard utilities.interfaceMode.isPaletteEnabled else { return }
        searchText = ""
        pinnedPaneID = nil
        if utilityItems.contains(where: { $0.id == section.paletteUtilityID }) {
            selectedTileId = section.paletteUtilityID
        }
        selectedDetailIndex = 0
        isSidebarFocused = false
    }
    

    // Single-accent discipline: every dock utility shares the ember brand
    // color. Selection, primary actions, and focus are the only places
    // saturated color appears in the chrome; utility identity is carried by
    // the icon glyph and label, not a per-utility rainbow tint.
    private static func tint(for section: UtilitySection) -> Color {
        UXColors.ember
    }
    
    private var activeUtilityColor: Color {
        UXColors.ember
    }
    
    private var isSearching: Bool { !searchText.isEmpty }

    // MARK: - Search debounce + memo
    /// Ranked results recompute once per settled query (~50ms), not once per
    /// body eval: filteredCommands/converterResults read these snapshots.
    /// Typing stays instant (the field is unbound); only the expensive rank
    /// waits out the burst. Spotlight keeps its own 150ms guard.
    @State private var rankedQuery: String = ""
    @State private var rankWorkItem: DispatchWorkItem?
    /// Per-evaluation memo so the 4-6 body reads of filteredCommands per
    /// render share one rank pass (plus the onEnter/actionMenu/spotlight
    /// callers that fire mid-render).
    @State private var rankCacheKey: String = "\u{0}"
    @State private var rankCacheValue: [PaletteCommand] = []
    @State private var converterCacheKey: String = "\u{0}"
    @State private var converterCacheValue: [ConverterResult] = []
    /// Snapshot inputs so a mid-render store mutation can't desync the memo.
    @State private var rankCacheEnabledCount: Int = -1

    /// Pane explicitly opened from a search hit. While pinned, the query stays
    /// in the field (and keeps filtering detail lists) but the pane, not the
    /// result list, owns Enter and the right-hand workspace. Typing again
    /// unpins back to results.
    @State private var pinnedPaneID: String? = nil

    private var showingResults: Bool { isSearching && pinnedPaneID == nil }
    
    /// Rank-memo key (query + enable count + settings revision + pin +
    /// tile). The revision closes O13: alias/favorite/enable writes while
    /// the palette is open invalidate instead of serving stale ranks.
    /// Static so tests pin the format without a view.
    static func rankMemoKey(query: String, enabledCount: Int, revision: Int,
                            pinnedPaneID: String?, selectedTileId: String?) -> String {
        "\(query)\u{1F}\(enabledCount)\u{1F}\(revision)\u{1F}\(pinnedPaneID ?? "")\u{1F}\(selectedTileId ?? "")"
    }

    private var filteredCommands: [PaletteCommand] {
        // Memoized rank pass (see rankedQuery): body reads this 4-6x per
        // render plus mid-render callers, one rank per settled query.
        // NOTE: mutating rankCacheKey/Value here is a render-time memo, not
        // app state (same discipline as the converter memo below): it never
        // drives layout identity, only skips a repeat rank pass.
        let enabledCount = UtilitySection.displayOrder.filter { utilities.isUtilityEnabled($0) }.count
        let searching = !rankedQuery.isEmpty && pinnedPaneID == nil
        let key = Self.rankMemoKey(query: rankedQuery, enabledCount: enabledCount,
                                   revision: PaletteCommand.settingsRevision(),
                                   pinnedPaneID: pinnedPaneID, selectedTileId: selectedTileId)
        if key == rankCacheKey { return rankCacheValue }
        let value = rankCommands(query: rankedQuery, searching: searching)
        // Defer the store so a mid-render write can't fault ("tried to
        // update multiple times per frame") when several body reads miss.
        let captured = value
        DispatchQueue.main.async {
            // Stale guard: a newer query settled while this render ran.
            let fresh = Self.rankMemoKey(query: self.rankedQuery,
                                         enabledCount: UtilitySection.displayOrder.filter { self.utilities.isUtilityEnabled($0) }.count,
                                         revision: PaletteCommand.settingsRevision(),
                                         pinnedPaneID: self.pinnedPaneID, selectedTileId: self.selectedTileId)
            if key == fresh {
                self.rankCacheKey = key
                self.rankCacheValue = captured
            }
        }
        _ = rankCacheEnabledCount
        return value
    }

    /// Pure rank core (no body reads): safe to call from the memo above.
    /// `searching` mirrors isSearching for the SETTLED query (the live
    /// field may already hold the next keystroke mid-debounce).
    private func rankCommands(query: String, searching: Bool? = nil) -> [PaletteCommand] {
        let isActiveSearch = searching ?? isSearching
        let visible = PaletteCommand.visibleCommands(from: utilities)
        guard isActiveSearch else {
            // Empty query: favorites float first, catalog order preserved
            // within each partition (stable muscle memory).
            let favs = favoriteCommandIDs
            guard !favs.isEmpty else { return visible }
            return visible.filter { favs.contains($0.id) } + visible.filter { !favs.contains($0.id) }
        }
        let q = query.lowercased()
        // Rank by match quality first (exact > prefix > word > substring >
        // subsequence > typo), then layer on a small usage/recently-used boost
        // so the most common actions float to the top without ever outranking
        // a genuinely better match. UserDefaults is read once per evaluation,
        // not once per command. Strict aliases (cb→clipboard) outrank
        // everything, predictable jump keywords, Raycast-style.
        let usage = commandUsageCounts
        let lastUsed = (UserDefaults.standard.dictionary(forKey: PaletteCommand.lastUsedKey) as? [String: Double]) ?? [:]
        let now = Date().timeIntervalSince1970
        return PaletteCommand.ranked(commands: visible, query: q, aliases: commandAliases,
                                     usage: usage, lastUsed: lastUsed, now: now,
                                     favorites: favoriteCommandIDs)
    }
    
    // MARK: - Body
    var body: some View {
        VStack(spacing: 0) {
            // Drag handle bar, enables dragging the borderless palette
            dragHandle

            // Search and AI are two coherent "pages" laid side by side in a
            // horizontal pager. A two-finger trackpad swipe (or a horizontal
            // drag) slides between them while the chrome (drag handle above,
            // footer + mode switch below) stays perfectly still. Both panes
            // stay alive, so an in-flight chat survives page switches.
            GeometryReader { geo in
                let pageWidth = geo.size.width
                let pageHeight = geo.size.height
                ZStack(alignment: .leading) {
                    // Both pages stay at full opacity: the strip is clipped to
                    // the container, so the arriving page is revealed purely by
                    // sliding. (A per-frame crossfade here forced the heavy
                    // chat hierarchy to recomposite every frame, the lag.)
                    HStack(spacing: 0) {
                        searchPane
                            .frame(width: pageWidth, height: pageHeight)
                        aiPane
                            .frame(width: pageWidth, height: pageHeight)
                    }
                    .offset(x: pageOffsetX(pageWidth: pageWidth))
                }
                .frame(width: pageWidth, height: pageHeight, alignment: .leading)
                .clipped()
                .background(
                    HorizontalPageSwipeCatcher(
                        pageWidth: pageWidth,
                        onProgress: { translation in
                            updatePageDrag(translation: translation)
                        },
                        onEnded: { translation, flicked in
                            finishPageDrag(translation: translation, pageWidth: pageWidth, flicked: flicked)
                        }
                    )
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().background(UXColors.border)
            footerBar
        }
        // Undo toast floats above the footer (overlay, not inserted): an
        // inserted row would shove the footer down for its 5s lifetime.
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                PasteNoticeBanner(store: utilities)
                UndoDeleteBanner(utilities: utilities)
            }
            .padding(.bottom, 52)
        }
        // ⌘K action menu floats above everything (dismisses on backdrop tap
        // or Esc, which the catcher routes here first).
        .overlay {
            actionMenuOverlay
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            ZStack {
                if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                    UXColors.canvas
                } else {
                    VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow)
                    // Ladder wash over the blur: keeps white text contrast
                    // identical to the old solid canvas while letting the
                    // desktop bleed through like Tahoe chrome.
                    UXColors.canvas.opacity(0.72)
                }
            }
        )
        .onAppear {
            isSearchFocused = true
            // The controller can ask for AI before this view exists (the AI
            // global key summons the palette and sets the mode in one go), so
            // the first paint adopts whatever mode it holds.
            if controller.paletteMode == .ai, !isAIMode {
                isAIMode = true
                isSearchFocused = false
            }
            controller.updatePanelHeight(isAIMode: isAIMode)
            // Ensure a valid tile is selected (e.g. Keep Awake may be disabled).
            if !utilityItems.contains(where: { $0.id == selectedTileId }) {
                selectedTileId = utilityItems.first?.id
                selectedDetailIndex = 0
            }
        }
        .onChange(of: isAIMode) { newValue in
            controller.updatePanelHeight(isAIMode: newValue)
        }
        .onChange(of: controller.currentMode) { mode in
            // Outside request (the AI global key, or a modal that left the
            // palette in AI). `setMode` is guarded, so agreeing is a no-op.
            setMode(ai: mode == .ai)
        }
        .confirmationDialog(
            "Empty the Trash?",
            isPresented: $showingPaletteEmptyTrashConfirm,
            titleVisibility: .visible
        ) {
            Button("Empty \(paletteEmptyTrashCount) Items", role: .destructive) {
                utilities.emptyTrash()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everything in the Trash will be permanently deleted. This can't be undone.")
        }
        .onChange(of: utilities.trashConfirmRequested) { requested in
            // Palette-command path: convert the flag into the shared
            // confirm dialog with a live count, then reset (a stale true
            // must never re-prompt).
            guard requested else { return }
            utilities.trashConfirmRequested = false
            paletteEmptyTrashCount = utilities.trashItemCount
            showingPaletteEmptyTrashConfirm = true
        }
        .onChange(of: utilityItems.map(\.id)) { ids in
            // If the selected utility got disabled in Settings while the
            // palette is open, fall back to the first enabled utility.
            if let current = selectedTileId, !ids.contains(current) {
                selectedTileId = ids.first
                selectedDetailIndex = 0
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("UtilixPaletteDidShow"))) { _ in
            // The panel hides with orderOut(), which never re-triggers onAppear,
            // so re-assert the visible pane's focus every time it reappears.
            if !isAIMode {
                isSearchFocused = true
                // Slow activation can drop the synchronous focus request
                // (window isn't key yet): one short retry, then give up.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    if !controller.isPaletteKeyWindow {
                        isSearchFocused = false
                        isSearchFocused = true
                    }
                }
            }
            copiedClipboardItem = nil
            copiedSnippetItem = nil
            flashedConverterQuery = nil
            actionMenuTarget = nil
            selectedActionIndex = 0
            // Fresh summon = fresh selection. Stale selectedIndex/pinned pane
            // used to persist across summons (possible out-of-range Enter on
            // a shifted async list). Query + mode intentionally preserved.
            selectedIndex = 0
            selectedDetailIndex = 0
            hoveredSnippetIdx = nil
            pinnedPaneID = nil
            // Refresh the currency converter's rate cache (no-op when fresh).
            utilities.refreshExchangeRatesIfStale()
        }
        .onChange(of: showingFilePicker || showingRenamePicker || showingQRScanPicker || editingClipboardID != nil || showingFeedbackPopover) { presenting in
            // File panels + edit sheet + feedback popover above the palette
            // must not resign-key dismiss it (previously only attach-image
            // bracketed).
            if presenting { controller.beginModal() } else { controller.endModal() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .utilixOpenFeedbackPopover)) { _ in
            // "Report a Bug" search command lands on the compact popover
            // (not Settings): drop search focus so keystrokes reach the
            // popover fields, not the result list.
            isSearchFocused = false
            showingFeedbackPopover = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .utilixPaletteOpenUtility)) { note in
            // Deep links from the menu-bar dropdown land on the exact utility
            // pane instead of opening a separate small window.
            guard let id = note.userInfo?["id"] as? String else { return }
            let createSnippet = (note.userInfo?["createSnippet"] as? Bool) ?? false
            let editingIDString = note.userInfo?["editingSnippetID"] as? String
            if isAIMode {
                setMode(ai: false)
            }
            withAnimation(UXAnimation.snappy) {
                searchText = ""
                pinnedPaneID = nil
                if utilityItems.contains(where: { $0.id == id }) {
                    selectedTileId = id
                }
                selectedDetailIndex = 0
                isSidebarFocused = false
                isQRComposerOpen = false
                isFileComposerOpen = false
                if let editingIDString,
                   let editingID = UUID(uuidString: editingIDString),
                   let snippet = utilities.snippets.first(where: { $0.id == editingID }) {
                    startEditingSnippet(snippet)
                } else if createSnippet {
                    editingSnippetID = nil
                    newSnippetTitle = ""
                    newSnippetContent = ""
                    newSnippetAbbreviation = ""
                    snippetFormError = nil
                    isCreatingSnippet = true
                }
            }
        }
        .background(
            KeyboardNavigationHandler(
                isEnabled: !isAIMode,
                searchFieldFocused: isSearchFocused,
                isAIMode: isAIMode,
                // Bare → pages to AI only in neutral Search chrome: a detail
                // pane with no sidebar focus, no query typing, no ⌘K menu.
                wantsForwardOnRightArrow: !isAIMode && !isSidebarFocused && !isSearching && actionMenuTarget == nil,
                onArrowUp: {
                    // ⌘K menu owns arrows while open (both modes).
                    if actionMenuTarget != nil {
                        selectedActionIndex = max(0, selectedActionIndex - 1)
                        return
                    }
                    if showingResults {
                        let totalResults = totalResultCount
                        if totalResults > 0 {
                            selectedIndex = max(0, selectedIndex - 1)
                        }
                    } else if isSidebarFocused {
                        // Navigate sidebar up
                        if let currentId = selectedTileId,
                           let idx = utilityItems.firstIndex(where: { $0.id == currentId }) {
                            let nextIdx = max(0, idx - 1)
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                                selectedTileId = utilityItems[nextIdx].id
                                selectedDetailIndex = 0
                            }
                        }
                    } else {
                        // Navigate internal details list up
                        if selectedSection?.isSearchableDetail == true {
                            withAnimation(UXAnimation.snappy) {
                                selectedDetailIndex = max(0, selectedDetailIndex - 1)
                            }
                        }
                    }
                },
                onArrowDown: {
                    if actionMenuTarget != nil {
                        if let target = actionMenuTarget {
                            selectedActionIndex = min(max(0, actionMenuItems(for: target).count - 1), selectedActionIndex + 1)
                        }
                        return
                    }
                    if showingResults {
                        let totalResults = totalResultCount
                        if totalResults > 0 {
                            selectedIndex = min(totalResults - 1, selectedIndex + 1)
                        }
                    } else if isSidebarFocused {
                        // Navigate sidebar down
                        if let currentId = selectedTileId,
                           let idx = utilityItems.firstIndex(where: { $0.id == currentId }) {
                            let nextIdx = min(utilityItems.count - 1, idx + 1)
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                                selectedTileId = utilityItems[nextIdx].id
                                selectedDetailIndex = 0
                            }
                        }
                    } else if let section = selectedSection {
                        // Navigate internal details list down
                        switch section {
                        case .clipboardHistory:
                            // Same list the pane draws (clipboardRows), or
                            // selection lands on a row the user cannot see.
                            let filtered = clipboardRows()
                            withAnimation(UXAnimation.snappy) {
                                selectedDetailIndex = min(max(0, filtered.count - 1), selectedDetailIndex + 1)
                            }
                        case .snippets:
                            let filtered = utilities.snippets.filter { item in
                                searchText.isEmpty ? true : (item.title.lowercased().contains(searchText.lowercased()) || item.content.lowercased().contains(searchText.lowercased()) || (item.abbreviation?.lowercased().contains(searchText.lowercased()) ?? false))
                            }
                            withAnimation(UXAnimation.snappy) {
                                selectedDetailIndex = min(max(0, filtered.count - 1), selectedDetailIndex + 1)
                            }
                        case .emoji:
                            // Grid has no list widget: arrows move a selected
                            // index over the flat match list (Enter picks it,
                            // pane highlights it). Previously keyboard-dead.
                            let count = EmojiCatalog.search(searchText).count
                            withAnimation(UXAnimation.snappy) {
                                selectedDetailIndex = min(max(0, count - 1), selectedDetailIndex + 1)
                            }
                        default:
                            break
                        }
                    }
                },
                onArrowLeft: {
                    if !isSidebarFocused && !isSearching {
                        withAnimation(UXAnimation.snappy) {
                            isSidebarFocused = true
                        }
                    }
                },
                onArrowRight: {
                    if isSidebarFocused && !isSearching {
                        withAnimation(UXAnimation.snappy) {
                            isSidebarFocused = false
                        }
                    }
                },
                onEnter: {
                    // ⌘K menu owns Enter while open.
                    if let target = actionMenuTarget {
                        let items = actionMenuItems(for: target)
                        if selectedActionIndex >= 0 && selectedActionIndex < items.count {
                            items[selectedActionIndex].run()
                        }
                        return
                    }
                    if showingResults {
                        if selectedIndex >= 0 && selectedIndex < converterResults.count {
                            copyConverterResult(converterResults[selectedIndex])
                        } else if selectedIndex >= converterResults.count
                                    && selectedIndex < converterResults.count + filteredCommands.count {
                            let cmd = filteredCommands[selectedIndex - converterResults.count]
                            runPaletteCommand(cmd)
                        } else {
                            let spotlightIndex = selectedIndex - converterResults.count - filteredCommands.count
                            if spotlightIndex >= 0 && spotlightIndex < spotlightResults.count {
                                let sr = spotlightResults[spotlightIndex]
                                sr.open()
                                controller.hidePalette()
                            }
                        }
                    } else if isSidebarFocused {
                        withAnimation(UXAnimation.snappy) {
                            isSidebarFocused = false
                        }
                    } else if let section = selectedSection {
                        // Trigger the pane's primary action.
                        runPrimaryAction(for: section)
                    }
                },
                onEscape: {
                    // Feedback popover closes first (it owns focus while
                    // open; the staged cascade below must not hide the
                    // palette from under it).
                    if showingFeedbackPopover {
                        showingFeedbackPopover = false
                        return
                    }
                    // Inline forms close first (snippet composer is inline, not
                    // a sheet, the catcher would otherwise stage past it).
                    if isCreatingSnippet {
                        isCreatingSnippet = false
                        editingSnippetID = nil
                        newSnippetTitle = ""
                        newSnippetContent = ""
                        newSnippetAbbreviation = ""
                        return
                    }
                    // ⌘K menu closes before the staged cascade.
                    if actionMenuTarget != nil {
                        actionMenuTarget = nil
                        return
                    }
                    if pinnedPaneID != nil {
                        // First Esc steps back from a pinned pane to results.
                        pinnedPaneID = nil
                        selectedIndex = 0
                    } else if !searchText.isEmpty {
                        searchText = ""
                        selectedIndex = 0
                    } else if !isSidebarFocused {
                        withAnimation(UXAnimation.snappy) {
                            isSidebarFocused = true
                        }
                    } else {
                        controller.hidePalette()
                    }
                },
                onTab: {
                    setMode(ai: !isAIMode)
                },
                onGoBack: {
                    setMode(ai: false)
                },
                onGoForward: {
                    setMode(ai: true)
                },
                onDelete: {
                    // ⌫ deletes the keyboard-selected row in clipboard /
                    // snippets, keyboard parity for the hover-only pills.
                    // (Text editing never reaches here: the catcher passes
                    // those keystrokes through to the field.)
                    if selectedSection == .clipboardHistory {
                        let filtered = clipboardRows()
                        guard selectedDetailIndex >= 0, selectedDetailIndex < filtered.count else { return }
                        utilities.deleteClipboardItem(id: filtered[selectedDetailIndex].id)
                        if selectedDetailIndex >= filtered.count - 1 {
                            selectedDetailIndex = max(0, filtered.count - 2)
                        }
                    } else if selectedSection == .snippets {
                        let filtered = utilities.snippets.filter { item in
                            searchText.isEmpty ? true : (item.title.lowercased().contains(searchText.lowercased()) || item.content.lowercased().contains(searchText.lowercased()) || (item.abbreviation?.lowercased().contains(searchText.lowercased()) ?? false))
                        }
                        guard selectedDetailIndex >= 0, selectedDetailIndex < filtered.count else { return }
                        utilities.deleteSnippet(filtered[selectedDetailIndex])
                        if selectedDetailIndex >= filtered.count - 1 {
                            selectedDetailIndex = max(0, filtered.count - 2)
                        }
                    }
                },
                onActionMenu: {
                    openActionMenuForSelection()
                }
            )
        )
    }

    // MARK: - ⌘K Action Menu (Raycast-style)
    /// Secondary actions for the keyboard-selected search result. Fixed list
    /// (no type-to-filter in v1); arrows navigate, Enter runs, Esc closes.
    private enum ActionMenuTarget: Identifiable {
        case command(String), converter(String), spotlight(String)
        /// A clipboard row. Audit C5: row actions lived on hover only, so a
        /// keyboard user could select a row and then do nothing with it.
        case clipboard(UUID)
        /// A snippet row, same problem (audit S2).
        case snippet(UUID)
        var id: String {
            switch self {
            case .command(let i): return "cmd:\(i)"
            case .converter(let q): return "conv:\(q)"
            case .spotlight(let i): return "spot:\(i)"
            case .clipboard(let id): return "clip:\(id.uuidString)"
            case .snippet(let id): return "snip:\(id.uuidString)"
            }
        }
    }

    private struct ActionMenuItem: Identifiable {
        let id: String
        let icon: String
        let title: String
        let hint: String?
        let run: () -> Void
    }

    private func openActionMenuForSelection() {
        // ⌘K toggles.
        if actionMenuTarget != nil {
            actionMenuTarget = nil
            return
        }
        // The clipboard pane is the one detail pane whose row actions were
        // hover-only, so ⌘K reaches the selected row there (audit C5). Every
        // other detail pane owns visible controls.
        if !showingResults {
            switch selectedSection {
            case .clipboardHistory:
                let rows = clipboardRows()
                guard selectedDetailIndex >= 0, selectedDetailIndex < rows.count else { return }
                actionMenuTarget = .clipboard(rows[selectedDetailIndex].id)
            case .snippets:
                // Same filter the pane draws, so the menu never targets a row
                // the user cannot see.
                let rows = utilities.snippets.filter { item in
                    searchText.isEmpty ? true
                        : (item.title.lowercased().contains(searchText.lowercased())
                           || item.content.lowercased().contains(searchText.lowercased())
                           || (item.abbreviation?.lowercased().contains(searchText.lowercased()) ?? false))
                }
                guard selectedDetailIndex >= 0, selectedDetailIndex < rows.count else { return }
                actionMenuTarget = .snippet(rows[selectedDetailIndex].id)
            default:
                return
            }
            selectedActionIndex = 0
            return
        }
        if selectedIndex >= 0 && selectedIndex < converterResults.count {
            actionMenuTarget = .converter(converterResults[selectedIndex].query)
        } else if selectedIndex >= converterResults.count
                    && selectedIndex < converterResults.count + filteredCommands.count {
            actionMenuTarget = .command(filteredCommands[selectedIndex - converterResults.count].id)
        } else {
            let si = selectedIndex - converterResults.count - filteredCommands.count
            guard si >= 0 && si < spotlightResults.count else { return }
            actionMenuTarget = .spotlight(spotlightResults[si].id)
        }
        selectedActionIndex = 0
    }

    private func actionMenuItems(for target: ActionMenuTarget) -> [ActionMenuItem] {
        switch target {
        case .command(let id):
            guard let cmd = PaletteCommand.allCommands(from: utilities).first(where: { $0.id == id }) else { return [] }
            var items = [ActionMenuItem(id: "open", icon: "arrow.right.circle", title: cmd.title, hint: "⏎") {
                actionMenuTarget = nil
                runPaletteCommand(cmd)
            }]
            items.append(ActionMenuItem(id: "copy", icon: "doc.on.doc", title: "Copy command title", hint: nil) {
                utilities.copyToClipboard(cmd.title, addToHistory: false)
                actionMenuTarget = nil
            })
            let fav = favoriteCommandIDs.contains(id)
            items.append(ActionMenuItem(id: "fav", icon: fav ? "star.slash" : "star", title: fav ? "Remove from Favorites" : "Add to Favorites", hint: nil) {
                toggleFavorite(id)
                actionMenuTarget = nil
            })
            return items
        case .converter(let query):
            guard let result = converterResults.first(where: { $0.query == query }) else { return [] }
            return [
                ActionMenuItem(id: "copy", icon: "doc.on.doc", title: "Copy \(result.copyText)", hint: "⏎") {
                    copyConverterResult(result)
                    actionMenuTarget = nil
                },
                ActionMenuItem(id: "send-note", icon: "square.and.pencil", title: "Send answer to Temp Note", hint: nil) {
                    _ = utilities.sendToTempNote(result.copyText)
                    actionMenuTarget = nil
                },
            ]
        case .spotlight(let sid):
            guard let sr = spotlightResults.first(where: { $0.id == sid }) else { return [] }
            return [
                ActionMenuItem(id: "open", icon: "arrow.right.circle", title: "Open \(sr.name)", hint: "⏎") {
                    sr.open()
                    actionMenuTarget = nil
                    controller.hidePalette()
                },
                ActionMenuItem(id: "copy", icon: "doc.on.doc", title: "Copy path", hint: nil) {
                    utilities.copyToClipboard(sr.path, addToHistory: false)
                    actionMenuTarget = nil
                },
            ]
        case .snippet(let id):
            guard let snip = utilities.snippets.first(where: { $0.id == id }) else { return [] }
            var items = [
                ActionMenuItem(id: "copy", icon: "doc.on.doc", title: "Paste snippet", hint: "⏎") {
                    actionMenuTarget = nil
                    pasteSnippetAndDismiss(snip)
                },
            ]
            // Text only: image snippets have no form, so no dead menu item.
            if snip.type == .text {
                items.append(ActionMenuItem(id: "edit", icon: "pencil", title: "Edit snippet", hint: nil) {
                    actionMenuTarget = nil
                    startEditingSnippet(snip)
                })
            }
            items.append(ActionMenuItem(id: "delete", icon: "trash", title: "Delete", hint: "⌘⌫") {
                actionMenuTarget = nil
                utilities.deleteSnippet(snip)
            })
            return items
        case .clipboard(let id):
            guard let item = utilities.clipboardHistory.first(where: { $0.id == id }) else { return [] }
            var items = [
                ActionMenuItem(id: "copy", icon: "doc.on.doc", title: "Paste", hint: "⏎") {
                    actionMenuTarget = nil
                    copyRichClipboardItemAndDismiss(item)
                },
                ActionMenuItem(id: "plain", icon: "doc.plaintext", title: "Paste as plain text", hint: nil) {
                    actionMenuTarget = nil
                    pastePlainAndDismiss(item)
                },
                ActionMenuItem(id: "pin",
                               icon: item.isPinned ? "pin.slash" : "pin",
                               title: item.isPinned ? "Unpin" : "Pin to top",
                               hint: nil) {
                    actionMenuTarget = nil
                    utilities.togglePin(item)
                },
            ]
            if item.payload == .text || item.payload == .rtf {
                items.append(ActionMenuItem(id: "edit", icon: "pencil", title: "Edit text", hint: nil) {
                    actionMenuTarget = nil
                    editingClipboardID = item.id
                    editingClipboardText = item.text
                    editingClipboardError = nil
                })
            }
            if item.payload == .image {
                items.append(ActionMenuItem(id: "ocr", icon: "text.viewfinder",
                                            title: "Extract text from image", hint: nil) {
                    actionMenuTarget = nil
                    utilities.extractTextFromClipboardItem(item)
                })
            }
            if SendTarget.tempNote.accepts(item.payload) {
                items.append(ActionMenuItem(id: "note", icon: SendTarget.tempNote.icon,
                                            title: "Send to Temp Note", hint: nil) {
                    actionMenuTarget = nil
                    if utilities.sendClipboardItem(item, to: .tempNote) {
                        navigateToSendTarget(.tempNote)
                    }
                })
            }
            items.append(ActionMenuItem(id: "delete", icon: "trash", title: "Delete", hint: "⌘⌫") {
                actionMenuTarget = nil
                utilities.deleteClipboardItem(id: item.id)
            })
            return items
        }
    }

    private var actionMenuOverlay: some View {
        Group {
            if let target = actionMenuTarget {
                let items = actionMenuItems(for: target)
                ZStack {
                    Color.black.opacity(0.35)
                        .contentShape(Rectangle())
                        .onTapGesture { actionMenuTarget = nil }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Actions")
                                .font(UXFont.microLabel())
                                .foregroundColor(UXColors.textSecondary)
                            Spacer()
                            Text("⌘K")
                                .font(UXFont.shortcut())
                                .foregroundColor(UXColors.textMuted)
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                            Button(action: { item.run() }) {
                                HStack(spacing: 10) {
                                    Image(systemName: item.icon)
                                        .font(UXFont.paneBody())
                                        .foregroundColor(idx == selectedActionIndex ? Color.white : UXColors.textSecondary)
                                        .frame(width: 18)
                                    Text(item.title)
                                        .font(UXFont.body())
                                        .foregroundColor(idx == selectedActionIndex ? Color.white : UXColors.textPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                    if let hint = item.hint {
                                        Text(hint)
                                            .font(UXFont.shortcut())
                                            .foregroundColor(idx == selectedActionIndex ? Color.white.opacity(0.7) : UXColors.textMuted)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 32)
                                .background(
                                    RoundedRectangle(cornerRadius: UXRadius.sm)
                                        .fill(idx == selectedActionIndex ? UXColors.surfaceSelected : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                if hovering { selectedActionIndex = idx }
                            }
                        }
                        HStack(spacing: 4) {
                            KeycapView(text: "↑↓")
                            Text("Navigate")
                                .font(UXFont.caption()).foregroundColor(UXColors.textSecondary)
                            KeycapView(text: "⏎")
                            Text("Run")
                                .font(UXFont.caption()).foregroundColor(UXColors.textSecondary)
                            KeycapView(text: "⎋")
                            Text("Close")
                                .font(UXFont.caption()).foregroundColor(UXColors.textSecondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 8)
                    }
                    .frame(width: 320)
                    .background(
                        RoundedRectangle(cornerRadius: UXRadius.md)
                            .fill(UXColors.surface)
                            .overlay(
                                RoundedRectangle(cornerRadius: UXRadius.md)
                                    .strokeBorder(UXColors.border, lineWidth: 1)
                            )
                    )
                }
            }
        }
    }
    
    // MARK: - AI Page
    /// The AI page, kept alive so chat state (history, streaming, drafts)
    /// survives switching to Search and back.
    private var aiPane: some View {
        AIChatView(
            utilities: utilities,
            onSwitchToSearch: { setMode(ai: false) },
            isActive: isAIMode
        )
    }

    // MARK: - Search Pane (field + results / command center)
    // Grouped so it slides as one unit against the AI pane.
    private var searchPane: some View {
        VStack(spacing: 0) {
            // Pinned: a tall detail pane must NEVER push the search bar out.
            // Without priority + clipping, a VStack centers overflowing
            // content and the bar gets clipped off the top (the "search bar
            // disappears in auto-typing" bug). Overflow now clips at the
            // bottom of the content area instead.
            searchBar
                .layoutPriority(1)
            Divider().background(UXColors.border)

            Group {
                if isSearching && pinnedPaneID == nil {
                    searchResultsList
                        .transition(.opacity)
                } else {
                    splitPaneCommandCenter
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Page Pager
    /// Horizontal offset of the two-page strip: 0 in Search, one full page to
    /// the left in AI. Live drag translations follow 1:1, hard-clamped to the
    /// strip ends (no rubber-band past either side: swiping into the empty
    /// side moves nothing on screen). Position is derived from state at draw
    /// time (the SpacesRail pattern), so a container resize can never leave
    /// the strip stranded mid-page.
    private func pageOffsetX(pageWidth: CGFloat) -> CGFloat {
        let base: CGFloat = isAIMode ? -pageWidth : 0
        return Self.pageClampedOffset(base: base, translation: pageDragTranslation, pageWidth: pageWidth)
    }

    /// Outcome of a finished page drag. `silentReset` = finger jitter OR a
    /// swipe pointing at the empty side (nothing there): reset with
    /// animations off so the strip never visibly slides. `snapBack` = a
    /// short swipe toward the other page that didn't reach the commit bar.
    enum PageDragOutcome { case silentReset, snapBack, flipToAI, flipToSearch }

    /// Pure strip clamp behind `pageOffsetX`: hard-clamps into
    /// [-pageWidth, 0], so past-the-end drags hold the edge still.
    static func pageClampedOffset(base: CGFloat, translation: CGFloat, pageWidth: CGFloat) -> CGFloat {
        min(max(base + translation, -pageWidth), 0)
    }

    /// Pure commit decision behind `finishPageDrag`. Thresholds default to
    /// the live constants so tests judge exactly what the user sees.
    static func pageDragOutcome(isAIMode: Bool, travel: CGFloat, pageWidth: CGFloat, flicked: Bool,
                                deadZone: CGFloat = pageDeadZone, commitRatio: CGFloat = pageCommitRatio,
                                flickMinTravel: CGFloat = pageFlickMinTravel) -> PageDragOutcome {
        // Finger jitter under the dead zone: reset silently instead of
        // playing a tiny snap-back slide.
        guard abs(travel) >= deadZone else { return .silentReset }
        let wantsAI = travel < 0
        // Already there: swiping into the empty side is a no-op. Reset
        // silently instead of re-committing the current page with a spring
        // (that re-commit was the visible "little slide" with nothing there).
        guard wantsAI != isAIMode else { return .silentReset }
        if flicked && abs(travel) >= pageWidth * flickMinTravel {
            return wantsAI ? .flipToAI : .flipToSearch
        }
        if abs(travel) >= pageWidth * commitRatio {
            return wantsAI ? .flipToAI : .flipToSearch
        }
        return .snapBack
    }

    /// Follows the finger while a horizontal swipe is in progress.
    private func updatePageDrag(translation: CGFloat) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            pageDragTranslation = translation
        }
    }

    /// Commits to the neighboring page when the swipe passed a page-relative
    /// distance, otherwise springs back. `flicked` means the gesture ended with
    /// momentum, i.e. a deliberate fast swipe that should flip even if it did
    /// not travel far enough for the distance rule. Swipes into the empty
    /// side reset silently (see `pageDragOutcome`).
    private func finishPageDrag(translation: CGFloat, pageWidth: CGFloat, flicked: Bool) {
        switch Self.pageDragOutcome(isAIMode: isAIMode, travel: translation, pageWidth: pageWidth, flicked: flicked) {
        case .silentReset:
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                pageDragTranslation = 0
            }
        case .snapBack:
            snapBack()
        case .flipToAI:
            commitPageDrag(direction: -1)
        case .flipToSearch:
            commitPageDrag(direction: 1)
        }
    }

    private func commitPageDrag(direction: CGFloat) {
        withAnimation(UXAnimation.pageSettle) {
            if direction < 0 {
                // Reveal the AI page (page slides left).
                isAIMode = true
            } else {
                // Reveal the Search page (page slides right).
                isAIMode = false
            }
            pageDragTranslation = 0
        }
        if isAIMode {
            isSearchFocused = false
            controller.switchToAIMode()
        } else {
            controller.switchToSearchMode()
            isSearchFocused = true
        }
    }

    private func snapBack() {
        withAnimation(UXAnimation.pageSettle) {
            pageDragTranslation = 0
        }
    }

    // MARK: - Mode Switching
    private func setMode(ai: Bool) {
        guard isAIMode != ai else { return }
        withAnimation(UXAnimation.pageSettle) {
            isAIMode = ai
            pageDragTranslation = 0
        }
        if ai {
            isSearchFocused = false
            controller.switchToAIMode()
        } else {
            controller.switchToSearchMode()
            isSearchFocused = true
        }
    }

    // MARK: - Drag Handle
    private var dragHandle: some View {
        // Slim drag indicator bar for moving the borderless palette
        dragHandleContent
    }
    
    @ViewBuilder
    private var dragHandleContent: some View {
        if #available(macOS 15.0, *) {
            dragBar.gesture(WindowDragGesture())
        } else {
            dragBar
        }
    }
    
    private var dragBar: some View {
        // No close button: clicking outside hides the palette (transient),
        // Esc closes it from the keyboard. The bar is purely a drag strip.
        VStack(spacing: 0) {
            // Drag grabber (2px sliver: xs floor would read as a bar).
            RoundedRectangle(cornerRadius: 2)
                .fill(UXColors.textMuted.opacity(0.35))
                .frame(width: 36, height: 4)
                .padding(.top, 6)
                .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .help("Drag to move · ⌘Space to summon · Esc to close")
    }
    
    // MARK: - Search Bar
    // Raycast pattern (raycast.com manual: "the single input at the top of
    // the window"): a borderless row, icon + large text + inline clear ,
    // sitting straight on the chrome with only the divider below it. No
    // focus box: focus is implicit (it's the only input) and the loupe
    // brightening is the entire affordance. The window ✕ lives in the drag
    // bar above, so no gap is reserved at the row's trailing edge.
    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(UXFont.paneTitle())
                .foregroundColor(isSearchFocused ? UXColors.textSecondary : UXColors.textTertiary)
                .frame(width: 20)
                .animation(UXAnimation.interactive, value: isSearchFocused)

            TextField(searchBarPlaceholder, text: $searchText)
                .textFieldStyle(.plain)
                .font(UXFont.searchInput())
                .foregroundColor(UXColors.textPrimary)
                .focused($isSearchFocused)
                .help("Search commands, apps and settings · ⇥ for AI chat · ↑↓ to navigate")
                .onChange(of: searchText) { v in
                    selectedIndex = 0
                    actionMenuTarget = nil
                    selectedActionIndex = 0
                    // Fresh typing returns to results; a pinned pane only
                    // survives programmatic jumps.
                    if pinnedPaneID != nil, !v.isEmpty {
                        pinnedPaneID = nil
                    }
                    // Debounced rank: the field stays instant, the expensive
                    // pass settles ~50ms after the burst (Spotlight keeps its
                    // own 150ms guard below).
                    rankWorkItem?.cancel()
                    if v.isEmpty {
                        rankedQuery = ""
                    } else {
                        let query = v
                        let item = DispatchWorkItem { rankedQuery = query }
                        rankWorkItem = item
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: item)
                    }
                    // A searchable-detail tile suppresses Spotlight/converters
                    // only while its list is actually on screen (pinned or
                    // unsearched): with results showing, the tile is just
                    // stale selection, never a reason to hide result kinds.
                    if PaletteCommand.detailSuppressesSearch(isSearchableDetailTile: selectedSection?.isSearchableDetail == true,
                                                   showingResults: showingResults) {
                        selectedDetailIndex = 0
                        spotlightWorkItem?.cancel()
                        spotlightResults = []
                    } else {
                        scheduleSpotlightSearch(v)
                    }
                }
                .onAppear {
                    // First paint ranks synchronously (no debounce flash of
                    // stale results when the palette reopens mid-query).
                    rankedQuery = searchText
                }

            if !searchText.isEmpty {
                Button(action: { searchText = "" }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(UXFont.paneEmphasis())
                        .foregroundColor(UXColors.textMuted)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Clear search")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, UXLayout.spacingLG)
        .frame(height: UXLayout.searchBarHeight)
    }

    // MARK: - Mode Switch (Search ⇄ AI)
    // Bottom-center of the footer, the palette's anchor point, identical in
    // both modes. Search = crisp white thumb with dark text (physical,
    // deliberate). AI = ember gradient thumb with a soft breathing glow.
    // ⇥ toggles from the keyboard (hint via tooltip).
    private var modeSwitch: some View {
        HStack(spacing: 2) {
            modeSegment(icon: "magnifyingglass", label: "Search", isAI: false)
            modeSegment(icon: "sparkles", label: "AI", isAI: true)
        }
        .padding(3)
        .background(Capsule().fill(UXColors.canvas))
        .overlay(Capsule().strokeBorder(UXColors.border, lineWidth: 1))
        .onAppear { aiGlowPhase = true }
        .accessibilityLabel("Switch between Search and AI mode")
    }

    private func modeSegment(icon: String, label: String, isAI: Bool) -> some View {
        let isActive = isAIMode == isAI
        return Button(action: { setMode(ai: isAI) }) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(UXFont.microLabel())
                    .foregroundColor(segmentForeground(isActive: isActive, isAI: isAI))
                Text(label)
                    .font(UXFont.captionEmphasis())
                    .foregroundColor(segmentForeground(isActive: isActive, isAI: isAI))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(
                ZStack {
                    if isActive {
                        thumb(isAI: isAI)
                            .matchedGeometryEffect(id: "modeSwitchThumb", in: modeSwitchNS)
                    }
                }
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(UXAnimation.bouncy, value: isAIMode)
        .help(isAI ? "AI chat, ⇥, ⌘], ←, or swipe left" : "Search, ⇥, ⌘[, →, or swipe right")
    }

    private func segmentForeground(isActive: Bool, isAI: Bool) -> Color {
        if !isActive { return UXColors.textTertiary }
        return isAI ? .white : Color(hex: "#0D0D0D")
    }

    @ViewBuilder
    private func thumb(isAI: Bool) -> some View {
        if isAI {
            // Ember thumb, NO glow shadow: elevation comes from the ladder +
            // hairlines only (the pulse-glow read as neon in Light Mode and
            // fought the single-accent rule — the gradient IS the brand).
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            Capsule()
                .fill(LinearGradient(
                    colors: [UXColors.ember, UXColors.emberDeep],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
                .animation(reduceMotion ? nil : UXAnimation.pulse, value: aiGlowPhase)
        } else {
            Capsule()
                .fill(Color.white.opacity(0.92))
        }
    }
    
    private var searchBarPlaceholder: String {
        if isAIMode {
            return "Ask AI anything..."
        }
        guard let section = selectedSection else {
            return "Search commands, apps, settings..."
        }
        switch section {
        case .clipboardHistory: return "Search clipboard history..."
        case .snippets: return "Search saved snippets..."
        case .tempNote: return "Start typing your note..."
        case .emoji: return "Search emoji..."
        default: return "Search commands, apps, settings..."
        }
    }
    
    // MARK: - Split-Pane Command Center
    @ViewBuilder
    private var splitPaneCommandCenter: some View {
        // Every utility disabled → explain instead of a blank workspace.
        if utilityItems.isEmpty {
            paletteAllDisabledEmpty
        } else {
            splitPaneContent
        }
    }

    private var paletteAllDisabledEmpty: some View {
        EmptyStateView(icon: "square.stack.3d.up.slash",
                       title: "All utilities are disabled",
                       subtitle: "Enable at least one utility in Settings to use the palette",
                       actionLabel: "Open Settings") {
            // Lands on the Utilities tab: that's where the fix lives, not
            // the top of General.
            openSettings(tab: .utilities)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// One sidebar tile: 26px notch, name + live status, ember dot when
    /// active. Shared by every category group so tiles can't drift apart.
    /// One row anatomy with the popover (notch tile + 12-medium name +
    /// micro status + hover chevron — the old circle tile + ember dot read
    /// as a second identity for the same utility).
    private func sidebarTile(_ item: DockUtility) -> some View {
        let isSelected = selectedTileId == item.id
        return Button(action: {
            withAnimation(UXAnimation.snappy) {
                selectedTileId = item.id
                isSidebarFocused = false
                selectedDetailIndex = 0
            }
        }) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .fill(isSelected ? UXColors.ember.opacity(0.18) : UXColors.surfaceOverlay)
                        .frame(width: 26, height: 26)
                    Image(systemName: item.icon)
                        .font(UXFont.caption())
                        .foregroundColor(isSelected ? Color.white : UXColors.textSecondary)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name)
                        .font(UXFont.paneBody())
                        .foregroundColor(isSelected ? Color.white : UXColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(item.section.statusText(utilities))
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textMuted)
                    .opacity(isSelected ? 1 : 0.35)
            }
            .padding(.horizontal, 10)
            .frame(height: UXLayout.resultRowHeight)
            // Plain-style buttons only hit-test painted content:
            // without this the Spacer/padding gaps swallow
            // clicks and the row only flips when its text is hit.
            .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: UXLayout.resultRowCornerRadius)
                        .fill(isSelected
                              ? (isSidebarFocused ? UXColors.surfaceSelected : UXColors.surfaceSelected.opacity(0.5))
                              : (hoveredTile == item.id ? UXColors.surfaceHover : Color.clear))
                )
        }
        .buttonStyle(UXPressEffect())
        .onHover { hovering in
            if hovering {
                hoveredTile = item.id
            } else if hoveredTile == item.id {
                hoveredTile = nil
            }
        }
    }

    private var splitPaneContent: some View {
        HStack(spacing: 0) {
            // 1. Left Sidebar: fixed 200pt so the detail pane keeps room at
            // every palette width (540-740). The old 220+460 fixed pair
            // overflowed narrower windows and clipped both edges.
            ScrollViewReader { sidebarProxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 4) {
                    // Grouped by category (mirrors the popover): two labeled
                    // clusters instead of 19 flat tiles. Keyboard nav is
                    // unaffected, it indexes the flat utilityItems array.
                    ForEach(UtilitySection.Category.allCases, id: \.self) { category in
                        let items = utilityItems.filter { $0.section.category == category }
                        if !items.isEmpty {
                            Text(category.rawValue)
                                .font(UXFont.microLabel())
                                .tracking(UXFont.microLabelTracking)
                                .textCase(.uppercase)
                                .foregroundColor(UXColors.textMuted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.top, category == UtilitySection.Category.allCases.first ? 0 : 6)
                            ForEach(items) { item in
                                sidebarTile(item)
                                    .id("sidebar-\(item.id)")
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .onChange(of: selectedTileId) { id in
                // Detail lists scroll to selection; the sidebar never did.
                if let id {
                    withAnimation(UXAnimation.snappy) {
                        sidebarProxy.scrollTo("sidebar-\(id)", anchor: .center)
                    }
                }
            }
            }
            .frame(width: 200)
            .layoutPriority(0)
            .clipped()
            .background(UXColors.canvas.opacity(0.85))
            
            Divider().background(UXColors.border)
            
            // 2. Right Side: fluid detail workspace (was fixed 460pt, the
            // other half of the overflow). minWidth 0 lets rows truncate
            // instead of pushing the window's edges.
            ZStack(alignment: .top) {
                // Ambient Radial Gradient
                rightPaneBackgroundGradient
                
                liveMetadataPreviewPanel
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            .layoutPriority(1)
            .clipped()
            .background(UXColors.surface)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(
            // Focus indicator border around the right pane if right pane is focused
            // (square by geometry: it traces the pane edge, not a card).
            RoundedRectangle(cornerRadius: 0)
                .stroke(isSidebarFocused ? Color.clear : activeUtilityColor.opacity(0.15), lineWidth: 1.5)
                .allowsHitTesting(false)
        )
    }
    
    @ViewBuilder
    private var liveMetadataPreviewPanel: some View {
        if let section = selectedSection {
            VStack(spacing: 0) {
                switch section {
                case .keepAwake:
                    keepAwakeDetail
                case .clipboardHistory:
                    clipboardDetail
                case .snippets:
                    snippetsDetail
                case .qrGenerator:
                    qrCodeDetail
                case .fileCompressor:
                    fileCompressorDetail
                case .batchRename:
                    batchRenameDetail
                case .tempNote:
                    noteDetail
                case .autoTyping:
                    autoTypingDetail
                case .edgeGlow:
                    edgeGlowDetail
                case .macVision:
                    ocrDetail
                case .translate:
                    TranslateDetailView(utilities: utilities, session: utilities.translateSession, primaryActionToken: $translatePrimaryToken)
                case .windowSnap:
                    WindowSnapControlView(utilities: utilities)
                        .padding(.vertical, 8)
                case .screenRuler:
                    RulerPane(utilities: utilities, controller: controller)
                case .systemMonitor:
                    SystemMonitorView(utilities: utilities)
                case .screenshot:
                    ScreenshotPane(utilities: utilities, controller: controller)
                case .calendar:
                    CalendarDetailView(utilities: utilities)
                        .padding(.vertical, 4)
                case .gifRecorder:
                    GIFRecorderDetailView(utilities: utilities)
                case .batteryHealth:
                    batteryDetail
                case .networkMonitor:
                    networkDetail
                case .publicIP:
                    publicIPDetail
                case .speedTest:
                    speedTestDetail
                case .defaultBrowser:
                    defaultBrowserDetail
                case .emptyTrash:
                    trashDetail
                case .emoji:
                    EmojiPickerPane(
                        utilities: utilities,
                        onPick: pickEmojiAndDismiss,
                        externalSearch: $searchText,
                        highlightedChar: {
                            let m = EmojiCatalog.search(searchText)
                            return selectedDetailIndex >= 0 && selectedDetailIndex < m.count ? m[selectedDetailIndex].char : nil
                        }()
                    )
                    .padding(12)
                case .devTools:
                    DevToolsPane(utilities: utilities, primaryActionToken: $devToolsPrimaryToken, initialInput: searchText)
                        .padding(12)
                case .colorPicker:
                    ColorPickerPane(utilities: utilities, primaryActionToken: $colorPickerPrimaryToken)
                        .padding(12)
                case .pomodoro:
                    PomodoroPane(pomodoro: utilities.pomodoro, primaryActionToken: $pomodoroPrimaryToken)
                        .padding(12)
                }

                // One tap from the live pane to that utility's own Settings page
                // (audit/12-settings-restructure.md), shared by every pane so the
                // hand-off cannot exist for some utilities and not others.
                UtilitySettingsLink(section: section, utilities: utilities) {
                    CommandPaletteController.shared?.hidePalette(immediately: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.asymmetric(
                insertion: .opacity.combined(with: .move(edge: .trailing)),
                removal: .opacity.combined(with: .scale(scale: 0.95))
            ))
            .id(section) // Triggers smooth morph transition on active selection change!
        } else {
            // Transiently nothing selected (e.g. utility disabled mid-session):
            // never a blank pane.
            VStack(spacing: 10) {
                Image(systemName: "square.dashed")
                    .font(UXFont.paneGlyph())
                    .foregroundColor(UXColors.textMuted)
                Text("Select a utility")
                    .font(UXFont.paneEmphasis())
                    .foregroundColor(UXColors.textTertiary)
                Text("↑↓ to browse · ↩ to open")
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    
    // MARK: - Primary Row Action
    /// What happens when ↩ is pressed while a pane is focused (right side).
    private func runPrimaryAction(for section: UtilitySection) {
        switch section {
        case .keepAwake:
            withAnimation(UXAnimation.snappy) {
                if utilities.isKeepAwakeActive {
                    utilities.stopKeepAwake()
                } else {
                    utilities.keepAwake(duration: .thirtyMinutes)
                }
            }
        case .clipboardHistory:
            let filtered = clipboardRows()
            if !filtered.isEmpty && selectedDetailIndex >= 0 && selectedDetailIndex < filtered.count {
                copyRichClipboardItemAndDismiss(filtered[selectedDetailIndex])
            }
        case .snippets:
            let filtered = utilities.snippets.filter { item in
                searchText.isEmpty ? true : (item.title.lowercased().contains(searchText.lowercased()) || item.content.lowercased().contains(searchText.lowercased()) || (item.abbreviation?.lowercased().contains(searchText.lowercased()) ?? false))
            }
            if !filtered.isEmpty && selectedDetailIndex >= 0 && selectedDetailIndex < filtered.count {
                pasteSnippetAndDismiss(filtered[selectedDetailIndex])
            }
        case .qrGenerator:
            withAnimation(UXAnimation.snappy) { isQRComposerOpen.toggle() }
        case .fileCompressor:
            withAnimation(UXAnimation.snappy) { isFileComposerOpen.toggle() }
        case .batchRename:
            // Enter opens the pane (the composer lives there); nothing to run
            // blind, the plan preview + confirm own the destructive step.
            withAnimation(UXAnimation.snappy) { isRenameComposerOpen = true }
        case .autoTyping:
            utilities.autoTypingManager.startTypingFromClipboard()
            controller.hidePalette()
        case .speedTest:
            // Enter toggles like the pane button: re-pressing Run mid-test
            // used to no-op into a stranded "Testing…".
            if utilities.isSpeedTestRunning {
                utilities.cancelSpeedTest()
            } else {
                utilities.runSpeedTest()
            }
        case .emptyTrash:
            // Destructive: confirm with the live count, like the popover.
            paletteEmptyTrashCount = utilities.trashItemCount
            showingPaletteEmptyTrashConfirm = true
        case .emoji:
            // Picks the keyboard-selected match (arrows move it over the flat
            // list); falls back to the first hit when out of range.
            let matches = EmojiCatalog.search(searchText)
            if selectedDetailIndex >= 0 && selectedDetailIndex < matches.count {
                pickEmojiAndDismiss(matches[selectedDetailIndex].char)
            } else if let first = matches.first {
                pickEmojiAndDismiss(first.char)
            }
        case .macVision:
            // Route through the pane button path (availability check +
            // inline error + result toast) instead of a bare start: the old
            // `{ _ in }` + hide swallowed permission/blank/cancel silently.
            startMacVisionFromPalette()
        case .translate:
            // Enter runs translation when source text exists (mirrors the
            // pane's Translate button); blank source keeps focus in the pane.
            if !utilities.translateSession.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                translatePrimaryToken += 1
            }
        case .windowSnap:
            // Enter focuses the pane; snaps fire from its grid or ⌃⌥ hotkeys.
            // Deliberately a no-op (the hint says "Open", honestly): the
            // pane IS the control surface, there is no single safe snap to
            // fire blind into the focused window.
            break
        case .calendar:
            // Enter joins the live meeting, else the next joinable one ,
            // the keyboard path to the pane's Join buttons. Routes through
            // joinTarget (single source) so the two can never drift apart.
            if let target = MeetingAgenda.joinTarget(utilities.upcomingMeetings),
               let url = target.joinURL {
                NSWorkspace.shared.open(url)
            }
        case .gifRecorder:
            // Enter toggles Record/Stop like the pane's primary button.
            if utilities.screenRecorder.isRecording {
                utilities.screenRecorder.stop()
            } else {
                utilities.screenRecorder.start()
            }
        case .screenRuler:
            // Enter starts measuring like the pane's primary button.
            controller.hidePalette()
            utilities.startRuler()
        case .systemMonitor:
            utilities.refreshSystemMonitor()
        case .screenshot:
            controller.hidePalette()
            utilities.startScreenshot()
        case .edgeGlow:
            utilities.edgeGlowManager.toggleEdgeGlow()
        case .batteryHealth:
            // Same off-main refresh as the pane button: the profiler blocks.
            DispatchQueue.global(qos: .utility).async {
                utilities.updateBatteryInfo()
            }
        case .networkMonitor:
            utilities.refreshLocalIP()
        case .publicIP:
            utilities.fetchPublicIP()
        case .defaultBrowser:
            utilities.refreshBrowsers()
        case .tempNote:
            // Copies the note out (mirrors the pane's Copy button); empty
            // notes have nothing to act on.
            if !utilities.tempNoteContent.isEmpty {
                utilities.copyToClipboard(utilities.tempNoteContent)
            }
        case .pomodoro:
            pomodoroPrimaryToken += 1
        case .colorPicker:
            colorPickerPrimaryToken += 1
        case .devTools:
            devToolsPrimaryToken += 1
        }
    }

    /// Right-pane ↩ hint reflects what the primary action does for this pane.
    /// Every case here has a matching runPrimaryAction case, Enter never
    /// silently no-ops (that was the old `default: break` for 9 panes).
    private var enterHintLabel: String {
        switch selectedSection {
        case .clipboardHistory, .snippets: return "Paste"
        case .qrGenerator, .fileCompressor: return "New"
        case .batchRename: return "Open"
        case .autoTyping: return "Type"
        case .speedTest: return "Run Test"
        case .keepAwake: return "Toggle"
        case .emptyTrash: return "Empty"
        case .macVision: return "Capture"
        case .translate: return "Translate"
        case .windowSnap: return "Open"
        case .screenRuler: return "Measure"
        case .systemMonitor: return "Refresh"
        case .screenshot: return "Capture"
        case .calendar: return "Join"
        case .gifRecorder: return "Record"
        case .emoji: return "Pick"
        case .colorPicker: return "Pick"
        case .edgeGlow, .pomodoro: return "Toggle"
        case .batteryHealth, .networkMonitor, .publicIP, .defaultBrowser: return "Refresh"
        case .tempNote: return "Copy"
        case .devTools: return "Run"
        default: return "Run"
        }
    }

    // MARK: - Emoji Pick
    /// Emoji pick pastes into the focused field like a clipboard pick
    /// (Option copies only); blocked pastes keep the palette open with
    /// the notice showing.
    private func pickEmojiAndDismiss(_ char: String) {
        let result = utilities.pastePlainTextPick(
            char, copyOnly: PasteBack.isCopyOnly(modifiers: NSEvent.modifierFlags),
            addToHistory: true)
        dismissAfterPick(result)
    }

    /// Shared pick dismissal: a paste in flight hides the palette at
    /// once (the chord must never land in our own search field), a
    /// copy-only pick flashes then closes, a blocked paste stays open
    /// so the notice banner is actually read.
    private func dismissAfterPick(_ result: PastePickResult) {
        switch result {
        case .pasting:
            controller.hidePalette(immediately: true)
        case .copiedOnly:
            controller.scheduleAutoHide(after: 0.45)
        case .blockedNotice:
            break
        }
    }

    private func pasteSnippetAndDismiss(_ snip: Snippet) {
        let result = utilities.pasteSnippetPick(
            snip, copyOnly: PasteBack.isCopyOnly(modifiers: NSEvent.modifierFlags))
        // Same simple Copied flash as a clipboard pick.
        withAnimation(UXAnimation.snappy) {
            copiedSnippetItem = snip.id
        }
        dismissAfterPick(result)
    }

    private func pastePlainAndDismiss(_ item: ClipboardItem) {
        let result = utilities.pasteClipboardItemAsPlain(
            item, copyOnly: PasteBack.isCopyOnly(modifiers: NSEvent.modifierFlags))
        withAnimation(UXAnimation.snappy) {
            copiedClipboardItem = item.id.uuidString
        }
        dismissAfterPick(result)
    }

    private func pasteTransformedAndDismiss(_ item: ClipboardItem,
                                            _ transform: ClipTransform) {
        let result = utilities.pasteClipboardItemTransformed(
            item, transform: transform,
            copyOnly: PasteBack.isCopyOnly(modifiers: NSEvent.modifierFlags))
        withAnimation(UXAnimation.snappy) {
            copiedClipboardItem = item.id.uuidString
        }
        dismissAfterPick(result)
    }

    // MARK: - Clipboard Pick
    /// Rich pick: restores the item (text/RTF/image/files, rich payload
    /// intact) to the pasteboard and pastes it into the app the user
    /// came from. Option+click/Option+Enter copies only. Keyed by id
    /// so duplicate texts don't flash every row.
    private func copyRichClipboardItemAndDismiss(_ item: ClipboardItem) {
        let result = utilities.pasteClipboardPick(
            item, copyOnly: PasteBack.isCopyOnly(modifiers: NSEvent.modifierFlags))
        withAnimation(UXAnimation.snappy) {
            copiedClipboardItem = item.id.uuidString
        }
        if let idx = utilities.clipboardHistory.firstIndex(where: { $0.id == item.id }) {
            selectedDetailIndex = idx
        }
        dismissAfterPick(result)
    }

    // ClipboardTypeFilter moved to ClipFilter.swift as ClipTypeFilter: the
    // rule it encodes has to be the same one the list, arrows, Enter and
    // delete use, and it can only be tested there (audit C1).
    
    // MARK: - Expanded Utility View
    private var rightPaneBackgroundGradient: some View {
        ZStack {
            UXColors.surface

            if let activeColor = utilityItems.first(where: { $0.id == selectedTileId })?.color {
                // Plain composite, never .blendMode(.screen): screen-blend
                // forces an offscreen pass over the whole pane on every
                // frame (scroll + hover animations re-composited the entire
                // right pane). On dark chrome the 12% tint reads identically
                // without the blend.
                RadialGradient(
                    colors: [activeColor.opacity(0.12), activeColor.opacity(0.01), Color.clear],
                    center: .topTrailing,
                    startRadius: 0,
                    endRadius: 400
                )
                .ignoresSafeArea()
            }
        }
    }

    
    // MARK: - Keep Awake Detail View
    private var keepAwakeDetail: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(utilities.isKeepAwakeActive ? UXColors.accentPrimary.opacity(0.15) : UXColors.surfaceOverlay)
                    .frame(width: 80, height: 80)
                    .overlay(
                        Circle().strokeBorder(utilities.isKeepAwakeActive ? UXColors.accentPrimary.opacity(0.3) : UXColors.border, lineWidth: 1)
                    )
                
                VStack(spacing: 2) {
                    HStack(spacing: 4) {
                        // Steam slivers (1px by shape: xs floor would blob them).
                        RoundedRectangle(cornerRadius: 1)
                            .fill(utilities.isKeepAwakeActive ? UXColors.accentPrimary.opacity(0.7) : UXColors.textMuted)
                            .frame(width: 2, height: 8)
                            .offset(y: steamOffset1)
                        RoundedRectangle(cornerRadius: 1)
                            .fill(utilities.isKeepAwakeActive ? UXColors.accentPrimary.opacity(0.7) : UXColors.textMuted)
                            .frame(width: 2, height: 12)
                            .offset(y: steamOffset2)
                        RoundedRectangle(cornerRadius: 1)
                            .fill(utilities.isKeepAwakeActive ? UXColors.accentPrimary.opacity(0.7) : UXColors.textMuted)
                            .frame(width: 2, height: 8)
                            .offset(y: steamOffset1)
                    }
                    .opacity(utilities.isKeepAwakeActive ? steamOpacity : 0.2)
                    .padding(.bottom, 2)
                    
                    Image(systemName: "cup.and.saucer.fill")
                        .font(UXFont.paneGlyph())
                        .foregroundColor(utilities.isKeepAwakeActive ? UXColors.accentPrimary : UXColors.textSecondary)
                }
            }
            .onAppear {
                steamOffset1 = 0
                steamOffset2 = 0
                steamOpacity = 0.4
                // Static under Reduce Motion: decorative loop carries no meaning.
                guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
                withAnimation(Animation.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                    steamOffset1 = -4
                    steamOpacity = 0.8
                }
                withAnimation(Animation.easeInOut(duration: 1.6).repeatForever(autoreverses: true).delay(0.3)) {
                    steamOffset2 = -5
                }
            }
            .onDisappear {
                // Cancel the repeatForever transactions: assigning without
                // animation replaces them so they stop ticking off-screen.
                steamOffset1 = 0
                steamOffset2 = 0
                steamOpacity = 0.4
            }
            
            PaneHeadline(title: utilities.isKeepAwakeActive ? "Caffeine active" : "Caffeine inactive",
                         subtitle: utilities.isKeepAwakeActive
                            ? "Your Mac is prevented from sleeping"
                            : "System sleep behaviors are default")
            
            HStack(spacing: 8) {
                ForEach(KeepAwakeDuration.allCases, id: \.self) { duration in
                    KeepAwakePill(
                        duration: duration,
                        isActive: utilities.isKeepAwakeActive && utilities.currentKeepAwakeDuration == duration
                    ) {
                        withAnimation(UXAnimation.snappy) {
                            utilities.keepAwake(duration: duration)
                        }
                    }
                }
            }
            .padding(.top, 10)
            
            if utilities.isKeepAwakeActive {
                Button(action: {
                    withAnimation(UXAnimation.snappy) {
                        utilities.stopKeepAwake()
                    }
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "stop.circle")
                        Text("Deactivate Caffeine")
                    }
                    .font(UXFont.captionEmphasis())
                }
                .buttonStyle(UXSecondaryButtonStyle(tint: UXColors.accentDanger))
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(UXColors.surface.opacity(0.4))
    }
    
    // MARK: - Battery Detail View
    private var batteryDetail: some View {
        let pct = utilities.batteryPercentage
        let isCharging = utilities.batteryIsCharging
        let batteryColor: Color = pct > 50 ? UXColors.accentSuccess : (pct > 20 ? UXColors.accentWarning : UXColors.accentDanger)
        
        return VStack(spacing: 24) {
            HStack(spacing: 30) {
                HStack(spacing: 0) {
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: UXRadius.lg)
                            .stroke(UXColors.border, lineWidth: 2.5)
                            .frame(width: 150, height: 74)
                            .background(RoundedRectangle(cornerRadius: UXRadius.lg).fill(UXColors.surfaceOverlay))

                        RoundedRectangle(cornerRadius: UXRadius.md)
                            .fill(LinearGradient(colors: [batteryColor.opacity(0.85), batteryColor], startPoint: .top, endPoint: .bottom))
                            .frame(width: CGFloat(pct) / 100 * 138, height: 62)
                            .padding(.leading, 6)

                        if isCharging {
                            Image(systemName: "bolt.fill")
                                .font(UXFont.paneGlyph().weight(.bold))
                                .foregroundColor(.white)
                                .frame(width: 150, height: 74)
                        }
                    }
                    
                    RoundedRectangle(cornerRadius: UXRadius.xs)
                        .fill(UXColors.border)
                        .frame(width: 8, height: 26)
                }
                
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(pct)")
                            .font(UXFont.display())
                            .foregroundColor(UXColors.textPrimary)
                        Text("%")
                            .font(UXFont.title())
                            .foregroundColor(UXColors.textTertiary)
                    }
                    
                    Text(utilities.batteryIsOnAC ? "Power Source: Power Adapter" : "Power Source: Battery")
                        .font(UXFont.paneEmphasis())
                        .foregroundColor(UXColors.textSecondary)
                    
                    Text("State: \(utilities.batteryChargeState)")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textTertiary)
                }
            }
            .padding(.horizontal, 20)
            
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                paneStatBox(title: "Cycle Count", value: utilities.batteryHasPolled ? "\(utilities.batteryCycles)" : "—")
                paneStatBox(title: "Max Capacity", value: utilities.batteryMaximumCapacity > 0 ? "\(utilities.batteryMaximumCapacity)%" : "—")
                paneStatBox(title: "Battery Health", value: utilities.batteryStatus)
                paneStatBox(title: "Status", value: utilities.batteryChargeState)
                paneStatBox(title: "Temperature", value: utilities.batteryTemperature.map { String(format: "%.1f°C", $0) } ?? "—")
                paneStatBox(title: isCharging ? "Time to Full" : "Time Remaining",
                            value: utilities.batteryTimeRemaining > 0
                                ? "\(utilities.batteryTimeRemaining / 60)h \(utilities.batteryTimeRemaining % 60)m"
                                : "—")
            }
            .padding(.horizontal, 40)
            
            Button(action: {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.battery") {
                    NSWorkspace.shared.open(url)
                }
            }) {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape")
                    Text("System Battery Settings")
                }
                .font(UXFont.paneEmphasis())
                .foregroundColor(UXColors.textSecondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: UXRadius.md).fill(UXColors.surfaceElevated))
                .overlay(RoundedRectangle(cornerRadius: UXRadius.md).strokeBorder(UXColors.border, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(UXColors.surface.opacity(0.4))
    }
    
    // MARK: - Edge Glow Detail View
    private var edgeGlowDetail: some View {
        let active = utilities.edgeGlowManager.edgeGlowEnabled
        
        return VStack(spacing: 24) {
            HStack(spacing: 16) {
                paneHeroIcon(symbol: "sparkle", live: active, diameter: 54)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text("Desktop Switch")
                        .font(UXFont.paneTitle())
                        .foregroundColor(UXColors.textPrimary)
                    Text("Glowing screen edges that click to switch desktops")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                }
                Spacer()
                
                if active {
                    Button(action: {
                        withAnimation(UXAnimation.snappy) {
                            utilities.edgeGlowManager.toggleEdgeGlow()
                        }
                    }) {
                        Text("Deactivate")
                            .font(UXFont.paneEmphasis())
                    }
                    .buttonStyle(UXSecondaryButtonStyle(tint: UXColors.accentDanger))
                } else {
                    Button(action: {
                        withAnimation(UXAnimation.snappy) {
                            utilities.edgeGlowManager.toggleEdgeGlow()
                        }
                    }) {
                        Text("Activate")
                            .font(UXFont.paneEmphasis())
                    }
                    .buttonStyle(UXPrimaryButtonStyle())
                }
            }
            .padding(.horizontal, 30)
            
            VStack(alignment: .leading, spacing: 8) {
                Text("Select Ambient Glow Theme Preset")
                    .font(UXFont.captionEmphasis())
                    .foregroundColor(UXColors.textTertiary)
                    .padding(.leading, 30)
                
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(EdgeGlowTheme.presets) { theme in
                            let isSelected = edgeGlowThemeName == theme.name
                            Button(action: {
                                edgeGlowThemeName = theme.name
                                utilities.edgeGlowManager.updateGlowColor(theme.nsColor)
                            }) {
                                VStack(spacing: 8) {
                                    RoundedRectangle(cornerRadius: UXRadius.md)
                                        .fill(theme.gradient)
                                        .frame(width: 80, height: 48)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: UXRadius.md)
                                                .strokeBorder(isSelected ? Color.white : Color.white.opacity(0.3),
                                                              lineWidth: isSelected ? 2 : 1)
                                        )
                                    Text(theme.name)
                                        .font(UXFont.microLabel())
                                        .foregroundColor(isSelected ? UXColors.textPrimary : UXColors.textSecondary)
                                }
                                .padding(8)
                                .background(RoundedRectangle(cornerRadius: UXRadius.md).fill(UXColors.surfaceElevated))
                                .overlay(RoundedRectangle(cornerRadius: UXRadius.md).strokeBorder(isSelected ? UXColors.ember : UXColors.border, lineWidth: isSelected ? 1 : 0.5))
                            }
                            .buttonStyle(UXPressEffect())
                            .accessibilityLabel("Edge glow theme \(theme.name)\(isSelected ? ", selected" : "")")
                        }
                    }
                    .padding(.horizontal, 30)
                }
            }

            VStack(spacing: 12) {
                glowControlRow(
                    title: "Border Width",
                    options: EdgeGlowWidth.allCases.map(\.rawValue),
                    selected: edgeGlowWidthName,
                    onSelect: { name in
                        if let width = EdgeGlowWidth(rawValue: name) {
                            edgeGlowWidthName = name
                            utilities.edgeGlowManager.updateGlowThickness(width.thickness)
                        }
                    }
                )
            }
            .padding(.horizontal, 30)
            .onAppear {
                edgeGlowWidthName = EdgeGlowWidth.closest(to: utilities.edgeGlowManager.currentGlowThickness).rawValue
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(UXColors.surface.opacity(0.4))
    }
    
    private func glowControlRow(title: String, options: [String], selected: String, onSelect: @escaping (String) -> Void) -> some View {
        HStack {
            Text(title)
                .font(UXFont.caption())
                .foregroundColor(UXColors.textTertiary)
            Spacer()
            HStack(spacing: 4) {
                ForEach(options, id: \.self) { opt in
                    let isSel = opt == selected
                    Button(action: { onSelect(opt) }) {
                        Text(opt)
                            .font(UXFont.microLabel())
                            .foregroundColor(isSel ? UXColors.canvas : UXColors.textPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(isSel ? Color.white : UXColors.surfaceElevated)
                            .cornerRadius(UXRadius.xs)
                    }
                    .buttonStyle(UXPressEffect())
                    .accessibilityLabel("\(title): \(opt)\(isSel ? ", selected" : "")")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: UXRadius.md).fill(UXColors.surfaceOverlay))
        .overlay(RoundedRectangle(cornerRadius: UXRadius.md).strokeBorder(UXColors.border, lineWidth: 0.5))
    }
    
    // MARK: - Clipboard Detail View
    /// The ONE clipboard row list. Display, arrow keys, Enter and ⌫ all call
    /// this; nothing re-implements the rule (audit C1). Maps to FilterableClip,
    /// applies query + type + app + date through the pure engine, maps back by
    /// id. Order preserved.
    private func clipboardRows() -> [ClipboardItem] {
        let clips = utilities.clipboardHistory.map {
            FilterableClip(id: $0.id, text: $0.text, payload: $0.payload.rawValue,
                           sourceApp: $0.sourceApp, createdAt: $0.createdAt,
                           isLink: $0.kind == .link)
        }
        let since: Date? = clipboardFilterDays.map {
            Calendar.current.date(byAdding: .day, value: -$0, to: Date()) ?? Date.distantPast
        }
        let matched = Set(ClipFilter.rows(clips, query: searchText,
                                          type: clipboardTypeFilter,
                                          sourceApp: clipboardFilterApp,
                                          since: since).map(\.id))
        return utilities.clipboardHistory.filter { matched.contains($0.id) }
    }

    private var clipboardSourceApps: [String] {
        Array(Set(utilities.clipboardHistory.compactMap(\.sourceApp))).sorted()
    }

    private var clipboardDetail: some View {
        let filtered = clipboardRows()
        
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                // Chips scroll instead of pushing Pause/Paste off the edge
                // at narrow palette widths.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(ClipTypeFilter.allCases, id: \.rawValue) { f in
                            Button(f.rawValue) { clipboardTypeFilter = f }
                                .buttonStyle(.plain)
                                .font(clipboardTypeFilter == f ? UXFont.microLabel() : UXFont.micro())
                                .foregroundColor(clipboardTypeFilter == f ? UXColors.ember : UXColors.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule().fill(clipboardTypeFilter == f ? UXColors.ember.opacity(0.14) : Color.clear)
                                )
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                // Bundle ids read as a bug in a filter (audit C6); the menu
                // shows names and keeps filtering on the id.
                Menu(clipboardFilterApp.map(AppIdentity.displayName(forBundleID:)) ?? "All apps") {
                    Button("All apps") { clipboardFilterApp = nil }
                    ForEach(clipboardSourceApps, id: \.self) { app in
                        Button(AppIdentity.displayName(forBundleID: app)) { clipboardFilterApp = app }
                    }
                }
                .font(UXFont.micro())
                .foregroundColor(.secondary)
                .fixedSize()
                .accessibilityLabel("Filter by app")
                Menu(clipboardFilterDays.map { $0 == 1 ? "Today" : "Last \($0) days" } ?? "Any time") {
                    Button("Any time") { clipboardFilterDays = nil }
                    Button("Today") { clipboardFilterDays = 1 }
                    Button("Last 7 days") { clipboardFilterDays = 7 }
                    Button("Last 30 days") { clipboardFilterDays = 30 }
                }
                .font(UXFont.micro())
                .foregroundColor(.secondary)
                .fixedSize()
                .accessibilityLabel("Filter by date")
                Spacer()
                if utilities.isClipboardPaused {
                    // Remaining time in the label: a pause that cannot say
                    // when it ends reads as recording being off forever
                    // (audit C3).
                    Button(utilities.clipboardPauseRemainingMinutes.map { "Resume (\($0)m)" } ?? "Resume") {
                        utilities.resumeClipboardHistory()
                    }
                    .buttonStyle(.plain)
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.ember)
                    .fixedSize()
                    .help("Recording resumes by itself when the timer ends")
                } else {
                    // One fixed 15 minutes was the only option (audit C8), which
                    // is either too long for a password paste or too short for a
                    // screen recording session.
                    Menu("Pause") {
                        ForEach(ClipboardPause.options, id: \.self) { minutes in
                            Button(ClipboardPause.label(for: minutes)) {
                                utilities.pauseClipboardHistory(minutes: minutes)
                            }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textSecondary)
                    .fixedSize()
                    .help("Stop recording copies for a while")
                    .accessibilityLabel("Pause clipboard recording")
                }
                // Position readout (audit C7): a queue with no count was a
                // button that either worked or did nothing, with no way to tell
                // how far through the list you were.
                Button(utilities.sequentialPasteReadout() ?? "Paste next") {
                    if let next = utilities.nextSequentialPasteItem() {
                        copyRichClipboardItemAndDismiss(next)
                    }
                }
                .buttonStyle(.plain)
                .font(UXFont.micro())
                .foregroundColor(UXColors.textSecondary)
                .fixedSize()
                .help("Paste the items in history order, oldest first")
                .disabled(!utilities.hasSequentialPasteItem())
                // The one-shot skip exists in the engine since v1 and had no
                // surface anywhere (audit C4). Arming it swallows exactly the
                // next external copy, then clears itself.
                Button(utilities.skipNextClipboardCapture ? "Skipping next" : "Skip next") {
                    utilities.skipNextClipboardCapture.toggle()
                }
                .buttonStyle(.plain)
                .font(utilities.skipNextClipboardCapture ? UXFont.microLabel() : UXFont.micro())
                .foregroundColor(utilities.skipNextClipboardCapture ? UXColors.ember : UXColors.textSecondary)
                .fixedSize()
                .help(utilities.skipNextClipboardCapture
                      ? "The next copy will not be recorded"
                      : "Don't record the next copy (for one sensitive paste)")
                .accessibilityLabel("Skip recording the next copy")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)

            // OCR feedback: a reading in progress, a refusal, or the text that
            // came out with the two things a user wants next.
            if let status = utilities.clipboardOCRStatus {
                HStack(spacing: 6) {
                    if status.hasSuffix("…") {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "text.viewfinder")
                            .foregroundColor(UXColors.accentWarning)
                    }
                    Text(status)
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                    Spacer(minLength: 0)
                    Button("Dismiss") { utilities.clipboardOCRStatus = nil }
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                        .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
                .accessibilityElement(children: .combine)
            }
            if let text = utilities.clipboardOCRText {
                VStack(alignment: .leading, spacing: 4) {
                    PaneSectionLabel("Text found in image", rule: false)
                    Text(text)
                        .font(UXFont.mono())
                        .foregroundColor(UXColors.textPrimary)
                        .lineLimit(3)
                        .truncationMode(.tail)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 10) {
                        Button("Copy") { utilities.copyToClipboard(text) }
                            .font(UXFont.captionEmphasis())
                            .foregroundColor(UXColors.ember)
                            .buttonStyle(.plain)
                        Button("Save as text item") {
                            utilities.addToClipboardHistory(text)
                            utilities.clipboardOCRText = nil
                        }
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                        .buttonStyle(.plain)
                        Spacer(minLength: 0)
                        Button("Dismiss") { utilities.clipboardOCRText = nil }
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.textSecondary)
                            .buttonStyle(.plain)
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: UXRadius.sm).fill(UXColors.surfaceElevated.opacity(0.5)))
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
            }

            if filtered.isEmpty {
                // Filter-aware wording (O17): a live query that matches
                // nothing is not an empty history.
                let copy = ClipFilter.emptyState(query: searchText)
                EmptyStateView(icon: "doc.on.clipboard",
                               title: copy.title,
                               subtitle: copy.subtitle)
                    .frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        // Lazy: only visible rows build. The old eager VStack
                        // built all 100 rows (each with text processing) on
                        // every invalidation — hover, selection, copies —
                        // which is why the list couldn't scroll. scrollTo +
                        // stable id: rows materialize on demand, keyboard
                        // selection unaffected.
                        LazyVStack(spacing: 2) {
                            // Stable identity (item.id, not offset): insert-at-0
                            // history order used to shift every offset and
                            // rebuild ALL rows per copy. idx survives for
                            // keyboard selection only.
                            // Bounded render (first 100): filtering scans all
                            // matches, but only the page builds rows.
                            let visible = Array(filtered.prefix(clipboardRowLimit))
                            ForEach(Array(visible.enumerated()), id: \.element.id) { idx, item in
                                ClipboardDetailRow(
                                    item: item,
                                    display: ClipboardItem.rowDisplay(for: item),
                                    idx: idx,
                                    isSelected: idx == selectedDetailIndex,
                                    filteredCount: filtered.count,
                                    copiedText: $copiedClipboardItem,
                                    utilities: utilities,
                                    onCopy: { copyRichClipboardItemAndDismiss($0) },
                                    onTogglePin: { utilities.togglePin($0) },
                                    onSnippet: { _ = utilities.addSnippet(title: String($0.prefix(20)), content: $0) },
                                    onPlain: { pastePlainAndDismiss($0) },
                                    onPasteTransformed: { pasteTransformedAndDismiss($0, $1) },
                                    onEdit: {
                                        guard $0.payload == .text || $0.payload == .rtf else { return }
                                        editingClipboardID = $0.id
                                        editingClipboardText = $0.text
                                        editingClipboardError = nil
                                    },
                                    onDelete: {
                                        utilities.deleteClipboardItem(id: item.id)
                                        if selectedDetailIndex >= filtered.count - 1 {
                                            selectedDetailIndex = max(0, filtered.count - 2)
                                        }
                                    },
                                    onNavigateToSendTarget: { navigateToSendTarget($0) }
                                )
                                .id(item.id)
                            }
                            // "Show all" affordance when the filter outruns
                            // the page (Maccy-style bounded render).
                            if filtered.count > clipboardRowLimit {
                                Button(action: {
                                    clipboardRowLimit = filtered.count
                                }) {
                                    Text("Show all \(filtered.count) matches")
                                        .font(UXFont.captionEmphasis())
                                        .foregroundColor(UXColors.ember)
                                        .padding(.vertical, 6)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: selectedDetailIndex) { idx in
                        if filtered.indices.contains(idx) {
                            // Jump past the page: grow the window so the
                            // keyboard target exists before scrolling to it.
                            if idx >= clipboardRowLimit {
                                clipboardRowLimit = idx + Self.detailRowPage
                            }
                            proxy.scrollTo(filtered[idx].id, anchor: .center)
                        }
                    }
                }
            }
            
            if !filtered.isEmpty {
                Divider().background(UXColors.border)
                HStack {
                    Spacer()
                    Button(action: {
                        showingClearHistoryConfirm = true
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "trash")
                            Text("Clear Clipboard History")
                        }
                        .font(UXFont.captionEmphasis())
                        .foregroundColor(UXColors.accentDanger)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(UXColors.accentDanger.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                    .confirmationDialog(
                        "Clear clipboard history?",
                        isPresented: $showingClearHistoryConfirm,
                        titleVisibility: .visible
                    ) {
                        Button("Clear \(utilities.clipboardHistory.count) Items", role: .destructive) {
                            utilities.clearClipboardHistory()
                            selectedDetailIndex = 0
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Every copied item will be removed. This can't be undone.")
                    }
                }
                .padding(8)
                .background(UXColors.surfaceOverlay)
            }
        }
        .sheet(isPresented: Binding(
            get: { editingClipboardID != nil },
            set: { if !$0 { editingClipboardID = nil } }
        )) {
            clipboardEditSheet
        }
    }

    /// Inline text editor for clipboard items (text/rtf only). Same honesty
    /// contract as snippet form: blank/oversize never silently saves, Esc
    /// cancels without side effects.
    private var clipboardEditSheet: some View {
        let original = utilities.clipboardHistory.first(where: { $0.id == editingClipboardID })
        let bytes = editingClipboardText.utf8.count
        let overLimit = bytes > Utilities.maxClipboardItemBytes
        let blank = editingClipboardText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let unchanged = original.map { $0.text == editingClipboardText } ?? true
        return VStack(alignment: .leading, spacing: 10) {
            Text("Edit clipboard item")
                .font(UXFont.heading())
            TextEditor(text: $editingClipboardText)
                .font(UXFont.mono())
                .frame(minHeight: 120)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .fill(UXColors.surfaceOverlay)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .strokeBorder(UXColors.border, lineWidth: 1)
                )
                .accessibilityLabel("Clipboard item text")
            HStack {
                Text("\(editingClipboardText.count) chars")
                    .font(UXFont.shortcut())
                    .foregroundColor(.secondary)
                if overLimit {
                    Text("Too large, max 256KB")
                        .font(UXFont.micro())
                        .foregroundColor(UXStatus.danger)
                }
                Spacer()
                Button("Cancel", role: .cancel) { editingClipboardID = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard let id = editingClipboardID else { return }
                    if utilities.editClipboardItem(id: id, newText: editingClipboardText) {
                        editingClipboardID = nil
                    } else {
                        editingClipboardError = blank ? "Text can't be blank."
                            : overLimit ? "Too large, max 256KB."
                            : "Couldn't save, item may have been deleted."
                    }
                }
                .buttonStyle(UXPrimaryButtonStyle())
                .disabled(blank || overLimit || unchanged)
                .accessibilityLabel("Save clipboard edit")
            }
            if let err = editingClipboardError {
                Text(err)
                    .font(UXFont.caption())
                    .foregroundColor(UXStatus.danger)
            }
        }
        .padding(16)
        .frame(width: 420)
    }
    
    // MARK: - Snippets Detail View
    /// Prefills the snippet form for editing. Image snippets have no form,
    /// so they can't be edited, only text snippets land here.
    private func startEditingSnippet(_ snippet: Snippet) {
        guard snippet.type == .text else { return }
        newSnippetTitle = snippet.title
        newSnippetContent = snippet.content
        newSnippetAbbreviation = snippet.abbreviation ?? ""
        editingSnippetID = snippet.id
        snippetFormError = nil
        isCreatingSnippet = true
    }

    private var snippetsDetail: some View {
        let filtered = utilities.snippets.filter { item in
            searchText.isEmpty ? true : (item.title.lowercased().contains(searchText.lowercased()) || item.content.lowercased().contains(searchText.lowercased()) || (item.abbreviation?.lowercased().contains(searchText.lowercased()) ?? false))
        }
        
        return VStack(spacing: 0) {
            if isCreatingSnippet {
                VStack(spacing: 16) {
                    Text(editingSnippetID == nil ? "Create New Text Snippet" : "Edit Snippet")
                        .font(UXFont.paneTitle())
                        .foregroundColor(UXColors.textPrimary)
                    
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Title")
                            .font(UXFont.microLabel())
                            .foregroundColor(UXColors.textTertiary)
                        TextField("e.g. My SSH Key", text: $newSnippetTitle)
                            .textFieldStyle(.plain)
                            .paneField()
                            .foregroundColor(UXColors.textPrimary)
                    }
                    
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Content")
                            .font(UXFont.microLabel())
                            .foregroundColor(UXColors.textTertiary)
                        TextEditor(text: $newSnippetContent)
                            .scrollContentBackground(.hidden)
                            .frame(height: 120)
                            .paneField()
                            .foregroundColor(UXColors.textPrimary)
                            .font(UXFont.mono())
                        Text("Fill-ins: {date} {time} {datetime} {clipboard} {cursor}")
                            .font(UXFont.micro())
                            .foregroundColor(UXColors.textMuted)
                            .help("Dynamic placeholders resolved on expand. {{x}} writes a literal {x}.")
                    }
                    
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Abbreviation (optional)")
                                .font(UXFont.microLabel())
                                .foregroundColor(UXColors.textTertiary)
                            Text("Type it anywhere to expand, e.g. ;;email")
                                .font(UXFont.micro())
                                .foregroundColor(UXColors.textMuted)
                        }
                        TextField("e.g. ;;email", text: $newSnippetAbbreviation)
                            .textFieldStyle(.plain)
                            .paneField()
                            .foregroundColor(UXColors.textPrimary)
                    }

                    if let snippetFormError {
                        Label(snippetFormError, systemImage: "exclamationmark.triangle.fill")
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.accentDanger)
                            .lineLimit(2)
                    }

                    HStack(spacing: 12) {
                        Button(action: {
                            isCreatingSnippet = false
                            editingSnippetID = nil
                            newSnippetTitle = ""
                            newSnippetContent = ""
                            newSnippetAbbreviation = ""
                        }) {
                            Text("Cancel")
                                .font(UXFont.paneEmphasis())
                                .foregroundColor(UXColors.textSecondary)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: UXRadius.sm).fill(UXColors.surfaceElevated))
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                        .help("Discard and close (Esc)")
                        
                        Button(action: {
                            let title = newSnippetTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                            let content = newSnippetContent.trimmingCharacters(in: .whitespacesAndNewlines)
                            let abbrRaw = newSnippetAbbreviation.trimmingCharacters(in: .whitespacesAndNewlines)
                            let abbr = abbrRaw.isEmpty ? nil : abbrRaw
                            // Editing: the snippet itself doesn't count as a
                            // duplicate of its own abbreviation.
                            let others: [Snippet]
                            if let editingID = editingSnippetID {
                                others = utilities.snippets.filter { $0.id != editingID }
                            } else {
                                others = utilities.snippets
                            }
                            if title.isEmpty || content.isEmpty {
                                snippetFormError = "Title and content can't be blank."
                                return
                            }
                            if content.utf8.count > Utilities.maxSnippetContentBytes {
                                snippetFormError = "Content is too large (max 256KB)."
                                return
                            }
                            if editingSnippetID == nil, !utilities.canAddSnippet {
                                snippetFormError = "Snippet library is full, delete one first."
                                return
                            }
                            if !Snippet.isValidNew(title: title, content: content, abbreviation: abbr, against: others) {
                                snippetFormError = "That abbreviation is already used by another snippet."
                                return
                            }
                            snippetFormError = nil
                            if let editingID = editingSnippetID {
                                utilities.updateSnippet(id: editingID, title: title, content: content, abbreviation: abbr)
                            } else {
                                let _ = utilities.addSnippet(title: title, content: content, abbreviation: abbr)
                            }
                            newSnippetTitle = ""
                            newSnippetContent = ""
                            newSnippetAbbreviation = ""
                            editingSnippetID = nil
                            isCreatingSnippet = false
                        }) {
                            Text(editingSnippetID == nil ? "Save Snippet" : "Save Changes")
                                .font(UXFont.paneEmphasis())
                        }
                        .buttonStyle(UXPrimaryButtonStyle())
                        .disabled(newSnippetTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newSnippetContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(24)
                .background(RoundedRectangle(cornerRadius: UXRadius.lg).fill(UXColors.surface))
                .padding(20)
                .frame(maxHeight: .infinity)
            } else {
                if filtered.isEmpty {
                    EmptyStateView(icon: "doc.text.fill",
                                   title: "No snippets found",
                                   actionLabel: "Add Your First Snippet") {
                        editingSnippetID = nil
                        newSnippetTitle = ""
                        newSnippetContent = ""
                        newSnippetAbbreviation = ""
                        isCreatingSnippet = true
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: 2) {
                                // Stable identity (snip.id, not offset): see
                                // clipboardDetail, same insert-shift rebuild.
                                // Bounded render (first 100): same page rule.
                                let visibleSnips = Array(filtered.prefix(snippetRowLimit))
                                ForEach(Array(visibleSnips.enumerated()), id: \.element.id) { idx, snip in
                                    let isSelected = idx == selectedDetailIndex
                                    // Hover only: pills are never pinned to the
                                    // selected row (the auto-selected top row
                                    // used to wear them permanently).
                                    let showPills = idx == hoveredSnippetIdx
                                    // Plain row + tap gesture (NOT a Button): the
                                    // Copy/Edit/Delete pills are real Buttons and
                                    // a Button inside a Button fires both actions.
                                    HStack(spacing: 12) {
                                        Image(systemName: "doc.text.fill")
                                            .font(UXFont.paneBody())
                                            .foregroundColor(isSelected ? UXColors.accentWarning : UXColors.textTertiary)
                                            
                                            VStack(alignment: .leading, spacing: 1) {
                                                HStack(spacing: 5) {
                                                    Text(snip.title)
                                                        .font(UXFont.body())
                                                        .foregroundColor(isSelected ? Color.white : UXColors.textPrimary)
                                                        .lineLimit(1)
                                                        .truncationMode(.tail)
                                                    if let abbr = snip.abbreviation {
                                                        Text(abbr)
                                                            .font(UXFont.shortcut())
                                                            .foregroundColor(isSelected ? Color.white.opacity(0.85) : UXColors.textSecondary)
                                                            .padding(.horizontal, 5)
                                                            .padding(.vertical, 1)
                                                            .background(Capsule().fill(isSelected ? Color.white.opacity(0.2) : UXColors.surfaceOverlay))
                                                    }
                                                }
                                                Text(snip.content.replacingOccurrences(of: "\n", with: " "))
                                                    .font(UXFont.micro())
                                                    .foregroundColor(UXColors.textTertiary)
                                                    .lineLimit(1)
                                                    .truncationMode(.tail)
                                            }
                                            
                                            Spacer()
                                            
                                            // Fixed trailing slot: pills fade in on
                                            // hover/selection with zero layout shift.
                                            HStack(spacing: 6) {
                                                RowGhostButton(symbol: "doc.on.doc", help: "Paste snippet (Option copies only)") {
                                                    pasteSnippetAndDismiss(snip)
                                                }
                                                // Text only: image snippets have no
                                                // form, so no silent no-op button.
                                                if snip.type == .text {
                                                    RowGhostButton(symbol: "pencil", help: "Edit snippet") {
                                                        startEditingSnippet(snip)
                                                    }
                                                }
                                                RowGhostButton(symbol: "trash", help: "Delete snippet", danger: true) {
                                                    utilities.deleteSnippet(snip)
                                                    if selectedDetailIndex >= filtered.count - 1 {
                                                        selectedDetailIndex = max(0, filtered.count - 2)
                                                    }
                                                }
                                            }
                                            .frame(width: snip.type == .text ? 90 : 58, alignment: .trailing)
                                            .opacity(showPills ? 1 : 0)
                                            .allowsHitTesting(showPills)
                                            .animation(UXAnimation.interactive, value: showPills)
                                        }
                                        .padding(.horizontal, 10)
                                        .frame(height: 44)
                                        .background(RoundedRectangle(cornerRadius: UXRadius.sm).fill(isSelected ? UXColors.surfaceSelected : (idx == hoveredSnippetIdx ? UXColors.surfaceHover : Color.clear)))
                                        .copiedOverlay(isShowing: copiedSnippetItem == snip.id)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            pasteSnippetAndDismiss(snip)
                                        }
                                        .onHover { hovering in
                                            withAnimation(UXAnimation.interactive) {
                                                hoveredSnippetIdx = hovering ? idx : (hoveredSnippetIdx == idx ? nil : hoveredSnippetIdx)
                                            }
                                        }
                                        .id(snip.id)
                                    }
                                    if filtered.count > snippetRowLimit {
                                        Button(action: {
                                            snippetRowLimit = filtered.count
                                        }) {
                                            Text("Show all \(filtered.count) matches")
                                                .font(UXFont.captionEmphasis())
                                                .foregroundColor(UXColors.ember)
                                                .padding(.vertical, 6)
                                        }
                                        .buttonStyle(.plain)
                                    }
                            }
                            .padding(8)
                        }
                        .onChange(of: selectedDetailIndex) { idx in
                            if filtered.indices.contains(idx) {
                                if idx >= snippetRowLimit {
                                    snippetRowLimit = idx + Self.detailRowPage
                                }
                                proxy.scrollTo(filtered[idx].id, anchor: .center)
                            }
                        }
                    }
                    
                    Divider().background(UXColors.border)
                    HStack {
                        Button(action: {
                            editingSnippetID = nil
                            newSnippetTitle = ""
                            newSnippetContent = ""
                            newSnippetAbbreviation = ""
                            isCreatingSnippet = true
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                Text("New Snippet")
                            }
                            .font(UXFont.captionEmphasis())
                        }
                        .buttonStyle(UXPrimaryButtonStyle())
                        Spacer()
                    }
                    .padding(8)
                    .background(UXColors.surfaceOverlay)
                }
            }
        }
    }
    
    // MARK: - Temp Note Detail View
    private var noteDetail: some View {
        let charCount = utilities.tempNoteContent.count
        let wordCount = utilities.tempNoteContent.split { $0.isWhitespace }.count
        
        return VStack(spacing: 0) {
            TextEditor(text: $utilities.tempNoteContent)
                .scrollContentBackground(.hidden)
                .background(UXColors.surface)
                .font(UXFont.mono())
                .foregroundColor(UXColors.textPrimary)
                .padding(12)
                .frame(maxHeight: .infinity)
            
            Divider().background(UXColors.border)
            
            HStack {
                Text("\(charCount) chars  •  \(wordCount) words")
                    .font(UXFont.shortcut())
                    .foregroundColor(UXColors.textTertiary)
                
                Spacer()
                
                HStack(spacing: 8) {
                    Button(action: {
                        utilities.copyToClipboard(utilities.tempNoteContent)
                        noteCopiedFlash = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            noteCopiedFlash = false
                        }
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: noteCopiedFlash ? "checkmark" : "doc.on.doc")
                            Text(noteCopiedFlash ? "Copied!" : "Copy Note")
                        }
                        .font(UXFont.captionEmphasis())
                    }
                    .buttonStyle(UXPrimaryButtonStyle())
                    .disabled(utilities.tempNoteContent.isEmpty)

                    Button(action: {
                        showingNoteClearConfirm = true
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "xmark.circle")
                            Text("Clear")
                        }
                        .font(UXFont.captionEmphasis())
                    }
                    .buttonStyle(UXSecondaryButtonStyle(tint: UXColors.accentDanger))
                    .disabled(utilities.tempNoteContent.isEmpty)
                    .confirmationDialog(
                        "Clear this note?",
                        isPresented: $showingNoteClearConfirm,
                        titleVisibility: .visible
                    ) {
                        Button("Clear Note", role: .destructive) {
                            utilities.clearTempNote()
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("The scratch note will be emptied. You can Undo right after.")
                    }
                }
            }
            .padding(8)
            .background(UXColors.surfaceOverlay)
        }
    }
    
    /// One binding for the capture mode, so the pane below never spells
    /// out the store again (the god-store gate counts those references).
    private var macVisionCaptureMode: Binding<MacVisionCaptureMode> { $utilities.macVisionCaptureMode }

    /// Button label for the Mac Vision pane: what ⌥X will do in the
    /// stored capture mode (area drag, or the whole display).
    private var macVisionCaptureButtonLabel: String {
        if utilities.isMacVisionCapturing { return "Cancel Capture (Esc)" }
        let action = macVisionCaptureMode.wrappedValue == .fullScreen ? "Capture Full Screen" : "Capture Screen Area"
        guard utilities.shortcutsEnabled && utilities.macVisionShortcutEnabled else { return action }
        return "\(action) (⌥X)"
    }

    // MARK: - OCR Detail View
    /// Shared palette entry for captures (hero button + Enter key + command
    /// row): availability pre-check with inline error, result surfaced via
    /// toast, then auto-hide. The old per-site `{ _ in }` + hide swallowed
    /// permission/blank/cancel silently.
    private func startMacVisionFromPalette() {
        if Utilities.macVisionToggle(isCapturing: utilities.isMacVisionCapturing) == .stop {
            // Already capturing: Stop, not a second Start (which used
            // to stack overlays with no way out except Esc).
            utilities.cancelMacVisionCapture()
            return
        }
        if let unavailable = utilities.macVisionAvailabilityError() {
            // Denied/disabled: explain inline instead of hiding the
            // palette onto nothing. Denied (not toggled-off) also fires
            // the one-shot OS sheet first.
            if utilities.macVisionPermissionBlocked() {
                _ = Utilities.ensureScreenCapturePrompt()
            }
            macVisionPaneError = unavailable
            return
        }
        macVisionPaneError = nil
        // The palette steps aside for the selection and comes back when the
        // capture ends (see Utilities.MacVisionSurfaceReturn): the user is
        // looking at the screen while dragging, not at a panel the overlay is
        // about to cover, and the result then lands on the pane they came from.
        // Every ending returns: a cancel that left the palette closed was the
        // reason this exists.
        utilities.startMacVisionCapture(dismissingSurface: { [weak controller] in
            controller?.hidePalette(immediately: true)
        }, restoringSurface: { [weak controller] in
            controller?.openPalette(at: .macVision)
        }) { [self] result in
            DispatchQueue.main.async { [self] in
                if !result.hasPrefix("✅") {
                    // Miss/cancel/denied: the pane shows the reason when it
                    // comes back (it is ordered in after this runs).
                    macVisionPaneError = result.replacingOccurrences(of: "❌ ", with: "")
                }
            }
        }
    }

    private var ocrDetail: some View {
        // Scrollable: the hero + title + button + toggle + last-capture card
        // exceed short pane heights (clipped behind the footer before).
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 14) {
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: UXRadius.lg)
                    .strokeBorder(UXColors.border, lineWidth: 1.5)
                    .background(RoundedRectangle(cornerRadius: UXRadius.lg).fill(UXColors.surfaceOverlay))
                    .frame(width: 200, height: 104)
                
                VStack(spacing: 6) {
                    Spacer()
                    Image(systemName: "eye.fill")
                        .font(UXFont.paneGlyph())
                        .foregroundColor(UXColors.ember.opacity(0.3))
                    Text("Vision Viewport Ready")
                        .font(UXFont.shortcut())
                        .foregroundColor(UXColors.ember.opacity(0.5))
                    Spacer()
                }
                .frame(width: 200, height: 104)

                if isLaserAnimating {
                    // No glow shadow (chrome shadow ban): the ember line
                    // reads on its own; the sweep motion is the signal.
                    // 1px sliver by shape (xs floor would bar it).
                    RoundedRectangle(cornerRadius: 1)
                        .fill(LinearGradient(colors: [UXColors.ember.opacity(0.1), UXColors.ember, UXColors.ember.opacity(0.1)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: 196, height: 2)
                        .offset(y: scanLaserY)
                }
            }
            .onAppear {
                isLaserAnimating = true
                // Static centered line under Reduce Motion.
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    scanLaserY = 50
                    return
                }
                scanLaserY = 0
                withAnimation(Animation.linear(duration: 2.0).repeatForever(autoreverses: true)) {
                    scanLaserY = 100
                }
            }
            .onDisappear {
                isLaserAnimating = false
                scanLaserY = 0
            }
            
            PaneHeadline(title: "Mac Vision OCR",
                         subtitle: "Drag over anything, fullscreen apps, videos, any desktop or display.")
                .padding(.horizontal, 24)

            // Capture mode: drag a rectangle, or read the whole display.
            // Same setting as Settings > Mac Vision, so the two surfaces
            // can never show different values for the same setting.
            Picker("Capture mode", selection: macVisionCaptureMode) {
                ForEach(MacVisionCaptureMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Capture mode")
            .help("Select area: drag a rectangle. Full screen: read the whole display.")

            Button(action: {
                startMacVisionFromPalette()
            }) {
                HStack(spacing: 6) {
                    Image(systemName: "camera.viewfinder")
                    Text(macVisionCaptureButtonLabel)
                }
                .font(UXFont.paneEmphasis())
            }
            .buttonStyle(UXPrimaryButtonStyle())

            if let macVisionPaneError {
                VStack(alignment: .leading, spacing: 4) {
                    Label(macVisionPaneError, systemImage: "exclamationmark.triangle.fill")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.accentDanger)
                        .lineLimit(3)
                    if macVisionPaneError.contains("Screen recording") {
                        Button("Open Screen Recording Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .font(UXFont.caption())
                        .buttonStyle(.link)
                    }
                }
            }

            // Clipboard policy + last result: captures replace the clipboard
            // by default; Append keeps stacking onto it until cleared.
            Toggle("Append captures to clipboard", isOn: $utilities.macVisionAppendToClipboard)
                .font(UXFont.caption())
                .foregroundColor(UXColors.textSecondary)
                .toggleStyle(.switch)
                .controlSize(.small)

            // Recognition languages: en + system locale by default (fast,
            // fewer hallucinations); the wide 17-language auto-detect set
            // is one tap away for non-English captures.
            Toggle("All languages", isOn: Binding(
                get: { UserDefaults.standard.bool(forKey: "utilix_macvision_all_languages") },
                set: { UserDefaults.standard.set($0, forKey: "utilix_macvision_all_languages") }
            ))
            .font(UXFont.caption())
            .foregroundColor(UXColors.textSecondary)
            .toggleStyle(.switch)
            .controlSize(.small)
            .help("Recognize 17 languages with auto-detect instead of English + system locale")

            // Text cleanup (OcrPostprocess engine): de-hyphenate +
            // line-break policy, live toggles (no relaunch, no rescan).
            DisclosureGroup("Text cleanup") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("De-hyphenate line breaks", isOn: Binding(
                        get: { utilities.macVisionPostprocessOptions.dehyphenate },
                        set: {
                            utilities.macVisionPostprocessOptions.dehyphenate = $0
                            utilities.applyMacVisionPostprocessToLastCapture()
                        }
                    ))
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textSecondary)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    Toggle("Keep line breaks", isOn: Binding(
                        get: { utilities.macVisionPostprocessOptions.keepLineBreaks },
                        set: {
                            utilities.macVisionPostprocessOptions.keepLineBreaks = $0
                            utilities.applyMacVisionPostprocessToLastCapture()
                        }
                    ))
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textSecondary)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    Toggle("Stitch paragraphs", isOn: Binding(
                        get: { utilities.macVisionPostprocessOptions.stitchParagraphs },
                        set: {
                            utilities.macVisionPostprocessOptions.stitchParagraphs = $0
                            utilities.applyMacVisionPostprocessToLastCapture()
                        }
                    ))
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textSecondary)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("Fold single newlines, keep blank-line paragraph breaks")
                }
                .padding(.vertical, 2)
            }
            .font(UXFont.caption())
            .foregroundColor(UXColors.textSecondary)
            .tint(UXColors.textSecondary)

            if !utilities.lastMacVisionText.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    // Wraps on narrow panes (was one HStack: Translate/Note/
                    // Copy pushed past the edge and cut off).
                    HStack {
                        Text("Last capture • \(utilities.lastMacVisionText.count) chars")
                            .font(UXFont.shortcut())
                            .foregroundColor(UXColors.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer()
                        // Direct handoff (no clipboard race): capture flows to
                        // Translate source or Temp Note in one tap.
                        Button(action: {
                            utilities.translateSession.sourceText = utilities.lastMacVisionText
                            utilities.translateSession.error = nil
                            FeatureRouter.post(.openPaletteUtility(PaletteUtilityRoute(
                                utilityID: UtilitySection.translate.paletteUtilityID
                            )))
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "character.bubble")
                                Text("Translate")
                            }
                            .font(UXFont.captionEmphasis())
                            .foregroundColor(UXColors.ember)
                        }
                        .buttonStyle(.plain)
                        .help("Send this capture to Translate (no copy needed)")
                        Button(action: {
                            _ = utilities.sendToTempNote(utilities.lastMacVisionText)
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "square.and.pencil")
                                Text("Note")
                            }
                            .font(UXFont.captionEmphasis())
                            .foregroundColor(UXColors.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .help("Append this capture to Temp Note")
                        Button(action: {
                            utilities.copyToClipboard(utilities.lastMacVisionText)
                            macVisionCopiedFlash = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                macVisionCopiedFlash = false
                            }
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: macVisionCopiedFlash ? "checkmark" : "doc.on.doc")
                                Text(macVisionCopiedFlash ? "Copied" : "Copy")
                            }
                            .font(UXFont.captionEmphasis())
                            .foregroundColor(macVisionCopiedFlash ? UXColors.accentSuccess : UXColors.ember)
                        }
                        .buttonStyle(.plain)
                    }
                    ScrollView(.vertical, showsIndicators: false) {
                        Text(utilities.lastMacVisionText)
                            .font(UXFont.mono())
                            .foregroundColor(UXColors.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 90)
                    .paneField()
                }
                .padding(.horizontal, 12)
            }
            }
            .padding(.vertical, 12)
        }
        .background(UXColors.surface.opacity(0.4))
    }
    
    // MARK: - Network Detail View
    private var networkDetail: some View {
        let connected = utilities.localIP != "Loading..." && utilities.localIP != "Unavailable"
        return VStack(spacing: 18) {
            paneHeroIcon(symbol: connected ? "wifi" : "wifi.slash", live: connected)

            VStack(spacing: 5) {
                HStack(spacing: 6) {
                    Text("Network")
                        .font(UXFont.paneTitle())
                        .foregroundColor(UXColors.textPrimary)
                    paneStatusCapsule(connected ? "Connected" : "Disconnected", ok: connected)
                }
                Text(utilities.localIP)
                    .font(UXFont.metricMono())
                    .foregroundColor(connected ? Color.white : UXColors.textSecondary)
                    .textSelection(.enabled)
                if !utilities.networkInterface.isEmpty {
                    Text("Interface: \(utilities.networkInterface)")
                        .font(UXFont.shortcut())
                        .foregroundColor(UXColors.textTertiary)
                }
            }

            paneCopyRefreshRow(copyLabel: "Copy IP",
                               onCopy: { utilities.copyToClipboard(utilities.localIP) },
                               onRefresh: { utilities.getLocalIP() },
                               refreshDisabled: utilities.localIP == "Loading...")

            Text("Run a speed test from the Speed Test utility")
                .font(UXFont.micro())
                .foregroundColor(UXColors.textMuted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(UXColors.surface.opacity(0.4))
    }
    
    // MARK: - Trash Detail View
    private var trashDetail: some View {
        let isClean = utilities.trashItemCount == 0
        
        return VStack(spacing: 24) {
            // Green clean / red needs emptying: colour carries meaning here,
            // so this is the one hero with a semantic tint.
            paneHeroIcon(symbol: isClean ? "checkmark.circle.fill" : "trash.fill",
                         live: true,
                         diameter: 80,
                         tint: isClean ? UXColors.accentSuccess : UXColors.accentDanger)
            
            PaneHeadline(title: isClean ? "Trash is clean!" : "\(utilities.trashItemCount) items in trash",
                         subtitle: isClean
                            ? "No space is wasted on trash files."
                            : "Empty the trash to free up local disk space.")
            
            if !isClean {
                Button(action: {
                    // Same confirm as the ⌘ command and the popover: never a
                    // one-click wipe from any surface.
                    paletteEmptyTrashCount = utilities.trashItemCount
                    showingPaletteEmptyTrashConfirm = true
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "trash.slash.fill")
                        Text("Empty Trash Now")
                    }
                    .font(UXFont.paneEmphasis())
                }
                .buttonStyle(UXPrimaryButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(UXColors.surface.opacity(0.4))
    }
    
    // MARK: - QR Generator Detail View
    private var qrCodeDetail: some View {
        VStack(spacing: 0) {
            paneHeader(title: "QR Generator",
                       countText: "\(utilities.qrCodes.count) codes",
                       isOpen: isQRComposerOpen,
                       openTitle: "New Code", closeTitle: "Hide") {
                withAnimation(UXAnimation.snappy) { isQRComposerOpen.toggle() }
            }

            // Mode switch and whole-list export share one toolbar row. They
            // were two stacked bands (a centred picker, then a hint line that
            // appeared only once codes existed) that read as unrelated to each
            // other and to the list below them.
            HStack(spacing: 8) {
                // Generate = existing composer+list; Scan = decode-from-image.
                // Segmented (not two panes) so the list below stays shared.
                Picker("", selection: $qrPaneTab) {
                    ForEach(QRPaneTab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 190)
                .accessibilityLabel("QR mode")
                Spacer(minLength: 0)
                // Whole-list export (audit QR P2): the old path needed two
                // panels per code, this needs one folder.
                if !utilities.qrCodes.isEmpty {
                    Button {
                        utilities.exportAllQRCodes()
                    } label: {
                        HStack(spacing: 5) {
                            if utilities.isExportingAllQRCodes {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "square.and.arrow.down.on.square")
                            }
                            Text(utilities.isExportingAllQRCodes ? "Saving…" : "Save all…")
                        }
                        .font(UXFont.captionEmphasis())
                    }
                    .buttonStyle(UXSecondaryButtonStyle())
                    .disabled(utilities.isExportingAllQRCodes)
                    .help("Choose one folder and write every code into it as PNG and SVG")
                    .accessibilityLabel("Save all codes to a folder")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            if qrPaneTab == .generate {
                if isQRComposerOpen {
                    qrComposer
                }
            } else {
                qrScanView
            }

            if utilities.qrCodes.isEmpty && !isQRComposerOpen {
                EmptyStateView(icon: "qrcode",
                               title: "No QR codes yet",
                               subtitle: "Generate codes from links, text or the clipboard",
                               actionLabel: "Create Your First Code") {
                    withAnimation(UXAnimation.snappy) { isQRComposerOpen = true }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if !utilities.qrCodes.isEmpty {
                // Section header over the saved list, so the list is not just
                // a stack of rows hanging off the toolbar.
                PaneSectionLabel("Saved codes")
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 4) {
                        ForEach(utilities.qrCodes) { code in
                            qrCodeRow(code)
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    // MARK: - Inline QR Composer

    /// Shared typed-kind disclosure (mirrors the Wi-Fi builder above):
    /// fields + an Apply that fills the composer content. canApply gates
    /// the button so Apply never writes an empty/invalid payload.
    private func qrKindDisclosure(title: String, canApply: Bool,
                                  apply: @escaping () -> Void,
                                  @ViewBuilder fields: @escaping () -> some View) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                fields()
                HStack {
                    Spacer()
                    Button("Apply") { apply() }
                        .font(UXFont.captionEmphasis())
                        .foregroundColor(UXColors.ember)
                        .buttonStyle(.plain)
                        .disabled(!canApply)
                        .help("Fill the content field with this payload")
                }
            }
            .padding(.top, 4)
        } label: {
            Text(title)
                .font(UXFont.caption())
                .foregroundColor(UXColors.textSecondary)
        }
        .accessibilityLabel("\(title) builder")
    }

    private var qrComposer: some View {
        paneComposerCard(title: "Create a QR Code") {
            HStack(spacing: 6) {
                TextField("Title (optional, max 12 chars)", text: $qrNewTitle)
                    .textFieldStyle(.plain)
                    .font(UXFont.paneBody())
                    .foregroundColor(UXColors.textPrimary)
                    .onChange(of: qrNewTitle) { value in
                        if value.count > 12 { qrNewTitle = String(value.prefix(12)) }
                    }
                    .paneField()
                // Live counter: keystrokes used to vanish at 12 with no
                // explanation.
                Text("\(qrNewTitle.count)/12")
                    .font(UXFont.shortcut())
                    .foregroundColor(qrNewTitle.count >= 12 ? UXColors.accentWarning : UXColors.textMuted)
                    .monospacedDigit()
                    .accessibilityLabel("Title length \(qrNewTitle.count) of 12")
            }

            TextEditor(text: $qrNewContent)
                .font(UXFont.mono())
                .scrollContentBackground(.hidden)
                .frame(height: 56)
                .paneField()
                .focused($isQRContentFocused)

            // Wi-Fi builder: structured WIFI: payload instead of hand-typed
            // config strings (the old hint promised "Wi-Fi config" with no
            // way to make one). Apply fills the content field above.
            DisclosureGroup(isExpanded: $isWiFiBuilderOpen) {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Network name (SSID)", text: $wifiSSID)
                        .textFieldStyle(.plain)
                        .font(UXFont.paneBody())
                        .paneField()
                    HStack(spacing: 8) {
                        SecureField("Password", text: $wifiPassword)
                            .textFieldStyle(.plain)
                            .font(UXFont.paneBody())
                            .paneField()
                            .disabled(wifiAuth == .nopass)
                        Picker("", selection: $wifiAuth) {
                            ForEach(WiFiAuth.allCases) { auth in
                                Text(auth.title).tag(auth)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .frame(maxWidth: 110)
                        .accessibilityLabel("Wi-Fi security")
                    }
                    HStack(spacing: 8) {
                        Toggle("Hidden network", isOn: $wifiHidden)
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.textSecondary)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        Spacer()
                        Button("Apply Wi-Fi") {
                            let wifi = WiFiQR(ssid: wifiSSID.trimmingCharacters(in: .whitespaces),
                                             password: wifiPassword,
                                             auth: wifiAuth, hidden: wifiHidden)
                            qrNewContent = wifi.build()
                            withAnimation(UXAnimation.snappy) { isWiFiBuilderOpen = false }
                        }
                        .font(UXFont.captionEmphasis())
                        .foregroundColor(UXColors.ember)
                        .buttonStyle(.plain)
                        .disabled(wifiSSID.trimmingCharacters(in: .whitespaces).isEmpty
                                  || (wifiAuth != .nopass && wifiPassword.isEmpty))
                        .help("Fill the content field with this Wi-Fi config")
                    }
                }
                .padding(.top, 4)
            } label: {
                Text("Wi-Fi network…")
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textSecondary)
            }
            .accessibilityLabel("Wi-Fi QR builder")

            // Typed-kind builders (QRTypedBuilders): each fills the content
            // field on Apply. Same disclosure shape as Wi-Fi above.
            qrKindDisclosure(title: "Website URL…", canApply: !qrKindURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                qrNewContent = QRTypedBuilders.url(qrKindURL) ?? qrNewContent
            } fields: {
                TextField("example.com", text: $qrKindURL)
                    .textFieldStyle(.plain)
                    .font(UXFont.paneBody())
                    .paneField()
            }
            qrKindDisclosure(title: "Email…", canApply: !qrKindEmailTo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                qrNewContent = QRTypedBuilders.email(to: qrKindEmailTo, subject: qrKindEmailSubject, body: qrKindEmailBody) ?? qrNewContent
            } fields: {
                TextField("To address", text: $qrKindEmailTo)
                    .textFieldStyle(.plain).font(UXFont.paneBody()).paneField()
                TextField("Subject (optional)", text: $qrKindEmailSubject)
                    .textFieldStyle(.plain).font(UXFont.paneBody()).paneField()
                TextField("Body (optional)", text: $qrKindEmailBody)
                    .textFieldStyle(.plain).font(UXFont.paneBody()).paneField()
            }
            qrKindDisclosure(title: "SMS…", canApply: !qrKindSMSNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                qrNewContent = QRTypedBuilders.sms(number: qrKindSMSNumber, body: qrKindSMSBody) ?? qrNewContent
            } fields: {
                TextField("Phone number", text: $qrKindSMSNumber)
                    .textFieldStyle(.plain).font(UXFont.paneBody()).paneField()
                TextField("Message (optional)", text: $qrKindSMSBody)
                    .textFieldStyle(.plain).font(UXFont.paneBody()).paneField()
            }
            qrKindDisclosure(title: "Phone call…", canApply: !qrKindPhone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                qrNewContent = QRTypedBuilders.phone(qrKindPhone) ?? qrNewContent
            } fields: {
                TextField("Phone number", text: $qrKindPhone)
                    .textFieldStyle(.plain).font(UXFont.paneBody()).paneField()
            }
            qrKindDisclosure(title: "Location…", canApply: Double(qrKindLat) != nil && Double(qrKindLon) != nil) {
                if let lat = Double(qrKindLat), let lon = Double(qrKindLon) {
                    qrNewContent = QRTypedBuilders.location(lat: lat, lon: lon) ?? qrNewContent
                }
            } fields: {
                HStack(spacing: 8) {
                    TextField("Latitude", text: $qrKindLat)
                        .textFieldStyle(.plain).font(UXFont.paneBody()).paneField()
                    TextField("Longitude", text: $qrKindLon)
                        .textFieldStyle(.plain).font(UXFont.paneBody()).paneField()
                }
            }
            qrKindDisclosure(title: "Calendar event…", canApply: !qrKindEventTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !qrKindEventStart.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                qrNewContent = QRTypedBuilders.event(QREvent(title: qrKindEventTitle, startUTC: qrKindEventStart, endUTC: qrKindEventEnd, location: qrKindEventLocation)) ?? qrNewContent
            } fields: {
                TextField("Title", text: $qrKindEventTitle)
                    .textFieldStyle(.plain).font(UXFont.paneBody()).paneField()
                TextField("Start UTC (YYYYMMDDTHHMMSSZ)", text: $qrKindEventStart)
                    .textFieldStyle(.plain).font(UXFont.paneBody()).paneField()
                    .font(UXFont.mono())
                TextField("End UTC (optional)", text: $qrKindEventEnd)
                    .textFieldStyle(.plain).font(UXFont.paneBody()).paneField()
                    .font(UXFont.mono())
                TextField("Location (optional)", text: $qrKindEventLocation)
                    .textFieldStyle(.plain).font(UXFont.paneBody()).paneField()
            }
            qrKindDisclosure(title: "Contact (vCard)…", canApply: !qrKindContactName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                qrNewContent = QRTypedBuilders.vCard(QRContact(name: qrKindContactName, phone: qrKindContactPhone, email: qrKindContactEmail)) ?? qrNewContent
            } fields: {
                TextField("Name", text: $qrKindContactName)
                    .textFieldStyle(.plain).font(UXFont.paneBody()).paneField()
                TextField("Phone (optional)", text: $qrKindContactPhone)
                    .textFieldStyle(.plain).font(UXFont.paneBody()).paneField()
                TextField("Email (optional)", text: $qrKindContactEmail)
                    .textFieldStyle(.plain).font(UXFont.paneBody()).paneField()
            }

            // Code settings (S5): the three constants that used to be hard-
            // wired (level H, scale 8x, no quiet zone) are now the user's.
            // Level matters for damaged or logo-covered codes; the quiet zone
            // matters because readers need it; size only affects exports.
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Correction")
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textSecondary)
                        .frame(width: 62, alignment: .leading)
                    Picker("", selection: $qrLevel) {
                        ForEach(QRCorrectionLevel.allCases) { level in
                            Text(level.label).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 150)
                    .onChange(of: qrLevel) { value in
                        QRCorrectionLevel.selected = value
                        // The stored thumbnail follows the setting, so a row and
                        // its export cannot disagree (audit QR P3).
                        utilities.refreshQRCodeThumbnails()
                    }
                    .accessibilityLabel("Error correction level")
                    Text(qrLevel.detail)
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textMuted)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    Text("Export")
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textSecondary)
                        .frame(width: 62, alignment: .leading)
                    Picker("", selection: $qrExportSize) {
                        ForEach(QRExportSize.allCases) { size in
                            Text(size.label).tag(size)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(maxWidth: 110)
                    .onChange(of: qrExportSize) { value in QRExportSize.selected = value }
                    .accessibilityLabel("Export size in pixels")
                    Toggle("Margin", isOn: $qrKeepsMargin)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textSecondary)
                        .onChange(of: qrKeepsMargin) { value in
                            QRStyle.keptQuietZoneByDefault = value
                            utilities.refreshQRCodeThumbnails()
                        }
                        .help("White border around the code. Readers need it; turn it off only for a printed layout that adds its own.")
                        .accessibilityLabel("Include the quiet zone margin")
                    Spacer(minLength: 0)
                }
                // Logo inset (audit QR P2). Sized by the correction level: the
                // plate is half of what the level recovers, so raising the level
                // is what buys a bigger logo. The hint says so instead of
                // silently drawing a dot.
                HStack(spacing: 8) {
                    Text("Logo")
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textSecondary)
                        .frame(width: 62, alignment: .leading)
                    if let path = utilities.qrLogoPath {
                        Text(URL(fileURLWithPath: path).lastPathComponent)
                            .font(UXFont.micro())
                            .foregroundColor(UXColors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 160, alignment: .leading)
                        Button("Change…") { utilities.chooseQRLogo() }
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.ember)
                            .buttonStyle(.plain)
                            .help("Pick a different logo file")
                        Button("Remove") { utilities.setQRLogo(path: nil) }
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.textSecondary)
                            .buttonStyle(.plain)
                            .help("Generate plain codes again")
                    } else {
                        Button("Choose…") { utilities.chooseQRLogo() }
                            .font(UXFont.captionEmphasis())
                            .foregroundColor(UXColors.ember)
                            .buttonStyle(.plain)
                            .help("Inset a logo into the centre of new codes")
                        Text("Centred, on a white plate, inside the error-correction budget")
                            .font(UXFont.micro())
                            .foregroundColor(UXColors.textMuted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                if utilities.qrLogoPath != nil {
                    Text("A logo may cover \(QRLogo.budgetPercent(level: qrLevel))% of a code at level \(qrLevel.label). Q or H leaves room for a readable mark.")
                        .font(UXFont.micro())
                        .foregroundColor(qrLevel == .low || qrLevel == .medium ? UXColors.accentWarning : UXColors.textMuted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !qrKeepsMargin {
                    Text("Without a margin some scanners will not see this code.")
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.accentWarning)
                }
            }

            HStack {
                Text("Content: URL, Wi-Fi config, plain text")
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textMuted)
                Spacer()
                Button(action: createQRCodeInline) {
                    HStack(spacing: 5) {
                        if isGeneratingQR {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "qrcode")
                        }
                        Text(isGeneratingQR ? "Generating…" : "Generate")
                    }
                    .font(UXFont.captionEmphasis())
                }
                .buttonStyle(UXPrimaryButtonStyle())
                .disabled(isGeneratingQR || qrNewContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            // Whole-list export report (audit QR P2): one folder, every code,
            // written or named as refused.
            if let report = utilities.qrBatchExportReport {
                HStack(spacing: 6) {
                    Image(systemName: report.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(report.failures.isEmpty ? UXStatus.active : UXColors.accentWarning)
                    Text("Saved \(report.fileCount) file\(report.fileCount == 1 ? "" : "s") to \(URL(fileURLWithPath: report.folderPath).lastPathComponent)")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    Button("Reveal") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: report.folderPath)])
                    }
                    .font(UXFont.captionEmphasis())
                    .foregroundColor(UXColors.ember)
                    .buttonStyle(.plain)
                    Button("Done") { utilities.qrBatchExportReport = nil }
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                        .buttonStyle(.plain)
                }
                .padding(.top, 4)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(report.failures.isEmpty
                    ? "Saved \(report.fileCount) files to the chosen folder. Reveal in Finder, or dismiss."
                    : "Saved \(report.fileCount) files, \(report.failures.count) failed. Reveal in Finder, or dismiss.")
            }

            // Export confirmation: the save used to be silent, so a success and
            // a failure looked the same.
            if let path = utilities.qrLastExportPath {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(UXStatus.active)
                    Text("Saved \(URL(fileURLWithPath: path).lastPathComponent)")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    Button("Reveal") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    }
                    .font(UXFont.captionEmphasis())
                    .foregroundColor(UXColors.ember)
                    .buttonStyle(.plain)
                    Button("Done") { utilities.qrLastExportPath = nil }
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                        .buttonStyle(.plain)
                }
                .padding(.top, 4)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Saved \(URL(fileURLWithPath: path).lastPathComponent). Reveal in Finder, or dismiss.")
            }

            if let error = utilities.qrError {
                paneErrorBanner(error) { utilities.qrError = nil }
                    .onChange(of: utilities.qrError) { newError in
                        // Failure path: composer stays open (success closes
                        // it) with the caret back in content for retry.
                        if newError != nil {
                            isQRContentFocused = true
                        }
                    }
            }
        }
    }

    private func createQRCodeInline() {
        let content = qrNewContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, !isGeneratingQR else { return }
        let title = qrNewTitle.trimmingCharacters(in: .whitespaces)
        isGeneratingQR = true
        utilities.addQRCodeWithGeneration(title: title, content: content) { success in
            DispatchQueue.main.async {
                isGeneratingQR = false
                if success {
                    qrNewTitle = ""
                    qrNewContent = ""
                    withAnimation(UXAnimation.snappy) { isQRComposerOpen = false }
                }
            }
        }
    }

    // MARK: - QR Scan (decode from image file)
    /// Drop/choose a PNG/JPEG containing QR code(s); Vision decodes offline.
    /// Results offer Copy + Create-code (reuses the generate pipeline).
    private var qrScanView: some View {
        paneComposerCard(title: "Scan a QR Code") {
            ZStack {
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .fill(qrScanDragOver ? UXColors.ember.opacity(0.12) : UXColors.surfaceOverlay)
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .strokeBorder(
                        qrScanDragOver ? UXColors.ember : UXColors.border,
                        style: StrokeStyle(lineWidth: qrScanDragOver ? 2 : 1, dash: [5, 4])
                    )
                VStack(spacing: 6) {
                    Image(systemName: qrScanDragOver ? "qrcode.viewfinder" : "photo.on.rectangle")
                        .font(UXFont.paneGlyph())
                        .foregroundColor(UXColors.textMuted)
                    Text(qrScanDragOver ? "Drop to scan" : "Drag & drop an image, or click to choose")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 84)
            .contentShape(Rectangle())
            .onDrop(of: [UTType.fileURL, UTType.image], isTargeted: $qrScanDragOver) { providers in
                handleQRScanDrop(providers)
                return true
            }
            .onTapGesture { showingQRScanPicker = true }
            .fileImporter(
                isPresented: $showingQRScanPicker,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    scanQRImageFile(url)
                }
            }

            if isScanningQR {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Scanning…")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                }
            }

            ForEach(scannedQRPayloads, id: \.self) { payload in
                VStack(alignment: .leading, spacing: 4) {
                    // S7: Wi-Fi QR payloads embed the PSK in cleartext
                    // (WIFI:T:WPA;S:…;P:secret;;). Mask the secret inline with
                    // a reveal toggle, shoulder-surfing a scanned code must
                    // not print the password on screen.
                    if WiFiQR.parse(payload) != nil {
                        WiFiPayloadRow(
                            payload: payload,
                            revealed: revealedWiFiPayloads.contains(payload),
                            onToggleReveal: {
                                if revealedWiFiPayloads.contains(payload) {
                                    revealedWiFiPayloads.remove(payload)
                                } else {
                                    revealedWiFiPayloads.insert(payload)
                                }
                            },
                            onCopy: { utilities.copyToClipboard(payload, addToHistory: false) },
                            onCreateCode: {
                                qrPaneTab = .generate
                                qrNewTitle = String(payload.prefix(12))
                                qrNewContent = payload
                                withAnimation(UXAnimation.snappy) { isQRComposerOpen = true }
                            }
                        )
                    } else {
                        Text(payload)
                            .font(UXFont.mono())
                            .foregroundColor(UXColors.textPrimary)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                        HStack(spacing: 12) {
                            Button("Copy") {
                                utilities.copyToClipboard(payload, addToHistory: false)
                            }
                            .font(UXFont.captionEmphasis())
                            .foregroundColor(UXColors.ember)
                            .buttonStyle(.plain)
                            Button("Create Code") {
                                qrPaneTab = .generate
                                qrNewTitle = String(payload.prefix(12))
                                qrNewContent = payload
                                withAnimation(UXAnimation.snappy) { isQRComposerOpen = true }
                            }
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.textSecondary)
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .fill(UXColors.surfaceOverlay)
                )
            }

            if let error = qrScanError {
                paneErrorBanner(error) { qrScanError = nil }
            }
        }
    }

    private func handleQRScanDrop(_ providers: [NSItemProvider]) {
        let typeIDs = [UTType.fileURL.identifier, UTType.image.identifier]
        for provider in providers {
            guard let typeID = typeIDs.first(where: { provider.hasItemConformingToTypeIdentifier($0) }) else { continue }
            provider.loadItem(forTypeIdentifier: typeID, options: nil) { item, _ in
                let url = item as? URL
                    ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                if let url {
                    DispatchQueue.main.async { self.scanQRImageFile(url) }
                }
            }
            // First matching file only (matches compressor single-intake
            // honesty: multi-drop states it; here one image = one scan).
            break
        }
    }

    private func scanQRImageFile(_ url: URL) {
        guard !isScanningQR else { return }
        guard let cg = Utilities.cgImageFromFile(url) else {
            qrScanError = "Couldn't read that image, try a PNG or JPEG."
            return
        }
        isScanningQR = true
        qrScanError = nil
        scannedQRPayloads = []
        Utilities.decodeQRCodes(in: cg) { payloads in
            isScanningQR = false
            if payloads.isEmpty {
                qrScanError = "No QR code found in that image."
            } else {
                scannedQRPayloads = payloads
            }
        }
    }

    private func qrCodeRow(_ code: QRCode) -> some View {
        HStack(spacing: 10) {
            if let image = SpotlightResult.qrThumbnail(for: code) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.none)
                    .frame(width: 34, height: 34)
                    .cornerRadius(UXRadius.xs)
            } else {
                Image(systemName: "qrcode")
                    .font(UXFont.title())
                    .foregroundColor(UXColors.textSecondary)
                    .frame(width: 34, height: 34)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(code.title)
                    .font(UXFont.body())
                    .foregroundColor(UXColors.textPrimary)
                    .lineLimit(1)
                Text(code.previewContent)
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer()
            RowGhostButton(symbol: "doc.on.doc", help: "Copy QR image") { utilities.copyQRCodeToClipboard(code) }
            RowGhostButton(symbol: "arrow.down.circle", help: "Save QR as PNG") { utilities.downloadQRCode(code) }
            RowGhostButton(symbol: "scribble.variable", help: "Save QR as SVG (vector)") { utilities.downloadQRCodeSVG(code) }
            RowGhostButton(symbol: "trash", help: "Delete QR code", danger: true) { utilities.deleteQRCode(code) }
        }
        .padding(.horizontal, 10)
        .frame(height: 50)
        .background(RoundedRectangle(cornerRadius: UXRadius.sm).fill(UXColors.surfaceElevated.opacity(0.4)))
    }

    // MARK: - File Compressor Detail View
    private var fileCompressorDetail: some View {
        VStack(spacing: 0) {
            paneHeader(title: "File Compressor",
                       countText: "\(utilities.compressedFiles.count) files",
                       isOpen: isFileComposerOpen,
                       openTitle: "Compress", closeTitle: "Hide") {
                withAnimation(UXAnimation.snappy) { isFileComposerOpen.toggle() }
            }

            if isFileComposerOpen {
                Picker("", selection: $compressMode) {
                    Text("Compress").tag(0)
                    Text("PDF Tools").tag(1)
                    Text("Archive").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 8)
                .accessibilityLabel("Compressor mode")
                if compressMode == 0 {
                    fileComposer
                    exifCard
                } else if compressMode == 1 {
                    pdfComposer
                } else {
                    archiveComposer
                }
            }

            if utilities.compressedFiles.isEmpty && !isFileComposerOpen {
                EmptyStateView(icon: "arrow.down.circle",
                               title: "No compressed files yet",
                               subtitle: "Shrink images and PDFs down to a fraction of their size",
                               actionLabel: "Compress Your First File") {
                    withAnimation(UXAnimation.snappy) { isFileComposerOpen = true }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if !utilities.compressedFiles.isEmpty {
                compressResultsBar
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 4) {
                        ForEach(utilities.compressedFiles) { file in
                            compressedFileRow(file)
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    /// Results bar: one folder chooser for the whole batch instead of one Save
    /// panel per row (audit FC4), with its own progress line and a stop.
    private var compressResultsBar: some View {
        HStack(spacing: UXSpacing.sm) {
            if let note = compressSaveNote {
                Text(note)
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
            }
            Spacer(minLength: 0)
            if compressSaveJob != nil {
                Button("Stop") { compressSaveJob?.cancel() }
                    .font(UXFont.captionEmphasis())
                    .foregroundColor(UXColors.ember)
                    .buttonStyle(.plain)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Stop saving files")
            } else {
                Button("Save All…") { saveAllCompressedFiles() }
                    .font(UXFont.captionEmphasis())
                    .foregroundColor(UXColors.ember)
                    .buttonStyle(.plain)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                    .help("Write every result into one folder you pick")
                    .accessibilityLabel("Save all compressed files to one folder")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    /// Folder chooser, then an off-main copy of every result. Never overwrites:
    /// a name already in the folder gets a number, so running it twice adds
    /// rather than clobbers.
    private func saveAllCompressedFiles() {
        guard compressSaveJob == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        panel.title = "Save All Compressed Files"
        panel.message = "Every result is written here. A name already in the folder gets a number instead of being replaced."
        UtilixPanelPresenter.present(panel) { response in
            guard response == .OK, let directory = panel.url else { return }
            let job = WorkCancellation()
            compressSaveJob = job
            compressSaveNote = "Saving…"
            DispatchQueue.global(qos: .userInitiated).async {
                let result = utilities.saveAllCompressedFiles(
                    to: directory,
                    progress: { name in
                        DispatchQueue.main.async {
                            // Identity-guarded: a finished save must not let a
                            // late progress hop overwrite the next one's line.
                            guard compressSaveJob === job else { return }
                            compressSaveNote = "Saving \(name)…"
                        }
                    },
                    isCancelled: { job.isCancelled })
                DispatchQueue.main.async {
                    guard compressSaveJob === job else { return }
                    compressSaveJob = nil
                    compressSaveNote = BatchStatus.deliveryNote(saved: result.saved,
                                                                failed: result.failed,
                                                                cancelled: job.isCancelled)
                    NSWorkspace.shared.activateFileViewerSelecting([directory])
                }
            }
        }
    }

    // MARK: - Batch Rename Detail View
    /// Live plan preview: every keystroke rebuilds the old → new list (pure,
    /// capped file count, so it stays instant). Apply stays disabled while
    /// any row is blocked, nothing half-renamed, ever.
    private var renamePlan: [RenameItem] {
        let rules = renameRuleDrafts.compactMap { $0.toRule() }
        guard !renameFiles.isEmpty, !rules.isEmpty else { return [] }
        return buildRenamePlan(files: renameFiles, rules: rules)
    }

    private var renameBlockedCount: Int {
        renamePlan.filter {
            if case .blocked = $0.status { return true }
            return false
        }.count
    }

    private var renameRuleSummary: String {
        renameRuleDrafts.compactMap { $0.toRule() == nil ? nil : $0.summary }
            .joined(separator: " → ")
    }

    private var batchRenameDetail: some View {
        VStack(spacing: 0) {
            paneHeader(title: "Batch Rename",
                       countText: renameFiles.isEmpty ? "No files" : "\(renameFiles.count) files",
                       isOpen: isRenameComposerOpen,
                       openTitle: "Rename", closeTitle: "Hide") {
                withAnimation(UXAnimation.snappy) { isRenameComposerOpen.toggle() }
            }

            if isRenameComposerOpen {
                renameComposer
            }

            if renameFiles.isEmpty && !isRenameComposerOpen {
                EmptyStateView(icon: "textformat.abc",
                               title: "No files staged",
                               subtitle: "Drop files or pick them, stack rules, preview every rename",
                               actionLabel: "Rename Your First Files") {
                    withAnimation(UXAnimation.snappy) { isRenameComposerOpen = true }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if !renamePlan.isEmpty {
                renamePlanBar
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 4) {
                        // Stable identity (oldURL, not offset): plan edits
                        // used to rebuild every preview row.
                        ForEach(Array(renamePlan.enumerated()), id: \.element.oldURL) { _, item in
                            renamePreviewRow(item)
                        }
                    }
                    .padding(8)
                }
            }

            // Persistent undo: the 5s banner covers the latest batch, this
            // menu reaches the whole reverse log (survives relaunch).
            if !utilities.renameBatches.isEmpty {
                Menu {
                    ForEach(utilities.renameBatches.prefix(10), id: \.id) { batch in
                        Button("Undo: \(batch.ruleSummary) (\(batch.pairs.count) files)") {
                            utilities.undoRenameBatch(batch)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.uturn.backward")
                        Text("Undo (\(utilities.renameBatches.count))")
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(UXColors.surfaceElevated))
                }
                .menuStyle(.borderlessButton)
                .padding(.bottom, 8)
                .help("Undo any logged rename batch, newest first")
                .accessibilityLabel("\(utilities.renameBatches.count) rename batches can be undone")
            }
        }
    }

    /// Plan header: what the preview below is about to do, plus the way to run
    /// it while the composer is collapsed. Hiding the composer used to leave the
    /// preview on screen with its only Apply control hidden inside the composer
    /// card, so a fully built plan had no reachable action and no visible
    /// blocked count. Exactly one primary button per surface: the bar's copy
    /// only exists while the composer (and its own Apply) is closed.
    private var renamePlanBar: some View {
        HStack(spacing: 8) {
            PaneSectionLabel("Plan (\(renamePlan.count))", rule: false)
            if renameBlockedCount > 0 {
                Text("\(renameBlockedCount) blocked")
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.accentDanger)
            }
            Spacer(minLength: 0)
            if !isRenameComposerOpen {
                Button {
                    withAnimation(UXAnimation.snappy) { isRenameComposerOpen = true }
                } label: {
                    Text("Show rules")
                }
                .font(UXFont.captionEmphasis())
                .foregroundColor(UXColors.ember)
                .buttonStyle(.plain)
                .frame(minHeight: 24)
                .contentShape(Rectangle())
                .help("Open the files and rules card")
                Button {
                    renameConfirming = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                        Text("Rename \(renamePlan.count)")
                    }
                    .font(UXFont.captionEmphasis())
                }
                .buttonStyle(UXPrimaryButtonStyle())
                .disabled(renameBlockedCount > 0)
                .help(renameBlockedCount > 0
                      ? "Fix the \(renameBlockedCount) blocked row(s) first"
                      : "Rename every file in the preview")
                .accessibilityLabel("Rename \(renamePlan.count) files")
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
    }

    private func renamePreviewRow(_ item: RenameItem) -> some View {
        let tint: Color
        let statusText: String?
        switch item.status {
        case .ok:
            tint = UXColors.textPrimary
            // Date fallback transparency: EXIF vs file date matters for
            // archival naming, surface the source when a date rule ran.
            if let source = item.dateSource {
                statusText = source == .exif ? nil : "Using file date (no EXIF)"
            } else {
                statusText = nil
            }
        case .warning(let reason):
            tint = UXColors.accentWarning
            statusText = reason
        case .blocked(let reason):
            tint = UXColors.accentDanger
            statusText = reason
        }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(item.oldURL.lastPathComponent)
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "arrow.right")
                    .font(UXFont.microLabel())
                    .foregroundColor(UXColors.textMuted)
                Text(item.newName)
                    .font(UXFont.captionEmphasis())
                    .foregroundColor(tint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let statusText {
                Text(statusText)
                    .font(UXFont.micro())
                    .foregroundColor(tint)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: UXRadius.sm).fill(UXColors.surfaceElevated.opacity(0.4)))
    }

    // MARK: - Inline Batch Rename Composer
    private var renameComposer: some View {
        paneComposerCard(title: "Files & Rules") {
            // Dropwell + picker (multi-select, capped).
            ZStack {
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .fill(UXColors.surfaceOverlay)
                    .overlay(
                        RoundedRectangle(cornerRadius: UXRadius.md)
                            .strokeBorder(renameDragOver ? UXColors.ember : UXColors.border,
                                          lineWidth: renameDragOver ? 2 : 1)
                    )
                    .frame(height: 64)
                if renameFiles.isEmpty {
                    VStack(spacing: 2) {
                        Text("Drop files here or")
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.textSecondary)
                        Button("Choose Files…") { showingRenamePicker = true }
                            .font(UXFont.captionEmphasis())
                            .foregroundColor(UXColors.ember)
                            .buttonStyle(.plain)
                    }
                } else {
                    HStack {
                        Text("\(renameFiles.count) files staged")
                            .font(UXFont.captionEmphasis())
                            .foregroundColor(UXColors.textPrimary)
                        Spacer()
                        Button("Add…") { showingRenamePicker = true }
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.ember)
                            .buttonStyle(.plain)
                        Button("Clear") { renameFiles = [] }
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.textSecondary)
                            .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if renameFiles.isEmpty { showingRenamePicker = true }
            }
            .onDrop(of: [UTType.fileURL], isTargeted: $renameDragOver) { providers in
                _ = handleRenameDrop(providers)
                return true
            }
            .fileImporter(isPresented: $showingRenamePicker,
                          allowedContentTypes: [.item],
                          allowsMultipleSelection: true) { result in
                if case .success(let urls) = result {
                    addRenameFiles(urls)
                }
            }

            // Staged files, one row each with its own remove (audit BR2), and
            // present BEFORE a rule exists so the set can be checked while it is
            // still being assembled (audit BR3). The archive composer in this
            // same card already had exactly this list, so the two file surfaces
            // now match.
            if !renameFiles.isEmpty {
                VStack(spacing: 2) {
                    ForEach(Array(renameFiles.enumerated()), id: \.element) { _, url in
                        HStack(spacing: 6) {
                            Image(systemName: "doc")
                                .font(UXFont.caption())
                                .foregroundColor(.secondary)
                                .frame(width: 16)
                            Text(url.lastPathComponent)
                                .font(UXFont.caption())
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                            Button {
                                renameFiles.removeAll { $0 == url }
                            } label: {
                                Image(systemName: "xmark.circle")
                                    .font(UXFont.caption())
                                    .foregroundColor(.secondary)
                                    .frame(width: 24, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(renameApplying)
                            .accessibilityLabel("Remove \(url.lastPathComponent) from this batch")
                        }
                        .padding(.horizontal, 2)
                    }
                }
                .frame(maxHeight: 132, alignment: .top)
                .clipped()
            }

            // Rule stack.
            ForEach($renameRuleDrafts) { $draft in
                renameRuleRow($draft) {
                    if renameRuleDrafts.count > 1 {
                        renameRuleDrafts.removeAll { $0.id == draft.id }
                    }
                }
            }
            Button(action: {
                renameRuleDrafts.append(RenameRuleDraft(kind: .replace))
            }) {
                HStack(spacing: 4) {
                    Image(systemName: "plus.circle")
                    Text("Add Rule")
                }
                .font(UXFont.captionEmphasis())
                .foregroundColor(UXColors.ember)
            }
            .buttonStyle(.plain)

            // Apply. While a batch runs the same control is the stop, and the
            // leading line names the position: a 400-file apply used to be a
            // spinner with no count and no exit (audit BR4).
            HStack {
                Text(renameStatusLine)
                    .font(UXFont.micro())
                    .foregroundColor(renameBlockedCount > 0 && !renameApplying
                                     ? UXColors.accentDanger : UXColors.textMuted)
                Spacer()
                Button(action: { renameApplying ? renameCancel?.cancel() : (renameConfirming = true) }) {
                    HStack(spacing: 5) {
                        if renameApplying {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "checkmark.circle.fill")
                        }
                        Text(renameApplying
                             ? BatchStatus.primaryTitle(isBusy: true,
                                                        done: renameBatchDone,
                                                        total: renameBatchTotal,
                                                        queued: 0,
                                                        verb: .rename)
                             : "Rename \(renamePlan.count) Files")
                    }
                    .font(UXFont.captionEmphasis())
                }
                .buttonStyle(UXPrimaryButtonStyle())
                .disabled(!renameApplying
                          && (renamePlan.isEmpty || renameBlockedCount > 0))
                .help(renameApplying ? "Stops after the file being renamed now" : "")
                .accessibilityLabel(renameApplying ? "Stop renaming" : "Rename files")
            }

            if let note = renameBatchNote {
                Text(note)
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textTertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let error = utilities.renameError {
                paneErrorBanner(error) { utilities.renameError = nil }
            }
        }
        .confirmationDialog(
            "Rename \(renamePlan.count) files?",
            isPresented: $renameConfirming,
            titleVisibility: .visible
        ) {
            Button("Rename \(renamePlan.count) Files", role: .destructive) {
                applyRenamePlan()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(renameRuleSummary.isEmpty ? "Preview every row above first." : renameRuleSummary)
        }
    }

    private func renameRuleRow(_ draft: Binding<RenameRuleDraft>,
                               onDelete: @escaping () -> Void) -> some View {
        let kind = draft.wrappedValue.kind
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("", selection: draft.kind) {
                    ForEach(RenameRuleKind.allCases) { k in
                        Text(k.title).tag(k)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: 150)
                Spacer()
                Button(action: onDelete) {
                    Image(systemName: "xmark.circle")
                        .foregroundColor(UXColors.textTertiary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove rule")
                .accessibilityLabel("Remove rename rule")
            }
            switch kind {
            case .replace:
                HStack(spacing: 6) {
                    TextField("Find", text: draft.text1)
                        .textFieldStyle(.plain)
                        .paneField()
                    Toggle("Regex", isOn: draft.isRegex)
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textSecondary)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                    TextField("Replace", text: draft.text2)
                        .textFieldStyle(.plain)
                        .paneField()
                }
            case .prefix, .suffix:
                TextField(kind == .prefix ? "Prefix" : "Suffix", text: draft.text1)
                    .textFieldStyle(.plain)
                    .paneField()
            case .counter:
                HStack(spacing: 6) {
                    TextField("Separator", text: draft.text1)
                        .textFieldStyle(.plain)
                        .paneField()
                        .frame(maxWidth: 90)
                    Stepper("Start: \(draft.wrappedValue.number1)",
                            value: draft.number1, in: 0...9999)
                        .font(UXFont.micro())
                    Stepper("Pad: \(draft.wrappedValue.number2)",
                            value: draft.number2, in: 1...6)
                        .font(UXFont.micro())
                }
            case .exifDate:
                TextField("Format (yyyy-MM-dd)", text: draft.text1)
                    .textFieldStyle(.plain)
                    .paneField()
            case .template:
                VStack(alignment: .leading, spacing: 4) {
                    TextField("IMG_{exif:yyyyMMdd}_{counter:1:03}", text: draft.text1)
                        .textFieldStyle(.plain)
                        .paneField()
                    Text("{orig} {ext} {counter:1:03} {date} {exif} {upper:} {lower:}")
                        .font(UXFont.shortcut())
                        .foregroundColor(UXColors.textMuted)
                }
            case .upper, .lower, .trim:
                EmptyView()
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: UXRadius.sm).fill(UXColors.surfaceElevated.opacity(0.5)))
    }

    private func addRenameFiles(_ urls: [URL]) {
        // A new staging pass replaces the last batch's outcome line.
        renameBatchNote = nil
        var staged = renameFiles
        for url in urls where !staged.contains(url) {
            staged.append(url)
        }
        if staged.count > Self.maxRenameFiles {
            staged = Array(staged.prefix(Self.maxRenameFiles))
            utilities.renameError = "Capped at \(Self.maxRenameFiles) files, drop the rest in a second batch."
        }
        renameFiles = staged
    }

    private func handleRenameDrop(_ providers: [NSItemProvider]) -> Bool {
        var collected: [URL] = []
        let group = DispatchGroup()
        for provider in providers {
            guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { continue }
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let url = item as? URL {
                    collected.append(url)
                } else if let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) {
                    collected.append(url)
                }
            }
        }
        group.notify(queue: .main) {
            addRenameFiles(collected)
        }
        return true
    }

    /// The line beside the primary: a running batch's position, else the plan's
    /// readiness. Pure wording, computed here from state the pane already has.
    private var renameStatusLine: String {
        if renameApplying {
            return renameBatchTotal > 1
                ? "Renaming \(min(renameBatchDone + 1, renameBatchTotal)) of \(renameBatchTotal)"
                : "Renaming…"
        }
        if renamePlan.isEmpty {
            return renameFiles.isEmpty
                ? "Stage files to begin"
                : "\(renameFiles.count) staged, add a rule to preview"
        }
        if renameBlockedCount > 0 { return "\(renameBlockedCount) blocked, fix or remove them" }
        return "\(renamePlan.count) ready"
    }

    private func applyRenamePlan() {
        let plan = renamePlan
        let summary = renameRuleSummary
        guard !plan.isEmpty, !renameApplying else { return }
        renameApplying = true
        renameBatchTotal = plan.count
        renameBatchDone = 0
        renameCancel = WorkCancellation()
        renameBatchNote = nil
        utilities.renameError = nil
        let job = renameCancel
        utilities.applyRenameBatch(
            plan: plan,
            ruleSummary: summary,
            progress: { done, _ in
                DispatchQueue.main.async {
                    guard renameCancel === job else { return }
                    renameBatchDone = done
                }
            },
            isCancelled: { job?.isCancelled ?? false }
        ) { [self] outcome in
            renameApplying = false
            renameCancel = nil
            let total = renameBatchTotal
            renameBatchTotal = 0
            renameBatchDone = 0
            // Whatever moved is gone from disk; keep everything else staged.
            // On a stop that is the whole unprocessed remainder, which is
            // exactly what the user wants to resume with (audit BR4).
            renameFiles.removeAll { !FileManager.default.fileExists(atPath: $0.path) }
            if outcome.cancelled {
                renameBatchNote = BatchStatus.stopNote(done: outcome.applied,
                                                       total: total,
                                                       stillStaged: renameFiles.count,
                                                       verb: .rename)
            } else if let note = BatchStatus.doneNote(completed: outcome.applied,
                                                      verb: .rename) {
                renameBatchNote = note
            }
            if !outcome.errors.isEmpty {
                utilities.renameError = outcome.errors.prefix(3).joined(separator: "\n")
                    + (outcome.errors.count > 3 ? "\n…plus \(outcome.errors.count - 3) more" : "")
            }
        }
    }

    // MARK: - Inline File Compressor

    /// Applies a preset through the same keys the sliders persist (one
    /// write path, no drift). Unavailable writers are skipped, never
    /// forced (the format row explains).
    private static func applyCompressPreset(_ id: String, quality: Binding<Double>,
                                            format: Binding<ImageTargetFormat>,
                                            edge: Binding<Int>, stripEXIF: Binding<Bool>) {
        guard id != "custom",
              let preset = CompressPreset.builtIn.first(where: { $0.id == id }) else { return }
        quality.wrappedValue = Double(preset.quality)
        UserDefaults.standard.set(preset.quality, forKey: "utilix_compress_quality")
        if let next = ImageTargetFormat(rawValue: preset.format), ImageTargetFormat.writeAvailable(next) {
            format.wrappedValue = next
            UserDefaults.standard.set(next.rawValue, forKey: "utilix_compress_format")
        }
        edge.wrappedValue = preset.maxLongEdge ?? 0
        UserDefaults.standard.set(preset.maxLongEdge ?? 0, forKey: "utilix_compress_edge")
        stripEXIF.wrappedValue = preset.stripEXIF
        UserDefaults.standard.set(preset.stripEXIF, forKey: "utilix_compress_stripexif")
    }

    private var fileComposer: some View {
        paneComposerCard(title: "Compress images or PDFs") {
            ZStack {
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .fill(compressDragOver ? UXColors.ember.opacity(0.12) : UXColors.surfaceOverlay)
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .strokeBorder(
                        compressDragOver ? UXColors.ember : UXColors.border,
                        style: StrokeStyle(lineWidth: compressDragOver ? 2 : 1, dash: [5, 4])
                    )
                VStack(spacing: 6) {
                    Image(systemName: !compressQueue.isEmpty
                          ? "doc.fill"
                          : (compressDragOver ? "arrow.down.circle.fill" : "arrow.down.circle"))
                        .font(UXFont.paneGlyph())
                        .foregroundColor(!compressQueue.isEmpty ? UXColors.ember : UXColors.textMuted)
                    if compressQueue.isEmpty {
                        Text(compressDragOver ? "Drop to compress" : "Drag & drop files, or click to choose")
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.textSecondary)
                    } else if compressQueue.count == 1, let file = compressQueue.first {
                        Text(file.lastPathComponent)
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.textPrimary)
                            .lineLimit(1)
                    } else {
                        Text("\(compressQueue.count) files staged")
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.textPrimary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 84)
            .contentShape(Rectangle())
            .onDrop(of: [UTType.fileURL, UTType.image, UTType.pdf], isTargeted: $compressDragOver) { providers in
                handleCompressDrop(providers)
                return true
            }
            .onTapGesture {
                if !compressQueue.isEmpty {
                    compressQueue = []
                } else {
                    showingFilePicker = true
                }
            }

            // PDFs rasterize with quality only, format/size/EXIF don't apply.
            let queueHasPDF = compressQueue.contains { $0.pathExtension.lowercased() == "pdf" }
            let queueAllPDF = !compressQueue.isEmpty && compressQueue.allSatisfy { $0.pathExtension.lowercased() == "pdf" }
            HStack(spacing: 8) {
                if compressFormat == .png || compressFormat == .tiff {
                    // Honest disabled: PNG/TIFF ignore quality (ImageConvert.encode).
                    Text("Lossless format, quality ignored")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                } else {
                    Text("Quality: \(Int(compressQuality))%")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                    Slider(value: $compressQuality, in: 10...100, step: 5)
                        .tint(UXColors.ember)
                        .onChange(of: compressQuality) { UserDefaults.standard.set($0, forKey: "utilix_compress_quality") }
                }
            }

            HStack(spacing: 8) {
                Picker("Preset", selection: Binding(
                    get: {
                        CompressorEngine.matchPreset(quality: Int(compressQuality),
                                                     format: compressFormat.rawValue,
                                                     maxLongEdge: compressMaxEdge == 0 ? nil : compressMaxEdge,
                                                     stripEXIF: compressStripEXIF)
                    },
                    set: { Self.applyCompressPreset($0, quality: $compressQuality, format: $compressFormat,
                                                    edge: $compressMaxEdge, stripEXIF: $compressStripEXIF) }
                )) {
                    Text("Custom").tag("custom")
                    ForEach(CompressPreset.builtIn) { preset in
                        Text(preset.name).tag(preset.id)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: 130)
                .accessibilityLabel("Compression preset")
                .help("Preset quality, format, size, and EXIF in one tap; hand-tuning shows Custom")
                Picker("Format", selection: $compressFormat) {
                    // Writers depend on hardware/OS (VMs may lack HEIC/WebP):
                    // list only what this Mac can actually write.
                    ForEach(ImageTargetFormat.allCases.filter(ImageTargetFormat.writeAvailable)) { format in
                        Text(format.title).tag(format)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: 110)
                .disabled(isCompressingFile || queueAllPDF)
                .help(queueAllPDF ? "PDFs keep their format (quality only)" : "Output format (unavailable writers are hidden)")
                .onChange(of: compressFormat) { UserDefaults.standard.set($0.rawValue, forKey: "utilix_compress_format") }

                Picker("Size", selection: $compressMaxEdge) {
                    Text("Original").tag(0)
                    Text("4096 px").tag(4096)
                    Text("2048 px").tag(2048)
                    Text("1024 px").tag(1024)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: 110)
                .disabled(isCompressingFile || queueAllPDF)
                .help(queueAllPDF ? "PDFs keep their size (quality only)" : "Long-edge cap (aspect kept)")
                .onChange(of: compressMaxEdge) { UserDefaults.standard.set($0, forKey: "utilix_compress_edge") }

                Toggle("Strip EXIF", isOn: $compressStripEXIF)
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textSecondary)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .disabled(isCompressingFile || queueAllPDF)
                    .help(queueAllPDF ? "PDFs ignore EXIF stripping" : "Remove location and camera info")
                    .onChange(of: compressStripEXIF) { UserDefaults.standard.set($0, forKey: "utilix_compress_stripexif") }
            }
            if queueHasPDF && !queueAllPDF {
                Text("PDFs in the queue use quality only (format/size ignored)")
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textSecondary)
            }

            // One primary, and while a batch runs it IS the stop control: a
            // disabled spinner left a long queue with no exit (audit FC3).
            Button(action: isCompressingFile ? cancelCompressBatch : compressSelectedFile) {
                HStack(spacing: 5) {
                    if isCompressingFile {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: !compressQueue.isEmpty ? "arrow.down.circle" : "folder")
                    }
                    Text(compressPrimaryTitle)
                }
                .font(UXFont.captionEmphasis())
            }
            .buttonStyle(UXPrimaryButtonStyle())
            .help(isCompressingFile ? "Stops after the file being compressed now" : "")
            .accessibilityLabel(isCompressingFile ? "Stop compressing" : compressPrimaryTitle)

            // Batch outcome: its own line, never the error banner, because
            // stopping is not a failure.
            if let note = compressBatchNote {
                Text(note)
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textTertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let error = utilities.compressError {
                paneErrorBanner(error) { utilities.compressError = nil }
            }
        }
        .fileImporter(
            isPresented: $showingFilePicker,
            allowedContentTypes: [.image, .pdf],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                // Multi-pick (was single): keep supported, cap by history room.
                let supported = urls.filter { utilities.isFileTypeSupported($0) }
                if supported.count < urls.count {
                    utilities.compressError = "Only images and PDFs can be compressed."
                }
                appendCompressQueue(supported)
            }
        }
    }

    /// Appends staged files, capped by history room (5). Overflow surfaces an
    /// honest error instead of silently dropping (the old first-only drop).
    /// Appends staged PDF/image files, capped at 10 (merge order = list
    /// order; overflow surfaces honestly instead of silently dropping).
    private func appendPDFStaged(_ urls: [URL]) {
        let fresh = urls.filter { !pdfStaged.contains($0) }
        if pdfStaged.count + fresh.count > 10 {
            pdfError = "Staged \(10 - pdfStaged.count) of \(fresh.count), 10 max."
        }
        pdfStaged.append(contentsOf: fresh.prefix(max(0, 10 - pdfStaged.count)))
        refreshPDFPages()
    }

    /// Recomputes the page list when staging changes (single-PDF reorder).
    /// Failures clear the list (the op explains when run, never here).
    private func refreshPDFPages() {
        pdfPageOrder = []
        pdfPageCount = 0
        guard pdfStaged.count == 1,
              pdfStaged[0].pathExtension.lowercased() == "pdf",
              let doc = try? PDFEngine.open(pdfStaged[0]) else { return }
        pdfPageCount = doc.pageCount
        pdfPageOrder = Array(0..<doc.pageCount)
    }

    private var pdfComposer: some View {
        let pdfs = pdfStaged.filter { $0.pathExtension.lowercased() == "pdf" }
        let images = pdfStaged.filter { $0.pathExtension.lowercased() != "pdf" }
        return paneComposerCard(title: "Merge, rotate, split PDFs") {
            ZStack {
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .fill(pdfDragOver ? UXColors.ember.opacity(0.12) : UXColors.surfaceOverlay)
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .strokeBorder(
                        pdfDragOver ? UXColors.ember : UXColors.border,
                        style: StrokeStyle(lineWidth: pdfDragOver ? 2 : 1, dash: [5, 4])
                    )
                VStack(spacing: 6) {
                    Image(systemName: !pdfStaged.isEmpty
                          ? "doc.fill"
                          : (pdfDragOver ? "arrow.down.circle.fill" : "arrow.down.circle"))
                        .font(UXFont.paneGlyph())
                        .foregroundColor(!pdfStaged.isEmpty ? UXColors.ember : UXColors.textMuted)
                    Text(pdfStaged.isEmpty
                         ? (pdfDragOver ? "Drop to stage" : "Drag & drop PDFs or images, or click to choose")
                         : "\(pdfStaged.count) file\(pdfStaged.count == 1 ? "" : "s") staged")
                        .font(UXFont.caption())
                        .foregroundColor(!pdfStaged.isEmpty ? UXColors.textPrimary : UXColors.textSecondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 84)
            .contentShape(Rectangle())
            .onDrop(of: [UTType.fileURL, UTType.image, UTType.pdf], isTargeted: $pdfDragOver) { providers in
                handlePDFDrop(providers)
                return true
            }
            .onTapGesture {
                if !pdfStaged.isEmpty {
                    pdfStaged = []
                    refreshPDFPages()
                } else {
                    showingPDFPicker = true
                }
            }

            // Staged list: order = merge order (up/down), per-file delete.
            if !pdfStaged.isEmpty {
                VStack(spacing: 2) {
                    ForEach(Array(pdfStaged.enumerated()), id: \.element) { index, url in
                        HStack(spacing: 6) {
                            Image(systemName: url.pathExtension.lowercased() == "pdf" ? "doc.richtext" : "photo")
                                .font(UXFont.caption())
                                .foregroundColor(.secondary)
                                .frame(width: 16)
                            Text(url.lastPathComponent)
                                .font(UXFont.caption())
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                guard index > 0 else { return }
                                pdfStaged.swapAt(index, index - 1)
                            } label: {
                                Image(systemName: "chevron.up")
                                    .font(UXFont.microLabel())
                                    .foregroundColor(index > 0 ? .secondary : .clear)
                                    .frame(width: 24, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(index == 0)
                            .accessibilityLabel("Move \(url.lastPathComponent) up")
                            Button {
                                guard index < pdfStaged.count - 1 else { return }
                                pdfStaged.swapAt(index, index + 1)
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(UXFont.microLabel())
                                    .foregroundColor(index < pdfStaged.count - 1 ? .secondary : .clear)
                                    .frame(width: 24, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(index == pdfStaged.count - 1)
                            .accessibilityLabel("Move \(url.lastPathComponent) down")
                            Button {
                                pdfStaged.removeAll { $0 == url }
                                refreshPDFPages()
                            } label: {
                                Image(systemName: "xmark.circle")
                                    .font(UXFont.caption())
                                    .foregroundColor(.secondary)
                                    .frame(width: 24, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(url.lastPathComponent)")
                        }
                    }
                }
            }

            // Page reorder grid (single staged PDF): thumbnails drag to
            // reorder, backed by the same [Int] order model the engine
            // validates (capped at 100 pages so giant docs stay instant).
            if pdfStaged.count == 1, !pdfPageOrder.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Page order (drag to reorder)")
                        .font(UXFont.caption())
                        .foregroundColor(.secondary)
                    if let doc = try? PDFEngine.open(pdfStaged[0]) {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                            ForEach(Array(pdfPageOrder.prefix(100).enumerated()), id: \.offset) { position, page in
                                pdfThumbCell(doc: doc, page: page, position: position)
                            }
                        }
                        if pdfPageOrder.count > 100 {
                            Text("Showing first 100 of \(pdfPageOrder.count) pages.")
                                .font(UXFont.micro())
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }

            // Split ranges (single PDF only).
            if pdfStaged.count == 1, pdfStaged[0].pathExtension.lowercased() == "pdf" {
                TextField("Pages, e.g. 1-3,5", text: $pdfSplitRanges)
                    .textFieldStyle(.roundedBorder)
                    .font(UXFont.caption())
                    .accessibilityLabel("Pages to extract")
            }

            // Ops. Honest disabled states name the requirement (a button
            // that silently no-ops must read disabled — repo rule).
            PopoverFlowLayout(horizontalSpacing: UXSpacing.sm, verticalSpacing: UXSpacing.xs) {
                Button(action: { runPDFOp(.merge) }) {
                    HStack(spacing: 5) {
                        if pdfWorking {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "doc.on.doc")
                        }
                        Text("Merge")
                    }
                    .font(UXFont.captionEmphasis())
                }
                .buttonStyle(UXPrimaryButtonStyle())
                .disabled(pdfWorking || pdfs.count < 2)
                .help(pdfs.count < 2 ? "Stage at least two PDFs" : "Merge in list order")
                Button("Rotate 90°") { runPDFOp(.rotate) }
                    .buttonStyle(UXSecondaryButtonStyle())
                    .disabled(pdfWorking || pdfs.isEmpty)
                    .help(pdfs.isEmpty ? "Stage a PDF first" : "Rotate every staged PDF 90° clockwise")
                Button("Images → PDF") { runPDFOp(.images) }
                    .buttonStyle(UXSecondaryButtonStyle())
                    .disabled(pdfWorking || images.isEmpty)
                    .help(images.isEmpty ? "Stage images first" : "One image per page, in list order")
                Button("Split") { runPDFOp(.split) }
                    .buttonStyle(UXSecondaryButtonStyle())
                    .disabled(pdfWorking || pdfs.count != 1
                              || pdfSplitRanges.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help(pdfs.count != 1 ? "Stage exactly one PDF" : "Extract the pages above")
                Button("Save Order") { runPDFOp(.reorder) }
                    .buttonStyle(UXSecondaryButtonStyle())
                    .disabled(pdfWorking || pdfPageOrder.isEmpty
                              || pdfPageOrder == Array(0..<pdfPageCount))
                    .help("Save the page order above as a new PDF")
            }

            if let error = pdfError {
                paneErrorBanner(error) { pdfError = nil }
            }
        }
        .fileImporter(
            isPresented: $showingPDFPicker,
            allowedContentTypes: [.image, .pdf],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                appendPDFStaged(urls)
            }
        }
    }

    private enum PDFOp { case merge, rotate, images, split, reorder }

    /// One reorder cell (split out: the inline grid expression timed out
    /// the type checker). Blank when the page won't thumb (never a hole).
    private func pdfThumbCell(doc: PDFDocument, page: Int, position: Int) -> some View {
        Group {
            if let thumb = doc.page(at: page)?.thumbnail(of: CGSize(width: 120, height: 160), for: .mediaBox) {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 60, height: 80)
                    .cornerRadius(UXRadius.sm)
                    .overlay(
                        RoundedRectangle(cornerRadius: UXRadius.sm)
                            .strokeBorder(UXColors.border, lineWidth: 1)
                    )
                    .overlay(alignment: .bottom) {
                        Text("\(page + 1)")
                            .font(UXFont.microLabel())
                            .foregroundColor(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.black.opacity(0.6)))
                            .padding(.bottom, 3)
                    }
                    .contentShape(Rectangle())
                    .onDrag {
                        NSItemProvider(object: "\(position)" as NSString)
                    }
                    .onDrop(of: [.text], delegate: PDFPageDropDelegate(
                        position: position,
                        order: $pdfPageOrder))
                    .accessibilityLabel("Page \(page + 1), drag to reorder")
            }
        }
    }

    /// Grid drag-reorder: drops carry the source position as text; the
    /// order array moves (engine revalidates the full permutation at save).
    private struct PDFPageDropDelegate: DropDelegate {
        let position: Int
        @Binding var order: [Int]

        func validateDrop(info: DropInfo) -> Bool {
            info.hasItemsConforming(to: [.text])
        }

        func performDrop(info: DropInfo) -> Bool {
            guard let provider = info.itemProviders(for: [.text]).first else { return false }
            _ = provider.loadObject(ofClass: NSString.self) { item, _ in
                guard let str = (item as? NSString) as String?, let from = Int(str) else { return }
                DispatchQueue.main.async {
                    guard order.indices.contains(from), order.indices.contains(position),
                          from != position else { return }
                    let page = order.remove(at: from)
                    order.insert(page, at: position)
                }
            }
            // loadObject is async; report synchronously (the move lands on
            // main right after — same-frame for local drags).
            return true
        }
    }

    private func handlePDFDrop(_ providers: [NSItemProvider]) {
        let typeIDs = [UTType.fileURL.identifier, UTType.image.identifier, UTType.pdf.identifier]
        let group = DispatchGroup()
        var urls: [URL] = []
        for provider in providers {
            guard let typeID = typeIDs.first(where: { provider.hasItemConformingToTypeIdentifier($0) }) else { continue }
            group.enter()
            provider.loadItem(forTypeIdentifier: typeID, options: nil) { item, _ in
                defer { group.leave() }
                if let url = item as? URL {
                    urls.append(url)
                } else if let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
                    urls.append(url)
                }
            }
        }
        group.notify(queue: .main) {
            appendPDFStaged(urls)
        }
    }

    /// Builds the op off-main (PDF renders block), saves via panel on main.
    private func runPDFOp(_ op: PDFOp) {
        guard !pdfWorking else { return }
        pdfWorking = true
        pdfError = nil
        let staged = pdfStaged
        let ranges = pdfSplitRanges
        let order = pdfPageOrder
        DispatchQueue.global(qos: .userInitiated).async {
            var built: (doc: PDFDocument, stem: String, near: URL)? = nil
            var failure: String? = nil
            do {
                switch op {
                case .merge:
                    let pdfsOnly = staged.filter { $0.pathExtension.lowercased() == "pdf" }
                    let doc = try PDFEngine.merge(urls: pdfsOnly)
                    built = (doc, "merged", pdfsOnly[0])
                case .rotate:
                    // Every staged PDF rotates; each gets its own save
                    // panel in sequence on main (one panel can't name N
                    // files). Built off-main first, panels drain after.
                    let pdfsOnly = staged.filter { $0.pathExtension.lowercased() == "pdf" }
                    guard !pdfsOnly.isEmpty else {
                        failure = "Stage a PDF first"
                        break
                    }
                    var rotated: [(doc: PDFDocument, near: URL)] = []
                    for url in pdfsOnly {
                        rotated.append((try PDFEngine.rotate(url: url, degrees: 90), url))
                    }
                    DispatchQueue.main.async { [rotated] in
                        self.pdfWorking = false
                        self.saveRotatedNext(rotated)
                        return
                    }
                    return
                case .images:
                    let imagesOnly = staged.filter { $0.pathExtension.lowercased() != "pdf" }
                    let doc = try PDFEngine.imagesToPDF(urls: imagesOnly)
                    built = (doc, "combined", imagesOnly[0])
                case .split:
                    guard staged.count == 1 else {
                        failure = "Stage exactly one PDF"
                        break
                    }
                    let doc = try PDFEngine.split(url: staged[0], ranges: ranges)
                    let clean = ranges.filter { $0.isNumber || $0 == "-" || $0 == "," }
                    built = (doc, "p\(clean)", staged[0])
                case .reorder:
                    guard staged.count == 1 else {
                        failure = "Stage exactly one PDF"
                        break
                    }
                    let doc = try PDFEngine.reorder(url: staged[0], order: order)
                    built = (doc, "reordered", staged[0])
                }
            } catch {
                failure = (error as? LocalizedError)?.errorDescription ?? "Couldn't build the PDF"
            }
            DispatchQueue.main.async { [built, failure] in
                // Rotate drains its own panels above (both nil here): skip.
                guard built != nil || failure != nil else { return }
                self.pdfWorking = false
                if let built {
                    self.savePDFDocument(built.doc, stem: built.stem, near: built.near)
                } else {
                    self.pdfError = failure ?? "Couldn't build the PDF"
                }
            }
        }
    }

    /// Rotate drain: one save panel per rotated file, in stage order.
    /// Cancelling a panel stops the sequence (no surprise files).
    private func saveRotatedNext(_ remaining: [(doc: PDFDocument, near: URL)]) {
        guard let first = remaining.first else {
            AppNotifications.send(title: "PDFs rotated",
                                  body: "Saved beside their sources.",
                                  sound: false)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.directoryURL = first.near.deletingLastPathComponent()
        panel.nameFieldStringValue = PDFEngine.uniqueOutputURL(near: first.near, stem: "rotated").lastPathComponent
        // Sheet on the palette (UtilixPanelPresenter): the palette sits at
        // .popUpMenu, so an app-modal save panel rendered behind it.
        UtilixPanelPresenter.present(panel) { response in
            if response == .OK, let url = panel.url {
                do {
                    try PDFEngine.write(first.doc, to: url)
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } catch let error as DevToolsError {
                    self.pdfError = error.errorDescription ?? "Couldn't save"
                    return
                } catch {
                    self.pdfError = "Couldn't save"
                    return
                }
            } else {
                return // cancelled: stop, don't pester with the rest
            }
            self.saveRotatedNext(Array(remaining.dropFirst()))
        }
    }

    /// Save panel defaulting beside the source (never overwrites: engine
    /// mints a unique sibling name). Reveal on save, notify the tally.
    private func savePDFDocument(_ doc: PDFDocument, stem: String, near: URL) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.directoryURL = near.deletingLastPathComponent()
        panel.nameFieldStringValue = PDFEngine.uniqueOutputURL(near: near, stem: stem).lastPathComponent
        // Sheet on the palette (UtilixPanelPresenter): the palette sits at
        // .popUpMenu, so an app-modal save panel rendered behind it.
        UtilixPanelPresenter.present(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try PDFEngine.write(doc, to: url)
                NSWorkspace.shared.activateFileViewerSelecting([url])
                AppNotifications.send(title: "PDF saved",
                                      body: url.lastPathComponent,
                                      sound: false)
            } catch let error as DevToolsError {
                self.pdfError = error.errorDescription ?? "Couldn't save"
            } catch {
                self.pdfError = "Couldn't save"
            }
        }
    }

    /// EXIF inspector: metadata of the first staged image (the compressor
    /// queue is the staging area, no second drop zone) + lossless strip &
    /// save. Empty queue reads as a hint, never an error.
    private var exifCard: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xs) {
            HStack(spacing: UXSpacing.xs) {
                Text("EXIF Inspector")
                    .font(UXFont.caption())
                    .foregroundColor(.secondary)
                Spacer()
                if exifFile != nil {
                    Button("Strip & Save") { stripEXIFSave() }
                        .buttonStyle(UXSecondaryButtonStyle())
                        .accessibilityLabel("Strip metadata and save a copy")
                }
            }
            if let file = exifFile, !exifRows.isEmpty {
                Text(file.lastPathComponent)
                    .font(UXFont.caption())
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                ForEach(Array(exifRows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 6) {
                        Text(row.key)
                            .font(UXFont.caption())
                            .foregroundColor(.secondary)
                            .frame(width: 86, alignment: .leading)
                            .lineLimit(1)
                        Text(row.value)
                            .font(UXFont.mono())
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(row.key): \(row.value)")
                }
                if let coord = exifCoordinate, let url = ExifEngine.mapsURL(for: coord) {
                    Link("Open location in Maps ↗", destination: url)
                        .font(UXFont.captionEmphasis())
                        .foregroundColor(UXColors.ember)
                }
            } else if let error = exifError {
                Text(error)
                    .font(UXFont.caption())
                    .foregroundColor(.secondary)
            } else {
                Text("Stage an image above to see what it reveals.")
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textMuted)
            }
        }
        .onAppear { refreshEXIF() }
        .onChange(of: compressQueue) { _ in refreshEXIF() }
    }

    private func refreshEXIF() {
        exifRows = []
        exifFile = nil
        exifError = nil
        exifCoordinate = nil
        guard let first = compressQueue.first(where: { $0.pathExtension.lowercased() != "pdf" }) else { return }
        do {
            let info = try ExifEngine.read(url: first)
            exifRows = info.rows
            exifFile = first
            exifCoordinate = info.coordinate
            if info.rows.isEmpty {
                exifError = "No metadata in \(first.lastPathComponent)."
            }
        } catch let error as DevToolsError {
            exifError = error.errorDescription ?? "Couldn't read metadata"
        } catch {
            exifError = "Couldn't read metadata"
        }
    }

    /// Lossless strip & save beside the source (Save panel, unique name,
    /// reveal on save). Pixels untouched — only metadata leaves.
    private func stripEXIFSave() {
        guard let file = exifFile else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.image]
        panel.directoryURL = file.deletingLastPathComponent()
        let base = file.deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = "\(base) stripped.\(file.pathExtension)"
        // Sheet on the palette (UtilixPanelPresenter): the palette sits at
        // .popUpMenu, so an app-modal save panel rendered behind it.
        UtilixPanelPresenter.present(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let data = try ExifEngine.strip(url: file)
                try data.write(to: url, options: .atomic)
                NSWorkspace.shared.activateFileViewerSelecting([url])
                AppNotifications.send(title: "Metadata stripped",
                                      body: url.lastPathComponent,
                                      sound: false)
            } catch let error as DevToolsError {
                self.exifError = error.errorDescription ?? "Couldn't save"
            } catch {
                self.exifError = "Couldn't save (folder may not be writable)"
            }
        }
    }

    /// Archive composer: stage files/folders to compress, stage archives
    /// to extract. Apple CLIs only (ditto/tar/unzip); RAR/7Z refuse with
    /// the Keka pointer instead of a broken half-extract.
    private var archiveComposer: some View {
        let archives = archiveStaged.filter { ArchiveEngine.isArchive($0) }
        return paneComposerCard(title: "Archive files or extract") {
            ZStack {
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .fill(archiveDragOver ? UXColors.ember.opacity(0.12) : UXColors.surfaceOverlay)
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .strokeBorder(
                        archiveDragOver ? UXColors.ember : UXColors.border,
                        style: StrokeStyle(lineWidth: archiveDragOver ? 2 : 1, dash: [5, 4])
                    )
                VStack(spacing: 6) {
                    Image(systemName: !archiveStaged.isEmpty
                          ? "archivebox.fill"
                          : (archiveDragOver ? "arrow.down.circle.fill" : "archivebox"))
                        .font(UXFont.paneGlyph())
                        .foregroundColor(!archiveStaged.isEmpty ? UXColors.ember : UXColors.textMuted)
                    Text(archiveStaged.isEmpty
                         ? (archiveDragOver ? "Drop to stage" : "Drag & drop files, folders, or archives")
                         : "\(archiveStaged.count) item\(archiveStaged.count == 1 ? "" : "s") staged")
                        .font(UXFont.caption())
                        .foregroundColor(!archiveStaged.isEmpty ? UXColors.textPrimary : UXColors.textSecondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 84)
            .contentShape(Rectangle())
            .onDrop(of: [UTType.fileURL], isTargeted: $archiveDragOver) { providers in
                handleArchiveDrop(providers)
                return true
            }
            .onTapGesture {
                if !archiveStaged.isEmpty {
                    archiveStaged = []
                    archiveListing = nil
                } else {
                    showingArchivePicker = true
                }
            }

            if !archiveStaged.isEmpty {
                VStack(spacing: 2) {
                    ForEach(Array(archiveStaged.enumerated()), id: \.element) { _, url in
                        HStack(spacing: 6) {
                            Image(systemName: ArchiveEngine.isArchive(url) ? "archivebox" : "doc")
                                .font(UXFont.caption())
                                .foregroundColor(.secondary)
                                .frame(width: 16)
                            Text(url.lastPathComponent)
                                .font(UXFont.caption())
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                archiveStaged.removeAll { $0 == url }
                                archiveListing = nil
                            } label: {
                                Image(systemName: "xmark.circle")
                                    .font(UXFont.caption())
                                    .foregroundColor(.secondary)
                                    .frame(width: 24, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(url.lastPathComponent)")
                        }
                    }
                }
            }

            // Contents preview (first staged archive, capped).
            if let listing = archiveListing {
                ScrollView {
                    Text(listing)
                        .font(UXFont.shortcut())
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 96)
                .accessibilityLabel("Archive contents")
            }

            // Live progress for a running job: the entry name and a determinate
            // bar. The CLI version could only say "working" (this is the reason
            // the zip path moved onto ZIPFoundation).
            if archiveWorking {
                VStack(spacing: UXSpacing.xxs) {
                    ProgressView(value: min(max(archiveProgress, 0), 1))
                        .progressViewStyle(.linear)
                        .tint(UXColors.ember)
                    HStack(spacing: UXSpacing.xs) {
                        Text(archiveProgressLabel ?? "Working…")
                            .font(UXFont.micro())
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text("\(Int(min(max(archiveProgress, 0), 1) * 100))%")
                            .font(UXFont.micro())
                            .foregroundColor(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Archive progress \(Int(min(max(archiveProgress, 0), 1) * 100)) percent")
            }

            PopoverFlowLayout(horizontalSpacing: UXSpacing.sm, verticalSpacing: UXSpacing.xs) {
                Button(action: { runArchiveOp(.createZip) }) {
                    HStack(spacing: 5) {
                        if archiveWorking {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "archivebox")
                        }
                        Text("Zip")
                    }
                    .font(UXFont.captionEmphasis())
                }
                .buttonStyle(UXPrimaryButtonStyle())
                .disabled(archiveWorking || archiveStaged.isEmpty)
                .help(archiveStaged.isEmpty ? "Stage files or folders first" : "Compress staged items (one folder)")
                Button("Tar.gz") { runArchiveOp(.createTarGz) }
                    .buttonStyle(UXSecondaryButtonStyle())
                    .disabled(archiveWorking || archiveStaged.isEmpty)
                    .help(archiveStaged.isEmpty ? "Stage files or folders first" : "Compress staged items (one folder)")
                Button("Extract") { runArchiveOp(.extract) }
                    .buttonStyle(UXSecondaryButtonStyle())
                    .disabled(archiveWorking || archives.isEmpty)
                    .help(archives.isEmpty ? "Stage an archive first (.zip/.tar.gz/.tgz/.tar.bz2/.tar)" : "Extract beside the archive")
                Button("List") { runArchiveOp(.list) }
                    .buttonStyle(UXSecondaryButtonStyle())
                    .disabled(archiveWorking || archives.count != 1)
                    .help(archives.count != 1 ? "Stage exactly one archive" : "Preview contents")
                // Cancel is only offered while something is running, and it is the
                // documented way out: a cancelled zip leaves no partial archive.
                if archiveWorking, let job = archiveJob {
                    Button("Cancel") { job.cancel() }
                        .buttonStyle(UXSecondaryButtonStyle())
                        .accessibilityLabel("Cancel the archive operation")
                        .help("Stops the job and removes anything it had written so far")
                }
            }

            if let error = archiveError {
                paneErrorBanner(error) { archiveError = nil }
            }
        }
        .fileImporter(
            isPresented: $showingArchivePicker,
            allowedContentTypes: [.data, .folder],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                appendArchiveStaged(urls)
            }
        }
    }

    private func appendArchiveStaged(_ urls: [URL]) {
        let fresh = urls.filter { !archiveStaged.contains($0) }
        if archiveStaged.count + fresh.count > 20 {
            archiveError = "Staged \(20 - archiveStaged.count) of \(fresh.count), 20 max."
        }
        archiveStaged.append(contentsOf: fresh.prefix(max(0, 20 - archiveStaged.count)))
        archiveListing = nil
    }

    private func handleArchiveDrop(_ providers: [NSItemProvider]) {
        let group = DispatchGroup()
        var urls: [URL] = []
        for provider in providers {
            guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { continue }
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let url = item as? URL {
                    urls.append(url)
                } else if let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
                    urls.append(url)
                }
            }
        }
        group.notify(queue: .main) {
            appendArchiveStaged(urls)
        }
    }

    private enum ArchiveOp { case createZip, createTarGz, extract, list }

    /// Runs Apple CLIs off-main (MonitorProcess timeouts), panels + reveal
    /// on main. Unsupported formats refuse with the Keka pointer; mixed
    /// staging extracts only the archives and says so.
    private func runArchiveOp(_ op: ArchiveOp) {
        guard !archiveWorking else { return }
        archiveWorking = true
        archiveError = nil
        archiveProgress = 0
        archiveProgressLabel = nil
        let job = WorkCancellation()
        archiveJob = job
        let staged = archiveStaged
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: String? = nil
            var done: (() -> Void)? = nil
            var listingResult: String? = nil
            switch op {
            case .createZip, .createTarGz:
                let isZip = op == .createZip
                let parents = Set(staged.map { $0.deletingLastPathComponent().path })
                if staged.isEmpty {
                    failure = "Stage files or folders first."
                } else if parents.count > 1 {
                    failure = "Pick files from one folder (archives keep relative paths)."
                } else if let parent = parents.first {
                    let names = staged.map { $0.lastPathComponent }
                    let ext = isZip ? "zip" : "tar.gz"
                    let base = names.first.map { ($0 as NSString).deletingPathExtension } ?? "Archive"
                    let dest = ArchiveEngine.uniqueSibling(
                        near: URL(fileURLWithPath: parent),
                        name: "\(base).\(ext)")
                    do {
                        if isZip {
                            // ZIPFoundation: progress per entry, and a cancelled
                            // or failed create removes its partial .zip instead
                            // of leaving something that looks like an archive.
                            try ArchiveZip.create(
                                sources: staged,
                                baseDir: URL(fileURLWithPath: parent),
                                dest: dest,
                                progress: { fraction, name in
                                    DispatchQueue.main.async {
                                        self.archiveProgress = fraction
                                        self.archiveProgressLabel = name
                                    }
                                },
                                shouldCancel: { job.isCancelled })
                        } else {
                            let proc = Process()
                            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
                            proc.arguments = ArchiveEngine.createTarArgv(
                                sources: names, baseDir: parent, dest: dest.path, gzip: true)
                            proc.standardOutput = Pipe()
                            proc.standardError = FileHandle.nullDevice
                            try MonitorProcess.run(proc, timeout: 60)
                        }
                        done = {
                            NSWorkspace.shared.activateFileViewerSelecting([dest])
                            AppNotifications.send(title: isZip ? "Zipped" : "Archived",
                                                  body: dest.lastPathComponent, sound: false)
                        }
                    } catch let error as ArchiveZipError {
                        failure = error.errorDescription
                    } catch {
                        failure = "Couldn't create the archive (permissions?)."
                    }
                }
            case .extract:
                let archives = staged.filter { ArchiveEngine.isArchive($0) }
                if archives.isEmpty {
                    failure = "Stage an archive first (.zip/.tar.gz/.tgz/.tar.bz2/.tar). RAR and 7Z need Keka or The Unarchiver."
                } else {
                    var extracted: [URL] = []
                    for archive in archives {
                        if job.isCancelled { break }
                        do {
                            let dir = ArchiveEngine.uniqueExtractDir(for: archive)
                            let format = ArchiveEngine.detect(archive)
                            if format == .zip {
                                // Atomic: entries land in a temp directory and are
                                // moved into place only after all of them are
                                // out, so a damaged archive leaves nothing behind.
                                try ArchiveZip.extract(
                                    archive,
                                    into: dir,
                                    progress: { fraction, name in
                                        DispatchQueue.main.async {
                                            self.archiveProgress = fraction
                                            self.archiveProgressLabel = name
                                        }
                                    },
                                    shouldCancel: { job.isCancelled })
                            } else {
                                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                                let proc = Process()
                                proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
                                proc.arguments = ArchiveEngine.extractTarArgv(archive: archive.path, destDir: dir.path)
                                proc.standardOutput = Pipe()
                                proc.standardError = FileHandle.nullDevice
                                try MonitorProcess.run(proc, timeout: 60)
                            }
                            extracted.append(dir)
                        } catch let error as ArchiveZipError {
                            failure = error.errorDescription
                            break
                        } catch {
                            failure = "Couldn't extract \(archive.lastPathComponent) (damaged or permissions?)."
                            break
                        }
                    }
                    if !extracted.isEmpty {
                        done = {
                            NSWorkspace.shared.activateFileViewerSelecting(extracted)
                            AppNotifications.send(title: "Extracted \(extracted.count) archive\(extracted.count == 1 ? "" : "s")",
                                                  body: extracted.map(\.lastPathComponent).joined(separator: ", "),
                                                  sound: false)
                        }
                    }
                }
            case .list:
                let archives = staged.filter { ArchiveEngine.isArchive($0) }
                guard archives.count == 1, let archive = archives.first else {
                    failure = "Stage exactly one archive."
                    break
                }
                let format = ArchiveEngine.detect(archive)
                do {
                    // ZIP listing comes from the archive itself now: real entry
                    // sizes and entry types, instead of parsing column text.
                    let names: [String]
                    if format == .zip {
                        names = try ArchiveZip.list(archive).map(\.displayLine)
                    } else {
                        let proc = Process()
                        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
                        proc.arguments = ["-tf", archive.path]
                        proc.standardOutput = Pipe()
                        proc.standardError = FileHandle.nullDevice
                        let data = try MonitorProcess.run(proc, timeout: 15)
                        names = ArchiveEngine.parseTarList(String(data: data, encoding: .utf8) ?? "")
                    }
                    guard !names.isEmpty else {
                        failure = "Couldn't list \(archive.lastPathComponent) (damaged?)."
                        break
                    }
                    let shown = names.prefix(30).joined(separator: "\n")
                    listingResult = names.count > 30 ? shown + "\n…\(names.count - 30) more" : shown
                } catch let error as ArchiveZipError {
                    failure = error.errorDescription
                } catch {
                    failure = "Couldn't list \(archive.lastPathComponent) (damaged?)."
                }
            }
            DispatchQueue.main.async { [failure, done, listingResult] in
                self.archiveWorking = false
                self.archiveJob = nil
                self.archiveProgress = 0
                self.archiveProgressLabel = nil
                if let listingResult {
                    self.archiveListing = listingResult
                }
                if let failure {
                    self.archiveError = failure
                } else {
                    done?()
                }
            }
        }
    }

    private func appendCompressQueue(_ urls: [URL]) {
        // A new pick replaces the last batch's outcome line, which would
        // otherwise describe a batch that is no longer the one on screen.
        compressBatchNote = nil
        let room = max(0, 5 - utilities.compressedFiles.count - compressQueue.count)
        guard room > 0 else {
            utilities.compressError = "History is full (5). Delete one first."
            return
        }
        let fresh = urls.filter { !compressQueue.contains($0) }
        if fresh.count > room {
            utilities.compressError = "Staged \(room) of \(fresh.count), history holds 5."
        }
        compressQueue.append(contentsOf: fresh.prefix(room))
    }

    private func compressSelectedFile() {
        guard !isCompressingFile else { return }
        guard !compressQueue.isEmpty else {
            showingFilePicker = true
            return
        }
        let job = WorkCancellation()
        compressCancel = job
        isCompressingFile = true
        compressBatchDone = 0
        compressBatchTotal = compressQueue.count
        compressBatchNote = nil
        // The runner owns the list from here (one engine for the pane and the
        // Finder service): what it never gets to comes back to the queue.
        let queued = compressQueue
        compressQueue = []
        let settings = CompressionSettings(
            quality: Int(compressQuality),
            format: compressFormat,
            maxLongEdge: compressMaxEdge > 0 ? compressMaxEdge : nil,
            stripEXIF: compressStripEXIF)
        let started = utilities.runCompressionBatch(
            queued,
            settings: settings,
            progress: { [self] done, _ in
                DispatchQueue.main.async {
                    guard compressCancel === job else { return }
                    compressBatchDone = done
                }
            },
            isCancelled: { job.isCancelled }
        ) { [self] outcome in
            guard compressCancel === job else { return }
            let cancelled = job.isCancelled
            let batchTotal = compressBatchTotal
            isCompressingFile = false
            compressCancel = nil
            compressBatchDone = 0
            compressBatchTotal = 0
            // Untouched files go back in front of anything staged since, so a
            // stop or a full history leaves the work waiting instead of gone.
            if outcome.attempted < queued.count {
                compressQueue = Array(queued.dropFirst(outcome.attempted)) + compressQueue
            }
            if !outcome.errors.isEmpty {
                utilities.compressError = outcome.errors.prefix(3).joined(separator: "\n")
                    + (outcome.errors.count > 3 ? "\n…plus \(outcome.errors.count - 3) more" : "")
            }
            if cancelled {
                compressBatchNote = BatchStatus.stopNote(done: outcome.completed,
                                                         total: batchTotal,
                                                         stillStaged: compressQueue.count,
                                                         verb: .compress)
            } else if let note = BatchStatus.doneNote(completed: outcome.completed, verb: .compress) {
                compressBatchNote = note
                AppNotifications.send(title: "Compressed \(outcome.completed) file\(outcome.completed == 1 ? "" : "s")",
                                      body: "See the File Compressor pane for results.",
                                      sound: false)
            }
        }
        // Another entry point already holds the compressor: say so instead of
        // silently dropping the staged files.
        if !started {
            isCompressingFile = false
            compressCancel = nil
            compressBatchTotal = 0
            compressQueue = queued + compressQueue
            utilities.compressError = "A compression batch is already running. Wait for it, or stop it in the File Compressor pane."
        }
    }

    /// Stops the drain after the file being compressed now. Results already in
    /// the history stay, and the rest of the queue stays staged so the user can
    /// change a setting and resume (audit FC3).
    private func cancelCompressBatch() {
        compressCancel?.cancel()
    }

    /// Label for the one primary (pure rule: BatchStatus.primaryTitle).
    private var compressPrimaryTitle: String {
        BatchStatus.primaryTitle(isBusy: isCompressingFile,
                                 done: compressBatchDone,
                                 total: compressBatchTotal,
                                 queued: compressQueue.count,
                                 verb: .compress)
    }

    /// The drain now lives in `Utilities.runCompressionBatch`, shared with the
    /// Finder service so both entry points behave identically (audit FC5).
    /// The completion it delivers is the ONLY per-file signal, which is what
    /// audit FC1 pinned: every path through compressFile calls it, early
    /// refusals included, and the boolean return is deliberately ignored.

    private func handleCompressDrop(_ providers: [NSItemProvider]) {
        let typeIDs = [UTType.fileURL.identifier, UTType.image.identifier, UTType.pdf.identifier]
        let group = DispatchGroup()
        var urls: [URL] = []
        for provider in providers {
            guard let typeID = typeIDs.first(where: { provider.hasItemConformingToTypeIdentifier($0) }) else { continue }
            group.enter()
            provider.loadItem(forTypeIdentifier: typeID, options: nil) { item, _ in
                defer { group.leave() }
                if let url = item as? URL
                    ?? (item as? Data).flatMap({ URL(dataRepresentation: $0, relativeTo: nil) }) {
                    urls.append(url)
                }
            }
        }
        group.notify(queue: .main) {
            let supported = urls.filter { self.utilities.isFileTypeSupported($0) }
            if supported.count < urls.count {
                self.utilities.compressError = "Only images and PDFs can be compressed."
            }
            self.appendCompressQueue(supported)
        }
    }

    private func compressedFileRow(_ file: CompressedFile) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(UXColors.accentWarning.opacity(0.15))
                    .frame(width: 30, height: 30)
                Image(systemName: file.fileType.icon)
                    .font(UXFont.paneBody())
                    .foregroundColor(UXColors.accentWarning)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(file.title)
                    .font(UXFont.body())
                    .foregroundColor(UXColors.textPrimary)
                    .lineLimit(1)
                Text(file.displayContent)
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textTertiary)
                    .lineLimit(1)
            }
            Spacer()
            RowGhostButton(symbol: "arrow.down.circle", help: "Save compressed file") { utilities.downloadCompressedFile(file) }
            RowGhostButton(symbol: "eye", help: "Quick Look preview (Space)") {
                QuickLookHelper.shared.preview([URL(fileURLWithPath: file.filePath)])
            }
            RowGhostButton(symbol: "magnifyingglass", help: "Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.filePath)])
            }
            ShareLink(item: URL(fileURLWithPath: file.filePath), preview: SharePreview(file.title)) {
                Image(systemName: "square.and.arrow.up")
                    .font(UXFont.paneBody())
                    .foregroundColor(UXColors.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Share compressed file")
            RowGhostButton(symbol: "trash", help: "Delete compressed file", danger: true) { utilities.deleteCompressedFile(file) }
        }
        .padding(.horizontal, 10)
        .frame(height: 50)
        .background(RoundedRectangle(cornerRadius: UXRadius.sm).fill(UXColors.surfaceElevated.opacity(0.4)))
        // Drag the result straight to Finder/Desktop/Mail (fileURL drag-out).
        .draggable(URL(fileURLWithPath: file.filePath))
    }

    // MARK: - GIF Recorder Detail View
    // Struct (observes ScreenRecorder): Record/Stop with live countdown,
    // last-GIF Save/Reveal, inline errors. GIFs are silent by design (no
    // mic/system audio, keeps those TCC prompts dormant).
    struct GIFRecorderDetailView: View {
        @ObservedObject var utilities: Utilities
        // Narrow observation: ScreenRecorder ticks at 4Hz while recording ,
        // observing it directly (not via utilities forwarding) keeps the
        // elapsed/progress repaints inside this pane.
        @ObservedObject private var recorder: ScreenRecorder

        init(utilities: Utilities) {
            self.utilities = utilities
            self._recorder = ObservedObject(wrappedValue: utilities.screenRecorder)
        }

        var body: some View {
            VStack(spacing: 0) {
                HStack {
                    Text("GIF Recorder")
                        .font(UXFont.heading())
                        .foregroundColor(UXColors.textPrimary)
                    Text(recorder.isRecording ? "● \(recorder.elapsedText)" : "\(Int(recorder.maxLengthSeconds))s max · silent")
                        .font(UXFont.caption())
                        .foregroundColor(recorder.isRecording ? UXColors.accentDanger : UXColors.textTertiary)
                        .monospacedDigit()
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                // Progress while recording.
                if recorder.isRecording {
                    ProgressView(value: recorder.progress)
                        .progressViewStyle(.linear)
                        .tint(UXColors.accentDanger)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                }

                Button(action: {
                    if recorder.isRecording {
                        recorder.stop()
                    } else {
                        recorder.start()
                    }
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: recorder.isRecording ? "stop.fill" : "record.circle")
                        Text(recorder.isRecording ? "Stop & Build GIF" : "Record Screen")
                    }
                    .font(UXFont.paneEmphasis())
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(UXPrimaryButtonStyle())
                .padding(.horizontal, 12)

                if let gifURL = recorder.lastGIFURL {
                    HStack(spacing: 12) {
                        Image(systemName: "film.stack")
                            .foregroundColor(UXColors.textSecondary)
                        Text(gifURL.lastPathComponent)
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        // Copy attaches the file on paste (NSImage would
                        // flatten animation to a still), same for MP4 below.
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.writeObjects([gifURL as NSURL])
                        }
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                        .buttonStyle(.plain)
                        .help("Copy file (paste attaches it)")
                        Button("Preview") {
                            QuickLookHelper.shared.preview([gifURL])
                        }
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                        .buttonStyle(.plain)
                        .help("Quick Look preview (Space)")
                        ShareLink(item: gifURL, preview: SharePreview(gifURL.lastPathComponent)) {
                            Image(systemName: "square.and.arrow.up")
                                .font(UXFont.caption())
                                .foregroundColor(UXColors.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .help("Share via AirDrop/Mail/Messages")
                        Button("Save…") { recorder.saveLastGIF() }
                            .font(UXFont.captionEmphasis())
                            .foregroundColor(UXColors.ember)
                            .buttonStyle(.plain)
                        Button("Reveal") {
                            NSWorkspace.shared.activateFileViewerSelecting([gifURL])
                        }
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .draggable(gifURL)
                }

                if let mp4URL = recorder.lastMP4URL {
                    HStack(spacing: 12) {
                        Image(systemName: "video.fill")
                            .foregroundColor(UXColors.textSecondary)
                        Text(mp4URL.lastPathComponent)
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.writeObjects([mp4URL as NSURL])
                        }
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                        .buttonStyle(.plain)
                        .help("Copy file (paste attaches it)")
                        Button("Save MP4…") { recorder.saveLastMP4() }
                            .font(UXFont.captionEmphasis())
                            .foregroundColor(UXColors.ember)
                            .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .draggable(mp4URL)
                }

                // Edit on the finished take (audit G1): the tile promised
                // "capture + trim" while no trim existed anywhere. Trim, speed
                // and crop all read the retained source MP4. Hidden when there
                // is no take, so the pane never shows dead controls.
                if recorder.canTrim {
                    GIFEditRow(recorder: recorder)
                }

                Toggle("Keep MP4 alongside GIF", isOn: Binding(
                    get: { recorder.keepMP4 },
                    set: { recorder.keepMP4 = $0 }
                ))
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textSecondary)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .help("Retain the source recording (Kap-style) instead of GIF-only")

                HStack(spacing: 8) {
                    Text("Max length")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                    Spacer()
                    // 30s rides the same 300-frame ceiling as 15s at 10fps, so
                    // the longer take is a real option, not a promise the
                    // pipeline cannot hold.
                    Picker("", selection: Binding(
                        get: { recorder.maxLengthSeconds },
                        set: { recorder.maxLengthSeconds = $0 }
                    )) {
                        Text("15s").tag(15.0)
                        Text("30s").tag(30.0)
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(maxWidth: 100)
                    .accessibilityLabel("Maximum recording length")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .disabled(recorder.isRecording)

                HStack(spacing: 8) {
                    Text("Frame rate")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                    Spacer()
                    // Export fps never exceeds the 12fps capture: sampling
                    // above it would duplicate frames and lie about smoothness.
                    Picker("", selection: Binding(
                        get: { recorder.gifFPS },
                        set: { recorder.gifFPS = $0 }
                    )) {
                        Text("8 fps").tag(8.0)
                        Text("10 fps").tag(10.0)
                        Text("12 fps").tag(12.0)
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(maxWidth: 100)
                    .accessibilityLabel("GIF frame rate")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .disabled(recorder.isRecording)

                HStack(spacing: 8) {
                    Text("GIF width")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { recorder.gifMaxWidth },
                        set: { recorder.gifMaxWidth = $0 }
                    )) {
                        Text("480px").tag(480)
                        Text("640px").tag(640)
                        Text("960px").tag(960)
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(maxWidth: 100)
                    .accessibilityLabel("GIF width")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .disabled(recorder.isRecording)

                HStack(spacing: 8) {
                    Spacer()
                    // Real frame count + aspect once a take exists, the
                    // documented ceiling before that (audit G4: this used to
                    // be a square at maximum frames whatever the recording).
                    Text("\(recorder.estimatedSizeText) \(recorder.lastTakeDuration > 0.2 ? "last take" : "max")")
                        .font(UXFont.shortcut())
                        .foregroundColor(UXColors.textMuted)
                        .accessibilityLabel("Estimated file size")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 2)

                if let error = recorder.error {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundColor(UXColors.accentDanger)
                        Text(error)
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.textPrimary)
                            .lineLimit(3)
                        Spacer()
                        // Permission denies offer the Settings pane
                        // (parity with the Mac Vision rows); plain
                        // failures keep the dismiss-X only.
                        if recorder.permissionDenied {
                            Button(action: {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                    NSWorkspace.shared.open(url)
                                }
                            }) {
                                Text("Open Settings")
                                    .font(UXFont.captionEmphasis())
                                    .foregroundColor(UXColors.ember)
                            }
                            .buttonStyle(.plain)
                            .help("Open Screen Recording settings")
                            .accessibilityLabel("Open Screen Recording settings")
                        }
                        Button(action: {
                            recorder.error = nil
                            recorder.permissionDenied = false
                        }) {
                            Image(systemName: "xmark")
                                .foregroundColor(UXColors.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: UXRadius.md).fill(UXColors.accentDanger.opacity(0.12)))
                    .padding(.horizontal, 12)
                }

                Text("Captures the display under the mouse. GIFs have no audio.")
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textMuted)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
    }

    // MARK: - Translate Detail View
    // (Struct, not a computed var: it observes TranslateSession, which a
    // plain body pass would never refresh on.)
    struct TranslateDetailView: View {
        @ObservedObject var utilities: Utilities
        @ObservedObject var session: TranslateSession
        /// Palette Enter-key trigger (mirrors the Translate/Stop button).
        /// Nil when embedded without keyboard activation (popover).
        var primaryActionToken: Binding<Int>? = nil
        /// Same simple Copied flash as a clipboard pick.
        @State private var translateCopiedFlash = false
        @State private var copiedHistoryDate: Date? = nil

        private func flashTranslateCopied() {
            withAnimation(UXAnimation.snappy) { translateCopiedFlash = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                translateCopiedFlash = false
            }
        }

        var body: some View {
            VStack(spacing: 0) {
                // Send-to drafts land here on navigation (see
                // navigateToSendTarget): consumed once into the session,
                // then cleared so a later open doesn't resurrect them.
                Color.clear
                    .frame(height: 0)
                    .onAppear {
                        if !utilities.translateDraftText.isEmpty {
                            session.sourceText = utilities.translateDraftText
                            session.error = nil
                            utilities.translateDraftText = ""
                        }
                    }
                // Static header (no composer toggle on this pane, the form
                // below is always live).
                HStack {
                    Text("Translate")
                        .font(UXFont.heading())
                        .foregroundColor(UXColors.textPrimary)
                    Text(session.detectedSource.map { "From \($0.displayName)" } ?? "Auto-detect")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textTertiary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        // Source.
                        PaneSectionLabel("Source")
                        TextEditor(text: $session.sourceText)
                            .font(UXFont.paneBody())
                            .scrollContentBackground(.hidden)
                            .frame(height: 70)
                            .paneField()
                        HStack(spacing: 8) {
                            Button("Grab Selection") {
                                grabSelectionIntoSession()
                            }
                            .font(UXFont.captionEmphasis())
                            .foregroundColor(UXColors.ember)
                            .buttonStyle(.plain)
                            .help("Use the frontmost app's selected text")
                            Button("Paste") {
                                if let text = NSPasteboard.general.string(forType: .string) {
                                    session.sourceText = text
                                }
                            }
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.textSecondary)
                            .buttonStyle(.plain)
                            Spacer()
                            Picker("", selection: $session.mode) {
                                ForEach(TranslateMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 260)
                            .accessibilityLabel("Translate mode")
                        }

                        // Target + formality.
                        HStack(spacing: 8) {
                            Text("To")
                                .font(UXFont.captionEmphasis())
                                .foregroundColor(UXColors.textSecondary)
                            Picker("", selection: $session.target) {
                                ForEach(TranslateLanguage.allCases) { lang in
                                    Text(lang.displayName).tag(lang)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            Spacer()
                            Picker("", selection: $session.formality) {
                                ForEach(TranslateFormality.allCases, id: \.self) { form in
                                    Text(formalityLabel(form)).tag(form)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .help("Formal or informal address (empty = auto)")
                            .accessibilityLabel("Formality")
                            Button(action: runOrStop) {
                                HStack(spacing: 5) {
                                    if session.isTranslating {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Image(systemName: "character.bubble")
                                    }
                                    Text(session.isTranslating ? "Stop" : "Translate")
                                }
                                .font(UXFont.captionEmphasis())
                            }
                            .buttonStyle(UXPrimaryButtonStyle())
                            .disabled(!session.isTranslating && session.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        // Glossary (P5): source → required target terms, one
                        // per row ("hello = bonjour"). Persisted per session
                        // prefs; empty glossary adds no prompt block.
                        DisclosureGroup("Glossary (\(session.glossary.count))") {
                            glossaryEditor(session: session)
                        }
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                        .tint(UXColors.textSecondary)

                        // Result.
                        if !session.resultText.isEmpty || session.isTranslating {
                            PaneSectionLabel("Result")
                            Text(session.resultText.isEmpty ? "…" : session.resultText)
                                .font(UXFont.paneBody())
                                .foregroundColor(UXColors.textPrimary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: UXRadius.md).fill(UXColors.surfaceElevated.opacity(0.5)))
                                .copiedOverlay(isShowing: translateCopiedFlash)
                            HStack(spacing: 12) {
                                Button("Copy") {
                                    utilities.copyToClipboard(session.resultText)
                                    flashTranslateCopied()
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                                        controllerHide()
                                    }
                                }
                                .font(UXFont.captionEmphasis())
                                .foregroundColor(UXColors.ember)
                                .buttonStyle(.plain)
                                .disabled(session.resultText.isEmpty)
                                Button("Paste Back") {
                                    let result = utilities.pastePlainTextPick(session.resultText)
                                    flashTranslateCopied()
                                    if result == .pasting {
                                        CommandPaletteController.shared?.hidePalette(immediately: true)
                                    } else if result == .copiedOnly {
                                        controllerHide()
                                    }
                                }
                                .font(UXFont.caption())
                                .foregroundColor(UXColors.textSecondary)
                                .buttonStyle(.plain)
                                .disabled(session.resultText.isEmpty)
                                .help("Paste into the app you came from")
                                Button("Type Back") {
                                    utilities.autoTypingManager.startTyping(text: session.resultText)
                                    controllerHide()
                                }
                                .font(UXFont.caption())
                                .foregroundColor(UXColors.textSecondary)
                                .buttonStyle(.plain)
                                .disabled(session.resultText.isEmpty)
                                .help("Type keystroke-by-keystroke instead")
                            }
                        }

                        // History (last 20 runs, Tier-3): tap refills the
                        // composer for review, never auto-runs. Oversized
                        // pairs were never recorded, so Copy always carries
                        // the whole result. True empty (no result, no
                        // history, idle) invites the first run.
                        if session.history.isEmpty, session.resultText.isEmpty, !session.isTranslating {
                            Text("Recent translations will appear here for reuse.")
                                .font(UXFont.micro())
                                .foregroundColor(UXColors.textMuted)
                        }
                        if !session.history.isEmpty {
                            PaneSectionLabel("Recent (\(session.history.count))")
                            ForEach(session.history.reversed(), id: \.date) { record in
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("\(record.target) · \(record.mode.capitalized)")
                                            .font(UXFont.microLabel())
                                            .foregroundColor(UXColors.textSecondary)
                                        Text(String(record.source.prefix(60)))
                                            .font(UXFont.micro())
                                            .foregroundColor(UXColors.textMuted)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture { session.reuse(record) }
                                    .accessibilityElement(children: .combine)
                                    .accessibilityLabel("Reuse \(record.target) \(record.mode): \(String(record.source.prefix(40)))")
                                    .accessibilityHint("Loads source and result back into the composer")
                                    Spacer()
                                    Button(copiedHistoryDate == record.date ? "Copied" : "Copy") {
                                        utilities.copyToClipboard(record.result)
                                        withAnimation(UXAnimation.snappy) {
                                            copiedHistoryDate = record.date
                                        }
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                            if copiedHistoryDate == record.date {
                                                copiedHistoryDate = nil
                                            }
                                        }
                                    }
                                    .font(UXFont.microLabel())
                                    .foregroundColor(UXColors.ember)
                                    .buttonStyle(.plain)
                                    .frame(minHeight: 24)
                                    .accessibilityLabel("Copy this past result")
                                }
                            }
                            HStack {
                                Spacer()
                                Button("Clear Recent") {
                                    session.clearHistory()
                                }
                                .font(UXFont.micro())
                                .foregroundColor(UXColors.textSecondary)
                                .buttonStyle(.plain)
                                .frame(minHeight: 24)
                                .accessibilityLabel("Clear translation history")
                            }
                        }

                        if let error = session.error {
                            // Local copy of the shared banner: nested views
                            // can't call the outer view's instance helpers.
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .foregroundColor(UXColors.accentDanger)
                                Text(error)
                                    .font(UXFont.caption())
                                    .foregroundColor(UXColors.textPrimary)
                                    .lineLimit(3)
                                Spacer()
                                Button(action: { session.error = nil }) {
                                    Image(systemName: "xmark")
                                        .foregroundColor(UXColors.textTertiary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: UXRadius.md).fill(UXColors.accentDanger.opacity(0.12)))
                        }

                        // Locked vault (keys saved, not yet read this session)
                        // shows the same Settings route: the chat Send
                        // unlocks, but Translate has no send gesture of its
                        // own to hang the unlock on. No vault read here.
                        if APIKeyManager.shared.vaultUIState != .ready {
                            let isLocked: Bool = {
                                if case .locked = APIKeyManager.shared.vaultUIState { return true }
                                return false
                            }()
                            Button(isLocked
                                   ? "Unlock keys in AI Chat, or add a key in Settings…"
                                   : "Add an AI key in Settings…") {
                                CommandPaletteController.shared?.hidePalette()
                                (NSApp.delegate as? AppDelegate)?.showPreferencesWithTab(PreferenceTab.aiSettings.rawValue)
                            }
                            .font(UXFont.captionEmphasis())
                            .foregroundColor(UXColors.ember)
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(12)
                }
            }
            .onChange(of: primaryActionToken?.wrappedValue ?? -1) { _ in
                // Palette Enter: same as the Translate/Stop button (no-op on
                // blank source, runPrimaryAction already guards).
                if primaryActionToken != nil {
                    runOrStop()
                }
            }
        }

        private func runOrStop() {
            if session.isTranslating {
                session.stop()
            } else {
                // Translate is an explicit send gesture, so it may unlock
                // the vault like chat Send does (one interactive read).
                // Locked vaults with no successful unlock route to Settings.
                guard APIKeyManager.shared.ensureUnlockedForChat() else {
                    session.error = "The vault is locked. Send a chat message once to unlock, or add a key in Settings → AI."
                    return
                }
                session.run(apiKey: APIKeyManager.shared.currentAPIKey,
                            provider: APIKeyManager.shared.currentProvider ?? .openAI)
            }
        }

        private func grabSelectionIntoSession() {
            // The grab engines fire the one-shot OS sheet on first denied
            // use; this only explains when they come back empty-handed,
            // distinguishing deny from empty (they shared one message and
            // users blamed their selection).
            if let text = TranslateEngine.grabSelectedText()
                ?? TranslateEngine.grabViaCopy()
                ?? NSPasteboard.general.string(forType: .string) {
                session.sourceText = text
                session.error = nil
            } else {
                session.error = TranslateEngine.emptyGrabMessage(
                    trusted: AccessibilityPermission.isEffectivelyTrusted(),
                    pasteHint: "above")
            }
        }

        private func formalityLabel(_ form: TranslateFormality) -> String {
            switch form {
            case .auto: return "Auto tone"
            case .formal: return "Formal"
            case .informal: return "Informal"
            }
        }

        private func glossaryEditor(session: TranslateSession) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(session.glossary.keys.sorted(), id: \.self) { key in
                    HStack(spacing: 6) {
                        Text(key)
                            .font(UXFont.mono())
                            .foregroundColor(UXColors.textPrimary)
                            .lineLimit(1)
                        Text("→")
                            .foregroundColor(UXColors.textTertiary)
                        Text(session.glossary[key] ?? "")
                            .font(UXFont.mono())
                            .foregroundColor(UXColors.textPrimary)
                            .lineLimit(1)
                        Spacer()
                        Button(action: { session.setGlossaryTerm(source: key, target: nil) }) {
                            Image(systemName: "trash")
                                .font(UXFont.micro())
                                .foregroundColor(UXColors.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .help("Remove this term")
                        .accessibilityLabel("Remove glossary term \(key)")
                    }
                }
                GlossaryAddRow(session: session)
                if session.glossary.isEmpty {
                    Text("Exact terms the model must use (e.g. product names).")
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textTertiary)
                }
            }
            .padding(.vertical, 2)
        }

        private func controllerHide() {
            CommandPaletteController.shared?.hidePalette()
        }
    }

    /// One glossary row composer: "source = target" + Add. Kept outside
    /// TranslateDetailView (struct-local @State can't live in the row fn).
    private struct GlossaryAddRow: View {
        @ObservedObject var session: TranslateSession
        @State private var source = ""
        @State private var target = ""

        var body: some View {
            HStack(spacing: 6) {
                TextField("source", text: $source)
                    .textFieldStyle(.roundedBorder)
                    .font(UXFont.mono())
                    .frame(maxWidth: .infinity)
                Text("=")
                    .foregroundColor(UXColors.textTertiary)
                TextField("required term", text: $target)
                    .textFieldStyle(.roundedBorder)
                    .font(UXFont.mono())
                    .frame(maxWidth: .infinity)
                Button("Add") {
                    session.setGlossaryTerm(source: source, target: target)
                    source = ""
                    target = ""
                }
                .font(UXFont.captionEmphasis())
                .foregroundColor(UXColors.ember)
                .buttonStyle(.plain)
                .disabled(source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Pin this term for future translations")
                .accessibilityLabel("Add glossary term")
            }
        }
    }

    // MARK: - Shared Pane Controls
    /// One header for every list+composer pane (QR, compressor): title,
    /// live count, inline composer toggle. Ember is the only tint, pane
    /// identity comes from the icon and title, not a per-pane rainbow.
    private func paneHeader(title: String, countText: String, isOpen: Bool,
                            openTitle: String, closeTitle: String,
                            onToggle: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(UXFont.paneTitle())
                .foregroundColor(UXColors.textPrimary)
            Text(countText)
                .font(UXFont.shortcut())
                .foregroundColor(UXColors.textMuted)
            Spacer()
            paneToggleButton(isOpen: isOpen, openTitle: openTitle,
                             closeTitle: closeTitle, action: onToggle)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(UXColors.surfaceOverlay)
    }


    /// One composer card for every inline creator (QR, compressor, …):
    /// title, body, shared chrome. Bodies differ; the container never does.
    private func paneComposerCard<Content: View>(title: String,
                                                @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(UXFont.paneEmphasis())
                .foregroundColor(UXColors.textPrimary)
            content()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: UXRadius.md).fill(UXColors.surfaceElevated))
        .overlay(RoundedRectangle(cornerRadius: UXRadius.md).strokeBorder(UXColors.borderSubtle, lineWidth: 1))
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    /// Hero glyph for status panes (network, public IP, …): ember wash
    /// when live, quiet surface when not. No per-pane rainbow. The glyph
    /// size is derived from the circle, so the 80/76/54/36 circle diameters
    /// can never drift into 20/26/28/36 glyphs again.
    /// `tint` exists only for the panes where colour carries meaning (trash:
    /// green clean / red needs emptying). Identity tint stays ember.
    private func paneHeroIcon(symbol: String, live: Bool,
                              diameter: CGFloat = 76,
                              tint: Color = UXColors.ember) -> some View {
        ZStack {
            Circle()
                .fill(live ? tint.opacity(0.15) : UXColors.surfaceOverlay)
                .frame(width: diameter, height: diameter)
                .overlay(Circle().strokeBorder(live ? tint.opacity(0.35) : UXColors.border, lineWidth: 1))
            Image(systemName: symbol)
                .font(.system(size: (diameter * 0.37).rounded(), weight: .regular))
                .foregroundColor(live ? tint : UXColors.textMuted)
        }
    }

    /// Quiet status capsule ("Connected"): tinted text on a tinted wash,
    /// never a full-strength pill.
    private func paneStatusCapsule(_ text: String, ok: Bool) -> some View {
        Text(text)
            .font(UXFont.microLabel())
            .foregroundColor(ok ? UXColors.accentSuccess : UXColors.accentDanger)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill((ok ? UXColors.accentSuccess : UXColors.accentDanger).opacity(0.15)))
    }

    /// Copy + Refresh row shared by the connectivity panes. Copy is the
    /// pane's one primary (white pill); refresh is a quiet ghost.
    private func paneCopyRefreshRow(copyLabel: String,
                                    onCopy: @escaping () -> Void,
                                    onRefresh: @escaping () -> Void,
                                    copyDisabled: Bool = false,
                                    refreshDisabled: Bool = false) -> some View {
        HStack(spacing: 8) {
            // UXPrimaryButtonStyle owns its label font (UXType.label); a
            // freehand size here would be dead code, not styling.
            Button(action: onCopy) {
                HStack(spacing: 4) {
                    Image(systemName: "doc.on.doc")
                    Text(copyLabel)
                }
            }
            .buttonStyle(UXPrimaryButtonStyle())
            .disabled(copyDisabled)
            Button(action: onRefresh) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                    Text("Refresh")
                }
                .font(UXFont.paneEmphasis())
                .foregroundColor(UXColors.textSecondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: UXRadius.sm).fill(UXColors.surfaceElevated))
            }
            .buttonStyle(.plain)
            .disabled(refreshDisabled)
        }
    }

    /// One stat box (battery grid, speed-test trio): muted micro title,
    /// primary value. Replaces statRow + metricBox and their raw title
    /// colors (.blue/.purple/.red).
    private func paneStatBox(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(UXFont.microLabel())
                .tracking(UXFont.microLabelTracking)
                .textCase(.uppercase)
                .foregroundColor(UXColors.textMuted)
            Text(value)
                .font(UXFont.statValue())
                .foregroundColor(UXColors.textPrimary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: UXRadius.md).fill(UXColors.surfaceElevated))
        .overlay(RoundedRectangle(cornerRadius: UXRadius.md).strokeBorder(UXColors.border, lineWidth: 0.5))
    }

    private func paneToggleButton(
        isOpen: Bool,
        openTitle: String,
        closeTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: isOpen ? "chevron.up" : "plus")
                Text(isOpen ? closeTitle : openTitle)
            }
            .font(UXFont.paneEmphasis())
            .foregroundColor(UXColors.ember)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(UXColors.ember.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }

    /// Inline danger-wash error banner for composer failures (QR/compress).
    /// Replaces silent `completion(false)` dead-ends with an actionable line.
    private func paneErrorBanner(_ message: String, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(UXFont.caption())
                .foregroundColor(UXColors.accentDanger)
            Text(message)
                .font(UXFont.paneBody())
                .foregroundColor(UXColors.textPrimary)
                .lineLimit(2)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(UXFont.microLabel())
                    .foregroundColor(UXColors.textSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss error")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        // Danger tint fill + stroke (error card, not chrome elevation):
        // 7px sits between sm and md by shape, not drift — keep.
        .background(RoundedRectangle(cornerRadius: 7).fill(UXColors.accentDanger.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(UXColors.accentDanger.opacity(0.3), lineWidth: 1))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    // MARK: - Auto Typing Detail View
    // Editable composer: the draft is prefilled from the clipboard but the
    // user can review/change it before firing. A Send-to draft wins over
    // the clipboard seed (consumed once, then cleared so a later open
    // doesn't resurrect stale text). The manager owns speed, indent mode,
    // progress and stop.
    private var autoTypingDetail: some View {
        AutoTypingPanelView(manager: utilities.autoTypingManager,
                            controller: controller,
                            draft: $autoTypeDraft)
            .onAppear {
                if !utilities.autoTypeDraftText.isEmpty {
                    autoTypeDraft = utilities.autoTypeDraftText
                    utilities.autoTypeDraftText = ""
                    autoTypeDraftLoaded = true
                } else if !autoTypeDraftLoaded {
                    autoTypeDraftLoaded = true
                    if let clip = NSPasteboard.general.string(forType: .string),
                       !clip.isEmpty {
                        autoTypeDraft = clip
                    }
                }
            }
    }

    // MARK: - Public IP Detail View
    private var publicIPDetail: some View {
        let online = utilities.publicIP != "Loading..." && utilities.publicIP != "Unavailable"
        return VStack(spacing: 22) {
            paneHeroIcon(symbol: online ? "globe.americas.fill" : "globe", live: online,
                         diameter: 80)

            VStack(spacing: 6) {
                Text("Public IP")
                    .font(UXFont.paneTitle())
                    .foregroundColor(UXColors.textPrimary)
                Text(utilities.publicIP)
                    .font(UXFont.metricMono())
                    .foregroundColor(online ? Color.white : UXColors.textSecondary)
                    .textSelection(.enabled)
                if !online {
                    Text("Checking…")
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textTertiary)
                }
            }

            paneCopyRefreshRow(copyLabel: "Copy IP",
                               onCopy: { utilities.copyToClipboard(utilities.publicIP) },
                               onRefresh: { utilities.fetchPublicIP() },
                               refreshDisabled: utilities.publicIP == "Loading...")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(UXColors.surface.opacity(0.4))
    }

    // MARK: - Speed Test Detail View
    private var speedTestDetail: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .trim(from: 0.15, to: 0.85)
                    .stroke(UXColors.border, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .frame(width: 130, height: 130)
                    .rotationEffect(.degrees(90))

                Circle()
                    .trim(from: 0.15, to: CGFloat(0.15 + (min(utilities.lastDownloadMbps, 500.0) / 500.0) * 0.7))
                    .stroke(AngularGradient(colors: [UXColors.ember.opacity(0.3), UXColors.ember], center: .center), style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .frame(width: 130, height: 130)
                    .rotationEffect(.degrees(90))

                Capsule()
                    .fill(UXColors.ember)
                    .frame(width: 4, height: 46)
                    .offset(y: -23)
                    .rotationEffect(.degrees(-126 + (min(utilities.lastDownloadMbps, 500.0) / 500.0) * 252))
                    .animation(UXAnimation.snappy, value: utilities.lastDownloadMbps)

                Circle()
                    .fill(Color.white)
                    .frame(width: 10, height: 10)

                VStack(spacing: 2) {
                    if utilities.isSpeedTestRunning {
                        Text("…")
                            .font(UXFont.metric())
                            .foregroundColor(UXColors.textPrimary)
                    } else {
                        Text(String(format: "%.1f", utilities.lastDownloadMbps))
                            .font(UXFont.metric())
                            .foregroundColor(UXColors.textPrimary)
                    }
                    Text("Mbps down")
                        .font(UXFont.microLabel())
                        .foregroundColor(UXColors.textTertiary)
                }
                .offset(y: 34)
            }

            VStack(spacing: 4) {
                Text("Internet Speed Test")
                    .font(UXFont.paneTitle())
                    .foregroundColor(UXColors.textPrimary)
                // Named phase + elapsed time while running (audit SP1): a run
                // could take 45 s with only "Testing…" to look at.
                if utilities.isSpeedTestRunning {
                    VStack(spacing: 5) {
                        HStack(spacing: 6) {
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                let elapsed = utilities.speedTestStartedAt
                                    .map { max(0, Int(context.date.timeIntervalSince($0))) } ?? 0
                                Text("\(utilities.speedTestPhase ?? "Testing connection") · \(elapsed)s")
                                    .font(UXFont.micro())
                                    .foregroundColor(UXColors.textSecondary)
                            }
                            // Live throughput of the leg in flight, so the bar is not
                            // the only sign of motion (the native transport can now
                            // report it; a curl child could not).
                            if let live = utilities.speedTestLiveMbps {
                                Text(String(format: "%.1f Mbps now", live))
                                    .font(UXFont.microLabel())
                                    .foregroundColor(UXColors.ember)
                            }
                        }
                        // Determinate: the run has a fixed budget per leg, so the
                        // bar means something instead of spinning.
                        ProgressView(value: min(max(utilities.speedTestFraction, 0), 1))
                            .progressViewStyle(.linear)
                            .tint(UXColors.ember)
                            .frame(width: 190)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Speed test \(utilities.speedTestPhase ?? "running"), \(Int(utilities.speedTestFraction * 100)) percent")
                } else if let error = utilities.speedTestError {
                    // Honest failure with a next step, instead of a bare "Test failed"
                    // (audit SP1).
                    Text(error)
                        .font(UXFont.micro())
                        .foregroundColor(UXStatus.warning)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 26)
                        .accessibilityLabel("Speed test failed: \(error)")
                } else {
                    Text("Measure download, upload and ping")
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textSecondary)
                }
            }

            HStack(spacing: 10) {
                paneStatBox(title: "PING", value: utilities.lastPingMs > 0 ? "\(utilities.lastPingMs) ms" : "-")
                paneStatBox(title: "DOWNLOAD", value: utilities.lastDownloadMbps > 0 ? String(format: "%.1f Mbps", utilities.lastDownloadMbps) : "-")
                paneStatBox(title: "UPLOAD", value: utilities.lastUploadMbps > 0 ? String(format: "%.1f Mbps", utilities.lastUploadMbps) : "-")
            }
            .padding(.horizontal, 26)

            Button(action: {
                // While running this is Stop (a stranded "Testing…" with no
                // recourse was the bug), mirrors the popover pane.
                if utilities.isSpeedTestRunning {
                    utilities.cancelSpeedTest()
                } else {
                    utilities.runSpeedTest()
                }
            }) {
                HStack(spacing: 6) {
                    if utilities.isSpeedTestRunning {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "play.fill")
                    }
                    Text(utilities.isSpeedTestRunning ? "Stop Test" : "Run Speed Test")
                }
                .font(UXFont.paneEmphasis())
            }
            .buttonStyle(UXPrimaryButtonStyle())

            // History (SpeedHistory engine, now surfaced): average/best,
            // last runs, CSV copy. Empty state reads as an invitation.
            if !utilities.speedRuns.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("History (\(utilities.speedRuns.count))")
                            .font(UXFont.captionEmphasis())
                            .foregroundColor(UXColors.textSecondary)
                        Spacer()
                        if let avg = SpeedHistory.average(utilities.speedRuns) {
                            Text("avg \(String(format: "%.0f", avg.down))/\(String(format: "%.0f", avg.up))")
                                .font(UXFont.shortcut())
                                .foregroundColor(UXColors.textSecondary)
                                .accessibilityLabel("Average download \(avg.down), upload \(avg.up) megabits")
                        }
                        if let best = SpeedHistory.best(utilities.speedRuns) {
                            Text("best \(String(format: "%.0f", best.downMbps))")
                                .font(UXFont.shortcut())
                                .foregroundColor(UXColors.textSecondary)
                                .accessibilityLabel("Best download \(best.downMbps) megabits")
                        }
                        Button("Copy CSV") {
                            utilities.copyToClipboard(SpeedHistory.csv(utilities.speedRuns))
                        }
                        .font(UXFont.microLabel())
                        .foregroundColor(UXColors.ember)
                        .buttonStyle(.plain)
                        .accessibilityLabel("Copy speed history as CSV")
                    }
                    ForEach(utilities.speedRuns.suffix(5).reversed(), id: \.date) { run in
                        HStack(spacing: 8) {
                            Text(Self.speedRunDate(run.date))
                                .font(UXFont.micro())
                                .foregroundColor(UXColors.textMuted)
                            Spacer()
                            Text("\(String(format: "%.0f", run.downMbps)) ↓ \(String(format: "%.0f", run.upMbps)) ↑")
                                .font(UXFont.shortcut())
                                .foregroundColor(UXColors.textSecondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Run \(Self.speedRunDate(run.date)): \(run.downMbps) down, \(run.upMbps) up")
                    }
                }
                .padding(.horizontal, 26)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(UXColors.surface.opacity(0.4))
    }

    // MARK: - Default Browser Detail View

    /// Short run timestamp ("Sep 20, 14:05"). Static formatter (creation
    /// is the expensive part, not formatting).
    private static let speedRunDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d, HH:mm"
        return f
    }()

    private static func speedRunDate(_ date: Date) -> String {
        speedRunDateFormatter.string(from: date)
    }

    private var defaultBrowserDetail: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(UXColors.ember.opacity(0.15))
                        .frame(width: 48, height: 48)
                    Image(systemName: browserSymbol(for: utilities.currentDefaultBrowser ?? "Safari"))
                        .font(UXFont.paneGlyph())
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Default Browser")
                        .font(UXFont.paneTitle())
                        .foregroundColor(UXColors.textPrimary)
                    Text(utilities.currentDefaultBrowser ?? "Not set")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                }
                Spacer()
                Text("\(utilities.availableBrowsers.count) found")
                    .font(UXFont.microLabel())
                    .foregroundColor(UXColors.textMuted)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(UXColors.surfaceOverlay))
            }
            .padding(.horizontal, 22)

            if utilities.availableBrowsers.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Scanning for browsers…")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                }
                .padding(.vertical, 20)
            } else if utilities.availableBrowsers.count == 1 {
                VStack(spacing: 4) {
                    Text(utilities.availableBrowsers[0])
                        .font(UXFont.paneEmphasis())
                        .foregroundColor(UXColors.textPrimary)
                    Text("Only browser available, install more to switch")
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textTertiary)
                }
                .padding(.vertical, 16)
            } else {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(utilities.availableBrowsers, id: \.self) { browser in
                        let isCurrent = utilities.currentDefaultBrowser == browser
                        Button(action: {
                            // Yield first: the system confirm dialog is
                            // normal-level and would land UNDER the
                            // .popUpMenu palette (the popover already
                            // closes for the same reason).
                            controller.hidePalette()
                            utilities.setDefaultBrowser(browser)
                        }) {
                            HStack(spacing: 8) {
                                Image(systemName: browserSymbol(for: browser))
                                    .font(UXFont.paneBody())
                                    .foregroundColor(isCurrent ? UXColors.canvas : UXColors.textSecondary)
                                Text(browser)
                                    .font(UXFont.captionEmphasis())
                                    .foregroundColor(isCurrent ? UXColors.canvas : UXColors.textPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer()
                                Image(systemName: isCurrent ? "checkmark.circle.fill" : "circle")
                                    .font(UXFont.micro())
                                    .foregroundColor(isCurrent ? UXColors.canvas : UXColors.textMuted)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 34)
                            .background(RoundedRectangle(cornerRadius: UXRadius.sm).fill(isCurrent ? UXColors.ember : UXColors.surfaceElevated))
                        }
                        .buttonStyle(UXPressEffect())
                    }
                }
                .padding(.horizontal, 22)
            }

            Button(action: {
                utilities.refreshBrowsers()
            }) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                    Text("Refresh Browsers")
                }
                .font(UXFont.microLabel())
                .foregroundColor(UXColors.textSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: UXRadius.sm).fill(UXColors.surfaceElevated))
            }
            .buttonStyle(.plain)

            if let browserError = utilities.browserError {
                Label(browserError, systemImage: "exclamationmark.triangle.fill")
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.accentDanger)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 22)
            }
            // LS returns "request sent": consent resolves in the system
            // dialog, the monitor flips this to a checkmark on confirm.
            if let pending = utilities.browserSwitchPending,
               utilities.currentDefaultBrowser != pending {
                // Same preparation as the popover (audit DB1): the system
                // dialog is coming, and "Keep current" there reverts this row.
                VStack(spacing: 2) {
                    Label("Confirm the switch to \(pending) in the system dialog…", systemImage: "hourglass")
                    Text("\"Keep current\" there leaves \(utilities.currentDefaultBrowser ?? "the current browser") set.")
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textMuted)
                }
                .font(UXFont.caption())
                .foregroundColor(UXColors.textSecondary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 22)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(UXColors.surface.opacity(0.4))
        .onAppear {
            utilities.refreshBrowsers()
        }
    }

    /// Same monochrome-distinct map as the popover (see iconForBrowser):
    /// identical symbols on both surfaces, tinted secondary at the call
    /// site. The old palette map sent Chrome/Chromium/Edge/Arc to `globe`.
    private func browserSymbol(for name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("safari") { return "safari.fill" }
        if lower.contains("chrome") && !lower.contains("chromium") { return "c.circle.fill" }
        if lower.contains("chromium") { return "hexagon.fill" }
        if lower.contains("firefox") { return "flame.fill" }
        if lower.contains("edge") { return "e.circle.fill" }
        if lower.contains("opera") { return "o.circle.fill" }
        if lower.contains("arc") { return "a.circle.fill" }
        if lower.contains("vivaldi") { return "v.circle.fill" }
        if lower.contains("brave") { return "shield.fill" }
        if lower.contains("tor") { return "lock.shield.fill" }
        return "globe.americas.fill"
    }

    /// Uppercase micro-label header over a search-result group. Groups make
    /// a mixed list (answers, commands, apps) scannable at a glance.
    private func resultGroupHeader(_ title: String) -> some View {
        Text(title)
            .font(UXFont.microLabel())
            .tracking(UXFont.microLabelTracking)
            .textCase(.uppercase)
            .foregroundColor(UXColors.textMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.top, 6)
    }

    // MARK: - Search Results (List view when typing)
    private var searchResultsList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 2) {
                if !converterResults.isEmpty {
                    resultGroupHeader("Answers")
                }
                ForEach(Array(converterResults.enumerated()), id: \.element.query) { idx, conv in
                    let isSelected = selectedIndex == idx
                    ConverterResultRow(
                        result: conv,
                        isSelected: isSelected,
                        isCopied: flashedConverterQuery == conv.query
                    ) {
                        copyConverterResult(conv)
                    }
                    .onHover { hovering in
                        let hoverID = "conv-\(conv.query)"
                        if hovering {
                            hoveredTile = hoverID
                        } else if hoveredTile == hoverID {
                            hoveredTile = nil
                        }
                    }
                }

                // Stale-rates affordance: 6-day-old rates used to render
                // identical to fresh ones with no way to force a retry.
                if !converterResults.isEmpty, let ratesAge = utilities.fxCacheAgeText() {
                    Button(action: {
                        utilities.refreshExchangeRates(force: true)
                    }) {
                        HStack(spacing: 4) {
                            Text(ratesAge)
                            Text("· Retry")
                                .fontWeight(.semibold)
                        }
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Refresh currency rates now")
                    .accessibilityLabel("Refresh currency rates")
                }

                // Honest incompatible-dimension context (P4): names the kinds
                // instead of vanishing to an empty list. Swap offers the
                // reverse conversion in one tap.
                if converterResults.isEmpty, let reason = converterFailureReason {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle")
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.textTertiary)
                        Text(reason)
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.textSecondary)
                            .lineLimit(2)
                        Spacer()
                        if let swapped = ConverterMulti.swap(rankedQuery) {
                            Button("Swap") {
                                searchText = swapped
                            }
                            .font(UXFont.caption().weight(.semibold))
                            .foregroundColor(UXColors.ember)
                            .buttonStyle(.plain)
                            .help("Try the reverse conversion")
                            .accessibilityLabel("Swap conversion direction")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(reason)")
                }

                if !filteredCommands.isEmpty {
                    resultGroupHeader("Commands")
                }
                ForEach(Array(filteredCommands.enumerated()), id: \.element.id) { offset, cmd in
                    let idx = converterResults.count + offset
                    let isSelected = selectedIndex == idx
                    Button(action: {
                        runPaletteCommand(cmd)
                    }) {
                        HStack(spacing: 12) {
                            Image(systemName: cmd.icon)
                                .font(UXFont.body())
                                .foregroundColor(isSelected ? activeUtilityColor : UXColors.textSecondary)
                                .frame(width: 22)
                            
                            VStack(alignment: .leading, spacing: 1) {
                                Text(cmd.title)
                                    .font(UXFont.body())
                                    .lineLimit(1)
                                    .foregroundColor(isSelected ? Color.white : UXColors.textPrimary)
                                Text(cmd.subtitle)
                                    .font(UXFont.caption())
                                    .lineLimit(1)
                                    .foregroundColor(isSelected ? Color.white.opacity(0.6) : UXColors.textSecondary)
                            }
                            
                            Spacer()
                            
                            if favoriteCommandIDs.contains(cmd.id) {
                                Image(systemName: "star.fill")
                                    .font(UXFont.micro())
                                    .foregroundColor(isSelected ? Color.white.opacity(0.8) : UXColors.ember)
                                    .accessibilityLabel("Favorite")
                            }
                            if let s = cmd.statusProvider?(utilities) {
                                Text(s)
                                    .font(UXFont.caption())
                                    .lineLimit(1)
                                    .monospacedDigit()
                                    .foregroundColor(isSelected ? Color.white.opacity(0.8) : UXColors.textTertiary)
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: UXLayout.resultRowHeight)
                        .background(
                            RoundedRectangle(cornerRadius: UXLayout.resultRowCornerRadius)
                                .fill(isSelected ? UXColors.surfaceSelected : (hoveredTile == cmd.id ? UXColors.surfaceHover : Color.clear))
                        )
                        .contentShape(Rectangle()) // makes the whole row clickable!
                        .uxSelectionBar(isSelected)
                    }
                    .buttonStyle(UXPressEffect())
                    .onHover { hovering in
                        if hovering {
                            hoveredTile = cmd.id
                            // Hover syncs keyboard selection so Enter fires the
                            // row under the mouse (previously hover only
                            // painted while Enter used a stale index).
                            selectedIndex = idx
                        } else if hoveredTile == cmd.id {
                            hoveredTile = nil
                        }
                    }
                }

                if !spotlightResults.isEmpty {
                    resultGroupHeader("Apps & Settings")
                }
                ForEach(Array(spotlightResults.enumerated()), id: \.element.id) { spotlightIdx, sr in
                    let globalIdx = converterResults.count + filteredCommands.count + spotlightIdx
                    let isSelected = selectedIndex == globalIdx
                    Button(action: {
                        sr.open()
                        controller.hidePalette()
                    }) {
                        HStack(spacing: 12) {
                            Image(nsImage: sr.icon)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 22, height: 22)
                                .cornerRadius(UXRadius.xs)
                            
                            VStack(alignment: .leading, spacing: 1) {
                                Text(sr.name)
                                    .font(UXFont.body())
                                    .foregroundColor(isSelected ? Color.white : UXColors.textPrimary)
                                Text(sr.type.label)
                                    .font(UXFont.caption())
                                    .foregroundColor(isSelected ? Color.white.opacity(0.6) : UXColors.textSecondary)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: UXLayout.resultRowHeight)
                        .background(
                            RoundedRectangle(cornerRadius: UXLayout.resultRowCornerRadius)
                                .fill(isSelected ? UXColors.surfaceSelected : (hoveredTile == "spotlight-\(sr.id)" ? UXColors.surfaceHover : Color.clear))
                        )
                        .contentShape(Rectangle()) // makes the whole row clickable!
                        .uxSelectionBar(isSelected)
                    }
                    .buttonStyle(UXPressEffect())
                    .onHover { hovering in
                        if hovering {
                            hoveredTile = "spotlight-\(sr.id)"
                            selectedIndex = globalIdx
                        } else if hoveredTile == "spotlight-\(sr.id)" {
                            hoveredTile = nil
                        }
                    }
                }

                if spotlightIsSearching && converterResults.isEmpty && filteredCommands.isEmpty && spotlightResults.isEmpty {
                    // Loading state (previously flashed "No results" during the
                    // 150ms debounce + scan gap).
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Searching apps…")
                            .font(UXFont.caption())
                            .foregroundColor(UXColors.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                } else if converterResults.isEmpty && filteredCommands.isEmpty && spotlightResults.isEmpty {
                    // Distinguish "not a conversion" from "looks like one but
                    // the units failed": the generic hint used to cover both.
                    let looksLikeConversion = searchText.range(
                        of: "\\b(in|to)\\b", options: [.regularExpression, .caseInsensitive]) != nil
                    EmptyStateView(icon: "magnifyingglass",
                                   title: "No results",
                                   subtitle: looksLikeConversion
                                    ? "Couldn't parse those units, try \"512 mb in gb\" or \"100 usd in eur\""
                                    : "Try a conversion like \"512 mb in gb\" or a command name")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                }
            }
            .padding(.horizontal, UXLayout.spacingSM)
            .padding(.vertical, UXLayout.spacingXS)
        }
    }
    
    // MARK: - Footer
    // The mode switch sits dead-center in the footer, the palette's anchor
    // point, identical in both modes so it's always one click away.
    // Contextual keycap hints on the left, results count on the right.
    private var footerBar: some View {
        ZStack {
            HStack(spacing: UXLayout.spacingMD) {
                footerHints

                Spacer()

                if isSearching {
                    Text("\(totalResultCount) RESULT\(totalResultCount == 1 ? "" : "S")")
                        .textCase(.uppercase)
                        .font(UXFont.microLabel())
                        .tracking(UXFont.microLabelTracking)
                        .foregroundColor(UXColors.textMuted)
                }

                settingsButton

                feedbackButton
            }

            modeSwitch
        }
        .padding(.horizontal, UXLayout.spacingLG)
        .frame(height: 44)
        .background(UXColors.surface.opacity(0.6))
    }

    // MARK: - Settings
    private var settingsButton: some View {
        Button(action: { toggleSettings() }) {
            Image(systemName: "gearshape")
                .font(UXFont.body())
                .foregroundColor(UXColors.textSecondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Toggle Settings")
        .accessibilityLabel("Toggle Settings")
    }

    /// Compact bug-report entry (footer, beside Settings): opens the small
    /// bug pop anchored to this button. Bug-only fast path — ideas link out
    /// to GitHub from Settings → About. Same 26px ghost cell as its neighbor.
    private var feedbackButton: some View {
        Button(action: {
            isSearchFocused = false
            showingFeedbackPopover = true
        }) {
            Image(systemName: "exclamationmark.bubble")
                .font(UXFont.body())
                .foregroundColor(UXColors.textSecondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Report a bug")
        .accessibilityLabel("Report a bug")
        .accessibilityHint("Opens a small bug report form")
        .popover(isPresented: $showingFeedbackPopover, arrowEdge: .bottom) {
            FeedbackPopoverView(onDismiss: { showingFeedbackPopover = false })
        }
    }

    /// Deep link: always opens Settings on the named tab, never toggles
    /// (a "Fix this in Settings" button that closed the window instead
    /// would be a dead end). The palette is ordered out SYNCHRONOUSLY first:
    /// an animated hide leaves the panel on screen for 0.12s, and
    /// AppDelegate's presentation activates the app, which only skips the
    /// Mission Control Space reveal when nothing of ours is visible.
    private func openSettings(tab: PreferenceTab = .general) {
        controller.hidePalette(immediately: true)
        (NSApp.delegate as? AppDelegate)?.showPreferencesWithTab(tab.rawValue)
    }

    /// Toggle entry for the gear (the palette's own "Settings" surface):
    /// pressing it while Settings is up takes it away, exactly like the
    /// palette's own hotkey.
    private func toggleSettings() {
        controller.hidePalette(immediately: true)
        (NSApp.delegate as? AppDelegate)?.togglePreferences()
    }

    // Max two hints so they never crowd the centered mode switch.
    @ViewBuilder
    private var footerHints: some View {
        HStack(spacing: UXLayout.spacingMD) {
            if isAIMode {
                hint(keys: "⏎", label: "Send")
                hint(keys: "← ⌘[", label: "Search")
            } else if showingResults {
                hint(keys: "↑↓", label: "Navigate")
                hint(keys: "↩", label: "Open")
                hint(keys: "⌘K", label: "Actions")
                hint(keys: "⇥ →", label: "AI")
            } else if isSidebarFocused {
                hint(keys: "↑↓", label: "Select")
                hint(keys: "↩ →", label: "Open")
            } else {
                hint(keys: "← ⎋", label: "Back")
                hint(keys: "→", label: "AI")
                hint(keys: "↩", label: enterHintLabel)
                if selectedSection == .clipboardHistory || selectedSection == .snippets {
                    hint(keys: "⌥↩", label: "Copy only")
                    hint(keys: "⌫", label: "Delete")
                }
            }
        }
    }

    private func hint(keys: String, label: String) -> some View {
        HStack(spacing: 4) {
            KeycapView(text: keys)
            Text(label).font(UXFont.caption()).foregroundColor(UXColors.textSecondary)
        }
    }
    
    // MARK: - Spotlight Search
    /// Debounced to ~150ms so fast typing issues one scan, not one per
    /// keystroke. Name matching runs off-main; AppKit icon resolution runs on
    /// main for only the top 6 hits. Stale generations are dropped via a
    /// shared counter (View is a value type, so instance state can't be
    /// trusted from a background closure).
    private static var sharedSpotlightGeneration = 0
    private static let spotlightGenerationLock = NSLock()

    private func scheduleSpotlightSearch(_ query: String) {
        spotlightWorkItem?.cancel()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { spotlightResults = []; spotlightIsSearching = false; return }
        Self.spotlightGenerationLock.lock()
        Self.sharedSpotlightGeneration += 1
        let generation = Self.sharedSpotlightGeneration
        Self.spotlightGenerationLock.unlock()
        spotlightGeneration = generation
        spotlightIsSearching = true
        // Capture the selected row's identity so arrival preserves it when
        // still present (previously pure clamp could retarget Enter to a
        // different tier after async resolve).
        let selectedGlobalID: String? = {
            if selectedIndex < converterResults.count { return "conv:\(converterResults[selectedIndex].query)" }
            let ci = selectedIndex - converterResults.count
            if ci >= 0 && ci < filteredCommands.count { return "cmd:\(filteredCommands[ci].id)" }
            let si = ci - filteredCommands.count
            if si >= 0 && si < spotlightResults.count { return "spot:\(spotlightResults[si].id)" }
            return nil
        }()
        let item = DispatchWorkItem {
            let needle = q.lowercased()
            var matches: [(name: String, path: String)] = []
            let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]

            for dir in dirs {
                guard let items = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
                for item in items where item.hasSuffix(".app") {
                    let name = item.replacingOccurrences(of: ".app", with: "")
                    let lower = name.lowercased()
                    if lower.contains(needle) || SearchMatching.fuzzyMatch(needle, lower) {
                        matches.append((name, "\(dir)/\(item)"))
                        if matches.count >= 20 { break }
                    }
                }
                if matches.count >= 20 { break }
            }

            let prefs: [(String, String)] = [
                ("Wi-Fi", "com.apple.preference.network"), ("Bluetooth", "com.apple.preference.bluetooth"),
                ("Sound", "com.apple.preference.sound"), ("Display", "com.apple.preference.displays"),
                ("Battery", "com.apple.preference.battery"), ("Keyboard", "com.apple.preference.keyboard"),
            ]
            var prefHits: [(String, String)] = []
            for (name, bid) in prefs where name.lowercased().contains(needle) {
                prefHits.append((name, bid))
            }

            DispatchQueue.main.async {
                Self.spotlightGenerationLock.lock()
                let isStale = generation != Self.sharedSpotlightGeneration
                Self.spotlightGenerationLock.unlock()
                guard !isStale else { return }
                var out: [SpotlightResult] = []
                out.reserveCapacity(6)
                for m in matches.prefix(6) {
                    out.append(SpotlightResult(name: m.name, path: m.path, type: .application, icon: NSWorkspace.shared.icon(forFile: m.path)))
                }
                for p in prefHits where out.count < 6 {
                    out.append(SpotlightResult(name: p.0, path: p.1, type: .systemPreference, icon: NSImage(systemSymbolName: "gearshape.fill", accessibilityDescription: nil) ?? NSImage()))
                }
                self.spotlightResults = out
                self.spotlightIsSearching = false
                // Identity-preserving clamp: if the selected row still exists
                // after resolve, stay on it; else clamp into range so Enter
                // never silently no-ops on an out-of-range index.
                if let id = selectedGlobalID {
                    if id.hasPrefix("conv:"), let first = self.converterResults.first, "conv:\(first.query)" == id {
                        self.selectedIndex = 0
                    } else if id.hasPrefix("cmd:") {
                        let cid = String(id.dropFirst(4))
                        if let idx = self.filteredCommands.firstIndex(where: { $0.id == cid }) {
                            self.selectedIndex = self.converterResults.count + idx
                        } else {
                            self.selectedIndex = min(self.selectedIndex, max(0, self.totalResultCount - 1))
                        }
                    } else if id.hasPrefix("spot:") {
                        let sid = String(id.dropFirst(5))
                        if let idx = out.firstIndex(where: { $0.id == sid }) {
                            self.selectedIndex = self.converterResults.count + self.filteredCommands.count + idx
                        } else {
                            self.selectedIndex = min(self.selectedIndex, max(0, self.totalResultCount - 1))
                        }
                    } else {
                        self.selectedIndex = min(self.selectedIndex, max(0, self.totalResultCount - 1))
                    }
                } else {
                    self.selectedIndex = min(self.selectedIndex, max(0, self.totalResultCount - 1))
                }
            }
        }
        spotlightWorkItem = item
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    // MARK: - Converter Results & Ranking Helpers

    /// Everything a search can currently answer: converters first, then
    /// commands, then launchable apps/settings.
    private var totalResultCount: Int {
        converterResults.count + filteredCommands.count + spotlightResults.count
    }

    /// Parses the query as a conversion ("512 mb in gb", "100 usd in eur",
    /// "0xff in decimal"). Currency rows use the cached live rates when fresh
    /// and fall back to the engine's snapshot otherwise (flagged approximate).
    /// Memoized on the settled query (same rank-cache discipline as commands).
    private var converterResults: [ConverterResult] {
        // showingResults already excludes pinned panes (their lists own
        // the query), so no tile check here: a stale selected tile must
        // never suppress answers while results are showing.
        guard showingResults else { return [] }
        let q = rankedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if q == converterCacheKey { return converterCacheValue }
        let fx = utilities.cachedFXRates()
        let value: [ConverterResult]
        // Multi-target first (`100 USD to EUR,JPY`): one row per target in
        // target order. Single-pair + honest failure context after.
        let multi = ConverterMulti.convertAll(q, fxRates: fx.isLive ? fx.rates : nil)
        if !multi.isEmpty {
            value = multi
        } else if let result = ConverterEngine.convert(q, fxRates: fx.isLive ? fx.rates : nil) {
            value = [result]
        } else {
            value = []
            // Honest failure context (P4): incompatible dimensions name the
            // kinds instead of vanishing to an empty list. Unknown-unit and
            // non-conversion queries stay quiet (the query wasn't for us).
            if let (head, targets) = ConverterMulti.split(q), let first = targets.first,
               let reason = ConverterMulti.failureReason(head: head, target: first) {
                converterFailureReason = reason
            } else {
                converterFailureReason = nil
            }
        }
        if !multi.isEmpty || ConverterEngine.convert(q, fxRates: fx.isLive ? fx.rates : nil) != nil {
            converterFailureReason = nil
        }
        converterCacheKey = q
        converterCacheValue = value
        return value
    }

    /// Inline failure context for incompatible-dimension queries (nil for
    /// unknown units / non-conversions, which stay quiet).
    @State private var converterFailureReason: String? = nil

    // Command usage memory: a small count + last-used timestamp per command,
    // persisted in UserDefaults so frequently used actions rank higher without
    // ever outranking a better textual match (match score dominates).
    private var commandUsageCounts: [String: Int] {
        (UserDefaults.standard.dictionary(forKey: PaletteCommand.usageKey) as? [String: Int]) ?? [:]
    }

    // Command aliases: short jump keywords (Raycast-style). Built-in defaults
    // ship now (cb/sn/qr/…); custom per-command editing lands in Settings
    // with Phase 4. Strict lowercase match only, predictable, no fuzzy.
    static let defaultCommandAliases: [String: String] = [
        "clipboard": "cb", "snippets": "sn", "qr": "qr", "temp_note": "note",
        "dev_tools": "dev", "translate": "tr", "window_snap": "snap",
        "gif_recorder": "gif", "calendar": "cal", "color_picker": "color",
        "emoji": "em", "file": "zip", "report_bug": "bug",
    ]

    private var commandAliases: [String: String] {
        let custom = (UserDefaults.standard.dictionary(forKey: "utilix.paletteCommandAliases") as? [String: String]) ?? [:]
        var merged = Self.defaultCommandAliases
        for (k, v) in custom { merged[k] = v.lowercased() }
        return merged
    }

    private func usageBoost(_ id: String, usage: [String: Int], lastUsed: [String: Double], now: Double) -> Int {
        PaletteCommand.usageBoost(id, usage: usage, lastUsed: lastUsed, now: now)
    }

    // Favorites: explicit user pins (empty-query float + star), distinct
    // from implicit usage counts. Toggled via the ⌘K action menu.
    private var favoriteCommandIDs: Set<String> {
        Set((UserDefaults.standard.array(forKey: "utilix.paletteFavorites") as? [String]) ?? [])
    }

    private func toggleFavorite(_ id: String) {
        var favs = favoriteCommandIDs
        if favs.contains(id) { favs.remove(id) } else { favs.insert(id) }
        UserDefaults.standard.set(Array(favs), forKey: "utilix.paletteFavorites")
        PaletteCommand.bumpSettingsRevision()
    }

    private func recordCommandUsage(_ id: String) {
        var counts = commandUsageCounts
        counts[id] = min((counts[id] ?? 0) + 1, 999)
        UserDefaults.standard.set(counts, forKey: PaletteCommand.usageKey)
        var lastUsed = (UserDefaults.standard.dictionary(forKey: PaletteCommand.lastUsedKey) as? [String: Double]) ?? [:]
        lastUsed[id] = Date().timeIntervalSince1970
        UserDefaults.standard.set(lastUsed, forKey: PaletteCommand.lastUsedKey)
    }

    /// Shared activation path for keyboard Enter and row clicks: remembers the
    /// command, then either opens its dock pane or runs its one-shot action.
    /// Pane jumps pin the pane but keep the query, it keeps filtering detail
    /// lists and returns on the next keystroke.
    private func runPaletteCommand(_ cmd: PaletteCommand) {
        recordCommandUsage(cmd.id)
        // Siri/Shortcuts suggestion signal (declared in NSUserActivityTypes).
        // Fire-and-forget: never blocks activation.
        let activity = NSUserActivity(activityType: "com.utilix.command")
        activity.title = cmd.title
        activity.userInfo = ["id": cmd.id]
        activity.becomeCurrent()
        // A capture in flight owns its command row: pressing it again stops
        // the selection instead of re-opening the pane underneath the
        // overlay. Before this, the row only ever opened the pane, so the
        // command could neither start nor stop a capture on its own.
        if cmd.id == "mac_vision",
           Utilities.macVisionToggle(isCapturing: utilities.isMacVisionCapturing) == .stop {
            startMacVisionFromPalette()
            return
        }
        if utilityItems.contains(where: { $0.id == cmd.id }) {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.78)) {
                selectedTileId = cmd.id
                isSidebarFocused = false
                selectedDetailIndex = 0
                pinnedPaneID = cmd.id
                // The query that found the command must not become the
                // pane's filter: "clipboard" matches no item text, so the
                // pane would open on a false empty state.
                searchText = ""
            }
        } else {
            cmd.action(utilities)
            if cmd.dismissAfterAction {
                controller.hidePalette()
            }
        }
    }

    /// Copy a conversion answer to the clipboard, flash the row, then close.
    private func copyConverterResult(_ result: ConverterResult) {
        utilities.copyToClipboard(result.copyText)
        withAnimation(UXAnimation.snappy) {
            flashedConverterQuery = result.query
        }
        controller.scheduleAutoHide(after: 0.5)
    }
}

// MARK: - Keep Awake Pill Subview
struct KeepAwakePill: View {
    let duration: KeepAwakeDuration
    let isActive: Bool
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            Text(duration.displayName)
                .font(UXFont.captionEmphasis())
                .foregroundColor(isActive ? UXColors.canvas : UXColors.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: UXRadius.md).fill(isActive ? UXColors.accentPrimary : UXColors.surfaceElevated))
                .overlay(RoundedRectangle(cornerRadius: UXRadius.md).strokeBorder(isActive ? Color.clear : UXColors.border, lineWidth: 0.5))
        }
        .buttonStyle(UXPressEffect())
    }
}

// MARK: - Auto Typing Panel
/// Editable auto-type composer: review/change the text before firing, pick
/// speed + indent mode, watch line progress, stop any time. Takes the manager
/// as @ObservedObject so progress/countdown repaint live.
private struct AutoTypingPanelView: View {
    @ObservedObject var manager: AutoTypingManager
    let controller: CommandPaletteController
    @Binding var draft: String

    private var running: Bool { manager.isTyping || manager.showCountdown }
    private var lineCount: Int { AutoTypePlan(text: draft).lines.count }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: manager.isTyping ? "text.cursor" : "keyboard")
                    .font(UXFont.paneEmphasis())
                    .foregroundColor(UXColors.accentSuccess)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(UXColors.accentSuccess.opacity(0.12)))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Auto Typing")
                        .font(UXFont.paneTitle())
                        .foregroundColor(UXColors.textPrimary)
                    Text(manager.isTyping
                         ? "Typing line \(manager.currentLine)/\(manager.totalLines)…"
                         : "Edit the text, then fire it into the focused app")
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
                if manager.showCountdown {
                    Text(manager.countdownText)
                        .font(UXFont.mono())
                        .foregroundColor(UXColors.accentSuccess)
                }
            }

            TextEditor(text: $draft)
                .scrollContentBackground(.hidden)
                .background(UXColors.surface)
                .font(UXFont.mono())
                .foregroundColor(UXColors.textPrimary)
                .padding(8)
                // Flexible: floor for usability, then absorbs the pane's
                // leftover height so no dead void sits under the buttons.
                .frame(minHeight: 140, maxHeight: .infinity)
                .overlay(RoundedRectangle(cornerRadius: UXRadius.md).strokeBorder(UXColors.border, lineWidth: 1))
                .disabled(running)
                .accessibilityLabel("Text to auto type. Editable.")

            HStack {
                Text("\(draft.count) chars • \(lineCount) lines")
                    .font(UXFont.shortcut())
                    .foregroundColor(UXColors.textTertiary)
                Spacer()
                Button("Load Clipboard") {
                    if let clip = NSPasteboard.general.string(forType: .string) {
                        draft = clip
                    }
                }
                .buttonStyle(.plain)
                .font(UXFont.captionEmphasis())
                .foregroundColor(UXColors.ember)
                .disabled(running)
                .help("Replace the draft with the current clipboard text")
                .accessibilityLabel("Load clipboard into draft")
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Key delay")
                            .font(UXFont.micro())
                            .foregroundColor(UXColors.textSecondary)
                        Spacer()
                        Text("\(Int(manager.keyDelayMs)) ms")
                            .font(UXFont.shortcut())
                            .foregroundColor(UXColors.textSecondary)
                    }
                    Slider(value: $manager.keyDelayMs, in: 1...50, step: 1)
                        .tint(UXColors.ember)
                        .disabled(running)
                        .accessibilityLabel("Milliseconds between keystrokes")
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Start delay")
                            .font(UXFont.micro())
                            .foregroundColor(UXColors.textSecondary)
                        Spacer()
                        Text(manager.startDelaySec == 0 ? "No wait" : String(format: "%.1f s", manager.startDelaySec))
                            .font(UXFont.shortcut())
                            .foregroundColor(UXColors.textSecondary)
                    }
                    Slider(value: $manager.startDelaySec, in: 0...10, step: 0.5)
                        .tint(UXColors.ember)
                        .disabled(running)
                        .accessibilityLabel("Seconds to wait after Start before typing")
                }
            }

            Toggle("Fix code indent", isOn: $manager.clearAutoIndent)
                .font(UXFont.caption())
                .foregroundColor(UXColors.textSecondary)
                .toggleStyle(.switch)
                .tint(UXColors.ember)
                .controlSize(.small)
                .disabled(running)

            if running, manager.totalCount > 0 {
                VStack(spacing: 4) {
                    ProgressView(value: Double(manager.typedCount),
                                 total: Double(max(manager.totalCount, 1)))
                        .progressViewStyle(.linear)
                        .tint(UXColors.accentSuccess)
                    Text("Line \(manager.currentLine)/\(manager.totalLines) • \(manager.typedCount)/\(manager.totalCount) chars")
                        .font(UXFont.shortcut())
                        .foregroundColor(UXColors.textTertiary)
                }
            }

            if !running, !manager.statusMessage.isEmpty {
                Text(manager.statusMessage)
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textSecondary)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 8) {
                Button(action: {
                    manager.startTyping(text: draft)
                    controller.hidePalette()
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "text.cursor")
                        Text("Start Typing")
                    }
                    .font(UXFont.paneEmphasis())
                }
                .buttonStyle(UXPrimaryButtonStyle())
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if running {
                    Button(action: { manager.stopTyping() }) {
                        HStack(spacing: 6) {
                            Image(systemName: "stop.fill")
                            Text("Stop")
                        }
                        .font(UXFont.paneEmphasis())
                        .foregroundColor(UXColors.accentDanger)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: UXRadius.md).fill(UXColors.accentDanger.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("Start returns focus to \(manager.targetAppName ?? "your app") automatically. Newlines are Shift+Enter (never bare Enter). Stop: Esc, hold ⌃, or a screen corner.")
                .font(UXFont.micro())
                .foregroundColor(UXColors.textMuted)
                .multilineTextAlignment(.center)

            // Queue parity with the popover: Start-while-busy enqueues, so
            // the composer shows the wait and the resume instead of silence.
            if !manager.pendingJobs.isEmpty {
                Text("\(manager.pendingJobs.count) queued behind the live run")
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textSecondary)
                    .accessibilityLabel("\(manager.pendingJobs.count) typing jobs queued")
            }
            if manager.resumeText != nil, !running {
                Button(action: {
                    manager.resumeTyping()
                    controller.hidePalette()
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                        Text("Resume at line \(manager.resumeLine)")
                    }
                    .font(UXFont.paneEmphasis())
                }
                .buttonStyle(UXSecondaryButtonStyle())
                .accessibilityLabel("Resume typing at the stopped line")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(UXColors.surface.opacity(0.4))
    }
}

// MARK: - Clipboard Detail Row
/// One row in the palette's clipboard history list. Extracted into its own
/// view so the type checker can handle the row's branching trailing actions.
// MARK: - Row Ghost Button
/// Hover-reveal row action in the Linear ghost-button manner (per the
/// linear.app design-system analyses on GitHub: transparent until hovered,
/// monochrome icon, 6px radius, danger reserved for destructive actions).
/// Replaces the old solid-fill text pills, which read as candy against the
/// black chrome. Icon-only, so every use carries help + VoiceOver label.
/// Editor on a finished GIF take (audit G1). Trim, speed and crop over the
/// take's real duration, with a live frame/size readout from GifEditEngine and
/// one Apply that re-exports through `ScreenRecorder.applyEdit`. The source MP4
/// is kept for exactly this, so editing again with another range still works.
private struct GIFEditRow: View {
    @ObservedObject var recorder: ScreenRecorder
    @State private var start: Double = 0
    @State private var end: Double = 0
    @State private var speed: Double = 1
    @State private var crop: GifEditEngine.CropRect? = nil
    @State private var draftCrop: CGRect? = nil
    @State private var preview: CGImage? = nil

    private var duration: Double { max(recorder.lastTakeDuration, 0.2) }
    private var isValid: Bool { end - start >= 0.2 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Trim")
                    .font(UXFont.captionEmphasis())
                    .foregroundColor(UXColors.textSecondary)
                Spacer()
                Text(readout)
                    .font(UXFont.shortcut())
                    .foregroundColor(UXColors.textMuted)
                    .lineLimit(1)
            }
            HStack(spacing: 8) {
                Text("Start")
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textMuted)
                    .frame(width: 34, alignment: .leading)
                Slider(value: Binding(get: { start },
                                      set: { start = min($0, end - 0.2) }),
                       in: 0...duration)
                    .controlSize(.mini)
                    .accessibilityLabel("Trim start")
                    .accessibilityValue(String(format: "%.1f seconds", start))
                Text(String(format: "%.1fs", start))
                    .font(UXFont.shortcut())
                    .foregroundColor(UXColors.textTertiary)
                    .frame(width: 34, alignment: .trailing)
            }
            HStack(spacing: 8) {
                Text("End")
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textMuted)
                    .frame(width: 34, alignment: .leading)
                Slider(value: Binding(get: { end },
                                      set: { end = max($0, start + 0.2) }),
                       in: 0...duration)
                    .controlSize(.mini)
                    .accessibilityLabel("Trim end")
                    .accessibilityValue(String(format: "%.1f seconds", end))
                Text(String(format: "%.1fs", end))
                    .font(UXFont.shortcut())
                    .foregroundColor(UXColors.textTertiary)
                    .frame(width: 34, alignment: .trailing)
            }
            speedRow

            cropSection

            HStack(spacing: 10) {
                Button(recorder.isTrimming ? "Applying…" : "Apply & Replace") {
                    recorder.applyEdit(.init(start: start, end: end, speed: speed, crop: crop))
                }
                .font(UXFont.captionEmphasis())
                .foregroundColor(isValid && !recorder.isTrimming ? UXColors.ember : UXColors.textMuted)
                .buttonStyle(.plain)
                .disabled(!isValid || recorder.isTrimming)
                .help("Re-export the GIF with these edits")
                .accessibilityLabel("Apply the edits to the recording")
                Button("Full length") {
                    start = 0
                    end = duration
                }
                .font(UXFont.caption())
                .foregroundColor(UXColors.textSecondary)
                .buttonStyle(.plain)
                .disabled(recorder.isTrimming)
                Spacer()
            }
            .frame(minHeight: 24)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .onAppear {
            resetRange()
            loadPreview()
        }
        .onChange(of: recorder.lastTakeDuration) { _ in resetRange() }
        .onChange(of: recorder.lastGIFURL) { _ in
            // A new take (or a just-applied edit) invalidates the crop, which
            // was measured against the previous frame.
            crop = nil
            draftCrop = nil
            loadPreview()
        }
    }

    // MARK: - Speed

    private var speedRow: some View {
        HStack(spacing: 8) {
            Text("Speed")
                .font(UXFont.micro())
                .foregroundColor(UXColors.textMuted)
                .frame(width: 34, alignment: .leading)
            // 2x keeps every other frame, 0.5x repeats each frame; both keep
            // the 1/fps delay, which is what makes them read as speed.
            Picker("", selection: $speed) {
                Text("0.5x").tag(0.5)
                Text("1x").tag(1.0)
                Text("2x").tag(2.0)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: 170)
            .accessibilityLabel("Playback speed")
            Spacer()
        }
    }

    // MARK: - Crop

    @ViewBuilder
    private var cropSection: some View {
        HStack(spacing: 8) {
            Text("Crop")
                .font(UXFont.captionEmphasis())
                .foregroundColor(UXColors.textSecondary)
            Text(cropSummary)
                .font(UXFont.shortcut())
                .foregroundColor(UXColors.textMuted)
            Spacer()
            Button("Full frame") {
                crop = nil
                draftCrop = nil
            }
            .font(UXFont.caption())
            .foregroundColor(crop == nil ? UXColors.textMuted : UXColors.textSecondary)
            .buttonStyle(.plain)
            .disabled(crop == nil)
            .help("Keep the whole recording")
        }
        if let image = preview {
            cropCanvas(image)
        } else {
            Text("Crop preview appears when the take finishes.")
                .font(UXFont.micro())
                .foregroundColor(UXColors.textMuted)
        }
    }

    private var cropSummary: String {
        guard let crop else { return "Full frame" }
        return "\(Int((crop.width * 100).rounded()))% x \(Int((crop.height * 100).rounded()))%"
    }

    /// Drag over the first frame to pick the crop. The dim outside the rect is
    /// the affordance; the ember border is the selection, the same language as
    /// the palette's accent bar.
    private func cropCanvas(_ image: CGImage) -> some View {
        GeometryReader { geo in
            let fit = AnnotEngine.fitRect(imageSize: CGSize(width: image.width, height: image.height),
                                          in: CGRect(origin: .zero, size: geo.size))
            ZStack {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .frame(width: fit.width, height: fit.height)
                    .position(x: fit.midX, y: fit.midY)
                if let shown = draftCrop ?? crop.map({ CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }) {
                    let rect = CGRect(x: fit.minX + shown.minX * fit.width,
                                      y: fit.minY + shown.minY * fit.height,
                                      width: shown.width * fit.width,
                                      height: shown.height * fit.height)
                    Path { path in
                        path.addRect(fit)
                        path.addRect(rect)
                    }
                    .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
                    RoundedRectangle(cornerRadius: UXRadius.xs)
                        .strokeBorder(UXColors.ember, lineWidth: 1.5)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        draftCrop = dragRect(from: value.startLocation, to: value.location, fit: fit)
                    }
                    .onEnded { value in
                        let rect = dragRect(from: value.startLocation, to: value.location, fit: fit)
                        if let built = GifEditEngine.cropRect(from: rect) {
                            crop = built
                        }
                        draftCrop = nil
                    }
            )
        }
        .frame(height: 110)
        .accessibilityElement()
        .accessibilityLabel("Crop preview")
        .accessibilityHint("Drag to choose the part of the recording to keep")
    }

    /// View coordinates to a normalized, clamped rect inside the fitted image.
    private func dragRect(from a: CGPoint, to b: CGPoint, fit: CGRect) -> CGRect {
        func norm(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(max((p.x - fit.minX) / max(fit.width, 1), 0), 1),
                    y: min(max((p.y - fit.minY) / max(fit.height, 1), 0), 1))
        }
        let p1 = norm(a)
        let p2 = norm(b)
        return CGRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y),
                      width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
    }

    /// First frame only, cheaply: a full GIF decode costs more than the crop
    /// gesture is worth, and the preview only needs the frame's shape.
    private func loadPreview() {
        guard let url = recorder.lastGIFURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            preview = nil
            return
        }
        preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    }

    private func resetRange() {
        start = 0
        end = duration
        draftCrop = nil
    }

    /// Frames and rough size for the edited result, from the same math the
    /// export uses, so the number next to the button matches the result.
    private var readout: String {
        let trimSeconds = max(0.2, end - start)
        let baseFrames = max(1, GifEditEngine.frameCount(duration: trimSeconds, fps: recorder.gifFPS))
        let rawFrames = speed == 1 ? baseFrames : Int((Double(baseFrames) / speed).rounded())
        let frames = min(max(1, rawFrames), GifEditEngine.maxFrameCeiling)
        let cropW = crop?.width ?? 1
        let cropH = crop?.height ?? 1
        let bytes = GifEditEngine.estimatedBytes(
            frames: frames,
            width: max(1, Int(Double(recorder.gifMaxWidth) * cropW)),
            aspect: recorder.lastTakeAspect * cropH / cropW)
        return "\(frames) frames · \(GifEditEngine.sizeText(bytes))"
    }
}

private struct RowGhostButton: View {
    let symbol: String
    let help: String
    var danger = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(UXFont.paneBody())
                .foregroundColor(danger ? UXColors.accentDanger.opacity(0.9)
                                        : (hovering ? UXColors.textPrimary : UXColors.textTertiary))
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .fill(hovering
                              ? (danger ? UXColors.accentDanger.opacity(0.14) : UXColors.surfaceOverlay)
                              : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct ClipboardDetailRow: View {
    let item: ClipboardItem
    /// Precomputed display data (see ClipboardItem.rowDisplay): the row
    /// renders EXCLUSIVELY from this, so one evaluation costs one bounded
    /// pass. `item` stays for identity + actions only, never for display
    /// strings (reading item.preview/kind here reintroduced 3× full-string
    /// copies per render — the scroll-lag fix).
    let display: ClipboardItem.RowDisplay
    let idx: Int
    let isSelected: Bool
    /// Hover lives HERE (@State), not on the parent: the old parent-owned
    /// hoveredClipboardIdx invalidated the whole palette body (filter +
    /// 100 row rebuilds, animated) on every pointer move — scrolling IS
    /// continuous hover churn, which is why the list couldn't scroll.
    /// Now exactly one row re-renders per hover change.
    @State private var hovering = false
    let filteredCount: Int
    @Binding var copiedText: String?
    let utilities: Utilities
    let onCopy: (ClipboardItem) -> Void
    let onTogglePin: (ClipboardItem) -> Void
    let onSnippet: (String) -> Void
    let onPlain: (ClipboardItem) -> Void
    var onPasteTransformed: ((ClipboardItem, ClipTransform) -> Void)? = nil
    let onEdit: (ClipboardItem) -> Void
    let onDelete: () -> Void
    /// Jump the pane to a send-draft destination after routing (see
    /// CommandPaletteView.navigateToSendTarget). ClipboardDetailRow is a
    /// standalone struct, so the navigator arrives as a closure, not a
    /// method (which is out of scope here).
    var onNavigateToSendTarget: ((SendTarget) -> Void)? = nil

    /// Actions appear on hover only, never pinned to the selected row, so
    /// the top (auto-selected) row doesn't wear them permanently.
    /// The trailing slot keeps one fixed width across all three states
    /// (meta / actions / copied), so nothing ever shifts.
    private var showPills: Bool { hovering }
    private var isCopied: Bool { copiedText == item.id.uuidString || copiedText == item.text }

    var body: some View {
        // Plain HStack + tap gesture: the pills are real Buttons, and a
        // Button nested inside another Button fires BOTH actions (tapping
        // Delete used to copy the row too). Buttons win over a parent tap
        // gesture, so each control now fires exactly once.
        HStack(spacing: 12) {
            badge
            Text(display.preview)
                .font(UXFont.body())
                .foregroundColor(isSelected ? Color.white : UXColors.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            ZStack(alignment: .trailing) {
                trailingMeta
                    .opacity(showPills || isCopied ? 0 : 1)
                trailingPills
                    .opacity(showPills && !isCopied ? 1 : 0)
                    .allowsHitTesting(showPills && !isCopied)
                trailingCopied
                    .opacity(isCopied ? 1 : 0)
            }
            .frame(width: 150, alignment: .trailing)
            .animation(UXAnimation.interactive, value: showPills)
            .animation(UXAnimation.interactive, value: isCopied)
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
        .background(
            RoundedRectangle(cornerRadius: UXRadius.sm)
                .fill(isSelected ? UXColors.surfaceSelected : (hovering ? UXColors.surfaceHover : Color.clear))
        )
        .contentShape(Rectangle())
        .onTapGesture { onCopy(item) }
        // Local hover (see `hovering`): instant, no withAnimation wrapper —
        // the pill fade below is scoped to this row only, so siblings never
        // re-render when the pointer moves.
        .onHover { hovering = $0 }
        // Full-row Copied wash: the green confirmation covers the entire
        // row (content dims to 0 underneath) instead of a trailing pill.
        .copiedOverlay(isShowing: isCopied)
    }

    private var badge: some View {
        let tint = isSelected ? UXColors.ember : UXColors.textTertiary
        return HStack(spacing: 4) {
            if let swatch = display.swatch {
                Circle()
                    .fill(swatch)
                    .frame(width: 9, height: 9)
                    .overlay(Circle().stroke(Color.white.opacity(0.4), lineWidth: 0.5))
            }
            Image(systemName: display.icon)
                .font(UXFont.caption())
                .foregroundColor(display.isLink ? UXColors.ember : tint)
        }
        .frame(width: 20)
    }

    private var trailingCopied: some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill")
                .font(UXFont.chatBody())
                .foregroundColor(UXColors.accentSuccess)
            Text("Copied")
                .font(UXFont.microLabel())
                .foregroundColor(UXColors.accentSuccess)
        }
        .transition(.scale.combined(with: .opacity))
    }

    private var trailingPills: some View {
        HStack(spacing: 6) {
            RowGhostButton(symbol: item.isPinned ? "pin.fill" : "pin",
                           help: item.isPinned ? "Unpin from top" : "Pin to top") { onTogglePin(item) }
            RowGhostButton(symbol: "doc.on.doc", help: "Paste (Option copies only)") { onCopy(item) }
            RowGhostButton(symbol: "doc.plaintext", help: "Paste as plain text") { onPlain(item) }
            if item.payload == .text || item.payload == .rtf {
                RowGhostButton(symbol: "pencil", help: "Edit text") { onEdit(item) }
            }
            // Image items can give up their text (audit S8): before this the
            // only route was to run Mac Vision over the screen again.
            if item.payload == .image {
                RowGhostButton(symbol: "text.viewfinder", help: "Extract text from this image") {
                    utilities.extractTextFromClipboardItem(item)
                }
            }
            if SendTarget.tempNote.accepts(item.payload) {
                Menu {
                    Button("Temp Note", systemImage: SendTarget.tempNote.icon) {
                        if utilities.sendClipboardItem(item, to: .tempNote) {
                            onNavigateToSendTarget?(.tempNote)
                        }
                    }
                    Button("New Snippet", systemImage: SendTarget.snippet.icon) {
                        if utilities.sendClipboardItem(item, to: .snippet) {
                            onNavigateToSendTarget?(.snippet)
                        }
                    }
                    Button("Auto Type draft", systemImage: SendTarget.autoType.icon) {
                        if utilities.sendClipboardItem(item, to: .autoType) {
                            onNavigateToSendTarget?(.autoType)
                        }
                    }
                    Button("Translate input", systemImage: SendTarget.translate.icon) {
                        if utilities.sendClipboardItem(item, to: .translate) {
                            onNavigateToSendTarget?(.translate)
                        }
                    }
                    Button("DevTools input", systemImage: SendTarget.devTools.icon) {
                        if utilities.sendClipboardItem(item, to: .devTools) {
                            onNavigateToSendTarget?(.devTools)
                        }
                    }
                    Divider()
                    Menu("Paste transformed") {
                        ForEach(ClipTransform.allCases) { t in
                            Button(t.displayName, systemImage: t.icon) {
                                onPasteTransformed?(item, t)
                            }
                        }
                    }
                    Button("Save as snippet", systemImage: "text.badge.plus") {
                        _ = utilities.saveClipboardItemAsSnippet(id: item.id)
                    }
                } label: {
                    Image(systemName: "paperplane")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .help("Send to…")
            } else if item.payload == .text {
                RowGhostButton(symbol: "text.badge.plus", help: "Save as snippet") { onSnippet(item.text) }
            }
            RowGhostButton(symbol: "trash", help: "Delete", danger: true, action: onDelete)
        }
    }

    private var trailingMeta: some View {
        HStack(spacing: 5) {
            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.ember)
            }
            Text(display.meta)
                .font(UXFont.shortcut())
                .foregroundColor(UXColors.textMuted)
        }
    }
}

// MARK: - Converter Result Row
/// One in-search conversion answer ("512 MB in GB"). Enter or click copies the
/// converted value; the answer is emphasized on the trailing edge like a
/// calculator readout, with an ≈ prefix whenever the rate was approximate.
private struct ConverterResultRow: View {
    let result: ConverterResult
    let isSelected: Bool
    let isCopied: Bool
    let onCopy: () -> Void

    var body: some View {
        Button(action: onCopy) {
            HStack(spacing: 12) {
                Image(systemName: result.icon)
                    .font(UXFont.body())
                    .foregroundColor(isSelected ? Color.white : UXColors.textSecondary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 1) {
                    Text(result.title)
                        .font(UXFont.body())
                        .foregroundColor(isSelected ? Color.white : UXColors.textPrimary)
                    Text(result.detail)
                        .font(UXFont.caption())
                        .foregroundColor(isSelected ? Color.white.opacity(0.6) : UXColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer()

                if isCopied {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(UXFont.chatBody())
                            .foregroundColor(UXColors.accentSuccess)
                        Text("Copied")
                            .font(UXFont.microLabel())
                            .foregroundColor(UXColors.accentSuccess)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        if result.isApproximate {
                            Text("≈")
                                .font(UXFont.body())
                                .foregroundColor(isSelected ? Color.white.opacity(0.85) : UXColors.accentWarning)
                        }
                        Text(result.answer)
                            .font(UXFont.statValue())
                            .foregroundColor(isSelected ? Color.white : UXColors.textPrimary)
                        if !result.answerSuffix.isEmpty {
                            Text(result.answerSuffix)
                                .font(UXFont.microLabel())
                                .foregroundColor(isSelected ? Color.white.opacity(0.7) : UXColors.textTertiary)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: UXLayout.resultRowHeight)
            .background(
                RoundedRectangle(cornerRadius: UXLayout.resultRowCornerRadius)
                    .fill(isSelected ? UXColors.surfaceSelected : Color.clear)
            )
            .contentShape(Rectangle())
            .uxSelectionBar(isSelected)
        }
        .buttonStyle(UXPressEffect())
    }
}

// MARK: - Models
enum SearchResult: Identifiable {
    case command(PaletteCommand)
    case spotlight(SpotlightResult)
    var id: String {
        switch self {
        case .command(let c): return "c_\(c.id)"
        case .spotlight(let s): return "s_\(s.id)"
        }
    }
}

struct SpotlightResult: Identifiable {
    let id = UUID().uuidString
    let name: String; let path: String; let type: ResultType; let icon: NSImage

    /// Backwards-compat shim: QR thumbnails now live on `QRCode` itself so
    /// model deletes can evict without depending on this view type.
    static func qrThumbnail(for code: QRCode) -> NSImage? {
        code.cachedThumbnail()
    }

    static func evictQRThumbnail(for code: QRCode) {
        QRCode.evictThumbnail(id: code.id)
    }
    
    enum ResultType {
        case application, file, systemPreference
        var label: String {
            switch self {
            case .application: return "Application"
            case .file: return "File"
            case .systemPreference: return "System Settings"
            }
        }
    }
    
    func open() {
        switch type {
        case .application, .file: NSWorkspace.shared.open(URL(fileURLWithPath: path))
        case .systemPreference:
            if let url = URL(string: "x-apple.systempreferences:\(path)") { NSWorkspace.shared.open(url) }
        }
    }
}

struct PaletteCommand: Identifiable {
    let id: String; let icon: String; let title: String; let subtitle: String
    let keywords: [String]; let category: String
    let action: (Utilities) -> Void; let statusProvider: ((Utilities) -> String)?
    let dismissAfterAction: Bool
    /// Kept out of the searchable list but still registered by id, so a hotkey
    /// or an alias already bound to it keeps working. Used for the capture
    /// modes macOS itself provides (see the screenshot pane).
    var hidden: Bool = false
    
    var searchableText: String { "\(title) \(subtitle) \(keywords.joined(separator: " "))" }

    /// Direct snap-action command factory (hide-then-fire: the palette owns
    /// focus at tap time, so the snap runs 0.4s after hide, the same settle
    /// Auto-Type waits for focus restore; refusals notify since the pane
    /// (and its inline line) is gone).
    static func snapActionCommand(id: String, title: String, action: SnapAction,
                                  keywords: [String]) -> PaletteCommand {
        PaletteCommand(id: id, icon: "rectangle.split.2x1", title: title,
            subtitle: "Snap the frontmost window",
            keywords: keywords, category: "Productivity",
            action: { u in
                CommandPaletteController.shared?.hidePalette()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    if let refusal = u.windowSnapManager.snap(action) {
                        AppNotifications.send(title: title, body: refusal.rawValue, sound: false)
                    }
                }
            },
            statusProvider: nil, dismissAfterAction: false)
    }

    /// Action commands bound to a utility's enable flag (hide-when-disabled,
    /// the same rule dock tiles get via paletteUtilityID). These ids never
    /// match a tile, so the rank filter needs the explicit map instead.
    static func utilitySection(for commandID: String) -> UtilitySection? {
        switch commandID {
        case "capture_region", "capture_window", "capture_full",
             "scroll_capture", "annotate_last", "copy_last_shot":
            return .screenshot
        case "snap_left", "snap_right", "snap_maximize", "snap_center", "snap_restore",
             "snap_topThird", "snap_bottomThird",
             "snap_topLeftSixth", "snap_topRightSixth", "snap_bottomLeftSixth", "snap_bottomRightSixth",
             "snap_moveLeft", "snap_moveRight", "snap_moveUp", "snap_moveDown":
            return .windowSnap
        case "mac_vision_capture":
            return .macVision
        case "pomodoro_toggle":
            return .pomodoro
        case "translate_clipboard", "translate_selection",
             "summarize_clipboard", "polish_clipboard":
            return .translate
        default:
            return nil
        }
    }

    /// Suppression contract (O2): a searchable-detail tile hides Spotlight
    /// + converters only while its list is on screen, i.e. results are NOT
    /// showing. Static so tests pin the truth table without a view.
    static func detailSuppressesSearch(isSearchableDetailTile: Bool, showingResults: Bool) -> Bool {
        isSearchableDetailTile && !showingResults
    }

    /// Enabled-filtered registry (hide-when-disabled for tiles AND mapped
    /// action commands). Static so tests prove the contract without a view.
    static func visibleCommands(from utilities: Utilities) -> [PaletteCommand] {
        allCommands(from: utilities).filter { cmd in
            // Hidden first: a duplicate of a system feature stays bound (its id
            // resolves in allCommands) without taking a row in the list.
            if cmd.hidden { return false }
            if let section = utilitySection(for: cmd.id) {
                return utilities.isUtilityEnabled(section)
            }
            guard let section = UtilitySection.displayOrder.first(where: { $0.paletteUtilityID == cmd.id }) else {
                return true
            }
            return utilities.isUtilityEnabled(section)
        }
    }

    /// Pure ranked pass (aliases short-circuit at 2000, then fielded
    /// command score + capped usage boost, stable on catalog order).
    /// Static so tests rank without a view; the view feeds live inputs.
    static func ranked(commands: [PaletteCommand], query: String,
                       aliases: [String: String], usage: [String: Int],
                       lastUsed: [String: Double], now: Double,
                       favorites: Set<String> = []) -> [PaletteCommand] {
        let q = query.lowercased()
        var scored: [(cmd: PaletteCommand, score: Int)] = []
        for cmd in commands {
            if aliases[cmd.id] == q {
                scored.append((cmd, 2000))
            } else if let base = SearchMatching.commandScore(query: q, title: cmd.title,
                                                             subtitle: cmd.subtitle, keywords: cmd.keywords) {
                let fav = favorites.contains(cmd.id) ? favoriteBoost : 0
                scored.append((cmd, base + usageBoost(cmd.id, usage: usage, lastUsed: lastUsed, now: now) + fav))
            }
        }
        // Sort by score descending, stable on the catalog order for ties.
        let ordered = scored.enumerated().sorted { a, b in
            a.element.score != b.element.score ? a.element.score > b.element.score : a.offset < b.offset
        }
        return ordered.map(\.element.cmd)
    }

    static func usageBoost(_ id: String, usage: [String: Int], lastUsed: [String: Double], now: Double) -> Int {
        var boost = min(usage[id] ?? 0, 20)
        if let t = lastUsed[id], now - t < 30 * 24 * 3600 {
            boost += 10
        }
        return boost
    }

    /// Favorites add a flat nudge below the smallest tier gap (~40 in the
    /// noisy region): a favorited row beats the same match, never a
    /// genuinely better one.
    static let favoriteBoost = 15

    /// Rank-memo revision: alias, favorite, and enable writes bump it so an
    /// open palette never serves a stale list (the O13 staleness).
    /// Tier-3 registered, like the usage keys it guards.
    static let settingsRevisionKey = "utilix.paletteSettingsRevision"
    static let usageKey = "utilix.paletteCommandUsage"
    static let lastUsedKey = "utilix.paletteCommandLastUsed"

    static func settingsRevision(defaults: UserDefaults = .standard) -> Int {
        defaults.integer(forKey: settingsRevisionKey)
    }

    static func bumpSettingsRevision(defaults: UserDefaults = .standard) {
        defaults.set(settingsRevision(defaults: defaults) + 1, forKey: settingsRevisionKey)
    }

    /// Wipes recorded usage (ranking memory). Favorites are explicit pins
    /// and survive; they toggle per-row via ⌘K.
    static func clearUsage(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: usageKey)
        defaults.removeObject(forKey: lastUsedKey)
        bumpSettingsRevision(defaults: defaults)
    }

    static func allCommands(from u: Utilities) -> [PaletteCommand] {
        [
            PaletteCommand(id: "keep_awake", icon: UtilitySection.keepAwake.symbolName, title: "Keep Awake", subtitle: "Prevent Mac from sleeping",
                keywords: ["caffeinate", "nosleep"], category: "System",
                action: { u in if u.isKeepAwakeActive { u.stopKeepAwake() } else { u.keepAwake(duration: .thirtyMinutes) } },
                statusProvider: { $0.isKeepAwakeActive ? "Active" : "Off" }, dismissAfterAction: false),
            PaletteCommand(id: "battery", icon: UtilitySection.batteryHealth.symbolName, title: "Battery", subtitle: "Battery health",
                keywords: ["battery", "charge"], category: "System",
                action: { _ in }, statusProvider: { "\($0.batteryPercentage)%" }, dismissAfterAction: false),
            PaletteCommand(id: "edge_glow", icon: "rectangle.lefthalf.inset.filled.arrow.left", title: "Desktop Switch", subtitle: "Screen edge desktop switching",
                keywords: ["edge", "glow", "desktop", "switch", "space"], category: "System",
                action: { $0.edgeGlowManager.toggleEdgeGlow() },
                statusProvider: { $0.edgeGlowManager.edgeGlowEnabled ? "On" : "Off" }, dismissAfterAction: false),
            PaletteCommand(id: "empty_trash", icon: UtilitySection.emptyTrash.symbolName, title: "Empty Trash", subtitle: "Delete trash items",
                keywords: ["trash", "delete"], category: "System",
                // Confirm-first like every other surface: the command has
                // no view state, so it raises trashConfirmRequested and the
                // palette converts it into the shared dialog (observed
                // below). Never executes emptyTrash() directly.
                action: { $0.trashConfirmRequested = true }, statusProvider: { "\($0.trashItemCount) items" }, dismissAfterAction: false),
            PaletteCommand(id: "toggle_dark_mode", icon: "circle.lefthalf.filled", title: "Toggle Dark Mode", subtitle: "Flip system appearance",
                keywords: ["dark", "light", "appearance", "mode"], category: "System",
                action: { _ in SystemToggles.toggleDarkMode() },
                statusProvider: { _ in SystemToggles.isDarkMode() ? "Dark" : "Light" }, dismissAfterAction: false),
            // Both Finder rows now show their state (audit ST1: the two that
            // had no pill are exactly the two whose state a user forgets), and
            // both say up front that applying it restarts Finder (audit ST2).
            PaletteCommand(id: "toggle_desktop_icons", icon: "macwindow", title: "Toggle Desktop Icons", subtitle: "Show or hide desktop icons (restarts Finder)",
                keywords: ["desktop", "icons", "finder"], category: "System",
                action: { _ in SystemToggles.toggleDesktopIcons() },
                statusProvider: { _ in SystemToggles.desktopIconsShownNow() ? "Shown" : "Hidden" },
                dismissAfterAction: false),
            PaletteCommand(id: "toggle_hidden_files", icon: "eye.slash", title: "Toggle Hidden Files", subtitle: "Show or hide dotfiles in Finder (restarts Finder)",
                keywords: ["hidden", "dotfiles", "finder"], category: "System",
                action: { _ in SystemToggles.toggleHiddenFiles() },
                statusProvider: { _ in SystemToggles.hiddenFilesShownNow() ? "Shown" : "Hidden" },
                dismissAfterAction: false),
            PaletteCommand(id: "sleep_display", icon: "moon.zzz", title: "Sleep Display", subtitle: "Turn the display off now",
                keywords: ["sleep", "display", "screen", "off"], category: "System",
                action: { _ in SystemToggles.sleepDisplay() }, statusProvider: nil, dismissAfterAction: true),
            PaletteCommand(id: "toggle_focus", icon: "moon.circle", title: "Toggle Focus", subtitle: "Flip Do Not Disturb via your shortcut",
                keywords: ["focus", "disturb", "dnd", "work"], category: "System",
                // No state pill: the only readable key describes whether the
                // Focus control is visible in Control Center, not whether a
                // Focus is on, and a wrong state is worse than none
                // (audit ST3).
                action: { _ in SystemToggles.toggleFocus() },
                statusProvider: nil, dismissAfterAction: false),
            PaletteCommand(id: "clipboard", icon: UtilitySection.clipboardHistory.symbolName, title: "Clipboard", subtitle: "Clipboard history",
                keywords: ["clipboard", "paste"], category: "Productivity",
                action: { _ in }, statusProvider: { "\($0.clipboardHistory.count) items" }, dismissAfterAction: false),
            PaletteCommand(id: "snippets", icon: UtilitySection.snippets.symbolName, title: "Snippets", subtitle: "Text snippets",
                keywords: ["snippet", "text"], category: "Productivity",
                action: { _ in }, statusProvider: { "\($0.snippets.count) saved" }, dismissAfterAction: false),
            PaletteCommand(id: "temp_note", icon: UtilitySection.tempNote.symbolName, title: "Temp Note", subtitle: "Scratch note",
                keywords: ["note", "temp"], category: "Productivity",
                action: { _ in }, statusProvider: nil, dismissAfterAction: false),
            PaletteCommand(id: "mac_vision", icon: UtilitySection.macVision.symbolName, title: "Mac Vision", subtitle: "OCR capture",
                keywords: ["ocr", "vision"], category: "Productivity",
                // Opens the dock pane: it owns the OCR options (languages,
                // line-break cleanup, last-capture preview) and pre-checks
                // availability. One-press capture lives in the command below
                // so the row has one job, like every other utility tile.
                action: { _ in },
                statusProvider: { $0.isMacVisionCapturing ? "Capturing…" : "Ready" },
                dismissAfterAction: false),
            PaletteCommand(id: "mac_vision_capture", icon: "text.viewfinder", title: "Capture Text",
                subtitle: "Select an area, recognize its text",
                keywords: ["mac vision", "ocr", "text", "recognize", "scan", "select area"],
                category: "Productivity",
                // One press arms the selector and dismisses the palette (the
                // overlay owns the screen from there) and the palette comes
                // back on the Mac Vision pane when the capture ends, so the
                // recognized text is where the user just was. A failure also
                // notifies, because the palette is away while it happens.
                action: { utilities in
                    utilities.startMacVisionCapture(dismissingSurface: {
                        CommandPaletteController.shared?.hidePalette(immediately: true)
                    }, restoringSurface: {
                        CommandPaletteController.shared?.openPalette(at: .macVision)
                    }, completion: { result in
                        utilities.reportMacVisionFailure(result)
                    })
                },
                statusProvider: nil, dismissAfterAction: true),
            PaletteCommand(id: "translate", icon: "character.bubble", title: "Translate", subtitle: "Translate, polish, summarize",
                keywords: ["translate", "language", "spanish", "polish", "summarize"], category: "Productivity",
                // Translation runs inline in the palette pane; Enter opens it.
                action: { _ in }, statusProvider: { $0.translateSession.isTranslating ? "Busy" : "Ready" }, dismissAfterAction: false),
            PaletteCommand(id: "translate_clipboard", icon: "character.bubble", title: "Translate Clipboard", subtitle: "Translate the clipboard now",
                keywords: ["translate", "clipboard", "paste"], category: "Productivity",
                action: {
                    $0.runTranslateCommand(text: NSPasteboard.general.string(forType: .string) ?? "",
                                           mode: .translate)
                }, statusProvider: nil, dismissAfterAction: false),
            PaletteCommand(id: "translate_selection", icon: "character.bubble", title: "Translate Selection", subtitle: "Grab and translate the selection",
                keywords: ["translate", "selection", "grab"], category: "Productivity",
                action: {
                    $0.runTranslateCommand(text: TranslateEngine.grabSelectedText()
                        ?? TranslateEngine.grabViaCopy() ?? "", mode: .translate)
                }, statusProvider: nil, dismissAfterAction: false),
            PaletteCommand(id: "summarize_clipboard", icon: "text.quote", title: "Summarize Clipboard", subtitle: "Summarize the clipboard now",
                keywords: ["summarize", "summary", "clipboard", "tldr"], category: "Productivity",
                action: {
                    $0.runTranslateCommand(text: NSPasteboard.general.string(forType: .string) ?? "",
                                           mode: .summarize)
                }, statusProvider: nil, dismissAfterAction: false),
            PaletteCommand(id: "polish_clipboard", icon: "wand.and.stars", title: "Polish Clipboard", subtitle: "Polish the clipboard text",
                keywords: ["polish", "rewrite", "clipboard", "grammar"], category: "Productivity",
                action: {
                    $0.runTranslateCommand(text: NSPasteboard.general.string(forType: .string) ?? "",
                                           mode: .polish)
                }, statusProvider: nil, dismissAfterAction: false),
            PaletteCommand(id: "dev_format_json", icon: "curlybraces", title: "Format JSON", subtitle: "Format clipboard JSON",
                keywords: ["json", "format", "pretty"], category: "Developer",
                action: { $0.runDevToolOnClipboard(toolID: "json_format") }, statusProvider: nil, dismissAfterAction: true),
            PaletteCommand(id: "dev_hash", icon: "number.square", title: "Hash Clipboard", subtitle: "SHA-256 of clipboard text",
                keywords: ["hash", "sha256", "checksum", "clipboard"], category: "Developer",
                action: { $0.runDevToolOnClipboard(toolID: "sha256") }, statusProvider: nil, dismissAfterAction: true),
            PaletteCommand(id: "dev_uuid", icon: "number.square", title: "New UUID", subtitle: "Generate v4 and copy",
                keywords: ["uuid", "guid", "identifier", "generate"], category: "Developer",
                action: { $0.runDevToolOnClipboard(toolID: "uuid4") }, statusProvider: nil, dismissAfterAction: true),
            PaletteCommand(id: "dev_jwt", icon: "ticket", title: "Decode JWT", subtitle: "Decode clipboard token",
                keywords: ["jwt", "token", "decode", "clipboard"], category: "Developer",
                action: { $0.runDevToolOnClipboard(toolID: "jwt_decode") }, statusProvider: nil, dismissAfterAction: true),
            PaletteCommand(id: "dev_base64", icon: "lock.doc", title: "Decode Base64", subtitle: "Decode clipboard text",
                keywords: ["base64", "decode", "clipboard", "encode"], category: "Developer",
                action: { $0.runDevToolOnClipboard(toolID: "base64_decode") }, statusProvider: nil, dismissAfterAction: true),
            PaletteCommand(id: "dev_totp", icon: "timer", title: "TOTP Code", subtitle: "Code from clipboard secret",
                keywords: ["totp", "2fa", "otp", "code", "authenticator"], category: "Developer",
                action: { $0.runDevToolOnClipboard(toolID: "totp") }, statusProvider: nil, dismissAfterAction: true),
            PaletteCommand(id: "window_snap", icon: "rectangle.split.2x1", title: "Window Snap", subtitle: "Tile halves, thirds, maximize",
                keywords: ["window", "snap", "tile", "halves", "maximize", "display"], category: "Productivity",
                // Snapping runs inline in the palette pane; Enter opens it.
                action: { _ in }, statusProvider: { $0.windowSnapManager.statusText }, dismissAfterAction: false),
            // Direct snap actions (keyboard-first, Rectangle parity): the
            // palette is frontmost at tap time, so hide first and fire
            // after focus settles — snap must never tile our own window.
            // The pane is gone on refusal, so refusals notify instead of
            // setting the manager's inline line.
            Self.snapActionCommand(id: "snap_left", title: "Snap Left", action: .leftHalf,
                                   keywords: ["snap", "tile", "left", "half"]),
            Self.snapActionCommand(id: "snap_right", title: "Snap Right", action: .rightHalf,
                                   keywords: ["snap", "tile", "right", "half"]),
            Self.snapActionCommand(id: "snap_maximize", title: "Snap Maximize", action: .maximize,
                                   keywords: ["snap", "maximize", "fullscreen", "zoom"]),
            Self.snapActionCommand(id: "snap_center", title: "Snap Center", action: .center,
                                   keywords: ["snap", "center", "middle"]),
            Self.snapActionCommand(id: "snap_restore", title: "Snap Restore", action: .restore,
                                   keywords: ["snap", "restore", "undo", "back"]),
            // Phase 1C: the sixths, the top/bottom thirds, and the move-edge
            // family, searchable here (pane + automation cover them too).
            // None ships a key; a user can record one on the Shortcuts tab,
            // which is the same opt-in rule every command in this list has.
            Self.snapActionCommand(id: "snap_topThird", title: "Snap Top Third", action: .topThird,
                                   keywords: ["snap", "tile", "third", "top"]),
            Self.snapActionCommand(id: "snap_bottomThird", title: "Snap Bottom Third", action: .bottomThird,
                                   keywords: ["snap", "tile", "third", "bottom"]),
            Self.snapActionCommand(id: "snap_topLeftSixth", title: "Snap Top Left Sixth", action: .topLeftSixth,
                                   keywords: ["snap", "tile", "sixth", "top", "left"]),
            Self.snapActionCommand(id: "snap_topRightSixth", title: "Snap Top Right Sixth", action: .topRightSixth,
                                   keywords: ["snap", "tile", "sixth", "top", "right"]),
            Self.snapActionCommand(id: "snap_bottomLeftSixth", title: "Snap Bottom Left Sixth", action: .bottomLeftSixth,
                                   keywords: ["snap", "tile", "sixth", "bottom", "left"]),
            Self.snapActionCommand(id: "snap_bottomRightSixth", title: "Snap Bottom Right Sixth", action: .bottomRightSixth,
                                   keywords: ["snap", "tile", "sixth", "bottom", "right"]),
            Self.snapActionCommand(id: "snap_moveLeft", title: "Move Window Left", action: .moveLeft,
                                   keywords: ["snap", "move", "window", "left", "edge"]),
            Self.snapActionCommand(id: "snap_moveRight", title: "Move Window Right", action: .moveRight,
                                   keywords: ["snap", "move", "window", "right", "edge"]),
            Self.snapActionCommand(id: "snap_moveUp", title: "Move Window Up", action: .moveUp,
                                   keywords: ["snap", "move", "window", "up", "top", "edge"]),
            Self.snapActionCommand(id: "snap_moveDown", title: "Move Window Down", action: .moveDown,
                                   keywords: ["snap", "move", "window", "down", "bottom", "edge"]),
            PaletteCommand(id: "calendar", icon: "calendar", title: "Calendar", subtitle: "Upcoming meetings + join",
                keywords: ["calendar", "meetings", "events", "join", "zoom", "meet"], category: "Productivity",
                // The glance list is inline in the palette pane; Enter opens it.
                action: { _ in },
                statusProvider: {
                    if $0.calendarAccessDenied { return "Needs access" }
                    if let live = $0.upcomingMeetings.first(where: { $0.isLive }) { return "Now: \(live.title.prefix(20))" }
                    return MeetingAgenda.nextLiveOrUpcoming($0.upcomingMeetings).map { CalendarMeetings.countdownText(for: $0) } ?? "No events"
                }, dismissAfterAction: false),
            PaletteCommand(id: "screenshot", icon: UtilitySection.screenshot.symbolName, title: "Screenshot", subtitle: "Multi-snap, scroll capture, annotate",
                keywords: ["screenshot", "capture", "annotate", "scroll", "pin"], category: "Productivity",
                // Inline pane; Enter opens it (navigation by dock-tile id match).
                action: { _ in }, statusProvider: { $0.screenshotStatus }, dismissAfterAction: false),
            // The multi-shot entry point keeps the id `capture_region`, so a
            // hotkey already bound to it still fires; the title is the workflow
            // the feature is actually for (macOS itself has plain region
            // capture in ⌘⇧4).
            PaletteCommand(id: "capture_region", icon: "rectangle.stack.badge.plus", title: "Multi-Snap",
                subtitle: "Capture an area, then combine more on the same image",
                keywords: ["screenshot", "capture", "region", "area", "select", "multi", "snap", "combine", "merge", "compose"],
                category: "Productivity",
                action: { $0.startScreenshot(mode: .region) }, statusProvider: nil, dismissAfterAction: true),
            // Window and full-screen capture live in macOS (⌘⇧4 then Space,
            // ⌘⇧3 / ⌘⇧5). Kept registered for existing hotkeys, hidden from the
            // list so the palette is not a second copy of the system toolbar.
            PaletteCommand(id: "capture_window", icon: "macwindow", title: "Capture Window", subtitle: "Same as macOS ⌘⇧4 then Space",
                keywords: ["screenshot", "capture", "window"], category: "Productivity",
                action: { $0.startScreenshot(mode: .window) }, statusProvider: nil,
                dismissAfterAction: true, hidden: true),
            PaletteCommand(id: "capture_full", icon: "display", title: "Capture Full Screen", subtitle: "Same as macOS ⌘⇧3",
                keywords: ["screenshot", "capture", "fullscreen", "display", "screen"], category: "Productivity",
                action: { $0.startScreenshot(mode: .fullScreen) }, statusProvider: nil,
                dismissAfterAction: true, hidden: true),
            // The subtitle describes what the user gets (one long shot) rather
            // than who scrolls: the old "Select an area — it scrolls itself" was
            // an unconditional promise, and without the grant to post scroll
            // events the user is the one who scrolls. The overlay's own hint
            // says which of the two this session will be.
            PaletteCommand(id: "scroll_capture", icon: "scroll", title: "Scrolling Capture", subtitle: "One long shot of a page or terminal",
                keywords: ["screenshot", "scroll", "long", "stitch", "capture", "extend", "long screenshot"], category: "Productivity",
                action: { $0.startScrollCapture() }, statusProvider: nil, dismissAfterAction: true),
            // Both last-shot rows say when there is no shot to act on, and the
            // annotate action reports its refusal instead of dismissing onto a
            // no-op (audit SC2: after a relaunch both were offered and one was
            // silent).
            PaletteCommand(id: "annotate_last", icon: "pencil", title: "Annotate Last Shot", subtitle: "Reopen the last capture",
                keywords: ["screenshot", "annotate", "last", "edit"], category: "Productivity",
                action: { u in
                    if !u.annotateLastScreenshot() {
                        AppNotifications.send(title: "Annotate Last Shot",
                                              body: u.screenshotStatus,
                                              sound: false)
                    }
                },
                statusProvider: { $0.hasLastShot ? "Ready" : "No shot yet" },
                dismissAfterAction: true),
            PaletteCommand(id: "copy_last_shot", icon: "doc.on.doc", title: "Copy Last Shot", subtitle: "Last capture to clipboard",
                keywords: ["screenshot", "copy", "last", "clipboard"], category: "Productivity",
                action: { u in
                    if !u.copyLastScreenshot() {
                        AppNotifications.send(title: "Copy Last Shot", body: "No shot yet, capture something first.", sound: false)
                    }
                },
                statusProvider: { $0.hasLastShot ? "Ready" : "No shot yet" },
                dismissAfterAction: true),
            PaletteCommand(id: "screen_ruler", icon: UtilitySection.screenRuler.symbolName, title: "Screen Ruler", subtitle: "Measure anything on screen",
                keywords: ["ruler", "measure", "pixels", "distance", "size"], category: "Productivity",
                action: { _ in },
                statusProvider: {
                    if $0.isRulerActive { return "Measuring…" }
                    return $0.lastRulerMeasurement ?? "Ready"
                }, dismissAfterAction: false),
            PaletteCommand(id: "system_monitor", icon: UtilitySection.systemMonitor.symbolName, title: "System", subtitle: "CPU, memory, disk, network",
                keywords: ["system", "monitor", "cpu", "memory", "ram", "disk", "processes", "thermal"], category: "System",
                action: { _ in },
                statusProvider: {
                    if let cpu = $0.sysCPUPercent { return "\(Int(cpu))% CPU" }
                    return "Ready"
                }, dismissAfterAction: false),
            PaletteCommand(id: "gif_recorder", icon: "film", title: "GIF Recorder", subtitle: "Silent 15s screen capture",
                keywords: ["gif", "record", "screen", "capture", "video"], category: "Productivity",
                // Recording runs inline in the palette pane; Enter opens it.
                action: { _ in },
                statusProvider: {
                    if $0.screenRecorder.isRecording { return "● \($0.screenRecorder.elapsedText)" }
                    return $0.screenRecorder.lastGIFURL == nil ? "Ready" : "Saved"
                }, dismissAfterAction: false),
            PaletteCommand(id: "network", icon: "network", title: "Network", subtitle: "IP & connectivity",
                keywords: ["network", "wifi", "ip"], category: "Network",
                action: { _ in }, statusProvider: { $0.localIP }, dismissAfterAction: false),
            PaletteCommand(id: "default_browser", icon: UtilitySection.defaultBrowser.symbolName, title: "Default Browser", subtitle: "Choose which browser opens links",
                keywords: ["browser", "safari", "chrome"], category: "System",
                action: { _ in }, statusProvider: { $0.currentDefaultBrowser ?? "?" }, dismissAfterAction: false),
            PaletteCommand(id: "qr", icon: "qrcode", title: "QR Generator", subtitle: "Create + scan QR codes",
                keywords: ["qr", "code", "scan", "decode", "wifi"], category: "Productivity",
                // QR generation is inline in the palette pane; Enter selects
                // the pane (this action is unreachable while enabled).
                action: { _ in }, statusProvider: { "\($0.qrCodes.count) codes" }, dismissAfterAction: false),
            PaletteCommand(id: "file", icon: "arrow.down.circle", title: "File Compressor", subtitle: "Shrink images and PDFs",
                keywords: ["compress", "file", "pdf", "image"], category: "Productivity",
                // Compression is inline in the palette pane; Enter selects the
                // pane (this action is unreachable while enabled).
                action: { _ in }, statusProvider: { "\($0.compressedFiles.count) files" }, dismissAfterAction: false),
            PaletteCommand(id: "batch_rename", icon: "textformat.abc", title: "Batch Rename", subtitle: "Rename files by pattern, with undo",
                keywords: ["rename", "batch", "files", "pattern", "regex"], category: "Productivity",
                // Renaming is inline in the palette pane; Enter selects the
                // pane (this action is unreachable while enabled).
                action: { _ in }, statusProvider: { $0.renameBatches.isEmpty ? "Ready" : "\($0.renameBatches.count) logged" }, dismissAfterAction: false),
            PaletteCommand(id: "auto_typing", icon: "text.cursor", title: "Auto Typing", subtitle: "Type clipboard content automatically",
                keywords: ["type", "typing", "paste"], category: "Productivity",
                action: { $0.autoTypingManager.startTypingFromClipboard() }, statusProvider: { $0.autoTypingManager.isTyping ? "Typing..." : "Ready" }, dismissAfterAction: true),
            PaletteCommand(id: "public_ip", icon: "globe", title: "Public IP", subtitle: "External IP address",
                keywords: ["public", "ip", "external"], category: "Network",
                action: { _ in }, statusProvider: { $0.publicIP }, dismissAfterAction: false),
            PaletteCommand(id: "speed_test", icon: "speedometer", title: "Speed Test", subtitle: "Measure internet speed",
                keywords: ["speed", "test", "internet"], category: "Network",
                action: { $0.runSpeedTest() }, statusProvider: { $0.lastSpeedTest }, dismissAfterAction: false),
            PaletteCommand(id: "emoji", icon: "face.smiling", title: "Emoji", subtitle: "Find and copy emoji",
                keywords: ["emoji", "symbol", "smiley", "emoticon", "face"], category: "Productivity",
                action: { _ in }, statusProvider: { _ in "\(EmojiCatalog.count) symbols" }, dismissAfterAction: false),
            PaletteCommand(id: "dev_tools", icon: "curlybraces", title: "Dev Tools", subtitle: "Format, encode, hash, count text",
                keywords: ["json", "base64", "hash", "format", "encode", "decode", "md5", "sha"], category: "Developer",
                action: { _ in }, statusProvider: nil, dismissAfterAction: false),
            PaletteCommand(id: "color_picker", icon: "eyedropper", title: "Color Picker", subtitle: "Pick any color from your screen",
                keywords: ["color", "colour", "picker", "hex", "eyedropper", "rgb", "sample"], category: "Productivity",
                action: { _ in }, statusProvider: { "\($0.colorPickerHistory.count) colors" }, dismissAfterAction: false),
            PaletteCommand(id: "pomodoro", icon: "timer", title: "Pomodoro", subtitle: "Focus timer with breaks",
                keywords: ["timer", "focus", "pomodoro", "break", "countdown"], category: "Productivity",
                action: { _ in }, statusProvider: { $0.pomodoro.statusText }, dismissAfterAction: false),
            PaletteCommand(id: "pomodoro_toggle", icon: "playpause", title: "Start/Pause Pomodoro", subtitle: "Toggle the focus timer",
                keywords: ["timer", "pomodoro", "start", "pause", "toggle", "focus"], category: "Productivity",
                action: { $0.pomodoro.toggle() }, statusProvider: { $0.pomodoro.statusText }, dismissAfterAction: false),
            // In-app intake: the "Report a Bug" command opens the compact
            // bug popover right in the palette (footer bug icon is the
            // mouse path; this is the keyboard path). id must NOT collide
            // with a paletteUtilityID (no pane to pin — runPaletteCommand's
            // contains-check routes unknown ids to the action).
            // dismissAfterAction is false: the popover lives IN this
            // window, dismissing would kill it the same tick it opens.
            PaletteCommand(id: "report_bug", icon: "exclamationmark.bubble", title: "Report a Bug", subtitle: "File a bug without leaving the app",
                keywords: ["bug", "report", "issue", "feedback", "broken", "help"], category: "Productivity",
                action: { _ in
                    FeatureRouter.post(.openFeedbackPopover)
                }, statusProvider: nil, dismissAfterAction: false),
        ]
    }
}

// MARK: - Horizontal Page Swipe Catcher
// Turns trackpad / mouse horizontal swipes over the palette into page drags.
// A local monitor observes .scrollWheel so the swipe works anywhere on the
// page (including over the chat input); vertical scrolling is never touched.
struct HorizontalPageSwipeCatcher: NSViewRepresentable {
    var pageWidth: CGFloat = 800
    var onProgress: (CGFloat) -> Void
    var onEnded: (CGFloat, Bool) -> Void

    func makeNSView(context: Context) -> SwipeCatcherView {
        let view = SwipeCatcherView()
        view.pageWidth = pageWidth
        view.onProgress = onProgress
        view.onEnded = onEnded
        return view
    }

    func updateNSView(_ view: SwipeCatcherView, context: Context) {
        view.pageWidth = pageWidth
        view.onProgress = onProgress
        view.onEnded = onEnded
    }

    static func dismantleNSView(_ view: SwipeCatcherView, coordinator: ()) {
        view.teardownMonitor()
    }

    class SwipeCatcherView: NSView {
        var pageWidth: CGFloat = 800
        var onProgress: ((CGFloat) -> Void)?
        var onEnded: ((CGFloat, Bool) -> Void)?
        private var monitor: Any?
        // SpacesRail method: the axis is decided ONCE per gesture, at the
        // first meaningful movement, and never re-evaluated. A gesture that
        // acquires a vertical component mid-travel stays claimed, otherwise
        // the pager stops dead mid-swipe and the tail goes to the scroll view
        // underneath. Claimed events return nil so inner scroll views can
        // never steal or cancel the gesture.
        private var isTracking = false
        private var axisDecidedVertical = false
        private var accumulated: CGFloat = 0
        private var gestureStartTime: CFTimeInterval = 0
        private var pendingFinalize: DispatchWorkItem?
        /// Momentum coast after a settle: swallowed so it can't scroll the
        /// view underneath once the page has flipped.
        private var swallowingCoast = false
        /// Recent (time, accumulated) samples for release-velocity flicks.
        private var velocitySamples: [(CFTimeInterval, CGFloat)] = []

        /// Horizontal page swipes should always follow the fingers.
        /// NSEvent reports scroll deltas in "content" terms in both scroll
        /// settings: with natural scrolling OFF a leftward finger swipe yields
        /// a positive delta, with natural ON the sign flips the other way.
        /// Either way the sign is opposite to the finger, so we invert it once
        /// and the page then moves exactly under the fingers.
        private func fingerAlignedDelta(_ event: NSEvent) -> CGFloat {
            -event.scrollingDeltaX
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitorIfNeeded()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                // Some scroll events reach the monitor before a window is
                // assigned, so accept window-less events too, only reject ones
                // that clearly belong to another of the app's windows.
                guard let self = self,
                      let ownWindow = self.window,
                      ownWindow.isVisible,
                      event.window == nil || event.window === ownWindow else { return event }

                let deltaX = self.fingerAlignedDelta(event)
                let deltaY = event.scrollingDeltaY
                let phase = event.phase
                let momentum = event.momentumPhase
                let hasFingerPhase = !phase.isEmpty
                let hasMomentum = !momentum.isEmpty

                // A fresh finger touch always starts a fresh decision, even if
                // a momentum coast was still being swallowed.
                if hasFingerPhase && phase == .began {
                    self.swallowingCoast = false
                    self.isTracking = false
                    self.axisDecidedVertical = false
                    self.accumulated = 0
                    self.velocitySamples = []
                    self.gestureStartTime = CACurrentMediaTime()
                }

                // Momentum coast after a settle: swallow it whole so the page
                // underneath never scrolls as an aftershock of the swipe.
                if hasMomentum && self.swallowingCoast && !self.isTracking {
                    if momentum == .ended || momentum == .cancelled {
                        self.swallowingCoast = false
                    }
                    return nil
                }

                // Momentum is the tail of a flick, not a new gesture: it must
                // not move the page (settle already ran on finger lift) and
                // must not reach the views underneath.
                if hasMomentum && self.isTracking {
                    if momentum == .ended || momentum == .cancelled {
                        self.swallowingCoast = true
                        self.resetTracking()
                    }
                    return nil
                }
                if hasMomentum {
                    return event
                }

                // Finger-driven portion. The axis decision happens once, on
                // the first meaningful movement of the gesture.
                if hasFingerPhase {
                    switch phase {
                    case .began:
                        return event
                    case .changed:
                        // Decided vertical: the whole gesture belongs to the
                        // scroll views underneath, pass everything through.
                        if self.axisDecidedVertical { return event }
                        if !self.isTracking {
                            // Only claim swipes that start inside the pages
                            // region, footer/drag-bar scrolls pass through.
                            guard self.pointerInside(event),
                                  self.decideAxis(deltaX: deltaX, deltaY: deltaY) else {
                                return event
                            }
                            if !self.isTracking {
                                // Decided vertical: this whole gesture belongs
                                // to the scroll views. Re-decide on lift.
                                return event
                            }
                        }
                        self.accumulated += deltaX
                        self.recordVelocitySample()
                        if abs(self.accumulated) > 1 { self.onProgress?(self.accumulated) }
                        return nil
                    case .ended:
                        if self.isTracking {
                            self.finishGesture()
                            return nil
                        }
                        self.resetGesture()
                        return event
                    case .cancelled:
                        // Claimed events can't be stolen anymore, but settle
                        // what we have rather than dropping a real swipe.
                        if self.isTracking {
                            self.finishGesture()
                            return nil
                        }
                        self.resetGesture()
                        return event
                    default:
                        return event
                    }
                }

                // Phase-less deltas (wheel mouse): no gesture framing, so
                // decide per event and stand in a short trailing timer for the
                // unobservable end. Vertical wheels always pass through.
                guard abs(deltaX) > abs(deltaY) * 1.5, abs(deltaX) > 0.5 else {
                    return event
                }
                if !self.pointerInside(event) { return event }
                if !self.isTracking {
                    self.isTracking = true
                    self.accumulated = 0
                    self.velocitySamples = []
                    self.gestureStartTime = CACurrentMediaTime()
                }
                self.accumulated += deltaX
                self.recordVelocitySample()
                if abs(self.accumulated) > 1 { self.onProgress?(self.accumulated) }
                self.scheduleMouseFinalize()
                return nil
            }
        }

        /// Decides the gesture axis once. Returns true when tracking started
        /// (horizontal, pointer inside, claimed). Vertical decisions and
        /// undecided micro-movements return false and pass the event through.
        private func decideAxis(deltaX: CGFloat, deltaY: CGFloat) -> Bool {
            guard abs(deltaX) > 0.5 || abs(deltaY) > 0.5 else { return false }
            guard abs(deltaX) > abs(deltaY) * 1.5, abs(deltaX) > 0.5 else {
                axisDecidedVertical = true
                return false
            }
            isTracking = true
            gestureStartTime = CACurrentMediaTime()
            return true
        }

        private func pointerInside(_ event: NSEvent) -> Bool {
            guard window != nil else { return false }
            let point = convert(event.locationInWindow, from: nil)
            return bounds.contains(point)
        }

        private func recordVelocitySample() {
            let now = CACurrentMediaTime()
            velocitySamples.append((now, accumulated))
            if velocitySamples.count > 8 { velocitySamples.removeFirst() }
        }

        /// Release velocity over roughly the last 120ms of the gesture.
        private func releaseVelocity() -> CGFloat {
            let now = CACurrentMediaTime()
            let recent = velocitySamples.filter { now - $0.0 <= 0.12 }
            guard let first = recent.first, let last = recent.last,
                  last.0 > first.0 else { return 0 }
            return (last.1 - first.1) / CGFloat(last.0 - first.0)
        }

        /// A wheel mouse produces no observable gesture end, so finalize after
        /// a short idle gap. Trackpad gestures settle on finger lift instead ,
        /// a timer there is what used to cut slow swipes off mid-travel.
        private func scheduleMouseFinalize() {
            pendingFinalize?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self, self.isTracking else { return }
                self.finishGesture()
            }
            pendingFinalize = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
        }

        private func finishGesture() {
            pendingFinalize?.cancel()
            pendingFinalize = nil
            let total = accumulated
            let elapsed = CACurrentMediaTime() - gestureStartTime
            let velocity = releaseVelocity()
            // A flick is release speed, not just elapsed time: fast deliberate
            // swipes commit on short travel, slow drags never do.
            let flicked = (abs(velocity) > 900 && abs(total) > 8)
                || (elapsed > 0 && elapsed < 0.22 && abs(total) > 10)
            resetTracking()
            swallowingCoast = true
            onEnded?(total, flicked)
        }

        private func resetTracking() {
            isTracking = false
            accumulated = 0
            velocitySamples = []
        }

        private func resetGesture() {
            isTracking = false
            axisDecidedVertical = false
            accumulated = 0
            velocitySamples = []
        }

        private func removeMonitorIfNeeded() {
            if let monitor = monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        /// Called from dismantleNSView so the monitor never outlives the view.
        func teardownMonitor() {
            pendingFinalize?.cancel()
            pendingFinalize = nil
            removeMonitorIfNeeded()
        }

        deinit {
            removeMonitorIfNeeded()
        }

        override func removeFromSuperview() {
            removeMonitorIfNeeded()
            super.removeFromSuperview()
        }
    }
}

// MARK: - Keyboard Handler
struct KeyboardNavigationHandler: NSViewRepresentable {
    var isEnabled: Bool
    /// True while the palette search field holds focus. Tab toggles Search ⇄
    /// AI only then (or when no text control is focused) so ⇥ traverses
    /// snippet/QR/note form fields instead of flipping pages mid-typing.
    var searchFieldFocused: Bool = false
    /// True while the AI page is showing. Bare ← steps back to Search then
    /// (never from text: the composer keeps its arrows while typing).
    var isAIMode: Bool = false
    /// True only in neutral Search chrome (detail pane, no sidebar focus, no
    /// query typing, no ⌘K menu): bare → flips forward to AI. Everywhere
    /// else → keeps its legacy meaning (caret, slider, sidebar).
    var wantsForwardOnRightArrow: Bool = false
    var onArrowUp: () -> Void; var onArrowDown: () -> Void
    var onArrowLeft: () -> Void; var onArrowRight: () -> Void
    var onEnter: () -> Void; var onEscape: () -> Void; var onTab: () -> Void
    var onGoBack: () -> Void; var onGoForward: () -> Void
    var onDelete: () -> Void; var onActionMenu: () -> Void

    func makeNSView(context: Context) -> KeyCatcherView {
        let v = KeyCatcherView()
        v.isEnabled = isEnabled
        v.searchFieldFocused = searchFieldFocused
        v.isAIMode = isAIMode
        v.wantsForwardOnRightArrow = wantsForwardOnRightArrow
        v.onArrowUp = onArrowUp; v.onArrowDown = onArrowDown
        v.onArrowLeft = onArrowLeft; v.onArrowRight = onArrowRight
        v.onEnter = onEnter; v.onEscape = onEscape; v.onTab = onTab
        v.onGoBack = onGoBack; v.onGoForward = onGoForward
        v.onDelete = onDelete; v.onActionMenu = onActionMenu; return v
    }
    func updateNSView(_ v: KeyCatcherView, context: Context) {
        v.isEnabled = isEnabled
        v.searchFieldFocused = searchFieldFocused
        v.isAIMode = isAIMode
        v.wantsForwardOnRightArrow = wantsForwardOnRightArrow
        v.onArrowUp = onArrowUp; v.onArrowDown = onArrowDown
        v.onArrowLeft = onArrowLeft; v.onArrowRight = onArrowRight
        v.onEnter = onEnter; v.onEscape = onEscape; v.onTab = onTab
        v.onGoBack = onGoBack; v.onGoForward = onGoForward
        v.onDelete = onDelete; v.onActionMenu = onActionMenu
    }
    
    class KeyCatcherView: NSView {
        var isEnabled: Bool = true
        var searchFieldFocused: Bool = false
        var isAIMode: Bool = false
        var wantsForwardOnRightArrow: Bool = false
        var onArrowUp: (() -> Void)?; var onArrowDown: (() -> Void)?
        var onArrowLeft: (() -> Void)?; var onArrowRight: (() -> Void)?
        var onEnter: (() -> Void)?; var onEscape: (() -> Void)?; var onTab: (() -> Void)?
        var onGoBack: (() -> Void)?; var onGoForward: (() -> Void)?
        var onDelete: (() -> Void)?; var onActionMenu: (() -> Void)?
        private var monitor: Any?

        /// True while the key window's first responder is a multiline editor
        /// Single taxonomy for "typing": NSText covers NSTextView AND single-line
        /// TextField field editors (the old NSTextView-only check let Title /
        /// Abbreviation / QR-title / find-replace fields steal arrows+Enter).
        private func isTextEditing() -> Bool {
            guard let responder = NSApp.keyWindow?.firstResponder else { return false }
            return responder is NSText
        }

        private func isSliderFocused() -> Bool {
            NSApp.keyWindow?.firstResponder is NSSlider
        }
        
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self = self else { return e }
                // Only intercept keys while the palette is actually on screen and
                // focused, the panel is hidden with orderOut(), which does not
                // remove this view from its superview, and other windows of this
                // app must keep their own keyboard handling.
                // Accept window-less key events as well; only reject ones that
                // clearly belong to another of the app's windows.
                guard let ownWindow = self.window,
                      ownWindow.isVisible,
                      e.window == nil || e.window === ownWindow else { return e }

                // ⌘[ / ⌘] (plus ⌘← / ⌘→ aliases), page back/forward. Never
                // from text fields (⌘[ has text/system meaning there).
                if e.modifierFlags.contains(.command) {
                    let chars = e.charactersIgnoringModifiers?.lowercased()
                    if e.keyCode == 33 || chars == "[" || e.keyCode == 123 {
                        if NSApp.keyWindow?.firstResponder is NSText { return e }
                        self.onGoBack?(); return nil
                    }
                    if e.keyCode == 30 || chars == "]" || e.keyCode == 124 {
                        if NSApp.keyWindow?.firstResponder is NSText { return e }
                        self.onGoForward?(); return nil
                    }
                }

                // ⌘K actions menu (Raycast-style), works in both modes and
                // from text fields (it acts on the selection, not the field).
                if e.modifierFlags.contains(.command) && e.keyCode == 40 {
                    self.onActionMenu?(); return nil
                }

                // ⇥ toggles Search ⇄ AI, except while typing in a form
                // field, where Tab must traverse (snippet/QR/note inputs).
                // From the search field (or with no text focus) it flips pages.
                if e.keyCode == 48 {
                    let firstResponder = NSApp.keyWindow?.firstResponder
                    if searchFieldFocused || !(firstResponder is NSText) {
                        self.onTab?(); return nil
                    }
                    return e
                }

                // ← in AI mode steps back to Search (chat composer keeps
                // its arrows while typing: NSText always passes through).
                if e.keyCode == 123 && self.isAIMode {
                    if NSApp.keyWindow?.firstResponder is NSText { return e }
                    self.onGoBack?(); return nil
                }

                // The rest only applies in Search mode; in AI mode arrow/Enter
                // keys belong to the chat composer.
                guard self.isEnabled else { return e }

                // ⌫ deletes the selected row, never from text fields (search,
                // snippet/QR/note inputs keep their key) and never from
                // sliders (the old code deleted a clipboard row while
                // dragging a slider, data loss).
                if e.keyCode == 51 {
                    let r = NSApp.keyWindow?.firstResponder
                    if r is NSText || r is NSSlider { return e }
                    self.onDelete?(); return nil
                }

                // Multiline editors and sliders keep arrows/enter for
                // themselves (note body, snippet content, quality sliders).
                if isTextEditing() || isSliderFocused() {
                    switch e.keyCode {
                    case 123, 124, 125, 126, 36: return e
                    default: break
                    }
                }

                switch e.keyCode {
                case 123: self.onArrowLeft?(); return nil
                case 124:
                    // Bare → flips forward to AI, but ONLY in neutral Search
                    // chrome (detail pane, no sidebar focus, no query typing,
                    // no ⌘K menu). Text caret, sliders, sidebar, and the
                    // results list keep their legacy → behavior.
                    if self.wantsForwardOnRightArrow { self.onGoForward?(); return nil }
                    self.onArrowRight?(); return nil
                case 125: self.onArrowDown?(); return nil
                case 126: self.onArrowUp?(); return nil
                case 36: self.onEnter?(); return nil
                case 53: self.onEscape?(); return nil
                default: return e
                }
            }
        }
        override func removeFromSuperview() {
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            super.removeFromSuperview()
        }
    }
}

// MARK: - Edge Glow Configuration
struct EdgeGlowTheme: Identifiable {
    let name: String
    let colors: [Color]
    let nsColor: NSColor
    var id: String { name }
    var gradient: LinearGradient {
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static let presets: [EdgeGlowTheme] = [
        EdgeGlowTheme(name: "Cyber Violet", colors: [.purple, .blue], nsColor: .systemPurple),
        EdgeGlowTheme(name: "Aurora Sunset", colors: [.orange, .red], nsColor: .systemOrange),
        EdgeGlowTheme(name: "Toxic Forest", colors: [.green, .teal], nsColor: .systemGreen),
        EdgeGlowTheme(name: "Ice Blizzard", colors: [.blue, .cyan], nsColor: .systemBlue)
    ]
}

enum EdgeGlowWidth: String, CaseIterable {
    case thin = "Thin"
    case medium = "Medium"
    case thick = "Thick"
    case ultra = "Ultra"

    var thickness: CGFloat {
        switch self {
        case .thin: return 4
        case .medium: return 8
        case .thick: return 14
        case .ultra: return 20
        }
    }

    static func closest(to thickness: CGFloat) -> EdgeGlowWidth {
        allCases.min(by: { abs($0.thickness - thickness) < abs($1.thickness - thickness) }) ?? .medium
    }
}
