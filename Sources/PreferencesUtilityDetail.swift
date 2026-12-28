import SwiftUI
import Cocoa

// MARK: - Utility pages inside Settings
//
// The brief (audit/12-settings-restructure.md): the Utilities grid is a list of
// doors. Everything a single utility can be configured with lives behind its own
// door, instead of being stacked as seven unrelated sections under the grid
// where they read as clutter and sit far from the utility they belong to.
//
// Every page has the same shape, so the shape is learned once:
//
//   1. back row ("All Utilities")
//   2. header: icon, name, one-line description, the utility's own switch
//   3. state: live status, and the grant this utility needs
//   4. functions: that utility's own settings, and nothing else
//   5. open it: the utility's live surface
//
// A utility that is switched off keeps showing its settings, dimmed, with one
// row saying why they are still here: a setting that vanishes takes its own
// explanation with it (the rule the old per-section cards each repeated).

/// A grant a utility cannot work without. Kept to the three that actually gate
/// utilities; every other grant stays on the Permissions tab.
enum UtilityPermission {
    case accessibility
    case screenRecording
    case calendar

    var title: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .screenRecording: return "Screen Recording"
        case .calendar: return "Calendar Access"
        }
    }

    var settingsURL: String {
        switch self {
        case .accessibility: return AccessibilityPermission.settingsURLString
        case .screenRecording:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .calendar:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
        }
    }

    var icon: String {
        switch self {
        case .accessibility: return "lock.shield.fill"
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .calendar: return "calendar.badge.exclamationmark"
        }
    }

    /// Live, prompt-free read. Never sheets: the utility page reports, the
    /// feature itself is what asks for the grant at the moment it is used.
    func isGranted(_ utilities: Utilities) -> Bool {
        switch self {
        case .accessibility: return AccessibilityPermission.isEffectivelyTrusted()
        case .screenRecording: return CGPreflightScreenCaptureAccess()
        case .calendar: return !utilities.calendarAccessDenied
        }
    }
}

extension UtilitySection {
    /// The one grant this utility cannot work without, if any.
    var requiredPermission: UtilityPermission? {
        switch self {
        case .snippets, .autoTyping, .windowSnap, .edgeGlow:
            return .accessibility
        case .screenshot, .macVision, .gifRecorder:
            return .screenRecording
        case .calendar:
            return .calendar
        default:
            return nil
        }
    }
}

struct UtilityDetailPage: View {
    let section: UtilitySection
    @ObservedObject var utilities: Utilities

    /// Re-read on appear and whenever the app comes back from System Settings
    /// with a fresh grant: a snapshot taken once never flipped (the trap the
    /// old snippet section documented).
    @State private var permissionTick = 0

    private var isEnabled: Bool { utilities.isUtilityEnabled(section) }
    private var permission: UtilityPermission? { section.requiredPermission }

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xxl) {
            backRow
            header
            stateCard
            dimmedFunctions
            UtilityShortcutSettingsSection(section: section, utilities: utilities)
            openSurfaceCard
            Spacer()
        }
        .onAppear { permissionTick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissionTick &+= 1
        }
    }

    // MARK: Back

    /// The way out, always the first thing on the page. Full-row hit target,
    /// real Button so Enter/Space/VoiceOver reach it (the grid's card entry
    /// uses the same pattern).
    private var backRow: some View {
        Button {
            utilities.selectedUtilityDetail = nil
        } label: {
            HStack(spacing: UXSpacing.xs) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                Text("All Utilities")
                    .font(.system(size: 12, weight: .medium))
                Spacer(minLength: 0)
            }
            .foregroundColor(UXColors.ember)
            .padding(.vertical, UXSpacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Back to all utilities")
        .accessibilityHint("Returns to the on/off list of utilities")
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: UXSpacing.md) {
            PrefSectionHeader(title: section.settingsTitle, subtitle: section.gridSummary)

            PrefCard {
                PrefRow(
                    icon: section.symbolName,
                    tint: isEnabled ? UXColors.ember : Color(NSColor.secondaryLabelColor),
                    title: isEnabled ? "\(section.settingsTitle) is on" : "\(section.settingsTitle) is off",
                    subtitle: isEnabled
                        ? "Shown in the main menu. Everything below applies to it."
                        : "Turn it on to use it in the main menu. These settings are kept.",
                    onTapLabel: { utilities.toggleUtility(section) }
                ) {
                    Toggle("", isOn: Binding(
                        get: { isEnabled },
                        set: { _ in utilities.toggleUtility(section) }
                    ))
                    .toggleStyle(SwitchToggleStyle())
                    .labelsHidden()
                    .accessibilityLabel("\(section.settingsTitle), \(isEnabled ? "on" : "off")")
                    .accessibilityHint("Turns \(section.settingsTitle) \(isEnabled ? "off" : "on")")
                }
            }
        }
    }

    // MARK: State (live status + the grant this utility needs)

    private var stateCard: some View {
        PrefCard {
            PrefRow(
                icon: isEnabled ? "bolt.fill" : "moon.zzz",
                tint: isEnabled ? UXStatus.active : Color(NSColor.secondaryLabelColor),
                title: "Status",
                subtitle: section.statusText(utilities),
                showsDivider: permission != nil
            ) {
                EmptyView()
            }

            if let permission {
                // `permissionTick` is read so the row re-evaluates when the
                // page appears or the app is reactivated.
                let granted = permission.isGranted(utilities)
                let _ = permissionTick
                PrefRow(
                    icon: granted ? "checkmark.shield.fill" : permission.icon,
                    tint: granted ? UXStatus.active : UXStatus.warning,
                    title: granted
                        ? "\(permission.title) granted"
                        : "\(permission.title) needed",
                    subtitle: granted
                        ? "\(section.settingsTitle) is working with the access it needs"
                        : "Grant it in System Settings, then come back here"
                ) {
                    if !granted, let url = URL(string: permission.settingsURL) {
                        Link("Open Settings ↗", destination: url)
                            .font(.caption)
                    }
                }
            }
        }
    }

    // MARK: Functions (per utility)

    /// The utility's own settings, and only its own (moved verbatim out of the
    /// Utilities pane, where the seven of them sat stacked under the grid).
    /// Switched off: dimmed and inert, never hidden.
    @ViewBuilder
    private var functions: some View {
        switch section {
        case .clipboardHistory:
            ClipboardSettingsSection(utilities: utilities)
        case .snippets:
            SnippetExpansionSettingsSection(utilities: utilities)
        case .pomodoro:
            PomodoroSettingsSection(utilities: utilities)
        case .calendar:
            CalendarSettingsSection(utilities: utilities)
        case .windowSnap:
            WindowSnapSettingsSection(utilities: utilities)
        case .screenshot:
            ScreenshotSettingsSection(utilities: utilities)
        case .macVision:
            MacVisionSettingsSection(utilities: utilities)
        case .tempNote:
            TempNoteSettingsSection(utilities: utilities)
        case .edgeGlow:
            EdgeGlowSettingsSection(utilities: utilities)
        default:
            EmptyView()
        }
    }

    /// Dimming for the functions above, applied by the page so each section
    /// does not have to remember to do it.
    private var dimmedFunctions: some View {
        functions
            .disabled(!isEnabled)
            .opacity(isEnabled ? 1 : 0.55)
    }

    // MARK: Live surface

    /// Whichever surface this install uses, the page can hand off to it, so
    /// nobody is stranded in Settings after turning a utility on. The row names
    /// the surface it will open instead of saying "Open" and surprising them.
    private var openSurfaceCard: some View {
        PrefCard {
            if utilities.interfaceMode.isPaletteEnabled {
                PrefRow(
                    icon: "command.square.fill",
                    title: "Open in Command Palette",
                    subtitle: "Use \(section.settingsTitle) without leaving Settings open",
                    onTapLabel: { openInPalette() }
                ) {
                    Button("Open") { openInPalette() }
                        .font(.caption)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Open \(section.settingsTitle) in the command palette")
                }
            } else {
                PrefRow(
                    icon: "menubar.rectangle",
                    title: "Open in the Menu Bar",
                    subtitle: "Use \(section.settingsTitle) from the dropdown, already expanded",
                    onTapLabel: { openInPopover() }
                ) {
                    Button("Open") { openInPopover() }
                        .font(.caption)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Open \(section.settingsTitle) in the menu bar dropdown")
                }
            }
        }
    }

    private func openInPalette() {
        guard utilities.interfaceMode.isPaletteEnabled else { return }
        // Close first, like every other surface hand-off in this app: the
        // palette must not come up from under a window that is still on screen.
        if let delegate = NSApp.delegate as? AppDelegate {
            delegate.hidePreferences()
        }
        CommandPaletteController.shared?.openPalette(at: section)
    }

    private func openInPopover() {
        guard let delegate = NSApp.delegate as? AppDelegate else { return }
        delegate.hidePreferences()
        delegate.showPopover(expanding: section)
    }
}

/// "Open <Utility> settings": the shared hand-off from a utility's live pane
/// (a popover row or a palette pane) to that utility's own Settings page, so the
/// two surfaces cannot disagree about how the door works. A real Button with a
/// full-row hit target; ember because it is navigation, not a primary action.
struct UtilitySettingsLink: View {
    let section: UtilitySection
    @ObservedObject var utilities: Utilities
    var scale: CGFloat = 1
    /// Runs before Settings appears: the caller closes its own surface so the
    /// window never comes up from under a live pane.
    var dismiss: (() -> Void)? = nil

    var body: some View {
        Button {
            dismiss?()
            (NSApp.delegate as? AppDelegate)?.showPreferences(utility: section)
        } label: {
            HStack(spacing: UXSpacing.xs) {
                Image(systemName: "slider.horizontal.3")
                    .font(UXType.label(scale))
                Text("\(section.settingsTitle) settings")
                    .font(UXType.caption(scale).weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                // 9pt was below the type floor; the ramp's label rung keeps the
                // chevron subordinate without going under it.
                Image(systemName: "chevron.right")
                    .font(UXType.label(scale).weight(.semibold))
            }
            .foregroundColor(UXColors.ember)
            .padding(.horizontal, UXSpacing.lg)
            .padding(.vertical, UXSpacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(section.settingsTitle) settings")
        .accessibilityLabel("Open \(section.settingsTitle) settings")
        .accessibilityHint("Shows this utility's own settings page")
    }
}
