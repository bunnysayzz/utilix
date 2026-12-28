import AppKit
import SwiftUI

// MARK: - Permission callouts
//
// A refusal that names a System Settings pane without offering a way to reach it
// is a dead end: the user has to remember the path, find the pane by hand, and
// (for Screen Recording) know that macOS wants a relaunch afterwards. Every
// surface that shows a permission refusal now shows the button beside it, and
// one pure rule decides which pane a sentence is about, so the capture pane, the
// popover, the recorder, and Settings cannot drift apart.
//
// The deep links are the documented ones (Privacy_ScreenCapture /
// Privacy_Accessibility / Privacy_AllFiles). They replace the AppleScript route
// that used to exist in this codebase, which drove System Settings through UI
// scripting: that needs Accessibility itself, took ~4s of scripted delays, and
// broke silently on every System Settings redesign.

enum PermissionCallout {

    enum Kind: String, CaseIterable {
        case screenRecording
        case accessibility
        case fullDiskAccess

        /// Deep link into the matching System Settings pane.
        var urlString: String {
            switch self {
            case .screenRecording:
                return "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
            case .accessibility:
                return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
            case .fullDiskAccess:
                return "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
            }
        }

        var buttonLabel: String {
            switch self {
            case .screenRecording: return "Open Screen Recording Settings"
            case .accessibility: return "Open Accessibility Settings"
            case .fullDiskAccess: return "Open Full Disk Access Settings"
            }
        }

        /// The one thing the user has to know after they grant it.
        var footnote: String {
            switch self {
            case .screenRecording: return "macOS asks for a restart after you grant it."
            case .accessibility: return "Text expansion, auto-typing, and automatic scrolling need this."
            case .fullDiskAccess: return "Needed to read protected folders and stores."
            }
        }
    }

    /// Which permission a status sentence is about, or nil when it is not a
    /// permission message at all. Matched on the phrases this codebase actually
    /// emits — every one of them names the permission, never a code.
    static func kind(inStatus status: String) -> Kind? {
        let text = status.lowercased()
        // Order matters: "screen recording" never implies Accessibility, but a
        // sentence that names both (the recorder's does) is about recording.
        if text.contains("screen recording") { return .screenRecording }
        if text.contains("accessibility") { return .accessibility }
        if text.contains("full disk") { return .fullDiskAccess }
        return nil
    }

    /// Opens the pane that fixes `kind`.
    static func open(_ kind: Kind) {
        guard let url = URL(string: kind.urlString) else { return }
        NSWorkspace.shared.open(url)
    }
}

/// The callout itself: ember text on the plain style, a real 24pt target, and a
/// VoiceOver label that names the pane it opens.
struct PermissionCalloutButton: View {
    let kind: PermissionCallout.Kind
    var textScaleFactor: CGFloat = 1
    /// Set when the sentence itself already says why the permission is wanted.
    var prefix: String? = nil

    var body: some View {
        Button(action: { PermissionCallout.open(kind) }) {
            Text(prefix.map { "\($0) \(kind.buttonLabel)" } ?? kind.buttonLabel)
                .font(UXType.caption(textScaleFactor).weight(.semibold))
                .foregroundColor(UXColors.ember)
                .frame(minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(kind.buttonLabel)
        .accessibilityHint("Opens System Settings. \(kind.footnote)")
    }
}
