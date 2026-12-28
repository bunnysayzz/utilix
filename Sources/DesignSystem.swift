import SwiftUI
import AppKit

// MARK: - Raycast-Inspired Design System
// Dark-mode-first, keyboard-centric, fast and minimal.
// Colors based on Raycast's surface ladder:
//   Canvas: #07080A → Surface: #0D0D0D → Elevated: #101111 → Overlay: #1A1A1A

// MARK: - Color Palette
struct UXColors {
    // Surface ladder (Raycast-style dark hierarchy) for the fixed-dark
    // chrome (palette + WebChat cards): near-black by identity, always.
    static let canvas         = Color(hex: "#07080A")
    static let surface        = Color(hex: "#0D0D0D")
    static let surfaceElevated = Color(hex: "#141516")
    static let surfaceOverlay = Color(hex: "#1A1B1D")
    static let surfaceHover   = Color(hex: "#1F2123")
    static let surfaceSelected = Color(hex: "#252729")

    // Borders
    static let border         = Color(hex: "#242728")
    static let borderSubtle   = Color(hex: "#1C1D1F")
    static let borderFocus    = Color(hex: "#3B82F6")

    // Text (fixed-dark chrome: minimums keep 9-10pt secondary text legible)
    static let textPrimary    = Color.white.opacity(0.95)
    static let textSecondary  = Color.white.opacity(0.60)
    static let textTertiary   = Color.white.opacity(0.45)
    static let textMuted      = Color.white.opacity(0.28)

    /// Adaptive card for the system-colored surfaces (popover, Settings):
    /// near-black in Dark Mode, white in Light (fixed-dark tokens strand
    /// white-on-near-black cards in Light — the stranded-card bug class).
    /// One token, every card that used surfaceOverlay/surfaceElevated in an
    /// adaptive surface migrates here.
    static let adaptiveCard   = Color(nsColor: .controlBackgroundColor)
    /// Same for hairlines: fixed #242728 vanishes on white, this follows
    /// the appearance like every other system surface.
    static let adaptiveBorder = Color(nsColor: .separatorColor)
    
    // Accents
    static let accentPrimary  = Color(hex: "#FF6363")  // Warm red
    static let accentSecondary = Color(hex: "#3B82F6") // Blue
    static let accentTertiary = Color(hex: "#8B5CF6")  // Purple/AI
    static let accentSuccess  = Color(hex: "#22C55E")  // Green
    static let accentWarning  = Color(hex: "#F59E0B")  // Amber
    static let accentDanger   = Color(hex: "#EF4444")  // Red danger

    // MARK: Brand accent, “ember”
    // Single-accent discipline: chrome stays monochrome, saturated color is
    // reserved for primary actions, selection, and tiny status moments.
    // accentPrimary is the anchor; these are the derived brand tokens.
    static let ember          = accentPrimary
    static let emberDeep      = Color(hex: "#E23D3D")
    static let emberSoft      = accentPrimary.opacity(0.14)   // wash behind primary actions
    static let emberGradient  = LinearGradient(colors: [ember, emberDeep], startPoint: .topLeading, endPoint: .bottomTrailing)
    // Status colors stay semantic but quiet: tinted pill + full-strength dot.
    static let statusGreenSoft  = accentSuccess.opacity(0.14)
    static let statusAmberSoft  = accentWarning.opacity(0.14)
    static let statusRedSoft    = accentDanger.opacity(0.14)
    static let statusBlueSoft   = accentSecondary.opacity(0.14)
    
    // Glass
    static let glassFill      = Color.white.opacity(0.04)
    static let glassBorder    = Color.white.opacity(0.08)
    
    // Legacy aliases
    static let backgroundPrimary = canvas
    static let backgroundSecondary = surface
    static let backgroundElevated = surfaceElevated
}

// MARK: - Layout Constants
struct UXLayout {
    // Palette dimensions, generous to avoid cutoff
    static let paletteWidth: CGFloat = 700
    static let paletteMinHeight: CGFloat = 520
    static let paletteMaxHeight: CGFloat = 520  // Same as min, no resize on AI toggle
    static let paletteCornerRadius: CGFloat = 12
    
    // Vertical position (38% from top, golden ratio)
    static let paletteVerticalRatio: CGFloat = 0.38
    
    // Search bar
    static let searchBarHeight: CGFloat = 52
    static let searchBarCornerRadius: CGFloat = 0 // No separate radius, flush with palette
    
    // Result rows
    static let resultRowHeight: CGFloat = 44
    static let resultRowCornerRadius: CGFloat = 8
    static let resultRowIconSize: CGFloat = 14
    
    // Chat bubbles
    static let chatBubbleMaxWidth: CGFloat = 520
    static let chatBubbleCornerRadius: CGFloat = 12
    
    // Spacing scale
    static let spacingXS: CGFloat = 4
    static let spacingS: CGFloat = 6
    static let spacingSM: CGFloat = 8
    static let spacingMD: CGFloat = 12
    static let spacingLG: CGFloat = 16
    static let spacingXL: CGFloat = 24
}

// MARK: - Typography (Inter-inspired)
struct UXFont {
    static func title() -> Font {
        .system(size: 18, weight: .bold, design: .default)
    }
    static let titleTracking: CGFloat = -0.3
    
    static func heading() -> Font {
        .system(size: 13, weight: .semibold, design: .default)
    }
    static func body() -> Font {
        .system(size: 13, weight: .medium, design: .default)
    }
    static func caption() -> Font {
        .system(size: 11, weight: .regular, design: .default)
    }
    static func shortcut() -> Font {
        .system(size: 10, weight: .medium, design: .monospaced)
    }
    static func mono() -> Font {
        .system(size: 11, weight: .regular, design: .monospaced)
    }
    static func searchInput() -> Font {
        .system(size: 18, weight: .regular, design: .default)
    }
    /// Uppercase micro-label: 10pt semibold, wide tracking. The fastest way a
    /// dark chrome UI stops feeling default, pair with .textCase(.uppercase).
    static func microLabel() -> Font {
        .system(size: 10, weight: .semibold, design: .default)
    }
    static let microLabelTracking: CGFloat = 1.2
    /// Chat transcript body, regular weight for long-form reading.
    static func chatBody() -> Font {
        .system(size: 13, weight: .regular, design: .default)
    }

    // MARK: Pane ramp (command palette utility panes)
    // The palette is dark chrome, so its panes use `UXFont`, not `UXType`
    // (which threads the popover's text scale through adaptive surfaces).
    // A pane may only use the rungs here plus the styles above; when a pane
    // wants a new size it gets added here, never written into the view. That
    // is the whole point: the palette stopped hand-writing 15 sizes.
    /// Pane headline: the utility's own name, one per pane.
    static func paneTitle() -> Font {
        .system(size: 16, weight: .semibold, design: .default)
    }
    /// Smallest rung: dense row metadata. The type floor, never below.
    static func micro() -> Font {
        .system(size: 10, weight: .regular, design: .default)
    }
    /// Emphasised caption: chip and small-button labels.
    static func captionEmphasis() -> Font {
        .system(size: 11, weight: .semibold, design: .default)
    }
    /// Standalone icon glyph inside a pane (hero circles use `paneHeroIcon`,
    /// which derives its own size from the circle diameter).
    static func paneGlyph() -> Font {
        .system(size: 26, weight: .regular, design: .default)
    }
    /// Icon sitting beside a pane or section title.
    static func headerGlyph() -> Font {
        .system(size: 20, weight: .medium, design: .default)
    }
    /// Workhorse pane copy: secondary lines, row bodies, hints.
    static func paneBody() -> Font {
        .system(size: 12, weight: .regular, design: .default)
    }
    /// Emphasised pane copy: row titles, chip labels, values.
    static func paneEmphasis() -> Font {
        .system(size: 12, weight: .semibold, design: .default)
    }
    /// Numeric value a pane leads with (counters, timers, percentages).
    static func metric() -> Font {
        .system(size: 22, weight: .semibold, design: .rounded)
    }
    /// Monospaced metric: addresses, hashes, identifiers.
    static func metricMono() -> Font {
        .system(size: 20, weight: .semibold, design: .monospaced)
    }
    /// The one large number a pane may lead with (battery, big counters).
    static func display() -> Font {
        .system(size: 36, weight: .bold, design: .rounded)
    }
    /// Value inside a stat box.
    static func statValue() -> Font {
        .system(size: 14, weight: .semibold, design: .rounded)
    }
}

// MARK: - Radius Scale
// One rule for the whole app: badges/keycaps xs, chips/nested sm, cards/rows md, tiles/windows/bubbles lg.
struct UXRadius {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 6
    static let md: CGFloat = 8
    static let lg: CGFloat = 12
}

// MARK: - Spacing Scale (8pt grid)
struct UXSpacing {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16   // popover content gutter
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24  // preferences section spacing
}

// MARK: - Semantic Status Colors (adaptive light/dark)
// Meaning-based colors for the adaptive surfaces (popover, preferences).
// System colors track appearance and accessibility settings.
struct UXStatus {
    static let active  = Color(nsColor: .systemGreen)
    static let warning = Color(nsColor: .systemOrange)
    static let danger  = Color(nsColor: .systemRed)
    static let info    = Color(nsColor: .systemBlue)
    static let ai      = Color(nsColor: .systemPurple)
}

// MARK: - Adaptive Type Ramp (popover + preferences)
// Strict ramp for the adaptive surfaces. `scale` threads the user's
// text-scale preference through every size uniformly.
struct UXType {
    static func sectionTitle(_ scale: CGFloat = 1) -> Font {
        .system(size: 13 * scale, weight: .semibold)
    }
    static func rowTitle(_ scale: CGFloat = 1) -> Font {
        .system(size: 12 * scale, weight: .medium)
    }
    static func body(_ scale: CGFloat = 1) -> Font {
        .system(size: 12 * scale, weight: .regular)
    }
    static func caption(_ scale: CGFloat = 1) -> Font {
        .system(size: 11 * scale, weight: .regular)
    }
    static func label(_ scale: CGFloat = 1) -> Font {
        .system(size: 10 * scale, weight: .medium)
    }
    static func micro(_ scale: CGFloat = 1) -> Font {
        .system(size: 10 * scale, weight: .medium)
    }
    static func stat(_ scale: CGFloat = 1) -> Font {
        .system(size: 16 * scale, weight: .semibold, design: .rounded)
    }
}

// MARK: - Animations
struct UXAnimation {
    static let snappy = Animation.spring(response: 0.25, dampingFraction: 0.85)
    static let gentle = Animation.easeOut(duration: 0.2)
    static let bouncy = Animation.spring(response: 0.3, dampingFraction: 0.7)
    static let interactive = Animation.easeOut(duration: 0.12)
    static let pulse = Animation.easeInOut(duration: 1.0).repeatForever(autoreverses: true)
    static let spin = Animation.linear(duration: 1.0).repeatForever(autoreverses: false)
    /// Pager page-settle physics (palette Search ⇄ AI swipe). Kept here so
    /// the swipe feel can't drift from the rest of the motion language.
    /// Stiffer than the old 0.34/0.9: the strip carries two always-alive
    /// panes, and the softer spring read as lag on the settle.
    static let pageSettle = Animation.spring(response: 0.28, dampingFraction: 0.92)
}

// MARK: - View Modifiers

/// Glass card background for result rows
struct GlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat
    var isSelected: Bool
    var isHovered: Bool
    
    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(backgroundColor)
            )
    }
    
    private var backgroundColor: Color {
        if isSelected {
            return UXColors.surfaceSelected
        } else if isHovered {
            return UXColors.surfaceHover
        }
        return Color.clear
    }
}

extension View {
    func glassCard(cornerRadius: CGFloat = 8, isSelected: Bool = false, isHovered: Bool = false) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius, isSelected: isSelected, isHovered: isHovered))
    }
}

// MARK: - Pane Field
/// One chrome for every inline text field/editor inside palette panes
/// (snippet form, QR composer): surfaceOverlay fill so it reads against
/// both surface and surfaceElevated cards, hairline border, sm radius.
struct PaneFieldModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(8)
            .background(RoundedRectangle(cornerRadius: UXRadius.sm).fill(UXColors.surfaceOverlay))
            .overlay(RoundedRectangle(cornerRadius: UXRadius.sm).strokeBorder(UXColors.border, lineWidth: 1))
    }
}

extension View {
    func paneField() -> some View {
        modifier(PaneFieldModifier())
    }
}

// MARK: - Selection Bar
// Ember selection cue: a slim leading bar on the active result row. Selection
// is the one place saturated chrome color is allowed, so the bar reads as
// deliberate rather than decorative.
extension View {
    @ViewBuilder
    func uxSelectionBar(_ visible: Bool, color: Color = UXColors.ember) -> some View {
        overlay(alignment: .leading) {
            if visible {
                // No glow shadow (chrome shadow ban): the 2.5px bar is the
                // premium cue by shape + color, not by blur.
                Capsule()
                    .fill(color)
                    .frame(width: 2.5, height: 15)
                    .padding(.leading, 5)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
    }
}

// MARK: - Color Hex Extension
extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let r, g, b: Double
        switch hex.count {
        case 6:
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
        case 8:
            r = Double((int >> 24) & 0xFF) / 255.0
            g = Double((int >> 16) & 0xFF) / 255.0
            b = Double((int >> 8) & 0xFF) / 255.0
        default:
            r = 0; g = 0; b = 0
        }
        self.init(red: r, green: g, blue: b)
    }
    
    /// UInt32 hex initializer (backward compatibility)
    init(hex value: UInt32) {
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

// MARK: - Keycap View (Keyboard shortcut badge)
// Single keycap renderer for the whole app. `fixedDark` serves the
// always-dark palette (gradient fill, hairline border); `false` serves
// adaptive surfaces like preferences (system fill, separator border).
struct KeycapView: View {
    let text: String
    var isAccent: Bool = false
    var fixedDark: Bool = true
    
    var body: some View {
        Text(text)
            .font(UXFont.shortcut())
            .foregroundColor(foregroundColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: UXRadius.sm)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: UXRadius.sm)
                    .strokeBorder(strokeColor, lineWidth: fixedDark ? 0.5 : 1)
            )
    }

    private var foregroundColor: Color {
        if fixedDark {
            return isAccent ? UXColors.accentTertiary : UXColors.textTertiary
        }
        return .secondary
    }

    private var fill: some ShapeStyle {
        if fixedDark {
            return AnyShapeStyle(LinearGradient(
                colors: [Color(hex: "#18191C"), Color(hex: "#0F1012")],
                startPoint: .top, endPoint: .bottom
            ))
        }
        return AnyShapeStyle(Color(nsColor: .controlBackgroundColor))
    }

    private var strokeColor: Color {
        fixedDark ? UXColors.borderSubtle : Color(nsColor: .separatorColor)
    }
}

// MARK: - NSVisualEffectView (for behind-window blur)
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .active
    var cornerRadius: CGFloat = UXLayout.paletteCornerRadius
    
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.masksToBounds = true
        return view
    }
    
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
        nsView.layer?.cornerRadius = cornerRadius
    }
}
