import Cocoa
import SwiftUI

// MARK: - Welcome tour (first-run onboarding)
//
// One beautiful, skippable tour shown once. Skip is visible on every
// page, top corner, one click, no guilt text. Skip and Finish both set
// the same one-time marker, so it never auto-shows again. The marker is
// deliberately NOT in PersistenceService.resettableEphemeralKeys: a
// settings reset must not bring the tour back. Settings, About, Help
// can reopen it any time ("Show welcome tour").
//
// This is not a permission gate. Permissions are explained honestly on
// their page with one button to the exact Settings pane, both
// skippable, and nothing here blocks launch.

/// Pure first-run rule, unit-tested.
enum WelcomeTourGate {
    static let seenKey = "utilix.welcomeTourSeen"

    static func shouldShow(isTestBuild: Bool,
                           defaults: UserDefaults = .standard) -> Bool {
        !isTestBuild && !defaults.bool(forKey: seenKey)
    }

    /// Skip and Finish land here. One marker, never auto-show again.
    static func markSeen(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: seenKey)
    }
}

/// Page model, pure so order and copy stay testable.
enum WelcomeTourPage: Int, CaseIterable {
    case welcome, paste, capture, permissions, done

    var title: String {
        switch self {
        case .welcome: return "Welcome to Utilix"
        case .paste: return "Paste where you were"
        case .capture: return "Screenshot and OCR"
        case .permissions: return "Two permissions, your call"
        case .done: return "You are set"
        }
    }

    var body: String {
        switch self {
        case .welcome:
            return "One command palette for 27 utilities: clipboard, "
                + "snippets, screenshots, window snap, translate and more. "
                + "Press your shortcut anywhere to open it."
        case .paste:
            return "Pick a clipboard item or snippet and it pastes straight "
                + "into the field you were typing in. Hold Option while "
                + "clicking to copy only."
        case .capture:
            return "Capture an area, a window or a scrolling page, mark it "
                + "up, or pull the text out with OCR. Results land on your "
                + "clipboard, ready to paste."
        case .permissions:
            return "Utilix works without these. Accessibility lets picks "
                + "paste for you. Screen Recording lets capture and OCR "
                + "see the screen. Grant either, both, or neither."
        case .done:
            return "That is the tour. Utilix lives in your menu bar and "
                + "opens with your shortcut. You can replay this tour any "
                + "time from Settings, About."
        }
    }

    var icon: String {
        switch self {
        case .welcome: return "command"
        case .paste: return "doc.on.clipboard"
        case .capture: return "camera.viewfinder"
        case .permissions: return "lock.shield"
        case .done: return "checkmark.circle"
        }
    }
}

/// Live permission truth for the permissions page. Read fresh every
/// tick, never cached: granting in Settings shows the tick here
/// without relaunching the tour.
struct WelcomeTourPermissions: Equatable {
    var accessibility: Bool
    var screenRecording: Bool

    static func live() -> WelcomeTourPermissions {
        WelcomeTourPermissions(
            accessibility: AXIsProcessTrusted(),
            screenRecording: CGPreflightScreenCaptureAccess())
    }
}

/// Tour navigation state. Owned by the window controller so the local
/// key monitor (macOS 13 has no SwiftUI onKeyPress) can drive it.
@MainActor
final class WelcomeTourModel: ObservableObject {
    @Published var page: WelcomeTourPage = .welcome

    func step(_ delta: Int) {
        guard let target = WelcomeTourPage(rawValue: page.rawValue + delta)
        else { return }
        withAnimation(.easeInOut(duration: 0.25)) { page = target }
    }
}

struct WelcomeTourView: View {
    @ObservedObject var utilities: Utilities
    @ObservedObject var model: WelcomeTourModel
    var onSkip: () -> Void
    var onFinish: (Bool) -> Void   // true = open palette after closing

    private var page: WelcomeTourPage { model.page }
    @State private var permissions = WelcomeTourPermissions.live()
    @State private var hotkeyError: String?

    private let tick = Timer.publish(every: 1, on: .main, in: .common)
        .autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            header
            pageContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(page)
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            footer
        }
        .frame(width: 640, height: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .onReceive(tick) { _ in
            if page == .permissions {
                permissions = WelcomeTourPermissions.live()
            }
        }
    }

    // Skip, top corner, every page.
    private var header: some View {
        HStack {
            if let icon = NSImage(named: "UtilixAppIcon") {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 22, height: 22)
            }
            Text("Utilix")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            Button("Skip") { onSkip() }
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.secondary)
                .accessibilityLabel("Skip welcome tour")
        }
        .padding(.horizontal, 24)
        .padding(.top, 18)
    }

    private var pageContent: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 8)
            visual
            VStack(spacing: 8) {
                Text(page.title)
                    .font(.system(size: 26, weight: .bold))
                    .multilineTextAlignment(.center)
                Text(page.body)
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440)
            }
            pageExtra
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 32)
    }

    @ViewBuilder
    private var visual: some View {
        switch page {
        case .welcome:
            miniPalette
        default:
            ZStack {
                Circle()
                    .fill(UXColors.emberSoft)
                    .frame(width: 92, height: 92)
                Image(systemName: page.icon)
                    .font(.system(size: 40, weight: .medium))
                    .foregroundColor(UXColors.ember)
            }
        }
    }

    /// A small drawn palette, same shape language as the real one.
    private var miniPalette: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)
                Text("Search commands, apps, settings...")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            Divider()
            ForEach(["Clipboard", "Snippets", "Screenshot", "Window Snap"],
                    id: \.self) { name in
                HStack(spacing: 10) {
                    Image(systemName: miniIcon(name))
                        .frame(width: 18)
                        .foregroundColor(name == "Clipboard"
                                         ? UXColors.ember : .secondary)
                    Text(name).font(.system(size: 13))
                    Spacer()
                    Text("Ready")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(name == "Clipboard"
                            ? UXColors.emberSoft : Color.clear)
            }
        }
        .frame(width: 380)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .stroke(Color(nsColor: .separatorColor), lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
    }

    private func miniIcon(_ name: String) -> String {
        switch name {
        case "Clipboard": return "doc.on.clipboard"
        case "Snippets": return "text.badge.plus"
        case "Screenshot": return "camera.viewfinder"
        default: return "rectangle.split.2x1"
        }
    }

    @ViewBuilder
    private var pageExtra: some View {
        switch page {
        case .welcome:
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    Text("Open palette")
                        .font(.system(size: 13, weight: .medium))
                    HotkeyRecorder(
                        current: utilities.paletteHotkey,
                        onCommit: { combo in
                            hotkeyError = utilities.setPaletteHotkey(
                                keyCode: combo.keyCode,
                                modifiers: combo.modifiers)
                        },
                        onReject: { hotkeyError = $0 },
                        onWarn: { _ in })
                        .frame(height: 24)
                }
                if let hotkeyError {
                    Text(hotkeyError)
                        .font(.system(size: 12))
                        .foregroundColor(UXColors.ember)
                } else {
                    Text("Click the keys to change your shortcut.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
        case .permissions:
            VStack(spacing: 10) {
                permissionRow(
                    title: "Accessibility",
                    detail: "Auto-paste into the field you were in",
                    granted: permissions.accessibility,
                    url: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                permissionRow(
                    title: "Screen Recording",
                    detail: "Screenshot, scrolling capture and OCR",
                    granted: permissions.screenRecording,
                    url: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            }
            .frame(maxWidth: 440)
        case .done:
            Text("Source-available under PolyForm Noncommercial. "
                 + "Your API keys stay on this Mac.")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        default:
            EmptyView()
        }
    }

    private func permissionRow(title: String, detail: String,
                               granted: Bool, url: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted
                  ? "checkmark.circle.fill" : "circle")
                .foregroundColor(granted ? .green : .secondary)
                .font(.system(size: 18))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
            Spacer()
            if granted {
                Text("On")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.green)
            } else {
                Button("Open Settings") {
                    if let u = URL(string: url) {
                        NSWorkspace.shared.open(u)
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .stroke(Color(nsColor: .separatorColor), lineWidth: 1))
    }

    private var footer: some View {
        HStack {
            Button("Back") { step(-1) }
                .disabled(page == .welcome)
                .opacity(page == .welcome ? 0 : 1)
            Spacer()
            HStack(spacing: 7) {
                ForEach(WelcomeTourPage.allCases, id: \.rawValue) { p in
                    Circle()
                        .fill(p == page
                              ? UXColors.ember
                              : Color.secondary.opacity(0.35))
                        .frame(width: 7, height: 7)
                }
            }
            .accessibilityLabel(
                "Page \(page.rawValue + 1) of \(WelcomeTourPage.allCases.count)")
            Spacer()
            if page == .done {
                Button("Open Palette") { onFinish(true) }
                    .keyboardShortcut(.defaultAction)
                Button("Done") { onFinish(false) }
            } else {
                Button("Continue") { step(1) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
    }

    private func step(_ delta: Int) { model.step(delta) }
}

/// Owns the tour window. One at a time, centered, normal level.
@MainActor
final class WelcomeTourWindowController {
    static let shared = WelcomeTourWindowController()
    private var window: NSWindow?
    private var keyMonitor: Any?

    var isShowing: Bool { window != nil }

    /// First-launch entry. Returns true when the tour took the launch
    /// (caller then skips the palette auto-open for this launch only).
    @discardableResult
    func showIfFirstLaunch(utilities: Utilities,
                           isTestBuild: Bool,
                           openPalette: @escaping () -> Void) -> Bool {
        guard WelcomeTourGate.shouldShow(isTestBuild: isTestBuild) else {
            return false
        }
        show(utilities: utilities, openPalette: openPalette)
        return true
    }

    /// Settings, About entry. Always allowed, marker already set.
    func showAgain(utilities: Utilities,
                   openPalette: @escaping () -> Void) {
        show(utilities: utilities, openPalette: openPalette)
    }

    private func show(utilities: Utilities,
                      openPalette: @escaping () -> Void) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let model = WelcomeTourModel()
        let view = WelcomeTourView(
            utilities: utilities,
            model: model,
            onSkip: { [weak self] in self?.close(openPalette: false,
                                                 action: openPalette) },
            onFinish: { [weak self] open in
                self?.close(openPalette: open, action: openPalette)
            })
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = "Welcome to Utilix"
        win.styleMask = [.titled, .closable]
        win.isReleasedWhenClosed = false
        win.center()
        window = win
        // Closing with the red button counts as Skip: never nag again.
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: win, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    WelcomeTourGate.markSeen()
                    self?.removeKeyMonitor()
                    self?.window = nil
                }
            }
        // Keyboard: Esc skips, arrows move, Enter continues. A local
        // monitor because the macOS 13 floor has no SwiftUI onKeyPress.
        // While the shortcut recorder is armed it owns the keys, so
        // stand down when it holds first responder.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            [weak self] event in
            guard let self, let window = self.window,
                  event.window === window else { return event }
            if window.firstResponder is HotkeyRecorder.RecorderView {
                return event
            }
            switch event.keyCode {
            case 53:   // Esc
                self.close(openPalette: false, action: openPalette)
                return nil
            case 123:  // Left arrow
                model.step(-1)
                return nil
            case 124:  // Right arrow
                model.step(1)
                return nil
            case 36, 76:  // Return, keypad Enter
                if model.page == .done {
                    self.close(openPalette: true, action: openPalette)
                } else {
                    model.step(1)
                }
                return nil
            default:
                return event
            }
        }
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private func close(openPalette: Bool, action: () -> Void) {
        WelcomeTourGate.markSeen()
        removeKeyMonitor()
        window?.close()
        window = nil
        if openPalette { action() }
    }
}
