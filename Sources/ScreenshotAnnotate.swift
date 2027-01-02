import SwiftUI
import AppKit
import ScreenCaptureKit

// MARK: - Screenshot Pane (palette + popover entry points)
//
// Capture starts here; annotation lives in the editor window. The pane is
// deliberately thin (status + Capture + hint): the overlay does selecting,
// the editor does markup.

struct ScreenshotPane: View {
    @ObservedObject var utilities: Utilities
    let controller: CommandPaletteController
    /// Shared with Settings: one object, so a change here is already true there
    /// (the old per-surface Bindings read UserDefaults at render time and the
    /// surface you were not looking at kept showing the old value).
    @ObservedObject private var defaults = ScreenshotDefaults.shared
    /// Where an added shot lands, remembered across sessions (the same key the
    /// editor reads when it places one).
    @State private var addAxis = AnnotateEditorView.multiSnapAxis()
    /// Whether a scrolling capture can scroll the page for the user. Read when
    /// the pane appears (the check talks to tccd, so it must not run on every
    /// render) and refreshed on the same beat as the Settings rows: the pane
    /// must never promise the automatic session the session cannot run.
    @State private var canScrollPage = AccessibilityPermission.isEffectivelyTrusted()

    var body: some View {
        // Restructured Jan 2 (owner: "this ui not looks good"): the pane used
        // to be one crowded button row (primary, segmented, two secondaries,
        // four styles) over six loose rows with system-blue menu pills that
        // belong to no other pane. Now it reads top to bottom the way
        // CleanShot/Shottr group theirs: status, capture actions in one
        // card with the Multi-Snap layout choice grouped under the button it
        // belongs to, then defaults as one grouped card of equal rows,
        // labels left, one control style right. Palette tokens throughout
        // (fixed-dark chrome), so no adaptive blue chevrons.
        VStack(alignment: .leading, spacing: UXSpacing.md) {
            header
            captureSection
            defaultsSection
        }
        .padding(.horizontal, UXSpacing.lg)
        .padding(.top, UXSpacing.md)
        .padding(.bottom, UXSpacing.sm)
        .onAppear { canScrollPage = AccessibilityPermission.isEffectivelyTrusted() }
    }

    private var header: some View {
        HStack(spacing: UXSpacing.md) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(UXColors.ember)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: UXRadius.md)
                    .fill(UXColors.surfaceElevated))
                .overlay(RoundedRectangle(cornerRadius: UXRadius.md)
                    .strokeBorder(UXColors.border, lineWidth: 0.5))
            VStack(alignment: .leading, spacing: UXSpacing.xxs) {
                Text(utilities.screenshotStatus)
                    .font(UXFont.heading())
                    .foregroundColor(UXColors.textPrimary)
                    .lineLimit(1)
                // The refusal used to be a sentence naming a System Settings
                // pane the user then had to find. When the status is a
                // permission message the sub-line becomes the fix, in place.
                if let kind = PermissionCallout.kind(inStatus: utilities.screenshotStatus) {
                    PermissionCalloutButton(kind: kind,
                                           textScaleFactor: utilities.textScaleFactor)
                } else {
                    Text("Take an area, then add more to the same image")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer()
        }
    }

    // This pane leads with what macOS cannot do. Region / window / full
    // screen, the capture timer and the save-folder options are all in
    // ⌘⇧4, ⌘⇧5 and its Options sheet, so offering them again was a
    // duplicate toolbar. What is NOT in macOS is composing several shots
    // into one image and a long page that follows your drag, so those are
    // the primaries. The old plain modes stay registered as commands
    // (hidden from the list) so a hotkey already bound to one keeps firing.
    private var captureSection: some View {
        VStack(alignment: .leading, spacing: UXSpacing.sm) {
            PaneSectionLabel("Capture")
            VStack(spacing: 0) {
                HStack(spacing: UXSpacing.sm) {
                    let captureRefusal = utilities.screenshotRefusal(for: .captureRegion)
                    Button(action: {
                        controller.hidePalette(immediately: true)
                        utilities.startScreenshot(mode: .region)
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "rectangle.stack.badge.plus")
                            Text("Multi-Snap")
                        }
                        .font(UXFont.captionEmphasis())
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(UXPrimaryButtonStyle())
                    .disabled(captureRefusal != nil)
                    .accessibilityLabel("Multi-Snap: capture an area and combine several shots into one image")
                    .accessibilityHint(captureRefusal ?? "Select areas one after another; they combine into one image. Enter or a click finishes.")
                    // No Stop here: once the session is live the on-screen
                    // pill owns it (Stop, or Esc from anywhere), so this
                    // button only ever starts one.
                    let scrollRefusal = utilities.isScrollCapturing
                        ? nil : utilities.screenshotRefusal(for: .startScroll)
                    Button(action: {
                        controller.hidePalette(immediately: true)
                        utilities.startScrollCapture()
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "scroll")
                            Text("Scroll")
                        }
                        .font(UXFont.captionEmphasis())
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(UXSecondaryButtonStyle())
                    .disabled(scrollRefusal != nil || utilities.isScrollCapturing)
                    .accessibilityLabel("Start scrolling capture")
                    .accessibilityHint(utilities.isScrollCapturing
                                       ? "A scrolling capture is running. Stop finishes it and keeps the long shot; Escape discards it."
                                       : (scrollRefusal ?? ScrollCapturePlan.startHint(
                                            mode: utilities.plannedScrollCaptureMode,
                                            autoRequested: defaults.scrollAutoScroll)))
                    let repeatRefusal = utilities.screenshotRefusal(for: .repeatRegion)
                    Button(action: { utilities.repeatLastRegion() }) {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.counterclockwise")
                            Text("Repeat")
                        }
                        .font(UXFont.captionEmphasis())
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(UXSecondaryButtonStyle())
                    .disabled(repeatRefusal != nil)
                    .accessibilityLabel("Repeat last region")
                    .accessibilityHint(repeatRefusal ?? "Captures the last selected region again, no overlay")
                }
                .padding(UXSpacing.md)
                if utilities.isScrollCapturing {
                    Text(utilities.scrollStatus)
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, UXSpacing.md)
                        .padding(.bottom, UXSpacing.md)
                        .accessibilityLabel("Scrolling capture status: \(utilities.scrollStatus)")
                }
                rowDivider
                // The layout choice belongs to Multi-Snap alone, so it sits
                // in its card under the buttons, labelled, instead of
                // floating between them as a fourth button.
                defaultsRow("Added shots land") {
                    Picker("", selection: Binding(
                        get: { addAxis },
                        set: {
                            addAxis = $0
                            AnnotateEditorView.setMultiSnapAxis($0)
                        }
                    )) {
                        ForEach(MultiSnapPlacement.Axis.allCases, id: \.self) { axis in
                            Text(axis.label).tag(axis)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .labelsHidden()
                    .frame(width: 124)
                    .help("Where each added shot lands before you drag it")
                    .accessibilityLabel("Where added shots land")
                }
            }
            .background(RoundedRectangle(cornerRadius: UXRadius.md)
                .fill(UXColors.surfaceElevated.opacity(0.55)))
            .overlay(RoundedRectangle(cornerRadius: UXRadius.md)
                .strokeBorder(UXColors.borderSubtle, lineWidth: 0.5))
        }
    }

    // Defaults (Tier-3, immediate): what happens when the editor stays
    // closed, where saves land, editor on/off, first tool, who scrolls.
    // One grouped card, equal rows, inset dividers: the System Settings
    // grouping CleanShot and Shottr use, in palette tokens.
    private var defaultsSection: some View {
        VStack(alignment: .leading, spacing: UXSpacing.sm) {
            PaneSectionLabel("Defaults")
            VStack(spacing: 0) {
                defaultsRow("When editor is off") {
                    menuPicker(selection: $defaults.saveAction,
                               options: Utilities.ScreenshotSaveAction.allCases.map { ($0, $0.label) },
                               accessibilityLabel: "Default action without editor")
                }
                rowDivider
                // Where saved shots go. One folder the user picks from the
                // Finder, not a three-item list: the default is the
                // Screenshots folder (~/Pictures/Screenshots, created on
                // use, with Downloads/Desktop as fallbacks), and "Choose…"
                // replaces it with any folder on the machine.
                defaultsRow("Save to") {
                    HStack(spacing: UXSpacing.sm) {
                        Text(defaults.destinationName)
                            .font(UXFont.paneBody())
                            .foregroundColor(UXColors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            // Bounded: a deep folder name must not push the
                            // button off the row.
                            .frame(maxWidth: 130, alignment: .trailing)
                            .help(defaults.destinationPath)
                        Button("Choose…") {
                            ScreenshotDestination.chooseFolder(current: defaults.destinationFolder) { _ in
                                defaults.refreshDestination()
                            }
                        }
                        .font(UXFont.captionEmphasis())
                        .foregroundColor(UXColors.ember)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(UXColors.emberSoft))
                        .overlay(Capsule().strokeBorder(UXColors.ember.opacity(0.3), lineWidth: 0.5))
                        .buttonStyle(UXPressEffect())
                        .help("Pick any folder for saved screenshots")
                        .accessibilityLabel("Choose the folder saved screenshots go into")
                        .accessibilityValue(defaults.destinationPath)
                    }
                }
                rowDivider
                defaultsRow("Open editor on capture") {
                    Toggle("", isOn: $defaults.editorOnCapture)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                        .accessibilityLabel("Open editor on capture")
                        // Multi-Snap's merge happens on the overlay, so the
                        // combined image goes through this switch like any
                        // other capture. The help says so, since a user who
                        // turns it off should not have to guess what
                        // happened to their three shots.
                        .help("With this off, captures are copied or saved straight away, Multi-Snap's combined shot included.")
                }
                rowDivider
                defaultsRow("First tool") {
                    menuPicker(selection: $defaults.defaultTool,
                               options: AnnotTool.allCases.map { ($0, $0.label) },
                               accessibilityLabel: "Default annotation tool")
                }
                rowDivider
                // The one switch this feature needed. Off is the default and
                // the mode that needs no permission: you scroll, it
                // captures. On means the app posts the scroll steps, which
                // takes the page over, so it is offered rather than assumed.
                // Who scrolls is read from the same decision the session
                // itself makes (plannedScrollCaptureMode): "it scrolls
                // itself" is only true with the switch on AND the grant.
                let autoScrolls = utilities.plannedScrollCaptureMode == .auto
                defaultsRow("Scroll the page for me",
                            caption: autoScrolls ? "Scrolls the page for you" : "You scroll, it captures") {
                    Toggle("", isOn: $defaults.scrollAutoScroll)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                        .accessibilityLabel("Scroll the page for me")
                        .accessibilityHint(autoScrolls
                                           ? "Scrolling capture: the page scrolls by itself"
                                           : (canScrollPage
                                               ? "Off: you scroll and it captures. On: Utilix scrolls the page itself while it captures, which needs Accessibility."
                                               : "Off: you scroll and it captures. Auto-scroll also needs Accessibility."))
                }
            }
            .background(RoundedRectangle(cornerRadius: UXRadius.md)
                .fill(UXColors.surfaceElevated.opacity(0.55)))
            .overlay(RoundedRectangle(cornerRadius: UXRadius.md)
                .strokeBorder(UXColors.borderSubtle, lineWidth: 0.5))
        }
    }

    /// One defaults row: label (plus optional quiet caption) left, control
    /// right, same height every row so the card reads as one list.
    private func defaultsRow<Control: View>(_ label: String,
                                            caption: String? = nil,
                                            @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: UXSpacing.sm) {
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(UXFont.paneBody())
                    .foregroundColor(UXColors.textPrimary)
                    .lineLimit(1)
                if let caption {
                    Text(caption)
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textTertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: UXSpacing.md)
            control()
        }
        .padding(.horizontal, UXSpacing.md)
        .frame(minHeight: caption == nil ? 34 : 40)
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(UXColors.borderSubtle)
            .frame(height: 0.5)
            .padding(.leading, UXSpacing.md)
    }

    /// The one menu control in this pane: fixed width, small, palette
    /// tint instead of the system-blue chevron pill the pane shipped with.
    private func menuPicker<Value: Hashable>(selection: Binding<Value>,
                                             options: [(Value, String)],
                                             accessibilityLabel: String) -> some View {
        Picker("", selection: selection) {
            ForEach(options, id: \.0) { option in
                Text(option.1).tag(option.0)
            }
        }
        .pickerStyle(.menu)
        .controlSize(.small)
        .labelsHidden()
        .tint(UXColors.textSecondary)
        .frame(width: 124)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct ScreenshotPopoverView: View {
    @ObservedObject var utilities: Utilities
    let popover: NSPopover
    /// Observed only for the VoiceOver hint below, which has to follow the same
    /// decision the session will make (including a change made in Settings).
    @ObservedObject private var defaults = ScreenshotDefaults.shared

    var body: some View {
        HStack(spacing: UXSpacing.sm) {
            Image(systemName: "camera.viewfinder")
                .font(UXType.rowTitle(utilities.textScaleFactor))
                .foregroundColor(.secondary)
            VStack(alignment: .leading, spacing: UXSpacing.xxs) {
                Text("Screenshot")
                    .font(UXType.rowTitle(utilities.textScaleFactor))
                    .foregroundColor(.primary)
                Text(utilities.screenshotStatus)
                    .font(UXType.micro(utilities.textScaleFactor))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                // Popover parity with the palette pane: the same refusal gets
                // the same way out wherever the user meets it.
                if let kind = PermissionCallout.kind(inStatus: utilities.screenshotStatus) {
                    PermissionCalloutButton(kind: kind,
                                           textScaleFactor: utilities.textScaleFactor)
                }
            }
            Spacer()
            // Same gate as the palette pane: any live session blocks a
            // capture, not just the editor (a scroll session used to keep
            // running underneath a fresh shot).
            let captureRefusal = utilities.screenshotRefusal(for: .captureRegion)
            // Same lead as the palette pane: the composed shot, not the modes
            // macOS already ships in ⌘⇧4/⌘⇧5.
            Button("Multi-Snap") {
                popover.performClose(nil)
                utilities.startScreenshot()
            }
                .buttonStyle(UXSecondaryButtonStyle())
                .disabled(captureRefusal != nil)
                .accessibilityLabel("Multi-Snap: capture an area and combine several shots into one image")
                .accessibilityHint(captureRefusal ?? "Select areas one after another; they combine into one image. Enter or a click finishes.")
            // Parity with the palette pane: the long shot is reachable from the
            // menu bar too, through the same session gate.
            let scrollRefusal = utilities.isScrollCapturing
                ? nil : utilities.screenshotRefusal(for: .startScroll)
            Button("Scroll") {
                popover.performClose(nil)
                utilities.startScrollCapture()
            }
                .buttonStyle(UXSecondaryButtonStyle())
                .disabled(scrollRefusal != nil || utilities.isScrollCapturing)
                .accessibilityLabel("Start scrolling capture")
                // The same mode decision the session itself will make, read here
                // rather than re-derived from the grant: VoiceOver must never be
                // told a different story than the pane above it.
                .accessibilityHint(scrollRefusal ?? ScrollCapturePlan.startHint(
                    mode: utilities.plannedScrollCaptureMode,
                    autoRequested: defaults.scrollAutoScroll))
        }
        .padding(.horizontal, UXSpacing.lg)
        .padding(.vertical, UXSpacing.sm)
        .frame(minHeight: 24)
        .contentShape(Rectangle())
    }
}

// MARK: - Window capture picker (system picker, macOS 14+)
//
// Thin owner around SCContentSharingPicker: presents the system window
// picker and reports the resulting SCContentFilter (which already scopes
// to the user's pick — capture with it directly, no window extraction).
// The owner (Utilities) retains this while live — the picker holds its
// observer weakly, so an unretained picker silently never calls back.
// Signatures verified against the 26.5 SDK headers (add/remove, single
// window mode, didCancelForStream/didUpdateWithFilter).
@available(macOS 14.0, *)
class WindowCapturePicker: NSObject, SCContentSharingPickerObserver {
    var onPick: ((SCContentFilter?) -> Void)?
    private var finished = false

    func start() {
        let picker = SCContentSharingPicker.shared
        picker.defaultConfiguration.allowedPickerModes = [.singleWindow]
        picker.add(self)
        picker.isActive = true
    }

    private func finish(_ filter: SCContentFilter?) {
        guard !finished else { return }
        finished = true
        SCContentSharingPicker.shared.isActive = false
        SCContentSharingPicker.shared.remove(self)
        onPick?(filter)
        onPick = nil
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker,
                              didCancelFor stream: SCStream?) {
        finish(nil)
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker,
                              didUpdateWith filter: SCContentFilter,
                              for stream: SCStream?) {
        finish(filter)
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        finish(nil)
    }
}

// MARK: - Annotate Window (editor session)

/// One live editor at a time (guarded by Utilities): a second capture
/// while open refuses honestly instead of stacking windows.
class AnnotateSession: NSObject {
    private var panel: NSPanel?
    private var hosting: NSHostingView<AnnotateEditorView>?
    private var closeObserver: NSObjectProtocol?
    private var didFinish = false
    var onClose: (() -> Void)?

    func open(base: CGImage, tool: AnnotTool = .arrow,
              onOCR: ((CGImage, @escaping (String) -> Void) -> Void)? = nil) {
        guard panel == nil else { return }
        let editor = AnnotateEditorView(base: base, tool: tool, onOCR: onOCR) { [weak self] in
            self?.close()
        }
        let host = NSHostingView(rootView: editor)
        // Non-activating editor panel (see OverlayPresentation): an activating
        // window ordered front while another app owns a fullscreen Space is
        // the swipe the owner kept reporting, and the old
        // [.moveToActiveSpace, .fullScreenAuxiliary] pair here did exactly
        // that: measured cold, the editor showed up over the fullscreen app
        // but was NOT key and received zero keystrokes. A non-activating panel
        // takes key status without activating this app, so the editor is
        // typeable and the Space never moves.
        let panel = OverlayPresentation.makeEditorPanel(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
            title: "Annotate Screenshot")
        panel.contentView = host
        panel.center()
        self.hosting = host
        self.panel = panel
        // The red X must run the same teardown as Done (flags, session
        // ref): willClose owns finishing, both paths funnel through it.
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: panel, queue: .main
        ) { [weak self] _ in
            self?.finishClose()
        }
        OverlayPresentation.presentAuxiliaryPanel(panel)
    }

    func close() {
        panel?.close()
    }

    /// Probe access (LaunchSmoke's surface probe): the facts the
    /// fullscreen-Space contract depends on. "none" when no editor is open.
    var debugPanelFacts: String {
        guard let panel else { return "none" }
        return "onActiveSpace=" + (panel.isOnActiveSpace ? "yes" : "no")
            + " key=" + (panel.isKeyWindow ? "yes" : "no")
            + " visible=" + (panel.isVisible ? "yes" : "no")
            + " level=" + String(Int(panel.level.rawValue))
            + " nonactivating=" + (panel.styleMask.contains(.nonactivatingPanel) ? "yes" : "no")
            + " moveToActiveSpace=" + (panel.collectionBehavior.contains(.moveToActiveSpace) ? "yes" : "no")
    }

    func setVisible(_ visible: Bool) {
        guard let panel else { return }
        if visible {
            OverlayPresentation.presentAuxiliaryPanel(panel)
        } else {
            panel.orderOut(nil)
        }
    }

    private func finishClose() {
        guard !didFinish else { return }
        didFinish = true
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
            self.closeObserver = nil
        }
        panel = nil
        hosting = nil
        onClose?()
    }
}

enum AnnotTool: String, CaseIterable {
    /// Select is a gesture over the canvas, not a shape: click a shape to pick
    /// it up, drag it to move, press Delete to remove, or drag the bare image
    /// to hand the shot to another app.
    case select, arrow, line, box, ellipse, highlight, text, step, blur, crop
    var label: String {
        switch self {
        case .select: return "Select"
        case .arrow: return "Arrow"
        case .line: return "Line"
        case .box: return "Box"
        case .ellipse: return "Ellipse"
        case .highlight: return "Highlight"
        case .text: return "Text"
        case .step: return "Step"
        case .blur: return "Blur"
        case .crop: return "Crop"
        }
    }
    var icon: String {
        switch self {
        case .select: return "hand.point.up.left"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .box: return "rectangle"
        case .ellipse: return "circle"
        case .highlight: return "highlighter"
        case .text: return "textformat"
        case .step: return "1.circle"
        case .blur: return "eye.slash"
        case .crop: return "crop"
        }
    }
    /// True for the tools that create a shape (everything except the two that
    /// are pure gestures). The canvas branches on this rather than on a list of
    /// cases, so adding a tool cannot silently make it draw nothing.
    var createsShape: Bool { self != .select && self != .crop }

    /// Toolbar grouping: mark-making tools sit with Done, the canvas gestures
    /// (select, redact, crop) sit with history. Ten tools in one row want more
    /// than the narrowest editor window allows, so the rows split by job.
    static var markTools: [AnnotTool] { [.arrow, .line, .box, .ellipse, .highlight, .text, .step] }
    static var canvasTools: [AnnotTool] { [.select, .blur, .crop] }
}

/// The editor's toolbar, split out from the editor body so the suite can
/// measure it against the window the editor is actually given: as one row it
/// wanted 973pt of ideal width inside a window that opens at 720 and can be
/// narrowed to 480, so AppKit compressed every control (truncated labels,
/// squashed pills). Three grouped rows hold the ten tools, history and the
/// delivery actions at full size, and the layout test keeps them that way.
struct AnnotateToolbar: View {
    /// Narrowest the editor window can get. The editor's `minWidth` and the
    /// layout test read this same number, so a control that does not fit makes
    /// the suite fail instead of shipping a squashed row.
    static let minimumWindowWidth: CGFloat = 480

    @Binding var tool: AnnotTool
    let canUndo: Bool
    let canRedo: Bool
    let isReadingText: Bool
    let canReadText: Bool
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onCopy: () -> Void
    let onSave: () -> Void
    let onPin: () -> Void
    let onReadText: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: UXSpacing.sm) {
            // Row 1: what a drag makes, plus the commit. No "Add Capture" here by
            // design: the Multi-Snap loop lives on the selection overlay now
            // (drag, drag, drag, Enter) and the merge happens there, so this
            // editor opens once with the shots already combined. One way to
            // compose, not two.
            HStack(spacing: UXSpacing.xs) {
                ForEach(AnnotTool.markTools, id: \.self) { item in
                    AnnotToolButton(item: item, isSelected: tool == item) { tool = item }
                }
                Spacer(minLength: UXSpacing.md)
                Button("Done") { onDone() }
                    .buttonStyle(UXPrimaryButtonStyle())
                    .accessibilityLabel("Close editor")
                    .accessibilityHint("Keeps this shot and closes the editor")
            }
            // Row 2: the canvas gestures, then history.
            HStack(spacing: UXSpacing.sm) {
                ForEach(AnnotTool.canvasTools, id: \.self) { item in
                    AnnotToolButton(item: item, isSelected: tool == item) { tool = item }
                }
                Divider().frame(height: 20)
                Button("Undo") { onUndo() }
                    .buttonStyle(UXSecondaryButtonStyle())
                    .disabled(!canUndo)
                    .keyboardShortcut("z", modifiers: .command)
                    .accessibilityLabel("Undo")
                    .accessibilityHint("Steps back through every change, ⌘Z")
                Button("Redo") { onRedo() }
                    .buttonStyle(UXSecondaryButtonStyle())
                    .disabled(!canRedo)
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .accessibilityLabel("Redo")
                    .accessibilityHint("Steps forward again, ⇧⌘Z")
                Spacer(minLength: UXSpacing.md)
            }
            // Row 3: the ways the shot leaves the editor.
            HStack(spacing: UXSpacing.sm) {
                Button("Copy") { onCopy() }
                    .buttonStyle(UXSecondaryButtonStyle())
                    .accessibilityLabel("Copy annotated image")
                Button("Save") { onSave() }
                    .buttonStyle(UXSecondaryButtonStyle())
                    .accessibilityLabel("Save annotated image")
                Button("Pin") { onPin() }
                    .buttonStyle(UXSecondaryButtonStyle())
                    .accessibilityLabel("Pin image on screen")
                if canReadText {
                    Button(isReadingText ? "Reading…" : "OCR") { onReadText() }
                        .buttonStyle(UXSecondaryButtonStyle())
                        .disabled(isReadingText)
                        .accessibilityLabel("Copy text from this shot")
                        .accessibilityHint("Recognizes text and copies it")
                }
                Spacer(minLength: UXSpacing.md)
            }
        }
        .padding(.horizontal, UXSpacing.md)
        .padding(.top, UXSpacing.sm)
    }
}

/// One tool chip: glyph over a 10pt label, full 50x40 hit target, ember while
/// it is the chosen tool. The label sits at the type floor and the chip is wide
/// enough that "Highlight" is never truncated; the grouped rows are what keep
/// the whole toolbar inside the narrowest editor window (480pt).
private struct AnnotToolButton: View {
    let item: AnnotTool
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: item.icon)
                    .font(.system(size: 15, weight: isSelected ? .bold : .regular))
                Text(item.label)
                    .font(UXType.label())
            }
            .foregroundColor(isSelected ? UXColors.ember : .secondary)
            .frame(width: 50, height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(item.label) tool")
        .accessibilityLabel("\(item.label) tool")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct AnnotateEditorView: View {
    let base: CGImage
    /// OCR handoff (Mac Vision stack): image in, text out. Nil when the
    /// opener has no OCR path — the button hides instead of dead-ending.
    var onOCR: ((CGImage, @escaping (String) -> Void) -> Void)? = nil
    var onDone: () -> Void

    @State private var shapes: [AnnotShape] = []
    @State private var tool: AnnotTool
    @State private var textDraft = ""
    @State private var workingBase: CGImage
    @State private var status: String? = nil
    @State private var ocrRunning = false
    /// One undo step: the shape list plus the image it was drawn on. A crop
    /// replaces the image, so undo has to put both back or the restored markup
    /// lands on the wrong pixels. The old stack was `popLast` on the shapes
    /// themselves, which could not express redo, could not express moving a
    /// shape (popping would delete it), and silently broke after a crop.
    private struct EditorSnapshot {
        let shapes: [AnnotShape]
        let base: CGImage
    }
    @State private var undos: [EditorSnapshot] = []
    @State private var redos: [EditorSnapshot] = []
    /// Which shape the select tool has hold of (index into `shapes`).
    @State private var selectedShape: Int? = nil
    /// Next badge number for the step tool. Monotonic for the session (deletes
    /// do not renumber what is already on the image) and resettable from the
    /// tool's hint band.
    @State private var nextStep = 1

    init(base: CGImage, tool: AnnotTool = .arrow,
         onOCR: ((CGImage, @escaping (String) -> Void) -> Void)? = nil,
         onDone: @escaping () -> Void) {
        self.base = base
        _tool = State(initialValue: tool)
        self.onOCR = onOCR
        self.onDone = onDone
        _workingBase = State(initialValue: base)
    }

    private var rendered: CGImage? {
        AnnotEngine.render(base: workingBase, shapes: shapes)
    }

    var body: some View {
        VStack(spacing: 8) {
            AnnotateToolbar(tool: $tool,
                            canUndo: !undos.isEmpty, canRedo: !redos.isEmpty,
                            isReadingText: ocrRunning, canReadText: onOCR != nil,
                            onUndo: { undo() }, onRedo: { redo() },
                            onCopy: { copyOut() }, onSave: { saveOut() },
                            onPin: { pinOut() }, onReadText: { ocrOut() },
                            onDone: { onDone() })

            // One band, always the same height, holding whatever the chosen tool
            // needs to say. Choosing a tool must not resize the canvas under the
            // pointer (it used to grow by a row and shove the shot down).
            Group {
                if tool == .text {
                    TextField("Text, then click on the image", text: $textDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(UXFont.caption())
                } else if tool == .step {
                    HStack(spacing: 8) {
                        Text("Click the image to place step \(nextStep)")
                            .font(UXFont.caption())
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("Restart at 1") { nextStep = 1 }
                            .font(UXFont.caption())
                            .buttonStyle(.plain)
                            .foregroundColor(.secondary)
                            .help("Number the next step 1 again")
                    }
                } else if tool == .crop {
                    Text("Drag to crop (clears annotations)")
                        .font(UXFont.caption())
                        .foregroundColor(.secondary)
                }
            }
            .frame(height: 24)
            .padding(.horizontal, UXSpacing.md)

            // Canvas: base + shapes, mouse handled by the AppKit view. The shot
            // always fits the window, never upscaled, so the whole capture is
            // visible while it is marked up; resizing the window scales it.
            canvas
                .frame(minWidth: 400, minHeight: 300)

            // Same reservation as the hint band, so a "Cropped." or "Copied."
            // cannot nudge the canvas either.
            Text(status ?? "")
                .font(UXFont.caption())
                .foregroundColor(.secondary)
                .lineLimit(1)
                .frame(height: 16)
                .padding(.bottom, UXSpacing.xs)
        }
        .frame(minWidth: AnnotateToolbar.minimumWindowWidth, minHeight: 480)
        .padding(.bottom, 8)
        // Esc closes the editor. The canvas handles it while it has focus (the
        // usual case); this catches it when a text field does, which is the one
        // state the canvas can never see.
        .onExitCommand { onDone() }
    }

    // MARK: - Canvas + history

    private var canvas: some View {
        AnnotateCanvasView(base: workingBase, shapes: shapes, tool: tool,
                           textDraft: textDraft,
                           selectedShape: selectedShape, renderedImage: rendered,
                           onTextPlaced: { _ in textDraft = "" },
                           onStepPlaced: { point in
                               commit(shapes + [.stepNumber(at: point, index: nextStep)],
                                      select: shapes.count)
                               nextStep += 1
                           },
                           onCrop: { rect in
                               guard let cropped = AnnotEngine.crop(base: workingBase, to: rect) else {
                                   status = "Drag a larger area to crop."
                                   return
                               }
                               // Committed, not assigned: a crop used to clear the
                               // shapes with no way back, and the base has to
                               // travel with them for undo to mean anything.
                               commit([], base: cropped)
                               selectedShape = nil
                               status = "Cropped."
                           },
                           onAddShape: { shape in
                               commit(shapes + [shape], select: shapes.count)
                           },
                           onSelectShape: { selectedShape = $0 },
                           onMoveShape: { index, delta in move(index, by: delta) },
                           onDeleteShape: { index in delete(index) },
                           onCancel: { onDone() })
    }

    // MARK: - Multi-Snap

    // The loop lives on the selection overlay (see MultiSnapPlan); the editor
    // only ever opens with the shots already merged, so it has no "add another
    // capture" step. `multiSnapAxis` stays here because it is the stacking
    // direction both the overlay merge and this editor's canvas agree on.

    /// Stacking axis for added shots, remembered so a second session behaves
    /// like the last one ("below" is the default: screenshots are usually read
    /// top to bottom).
    static let multiSnapAxisKey = "utilix.screenshot.multiSnapAxis"

    static func multiSnapAxis(defaults: UserDefaults = .standard) -> MultiSnapPlacement.Axis {
        MultiSnapPlacement.Axis(rawValue: defaults.string(forKey: multiSnapAxisKey) ?? "") ?? .below
    }

    static func setMultiSnapAxis(_ axis: MultiSnapPlacement.Axis, defaults: UserDefaults = .standard) {
        defaults.set(axis.rawValue, forKey: multiSnapAxisKey)
    }

    /// Every mutation goes through here; a change that skips it is a state the
    /// undo chain cannot reach (which is what the old stack guaranteed).
    private func commit(_ next: [AnnotShape], base nextBase: CGImage? = nil, select: Int? = nil) {
        undos.append(EditorSnapshot(shapes: shapes, base: workingBase))
        // Bounded: an unbounded chain keeps every intermediate image alive.
        if undos.count > 50 { undos.removeFirst() }
        redos.removeAll()
        shapes = next
        if let nextBase { workingBase = nextBase }
        selectedShape = select
        status = nil
    }

    private func undo() {
        guard let previous = undos.popLast() else { return }
        redos.append(EditorSnapshot(shapes: shapes, base: workingBase))
        shapes = previous.shapes
        workingBase = previous.base
        selectedShape = nil
    }

    private func redo() {
        guard let next = redos.popLast() else { return }
        undos.append(EditorSnapshot(shapes: shapes, base: workingBase))
        shapes = next.shapes
        workingBase = next.base
        selectedShape = nil
    }

    private func move(_ index: Int, by delta: CGPoint) {
        guard shapes.indices.contains(index) else { return }
        var next = shapes
        next[index] = AnnotEngine.moved(next[index], by: delta)
        commit(next, select: index)
        status = "Moved."
    }

    private func delete(_ index: Int) {
        guard shapes.indices.contains(index) else { return }
        var next = shapes
        next.remove(at: index)
        commit(next)
        status = "Shape deleted."
    }

    private func pngData() -> Data? {
        guard let rendered else { return nil }
        return AnnotPasteboard.pngData(rendered)
    }

    /// OCR handoff: recognizes the CURRENT render (annotations included —
    /// blur included, so redacted text stays redacted) and copies the text.
    /// Empty result is an honest status, never a clipboard wipe.
    private func ocrOut() {
        guard let rendered, !ocrRunning else { return }
        guard let onOCR else { return }
        ocrRunning = true
        // Vision answers off-main: hop before touching state/pasteboard.
        onOCR(rendered) { text in
            DispatchQueue.main.async {
                ocrRunning = false
                let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else {
                    status = "No text found."
                    return
                }
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(clean, forType: .string)
                status = "Copied \(clean.count) characters."
            }
        }
    }

    private func copyOut() {
        guard let image = rendered else {
            status = "Nothing to copy yet."
            return
        }
        // PNG + TIFF on one item: PNG is what chat apps and browsers take, TIFF
        // is what native destinations take, and a PNG-only pasteboard is
        // invisible to some of them (paste silently does nothing).
        guard AnnotPasteboard.copy(image) else {
            status = "Couldn't copy that image."
            return
        }
        status = "Copied."
    }

    private func saveOut() {
        guard rendered != nil else {
            status = "Nothing to save yet."
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        // Same timestamped scheme as editor-off delivery, so a folder of shots
        // reads and sorts as one set (it used to offer a literal
        // "Screenshot.png" while delivery used the timestamp).
        panel.nameFieldStringValue = ScreenshotNaming.fileName()
        // Sheet on the editor (UtilixPanelPresenter): the editor is a
        // .popUpMenu panel, so an app-modal save panel rendered behind it.
        UtilixPanelPresenter.present(panel) { response in
            guard response == .OK, let url = panel.url, let data = self.pngData() else { return }
            do {
                try data.write(to: url, options: .atomic)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                self.status = "Couldn't save (folder may not be writable)."
            }
        }
    }

    private func pinOut() {
        guard let rendered else {
            status = "Nothing to pin yet."
            return
        }
        // Registry-owned (see PinnedScreenshotStore): a pin is meant to outlive
        // the editor, so something app-lifetime has to hold it, cap it, and
        // close it on quit.
        PinnedScreenshotStore.shared.pin(rendered)
    }
}

// MARK: - Pinned screenshots (registry)
//
// Pinning used to leave a .popUpMenu panel on every Space with
// isReleasedWhenClosed = false and no owner: nothing could close it, nothing
// capped the count, and app teardown never saw it. Pins do belong to the app
// rather than the editor session, so they get an owner instead of a
// back-reference into a SwiftUI view.

final class PinnedScreenshotStore: NSObject, NSWindowDelegate {
    static let shared = PinnedScreenshotStore()

    /// Hard cap: each pin is a .popUpMenu panel present on every Space, so an
    /// unbounded pile is both memory and a wall of windows.
    static let maxPinned = 8

    private var panels: [NSPanel] = []
    private override init() { super.init() }

    /// Pure rule (unit-tested): evictions required before the next pin lands.
    /// Oldest first, so the cap never refuses the pin the user just asked for.
    static func evictionsNeeded(existing: Int, max limit: Int = maxPinned) -> Int {
        Swift.max(0, existing - limit + 1)
    }

    /// Number of live pins (visible panels we still own).
    var pinnedCount: Int { panels.filter(\.isVisible).count }

    func pin(_ image: CGImage) {
        let nsImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        let maxEdge: CGFloat = 480
        let scale = min(1, maxEdge / max(nsImage.size.width, nsImage.size.height, 1))
        let size = NSSize(width: max(nsImage.size.width * scale, 1),
                          height: max(nsImage.size.height * scale, 1))
        for _ in 0..<Self.evictionsNeeded(existing: panels.count) {
            guard let oldest = panels.first else { break }
            close(oldest)
        }

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height + 28),
                            styleMask: [.titled, .closable, .nonactivatingPanel, .resizable],
                            backing: .buffered, defer: false)
        panel.title = "Pinned Screenshot"
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isReleasedWhenClosed = false
        let view = NSImageView(frame: NSRect(x: 0, y: 0, width: size.width, height: size.height))
        view.image = nsImage
        view.imageScaling = .scaleProportionallyUpOrDown
        panel.contentView = view
        panel.center()
        panel.orderFrontRegardless()
        panel.delegate = self
        panels.append(panel)
    }

    func close(_ panel: NSPanel) {
        panel.delegate = nil
        panel.close()
        panels.removeAll { $0 === panel }
    }

    /// App teardown: a pin must never outlive Utilix.
    func closeAll() {
        for panel in panels {
            panel.delegate = nil
            panel.close()
        }
        panels.removeAll()
    }

    // MARK: NSWindowDelegate

    /// The red button (or Cmd+W) must drop our reference, otherwise the array
    /// outlives the window and the count lies.
    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel else { return }
        panels.removeAll { $0 === panel }
    }
}

// MARK: - Annotate Canvas (AppKit mouse + draw surface)

struct AnnotateCanvasView: NSViewRepresentable {
    let base: CGImage
    let shapes: [AnnotShape]
    let tool: AnnotTool
    let textDraft: String
    let selectedShape: Int?
    /// What a drag out of the canvas hands to the other app (the rendered
    /// image, annotations included — never the bare capture).
    let renderedImage: CGImage?
    var onTextPlaced: (CGPoint) -> Void
    var onStepPlaced: (CGPoint) -> Void
    var onCrop: (CGRect) -> Void
    var onAddShape: (AnnotShape) -> Void
    var onSelectShape: (Int?) -> Void
    var onMoveShape: (Int, CGPoint) -> Void
    var onDeleteShape: (Int) -> Void
    var onCancel: () -> Void

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView()
        view.onShape = onAddShape
        view.onCrop = onCrop
        view.onTextPlaced = onTextPlaced
        view.onStepPlaced = onStepPlaced
        view.onSelectShape = onSelectShape
        view.onMoveShape = onMoveShape
        view.onDeleteShape = onDeleteShape
        view.onCancel = onCancel
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        view.base = base
        view.shapes = shapes
        view.tool = tool
        view.textDraft = textDraft
        view.selectedShape = selectedShape
        view.renderedImage = renderedImage
        view.onShape = onAddShape
        view.onCrop = onCrop
        view.onTextPlaced = onTextPlaced
        view.onStepPlaced = onStepPlaced
        view.onSelectShape = onSelectShape
        view.onMoveShape = onMoveShape
        view.onDeleteShape = onDeleteShape
        view.onCancel = onCancel
        view.needsDisplay = true
    }

    class CanvasView: NSView, NSDraggingSource {
        func draggingSession(_ session: NSDraggingSession,
                             sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }

        var base: CGImage?
        var shapes: [AnnotShape] = []
        var tool: AnnotTool = .arrow
        var textDraft = ""
        var selectedShape: Int?
        var renderedImage: CGImage?
        var onShape: ((AnnotShape) -> Void)?
        var onCrop: ((CGRect) -> Void)?
        var onTextPlaced: ((CGPoint) -> Void)?
        var onStepPlaced: ((CGPoint) -> Void)?
        var onSelectShape: ((Int?) -> Void)?
        var onMoveShape: ((Int, CGPoint) -> Void)?
        var onDeleteShape: ((Int) -> Void)?
        var onCancel: (() -> Void)?

        private var anchor: NSPoint?
        private var current: NSPoint?
        /// Live move of the selected shape: kept local so a drag repaints
        /// without a SwiftUI round trip per mouse move, then committed once.
        private var movingShape: Int?
        private var moveOffset: CGPoint = .zero
        private var lastDragPoint: NSPoint?
        private var pendingImageDrag: NSPoint?

        override var acceptsFirstResponder: Bool { true }

        private func toNormalized(_ p: NSPoint) -> CGPoint? {
            // View is flipped (origin top-left, like the image): the engine
            // flips once at render. Normalize by the image's rect inside the
            // view, never by the view, whose letterbox margins are not pixels
            // of the shot.
            AnnotEngine.normalizedPoint(p, inFit: currentFit())
        }

        /// Dragged rect -> normalized image coords (box, blur, crop).
        private func toNormalized(_ rect: NSRect) -> CGRect? {
            AnnotEngine.normalizedRect(rect, inFit: currentFit())
        }

        /// Where the image sits inside the view: aspect-fit and centered, never
        /// upscaled, so a small crop keeps its own pixels and a big capture is
        /// fully visible. The SwiftUI side gives this view the window, so the
        /// fit rect is recomputed on every resize.
        private func currentFit() -> CGRect {
            guard let base else { return .zero }
            return AnnotEngine.canvasFit(imageSize: CGSize(width: base.width, height: base.height),
                                         in: bounds)
        }

        override var isFlipped: Bool { true }

        override func mouseDown(with event: NSEvent) {
            // The canvas is the editor's first responder whenever the user is
            // marking up, which is what makes Esc and Delete work without a
            // menu item (the old panel had no key path at all for either).
            window?.makeFirstResponder(self)
            let p = convert(event.locationInWindow, from: nil)
            if tool == .select {
                // Pick a shape up, or arm a drag of the image itself.
                let hit = AnnotEngine.hitTest(shapes: shapes, at: p, fit: currentFit(),
                                              imageSize: imageSize())
                onSelectShape?(hit)
                if let hit {
                    movingShape = hit
                    moveOffset = .zero
                    lastDragPoint = p
                } else {
                    pendingImageDrag = p
                }
                return
            }
            if tool == .text {
                // Image-pixel size (~2.2% of capture height) so output text
                // matches the preview ratio at any capture resolution.
                if let n = toNormalized(p), !textDraft.isEmpty, let base {
                    onShape?(.text(at: n, string: textDraft,
                                   size: max(18, CGFloat(base.height) / 45)))
                    onTextPlaced?(n)
                }
                return
            }
            if tool == .step {
                // One click, one badge: the editor owns the counter so the
                // canvas never has to guess what number comes next.
                if let n = toNormalized(p) {
                    onStepPlaced?(n)
                }
                return
            }
            anchor = p
            current = p
            needsDisplay = true
        }

        override func mouseDragged(with event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil)
            if movingShape != nil {
                // Track the pointer in normalized units; the shape follows it
                // live and the model is told once, on mouse up, so a drag is a
                // single undo step instead of a hundred.
                let fit = currentFit()
                guard fit.width > 0, fit.height > 0, let last = lastDragPoint else { return }
                moveOffset.x += (p.x - last.x) / fit.width
                moveOffset.y += (p.y - last.y) / fit.height
                lastDragPoint = p
                needsDisplay = true
                return
            }
            if pendingImageDrag != nil {
                beginImageDrag(with: event)
                return
            }
            anchor = anchor ?? p
            current = p
            needsDisplay = true
        }

        override func mouseUp(with event: NSEvent) {
            defer { anchor = nil; current = nil; pendingImageDrag = nil; needsDisplay = true }
            if let index = movingShape {
                let offset = moveOffset
                movingShape = nil
                moveOffset = .zero
                lastDragPoint = nil
                if offset != .zero { onMoveShape?(index, offset) }
                return
            }
            guard pendingImageDrag == nil, let anchor else { return }
            let point = convert(event.locationInWindow, from: nil)
            let rect = NSRect(x: min(anchor.x, point.x), y: min(anchor.y, point.y),
                              width: abs(point.x - anchor.x), height: abs(point.y - anchor.y))
            switch tool {
            case .crop:
                guard let n = toNormalized(rect) else { return }
                onCrop?(n)
            case .arrow:
                guard let a = toNormalized(anchor), let b = toNormalized(point),
                      hypot(point.x - anchor.x, point.y - anchor.y) > 6 else { return }
                onShape?(.arrow(from: a, to: b, width: 4))
            case .line:
                guard let a = toNormalized(anchor), let b = toNormalized(point),
                      hypot(point.x - anchor.x, point.y - anchor.y) > 6 else { return }
                onShape?(.line(from: a, to: b, width: 4))
            case .box:
                guard let n = toNormalized(rect) else { return }
                onShape?(.box(rect: n, width: 3))
            case .ellipse:
                guard let n = toNormalized(rect) else { return }
                onShape?(.ellipse(rect: n, width: 3))
            case .highlight:
                guard let n = toNormalized(rect) else { return }
                onShape?(.highlight(rect: n))
            case .blur:
                guard let n = toNormalized(rect) else { return }
                onShape?(.blur(rect: n))
            case .text, .select, .step:
                break
            }
        }

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 53:
                // Esc closes the editor. The shot is already captured and the
                // editor keeps its own copy on the clipboard path, so closing
                // is never a silent loss of pixels — and it is what every Mac
                // panel does with Esc.
                onCancel?()
            case 51, 117:
                guard let index = selectedShape, shapes.indices.contains(index) else { return }
                movingShape = nil
                moveOffset = .zero
                onDeleteShape?(index)
            default:
                super.keyDown(with: event)
            }
        }

        /// Hands the rendered shot to another app by dragging it there (the
        /// delivery gesture pro screenshot tools offer). The pasteboard carries
        /// PNG and TIFF, the same pair the Copy button sets, so the receiving
        /// app never has to care which one it prefers.
        private func beginImageDrag(with event: NSEvent) {
            guard let image = renderedImage, let item = AnnotPasteboard.item(for: image) else { return }
            pendingImageDrag = nil
            let dragging = NSDraggingItem(pasteboardWriter: item)
            let origin = convert(event.locationInWindow, from: nil)
            let thumb = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            dragging.setDraggingFrame(NSRect(x: origin.x - 40, y: origin.y - 30,
                                             width: 80, height: 60),
                                      contents: thumb)
            beginDraggingSession(with: [dragging], event: event, source: self)
        }

        private func imageSize() -> CGSize {
            guard let base else { return .zero }
            return CGSize(width: base.width, height: base.height)
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard let base, let ctx = NSGraphicsContext.current?.cgContext else { return }
            // A downscaled screenshot drawn without interpolation looks like
            // noise, so the fit is always smoothed; the render output is the
            // image's own pixels either way.
            let fit = currentFit()
            ctx.interpolationQuality = .high
            ctx.draw(base, in: fit)
            NSColor.black.withAlphaComponent(0.12).setFill()
            bounds.fill(using: .sourceOver)
            // Redraw base over the dim? No: dim everything, then shapes pop.
            // (Single pass: base, dim wash, shapes.)
            for (index, shape) in shapes.enumerated() {
                // A shape being dragged draws at its live offset; the model gets
                // the same offset on mouse up, so the preview and the result
                // cannot disagree.
                let live = index == movingShape ? AnnotEngine.moved(shape, by: moveOffset) : shape
                drawShape(live, in: fit, base: base)
            }
            if let index = selectedShape, shapes.indices.contains(index), movingShape == nil {
                // Selection chrome drawn from the same box the hit test uses:
                // what is highlighted is exactly what a click grabs.
                let box = AnnotEngine.bounds(of: shapes[index], in: fit, imageSize: imageSize())
                NSColor.white.withAlphaComponent(0.9).setStroke()
                let path = NSBezierPath(rect: box.insetBy(dx: -3, dy: -3))
                path.lineWidth = 1
                path.setLineDash([4, 3], count: 2, phase: 0)
                path.stroke()
            }
            if let anchor, let current, tool.createsShape {
                NSColor.white.withAlphaComponent(0.9).setStroke()
                let preview = NSRect(x: min(anchor.x, current.x), y: min(anchor.y, current.y),
                                     width: abs(current.x - anchor.x), height: abs(current.y - anchor.y))
                NSBezierPath(rect: preview).stroke()
            }
        }

        private func drawShape(_ shape: AnnotShape, in fit: CGRect, base: CGImage) {
            // Map normalized coords through the fit rect (view is flipped,
            // engine flips at render — preview matches by construction).
            func map(_ p: CGPoint) -> CGPoint {
                CGPoint(x: fit.minX + p.x * fit.width, y: fit.minY + p.y * fit.height)
            }
            func mapRect(_ r: CGRect) -> CGRect {
                CGRect(x: fit.minX + r.minX * fit.width, y: fit.minY + r.minY * fit.height,
                       width: r.width * fit.width, height: r.height * fit.height)
            }
            switch shape {
            case .arrow(let from, let to, _):
                let a = map(from), b = map(to)
                NSColor(red: 1, green: 0.388, blue: 0.388, alpha: 1).setStroke()
                let path = NSBezierPath()
                path.lineWidth = 3
                path.lineCapStyle = .round
                path.move(to: a)
                path.line(to: b)
                path.stroke()
                let angle = atan2(b.y - a.y, b.x - a.x)
                for barb in [angle + .pi * 5 / 6, angle - .pi * 5 / 6] {
                    let barbPath = NSBezierPath()
                    barbPath.lineWidth = 3
                    barbPath.lineCapStyle = .round
                    barbPath.move(to: b)
                    barbPath.line(to: CGPoint(x: b.x + 14 * cos(barb), y: b.y + 14 * sin(barb)))
                    barbPath.stroke()
                }
            case .line(let from, let to, _):
                let a = map(from), b = map(to)
                NSColor(red: 1, green: 0.388, blue: 0.388, alpha: 1).setStroke()
                let path = NSBezierPath()
                path.lineWidth = 3
                path.lineCapStyle = .round
                path.move(to: a)
                path.line(to: b)
                path.stroke()
            case .box(let rect, _):
                NSColor(red: 1, green: 0.388, blue: 0.388, alpha: 1).setStroke()
                let path = NSBezierPath(rect: mapRect(rect))
                path.lineWidth = 2.5
                path.stroke()
            case .ellipse(let rect, _):
                NSColor(red: 1, green: 0.388, blue: 0.388, alpha: 1).setStroke()
                let path = NSBezierPath(ovalIn: mapRect(rect))
                path.lineWidth = 2.5
                path.stroke()
            case .highlight(let rect):
                // Same wash AND the same multiply blend the render uses, so the
                // preview and the saved image read identically (text under the
                // marker stays readable in both).
                let ctx = NSGraphicsContext.current?.cgContext
                ctx?.saveGState()
                ctx?.setBlendMode(.multiply)
                NSColor(red: 1, green: 0.388, blue: 0.388, alpha: 0.32).setFill()
                NSBezierPath(rect: mapRect(rect)).fill()
                ctx?.restoreGState()
            case .text(let at, let string, let sizePt):
                // Preview scales the stored image-pixel size through the fit
                // (same ratio the render uses), so WYSIWYG holds.
                let p = map(at)
                let previewSize = max(10, sizePt * fit.height / CGFloat(max(1, base.height)))
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.boldSystemFont(ofSize: previewSize),
                    .foregroundColor: NSColor(red: 1, green: 0.388, blue: 0.388, alpha: 1),
                ]
                (string as NSString).draw(at: p, withAttributes: attrs)
            case .stepNumber(let at, let index):
                let center = map(at)
                let base = imageSize()
                let radius = AnnotShape.stepRadius(for: base) * fit.height / CGFloat(max(1, base.height))
                NSColor(red: 1, green: 0.388, blue: 0.388, alpha: 1).setFill()
                NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius,
                                            width: radius * 2, height: radius * 2)).fill()
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.boldSystemFont(ofSize: max(10, radius * 1.15)),
                    .foregroundColor: NSColor.white,
                ]
                let text = String(index) as NSString
                let textSize = text.size(withAttributes: attrs)
                text.draw(at: NSPoint(x: center.x - textSize.width / 2,
                                      y: center.y - textSize.height / 2),
                          withAttributes: attrs)
            case .blur(let rect):
                NSColor.black.withAlphaComponent(0.55).setFill()
                NSBezierPath(rect: mapRect(rect)).fill()
            case .image(let rect, let shot):
                // NSImage.draw respects the view's flip (a raw CGContext draw
                // in a flipped view would land the shot upside down). Smoothing
                // is forced on for the layer even at 100%: the base is drawn
                // 1:1 there, but an added shot is usually a different size, so
                // nearest-neighbour would show it as aliased blockiness.
                let target = mapRect(rect)
                let ctx = NSGraphicsContext.current?.cgContext
                let previous = ctx?.interpolationQuality
                ctx?.interpolationQuality = .high
                NSImage(cgImage: shot, size: NSSize(width: shot.width, height: shot.height))
                    .draw(in: target)
                if let previous { ctx?.interpolationQuality = previous }
            }
        }
    }
}
