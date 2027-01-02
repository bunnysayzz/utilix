import SwiftUI
import Cocoa
import Carbon.HIToolbox

private class NoCloseOrderOutDelegate: NSObject, NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }
}

struct ContentView: View {
    @ObservedObject var utilities: Utilities
    let popover: NSPopover
    // Update engine: the one-click install button below renders ONLY the
    // staged state. Observing the singleton keeps it live without Settings.
    @ObservedObject private var updates = UpdateCenter.shared
    
    @State private var expandedSection: UtilitySection? = nil
    @State private var filterText: String = ""
    @State private var keyboardIndex: Int = 0
    @FocusState private var searchFocused: Bool
    @State private var keyMonitor: Any? = nil

    /// Enabled utilities matching the filter, in catalog order.
    private var visibleUtilities: [UtilitySection] {
        let enabled = UtilitySection.displayOrder.filter { utilities.isUtilityEnabled($0) }
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return enabled }
        return enabled.filter {
            $0.displayName.lowercased().contains(q) || $0.searchKeywords.contains(q)
        }
    }

    /// First-responder check so arrow/enter navigation never steals keystrokes
    /// from TempNote, snippet fields, sliders (AutoTyping/palette-width), or
    /// the search field's text system.
    private func isEditingText() -> Bool {
        if searchFocused { return true }
        guard let firstResponder = NSApp.keyWindow?.firstResponder else { return false }
        // NSSlider (and its field editor): arrows must adjust the slider, not
        // jump the utility list. Mirrors the palette catcher's NSSlider guard.
        if firstResponder is NSSlider { return true }
        return firstResponder is NSTextView
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [self] event in
            guard popover.isShown, !visibleUtilities.isEmpty else { return event }
            // ↓ from the filter jumps into the list (standard launcher
            // behavior, previously focus trapped typing until click-out).
            if searchFocused, event.keyCode == 125 {
                searchFocused = false
                keyboardIndex = 0
                expandedSection = visibleUtilities[keyboardIndex]
                return nil
            }
            switch event.keyCode {
            case 125 where !isEditingText(): // Down
                keyboardIndex = min(keyboardIndex + 1, visibleUtilities.count - 1)
                expandedSection = visibleUtilities[keyboardIndex]
                return nil
            case 126 where !isEditingText(): // Up
                keyboardIndex = max(keyboardIndex - 1, 0)
                expandedSection = visibleUtilities[keyboardIndex]
                return nil
            case 36 where !isEditingText(): // Enter
                expandedSection = visibleUtilities[keyboardIndex]
                return nil
            case 53: // Escape: clear filter, collapse section, then close
                if !filterText.isEmpty {
                    filterText = ""
                    return nil
                }
                if expandedSection != nil {
                    withAnimation(UXAnimation.snappy) {
                        expandedSection = nil
                    }
                    return nil
                }
                return event
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Compact Header with Settings Icon
            HStack(spacing: UXSpacing.sm) {
                Text("Utilix")
                    .font(UXType.sectionTitle(utilities.textScaleFactor))
                Spacer()

                // Settings gear icon (bring-here: every tap moves Settings to
                // the current Space and fronts it, never closes).
                UXGhostIconButton(
                    icon: "gearshape",
                    size: 12,
                    help: "Open preferences",
                    accessibilityLabel: "Open preferences",
                    scale: utilities.textScaleFactor
                ) {
                    // Close-first like every other popover exit: the summon
                    // must never show from under a closing popover.
                    popover.performClose(nil)
                    if let delegate = NSApp.delegate as? AppDelegate {
                        delegate.showPreferences()
                    }
                }

                // One-click updater: visible ONLY when a staged payload is
                // ready behind the scenes (download + verify already done).
                // One tap installs and relaunches, no windows, no About.
                // Popover is .transient, so outside-click/Esc already close
                // it, no X button needed (its slot is reserved to avoid
                // layout shift when the update appears mid-glance).
                if case .readyToInstall(let version) = updates.state {
                    UXGhostIconButton(
                        icon: "arrow.down.circle.fill",
                        size: 13,
                        help: version.isEmpty
                            ? "Install the downloaded update and relaunch"
                            : "Install update \(version) and relaunch",
                        accessibilityLabel: version.isEmpty
                            ? "Install the downloaded update and relaunch"
                            : "Install update \(version) and relaunch",
                        scale: utilities.textScaleFactor
                    ) {
                        UpdateCenter.shared.installAvailableUpdate()
                        popover.performClose(nil)
                    }
                }
            }
            .padding(.horizontal, UXSpacing.lg)
            .padding(.vertical, UXSpacing.sm)
            .background(Color(NSColor.controlBackgroundColor))

            Divider()

            // Why the last pick copied instead of pasting, when it did.
            PasteNoticeBanner(store: utilities)

            // Filter field, only when there is enough to filter
            if UtilitySection.displayOrder.filter({ utilities.isUtilityEnabled($0) }).count > 6 {
                HStack(spacing: UXSpacing.xs) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: scaled(11), weight: .medium))
                        .foregroundColor(.secondary)
                    TextField("Filter utilities", text: $filterText)
                        .textFieldStyle(.plain)
                        .font(UXType.caption(utilities.textScaleFactor))
                        .focused($searchFocused)
                        .onChange(of: filterText) { _ in keyboardIndex = 0 }
                    if !filterText.isEmpty {
                        Button(action: { filterText = "" }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: scaled(11)))
                                .foregroundColor(.secondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Clear filter")
                        .accessibilityLabel("Clear filter")
                    }
                }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.vertical, UXSpacing.xs + 2)
                Divider()
            }

            // Utility List (only show enabled utilities)
            ScrollView {
            VStack(spacing: 0) {
                let orderedUtilities = visibleUtilities
                if orderedUtilities.isEmpty {
                    // Filtered to nothing → offer to clear; genuinely all
                    // disabled → offer Settings (parity with the palette).
                    let filtering = !filterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    EmptyStateView(
                        icon: "magnifyingglass",
                        title: filtering ? "No utilities match" : "All utilities are disabled",
                        subtitle: filtering ? "Try a different search" : "Enable at least one utility in Settings",
                        scale: utilities.textScaleFactor,
                        actionLabel: filtering ? "Clear Search" : "Open Settings"
                    ) {
                        if filtering {
                            filterText = ""
                        } else {
                            popover.performClose(nil)
                            (NSApp.delegate as? AppDelegate)?.showPreferencesWithTab(PreferenceTab.utilities.rawValue)
                        }
                    }
                    .padding(.vertical, UXSpacing.md)
                }
                ForEach(UtilitySection.Category.allCases, id: \.self) { category in
                    let rows = orderedUtilities.filter { $0.category == category }
                    if !rows.isEmpty {
                        // Group header, hidden while filtering to keep results dense
                        if filterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(category.rawValue.uppercased())
                                .font(UXType.micro(utilities.textScaleFactor))
                                .fontWeight(.semibold)
                                .foregroundColor(.secondary)
                                .tracking(1.2)
                                .padding(.horizontal, UXSpacing.lg)
                                .padding(.top, category == .productivity ? UXSpacing.xs : UXSpacing.sm)
                                .padding(.bottom, 2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(rows, id: \.self) { utility in
                            UtilityRowView(
                                utility: utility,
                                utilities: utilities,
                                isExpanded: expandedSection == utility,
                                popover: popover
                            ) {
                                withAnimation(UXAnimation.snappy) {
                                    expandedSection = expandedSection == utility ? nil : utility
                                }
                            }

                            if utility != rows.last {
                                Divider()
                                    .padding(.leading, UXSpacing.lg + scaled(16) + UXSpacing.sm)
                            }
                        }
                    }
                }
                }
            }
        }
        .background(Color(NSColor.windowBackgroundColor))
        .frame(width: utilities.popoverWidth)
        // NOTE: no implicit .animation on popoverWidth/Height/textScaleFactor.
        // Size animates once via AppKit (AppDelegate.updatePopoverSize); a
        // second SwiftUI animation on the same values fought it and thrashed
        // layout on every slider tick.
        .onAppear {
            filterText = ""
            keyboardIndex = 0
            // A utility's Settings page can ask for its own live pane (its
            // "Open" action): consume the request here, so the row is already
            // expanded when the dropdown lands.
            if let requested = utilities.popoverRequestedUtility {
                expandedSection = requested
                keyboardIndex = visibleUtilities.firstIndex(of: requested) ?? 0
                utilities.popoverRequestedUtility = nil
            }
            installKeyMonitor()
        }
        .onDisappear {
            removeKeyMonitor()
        }
    }

    // Helper function to scale font sizes based on text scale factor
    private func scaled(_ size: CGFloat) -> CGFloat {
        return size * utilities.textScaleFactor
    }
}

struct UtilityRowView: View {
    let utility: UtilitySection
    @ObservedObject var utilities: Utilities
    let isExpanded: Bool
    let popover: NSPopover
    let onToggle: () -> Void
    @State private var copiedSnippetItem: UUID? = nil
    @State private var copiedClipboardItem: UUID? = nil
    @State private var isHovered = false
    @State private var showingEmptyTrashConfirm = false
    
    // Helper function to scale sizes based on text scale factor
    private func scaled(_ size: CGFloat) -> CGFloat {
        return size * utilities.textScaleFactor
    }

    /// Closes the popover and asks the command palette to focus this utility,
    /// so “Show all”, “New snippet”, QR and Compress never spawn extra windows.
    /// Menu-bar-only mode used to DROP the intent (the jump card sat disabled):
    /// now the card offers "Enable palette & open" — one tap flips the mode
    /// (Settings-visible, persisted, announced) and jumps straight through.
    /// Rationale: the user tapped BECAUSE they want that pane; asking them to
    /// go enable the palette first is a dead end for their actual intent.
    private func openInPalette(_ section: UtilitySection, createSnippet: Bool = false, editingSnippetID: UUID? = nil) {
        if !utilities.interfaceMode.isPaletteEnabled {
            utilities.interfaceMode = .both
            // The controller observes the mode change and registers the
            // summon combo; jump on the next tick, after the mode lands.
            let route = (section, createSnippet, editingSnippetID)
            DispatchQueue.main.async { [weak popover] in
                popover?.performClose(nil)
                CommandPaletteController.shared?.openPalette(
                    at: route.0, createSnippet: route.1, editingSnippetID: route.2,
                    keepCapturedPasteTarget: true)
            }
            return
        }
        popover.performClose(nil)
        CommandPaletteController.shared?.openPalette(at: section, createSnippet: createSnippet, editingSnippetID: editingSnippetID, keepCapturedPasteTarget: true)
    }
    
    var body: some View {
        VStack(spacing: 0) {
            // Main row (removed checkbox)
            HStack(spacing: UXSpacing.sm) {
                // 26px notch, ember when expanded, one row anatomy
                // across popover and palette.
                ZStack {
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .fill(isExpanded ? UXColors.ember.opacity(0.14)
                                         : Color(nsColor: .controlBackgroundColor))
                        .frame(width: scaled(26), height: scaled(26))
                    Image(systemName: iconForUtility(utility))
                        .font(.system(size: scaled(11), weight: .medium))
                        .foregroundColor(isExpanded ? UXColors.ember : .secondary)
                }

                // Title and status
                VStack(alignment: .leading, spacing: 1) {
                    Text(titleForUtility(utility))
                        .font(UXType.rowTitle(utilities.textScaleFactor))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if let status = statusForUtility(utility) {
                        Text(status)
                            .font(UXType.micro(utilities.textScaleFactor))
                            .fontWeight(.regular)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .monospacedDigit()
                    }
                }

                Spacer()

                // Expand chevron: quiet rows stay quiet until the mouse arrives,
                // but a permanently invisible chevron is undiscoverable for
                // sighted keyboard/touch users, idle at a whisper, full on
                // hover/expand/focus. A plain Image, not a Button: the row's
                // own tap gesture toggles, and a nested Button would fire
                // both (double expand/collapse).
                Image(systemName: "chevron.right")
                    .font(.system(size: scaled(10), weight: .semibold))
                    .foregroundColor(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .animation(UXAnimation.snappy, value: isExpanded)
                    .opacity(isHovered || isExpanded ? 1 : 0.35)
                            }
            .padding(.horizontal, UXSpacing.lg)
            .padding(.vertical, scaled(7))
            .contentShape(Rectangle())
            .onTapGesture {
                // Immediate response for better user experience
                onToggle()
            }
            .onHover { isHovered = $0 }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(titleForUtility(utility)), \(statusForUtility(utility) ?? "")")
            .accessibilityHint(isExpanded ? "Collapses this section" : "Expands this section")
            .accessibilityAddTraits(isExpanded ? [.isButton, .isSelected] : .isButton)

            // Expanded content (ALL utilities now have expanded content),
            // followed by the way into that utility's own Settings page: the
            // pane is where the need shows up, and its options live there now.
            if isExpanded {
                VStack(alignment: .leading, spacing: UXSpacing.sm) {
                    expandedContentForUtility(utility)

                    UtilitySettingsLink(section: utility, utilities: utilities, scale: utilities.textScaleFactor) {
                        // Close first, like every other popover exit: the summon
                        // must never show from under a closing popover.
                        popover.performClose(nil)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
                .animation(UXAnimation.snappy, value: isExpanded)
            }
        }
    }
    
    private func iconForUtility(_ utility: UtilitySection) -> String {
        utility.symbolName
    }
    
    private func titleForUtility(_ utility: UtilitySection) -> String {
        utility.displayName
    }
    
    private func statusForUtility(_ utility: UtilitySection) -> String? {
        utility.statusText(utilities)
    }
    
    /// Compact launch card for palette-composed utilities (QR, compressor,
    /// rename, translate, GIF): horizontal ~64pt card with tile + 2-line
    /// label + the one white-pill primary. Replaces the old 120×120 glyph
    /// tile that wasted popover height. In menu-bar-only mode the card
    /// enables the palette and jumps (never a dead disabled button).
    private func paletteJumpPlaceholder(symbol: String, title: String, subtitle: String,
                                        label: String, section: UtilitySection) -> some View {
        CompactJumpCard(
            symbol: symbol,
            title: title,
            subtitle: subtitle,
            buttonLabel: label,
            scale: utilities.textScaleFactor,
            paletteEnabled: utilities.interfaceMode.isPaletteEnabled
        ) {
            openInPalette(section)
        }
    }

    @ViewBuilder
    private func expandedContentForUtility(_ utility: UtilitySection) -> some View {
        switch utility {
        case .keepAwake:
            VStack(spacing: UXSpacing.md) {
                // Status indicator with icon
                HStack(spacing: UXSpacing.sm) {
                    Image(systemName: utilities.isKeepAwakeActive ? "moon.zzz.fill" : "moon.zzz")
                        .font(.system(size: scaled(16), weight: .medium))
                        .foregroundColor(utilities.isKeepAwakeActive ? UXStatus.warning : .secondary)
                        .frame(width: scaled(20))

                    VStack(alignment: .leading, spacing: UXSpacing.xxs) {
                        Text(utilities.isKeepAwakeActive ? "System Kept Awake" : "System Sleep Enabled")
                            .font(UXType.rowTitle(utilities.textScaleFactor))
                            .foregroundColor(.primary)

                        if utilities.isKeepAwakeActive, let duration = utilities.currentKeepAwakeDuration {
                            Text("Active for \(duration.displayName)")
                                .font(UXType.micro(utilities.textScaleFactor))
                                .fontWeight(.regular)
                                .foregroundColor(.secondary)
                        } else {
                            Text("Select duration to keep awake")
                                .font(UXType.micro(utilities.textScaleFactor))
                                .fontWeight(.regular)
                                .foregroundColor(.secondary)
                        }
                    }

                    Spacer()

                    if utilities.isKeepAwakeActive {
                        UXGhostIconButton(
                            icon: "stop.circle.fill",
                            size: 14,
                            help: "Stop keeping the system awake",
                            accessibilityLabel: "Stop keep awake",
                            scale: utilities.textScaleFactor
                        ) {
                            utilities.stopKeepAwake()
                        }
                    }
                }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.vertical, UXSpacing.sm)
                .uxCard(tint: utilities.isKeepAwakeActive ? UXStatus.warning : nil)
                .padding(.horizontal, UXSpacing.lg)

                // Duration buttons with icons
                LazyVGrid(columns: [
                    GridItem(.flexible()),
                    GridItem(.flexible())
                ], spacing: UXSpacing.sm) {
                    ForEach(KeepAwakeDuration.allCases, id: \.self) { duration in
                        let isCurrent = utilities.currentKeepAwakeDuration == duration && utilities.isKeepAwakeActive
                        Button(action: {
                            utilities.keepAwake(duration: duration)
                            popover.performClose(nil)
                        }) {
                            HStack(spacing: UXSpacing.xs + 2) {
                                Image(systemName: duration.iconName)
                                    .font(UXType.label(utilities.textScaleFactor))
                                Text(duration.shortName)
                                    .font(UXType.label(utilities.textScaleFactor))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, UXSpacing.sm)
                        }
                        .buttonStyle(UXSecondaryButtonStyle(
                            tint: isCurrent ? UXColors.ember : .secondary,
                            scale: utilities.textScaleFactor
                        ))
                        .accessibilityLabel("Keep awake for \(duration.shortName)")
                    }
                }
                .padding(.horizontal, UXSpacing.lg)
            }
            .padding(.bottom, UXSpacing.sm)
            
        case .clipboardHistory:
            VStack(alignment: .leading, spacing: UXSpacing.xxs) {
                if utilities.isClipboardPaused {
                    HStack(spacing: UXSpacing.xs) {
                        Image(systemName: "pause.circle.fill")
                            .foregroundColor(UXStatus.warning)
                        // Shared label (ClipboardPause) so this banner, the
                        // palette chip and Settings cannot disagree about
                        // whether recording is off (audit C3).
                        Text(ClipboardPause.label(until: utilities.clipboardPauseUntil)
                             ?? "Paused, copies aren't recorded")
                            .font(UXType.micro(utilities.textScaleFactor))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer()
                        Button("Resume") { utilities.resumeClipboardHistory() }
                            .buttonStyle(.plain)
                            .font(UXType.micro(utilities.textScaleFactor))
                            .foregroundColor(UXColors.ember)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, UXSpacing.lg)
                    .padding(.vertical, 2)
                }
                if utilities.clipboardHistory.isEmpty {
                    EmptyStateView(
                        icon: "doc.on.clipboard",
                        title: "No clipboard items",
                        subtitle: "Copied text, images, and files will appear here",
                        scale: utilities.textScaleFactor
                    )
                } else {
                    ForEach(Array(utilities.clipboardHistory.prefix(4)), id: \.id) { item in
                        // Pin-only trailing, revealed on hover (zero layout
                        // cost at rest, no type icon, no always-on pin).
                        // The "Show all" footer is the palette route, so text
                        // taps COPY + paste-if-focusable, never jump.
                        ClipboardPopoverRow(
                            item: item,
                            isCopied: copiedClipboardItem == item.id,
                            scale: utilities.textScaleFactor,
                            onCopy: {
                                // Pick = restore the item rich and paste
                                // it into the app captured before the
                                // popover opened. Option+click copies
                                // only. Blocked pastes (permission,
                                // Secure Input) keep the popover open
                                // with the notice banner showing.
                                let result = utilities.pasteClipboardPick(
                                    item,
                                    copyOnly: PasteBack.isCopyOnly(
                                        modifiers: NSEvent.modifierFlags))
                                copiedClipboardItem = item.id

                                // Identity-guarded reset (R4): only clears
                                // when THIS item is still the copied one, so
                                // a rapid second copy isn't wiped early, and
                                // only when the popover is still showing this
                                // list (a reopened popover keeps its state).
                                let copyGeneration = item.id
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                    if copiedClipboardItem == copyGeneration, popover.isShown {
                                        copiedClipboardItem = nil
                                    }
                                }

                                switch result {
                                case .pasting:
                                    // Close at once: the engine reactivates
                                    // the target app and posts Cmd+V once
                                    // it is frontmost, never into Utilix.
                                    popover.performClose(nil)
                                case .copiedOnly:
                                    // Generation-guarded close (R4): skips
                                    // when the popover already closed and
                                    // reopened inside the 0.3s window.
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [copyGeneration] in
                                        if popover.isShown, copiedClipboardItem == copyGeneration {
                                            popover.performClose(nil)
                                        }
                                    }
                                case .blockedNotice:
                                    break
                                }
                            },
                            onTogglePin: { utilities.togglePin(item) }
                        )
                    }

                    // Popover is glance + jump: no Pause / Skip next /
                    // Paste next here (all live in the palette). Only the
                    // Show-all route remains.
                    if utilities.clipboardHistory.count > 4 {
                        Button("Show all \(utilities.clipboardHistory.count) items") {
                            openInPalette(.clipboardHistory)
                        }
                        .buttonStyle(.plain)
                        .font(UXType.label(utilities.textScaleFactor))
                        .monospacedDigit()
                        .foregroundColor(UXColors.ember)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, UXSpacing.lg)
                        .padding(.vertical, UXSpacing.xs)
                    }
                }
            }
            .padding(.vertical, UXSpacing.xs)
            .padding(.bottom, UXSpacing.sm)
            
        case .snippets:
            VStack(alignment: .leading, spacing: 4) {
                // Add snippet button at the top
                HStack {
                    Spacer()
                    Button(action: {
                        // New snippets are created inside the command palette,
                        // which owns this flow now (no separate window).
                        openInPalette(.snippets, createSnippet: true)
                    }) {
                        Image(systemName: "plus")
                            .font(UXType.label(utilities.textScaleFactor))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .help("New snippet")
                    .accessibilityLabel("New snippet")
                }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.top, UXSpacing.xs)

                if utilities.snippets.isEmpty {
                    EmptyStateView(
                        icon: "note.text",
                        title: "No snippets yet",
                        subtitle: "Create your first snippet",
                        scale: utilities.textScaleFactor,
                        actionLabel: "New Snippet"
                    ) {
                        openInPalette(.snippets, createSnippet: true)
                    }
                } else {
                    ForEach(Array(utilities.snippets.prefix(4).enumerated()), id: \.element.id) { _, snippet in
                        // Zero-action rows by design: edit/delete live on the
                        // palette's hover pills, so rows never shift. Tap on
                        // the text column only (matches clipboard rows).
                        PopoverRowContainer(scale: utilities.textScaleFactor) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(snippet.title)
                                    .font(UXType.caption(utilities.textScaleFactor))
                                    .fontWeight(.medium)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                Text(snippet.previewContent)
                                    .font(UXType.micro(utilities.textScaleFactor))
                                    .fontWeight(.regular)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .layoutPriority(1)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                // Pick = resolve tokens, copy, and paste
                                // into the app captured before the
                                // popover opened. Option+click copies
                                // only; blocked pastes stay open with
                                // the notice banner showing.
                                let result = utilities.pasteSnippetPick(
                                    snippet,
                                    copyOnly: PasteBack.isCopyOnly(
                                        modifiers: NSEvent.modifierFlags))
                                copiedSnippetItem = snippet.id

                                // Reset the copied state after 2 seconds
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                    if copiedSnippetItem == snippet.id {
                                        copiedSnippetItem = nil
                                    }
                                }

                                switch result {
                                case .pasting:
                                    popover.performClose(nil)
                                case .copiedOnly:
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                        popover.performClose(nil)
                                    }
                                case .blockedNotice:
                                    break
                                }
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("Paste snippet \(snippet.title)")
                            .accessibilityHint("Pastes into the app you came from. Option+click copies only")
                            .accessibilityAddTraits(.isButton)

                            Image(systemName: snippet.type.icon)
                                .font(UXType.micro(utilities.textScaleFactor))
                                .foregroundColor(.secondary)
                                .frame(minWidth: 24 * utilities.textScaleFactor,
                                       minHeight: 24 * utilities.textScaleFactor)
                                .accessibilityHidden(true)
                        }
                        .copiedOverlay(isShowing: copiedSnippetItem == snippet.id, scale: utilities.textScaleFactor)
                    }

                    if utilities.snippets.count > 4 {
                        Button("Show all \(utilities.snippets.count) snippets") {
                            openInPalette(.snippets)
                        }
                        .buttonStyle(PlainButtonStyle())
                        .font(UXType.label(utilities.textScaleFactor))
                        .foregroundColor(UXColors.ember)
                        .padding(.horizontal, UXSpacing.lg)
                        .padding(.vertical, UXSpacing.xxs + 1)
                    }
                }
            }
            .padding(.vertical, UXSpacing.xs)
            .padding(.bottom, UXSpacing.sm)
            
        case .qrGenerator:
            paletteJumpPlaceholder(symbol: "qrcode", title: "QR Generator",
                                   subtitle: "Codes, Wi-Fi, contacts, composed in the palette",
                                   label: "Generate", section: .qrGenerator)

        case .fileCompressor:
            paletteJumpPlaceholder(symbol: "arrow.down.circle", title: "File Compressor",
                                   subtitle: "Compress, PDFs, archives — drop files in the palette",
                                   label: "Compress", section: .fileCompressor)

        case .batchRename:
            paletteJumpPlaceholder(symbol: "textformat.abc", title: "Batch Rename",
                                   subtitle: "Rules + live preview in the palette",
                                   label: "Rename", section: .batchRename)

        case .tempNote:
            // Quick-capture editor by design: the palette's note detail is the
            // full editor, this is the 80pt scratch box. Same live data both
            // places, so neither is a "duplicate", popover captures, palette
            // composes. EdgeGlow/MacVision follow the same split (popover
            // toggles/triggers, palette configures).
            TempNoteView(utilities: utilities)
        case .autoTyping:
            VStack(spacing: UXSpacing.md) {
                if utilities.autoTypingManager.showCountdown {
                    Text(utilities.autoTypingManager.countdownText)
                        .font(UXType.rowTitle(utilities.textScaleFactor))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                }

                if utilities.autoTypingManager.isTyping,
                   utilities.autoTypingManager.totalCount > 0 {
                    VStack(spacing: UXSpacing.xxs) {
                        ProgressView(value: Double(utilities.autoTypingManager.typedCount),
                                     total: Double(max(utilities.autoTypingManager.totalCount, 1)))
                            .progressViewStyle(.linear)
                            .tint(UXColors.accentSuccess)
                        Text("Line \(utilities.autoTypingManager.currentLine)/\(utilities.autoTypingManager.totalLines)")
                            .font(UXType.micro(utilities.textScaleFactor))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, UXSpacing.lg)
                }

                if !utilities.autoTypingManager.isTyping,
                   !utilities.autoTypingManager.showCountdown,
                   !utilities.autoTypingManager.statusMessage.isEmpty {
                    VStack(spacing: 4) {
                        Text(utilities.autoTypingManager.statusMessage)
                            .font(UXType.caption(utilities.textScaleFactor))
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity)
                            .multilineTextAlignment(.center)
                        // Permission failures get a way out, not just text.
                        if utilities.autoTypingManager.statusMessage.contains("Accessibility") {
                            Button("Open Settings") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .buttonStyle(.plain)
                            .font(UXType.caption(utilities.textScaleFactor).weight(.semibold))
                            .foregroundColor(UXColors.ember)
                        }
                    }
                    .padding(.horizontal, UXSpacing.lg)
                }

                VStack(spacing: UXSpacing.sm) {
                    VStack(spacing: 2) {
                        HStack {
                            Text("Key delay")
                                .font(UXType.caption(utilities.textScaleFactor))
                                .foregroundColor(.secondary)
                            Spacer()
                            Text("\(Int(utilities.autoTypingManager.keyDelayMs)) ms / key")
                                .font(UXType.micro(utilities.textScaleFactor))
                                .foregroundColor(.secondary)
                        }
                        Slider(value: $utilities.autoTypingManager.keyDelayMs, in: 1...50, step: 1)
                            .tint(UXColors.ember)
                            .controlSize(.small)
                            .disabled(utilities.autoTypingManager.isTyping)
                            .accessibilityLabel("Milliseconds between keystrokes")
                        HStack {
                            Text("Start delay")
                                .font(UXType.caption(utilities.textScaleFactor))
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(utilities.autoTypingManager.startDelaySec == 0 ? "No wait" : String(format: "%.1f s", utilities.autoTypingManager.startDelaySec))
                                .font(UXType.micro(utilities.textScaleFactor))
                                .foregroundColor(.secondary)
                        }
                        Slider(value: $utilities.autoTypingManager.startDelaySec, in: 0...10, step: 0.5)
                            .tint(UXColors.ember)
                            .controlSize(.small)
                            .disabled(utilities.autoTypingManager.isTyping)
                            .accessibilityLabel("Seconds to wait after Start before typing")
                    }
                    .padding(.horizontal, UXSpacing.lg)
                    // The one primary: firing the type run is the point of
                    // this pane. "Edit Text…" (opens the palette composer)
                    // is deliberately secondary — the old two-equal-
                    // secondaries left no visual hierarchy.
                    Button(action: {
                        utilities.autoTypingManager.startTypingFromClipboard()
                        popover.performClose(nil)
                    }) {
                        HStack(spacing: UXSpacing.sm) {
                            Image(systemName: "text.cursor")
                            Text("Type Clipboard")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(UXPrimaryButtonStyle(scale: utilities.textScaleFactor))
                    .disabled(!utilities.isAutoTypingEnabled)
                    .accessibilityLabel("Type clipboard contents into the focused app")
                    .accessibilityHint(utilities.autoTypingManager.isTyping ? "A run is live, this queues behind it" : "Starts typing now")

                    Button(action: {
                        openInPalette(.autoTyping)
                    }) {
                        HStack(spacing: UXSpacing.sm) {
                            Image(systemName: "pencil")
                            Text("Edit Text…")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(UXSecondaryButtonStyle(scale: utilities.textScaleFactor))
                    .disabled(!utilities.isAutoTypingEnabled
                              || utilities.autoTypingManager.isTyping
                              || utilities.autoTypingManager.showCountdown)
                    .accessibilityLabel("Edit the text before auto typing")

                    if utilities.autoTypingManager.isTyping || utilities.autoTypingManager.showCountdown {
                        Button(action: {
                            utilities.autoTypingManager.stopTyping()
                        }) {
                            HStack(spacing: UXSpacing.sm) {
                                Image(systemName: "stop.circle.fill")
                                Text("Stop")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(UXSecondaryButtonStyle(tint: UXStatus.danger, scale: utilities.textScaleFactor))
                        .accessibilityLabel("Stop auto typing")
                    }

                    // FIFO queue (Start-while-busy lands here) + line resume
                    // for stopped runs. Both session-only, never persisted.
                    if !utilities.autoTypingManager.pendingJobs.isEmpty {
                        VStack(spacing: 2) {
                            ForEach(utilities.autoTypingManager.pendingJobs) { job in
                                HStack(spacing: UXSpacing.xs) {
                                    Text(String((job.text.components(separatedBy: "\n").first ?? "").prefix(42)))
                                        .font(UXType.micro(utilities.textScaleFactor))
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer()
                                    Button("Remove") {
                                        utilities.autoTypingManager.cancelQueuedJob(id: job.id)
                                    }
                                    .buttonStyle(.plain)
                                    .font(UXType.micro(utilities.textScaleFactor))
                                    .foregroundColor(UXColors.ember)
                                    .frame(minHeight: 24)
                                    .accessibilityLabel("Remove queued job")
                                }
                            }
                            Button("Clear queue (\(utilities.autoTypingManager.pendingJobs.count))") {
                                utilities.autoTypingManager.clearQueue()
                            }
                            .buttonStyle(.plain)
                            .font(UXType.caption(utilities.textScaleFactor))
                            .foregroundColor(UXColors.ember)
                            .frame(minHeight: 24)
                            .accessibilityLabel("Clear the typing queue")
                        }
                    }

                    if utilities.autoTypingManager.resumeText != nil,
                       !utilities.autoTypingManager.isTyping,
                       !utilities.autoTypingManager.showCountdown {
                        Button(action: {
                            utilities.autoTypingManager.resumeTyping()
                            popover.performClose(nil)
                        }) {
                            HStack(spacing: UXSpacing.sm) {
                                Image(systemName: "play.fill")
                                Text("Resume at line \(utilities.autoTypingManager.resumeLine)")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(UXSecondaryButtonStyle(scale: utilities.textScaleFactor))
                        .accessibilityLabel("Resume typing at the stopped line")
                    }
                }
                .padding(.horizontal, UXSpacing.lg)

                Text("Click into the editor before Start. Starting again mid-run queues behind it. Stop anytime: Esc, hold ⌃, or fling the mouse into a screen corner.")
                    .font(UXType.micro(utilities.textScaleFactor))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, UXSpacing.lg)
            }
            .padding(.vertical, UXSpacing.md)
        case .edgeGlow:
            EdgeGlowControlView(utilities: utilities, popover: popover)
            
        case .macVision:
            MacVisionControlView(utilities: utilities, popover: popover)

        case .translate:
            paletteJumpPlaceholder(symbol: "character.bubble", title: "Translate",
                                   subtitle: "Type or paste text in the palette",
                                   label: "Translate", section: .translate)

        case .windowSnap:
            WindowSnapControlView(utilities: utilities)

        case .screenRuler:
            RulerPopoverView(utilities: utilities, popover: popover)

        case .systemMonitor:
            SystemMonitorView(utilities: utilities)

        case .screenshot:
            ScreenshotPopoverView(utilities: utilities, popover: popover)

        case .calendar:
            CalendarDetailView(utilities: utilities)

        case .gifRecorder:
            paletteJumpPlaceholder(symbol: "film", title: "GIF Recorder",
                                   subtitle: "Capture + trim in the palette",
                                   label: "Record", section: .gifRecorder)
            
        case .batteryHealth:
            VStack(spacing: UXSpacing.md) {
                if !utilities.batteryHasPolled || !utilities.batteryIsPresent {
                    // Before the first poll: "Checking…", not 0%. Desktops,
                    // minis, VMs (no battery hardware): an honest empty state
                    // instead of a red 0% Live.
                    VStack(spacing: UXSpacing.xs) {
                        HStack(spacing: UXSpacing.sm) {
                            Image(systemName: utilities.batteryHasPolled ? "battery.slash" : "battery.100")
                                .font(.system(size: scaled(16), weight: .medium))
                                .foregroundColor(.secondary)
                            Text(utilities.batteryHasPolled ? "No battery in this Mac" : "Checking battery…")
                                .font(UXType.rowTitle(utilities.textScaleFactor))
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(utilities.batteryHasPolled ? "No battery in this Mac" : "Checking battery")
                        if let error = utilities.batteryError {
                            // BA1: "Checking battery…" with no way to retry was
                            // the state a failed first poll left the pane in.
                            Text(error)
                                .font(UXType.micro(utilities.textScaleFactor))
                                .foregroundColor(UXStatus.warning)
                                .multilineTextAlignment(.center)
                        }
                        HStack(spacing: UXSpacing.md) {
                            ActionChip(icon: "arrow.clockwise", title: "Refresh", tint: .secondary, scale: utilities.textScaleFactor) {
                                DispatchQueue.global(qos: .utility).async {
                                    utilities.updateBatteryInfo()
                                }
                            }
                            if utilities.batteryHasPolled && !utilities.batteryIsPresent {
                                Button("Hide in Settings") {
                                    popover.performClose(nil)
                                    (NSApp.delegate as? AppDelegate)?.showPreferencesWithTab(PreferenceTab.utilities.rawValue)
                                }
                                .buttonStyle(.plain)
                                .font(UXType.micro(utilities.textScaleFactor))
                                .foregroundColor(UXColors.ember)
                                .help("Disable the Battery utility")
                            }
                        }
                    }
                    .padding(.vertical, UXSpacing.md)
                } else {
                // Manual refresh: the 30s poll keeps this fresh, but an
                // expand after sleep can show stale numbers with no recourse.
                HStack {
                    Spacer()
                    ActionChip(icon: "arrow.clockwise", title: "Refresh", tint: .secondary, scale: utilities.textScaleFactor) {
                        DispatchQueue.global(qos: .utility).async {
                            utilities.updateBatteryInfo()
                        }
                    }
                }
                .padding(.horizontal, UXSpacing.lg)
                // Battery visual indicator
                HStack(spacing: UXSpacing.md) {
                    // Battery icon with charge level
                    ZStack {
                        Image(systemName: batteryIconForPercentage(utilities.batteryPercentage))
                            .font(.system(size: scaled(24), weight: .medium))
                            .foregroundColor(batteryColorForPercentage(utilities.batteryPercentage))

                        // Lightning bolt if charging (parsed charge state, not
                        // Condition health string which is "Normal"/"Service").
                        if utilities.batteryIsCharging {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: scaled(10), weight: .bold))
                                .foregroundColor(UXStatus.warning)
                                .offset(x: 2, y: 0)
                        }
                    }

                    VStack(alignment: .leading, spacing: UXSpacing.xs + 2) {
                        // Battery percentage with visual bar, stacked so the
                        // bar never squeezes beside % at narrow widths.
                        HStack(spacing: UXSpacing.xs) {
                            Text("\(utilities.batteryPercentage)%")
                                .font(UXType.stat(utilities.textScaleFactor))
                                .foregroundColor(.primary)

                            LiveIndicator(scale: utilities.textScaleFactor)
                        }

                        // Battery level bar (xs pill: 4px radius on a 6px bar).
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: UXRadius.xs)
                                    .fill(Color.secondary.opacity(0.2))
                                    .frame(height: 6)

                                RoundedRectangle(cornerRadius: UXRadius.xs)
                                    .fill(batteryColorForPercentage(utilities.batteryPercentage))
                                    .frame(width: geometry.size.width * CGFloat(utilities.batteryPercentage) / 100.0, height: 6)
                                    .animation(UXAnimation.gentle, value: utilities.batteryPercentage)
                            }
                        }
                        .frame(height: 6)

                        // Status text: live charge state, not the health word.
                        Text(utilities.batteryChargeState)
                            .font(UXType.label(utilities.textScaleFactor))
                            .foregroundColor(batteryColorForPercentage(utilities.batteryPercentage))
                    }
                }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.vertical, UXSpacing.md)
                .uxCard(tint: batteryColorForPercentage(utilities.batteryPercentage))
                .padding(.horizontal, UXSpacing.lg)

                // Battery stats grid
                LazyVGrid(columns: [
                    GridItem(.flexible()),
                    GridItem(.flexible())
                ], spacing: UXSpacing.sm) {
                    // Maximum Capacity
                    VStack(spacing: UXSpacing.xs) {
                        HStack(spacing: UXSpacing.xs) {
                            Image(systemName: "gauge.badge.plus")
                                .font(UXType.rowTitle(utilities.textScaleFactor))
                                .foregroundColor(.secondary)
                            Text("Capacity")
                                .font(UXType.label(utilities.textScaleFactor))
                                .foregroundColor(.primary)
                        }
                        Text(utilities.batteryMaximumCapacity > 0 ? "\(utilities.batteryMaximumCapacity)%" : "—")
                            .font(UXType.stat(utilities.textScaleFactor))
                            .foregroundColor(utilities.batteryMaximumCapacity >= 80 ? UXStatus.active : utilities.batteryMaximumCapacity >= 60 ? UXStatus.warning : utilities.batteryMaximumCapacity > 0 ? UXStatus.danger : Color.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, UXSpacing.sm)
                    .uxCard()

                    // Cycle Count
                    VStack(spacing: UXSpacing.xs) {
                        HStack(spacing: UXSpacing.xs) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(UXType.rowTitle(utilities.textScaleFactor))
                                .foregroundColor(.secondary)
                            Text("Cycles")
                                .font(UXType.label(utilities.textScaleFactor))
                                .foregroundColor(.primary)
                        }
                        Text("\(utilities.batteryCycles)")
                            .font(UXType.stat(utilities.textScaleFactor))
                            .foregroundColor(utilities.batteryCycles < 500 ? UXStatus.active : utilities.batteryCycles < 1000 ? UXStatus.warning : UXStatus.danger)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, UXSpacing.sm)
                    .uxCard()
                }
                .padding(.horizontal, UXSpacing.lg)

                // Time remaining + health band (BatteryTrend engine, fed by
                // the 30s poll; nil-safe: unknown reads "-" not zeros).
                if let trendLine = batteryTrendLine(utilities: utilities) {
                    HStack(spacing: UXSpacing.xs) {
                        Image(systemName: "timer")
                            .font(UXType.micro(utilities.textScaleFactor))
                            .foregroundColor(.secondary)
                        Text(trendLine)
                            .font(UXType.micro(utilities.textScaleFactor))
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .layoutPriority(1)
                    }
                    .padding(.horizontal, UXSpacing.lg)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(trendLine)
                }

                } // else: battery present
            }
            .padding(.bottom, UXSpacing.sm)

        case .networkMonitor:
            NetworkDetailView(utilities: utilities)

        case .publicIP:
            let isPublicIPOnline = utilities.publicIP != "Loading..." && utilities.publicIP != "Unavailable"
            VStack(spacing: UXSpacing.md) {
                // Public IP display with globe icon
                HStack(spacing: UXSpacing.md) {
                    Image(systemName: "globe.americas.fill")
                        .font(.system(size: scaled(20), weight: .medium))
                        .foregroundColor(.secondary)

                    VStack(alignment: .leading, spacing: UXSpacing.xs) {
                        HStack(spacing: UXSpacing.xs + 2) {
                            Text("Public IP")
                                .font(UXType.rowTitle(utilities.textScaleFactor))
                                .foregroundColor(.primary)

                            StatusBadge(
                                text: isPublicIPOnline ? "Online" : "Offline",
                                tint: isPublicIPOnline ? UXStatus.active : UXStatus.danger,
                                scale: utilities.textScaleFactor
                            )
                        }

                        HStack(spacing: UXSpacing.xs) {
                            Text(utilities.publicIP)
                                .font(UXType.stat(utilities.textScaleFactor))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .minimumScaleFactor(0.85)
                                .textSelection(.enabled)

                            if isPublicIPOnline {
                                LiveIndicator(scale: utilities.textScaleFactor)
                            }
                        }
                    }

                    Spacer()
                }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.vertical, UXSpacing.md)
                .uxCard(tint: isPublicIPOnline ? UXStatus.active : UXStatus.danger)
                .padding(.horizontal, UXSpacing.lg)

                // Why it failed, and whether the number on screen is the last
                // one that worked (audit NE1: "Unavailable" was the whole
                // story, with no reason and no retry).
                if !isPublicIPOnline {
                    VStack(alignment: .leading, spacing: UXSpacing.xxs) {
                        if let error = utilities.publicIPError {
                            Text(error)
                                .font(UXType.micro(utilities.textScaleFactor))
                                .foregroundColor(UXStatus.warning)
                                .lineLimit(2)
                        }
                        if let last = utilities.lastKnownPublicIP, last != utilities.publicIP {
                            Text("Last known: \(last)")
                                .font(UXType.micro(utilities.textScaleFactor))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .accessibilityLabel("Last known public address \(last)")
                        }
                    }
                    .padding(.horizontal, UXSpacing.lg)
                }

                // Action buttons, flow wraps instead of squeezing at 200pt.
                PopoverFlowLayout(horizontalSpacing: UXSpacing.sm, verticalSpacing: UXSpacing.xs) {
                    ActionChip(
                        icon: "doc.on.doc",
                        title: "Copy IP",
                        scale: utilities.textScaleFactor,
                        isDisabled: !isPublicIPOnline
                    ) {
                        utilities.copyToClipboard(utilities.publicIP)
                    }
                    .accessibilityLabel(isPublicIPOnline ? "Copy public IP address" : "No public IP address to copy")
                    ActionChip(icon: "arrow.clockwise", title: "Refresh", tint: .secondary, scale: utilities.textScaleFactor) {
                        utilities.publicIP = "Loading..."
                        utilities.retryPublicIP()
                    }
                }
                .padding(.horizontal, UXSpacing.lg)
            }
            .padding(.bottom, UXSpacing.sm)
            .onAppear {
                // Expanding after an offline stretch showed a stale
                // "Unavailable" with no recourse but the manual buttons.
                if utilities.publicIP == "Unavailable" {
                    utilities.publicIP = "Loading..."
                    utilities.retryPublicIP()
                }
            }
            
        case .speedTest:
            VStack(spacing: UXSpacing.md) {
                // Speed test header with speedometer icon
                HStack(spacing: UXSpacing.md) {
                    ZStack {
                        Image(systemName: "speedometer")
                            .font(.system(size: scaled(20), weight: .medium))
                            .foregroundColor(UXStatus.warning)

                        // Running indicator (static arc under Reduce Motion:
                        // the "Testing…" caption already signals busy).
                        if utilities.isSpeedTestRunning {
                            Circle()
                                .trim(from: 0, to: 0.7)
                                .stroke(UXStatus.warning, lineWidth: 2)
                                .frame(width: 26, height: 26)
                                .rotationEffect(.degrees(-90))
                                .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                                           ? nil : UXAnimation.spin, value: utilities.isSpeedTestRunning)
                        }
                    }

                    VStack(alignment: .leading, spacing: UXSpacing.xs) {
                        Text("Internet Speed Test")
                            .font(UXType.rowTitle(utilities.textScaleFactor))
                            .foregroundColor(.primary)

                        Text(utilities.isSpeedTestRunning ? "Testing connection..." : "Test your internet speed")
                            .font(UXType.micro(utilities.textScaleFactor))
                            .fontWeight(.regular)
                            .foregroundColor(.secondary)
                    }

                    Spacer()
                }
                .padding(.horizontal, UXSpacing.lg)

                // Run / Stop Test Button, the one primary action of this pane.
                // While running it becomes Stop (a stuck "Testing..." with no
                // recourse used to be the only option).
                Button(action: {
                    if utilities.isSpeedTestRunning {
                        utilities.cancelSpeedTest()
                    } else {
                        utilities.runSpeedTest()
                    }
                }) {
                    HStack(spacing: UXSpacing.xs + 2) {
                        if utilities.isSpeedTestRunning {
                            ProgressView()
                                .scaleEffect(0.8)
                                .progressViewStyle(CircularProgressViewStyle(tint: Color(hex: "#0D0D0D")))
                        } else {
                            Image(systemName: "play.fill")
                        }
                        Text(utilities.isSpeedTestRunning ? "Stop Test" : "Run Speed Test")
                    }
                }
                .buttonStyle(UXPrimaryButtonStyle(scale: utilities.textScaleFactor))
                .accessibilityLabel(utilities.isSpeedTestRunning ? "Stop the running speed test" : "Run speed test")
                .padding(.horizontal, UXSpacing.lg)

                // Idle state: a bare Run button with no results reads as
                // broken, say what the pane does until the first run.
                if !utilities.isSpeedTestRunning, utilities.lastSpeedTest == "Not tested" {
                    Text("Measures download + upload against a nearby server. Takes ~10s.")
                        .font(UXType.micro(utilities.textScaleFactor))
                        .fontWeight(.regular)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, UXSpacing.lg)
                }

                // Speed results with visual indicators
                if utilities.lastSpeedTest != "Not tested" && utilities.lastSpeedTest != "Testing..." && utilities.lastSpeedTest != "Cancelled" && !utilities.isSpeedTestRunning {
                    LazyVGrid(columns: [
                        GridItem(.flexible()),
                        GridItem(.flexible())
                    ], spacing: UXSpacing.sm) {
                        // Download speed
                        VStack(spacing: UXSpacing.xs + 2) {
                            HStack(spacing: UXSpacing.xs) {
                                Image(systemName: "arrow.down")
                                    .font(UXType.rowTitle(utilities.textScaleFactor))
                                    .foregroundColor(.secondary)
                                Text("Download")
                                    .font(UXType.label(utilities.textScaleFactor))
                                    .foregroundColor(.primary)
                            }

                            Text(utilities.lastSpeedTest)
                                .font(UXType.stat(utilities.textScaleFactor))
                                .foregroundColor(.primary)

                            // Speed indicator bars (2px slivers: xs floor with
                            // square ends would read as dots, not bars).
                            HStack(spacing: 2) {
                                ForEach(0..<5) { index in
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(index < speedBarsForSpeed(utilities.lastSpeedTest) ? UXColors.ember : UXColors.ember.opacity(0.3))
                                        .frame(width: 4, height: 8)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, UXSpacing.sm)
                        .padding(.horizontal, UXSpacing.md)
                        .uxCard()

                        // Upload speed
                        VStack(spacing: UXSpacing.xs + 2) {
                            HStack(spacing: UXSpacing.xs) {
                                Image(systemName: "arrow.up")
                                    .font(UXType.rowTitle(utilities.textScaleFactor))
                                    .foregroundColor(.secondary)
                                Text("Upload")
                                    .font(UXType.label(utilities.textScaleFactor))
                                    .foregroundColor(.primary)
                            }

                            Text(utilities.lastUploadTest)
                                .font(UXType.stat(utilities.textScaleFactor))
                                .foregroundColor(.primary)

                            // Speed indicator bars (same 1px sliver rule as above).
                            HStack(spacing: 2) {
                                ForEach(0..<5) { index in
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(index < speedBarsForSpeed(utilities.lastUploadTest) ? UXColors.ember : UXColors.ember.opacity(0.3))
                                        .frame(width: 4, height: 8)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, UXSpacing.sm)
                        .padding(.horizontal, UXSpacing.md)
                        .uxCard()
                    }
                    .padding(.horizontal, UXSpacing.lg)
                }

                // Named phase + elapsed seconds while a run is in flight
                // (audit SP1: the popover showed two static "Testing…" tiles
                // with no idea which stage was running).
                if utilities.isSpeedTestRunning {
                    VStack(spacing: UXSpacing.xxs) {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let elapsed = utilities.speedTestStartedAt
                                .map { max(0, Int(context.date.timeIntervalSince($0))) } ?? 0
                            HStack(spacing: UXSpacing.xs) {
                                ProgressView().controlSize(.small)
                                Text("\(utilities.speedTestPhase ?? "Testing connection") · \(elapsed)s")
                                    .font(UXType.micro(utilities.textScaleFactor))
                                    .foregroundColor(.secondary)
                                Spacer()
                            }
                        }
                        // Determinate: each leg has a fixed budget, so the bar is a
                        // real position rather than a spinner (audit SP1).
                        ProgressView(value: min(max(utilities.speedTestFraction, 0), 1))
                            .progressViewStyle(.linear)
                            .tint(UXColors.ember)
                        HStack(spacing: UXSpacing.xs) {
                            Text(utilities.speedTestLiveMbps
                                 .map { String(format: "%.1f Mbps now", $0) } ?? "Measuring…")
                                .font(UXType.micro(utilities.textScaleFactor))
                                .foregroundColor(utilities.speedTestLiveMbps == nil ? .secondary : UXColors.ember)
                            Spacer()
                        }
                    }
                    .padding(.horizontal, UXSpacing.lg)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Speed test \(utilities.speedTestPhase ?? "running"), \(Int(utilities.speedTestFraction * 100)) percent")
                } else if let error = utilities.speedTestError {
                    // A failed run says why and what to do (audit SP1: the pane showed
                    // "Test failed" with no cause).
                    HStack(alignment: .top, spacing: UXSpacing.xs) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 11))
                            .foregroundColor(UXStatus.warning)
                        Text(error)
                            .font(UXType.micro(utilities.textScaleFactor))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                    }
                    .padding(.horizontal, UXSpacing.lg)
                    .accessibilityLabel("Speed test failed: \(error)")
                }

                // History (same SpeedHistory store as the palette: average,
                // best, last runs, CSV + clear). Tested-but-empty (a reset
                // wiped runs, not the readout) says so instead of blank.
                if utilities.speedRuns.isEmpty,
                   utilities.lastSpeedTest != "Not tested",
                   !utilities.isSpeedTestRunning {
                    Text("No runs recorded yet, next test starts the history.")
                        .font(UXType.micro(utilities.textScaleFactor))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, UXSpacing.lg)
                }
                if !utilities.speedRuns.isEmpty {
                    VStack(alignment: .leading, spacing: UXSpacing.xs) {
                        HStack(spacing: UXSpacing.sm) {
                            Text("History (\(utilities.speedRuns.count))")
                                .font(UXType.label(utilities.textScaleFactor))
                                .foregroundColor(.secondary)
                            Spacer()
                            if let avg = SpeedHistory.average(utilities.speedRuns) {
                                Text("avg \(Int(avg.down))/\(Int(avg.up))")
                                    .font(UXType.micro(utilities.textScaleFactor))
                                    .foregroundColor(.secondary)
                                    .accessibilityLabel("Average download \(Int(avg.down)), upload \(Int(avg.up)) megabits")
                            }
                            if let best = SpeedHistory.best(utilities.speedRuns) {
                                Text("best \(Int(best.downMbps))")
                                    .font(UXType.micro(utilities.textScaleFactor))
                                    .foregroundColor(.secondary)
                                    .accessibilityLabel("Best download \(Int(best.downMbps)) megabits")
                            }
                        }
                        ForEach(utilities.speedRuns.suffix(5).reversed(), id: \.date) { run in
                            HStack(spacing: UXSpacing.sm) {
                                Text(SpeedHistory.shortDate(run.date))
                                    .font(UXType.micro(utilities.textScaleFactor))
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text("\(Int(run.downMbps)) ↓ \(Int(run.upMbps)) ↑")
                                    .font(UXType.caption(utilities.textScaleFactor))
                                    .foregroundColor(.primary)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("Run \(SpeedHistory.shortDate(run.date)): \(Int(run.downMbps)) down, \(Int(run.upMbps)) up")
                        }
                        HStack(spacing: UXSpacing.sm) {
                            Button("Copy CSV") {
                                utilities.copyToClipboard(SpeedHistory.csv(utilities.speedRuns))
                            }
                            .buttonStyle(.plain)
                            .font(UXType.caption(utilities.textScaleFactor))
                            .foregroundColor(UXColors.ember)
                            .frame(minHeight: 24)
                            .accessibilityLabel("Copy speed history as CSV")
                            Spacer()
                            Button("Clear History") {
                                utilities.clearSpeedRuns()
                            }
                            .buttonStyle(.plain)
                            .font(UXType.caption(utilities.textScaleFactor))
                            .foregroundColor(UXColors.ember)
                            .frame(minHeight: 24)
                            .accessibilityLabel("Clear speed history")
                        }
                    }
                    .padding(.horizontal, UXSpacing.lg)
                }
            }
            .padding(.bottom, UXSpacing.sm)
            
        case .emptyTrash:
            let trashHasItems = utilities.trashItemCount > 0
            VStack(spacing: UXSpacing.md) {
                // Trash status indicator
                HStack(spacing: UXSpacing.md) {
                    // Trash icon with fill indicator
                    ZStack {
                        Image(systemName: trashHasItems ? "trash.fill" : "trash")
                            .font(.system(size: scaled(20), weight: .medium))
                            .foregroundColor(trashHasItems ? UXStatus.warning : .secondary)

                        // Item count badge
                        if trashHasItems {
                            Text("\(min(utilities.trashItemCount, 99))")
                                .font(.system(size: scaled(10), weight: .bold))
                                .foregroundColor(.white)
                                .padding(2)
                                .frame(minWidth: 16, minHeight: 16)
                                .background(
                                    Circle()
                                        .fill(UXStatus.danger)
                                )
                                .offset(x: 8, y: -8)
                        }
                    }

                    VStack(alignment: .leading, spacing: UXSpacing.xs) {
                        HStack(spacing: UXSpacing.xs + 2) {
                            Text("Trash")
                                .font(UXType.rowTitle(utilities.textScaleFactor))
                                .foregroundColor(.primary)

                            StatusBadge(
                                text: trashHasItems ? "Has Items" : "Empty",
                                tint: trashHasItems ? UXStatus.warning : UXStatus.active,
                                scale: utilities.textScaleFactor
                            )
                        }

                        HStack(spacing: UXSpacing.xs) {
                            Text("\(utilities.trashItemCount) items")
                                .font(UXType.label(utilities.textScaleFactor))
                                .fontWeight(.regular)
                                .foregroundColor(.secondary)

                            LiveIndicator(scale: utilities.textScaleFactor)
                        }
                    }

                    Spacer()
                }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.vertical, UXSpacing.md)
                .uxCard(tint: trashHasItems ? UXStatus.warning : UXStatus.active)
                .padding(.horizontal, UXSpacing.lg)

                // Trash actions, vertical stack so the long Empty label and
                // Details never share one squeezed line at narrow widths.
                if trashHasItems {
                    VStack(alignment: .leading, spacing: UXSpacing.sm) {
                        Button(action: {
                            showingEmptyTrashConfirm = true
                        }) {
                            HStack(spacing: UXSpacing.xs + 2) {
                                Image(systemName: "trash")
                                Text(utilities.isEmptyingTrash ? "Emptying…" : "Empty Trash (\(utilities.trashItemCount) items)")
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                        .buttonStyle(UXSecondaryButtonStyle(tint: UXStatus.danger, scale: utilities.textScaleFactor))
                        .accessibilityLabel("Empty trash, \(utilities.trashItemCount) items")
                        .disabled(utilities.isEmptyingTrash)
                        .confirmationDialog(
                            "Empty the Trash?",
                            isPresented: $showingEmptyTrashConfirm,
                            titleVisibility: .visible
                        ) {
                            Button("Empty \(utilities.trashItemCount) Items", role: .destructive) {
                                utilities.emptyTrash()
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Everything in the Trash will be permanently deleted. This can't be undone.")
                        }

                        ActionChip(icon: "list.bullet", title: "Details", scale: utilities.textScaleFactor) {
                            // Open first, close after: the old close-then-open
                            // order could leave Finder behind the curtain with
                            // the popover already gone.
                            utilities.showMoreTrashDetails()
                        }
                    }
                    .padding(.horizontal, UXSpacing.lg)
                    if let trashError = utilities.emptyTrashError {
                        Label(trashError, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundColor(UXStatus.danger)
                            .lineLimit(2)
                            .padding(.horizontal, UXSpacing.lg)
                    }
                }
            }
            .padding(.bottom, UXSpacing.sm)
            
        case .emoji:
            EmojiPickerPane(
                utilities: utilities,
                onPick: { char in
                    let result = utilities.pastePlainTextPick(
                        char,
                        copyOnly: PasteBack.isCopyOnly(
                            modifiers: NSEvent.modifierFlags),
                        addToHistory: true)
                    switch result {
                    case .pasting:
                        popover.performClose(nil)
                    case .copiedOnly:
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            popover.performClose(nil)
                        }
                    case .blockedNotice:
                        break
                    }
                },
                compact: true
            )
            // Intrinsic + max-height: the pane owns its internal scroll, so
            // a fixed 300pt frame clipped small popovers and wasted room.
            // Reserve ~150pt for header + the expanded row above.
            .frame(maxHeight: max(180, utilities.popoverHeight - 150))
            .padding(.vertical, UXSpacing.sm)
            .padding(.horizontal, UXSpacing.sm)
            .padding(.bottom, UXSpacing.sm)

        case .devTools:
            DevToolsPane(utilities: utilities, compact: true)
                .frame(maxHeight: max(220, utilities.popoverHeight - 110))
                .padding(.vertical, UXSpacing.sm)
                .padding(.horizontal, UXSpacing.lg)
                .padding(.bottom, UXSpacing.sm)

        case .colorPicker:
            // History grows unbounded with no internal scroll: cap instead
            // of clipping, and let the pane scroll internally past the cap.
            ScrollView(.vertical, showsIndicators: false) {
                ColorPickerPane(utilities: utilities, compact: true)
            }
            .frame(maxHeight: max(200, utilities.popoverHeight - 110))
            .padding(.vertical, UXSpacing.sm)
            .padding(.horizontal, UXSpacing.lg)
            .padding(.bottom, UXSpacing.sm)

        case .pomodoro:
            PomodoroPane(pomodoro: utilities.pomodoro, compact: true)
                // Intrinsic was ~210pt; the old fixed 330 left ~100pt of
                // dead space. Pad slightly so the ring never clips.
                .frame(maxHeight: min(max(240, utilities.popoverHeight - 120), 340))
                .padding(.vertical, UXSpacing.sm)
                .padding(.horizontal, UXSpacing.lg)
                .padding(.bottom, UXSpacing.sm)

        case .defaultBrowser:
            VStack(spacing: UXSpacing.md) {
                // Current default browser indicator
                HStack(spacing: UXSpacing.md) {
                    Image(systemName: iconForBrowser(utilities.currentDefaultBrowser ?? ""))
                        .font(.system(size: scaled(20), weight: .medium))
                        .foregroundColor(UXStatus.info)

                    VStack(alignment: .leading, spacing: UXSpacing.xs) {
                        HStack(spacing: UXSpacing.xs + 2) {
                            Text("Default Browser")
                                .font(UXType.rowTitle(utilities.textScaleFactor))
                                .foregroundColor(.primary)

                            StatusBadge(
                                text: "\(utilities.availableBrowsers.count) found",
                                tint: utilities.availableBrowsers.count > 1 ? UXStatus.info : Color.gray,
                                scale: utilities.textScaleFactor
                            )
                        }

                        Text(utilities.currentDefaultBrowser ?? "Not set")
                            .font(UXType.caption(utilities.textScaleFactor))
                            .fontWeight(.medium)
                            .foregroundColor(.primary)
                    }

                    Spacer()

                    // Manual rescan: installing a browser while the pane is
                    // open otherwise needs a collapse/re-expand to appear.
                    UXGhostIconButton(
                        icon: "arrow.clockwise",
                        size: 11,
                        help: "Rescan for browsers",
                        accessibilityLabel: "Rescan for browsers",
                        scale: utilities.textScaleFactor
                    ) {
                        utilities.refreshBrowsers()
                    }
                }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.vertical, UXSpacing.md)
                .uxCard(tint: UXStatus.info)
                .padding(.horizontal, UXSpacing.lg)

                // Browser selection
                if utilities.availableBrowsers.isEmpty {
                    // Loading state
                    HStack(spacing: UXSpacing.sm) {
                        ProgressView()
                            .scaleEffect(0.6)
                        Text("Scanning for browsers...")
                            .font(UXType.label(utilities.textScaleFactor))
                            .fontWeight(.regular)
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, UXSpacing.lg)
                    .padding(.vertical, UXSpacing.sm)
                } else if utilities.availableBrowsers.count == 1 {
                    // Single browser
                    VStack(spacing: UXSpacing.sm) {
                        HStack(spacing: UXSpacing.sm) {
                            Image(systemName: iconForBrowser(utilities.availableBrowsers[0]))
                                .font(.system(size: scaled(14), weight: .medium))
                                .foregroundColor(UXStatus.info)

                            VStack(alignment: .leading, spacing: UXSpacing.xxs) {
                                Text(utilities.availableBrowsers[0])
                                    .font(UXType.caption(utilities.textScaleFactor))
                                    .fontWeight(.medium)
                                    .foregroundColor(.primary)
                                Text("Only browser available")
                                    .font(UXType.micro(utilities.textScaleFactor))
                                    .fontWeight(.regular)
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            Image(systemName: "checkmark.circle.fill")
                                .font(UXType.rowTitle(utilities.textScaleFactor))
                                .foregroundColor(UXStatus.active)
                        }
                        .padding(.horizontal, UXSpacing.lg)
                        .padding(.vertical, UXSpacing.sm)
                        .uxCard(tint: UXStatus.active)
                        .padding(.horizontal, UXSpacing.lg)

                        Text("Install additional browsers to switch between them")
                            .font(UXType.micro(utilities.textScaleFactor))
                            .fontWeight(.regular)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, UXSpacing.lg)
                    }
                } else {
                    // Adaptive grid: 2 columns when wide, collapses to 1 at
                    // 200pt instead of squeezing ~90pt cells.
                    LazyVGrid(columns: [
                        GridItem(.adaptive(minimum: 96 * utilities.textScaleFactor, maximum: .infinity))
                    ], spacing: UXSpacing.sm) {
                        ForEach(utilities.availableBrowsers, id: \.self) { browser in
                            let isCurrent = utilities.currentDefaultBrowser == browser
                            Button(action: {
                                utilities.setDefaultBrowser(browser)
                                // Resolution + LS call now hop to browserQueue:
                                // re-check the error after it lands instead of
                                // reading it synchronously (always nil here).
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                    if utilities.browserError == nil {
                                        popover.performClose(nil)
                                    }
                                }
                            }) {
                                VStack(spacing: UXSpacing.xs + 2) {
                                    HStack(spacing: UXSpacing.xs + 2) {
                                        Image(systemName: iconForBrowser(browser))
                                            .font(UXType.rowTitle(utilities.textScaleFactor))
                                            .foregroundColor(isCurrent ? .white : UXStatus.info)

                                        Text(browser)
                                            .font(UXType.label(utilities.textScaleFactor))
                                            .foregroundColor(isCurrent ? .white : .primary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }

                                    // Selection indicator
                                    HStack(spacing: UXSpacing.xs) {
                                        Image(systemName: isCurrent ? "checkmark.circle.fill" : "circle")
                                            .font(UXType.micro(utilities.textScaleFactor))
                                            .foregroundColor(isCurrent ? .white : .secondary)

                                        Text(isCurrent ? "Current" : "Available")
                                            .font(UXType.micro(utilities.textScaleFactor))
                                            .fontWeight(.regular)
                                            .foregroundColor(isCurrent ? .white : .secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, UXSpacing.sm)
                                .padding(.horizontal, UXSpacing.sm)
                                .background(
                                    RoundedRectangle(cornerRadius: UXRadius.sm)
                                        .fill(isCurrent ? UXColors.ember : Color(NSColor.controlBackgroundColor))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: UXRadius.sm)
                                                .stroke(isCurrent ? Color.clear : Color.secondary.opacity(0.2), lineWidth: 1)
                                        )
                                )
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                    }
                    .padding(.horizontal, UXSpacing.lg)
                }
                if let browserError = utilities.browserError {
                    Label(browserError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundColor(UXStatus.danger)
                        .lineLimit(2)
                        .padding(.horizontal, UXSpacing.lg)
                }
                if let pending = utilities.browserSwitchPending,
                   utilities.currentDefaultBrowser != pending {
                    // Say what the system dialog will do to you BEFORE you
                    // click (audit DB1): dismissing it with "Keep current"
                    // reverts the row, which reads as a silent failure unless
                    // the pane prepared you for it.
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Confirm the switch to \(pending) in the system dialog…", systemImage: "hourglass")
                        Text("Choosing \"Keep current\" there leaves \(utilities.currentDefaultBrowser ?? "the current browser") set.")
                            .font(.caption2)
                    }
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .padding(.horizontal, UXSpacing.lg)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.bottom, UXSpacing.sm)
            .onAppear {
                utilities.refreshBrowsers()
            }
        }
    }
    
    // MARK: - Helper Functions
    private func batteryIconForPercentage(_ percentage: Int) -> String {
        switch percentage {
        case 0...20:
            return "battery.25"
        case 21...50:
            return "battery.50"
        case 51...75:
            return "battery.75"
        default:
            return "battery.100"
        }
    }
    
    private func batteryColorForPercentage(_ percentage: Int) -> Color {
        switch percentage {
        case 0...20:
            return UXStatus.danger
        case 21...50:
            return UXStatus.warning
        default:
            return UXStatus.active
        }
    }
    
    private func speedBarsForSpeed(_ speedString: String) -> Int {
        // Non-numeric states ("Test failed", "Cancelled", "Not tested") show
        // zero bars instead of a phantom 1 ("Test failed" contains no digits
        // today, but "Cancelled" parses nothing either, be explicit).
        guard speedString.rangeOfCharacter(from: .decimalDigits) != nil else { return 0 }
        // Extract numeric value from speed string (e.g., "25.3 Mbps" -> 25.3)
        let components = speedString.components(separatedBy: CharacterSet.decimalDigits.inverted)
        guard let firstNumber = components.compactMap({ Double($0) }).first else { return 0 }
        
        // Map speed ranges to bar count (1-5 bars)
        switch firstNumber {
        case 0..<5:
            return 1
        case 5..<25:
            return 2
        case 25..<50:
            return 3
        case 50..<100:
            return 4
        default:
            return 5
        }
    }
    
    /// Monochrome browser glyphs (popover chrome discipline): every browser
    /// gets a DISTINCT symbol so rows are scannable, but all render in the
    /// same secondary tint at the call site — brand color never enters the
    /// chrome. The old map sent Chrome/Edge/Arc all to `globe`.
    private func iconForBrowser(_ browserName: String) -> String {
        let name = browserName.lowercased()

        if name.contains("safari") {
            return "safari.fill"
        } else if name.contains("chrome") {
            return "c.circle.fill"
        } else if name.contains("firefox") {
            return "flame.fill"
        } else if name.contains("edge") {
            return "e.circle.fill"
        } else if name.contains("opera") {
            return "o.circle.fill"
        } else if name.contains("brave") {
            return "shield.fill"
        } else if name.contains("arc") {
            return "a.circle.fill"
        } else if name.contains("vivaldi") {
            return "v.circle.fill"
        } else if name.contains("chromium") {
            return "hexagon.fill"
        } else if name.contains("tor") {
            return "lock.shield.fill"
        } else {
            return "globe.americas.fill"
        }
    }
    

}

// Compact bordered button used by the temp-note actions
// MARK: - Utility Section Enum (updated)
enum UtilitySection: CaseIterable {
    case keepAwake
    case clipboardHistory
    case snippets
    case qrGenerator
    case fileCompressor
    case batchRename
    case tempNote
    case autoTyping
    case edgeGlow
    case macVision
    case translate
    case windowSnap
    case screenRuler
    case systemMonitor
    case screenshot
    case calendar
    case gifRecorder

    case batteryHealth
    case networkMonitor
    case publicIP
    case speedTest
    case defaultBrowser
    case emptyTrash
    case emoji
    case devTools
    case colorPicker
    case pomodoro
}

// MARK: - Shared Utility Catalog
// Single source of truth for utility names, icons, order and status text.
// Both the menu-bar dropdown (ContentView) and the command palette build
// their lists from here, so the two surfaces always stay in sync and a
// utility cannot be renamed in one place but not the other.
extension UtilitySection {
    /// Order utilities appear in the menu-bar dropdown and the palette dock.
    static let displayOrder: [UtilitySection] = [
        .keepAwake, .clipboardHistory, .snippets, .qrGenerator, .fileCompressor,
        .batchRename,
        .tempNote, .emoji, .devTools, .colorPicker, .pomodoro, .autoTyping, .edgeGlow, .macVision, .translate, .windowSnap, .screenRuler, .systemMonitor, .screenshot, .batteryHealth,
        .networkMonitor, .publicIP, .speedTest, .defaultBrowser, .emptyTrash, .calendar, .gifRecorder
    ]

    /// Order for the Settings → Utilities grid: enabled utilities first, the
    /// disabled ones after them, fixed catalog positions inside each group
    /// (audit/12-settings-restructure.md). Switching a utility on never
    /// reorders anything; switching one off drops it below every enabled one.
    /// The popover and the palette list enabled utilities only, so their
    /// `displayOrder` order is this same order with the second group absent,
    /// never a different one.
    static func orderedForDisplay(enabled: (UtilitySection) -> Bool) -> [UtilitySection] {
        displayOrder.filter(enabled) + displayOrder.filter { !enabled($0) }
    }

    /// Card title in Settings → Utilities. Same as `displayName` except where
    /// Settings has carried a longer label than the popover row; kept verbatim
    /// so the restructure renames nothing by accident.
    var settingsTitle: String {
        switch self {
        case .clipboardHistory: return "Clipboard History"
        case .batteryHealth: return "Battery Health"
        case .networkMonitor: return "Network Monitor"
        case .emptyTrash: return "Empty Trash"
        default: return displayName
        }
    }

    /// One-line description under the card title, and under the header on the
    /// utility's own Settings page. These are the strings the grid used to
    /// spell out once per hand-written card.
    var gridSummary: String {
        switch self {
        case .keepAwake: return "Prevent system sleep"
        case .clipboardHistory: return "Track clipboard changes"
        case .snippets: return "Save and reuse text"
        case .qrGenerator: return "Generate QR codes"
        case .fileCompressor: return "Compress files"
        case .batchRename: return "Rename files by pattern, with undo"
        case .tempNote: return "Quick temporary notes"
        case .autoTyping: return "Type clipboard content automatically"
        case .macVision: return "OCR text capture from screen"
        case .translate: return "Translate, polish, summarize via your AI key"
        case .windowSnap: return "Tile windows: halves, thirds, maximize"
        case .calendar: return "Upcoming meetings with one-click join"
        case .gifRecorder: return "Silent screen captures, edited to GIF"
        case .screenRuler: return "Measure anything on screen"
        case .systemMonitor: return "CPU, memory, disk, network at a glance"
        case .screenshot: return "Capture regions and mark them up"
        case .batteryHealth: return "Monitor battery status"
        case .networkMonitor: return "View network info"
        case .publicIP: return "Check external IP"
        case .speedTest: return "Test internet speed"
        case .defaultBrowser: return "Quick browser access"
        case .emptyTrash: return "Quick trash cleanup"
        case .edgeGlow: return "Screen edge desktop switching"
        case .emoji: return "Find and copy emoji"
        case .devTools: return "Format, encode, hash text"
        case .colorPicker: return "Pick colors from the screen"
        case .pomodoro: return "Focus timer with breaks"
        }
    }

    /// Canonical user-facing name.
    var displayName: String {
        switch self {
        case .keepAwake: return "Keep Awake"
        case .clipboardHistory: return "Clipboard"
        case .snippets: return "Snippets"
        case .qrGenerator: return "QR Generator"
        case .fileCompressor: return "File Compressor"
        case .batchRename: return "Batch Rename"
        case .tempNote: return "Temp Note"
        case .emoji: return "Emoji"
        case .devTools: return "Dev Tools"
        case .colorPicker: return "Color Picker"
        case .pomodoro: return "Pomodoro"
        case .autoTyping: return "Auto Typing"
        case .edgeGlow: return "Desktop Switch"
        case .macVision: return "Mac Vision"
        case .translate: return "Translate"
        case .windowSnap: return "Window Snap"
        case .screenRuler: return "Screen Ruler"
        case .systemMonitor: return "System"
        case .screenshot: return "Screenshot"
        case .calendar: return "Calendar"
        case .gifRecorder: return "GIF Recorder"
        case .batteryHealth: return "Battery"
        case .networkMonitor: return "Network"
        case .publicIP: return "Public IP"
        case .speedTest: return "Speed Test"
        case .defaultBrowser: return "Default Browser"
        case .emptyTrash: return "Trash"
        }
    }

    /// Canonical SF Symbol used by the dropdown and the palette dock.
    var symbolName: String {
        switch self {
        case .keepAwake: return "moon.zzz"
        case .clipboardHistory: return "doc.on.clipboard"
        case .snippets: return "note.text"
        case .qrGenerator: return "qrcode"
        case .fileCompressor: return "arrow.down.circle"
        case .batchRename: return "textformat.abc"
        case .tempNote: return "square.and.pencil"
        case .emoji: return "face.smiling"
        case .devTools: return "curlybraces"
        case .colorPicker: return "eyedropper"
        case .pomodoro: return "timer"
        case .autoTyping: return "text.cursor"
        case .edgeGlow: return "rectangle.lefthalf.inset.filled.arrow.left"
        case .macVision: return "viewfinder"
        case .translate: return "character.bubble"
        case .windowSnap: return "rectangle.split.2x1"
        case .screenRuler: return "ruler"
        case .systemMonitor: return "cpu"
        case .screenshot: return "camera.viewfinder"
        case .calendar: return "calendar"
        case .gifRecorder: return "film"
        case .batteryHealth: return "battery.100"
        case .networkMonitor: return "network"
        case .publicIP: return "globe"
        case .speedTest: return "speedometer"
        case .defaultBrowser: return "globe"
        case .emptyTrash: return "trash"
        }
    }

    /// Stable id the command palette uses to focus this utility's pane.
    var paletteUtilityID: String {
        switch self {
        case .keepAwake: return "keep_awake"
        case .clipboardHistory: return "clipboard"
        case .snippets: return "snippets"
        case .qrGenerator: return "qr"
        case .fileCompressor: return "file"
        case .batchRename: return "batch_rename"
        case .tempNote: return "temp_note"
        case .emoji: return "emoji"
        case .devTools: return "dev_tools"
        case .colorPicker: return "color_picker"
        case .pomodoro: return "pomodoro"
        case .autoTyping: return "auto_typing"
        case .edgeGlow: return "edge_glow"
        case .macVision: return "mac_vision"
        case .translate: return "translate"
        case .windowSnap: return "window_snap"
        case .screenRuler: return "screen_ruler"
        case .systemMonitor: return "system_monitor"
        case .screenshot: return "screenshot"
        case .calendar: return "calendar"
        case .gifRecorder: return "gif_recorder"
        case .batteryHealth: return "battery"
        case .networkMonitor: return "network"
        case .publicIP: return "public_ip"
        case .speedTest: return "speed_test"
        case .defaultBrowser: return "default_browser"
        case .emptyTrash: return "empty_trash"
        }
    }

    /// Grouping for the popover list. Productivity tools first, live system
    /// monitors second, matches the README's own organization.
    enum Category: String, CaseIterable {
        case productivity = "Utilities"
        case monitoring = "Monitoring"
    }

    var category: Category {
        switch self {
        case .batteryHealth, .networkMonitor, .publicIP, .speedTest,
             .defaultBrowser, .emptyTrash, .calendar:
            return .monitoring
        default:
            return .productivity
        }
    }

    /// Search keywords for the popover filter (superset of the display name).
    var searchKeywords: String {
        switch self {
        case .keepAwake: return "keep awake sleep caffeinate insomnia display"
        case .clipboardHistory: return "clipboard copy paste history manager"
        case .snippets: return "snippets text expander templates abbreviation"
        case .qrGenerator: return "qr code generator scan"
        case .fileCompressor: return "compress file image pdf shrink size"
        case .batchRename: return "batch rename files pattern regex counter exif sequential"
        case .tempNote: return "note scratchpad text temporary memo"
        case .emoji: return "emoji emoticon symbols picker"
        case .devTools: return "developer json base64 hash uuid timestamp tools format transform"
        case .colorPicker: return "color picker eyedropper hex rgb"
        case .pomodoro: return "pomodoro timer focus break productivity"
        case .autoTyping: return "auto type keyboard typing automation"
        case .edgeGlow: return "edge glow desktop spaces switch mission control"
        case .macVision: return "ocr vision text capture screen recognition"
        case .translate: return "translate language spanish french polish summarize"
        case .windowSnap: return "window snap tile halves thirds maximize left right display screen"
        case .screenRuler: return "screen ruler measure pixels distance size width height"
        case .systemMonitor: return "system monitor cpu memory ram disk thermal processes load"
        case .screenshot: return "screenshot capture annotate markup arrow blur pin region image"
        case .calendar: return "calendar meetings events schedule join zoom meet"
        case .gifRecorder: return "gif record screen capture video silent"
        case .batteryHealth: return "battery health charge cycle capacity"
        case .networkMonitor: return "network wifi ip address local interface"
        case .publicIP: return "public ip address internet external isp"
        case .speedTest: return "speed test internet download upload ping bandwidth"
        case .defaultBrowser: return "browser default safari chrome firefox"
        case .emptyTrash: return "trash empty delete finder clean"
        }
    }

    /// Canonical live status line shown under the utility name.
    func statusText(_ u: Utilities) -> String {
        switch self {
        case .keepAwake:
            if u.isKeepAwakeActive, let duration = u.currentKeepAwakeDuration {
                return "Active: \(duration.displayName)"
            }
            return "Inactive"
        case .clipboardHistory:
            if u.isClipboardPaused { return "Paused" }
            return "\(u.clipboardHistory.count) items"
        case .snippets:
            return "\(u.snippets.count) snippets"
        case .qrGenerator:
            return "\(u.qrCodes.count) codes"
        case .fileCompressor:
            return "\(u.compressedFiles.count) files"
        case .batchRename:
            return u.renameBatches.isEmpty ? "Ready" : "\(u.renameBatches.count) logged"
        case .tempNote:
            return u.tempNoteContent.isEmpty ? "Empty" : "\(u.tempNoteContent.count) chars"
        case .autoTyping:
            return u.autoTypingManager.isTyping ? "Typing..." : "Ready"
        case .emoji:
            return "\(EmojiCatalog.count) symbols"
        case .devTools:
            return "Format & transform"
        case .colorPicker:
            return "\(u.colorPickerHistory.count) colors"
        case .pomodoro:
            return u.pomodoro.statusText
        case .edgeGlow:
            return u.edgeGlowManager.edgeGlowEnabled ? "Active" : "Inactive"
        case .macVision:
            return u.isMacVisionCapturing ? "Capturing..." : "Ready"
        case .translate:
            if u.translateSession.isTranslating { return "Translating..." }
            return "Ready"
        case .windowSnap:
            return u.windowSnapManager.statusText
        case .screenRuler:
            if u.isRulerActive { return "Measuring…" }
            return u.lastRulerMeasurement ?? "Ready"
        case .systemMonitor:
            if let cpu = u.sysCPUPercent { return "\(Int(cpu))% CPU" }
            return "Ready"
        case .screenshot:
            return u.screenshotStatus
        case .gifRecorder:
            if u.screenRecorder.isRecording { return "● \(u.screenRecorder.elapsedText)" }
            return u.screenRecorder.lastGIFURL == nil ? "Ready" : "Saved"
        case .calendar:
            if u.calendarAccessDenied { return "Needs access" }
            if let live = u.upcomingMeetings.first(where: { $0.isLive }) {
                return "Now: \(live.title.prefix(24))"
            }
            if let next = MeetingAgenda.nextLiveOrUpcoming(u.upcomingMeetings) {
                return "\(CalendarMeetings.countdownText(for: next)) · \(next.title.prefix(20))"
            }
            return "No events"
        case .batteryHealth:
            if !u.batteryHasPolled { return "Checking…" }
            if !u.batteryIsPresent { return "No battery" }
            return "\(u.batteryPercentage)% Live"
        case .networkMonitor:
            return u.localIP != "Loading..." ? "\(u.localIP) Live" : "Loading..."
        case .publicIP:
            return u.publicIP != "Loading..." ? "\(u.publicIP) Live" : "Loading..."
        case .speedTest:
            return u.lastSpeedTest
        case .defaultBrowser:
            return u.currentDefaultBrowser ?? "Not set"
        case .emptyTrash:
            return "\(u.trashItemCount) items Live"
        }
    }
}

// MARK: - Temp Note View
struct TempNoteView: View {
    @ObservedObject var utilities: Utilities
    @State private var copiedFlash = false
    @State private var showingClearConfirm = false
    @State private var pastedFlash: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.sm) {
            // Text input area with keyboard shortcuts
            TextEditor(text: Binding(
                get: { utilities.tempNoteContent },
                set: { utilities.tempNoteContent = $0 }
            ))
            .font(UXType.caption(utilities.textScaleFactor))
            .frame(height: 80)
            .padding(UXSpacing.sm)
            .uxCard()

            // Action buttons, flow layout wraps at narrow widths instead of
            // compressing the three chips mid-word.
            PopoverFlowLayout(horizontalSpacing: UXSpacing.sm, verticalSpacing: UXSpacing.xs) {
                ActionChip(icon: copiedFlash ? "checkmark" : "doc.on.doc",
                           title: copiedFlash ? "Copied!" : "Copy",
                           scale: utilities.textScaleFactor,
                           isDisabled: utilities.tempNoteContent.isEmpty) {
                    utilities.copyToClipboard(utilities.tempNoteContent)
                    copiedFlash = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copiedFlash = false
                    }
                }

                ActionChip(icon: "clipboard",
                           title: pastedFlash ?? "Paste",
                           scale: utilities.textScaleFactor) {
                    guard let clipboardContent = NSPasteboard.general.string(forType: .string),
                          !clipboardContent.isEmpty else {
                        pastedFlash = "Empty!"
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            pastedFlash = nil
                        }
                        return
                    }
                    guard (utilities.tempNoteContent + clipboardContent).utf8.count <= Utilities.maxTempNoteBytes else {
                        pastedFlash = "Too big!"
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            pastedFlash = nil
                        }
                        return
                    }
                    utilities.tempNoteContent += clipboardContent
                    pastedFlash = "Pasted!"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        pastedFlash = nil
                    }
                }

                ActionChip(icon: "xmark",
                           title: "Clear",
                           tint: UXStatus.danger,
                           scale: utilities.textScaleFactor,
                           isDisabled: utilities.tempNoteContent.isEmpty) {
                    showingClearConfirm = true
                }
                .confirmationDialog(
                    "Clear this note?",
                    isPresented: $showingClearConfirm,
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

            // Autosaved versions (last 5, 10min apart): recovery for bad
            // clears/pastes. Restore is undoable, same as Clear.
            if !utilities.tempNoteVersions.versions.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(utilities.tempNoteVersions.versions.reversed()), id: \.date) { snap in
                            HStack(spacing: UXSpacing.xs) {
                                Text(snap.date, style: .relative)
                                    .font(UXType.micro(utilities.textScaleFactor))
                                    .foregroundColor(.secondary)
                                Text(String(snap.body.components(separatedBy: "\n").first?.prefix(40) ?? ""))
                                    .font(UXType.micro(utilities.textScaleFactor))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer()
                                Button("Restore") {
                                    utilities.restoreTempNoteVersion(snap)
                                }
                                .buttonStyle(.plain)
                                .font(UXType.micro(utilities.textScaleFactor))
                                .foregroundColor(UXColors.ember)
                                .frame(minHeight: 24)
                                .accessibilityLabel("Restore this note version")
                            }
                        }
                    }
                } label: {
                    Text("Versions (\(utilities.tempNoteVersions.versions.count))")
                        .font(UXType.caption(utilities.textScaleFactor))
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.horizontal, UXSpacing.lg)
        .padding(.vertical, UXSpacing.sm)
        .padding(.bottom, UXSpacing.sm)
    }
}

// MARK: - Edge Glow View
struct EdgeGlowControlView: View {
    @ObservedObject var utilities: Utilities
    let popover: NSPopover
    
    // Use a computed binding to reduce body complexity
    private var edgeToggleBinding: Binding<Bool> {
        Binding(
            get: { utilities.edgeGlowManager.edgeGlowEnabled },
            set: { utilities.edgeGlowManager.setEnabled($0) }
        )
    }
    
    var body: some View {
        VStack(spacing: UXSpacing.md) {
            // Status indicator with icon
            HStack(spacing: UXSpacing.sm) {
                Image(systemName: utilities.edgeGlowManager.edgeGlowEnabled ? "rectangle.lefthalf.inset.filled.arrow.left" : "rectangle.dashed")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(utilities.edgeGlowManager.edgeGlowEnabled ? UXStatus.info : .secondary)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: UXSpacing.xxs) {
                    Text(utilities.edgeGlowManager.edgeGlowEnabled ? "Desktop Switch Active" : "Desktop Switch Disabled")
                        .font(UXType.rowTitle(utilities.textScaleFactor))
                        .foregroundColor(.primary)

                    Text(utilities.edgeGlowManager.edgeGlowEnabled ? "Click edges to switch desktops" : "Toggle to enable edge switching")
                        .font(UXType.micro(utilities.textScaleFactor))
                        .fontWeight(.regular)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    if utilities.edgeGlowManager.edgeGlowEnabled,
                       !utilities.edgeGlowManager.accessibilityTrusted {
                        Label("Needs Accessibility access to send the switch keys", systemImage: "exclamationmark.shield.fill")
                            .font(UXType.micro(utilities.textScaleFactor))
                            .foregroundColor(UXStatus.warning)
                            .lineLimit(2)
                    }
                    // Last edge-click failure (denied grant): inline + deep
                    // link, never console-only (parity with the Settings tab).
                    if let actionError = utilities.edgeGlowManager.edgeActionError {
                        Label(actionError, systemImage: "exclamationmark.circle.fill")
                            .font(UXType.micro(utilities.textScaleFactor))
                            .foregroundColor(UXStatus.danger)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(action: {
                            if let url = URL(string: AccessibilityPermission.settingsURLString) {
                                NSWorkspace.shared.open(url)
                            }
                        }) {
                            Text("Open Settings")
                                .font(UXType.micro(utilities.textScaleFactor))
                                .fontWeight(.semibold)
                                .foregroundColor(UXColors.ember)
                        }
                        .buttonStyle(.plain)
                        .frame(minHeight: 24)
                        .contentShape(Rectangle())
                        .help("Open Accessibility settings")
                        .accessibilityLabel("Open Accessibility settings")
                    }
                }

                Spacer()

                Toggle("", isOn: edgeToggleBinding)
                    .toggleStyle(SwitchToggleStyle())
                    .labelsHidden()
                    .accessibilityLabel("Desktop switch")
            }
            .padding(.horizontal, UXSpacing.lg)
            .padding(.vertical, UXSpacing.sm)
            .uxCard(tint: utilities.edgeGlowManager.edgeGlowEnabled ? UXStatus.info : nil)
            .padding(.horizontal, UXSpacing.lg)

            // Show current edge actions when enabled, flow wraps L/R at
            // narrow widths instead of squeezing them onto one line.
            if utilities.edgeGlowManager.edgeGlowEnabled {
                PopoverFlowLayout(horizontalSpacing: UXSpacing.sm, verticalSpacing: UXSpacing.xxs) {
                    HStack(spacing: UXSpacing.xs) {
                        Text("L:")
                            .font(UXType.micro(utilities.textScaleFactor))
                            .foregroundColor(.secondary)
                        Text(utilities.edgeGlowManager.currentLeftAction.displayName)
                            .font(UXType.micro(utilities.textScaleFactor))
                            .fontWeight(.regular)
                            .foregroundColor(.primary)
                    }

                    Text("•")
                        .font(UXType.micro(utilities.textScaleFactor))
                        .foregroundColor(.secondary)

                    HStack(spacing: UXSpacing.xs) {
                        Text("R:")
                            .font(UXType.micro(utilities.textScaleFactor))
                            .foregroundColor(.secondary)
                        Text(utilities.edgeGlowManager.currentRightAction.displayName)
                            .font(UXType.micro(utilities.textScaleFactor))
                            .fontWeight(.regular)
                            .foregroundColor(.primary)
                    }
                }
                .padding(.horizontal, UXSpacing.lg)
            }
        }
        .padding(.bottom, UXSpacing.sm)
    }
}

// MARK: - Network Detail View (status + on-demand diagnostics)
//
// Extracted from the inline popover case so the diagnostics session owns
// @State (tool, host, port). Status cards are verbatim moves; the
// Diagnostics card is new: one tool at a time, host field, Run, mono
// output. Heavy legs run on networkMonitorQueue via Utilities.runNetDiag.
struct NetworkDetailView: View {
    @ObservedObject var utilities: Utilities
    @State private var diagTool: Utilities.NetDiagTool = .port
    @State private var diagHost = ""
    @State private var diagPortText = "443"

    private var canRun: Bool {
        !utilities.diagRunning
            && !diagHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func runDiag() {
        guard canRun else { return }
        let port = Int(diagPortText.trimmingCharacters(in: .whitespacesAndNewlines))
        utilities.runNetDiag(tool: diagTool,
                             host: diagHost.trimmingCharacters(in: .whitespacesAndNewlines),
                             port: port)
    }

    var body: some View {
        let isNetworkConnected = utilities.localIP != "Loading..." && utilities.localIP != "Unavailable" && utilities.localIP != "Not connected"
        VStack(spacing: UXSpacing.md) {
            // Network status indicator
            HStack(spacing: UXSpacing.md) {
                // Connection status icon
                Image(systemName: isNetworkConnected ? "wifi" : "wifi.slash")
                    .font(.system(size: 20 * utilities.textScaleFactor, weight: .medium))
                    .foregroundColor(isNetworkConnected ? UXStatus.active : UXStatus.danger)

                VStack(alignment: .leading, spacing: UXSpacing.xs) {
                    HStack(spacing: UXSpacing.xs + 2) {
                        Text("Local IP")
                            .font(UXType.rowTitle(utilities.textScaleFactor))
                            .foregroundColor(.primary)

                        StatusBadge(
                            text: isNetworkConnected ? "Connected" : "Disconnected",
                            tint: isNetworkConnected ? UXStatus.active : UXStatus.danger,
                            scale: utilities.textScaleFactor
                        )
                    }

                    HStack(spacing: UXSpacing.xs) {
                        Text(utilities.localIP)
                            .font(UXType.stat(utilities.textScaleFactor))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .minimumScaleFactor(0.85)
                            .textSelection(.enabled)

                        if isNetworkConnected {
                            LiveIndicator(scale: utilities.textScaleFactor)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, UXSpacing.lg)
            .padding(.vertical, UXSpacing.md)
            .uxCard(tint: isNetworkConnected ? UXStatus.active : UXStatus.danger)
            .padding(.horizontal, UXSpacing.lg)

            // Network interface info
            if !utilities.networkInterface.isEmpty {
                HStack(spacing: UXSpacing.sm) {
                    Image(systemName: "cable.connector")
                        .font(UXType.rowTitle(utilities.textScaleFactor))
                        .foregroundColor(.secondary)

                    VStack(alignment: .leading, spacing: UXSpacing.xxs) {
                        Text("Interface")
                            .font(UXType.micro(utilities.textScaleFactor))
                            .foregroundColor(.secondary)
                        Text(utilities.networkInterface)
                            .font(UXType.caption(utilities.textScaleFactor))
                            .fontWeight(.medium)
                            .foregroundColor(.primary)
                    }

                    Spacer()
                }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.vertical, UXSpacing.sm)
                .uxCard()
                .padding(.horizontal, UXSpacing.lg)
            }

            // Latency + DNS (NetDiagEngine, 15s leg; hidden while both
            // unknown, never zeros disguised as data).
            if isNetworkConnected, utilities.pingSummary != nil || !utilities.dnsServers.isEmpty {
                HStack(spacing: UXSpacing.sm) {
                    Image(systemName: "timer")
                        .font(UXType.rowTitle(utilities.textScaleFactor))
                        .foregroundColor(.secondary)

                    VStack(alignment: .leading, spacing: UXSpacing.xxs) {
                        if let ping = utilities.pingSummary {
                            Text("Ping \(ping)")
                                .font(UXType.caption(utilities.textScaleFactor))
                                .fontWeight(.medium)
                                .foregroundColor(.primary)
                                .monospacedDigit()
                        }
                        if !utilities.dnsServers.isEmpty {
                            Text("DNS \(utilities.dnsServers.joined(separator: ", "))")
                                .font(UXType.micro(utilities.textScaleFactor))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .monospacedDigit()
                        }
                    }

                    Spacer()
                }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.vertical, UXSpacing.sm)
                .uxCard()
                .padding(.horizontal, UXSpacing.lg)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Latency \(utilities.pingSummary ?? "unknown"), DNS \(utilities.dnsServers.joined(separator: ", "))")
            }

            // Action buttons, flow wraps instead of squeezing at 200pt.
            PopoverFlowLayout(horizontalSpacing: UXSpacing.sm, verticalSpacing: UXSpacing.xs) {
                ActionChip(
                    icon: "doc.on.doc",
                    title: "Copy IP",
                    scale: utilities.textScaleFactor,
                    isDisabled: !isNetworkConnected
                ) {
                    utilities.copyToClipboard(utilities.localIP)
                }
                .accessibilityLabel(isNetworkConnected ? "Copy IP address" : "No IP address to copy")
                ActionChip(icon: "arrow.clockwise", title: "Refresh", tint: .secondary, scale: utilities.textScaleFactor) {
                    // ifconfig spawns + waitUntilExit must never run on
                    // main (beachballed the popover on offline Refresh).
                    utilities.refreshLocalIP()
                }
            }
            .padding(.horizontal, UXSpacing.lg)

            // On-demand diagnostics: port, traceroute, DNS, WHOIS, subnet.
            // One tool at a time (single output in Utilities); the host
            // field doubles as CIDR input for Subnet.
            VStack(alignment: .leading, spacing: UXSpacing.sm) {
                Text("Diagnostics")
                    .font(UXType.rowTitle(utilities.textScaleFactor))
                Picker("", selection: $diagTool) {
                    ForEach(Utilities.NetDiagTool.allCases, id: \.self) { tool in
                        Text(tool.label).tag(tool)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Diagnostic tool")
                HStack(spacing: UXSpacing.sm) {
                    TextField(diagTool == .subnet ? "192.168.1.10/24" : "host or IP",
                              text: $diagHost)
                        .textFieldStyle(.roundedBorder)
                        .font(UXType.caption(utilities.textScaleFactor))
                        .accessibilityLabel(diagTool == .subnet ? "Network in CIDR form" : "Host or IP address")
                        .onSubmit(runDiag)
                    if diagTool == .port {
                        TextField("443", text: $diagPortText)
                            .textFieldStyle(.roundedBorder)
                            .font(UXType.caption(utilities.textScaleFactor))
                            .frame(width: 56)
                            .accessibilityLabel("Port number")
                            .onSubmit(runDiag)
                    }
                    Button("Run", action: runDiag)
                        .buttonStyle(UXPrimaryButtonStyle())
                        .disabled(!canRun)
                        .accessibilityLabel("Run \(diagTool.label) diagnostic")
                        .accessibilityHint(
                            diagHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? "Enter a host first" : "Runs \(diagTool.label)")
                }
                if utilities.diagRunning {
                    HStack(spacing: UXSpacing.xs) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Running \(diagTool.label)…")
                            .font(UXType.caption(utilities.textScaleFactor))
                            .foregroundColor(.secondary)
                    }
                    .accessibilityLabel("Diagnostic running")
                } else if let output = utilities.diagOutput {
                    ScrollView {
                        Text(output)
                            .font(.system(size: 11 * utilities.textScaleFactor, design: .monospaced))
                            .foregroundColor(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                    .accessibilityLabel("Diagnostic result")
                } else {
                    Text("Pick a tool, enter a host, run it.")
                        .font(UXType.caption(utilities.textScaleFactor))
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, UXSpacing.lg)
            .padding(.vertical, UXSpacing.sm)
            .uxCard()
            .padding(.horizontal, UXSpacing.lg)
        }
        .padding(.bottom, UXSpacing.sm)
    }
}

// MARK: - System Monitor View (shared popover + palette)
//
// Glanceable CPU/RAM/disk/network/thermal + top talkers. Sampling starts
// on appear (immediate pass + 8s ticker) and stops on disappear: nothing
// polls when closed, so idle cost is zero. Thermal is the documented
// proxy (Normal/Fair/High/Critical), never a temperature.
struct SystemMonitorView: View {
    @ObservedObject var utilities: Utilities
    @State private var ticker: Timer?

    private func meterRow(label: String, text: String, fraction: Double?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: UXSpacing.xs) {
                Text(label)
                    .font(UXType.micro(utilities.textScaleFactor))
                    .foregroundColor(.secondary)
                Spacer()
                Text(text)
                    .font(UXType.caption(utilities.textScaleFactor))
                    .fontWeight(.medium)
                    .foregroundColor(.primary)
                    .monospacedDigit()
            }
            ProgressView(value: fraction ?? 0)
                .progressViewStyle(.linear)
                .tint(fraction == nil ? UXColors.textMuted : UXColors.ember)
                .opacity(fraction == nil ? 0.4 : 1)
        }
    }

    var body: some View {
        VStack(spacing: UXSpacing.md) {
            HStack(spacing: UXSpacing.sm) {
                Image(systemName: "cpu")
                    .font(.system(size: 20 * utilities.textScaleFactor, weight: .medium))
                    .foregroundColor(.secondary)
                Text("System")
                    .font(UXType.rowTitle(utilities.textScaleFactor))
                    .foregroundColor(.primary)
                Spacer()
                Button("Refresh") { utilities.refreshSystemMonitor() }
                    .font(UXType.label(utilities.textScaleFactor))
                    .foregroundColor(UXColors.ember)
                    .buttonStyle(.plain)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Refresh system readings")
            }
            .padding(.horizontal, UXSpacing.lg)

            VStack(spacing: UXSpacing.sm) {
                meterRow(label: "CPU",
                         text: utilities.sysCPUPercent.map { "\(Int($0))%" } ?? "−",
                         fraction: utilities.sysCPUPercent.map { $0 / 100 })
                meterRow(label: "Memory",
                         text: utilities.sysMemTotalGB > 0
                            ? String(format: "%.1f / %.0f GB", utilities.sysMemUsedGB, utilities.sysMemTotalGB)
                            : "−",
                         fraction: utilities.sysMemTotalGB > 0
                            ? utilities.sysMemUsedGB / utilities.sysMemTotalGB : nil)
                HStack(spacing: UXSpacing.xs) {
                    Text("Disk")
                        .font(UXType.micro(utilities.textScaleFactor))
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(utilities.sysDiskUsedPercent.map { "\($0)% · \(utilities.sysDiskAvailable ?? "")" } ?? "−")
                        .font(UXType.caption(utilities.textScaleFactor))
                        .fontWeight(.medium)
                        .foregroundColor(.primary)
                        .monospacedDigit()
                }
                HStack(spacing: UXSpacing.xs) {
                    Text("Network")
                        .font(UXType.micro(utilities.textScaleFactor))
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("↓ \(utilities.sysNetDown) · ↑ \(utilities.sysNetUp)")
                        .font(UXType.caption(utilities.textScaleFactor))
                        .fontWeight(.medium)
                        .foregroundColor(.primary)
                        .monospacedDigit()
                }
                HStack(spacing: UXSpacing.xs) {
                    Text("Thermal")
                        .font(UXType.micro(utilities.textScaleFactor))
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(utilities.sysThermal)
                        .font(UXType.caption(utilities.textScaleFactor))
                        .fontWeight(.medium)
                        .foregroundColor(utilities.sysThermal == "Normal" ? .primary : UXStatus.warning)
                }
            }
            .padding(.horizontal, UXSpacing.lg)
            .padding(.vertical, UXSpacing.sm)
            .uxCard()
            .padding(.horizontal, UXSpacing.lg)

            if !utilities.sysTopProcesses.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Top processes")
                        .font(UXType.micro(utilities.textScaleFactor))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, UXSpacing.lg)
                    ForEach(Array(utilities.sysTopProcesses.enumerated()), id: \.offset) { _, proc in
                        HStack(spacing: UXSpacing.xs) {
                            Text(proc.name)
                                .font(UXType.caption(utilities.textScaleFactor))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer()
                            // Resident size comes from the same kernel read as the
                            // CPU number, so a process that is idle but huge is
                            // visible instead of absent.
                            if proc.memoryBytes > 0 {
                                Text(SysMonitorEngine.byteText(proc.memoryBytes))
                                    .font(UXType.caption(utilities.textScaleFactor))
                                    .foregroundColor(.secondary)
                                    .monospacedDigit()
                            }
                            Text(String(format: "%.1f%%", proc.cpuPercent))
                                .font(UXType.caption(utilities.textScaleFactor))
                                .foregroundColor(.secondary)
                                .monospacedDigit()
                                .frame(minWidth: 42, alignment: .trailing)
                        }
                        .padding(.horizontal, UXSpacing.lg)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(proc.memoryBytes > 0
                            ? "\(proc.name), \(proc.cpuPercent) percent CPU, \(SysMonitorEngine.byteText(proc.memoryBytes)) memory"
                            : "\(proc.name), \(proc.cpuPercent) percent CPU")
                    }
                }
            }
        }
        .padding(.bottom, UXSpacing.sm)
        .onAppear {
            utilities.refreshSystemMonitor()
            ticker?.invalidate()
            ticker = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { _ in
                utilities.refreshSystemMonitor()
            }
        }
        .onDisappear {
            ticker?.invalidate()
            ticker = nil
        }
    }
}

// MARK: - World Clock Section (saved zones beside the agenda)
//
// Clocks + next-meeting multi-zone times + zone add/remove. Zone list is a
// Tier-3 pref (utilix.worldClockZones); times tick on a 60s publisher owned
// by this view (invalidated with it, never a shared timer).
struct WorldClockSection: View {
    @ObservedObject var utilities: Utilities
    @State private var zones: [String] = WorldClockEngine.loadZones()
    @State private var now = Date()
    /// 60s tick owned by appear/disappear (plain Foundation Timer: this
    /// file doesn't import Combine, and a stored autoconnect publisher
    /// needs it for its property type).
    @State private var ticker: Timer?

    private var timedMeetings: [CachedMeeting] {
        utilities.upcomingMeetings.filter { !$0.isAllDay }.prefix(3).map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xs) {
            HStack(spacing: UXSpacing.sm) {
                Image(systemName: "globe")
                    .foregroundColor(.secondary)
                Text("World Clocks")
                    .font(UXType.rowTitle(utilities.textScaleFactor))
                Spacer()
                Menu("Add") {
                    ForEach(WorldClockEngine.curatedZones.filter { !zones.contains($0.id) }, id: \.id) { zone in
                        Button(zone.city) {
                            zones.append(zone.id)
                            WorldClockEngine.saveZones(zones)
                        }
                    }
                }
                .font(UXType.label(utilities.textScaleFactor))
                .foregroundColor(UXColors.ember)
                .accessibilityLabel("Add a world clock")
            }
            .padding(.horizontal, UXSpacing.lg)

            ForEach(zones, id: \.self) { id in
                if let zone = TimeZone(identifier: id) {
                    HStack(spacing: UXSpacing.sm) {
                        Text(WorldClockEngine.shortLabel(for: id))
                            .font(UXType.rowTitle(utilities.textScaleFactor))
                            .lineLimit(1)
                        Text(WorldClockEngine.offsetLabel(for: zone, at: now))
                            .font(UXType.label(utilities.textScaleFactor))
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(WorldClockEngine.timeFormatter(in: zone).string(from: now))
                            .font(UXType.rowTitle(utilities.textScaleFactor))
                            .monospacedDigit()
                        Button {
                            zones.removeAll { $0 == id }
                            WorldClockEngine.saveZones(zones)
                        } label: {
                            Image(systemName: "xmark.circle")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.secondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Remove \(WorldClockEngine.shortLabel(for: id))")
                        .accessibilityLabel("Remove \(WorldClockEngine.shortLabel(for: id)) clock")
                    }
                    .padding(.horizontal, UXSpacing.lg)
                    .frame(minHeight: 24)
                }
            }

            // Overlap readout: each upcoming meeting's start in every zone.
            ForEach(timedMeetings) { meeting in
                HStack(spacing: UXSpacing.xs) {
                    Text(meeting.title)
                        .font(UXType.label(utilities.textScaleFactor))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Text(zones.compactMap { id -> String? in
                        guard let zone = TimeZone(identifier: id) else { return nil }
                        return WorldClockEngine.timeFormatter(in: zone).string(from: meeting.start)
                    }.joined(separator: " · "))
                    .font(UXType.label(utilities.textScaleFactor))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                }
                .padding(.horizontal, UXSpacing.lg)
                .accessibilityLabel("\(meeting.title) across zones")
            }
        }
        .onAppear {
            ticker?.invalidate()
            ticker = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
                now = Date()
            }
        }
        .onDisappear {
            ticker?.invalidate()
            ticker = nil
        }
    }
}

// MARK: - Calendar Detail View (shared popover + palette)
// 7-day day-grouped glance with one-click join. Refreshes on appear (user
// intent = the Calendar prompt moment) plus the gated 5-min monitor tick.
struct CalendarDetailView: View {
    @ObservedObject var utilities: Utilities
    /// Calendars picker visibility (per-pane state, not persisted).
    @State private var showCalendars = false
    /// Week-strip day focus (per-pane, not persisted): tap a strip day to
    /// focus the agenda on it, tap again to release. Nil = whole week.
    @State private var selectedDay: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.sm) {
            // Day-grouped glance: Today → forward across the 7-day fetch.
            // Collapsed shows the first 2 days at natural length; expanded
            // shows the full week. Same pref key the flat list used.
            // API holidays merge with the collapsed hints (same grouping,
            // same caps, same day rows — one pipeline).
            let sections = MeetingAgenda.groupByDay(
                meetings: utilities.upcomingMeetings,
                allDay: utilities.collapsedAllDay + utilities.holidayMeetings)
            let showAll = Binding(
                get: { UserDefaults.standard.bool(forKey: "utilix_calendar_show_all") },
                set: { UserDefaults.standard.set($0, forKey: "utilix_calendar_show_all") }
            )
            if utilities.calendarAccessDenied {
                VStack(alignment: .leading, spacing: UXSpacing.xs) {
                    Label("Calendar access denied", systemImage: "exclamationmark.triangle.fill")
                        .font(UXType.label(utilities.textScaleFactor))
                        .foregroundColor(UXStatus.warning)
                    Button("Open Privacy Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .font(UXType.label(utilities.textScaleFactor))
                    .foregroundColor(UXColors.ember)
                    .buttonStyle(.plain)
                    .padding(UXSpacing.xs)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.vertical, UXSpacing.sm)
            } else if sections.isEmpty {
                HStack(spacing: UXSpacing.sm) {
                    Image(systemName: "calendar")
                        .foregroundColor(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("No events in the next 7 days")
                            .font(UXType.rowTitle(utilities.textScaleFactor))
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        // A cache nobody refreshed in hours is a different
                        // statement from a week with nothing on it. Say when
                        // the list was last read (audit batch 8).
                        if let freshness = CalendarMeetings.freshnessText(since: utilities.meetingsRefreshedAt) {
                            Text(freshness)
                                .font(UXType.micro(utilities.textScaleFactor))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    if !utilities.calendarChoices.isEmpty {
                        Button(showCalendars ? "Hide calendars" : "Calendars") { showCalendars.toggle() }
                            .font(UXType.label(utilities.textScaleFactor))
                            .foregroundColor(.secondary)
                            .buttonStyle(.plain)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(UXSpacing.xs)
                            .frame(minHeight: 24)
                            .contentShape(Rectangle())
                    }
                    Button("Refresh") { utilities.refreshMeetings(requestAccessIfNeeded: true) }
                        .font(UXType.label(utilities.textScaleFactor))
                        .foregroundColor(UXColors.ember)
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(UXSpacing.xs)
                        .frame(minHeight: 24)
                        .contentShape(Rectangle())
                }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.vertical, UXSpacing.sm)
                if showCalendars, !utilities.calendarChoices.isEmpty {
                    calendarPicker(utilities: utilities)
                }
                // Clocks stay useful with zero meetings (only the overlap
                // readout needs events, and it renders nothing then).
                WorldClockSection(utilities: utilities)
            } else {
                // Rolling 7-day strip (today → +6): empty days stay visible
                // here with their dots, so a sparse week never reads as a
                // broken single-day list. Tap a day to focus the agenda on
                // it; tap again (or Show all) to release.
                let stripToday = Calendar.current.startOfDay(for: Date())
                let stripDays = (0..<7).compactMap {
                    Calendar.current.date(byAdding: .day, value: $0, to: stripToday)
                }
                let stripDots = HolidayICS.stripDots(
                    days: stripDays,
                    meetings: utilities.upcomingMeetings,
                    allDay: utilities.collapsedAllDay + utilities.holidayMeetings)
                weekStrip(days: stripDays, dots: stripDots, today: stripToday,
                          selectedDay: $selectedDay, utilities: utilities)
                // World clocks beside the agenda (ItsyCal pairing model):
                // saved zones with live times + the next meetings rendered
                // in every zone, so cross-zone scheduling needs no math.
                WorldClockSection(utilities: utilities)
                // Day focus filters the agenda below (Show all still caps
                // the unfiltered week; a focused day shows alone).
                let focusedSections: [DaySection] = {
                    guard let sel = selectedDay else { return sections }
                    return sections.filter { Calendar.current.isDate($0.day, inSameDayAs: sel) }
                }()
                let focusedVisible = showAll.wrappedValue ? focusedSections : Array(focusedSections.prefix(2))
                if selectedDay != nil {
                    Button {
                        selectedDay = nil
                    } label: {
                        Text("Showing \(CalendarMeetings.sectionTitle(for: selectedDay!)) · Show all")
                            .font(UXType.label(utilities.textScaleFactor))
                            .foregroundColor(UXColors.ember)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                    .padding(.horizontal, UXSpacing.lg)
                    .accessibilityLabel("Clear day focus, show the whole week")
                }
                // Join-next jump card: one-tap entry to the live meeting or
                // the nearest upcoming one with a link (MeetingBar's "join
                // nearest" without the global hotkey, palette owns hotkeys).
                // ONE Join language: the card's Join reads exactly like the
                // row Joins below (live = ember fill + white, upcoming =
                // ember wash), so they never look like different actions.
                if let target = MeetingAgenda.joinTarget(utilities.upcomingMeetings) {
                    HStack(spacing: UXSpacing.xs) {
                        Image(systemName: target.isLive ? "video.fill" : "video")
                            .font(UXType.micro(utilities.textScaleFactor))
                            .foregroundColor(target.isLive ? UXColors.ember : .secondary)
                        Text(target.isLive ? "Live now: \(target.title)" : "Up next: \(target.title) · \(CalendarMeetings.countdownText(for: target))")
                            .font(UXType.rowTitle(utilities.textScaleFactor))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .layoutPriority(1)
                        Spacer(minLength: UXSpacing.xs)
                        Button("Join") {
                            if let join = target.joinURL { NSWorkspace.shared.open(join) }
                        }
                        .font(UXType.label(utilities.textScaleFactor).weight(.semibold))
                        .foregroundColor(target.isLive ? .white : UXColors.ember)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: UXRadius.sm)
                                .fill(target.isLive ? UXColors.ember : UXColors.ember.opacity(0.14))
                        )
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minHeight: 24)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Join \(target.title)")
                    }
                    .padding(.horizontal, UXSpacing.lg)
                    .padding(.vertical, UXSpacing.xs)
                    .contentShape(Rectangle())
                }
                // Day sections: collapsed shows the first 2 days at natural
                // length, expanded shows the full week (Itsycal-style
                // grouping, MeetingBar-style rows).
                ForEach(focusedVisible, id: \.day) { section in
                    Text(CalendarMeetings.sectionTitle(for: section.day))
                        .font(UXType.sectionTitle(utilities.textScaleFactor))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .layoutPriority(1)
                        .padding(.horizontal, UXSpacing.lg)
                        .padding(.top, UXSpacing.xs)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(section.meetings) { meeting in
                        meetingRow(meeting: meeting, utilities: utilities)
                    }
                    if !section.allDay.isEmpty {
                        dayAllDayRow(titles: section.allDay.map(\.title), utilities: utilities)
                    }
                }
                PopoverFooterTwoRow(scale: utilities.textScaleFactor) {
                    HStack(spacing: UXSpacing.sm) {
                        // Freshness rides the leading slot: the Refresh action
                        // is a tap away in the same footer, and the caption
                        // makes a stale cache legible (audit batch 8).
                        if let freshness = CalendarMeetings.freshnessText(since: utilities.meetingsRefreshedAt) {
                            Text(freshness)
                                .font(UXType.micro(utilities.textScaleFactor))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .layoutPriority(1)
                        }
                        if sections.count > 2 {
                            Button(showAll.wrappedValue ? "Show less" : "Show all \(sections.count) days") {
                                showAll.wrappedValue.toggle()
                            }
                            .font(UXType.label(utilities.textScaleFactor))
                            .foregroundColor(UXColors.ember)
                            .buttonStyle(.plain)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(minHeight: 24)
                            .contentShape(Rectangle())
                        }
                    }
                } actions: {
                    PopoverFooterAction(title: "Refresh", scale: utilities.textScaleFactor) {
                        // Explicit tap = intent: may request EventKit access.
                        // Passive appears/ticks below must not prompt.
                        utilities.refreshMeetings(requestAccessIfNeeded: true)
                    }
                    PopoverFooterAction(title: "Copy today", scale: utilities.textScaleFactor,
                                        help: "Copy today's agenda to the clipboard") {
                        let text = MeetingAgenda.agendaText(utilities.upcomingMeetings)
                        guard !text.isEmpty else { return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                    if !utilities.calendarChoices.isEmpty {
                        PopoverFooterAction(title: showCalendars ? "Hide calendars" : "Calendars", scale: utilities.textScaleFactor) {
                            showCalendars.toggle()
                        }
                    }
                }
                if showCalendars {
                    calendarPicker(utilities: utilities)
                }
            }
        }
        .padding(.bottom, UXSpacing.sm)
        .onAppear { utilities.refreshMeetings() }
    }
}

/// One meeting row: LIVE badge or clock range on line 1, service +
/// countdown + calendar context on line 2, location/attendees when present.
/// Tentative meetings carry a "tentative" tag instead of hiding or posing
/// as confirmed. Join + copy-link stay trailing (MeetingBar parity).
private func meetingRow(meeting: CachedMeeting, utilities: Utilities) -> some View {
    let scale = utilities.textScaleFactor
    // Line 2 context, most glanceable first: range, countdown, service,
    // tentative tag, calendar. Location/attendees append when present.
    var details: [String] = [CalendarMeetings.rangeText(for: meeting)]
    // Zone badge sits with the clock it explains: "9:00–9:30 AM · PST ·
    // in 20 min". Only present when the invite's zone differs from local.
    if let badge = CalendarMeetings.zoneBadge(for: meeting) {
        details.append(badge)
    }
    details.append(CalendarMeetings.countdownText(for: meeting))
    if let join = meeting.joinURL {
        details.append(CalendarMeetings.serviceLabel(for: join))
    }
    if meeting.isTentative { details.append("tentative") }
    details.append(meeting.calendarTitle)
    if let location = meeting.location, !location.isEmpty {
        details.append(location)
    }
    if !meeting.attendeeNames.isEmpty {
        details.append("with \(meeting.attendeeNames.joined(separator: ", "))")
    }
    let subtitle = details.joined(separator: " · ")
    return HStack(spacing: UXSpacing.sm) {
        // Calendar color dot (Itsycal parity); hidden when the source
        // calendar has no convertible color.
        if let hex = meeting.calendarColorHex, !hex.isEmpty {
            Circle()
                .fill(Color(hex: hex))
                .frame(width: 8 * scale, height: 8 * scale)
                .accessibilityHidden(true)
        }
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: UXSpacing.xs) {
                if meeting.isLive {
                    Text("LIVE")
                        .font(UXType.micro(scale).weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: UXRadius.xs)
                                .fill(UXColors.ember)
                        )
                        .accessibilityHidden(true)
                }
                Text(meeting.title)
                    .font(UXType.rowTitle(scale))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            HStack(spacing: 3) {
                if let join = meeting.joinURL {
                    Image(systemName: CalendarMeetings.serviceIcon(for: join))
                        .font(.system(size: 10 * scale))
                }
                Text(subtitle)
                    .font(UXType.micro(scale))
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Color on the HStack so the service glyph matches the state
            // (ember when live, gray after).
            .foregroundColor(meeting.isLive ? UXColors.ember : .secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .layoutPriority(1)
        Spacer(minLength: UXSpacing.xs)
        if let join = meeting.joinURL {
            UXGhostIconButton(
                icon: "doc.on.doc",
                size: 10,
                help: "Copy meeting link",
                accessibilityLabel: "Copy link for \(meeting.title)",
                scale: scale
            ) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(join.absoluteString, forType: .string)
            }
            Button("Join") {
                NSWorkspace.shared.open(join)
            }
            .font(UXType.label(scale).weight(.semibold))
            // Same Join language as the jump card above: live = ember fill
            // + white text, upcoming = ember wash. Two styles on one list
            // used to read as two different actions.
            .foregroundColor(meeting.isLive ? .white : UXColors.ember)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: UXRadius.sm)
                    .fill(meeting.isLive ? UXColors.ember : UXColors.ember.opacity(0.14))
            )
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
            .accessibilityLabel("Join \(meeting.title)")
        }
    }
    .padding(.horizontal, UXSpacing.lg)
    .padding(.vertical, 5)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(meeting.title), \(subtitle)\(meeting.isLive ? ", live now" : "")")
}

/// Battery trend line from the 30s poll samples (BatteryTrend engine):
/// time-remaining estimate + capacity health band. Nil when unknowable
/// (too few samples, flat line, no max-capacity) → the caller hides the
/// row instead of showing zeros. Pure over Utilities state for previews.
private func batteryTrendLine(utilities: Utilities) -> String? {
    var parts: [String] = []
    if let mins = BatteryTrend.timeRemaining(samples: utilities.batterySamples) {
        parts.append(BatteryTrend.formatRemaining(minutes: mins))
    }
    if let band = BatteryTrend.healthBand(maxCapacityPercent: utilities.batteryMaxCapacityPercent) {
        parts.append("Battery health: \(band.rawValue)")
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

/// Rolling 7-day strip: every day visible (empty days included) with
/// content dots, ember for today, wash for the focused day. Tap toggles
/// focus (the agenda below filters); always tappable, never decorative.
private func weekStrip(days: [Date], dots: [Date: HolidayStripDots], today: Date,
                       selectedDay: Binding<Date?>, utilities: Utilities) -> some View {
    let weekdayFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale.current
        f.dateFormat = "EEEEE"
        return f
    }()
    let dayFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale.current
        f.dateFormat = "d"
        return f
    }()
    let fullFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale.current
        f.dateFormat = "EEEE, MMM d"
        return f
    }()
    return HStack(spacing: 0) {
        ForEach(days, id: \.self) { day in
            let dayStart = Calendar.current.startOfDay(for: day)
            let dot = dots[dayStart] ?? HolidayStripDots()
            let isToday = Calendar.current.isDate(day, inSameDayAs: today)
            let isSelected = selectedDay.wrappedValue.map {
                Calendar.current.isDate($0, inSameDayAs: day)
            } ?? false
            VStack(spacing: 2) {
                Text(weekdayFmt.string(from: day))
                    .font(UXType.micro(utilities.textScaleFactor))
                    .foregroundColor(isToday ? UXColors.ember : .secondary)
                Text(dayFmt.string(from: day))
                    .font(UXType.rowTitle(utilities.textScaleFactor))
                    .fontWeight(isToday ? .semibold : .regular)
                    .foregroundColor(isToday ? UXColors.ember : .primary)
                    .monospacedDigit()
                HStack(spacing: 3) {
                    if dot.hasEvents {
                        Circle().fill(Color.secondary).frame(width: 4, height: 4)
                    }
                    if dot.hasHoliday {
                        Circle().fill(UXColors.ember).frame(width: 4, height: 4)
                    }
                    if !dot.hasEvents && !dot.hasHoliday {
                        Circle().fill(Color.clear).frame(width: 4, height: 4)
                    }
                }
                .frame(height: 6)
                .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: UXRadius.sm)
                    .fill(isSelected ? UXColors.ember.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(UXAnimation.snappy) {
                    if isSelected { selectedDay.wrappedValue = nil }
                    else { selectedDay.wrappedValue = day }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? .isSelected : .isButton)
            .accessibilityLabel("\(fullFmt.string(from: day))\(dot.hasHoliday ? ", holiday" : "")\(dot.hasEvents ? ", has events" : "")")
            .accessibilityHint(isSelected ? "Shows the whole week" : "Focuses the agenda on this day")
        }
    }
    .padding(.horizontal, UXSpacing.lg)
    .padding(.vertical, UXSpacing.xs)
}

/// Holiday feed footer inside the Calendars picker: region menu + live
/// fetch state (loading / failed + Retry). The feed toggle itself is the
/// standard choice row above (same switch as every calendar).
@ViewBuilder
private func holidayPickerFooter(utilities: Utilities) -> some View {
    if utilities.calendarChoices.contains(where: { $0.id == HolidayICS.calendarID }) {
        HStack(spacing: UXSpacing.sm) {
            Text("Holiday region")
                .font(UXType.rowTitle(utilities.textScaleFactor))
                .foregroundColor(.primary)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: UXSpacing.xs)
            Picker("", selection: Binding(
                get: { utilities.holidayCountry },
                set: { utilities.setHolidayCountry($0) }
            )) {
                ForEach(HolidayICS.countries, id: \.code) { country in
                    Text(country.name).tag(country.code)
                }
            }
            .pickerStyle(.menu)
            .font(UXType.label(utilities.textScaleFactor))
            .frame(minHeight: 24)
            .accessibilityLabel("Holiday region")
        }
        .padding(.horizontal, UXSpacing.lg)
        .padding(.vertical, 5)
        switch utilities.holidayState {
        case .idle, .ready:
            EmptyView()
        case .loading:
            HStack(spacing: UXSpacing.xs) {
                ProgressView().controlSize(.mini)
                Text("Loading holidays…")
                    .font(UXType.micro(utilities.textScaleFactor))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, UXSpacing.lg)
            .padding(.vertical, UXSpacing.xs)
            .accessibilityLabel("Loading holidays")
        case .failed(let message):
            HStack(spacing: UXSpacing.sm) {
                Text(message)
                    .font(UXType.micro(utilities.textScaleFactor))
                    .foregroundColor(UXStatus.danger)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)
                Button("Retry") { utilities.refreshHolidays(force: true) }
                    .font(UXType.label(utilities.textScaleFactor))
                    .foregroundColor(UXColors.ember)
                    .buttonStyle(.plain)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
            }
            .padding(.horizontal, UXSpacing.lg)
            .padding(.vertical, UXSpacing.xs)
        }
    }
}

/// Per-day all-day line: that day's holidays/OOO titles under its own
/// header, never a detached global hint at the list bottom.
private func dayAllDayRow(titles: [String], utilities: Utilities) -> some View {
    let shown = titles.prefix(2).joined(separator: ", ")
    let more = titles.count > 2 ? " +\(titles.count - 2) more" : ""
    return HStack(spacing: UXSpacing.xs) {
        Image(systemName: "sun.max")
            .font(UXType.micro(utilities.textScaleFactor))
            .foregroundColor(.secondary)
        Text("All-day: \(shown)\(more)")
            .font(UXType.micro(utilities.textScaleFactor))
            .foregroundColor(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
    }
    .padding(.horizontal, UXSpacing.lg)
    .padding(.vertical, UXSpacing.xs)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("All-day events: \(shown)\(more)")
}

/// Calendars picker: per-calendar toggles so a subscribed Holidays feed
/// the user never added can stay off without losing timed events from
/// real calendars. Tap is scoped to the label stack, the Toggle stays a
/// true sibling so taps can't double-fire (nested-Button rule).
private func calendarPicker(utilities: Utilities) -> some View {
    let excluded = utilities.calendarExcludedIDs
    return VStack(alignment: .leading, spacing: 0) {
        ForEach(utilities.calendarChoices) { choice in
            let enabled = !excluded.contains(choice.id)
            HStack(spacing: UXSpacing.sm) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(choice.title)
                        .font(UXType.rowTitle(utilities.textScaleFactor))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let kind = choice.kindLabel {
                        Text(kind)
                            .font(UXType.micro(utilities.textScaleFactor))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
                .contentShape(Rectangle())
                .onTapGesture { utilities.setCalendarEnabled(choice.id, enabled: !enabled) }
                Spacer(minLength: UXSpacing.xs)
                Toggle("", isOn: Binding(
                    get: { enabled },
                    set: { utilities.setCalendarEnabled(choice.id, enabled: $0) }
                ))
                .toggleStyle(SwitchToggleStyle())
                .labelsHidden()
                // Labels-hidden switches are invisible to VoiceOver without
                // an explicit label; the tap-on-title is pointer-only.
                .accessibilityLabel("\(choice.title) calendar")
            }
            .padding(.horizontal, UXSpacing.lg)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        holidayPickerFooter(utilities: utilities)
    }
}

// MARK: - Custom snap zones (user geometry for drag drops)
//
// Named normalized rects (0...1 fractions of the visible frame), listed
// with delete, plus an add form (name + 4 fractions, validated before the
// Add enables). Hit-tested before built-in zones at drop time.
struct CustomZonesSection: View {
    @ObservedObject var manager: WindowSnapManager
    var scale: CGFloat
    @State private var name = ""
    @State private var xText = ""
    @State private var yText = ""
    @State private var wText = ""
    @State private var hText = ""

    private var draft: SnapLayoutEngine.CustomRect? {
        guard let x = Double(xText), let y = Double(yText),
              let w = Double(wText), let h = Double(hText) else { return nil }
        let rect = SnapLayoutEngine.CustomRect(x: x, y: y, width: w, height: h).clamped()
        return rect.isValid ? rect : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xs) {
            Text("Custom zones (\(manager.customZones.count))")
                .font(UXType.label(scale))
                .foregroundColor(.secondary)
            ForEach(manager.customZones) { zone in
                HStack(spacing: UXSpacing.xs) {
                    Text(zone.name)
                        .font(UXType.label(scale))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Spacer()
                    Button("Remove") { manager.removeCustomZone(id: zone.id) }
                        .font(UXType.label(scale))
                        .foregroundColor(UXColors.ember)
                        .buttonStyle(.plain)
                        .frame(minHeight: 24)
                        .accessibilityLabel("Remove zone \(zone.name)")
                }
            }
            HStack(spacing: 6) {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .font(UXType.caption(scale))
                TextField("x", text: $xText)
                    .textFieldStyle(.roundedBorder)
                    .font(UXType.caption(scale))
                    .frame(width: 44)
                TextField("y", text: $yText)
                    .textFieldStyle(.roundedBorder)
                    .font(UXType.caption(scale))
                    .frame(width: 44)
                TextField("w", text: $wText)
                    .textFieldStyle(.roundedBorder)
                    .font(UXType.caption(scale))
                    .frame(width: 44)
                TextField("h", text: $hText)
                    .textFieldStyle(.roundedBorder)
                    .font(UXType.caption(scale))
                    .frame(width: 44)
                Button("Add") {
                    guard let rect = draft, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    manager.addCustomZone(SnapCustomZone(
                        name: name.trimmingCharacters(in: .whitespacesAndNewlines), rect: rect))
                    name = ""
                    xText = ""
                    yText = ""
                    wText = ""
                    hText = ""
                }
                .font(UXType.label(scale))
                .foregroundColor(UXColors.ember)
                .buttonStyle(.plain)
                .disabled(draft == nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .frame(minHeight: 24)
                .accessibilityLabel("Add custom zone")
                .accessibilityHint("Fractions of the screen, 0 to 1")
            }
        }
        .padding(.horizontal, UXSpacing.lg)
    }
}

// MARK: - Window Snap View
/// Inline snap grid: one click moves the frontmost window (no palette
/// round-trip needed, snapping is fire-and-forget). Refusals surface inline
/// with the reason; untrusted state links to Settings.
struct WindowSnapControlView: View {
    @ObservedObject var utilities: Utilities

    private let rows: [[SnapAction]] = [
        [.topLeft, .topHalf, .topRight],
        [.leftHalf, .maximize, .rightHalf],
        [.bottomLeft, .bottomHalf, .bottomRight],
        [.firstThird, .centerThird, .lastThird],
        // Two-column blocks for the new rows: at the popover's 260pt the
        // 3-column chips are 70pt wide, and "Bottom Right Sixth" measures
        // 90pt at 10pt — it would squeeze past the 0.8 scale floor into a
        // truncation. Two columns (110pt) keep every label at full size.
        [.topThird, .bottomThird],
        [.topLeftSixth, .topRightSixth],
        [.bottomLeftSixth, .bottomRightSixth],
        [.moveLeft, .moveRight],
        [.moveUp, .moveDown],
        [.center, .restore, .nextDisplay],
        [.almostMaximize, .larger, .smaller],
    ]

    var body: some View {
        VStack(spacing: UXSpacing.sm) {
            ForEach(rows.indices, id: \.self) { r in
                HStack(spacing: UXSpacing.sm) {
                    ForEach(rows[r], id: \.self) { action in
                        Button(action: {
                            utilities.windowSnapManager.snap(action)
                        }) {
                            Text(action.title)
                                .font(UXType.label(utilities.textScaleFactor))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, scaled(6))
                                .background(
                                    RoundedRectangle(cornerRadius: UXRadius.sm)
                                        .fill(Color(nsColor: .controlBackgroundColor))
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(snapHelp(for: action))
                        .accessibilityLabel("Snap window: \(action.title)")
                    }
                }
            }
            .padding(.horizontal, UXSpacing.lg)

            // Drag-to-edge (Rectangle paradigm): drop windows on screen
            // edges/corners. Toggle persists; the tap needs the same AX
            // grant snapping does (status row above says when missing).
            HStack(spacing: UXSpacing.sm) {
                Text("Drag windows to screen edges")
                    .font(UXType.label(utilities.textScaleFactor))
                    .foregroundColor(.primary)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { utilities.windowSnapManager.dragSnapEnabled },
                    set: { utilities.windowSnapManager.setDragSnapEnabled($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .accessibilityLabel("Drag windows to screen edges")
            }
            .padding(.horizontal, UXSpacing.lg)

            // Gap around every tiled snap (Rectangle's gap concept): opt-in,
            // off by default so spacing 0 keeps the exact rects that shipped.
            HStack(spacing: UXSpacing.sm) {
                Text("Spacing around windows")
                    .font(UXType.label(utilities.textScaleFactor))
                    .foregroundColor(.primary)
                Spacer()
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
                .help("Grows a gap around every tiled window; moves and centering keep their exact position")
            }
            .padding(.horizontal, UXSpacing.lg)

            CustomZonesSection(manager: utilities.windowSnapManager, scale: utilities.textScaleFactor)

            if let refusal = utilities.windowSnapManager.lastRefusal {
                if refusal == .noPermission {
                    // Compact drag card (same component as onboarding):
                    // icon drag + toggle step beats a bare link.
                    DragToAllowView(kind: .accessibility, isGranted: false, compact: true)
                        .padding(.horizontal, UXSpacing.lg)
                } else {
                    HStack(spacing: UXSpacing.xs) {
                        Label(refusal.rawValue, systemImage: "exclamationmark.triangle.fill")
                            .font(UXType.caption(utilities.textScaleFactor))
                            .foregroundColor(UXStatus.warning)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, UXSpacing.lg)
                }
            }
        }
        .padding(.bottom, UXSpacing.sm)
    }

    private func scaled(_ size: CGFloat) -> CGFloat {
        size * utilities.textScaleFactor
    }

    private func snapHelp(for action: SnapAction) -> String {
        if let hotkey = action.carbonKey {
            return "\(action.title) (\(Self.describeHotkey(keyCode: hotkey.keyCode)))"
        }
        return action.title
    }

    private static func describeHotkey(keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_LeftArrow: return "⌃⌥←"
        case kVK_RightArrow: return "⌃⌥→"
        case kVK_UpArrow: return "⌃⌥↑"
        case kVK_DownArrow: return "⌃⌥↓"
        case kVK_Return: return "⌃⌥↩"
        case kVK_Delete: return "⌃⌥⌫"
        case kVK_ANSI_1: return "⌃⌥1"
        case kVK_ANSI_2: return "⌃⌥2"
        case kVK_ANSI_3: return "⌃⌥3"
        case kVK_ANSI_N: return "⌃⌥N"
        case kVK_ANSI_P: return "⌃⌥P"
        default: return "hotkey"
        }
    }
}

// MARK: - Mac Vision Preview (collapsible)

/// Last-capture preview: 4 lines + Show more/less instead of a hard
/// lineLimit(4) that hid long OCR with no recourse.
private struct MacVisionPreviewText: View {
    let text: String
    var scale: CGFloat = 1
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xxs) {
            Text(text)
                .font(UXType.caption(scale))
                .foregroundColor(.primary)
                .lineLimit(isExpanded ? nil : 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            if text.count > 200 {
                Button(isExpanded ? "Show less" : "Show more") {
                    withAnimation(UXAnimation.snappy) { isExpanded.toggle() }
                }
                .buttonStyle(.plain)
                .font(UXType.micro(scale))
                .foregroundColor(UXColors.ember)
            }
        }
    }
}

// MARK: - Mac Vision View
struct MacVisionControlView: View {
    @ObservedObject var utilities: Utilities
    let popover: NSPopover
    @State private var availabilityError: String? = nil
    /// Last capture outcome line (success toast text or miss reason).
    /// Cleared on the next Start; never closes the pane by itself.
    @State private var macVisionPaneMessage: String? = nil

    /// One binding for the capture mode, so the view below never spells
    /// out the store again (the god-store gate counts those references).
    private var macVisionCaptureMode: Binding<MacVisionCaptureMode> { $utilities.macVisionCaptureMode }

    var body: some View {
        VStack(spacing: UXSpacing.md) {
            // Capture mode: same setting as the palette pane and Settings.
            Picker("Capture mode", selection: macVisionCaptureMode) {
                ForEach(MacVisionCaptureMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Capture mode")
            .help("Select area: drag a rectangle. Full screen: read the whole display.")
            .padding(.horizontal, UXSpacing.lg)

            // Main capture button - sleek and modern
            Button(action: {
                if utilities.isMacVisionCapturing {
                    // Already capturing: this is the Stop button, not a
                    // second Start (which used to re-arm capture with no way
                    // out except ESC).
                    utilities.cancelMacVisionCapture()
                } else if let unavailable = utilities.macVisionAvailabilityError() {
                    // Permission/disabled: say so inline with a way to fix it
                    // instead of closing the popover onto nothing. Denied
                    // (not toggled-off) also fires the one-shot OS sheet
                    // first — the gate below never prompts by itself.
                    if utilities.macVisionPermissionBlocked() {
                        _ = Utilities.ensureScreenCapturePrompt()
                    }
                    availabilityError = unavailable
                } else {
                    availabilityError = nil
                    macVisionPaneMessage = nil
                    // The popover steps aside for the selection and comes back
                    // when the capture ends, success or cancel, so the result
                    // lands here instead of on a panel the overlay had covered
                    // (see Utilities.MacVisionSurfaceReturn). Availability
                    // errors already returned above, so the pane stays put to
                    // show them.
                    utilities.startMacVisionCapture(dismissingSurface: {
                        (NSApp.delegate as? AppDelegate)?.hidePopoverForCapture()
                    }, restoringSurface: {
                        (NSApp.delegate as? AppDelegate)?.restorePopoverAfterCapture()
                    }) { result in
                        DispatchQueue.main.async {
                            // Success already landed: deliverMacVisionText
                            // wrote the clipboard + history + preview before
                            // this completion ran. Surface the toast text
                            // inline; misses say why and never wipe state.
                            macVisionPaneMessage = result
                        }
                    }
                }
            }) {
                HStack(spacing: UXSpacing.sm + 2) {
                    Image(systemName: utilities.isMacVisionCapturing ? "stop.circle.fill" : "rectangle.dashed")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.white)

                    VStack(alignment: .leading, spacing: UXSpacing.xxs) {
                        Text(utilities.isMacVisionCapturing
                            ? "Cancel Capture"
                            : (macVisionCaptureMode.wrappedValue == .fullScreen ? "Capture Full Screen" : "Select Text Area"))
                            .font(UXType.sectionTitle(utilities.textScaleFactor))
                            .foregroundColor(.white)

                        // Shortcut hint, only when the shortcut is actually
                        // armed (the label used to lie with the toggles off).
                        Text(utilities.shortcutsEnabled && utilities.macVisionShortcutEnabled
                            ? "⌥X to capture"
                            : "Shortcut off, enable in Settings → Shortcuts")
                            .font(UXType.caption(utilities.textScaleFactor))
                            .foregroundColor(.white.opacity(0.8))
                    }

                    Spacer()
                }
                .padding(.horizontal, UXSpacing.lg)
                .padding(.vertical, UXSpacing.md)
                .background(
                    RoundedRectangle(cornerRadius: UXRadius.md)
                        .fill(utilities.isMacVisionCapturing ? UXStatus.danger : UXStatus.info)
                )
            }
            .buttonStyle(PlainButtonStyle())
            .padding(.horizontal, UXSpacing.lg)

            if let availabilityError {
                VStack(alignment: .leading, spacing: UXSpacing.xs) {
                    Label(availabilityError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundColor(UXStatus.danger)
                        .lineLimit(3)
                    Button("Open Screen Recording Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .font(.caption)
                    .buttonStyle(.link)
                }
                .padding(.horizontal, UXSpacing.lg)
            }

            // Capture outcome: success toast text or miss reason, inline.
            // Cleared on next Start; the pane stays open so Copy/preview
            // below remain reachable (closing stranded the result).
            // NOTE: bound as paneMessage (not shorthand): the Dismiss
            // button below assigns the @State var, and shorthand would
            // shadow it with an immutable let (crashed swift-frontend).
            if let paneMessage = macVisionPaneMessage {
                HStack(spacing: UXSpacing.xs) {
                    Image(systemName: paneMessage.hasPrefix("✅")
                          ? "checkmark.circle.fill" : "info.circle.fill")
                        .foregroundColor(paneMessage.hasPrefix("✅")
                                         ? UXStatus.active : UXStatus.warning)
                    Text(paneMessage
                        .replacingOccurrences(of: "✅ ", with: "")
                        .replacingOccurrences(of: "❌ ", with: ""))
                        .font(UXType.caption(utilities.textScaleFactor))
                        .foregroundColor(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .layoutPriority(1)
                    Spacer(minLength: UXSpacing.xs)
                    Button("Dismiss") { macVisionPaneMessage = nil }
                        .font(UXType.micro(utilities.textScaleFactor))
                        .foregroundColor(.secondary)
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Dismiss capture message")
                }
                .padding(.horizontal, UXSpacing.lg)
            }

            // Helper text - context-aware based on capturing state
            VStack(spacing: UXSpacing.xs) {
                if utilities.isMacVisionCapturing {
                    Text(macVisionCaptureMode.wrappedValue == .fullScreen
                        ? "Reading full screen…"
                        : "Select area on screen...")
                        .font(UXType.caption(utilities.textScaleFactor))
                        .foregroundColor(UXStatus.warning)
                        .fontWeight(.medium)
                } else {
                    // Build helper text based on shortcut availability
                    Text(macVisionCaptureMode.wrappedValue == .fullScreen
                        ? "ESC to cancel • Fullscreen, video, any display"
                        : "Drag • ESC to cancel • Fullscreen, video, any display")
                        .font(UXType.caption(utilities.textScaleFactor))
                        .foregroundColor(.secondary)
                }
            }

            // Clipboard policy: replace (default) or keep appending.
            Toggle(isOn: $utilities.macVisionAppendToClipboard) {
                Text("Append to clipboard")
                    .font(UXType.caption(utilities.textScaleFactor))
                    .foregroundColor(.secondary)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .padding(.horizontal, UXSpacing.lg)

            // Last capture: preview + copy back. Collapsible, long OCR no
            // longer pushes the pane past the popover height.
            if !utilities.lastMacVisionText.isEmpty {
                VStack(alignment: .leading, spacing: UXSpacing.xs) {
                    HStack {
                        Text("Last capture • \(utilities.lastMacVisionText.count) chars")
                            .font(UXType.micro(utilities.textScaleFactor))
                            .foregroundColor(.secondary)
                        Spacer()
                        ActionChip(icon: "doc.on.doc", title: "Copy",
                                   scale: utilities.textScaleFactor) {
                            utilities.copyToClipboard(utilities.lastMacVisionText)
                        }
                    }
                    MacVisionPreviewText(text: utilities.lastMacVisionText, scale: utilities.textScaleFactor)
                }
                .padding(.horizontal, UXSpacing.lg)
            }
        }
        .padding(.bottom, UXSpacing.sm)
    }
}

// MARK: - Clipboard Popover Row
/// Compact Raycast-style row (tinycast/SaneClip pattern): fixed HStack of
/// [kind tile | preview | pin slot]. The pin slot is ALWAYS reserved
/// (24pt), so long text can never slide under the pin; only the pin's
/// opacity changes on hover. The old ZStack overlay let two-line text run
/// beneath the pin glyph, which read as overlap. Preview only, one line
/// (ClipboardItem.preview is already capped at 120 chars): the old second
/// meta line (kind · age · Pinned) was dropped — pin state already reads
/// from the right-edge slot, and the extra line cost layout per row.
/// Tap anywhere on the preview fires `onCopy`; the pin is a real
/// sibling Button (never nested), so each control fires exactly once.
/// Pin state lives in `Utilities.clipboardHistory` (shared with palette).
private struct ClipboardPopoverRow: View {
    let item: ClipboardItem
    let isCopied: Bool
    let scale: CGFloat
    let onCopy: () -> Void
    let onTogglePin: () -> Void
    @State private var isHovered = false

    /// Single-line title shared by the row and its accessibility label.
    private var rowTitle: String {
        item.payload == .text ? item.preview : item.richSummary
    }

    var body: some View {
        PopoverRowContainer(scale: scale) {
            HStack(spacing: UXSpacing.sm) {
                // Kind tile: shared shape for text + rich rows (tinycast
                // glyphTile pattern), so image/file rows align with text.
                ZStack {
                    RoundedRectangle(cornerRadius: UXRadius.sm, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .frame(width: 28 * scale, height: 28 * scale)
                    if let swatch = item.colorSwatch {
                        RoundedRectangle(cornerRadius: UXRadius.sm, style: .continuous)
                            .fill(swatch)
                            .frame(width: 16 * scale, height: 16 * scale)
                    } else {
                        Image(systemName: item.kindIcon)
                            .font(.system(size: 12 * scale, weight: .medium))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 28 * scale, height: 28 * scale)

                // Preview only (1 line): pin/age meta was removed, pin
                // state already reads from the right-edge slot.
                Text(rowTitle)
                    .font(UXType.caption(scale))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { onCopy() }

                // Pin slot: width always reserved (no text reflow, no
                // overlap); ghost pin on hover, filled ember when pinned.
                // Pinned pins stay hit-testable at rest (state must read);
                // unpinned only on hover/focus (resting row is pure text).
                Button(action: onTogglePin) {
                    Image(systemName: item.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 11 * scale, weight: .medium))
                        .foregroundColor(item.isPinned ? UXColors.ember : .secondary)
                        .frame(width: 24 * scale, height: 24 * scale)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(item.isPinned || isHovered ? 1 : 0)
                .allowsHitTesting(item.isPinned || isHovered)
                .help(item.isPinned ? "Unpin" : "Pin")
                .accessibilityLabel(item.isPinned ? "Unpin item" : "Pin item")
            }
        }
        .onHover { isHovered = $0 }
        .copiedOverlay(isShowing: isCopied, scale: scale)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Copy: \(rowTitle)")
        .accessibilityHint("Copies to the clipboard and pastes when a text field is focused")
    }
}