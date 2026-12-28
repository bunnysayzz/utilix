import SwiftUI

// MARK: - FeedbackPopoverView (bug-only compact form, palette + About)
//
// Small pop: bug title + details + Send. Bug-only by design — the fast bug
// path with nothing to tap past (no kind picker, no toggles); diagnostics
// (facts + scrubbed lifecycle tail, see FeedbackReporter) are always
// included, so there is no consent switch. Ideas live on GitHub (About's
// "Suggest an idea" link). offeredKinds pins that contract.
//
// Same transport + state machine as the retired About card (idle → sending
// → sent(issueURL) | failed), any-edit-resets-status, fresh UUID per tap,
// white-pill Send, closed copy, no modals. Compact: ~340pt wide, ~3-line
// editor, one-line anonymous footnote.
//
// Dismiss: × button, Esc (the palette Esc cascade closes the popover
// first — see CommandPaletteView.onEscape), outside click (native
// transient popover). Never modal: the surface underneath stays live.
// Focus: the title field requests focus on appear (best-effort — the
// nonactivating panel owns key status, verified by hand, not by test).

struct FeedbackPopoverView: View {
    /// The only kind this popover files (test-pinned contract: palette
    /// and About stay bug-only, ideas link out to GitHub).
    static var offeredKinds: [FeedbackKind] { [.bug] }

    var onDismiss: () -> Void = {}

    @State private var title = ""
    @State private var details = ""
    @State private var status: Status = .idle
    @FocusState private var titleFocused: Bool

    private enum Status: Equatable {
        case idle
        case sending
        case sent(issueURL: String)
        case failed(message: String)
    }

    private var isConfigured: Bool { !FeedbackReporter.endpointHost.isEmpty }

    private var hint: String? {
        FeedbackReporter.validationHint(title: title, details: details)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xs) {
            // Header: bug notch + title + × (same row anatomy as the
            // popover utility rows: 26px tile, 12-medium name).
            HStack(spacing: UXSpacing.sm) {
                ZStack {
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .fill(UXColors.ember.opacity(0.14))
                        .frame(width: 26, height: 26)
                    Image(systemName: FeedbackKind.bug.icon)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(UXColors.ember)
                }
                .accessibilityHidden(true)
                Text("Report a Bug")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(UXColors.textPrimary)
                    .lineLimit(1)
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(UXColors.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close bug report")
                .accessibilityLabel("Close bug report")
            }

            // Title (one line, counted).
            TextField(FeedbackKind.bug.titlePlaceholder, text: $title)
                .textFieldStyle(.roundedBorder)
                .font(.caption)
                .focused($titleFocused)
                .disabled(status == .sending || !isConfigured)
                .onChange(of: title) { _ in resetStatus() }
                .accessibilityLabel("Bug title")
            HStack {
                Spacer()
                Text("\(title.count)/\(FeedbackReporter.maxTitleChars)")
                    .font(UXType.micro(1))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                    .accessibilityLabel("Title length \(title.count) of \(FeedbackReporter.maxTitleChars)")
            }

            // Details (compact: ~3 lines).
            TextEditor(text: $details)
                .font(.caption)
                .frame(minHeight: 60, maxHeight: 84)
                .padding(4)
                .overlay(
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
                )
                .disabled(status == .sending || !isConfigured)
                .onChange(of: details) { _ in resetStatus() }
                .accessibilityLabel("Bug details")

            statusView

            // Send (the one white-pill primary) + anonymous footnote.
            HStack(alignment: .lastTextBaseline) {
                Text("Anonymous · diagnostics only.")
                    .font(UXType.micro(1))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                    .accessibilityLabel("Reports are anonymous and never include your clips, notes, or chats")
                Spacer()
                Button(status == .sending ? "Sending…" : "Send") {
                    submit()
                }
                .buttonStyle(UXPrimaryButtonStyle())
                .disabled(!canSubmit)
                .help(isConfigured ? "File this bug report" : "Reporting activates with the next update")
                .accessibilityLabel("Send bug report")
                .accessibilityHint(hint ?? "Files the bug report")
            }
        }
        .padding(UXSpacing.md)
        .frame(width: 340)
        .onAppear { titleFocused = isConfigured }
    }

    private var canSubmit: Bool {
        isConfigured && status != .sending && hint == nil
    }

    @ViewBuilder
    private var statusView: some View {
        switch status {
        case .idle:
            if !isConfigured {
                Label("Reporting activates with the next update.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .accessibilityLabel("Reporting is not available in this build yet")
            } else if let hint {
                Text(hint)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        case .sending:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Filing your report…")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .accessibilityLabel("Sending bug report")
        case .sent(let issueURL):
            VStack(alignment: .leading, spacing: 2) {
                Label("Filed — thank you.", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundColor(UXStatus.active)
                    .accessibilityLabel("Bug report filed, thank you")
                if let url = URL(string: issueURL), !issueURL.isEmpty {
                    Link("Open the filed issue ↗", destination: url)
                        .font(.caption)
                        .accessibilityLabel("Open the filed issue in the browser")
                }
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.circle.fill")
                .font(.caption)
                .foregroundColor(UXStatus.danger)
                .accessibilityLabel("Bug report failed: \(message)")
        }
    }

    private func resetStatus() {
        if status != .idle {
            status = .idle
        }
    }

    private func submit() {
        guard canSubmit else { return }
        status = .sending
        // Fresh UUID per tap: a manual resend after a timeout returns the
        // ORIGINAL issue (worker idempotency) instead of filing twice.
        let uuid = UUID().uuidString
        FeedbackReporter.send(kind: .bug, title: title, details: details,
                              includeDiagnostics: true,
                              reportUUID: uuid) { result in
            switch result {
            case .success(let issueURL):
                title = ""
                details = ""
                status = .sent(issueURL: issueURL)
            case .failure(let error):
                status = .failed(message: error.message)
            }
        }
    }
}
