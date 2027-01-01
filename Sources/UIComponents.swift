import SwiftUI
import AppKit
import UserNotifications

// MARK: - Shared UI Component Kit (adaptive surfaces: popover + preferences)
// One implementation for every pattern that used to be copy-pasted across
// ContentView and PreferencesWindow. All components are light/dark adaptive
// and take a `scale` so the popover's text-scale preference applies uniformly.

// MARK: - Card

/// Card background used by the popover's utility panels and preference groups.
/// Neutral by default; pass a `tint` for an "active" card (tinted fill + stroke).
struct UXCardModifier: ViewModifier {
    var tint: Color? = nil

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .fill(tint.map { $0.opacity(0.1) } ?? Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: UXRadius.md)
                            .stroke(tint?.opacity(0.3) ?? Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
                    )
            )
    }
}

extension View {
    func uxCard(tint: Color? = nil) -> some View {
        modifier(UXCardModifier(tint: tint))
    }
}

// MARK: - Action Chip

/// Tinted secondary action button (Refresh, Copy, Test…).
struct ActionChip: View {
    let icon: String
    let title: String
    var tint: Color = UXColors.ember
    var scale: CGFloat = 1
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: UXSpacing.xs) {
                Image(systemName: icon)
                    .font(UXType.label(scale))
                Text(title)
                    .font(UXType.label(scale))
            }
            .foregroundColor(isDisabled ? .secondary : tint)
            .padding(.horizontal, UXSpacing.md)
            .padding(.vertical, UXSpacing.xs + 2)
            .background(
                RoundedRectangle(cornerRadius: UXRadius.sm)
                    .fill((isDisabled ? Color.secondary : tint).opacity(0.1))
                    .overlay(
                        RoundedRectangle(cornerRadius: UXRadius.sm)
                            .stroke((isDisabled ? Color.secondary : tint).opacity(0.3), lineWidth: 1)
                    )
            )
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(isDisabled)
        .contentShape(Rectangle())
    }
}

// MARK: - Unified Button Matrix
// One button language for all adaptive surfaces (popover + preferences).
// Every style carries pressed (scale 0.97 + dim), disabled (dimmed), and
// focus-visible behavior so no call site can forget them.

/// Pressed-state treatment shared by all UX buttons.
struct UXPressEffect: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(UXAnimation.interactive, value: configuration.isPressed)
    }
}

/// Primary action: white pill with dark text (Raycast pattern). Exactly one
/// per surface. Works in both appearances via a subtle border in light mode.
struct UXPrimaryButtonStyle: ButtonStyle {
    var scale: CGFloat = 1
    func makeBody(configuration: Configuration) -> some View {
        UXPrimaryButtonContent(scale: scale, isPressed: configuration.isPressed, label: configuration.label)
    }
}

private struct UXPrimaryButtonContent<Label: View>: View {
    var scale: CGFloat
    var isPressed: Bool
    let label: Label
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        label
            .font(UXType.label(scale).weight(.semibold))
            .foregroundColor(Color(hex: "#0D0D0D"))
            .padding(.horizontal, UXSpacing.lg)
            .padding(.vertical, UXSpacing.sm)
            .background(
                Capsule()
                    .fill(Color.white.opacity(isEnabled ? 0.92 : 0.4))
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.black.opacity(0.12), lineWidth: 1)
            )
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(isPressed ? 0.97 : 1.0)
            .animation(UXAnimation.interactive, value: isPressed)
    }
}

/// Secondary action: tinted capsule (12-14% fill, 30% stroke, tinted text).
/// The quiet default for everything that is not the one primary action.
/// Destructive actions pass `.danger`-family tints, still clearly red, never
/// a full-strength fill.
struct UXSecondaryButtonStyle: ButtonStyle {
    var tint: Color = UXColors.ember
    var scale: CGFloat = 1
    func makeBody(configuration: Configuration) -> some View {
        UXSecondaryButtonContent(tint: tint, scale: scale, isPressed: configuration.isPressed, label: configuration.label)
    }
}

private struct UXSecondaryButtonContent<Label: View>: View {
    var tint: Color
    var scale: CGFloat
    var isPressed: Bool
    let label: Label
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        label
            .font(UXType.label(scale).weight(.medium))
            .foregroundColor(isEnabled ? tint : .secondary)
            .padding(.horizontal, UXSpacing.lg)
            .padding(.vertical, UXSpacing.sm)
            .background(
                Capsule()
                    .fill((isEnabled ? tint : Color.secondary).opacity(0.12))
            )
            .overlay(
                Capsule()
                    .strokeBorder((isEnabled ? tint : Color.secondary).opacity(0.3), lineWidth: 1)
            )
            .opacity(isEnabled ? 1 : 0.55)
            .scaleEffect(isPressed ? 0.97 : 1.0)
            .animation(UXAnimation.interactive, value: isPressed)
    }
}

/// Icon-only ghost button with a guaranteed 26pt hit target, hover wash,
/// pressed feedback, and disabled dimming. Replaces bare 10-14px
/// PlainButtonStyle glyphs (header gear/close, stop buttons, row actions).
struct UXGhostIconButton: View {
    let icon: String
    var size: CGFloat = 13
    var help: String = ""
    var accessibilityLabel: String = ""
    var scale: CGFloat = 1
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * scale, weight: .medium))
                .foregroundColor(isEnabled ? .secondary : Color.secondary.opacity(0.4))
                .frame(width: 26 * scale, height: 26 * scale)
                .background(
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .fill(isHovered && isEnabled ? Color.secondary.opacity(0.12) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(UXPressEffect())
        .disabled(!isEnabled)
        .help(help)
        .accessibilityLabel(accessibilityLabel.isEmpty ? help : accessibilityLabel)
        .onHover { isHovered = $0 }
        .opacity(isEnabled ? 1 : 0.5)
    }
}

// MARK: - Pane vocabulary (command palette utility panes)

/// Uppercase micro-label plus an optional hairline rule: the one section
/// divider every palette pane uses. Dark-chrome surfaces only, so it lives
/// here once instead of being re-styled per pane (Identity references
/// DESIGN.md's micro-label rule). Free-standing rather than a method on
/// `CommandPaletteView` so the panes that are their own view types
/// (`TranslateDetailView`, `GIFRecorderDetailView`) and the panes that live
/// in their own files (`ColorPickerPane`, `PomodoroPane`) can all use it.
struct PaneSectionLabel: View {
    let text: String
    var rule: Bool = true

    init(_ text: String, rule: Bool = true) {
        self.text = text
        self.rule = rule
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(UXFont.microLabel())
                .tracking(UXFont.microLabelTracking)
                .textCase(.uppercase)
                .foregroundColor(UXColors.textMuted)
            if rule {
                Rectangle()
                    .fill(UXColors.borderSubtle)
                    .frame(height: 1)
            }
        }
    }
}

/// Headline block of a status pane: the pane's own name at the pane-title
/// rung plus one quiet supporting line. One component so no pane writes its
/// own `16 bold` + `11/12` freehand pair again.
struct PaneHeadline: View {
    let title: String
    var subtitle: String?

    init(title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(spacing: 4) {
            Text(title)
                .font(UXFont.paneTitle())
                .foregroundColor(UXColors.textPrimary)
            if let subtitle {
                Text(subtitle)
                    .font(UXFont.paneBody())
                    .foregroundColor(UXColors.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Status Badge

/// Tinted pill with a full-strength dot (never a full-strength fill on
/// chrome). Text uses the tint so the badge reads as status, not decoration.
struct StatusBadge: View {
    let text: String
    var tint: Color = UXStatus.info
    var scale: CGFloat = 1

    var body: some View {
        HStack(spacing: UXSpacing.xxs + 1) {
            Circle()
                .fill(tint)
                .frame(width: 5 * scale, height: 5 * scale)
            Text(text)
                .font(UXType.micro(scale))
                .fontWeight(.semibold)
                .foregroundColor(tint)
        }
        .padding(.horizontal, UXSpacing.sm - 2)
        .padding(.vertical, UXSpacing.xxs)
        .background(
            RoundedRectangle(cornerRadius: UXRadius.xs)
                .fill(tint.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: UXRadius.xs)
                        .strokeBorder(tint.opacity(0.3), lineWidth: 1)
                )
        )
        .accessibilityLabel(text)
    }
}

// MARK: - Live Indicator

/// Pulsing green dot + "Live" caption used by real-time panels.
struct LiveIndicator: View {
    var scale: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        HStack(spacing: UXSpacing.xs) {
            Circle()
                .fill(UXStatus.active)
                .frame(width: 5 * scale, height: 5 * scale)
                .opacity(pulsing ? 0.4 : 1.0)
                .onAppear {
                    guard !reduceMotion else { return }
                    withAnimation(UXAnimation.pulse) { pulsing = true }
                }
            Text("Live")
                .font(UXType.micro(scale))
                .foregroundColor(.secondary)
        }
        .accessibilityLabel("Live data")
    }
}

// MARK: - Empty State

/// Consistent empty state for lists (clipboard, snippets, search results…).
/// Optional action renders the one white-pill primary (Add Snippet, …).
struct EmptyStateView: View {
    let icon: String
    let title: String
    var subtitle: String? = nil
    var scale: CGFloat = 1
    var actionLabel: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: UXSpacing.xs + 2) {
            Image(systemName: icon)
                .font(.system(size: 20 * scale, weight: .light))
                .foregroundColor(Color.secondary.opacity(0.6))
            Text(title)
                .font(UXType.caption(scale))
                .foregroundColor(.secondary)
            if let subtitle {
                Text(subtitle)
                    .font(UXType.micro(scale))
                    .foregroundColor(Color.secondary.opacity(0.7))
                    .multilineTextAlignment(.center)
            }
            if let actionLabel, let action {
                Button(actionLabel, action: action)
                    .buttonStyle(UXPrimaryButtonStyle(scale: scale))
                    .padding(.top, UXSpacing.xs)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, UXSpacing.lg)
    }
}

// MARK: - Copied Feedback

/// Swaps the row content for a green "Copied" confirmation while `isShowing`.
struct CopiedOverlayModifier: ViewModifier {
    let isShowing: Bool
    var scale: CGFloat = 1

    func body(content: Content) -> some View {
        content
            .opacity(isShowing ? 0 : 1)
            .overlay(
                Group {
                    if isShowing {
                        HStack(spacing: UXSpacing.xs) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(UXType.label(scale))
                            Text("Copied")
                                .font(UXType.label(scale))
                                .fontWeight(.semibold)
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: UXRadius.sm)
                                .fill(UXStatus.active.opacity(0.9))
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                    }
                }
            )
            .animation(UXAnimation.gentle, value: isShowing)
    }
}

extension View {
    func copiedOverlay(isShowing: Bool, scale: CGFloat = 1) -> some View {
        modifier(CopiedOverlayModifier(isShowing: isShowing, scale: scale))
    }
}

// MARK: - Preferences: Section Header

struct PrefSectionHeader: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xxs) {
            Text(title)
                .font(.headline)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Preferences: Grouped Card

/// System-Settings-style grouped card: stacks rows with inset separators.
struct PrefCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .background(
            RoundedRectangle(cornerRadius: UXRadius.md)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: UXRadius.md)
                .stroke(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
        )
    }
}

// MARK: - Preferences: Row

/// System-Settings-style row: tinted icon tile, title/subtitle, trailing control.
/// Toggles passed as the trailing control stay clickable via the whole row.
struct PrefRow<Trailing: View>: View {
    let icon: String
    var tint: Color = UXColors.ember
    let title: String
    var subtitle: String? = nil
    var showsDivider: Bool = false
    /// Optional tap action for the LABEL area only. It must never cover the
    /// trailing control: a Toggle/Button inside a row-wide onTapGesture fires
    /// twice (control + gesture), so the gesture lives on the text stack and
    /// the trailing control stays a true sibling outside it.
    var onTapLabel: (() -> Void)? = nil
    @ViewBuilder let trailing: Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: UXSpacing.md) {
                RoundedRectangle(cornerRadius: UXRadius.sm)
                    .fill(tint)
                    .frame(width: 26, height: 26)
                    .overlay(
                        Image(systemName: icon)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.white)
                    )

                labelStack

                Spacer(minLength: UXSpacing.sm)

                trailing
            }
            .padding(.horizontal, UXSpacing.lg)
            .padding(.vertical, UXSpacing.md - 2)

            if showsDivider {
                Divider()
                    .padding(.leading, UXSpacing.lg + 26 + UXSpacing.md)
            }
        }
    }

    /// The text column. The label tap (if any) is scoped to this stack so a
    /// tap on the trailing Toggle/Button can never double-fire the action.
    @ViewBuilder
    private var labelStack: some View {
        if let onTapLabel {
            labelText
                .contentShape(Rectangle())
                .onTapGesture(perform: onTapLabel)
        } else {
            labelText
        }
    }

    private var labelText: some View {
        // Titles stay 1 line by contract: dynamic content belongs in the
        // wrapping subtitle, a 1-line title cuts the action ("relaunch…").
        VStack(alignment: .leading, spacing: UXSpacing.xxs) {
            Text(title)
                .font(.body)
                .lineLimit(1)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// PrefRow with a switch toggle; the label area is clickable.
struct PrefToggleRow: View {
    let icon: String
    var tint: Color = UXColors.ember
    let title: String
    var subtitle: String? = nil
    var showsDivider: Bool = false
    /// Honest disabled (vs a switch that silently no-ops): grays the Toggle
    /// AND disarms the label tap.
    var isDisabled: Bool = false
    @Binding var isOn: Bool

    var body: some View {
        PrefRow(icon: icon, tint: tint, title: title, subtitle: subtitle, showsDivider: showsDivider, onTapLabel: isDisabled ? nil : { isOn.toggle() }) {
            Toggle("", isOn: $isOn)
                .toggleStyle(SwitchToggleStyle())
                .labelsHidden()
                .disabled(isDisabled)
        }
        .accessibilityElement(children: .combine)
    }
}

/// PrefRow variant with a full-width slider beneath the title line.
struct PrefSliderRow<SliderContent: View>: View {
    let icon: String
    var tint: Color = UXColors.ember
    let title: String
    var subtitle: String? = nil
    let valueText: String
    var showsDivider: Bool = false
    /// VoiceOver identity for the slider (defaults to the row title) and its
    /// current value. Bare Sliders elsewhere in Settings were invisible to VO.
    var accessibilityLabel: String? = nil
    var accessibilityValue: String? = nil
    @ViewBuilder let slider: SliderContent

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: UXSpacing.sm) {
                HStack(spacing: UXSpacing.md) {
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .fill(tint)
                        .frame(width: 26, height: 26)
                        .overlay(
                            Image(systemName: icon)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.white)
                        )

                    VStack(alignment: .leading, spacing: UXSpacing.xxs) {
                        HStack {
                            Text(title)
                                .font(.body)
                            Spacer()
                            Text(valueText)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.secondary)
                                .monospacedDigit()
                        }
                        if let subtitle {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                slider
                    .padding(.leading, 26 + UXSpacing.md)
                    .accessibilityLabel(accessibilityLabel ?? title)
                    .accessibilityValue(accessibilityValue ?? valueText)
            }
            .padding(.horizontal, UXSpacing.lg)
            .padding(.vertical, UXSpacing.md - 2)

            if showsDivider {
                Divider()
                    .padding(.leading, UXSpacing.lg + 26 + UXSpacing.md)
            }
        }
    }
}

// MARK: - Popover Adaptive Primitives
// Small-popover layout kit: fluid across 200-400pt widths and 80-150%
// text scale with no width conditionals. Row text takes layoutPriority(1),
// trailing actions stay fixed; footers are always two-row so buttons never
// compress mid-word; tall panes cap by popover height with internal scroll.
//
// Layout sources (adapted, not copied):
// - Wrapping chips use the SwiftUI `Layout` protocol two-pass pattern
//   (sizeThatFits + placeSubviews row-wrap loop) as documented by Apple
//   (developer.apple.com/documentation/SwiftUI/Layout) and the production
//   FlowLayout implementations at soarias.com (2026) and MateeDevs/
//   swiftui-flow-layout on GitHub.
// - Row tap scoping follows the nested-Button fix (both fire): trailing
//   actions are true Button siblings and the tap gesture lives on the text
//   column only, see Codemia "Multiple Buttons in a List row" and
//   Lars Richter's borderless-button analysis.
// - ViewThatFits alternatives (Apple docs, HackingWithSwift, Sarunw) were
//   considered for footers but rejected: a fixed two-row footer is
//   deterministic at every width, no measurement duality needed.

/// Wrapping horizontal layout for footer chips and tag rows. Items flow
/// left-to-right and wrap to a new row on overflow; a lone oversized item
/// never forces an endless wrap (placed anyway at row start).
struct PopoverFlowLayout: Layout {
    var horizontalSpacing: CGFloat = UXSpacing.sm
    var verticalSpacing: CGFloat = UXSpacing.xs

    struct Cache {
        var frames: [CGRect] = []
        var totalSize: CGSize = .zero
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        fill(cache: &cache, subviews: subviews, width: width)
        return cache.totalSize
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        if cache.frames.count != subviews.count {
            fill(cache: &cache, subviews: subviews, width: bounds.width)
        }
        for (i, frame) in cache.frames.enumerated() {
            subviews[i].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func fill(cache: inout Cache, subviews: Subviews, width: CGFloat) {
        var frames: [CGRect] = []
        var cursor = CGPoint.zero
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for sv in subviews {
            let size = sv.sizeThatFits(.unspecified)
            if cursor.x + size.width > width, cursor.x > 0 {
                cursor.x = 0
                cursor.y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: cursor, size: size))
            rowHeight = max(rowHeight, size.height)
            cursor.x += size.width + horizontalSpacing
            maxX = max(maxX, cursor.x - horizontalSpacing)
        }
        cache.frames = frames
        cache.totalSize = CGSize(width: maxX, height: cursor.y + rowHeight)
    }
}

/// Padded row container with hover wash and md radius. The tap gesture (if
/// any) must be attached by the caller to the TEXT column only, never the
/// whole HStack, so trailing Buttons can't double-fire the row action.
struct PopoverRowContainer<Content: View>: View {
    var scale: CGFloat = 1
    @ViewBuilder let content: Content
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: UXSpacing.sm) {
            content
        }
        .padding(.horizontal, UXSpacing.lg)
        .padding(.vertical, 6 * scale)
        .background(
            RoundedRectangle(cornerRadius: UXRadius.md)
                .fill(isHovered ? Color.secondary.opacity(0.1) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

/// Two-row footer: row 1 carries the leading Show-all link, row 2 carries
/// the right-aligned action chips. Deterministic at every width, actions
/// never compress mid-word because they always have their own row.
struct PopoverFooterTwoRow<Leading: View, Actions: View>: View {
    var scale: CGFloat = 1
    @ViewBuilder let leading: Leading
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.xs) {
            leading
                .frame(maxWidth: .infinity, alignment: .leading)
            PopoverFlowLayout(horizontalSpacing: UXSpacing.sm, verticalSpacing: UXSpacing.xs) {
                actions
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, UXSpacing.lg)
        .padding(.vertical, UXSpacing.xs)
    }
}

/// Compact footer action: micro type, single line, fixed size so it never
/// compresses mid-word inside a flow row. Real Button (keeps VO traits).
struct PopoverFooterAction: View {
    let title: String
    var tint: Color = .secondary
    var scale: CGFloat = 1
    var help: String = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(UXType.micro(scale))
                .foregroundColor(tint)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, UXSpacing.xs)
                .padding(.vertical, 4 * scale)
                .frame(minHeight: 24 * scale)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(title)
    }
}

/// Compact jump card replacing the 120×120 palette placeholders. Horizontal
/// ~64pt card: 26px tile + 2-line label + one white-pill button. In
/// menu-bar-only mode the card offers "Enable palette & open" instead of a
/// dead disabled button (the tap enables + jumps, see openInPalette) — a
/// disabled primary with no path forward violates the honest-disabled rule.
struct CompactJumpCard: View {
    let symbol: String
    let title: String
    let subtitle: String
    let buttonLabel: String
    var scale: CGFloat = 1
    var paletteEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        HStack(spacing: UXSpacing.sm) {
            ZStack {
                RoundedRectangle(cornerRadius: UXRadius.sm)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .frame(width: 26 * scale, height: 26 * scale)
                Image(systemName: symbol)
                    .font(.system(size: 11 * scale, weight: .medium))
                    .foregroundColor(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(UXType.rowTitle(scale))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(UXType.micro(scale))
                    .fontWeight(.regular)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            Button(paletteEnabled ? buttonLabel : "Enable palette & open", action: action)
                .buttonStyle(UXPrimaryButtonStyle(scale: scale))
                .font(UXType.caption(scale).weight(.medium))
                .fixedSize(horizontal: true, vertical: false)
                .help(paletteEnabled ? "Open in command palette"
                      : "Turns the palette back on and opens this directly")
                .accessibilityLabel(paletteEnabled ? "Open \(title) in command palette"
                                    : "Enable palette and open \(title)")
        }
        .padding(.horizontal, UXSpacing.lg)
        .padding(.vertical, UXSpacing.sm)
        .uxCard()
        .padding(.horizontal, UXSpacing.lg)
        .padding(.vertical, UXSpacing.xs)
    }
}

// MARK: - Undo Delete Toast
/// Single-delete undo banner. Shows while `utilities.undoDeleteLabel` is set
/// (5s expiry); tap restores the deleted clip/snippet/QR/file. Lives at the
/// palette root so it's visible from whichever pane deleted.
struct UndoDeleteBanner: View {
    @ObservedObject var utilities: Utilities

    var body: some View {
        if let label = utilities.undoDeleteLabel {
            Button(action: { utilities.undoLastDelete() }) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 11, weight: .semibold))
                    Text(label)
                        .font(.system(size: 11))
                    Text("Undo")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundColor(UXColors.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: UXRadius.md)
                        .fill(UXColors.surfaceElevated)
                        .overlay(
                            RoundedRectangle(cornerRadius: UXRadius.md)
                                .strokeBorder(UXColors.ember.opacity(0.4), lineWidth: 1)
                        )
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(label). Undo delete.")
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

// MARK: - Paste Notice Banner
/// Why the last clipboard/snippet pick copied instead of pasting
/// (permission missing, Secure Input, target gone). The pick surfaces
/// stay open on a blocked paste so this is seen, and it also rides
/// into the next open after an async abort. Dismiss clears it; the
/// next successful pick clears it too.
struct PasteNoticeBanner: View {
    @ObservedObject var store: Utilities

    var body: some View {
        if let notice = store.pasteNotice {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(UXColors.accentWarning)
                Text(notice)
                    .font(.system(size: 11))
                    .foregroundColor(UXColors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let action = store.pasteNoticeAction {
                    Button(action.buttonTitle) {
                        store.performPasteNoticeAction()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .accessibilityLabel(action.buttonTitle)
                }
                Button {
                    store.dismissPasteNotice()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(UXColors.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss paste notice")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: UXRadius.md)
                    .fill(UXColors.surfaceElevated)
                    .overlay(
                        RoundedRectangle(cornerRadius: UXRadius.md)
                            .strokeBorder(UXColors.accentWarning.opacity(0.45), lineWidth: 1)
                    )
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .combine)
            .task(id: notice) {
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                if !Task.isCancelled, store.pasteNotice == notice {
                    store.clearPasteNotice()
                }
            }
        }
    }
}

// MARK: - Keycap Badge (adaptive)// Thin alias over the shared `KeycapView` renderer with the adaptive
// treatment, so preferences and the palette can never drift apart again.
struct KeycapBadge: View {
    let text: String

    var body: some View {
        KeycapView(text: text, fixedDark: false)
    }
}

// MARK: - App Notifications (UserNotifications)

// Replacement for the deprecated NSUserNotification API (macOS 11+).
// Authorization is requested lazily on first delivery, never at launch ,
// and denials fail silently (the log line is the fallback).
enum AppNotifications {
    /// Tap routing: pomodoro opens the Pomodoro pane, permissions opens
    /// Settings → Permissions, updates opens Settings → About (the single
    /// update home). Clicks used to do nothing.
    enum Category: String {
        case pomodoro = "utilix.pomodoro"
        case permissions = "utilix.permissions"
        case updates = "utilix.updates"
        /// Meeting nudges. Without this the pre-meeting notification was sent
        /// with no category, so tapping it did nothing (audit batch 6).
        case calendar = "utilix.calendar"
    }

    static func send(title: String, body: String, sound: Bool = true,
                     category: Category? = nil) {
        // Central gate for Settings → Show Notifications: individual callers
        // used to ignore the toggle (only Pomodoro checked it).
        guard UserDefaults.standard.object(forKey: "showNotifications") as? Bool ?? true else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                deliver(center, title: title, body: body, sound: sound, category: category)
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted {
                        deliver(center, title: title, body: body, sound: sound, category: category)
                    }
                }
            default:
                break
            }
        }
    }

    private static func deliver(_ center: UNUserNotificationCenter, title: String, body: String, sound: Bool,
                                category: Category? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }
        if let category { content.categoryIdentifier = category.rawValue }
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        center.add(request)
    }
}

// MARK: - Drag-to-Allow (TCC grant affordance)

// Which system list the drag targets. Copy + deep link differ per kind;
// the mechanism (drag own bundle, then toggle) is identical.
enum DragAllowKind {
    case accessibility
    case fullDiskAccess
    case screenRecording
}

/// Pure copy + Settings URL per kind (unit-tested; the view stays thin).
/// macOS forbids programmatic TCC writes, so every string names the two
/// manual steps honestly: drag in, then toggle ON.
struct DragAllowCopy {
    let kind: DragAllowKind

    var headline: String {
        switch kind {
        case .accessibility: return "Drag Utilix into the list, then toggle ON"
        case .fullDiskAccess: return "Drag Utilix into the list, then toggle ON"
        case .screenRecording: return "Drag Utilix into the list, then toggle ON"
        }
    }

    var footnote: String {
        switch kind {
        case .accessibility:
            return "Locked? Click 🔒 first. Grants bind to /Applications/Utilix.app."
        case .fullDiskAccess:
            return "Missing from the list? Click + and pick Utilix in /Applications."
        case .screenRecording:
            return "Fresh grants can read denied for a beat, wait, then re-check."
        }
    }

    var settingsURLString: String {
        switch kind {
        case .accessibility:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .fullDiskAccess:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        case .screenRecording:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        }
    }
}

/// ChatGPT-style grant card: draggable app icon + instruction + Open
/// Settings + live grant status. Placed in the onboarding wizard, the
/// Permissions tab, and inline refusal rows (compact).
struct DragToAllowView: View {
    let kind: DragAllowKind
    /// Current grant state, polled by the parent (2s while visible is the
    /// convention, see PermissionWatch). Pure read, never prompts.
    var isGranted: Bool
    var compact: Bool = false
    var onOpenSettings: (() -> Void)? = nil

    private var copy: DragAllowCopy { DragAllowCopy(kind: kind) }
    private var iconSize: CGFloat { compact ? 28 : 48 }

    var body: some View {
        HStack(spacing: compact ? 8 : 12) {
            // The app bundle itself is the drag payload (file-URL promise);
            // System Settings accepts the drop into TCC lists.
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: iconSize, height: iconSize)
                .cornerRadius(iconSize / 5)
                .draggable(Bundle.main.bundleURL)
                .help("Drag Utilix into the System Settings list")
                .accessibilityLabel("Drag Utilix app icon into System Settings")

            VStack(alignment: .leading, spacing: 2) {
                if isGranted {
                    Label("Access granted", systemImage: "checkmark.circle.fill")
                        .font(.system(size: compact ? 11 : 12, weight: .semibold))
                        .foregroundColor(UXStatus.active)
                } else {
                    Text(copy.headline)
                        .font(.system(size: compact ? 11 : 12, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(2)
                    Text(copy.footnote)
                        .font(.system(size: compact ? 10 : 11))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !isGranted {
                Button("Open Settings") {
                    if let action = onOpenSettings {
                        action()
                    } else if let url = URL(string: copy.settingsURLString) {
                        NSWorkspace.shared.open(url)
                    }
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(UXColors.ember)
                .buttonStyle(.plain)
                .help("Open the matching System Settings pane")
            }
        }
        .padding(compact ? 8 : 12)
        .background(
            RoundedRectangle(cornerRadius: UXRadius.md)
                .fill(isGranted ? UXStatus.active.opacity(0.1) : UXColors.adaptiveCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: UXRadius.md)
                .strokeBorder(isGranted ? UXStatus.active.opacity(0.4) : UXColors.adaptiveBorder, lineWidth: 1)
        )
    }
}
