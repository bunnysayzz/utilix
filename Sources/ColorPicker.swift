import SwiftUI
import AppKit

// MARK: - Color Picker Pane
// Pick any color on screen with the system eyedropper (no permissions
// needed), see it live as a swatch with HEX/RGB values, and copy either
// format with one click. Every pick lands in a persistent history (also
// reachable from Utilities.statusText) so team accents and brand colors
// survive relaunches.

struct ColorPickerPane: View {
    @ObservedObject var utilities: Utilities
    var compact: Bool = false
    /// Palette Enter-key trigger (Pick from Screen). Popover passes nil.
    var primaryActionToken: Binding<Int>? = nil

    @State private var selectedHex: String?
    @State private var copiedHex: String?
    @State private var isSampling = false
    @State private var flashTask: DispatchWorkItem?
    @State private var showingClearConfirm = false
    @State private var newPaletteName = ""
    @State private var paletteError: String?
    @State private var palettePendingDelete: UUID?

    var body: some View {
        VStack(spacing: compact ? 10 : 14) {
            // Hero swatch of the current/last picked color.
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: UXRadius.lg)
                    .fill(currentColor)
                    .frame(height: compact ? 54 : 84)
                    .overlay(
                        RoundedRectangle(cornerRadius: UXRadius.lg)
                            .strokeBorder(UXColors.border, lineWidth: 1)
                    )

                if currentColor != .clear {
                    // Copy targets appear over the swatch on hover-free basis:
                    // always visible but subtle, so the swatch stays scannable.
                    HStack(spacing: 6) {
                        copyChip("HEX", currentHex)
                        copyChip("RGB", currentRGB)
                    }
                    .padding(8)
                }
            }

            // Main actions
            HStack(spacing: 10) {
                Button(action: sampleFromScreen) {
                    HStack(spacing: 6) {
                        Image(systemName: "eyedropper.halffull")
                        Text("Pick from Screen")
                    }
                    .font(compact ? UXFont.captionEmphasis() : UXFont.paneEmphasis())
                }
                .buttonStyle(UXPrimaryButtonStyle())
                .disabled(isSampling)

                if !utilities.colorPickerHistory.isEmpty {
                    Button(action: { showingClearConfirm = true }) {
                        Text("Clear History")
                            .font(compact ? UXFont.microLabel() : UXFont.captionEmphasis())
                            .foregroundColor(UXColors.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .confirmationDialog(
                        "Clear color history?",
                        isPresented: $showingClearConfirm,
                        titleVisibility: .visible
                    ) {
                        Button("Clear History", role: .destructive) {
                            utilities.clearColorHistory()
                            selectedHex = nil
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Your \(utilities.colorPickerHistory.count) saved colors will be removed.")
                    }
                }

                Spacer()

                if currentColor != .clear {
                    Text(readoutLine)
                        .font(compact ? UXFont.shortcut() : UXFont.mono())
                        .foregroundColor(UXColors.textTertiary)
                        .lineLimit(1)
                }
            }

            // History grid
            if !utilities.colorPickerHistory.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Recent")
                            .font(UXFont.microLabel())
                            .foregroundColor(UXColors.textTertiary)
                        Text("Click to copy HEX")
                            .font(UXFont.micro())
                            .foregroundColor(UXColors.textMuted)
                        Spacer()
                    }

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: compact ? 8 : 10), spacing: 6) {
                        ForEach(utilities.colorPickerHistory, id: \.self) { hex in
                            historySwatch(hex)
                        }
                    }
                }
            } else if currentColor == .clear {
                Text("Pick any pixel on your screen to copy its color")
                    .font(compact ? UXFont.micro() : UXFont.caption())
                    .foregroundColor(UXColors.textMuted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }

            // Contrast check (ColorIntel engine): WCAG ratio of the current
            // color against black/white + the readable-side fix. Nil-safe:
            // hidden until a color is picked, never zeros.
            if let contrast = contrastLine {
                HStack(spacing: 6) {
                    Image(systemName: "circle.lefthalf.filled")
                        .font(UXFont.micro())
                        .foregroundColor(.secondary)
                    Text(contrast)
                        .font(compact ? UXFont.shortcut() : UXFont.mono())
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Copy fix") {
                        utilities.copyToClipboard(contrastFixHex ?? currentHex, addToHistory: false)
                    }
                    .font(compact ? UXFont.microLabel() : UXFont.captionEmphasis())
                    .foregroundColor(UXColors.ember)
                    .buttonStyle(.plain)
                    .help("Copy the readable-side color (black or white)")
                    .accessibilityLabel("Copy readable text color for \(currentHex)")
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Contrast \(contrast)")
            }

            // Colour-blind rendering (ColorIntel engine, audit CP1): the
            // Machado matrices shipped with no way to reach them. Shows what
            // the picked colour looks like to the three common dichromacies;
            // tapping a rendition copies its hex.
            if let hex = selectedHex {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("Colour-blind check")
                            .font(UXFont.microLabel())
                            .foregroundColor(UXColors.textTertiary)
                        Text("Tap to copy")
                            .font(UXFont.micro())
                            .foregroundColor(UXColors.textMuted)
                        Spacer()
                    }
                    HStack(spacing: 6) {
                        ForEach(ColorIntel.BlindnessKind.allCases, id: \.rawValue) { kind in
                            blindnessSwatch(hex: hex, kind: kind)
                        }
                    }
                }
            }

            palettesSection
        }
        .onDisappear { flashTask?.cancel() }
        .onChange(of: primaryActionToken?.wrappedValue ?? -1) { _ in
            if primaryActionToken != nil {
                sampleFromScreen()
            }
        }
    }

    // MARK: State helpers

    private var currentColor: Color {
        guard let hex = selectedHex else { return .clear }
        return Self.color(fromHex: hex)
    }

    private var currentHex: String {
        selectedHex ?? "#000000"
    }

    private var currentRGB: String {
        guard let c = Self.components(ofHex: currentHex) else { return "rgb(0, 0, 0)" }
        if c.a < 0.999 {
            return "rgba(\(c.r), \(c.g), \(c.b), \(String(format: "%.2f", c.a)))"
        }
        return "rgb(\(c.r), \(c.g), \(c.b))"
    }

    /// Hex · RGB, plus the alpha percentage when the pick is translucent
    /// (audit CP3: the picked alpha was thrown away with no mention).
    private var readoutLine: String {
        guard let c = Self.components(ofHex: currentHex), c.a < 0.999 else {
            return "\(currentHex)  ·  \(currentRGB)"
        }
        return "\(currentHex)  ·  \(currentRGB)  ·  \(Int((c.a * 100).rounded()))% alpha"
    }

    /// "7.0:1 · AA + AAA" style line + the readable-side fix hex. Nil until
    /// a color is picked (the pane hides the row instead of showing zeros).
    private var contrastLine: String? {
        guard let hex = selectedHex,
              let bg = ColorIntel.parse(hex) else { return nil }
        let black = RGBColor(r: 0, g: 0, b: 0)
        let white = RGBColor(r: 1, g: 1, b: 1)
        let v = ColorIntel.contrast(bg, ColorIntel.bestTextColor(on: bg) == black ? black : white)
        var badges: [String] = []
        if v.aaaNormal { badges.append("AAA") } else if v.aaNormal { badges.append("AA") }
        else if v.aaLarge { badges.append("AA-large") } else { badges.append("Fail") }
        let ratio = String(format: "%.1f:1", v.ratio)
        // Contrast is defined for opaque fills; say so rather than reporting a
        // ratio for a colour the user cannot see on its own.
        if let c = Self.components(ofHex: hex), c.a < 0.999 {
            return "\(ratio) · \(badges.joined()) text at 100% alpha"
        }
        return "\(ratio) · \(badges.joined()) text"
    }

    /// "#000000" or "#FFFFFF", whichever reads on the current color.
    private var contrastFixHex: String? {
        guard let hex = selectedHex,
              let bg = ColorIntel.parse(hex) else { return nil }
        return ColorIntel.bestTextColor(on: bg).hex
    }

    private func sampleFromScreen() {
        guard !isSampling else { return }
        isSampling = true
        // macOS 12+ system eyedropper. No permission prompt required.
        NSColorSampler().show { color in
            isSampling = false
            guard let color = color else { return }
            let hex = Self.hexString(of: color)
            selectedHex = hex
            utilities.addColorToHistory(hex)
        }
    }

    /// #RRGGBB from any color space, clamped to sRGB like browsers do, with the
    /// alpha pair kept when the sampled pixel is translucent (#RRGGBBAA). The
    /// alpha used to be dropped, so a translucent pick read as solid in the
    /// swatch, both chips, the history and the clipboard (audit CP3).
    static func hexString(of color: NSColor) -> String {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        let r = Int(round(srgb.redComponent * 255))
        let g = Int(round(srgb.greenComponent * 255))
        let b = Int(round(srgb.blueComponent * 255))
        let a = srgb.alphaComponent
        if a < 0.999 {
            return String(format: "#%02X%02X%02X%02X", r, g, b, Int(round(a * 255)))
        }
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// #RRGGBB / #RRGGBBAA → components (alpha 1 when absent). Nil on junk.
    static func components(ofHex hex: String) -> (r: Int, g: Int, b: Int, a: Double)? {
        let digits = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard digits.count == 6 || digits.count == 8, let v = UInt64(digits, radix: 16) else { return nil }
        let hasAlpha = digits.count == 8
        return (r: Int((v >> (hasAlpha ? 24 : 16)) & 0xFF),
                g: Int((v >> (hasAlpha ? 16 : 8)) & 0xFF),
                b: Int((v >> (hasAlpha ? 8 : 0)) & 0xFF),
                a: hasAlpha ? Double(v & 0xFF) / 255 : 1)
    }

    /// SwiftUI colour for a hex string, alpha included: the app-wide
    /// `Color(hex:)` drops the alpha pair, which would render a translucent
    /// pick as if it were solid.
    static func color(fromHex hex: String) -> Color {
        guard let c = components(ofHex: hex) else { return Color(hex: hex) }
        return Color(.sRGB, red: Double(c.r) / 255, green: Double(c.g) / 255,
                     blue: Double(c.b) / 255, opacity: c.a)
    }

    private func historySwatch(_ hex: String) -> some View {
        let isCopied = copiedHex == hex
        return Button(action: {
            selectedHex = hex
            utilities.copyToClipboard(hex)
            flashCopied(hex)
        }) {
            ZStack {
                RoundedRectangle(cornerRadius: UXRadius.xs)
                    .fill(Self.color(fromHex: hex))
                    .frame(height: 24)
                    .overlay(
                        RoundedRectangle(cornerRadius: UXRadius.xs)
                            .strokeBorder(UXColors.border.opacity(0.6), lineWidth: 1)
                    )
                if isCopied {
                    // No shadow: the white check on the swatch reads on its
                    // own at 10pt bold (chrome shadow ban).
                    Image(systemName: "checkmark")
                        .font(UXFont.microLabel())
                        .foregroundColor(.white)
                }
            }
            // 24px floor for icon-only targets (was 22 in compact).
            .frame(minWidth: 24, minHeight: 24)
        }
        .buttonStyle(.plain)
        .help("Copy \(hex)")
        .accessibilityLabel("Copy color \(hex)")
    }

    /// Monochrome copy chip: white on a dark scrim so it reads over any
    /// swatch color; success green only for the copied flash.
    private func copyChip(_ label: String, _ value: String) -> some View {
        let isCopied = copiedHex == value
        return Button(action: {
            utilities.copyToClipboard(value)
            flashCopied(value)
        }) {
            HStack(spacing: 4) {
                if isCopied {
                    Image(systemName: "checkmark")
                }
                Text(isCopied ? "Copied" : label)
            }
            .font(UXFont.microLabel())
            .foregroundColor(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(isCopied ? UXColors.accentSuccess : Color.black.opacity(0.55)))
        }
        .buttonStyle(.plain)
        .help("Copy \(value)")
        .accessibilityLabel("Copy \(value)")
    }

    private func flashCopied(_ value: String) {
        withAnimation(UXAnimation.snappy) {
            copiedHex = value
        }
        flashTask?.cancel()
        let task = DispatchWorkItem {
            withAnimation(UXAnimation.snappy) {
                copiedHex = nil
            }
        }
        flashTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: task)
    }

    // MARK: - Colour-blind check (audit CP1)

    /// One simulated rendition (Protan / Deutan / Tritan) of the picked colour.
    private func blindnessSwatch(hex: String, kind: ColorIntel.BlindnessKind) -> some View {
        let simulated = ColorIntel.parse(hex).map { ColorIntel.simulate($0, kind).hex } ?? hex
        let isCopied = copiedHex == simulated
        return Button(action: {
            utilities.copyToClipboard(simulated, addToHistory: false)
            flashCopied(simulated)
        }) {
            VStack(spacing: 3) {
                ZStack {
                    RoundedRectangle(cornerRadius: UXRadius.xs)
                        .fill(Color(hex: simulated))
                        .frame(height: 22)
                        .overlay(
                            RoundedRectangle(cornerRadius: UXRadius.xs)
                                .strokeBorder(UXColors.border.opacity(0.6), lineWidth: 1)
                        )
                    if isCopied {
                        Image(systemName: "checkmark")
                            .font(UXFont.microLabel())
                            .foregroundColor(.white)
                    }
                }
                Text(isCopied ? "Copied" : kind.label)
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textMuted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Copy the \(kind.label) rendition \(simulated)")
        .accessibilityLabel("Copy \(kind.label) rendition \(simulated)")
    }

    // MARK: - Palettes (audit CP2)

    private var canCreatePalette: Bool {
        !newPaletteName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    private var palettesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Palettes")
                    .font(UXFont.microLabel())
                    .foregroundColor(UXColors.textTertiary)
                Text("Named sets, CSS export")
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textMuted)
                Spacer()
            }

            ForEach(utilities.colorPalettes) { palette in
                paletteRow(palette)
            }

            HStack(spacing: 6) {
                TextField("New palette name", text: $newPaletteName)
                    .textFieldStyle(.roundedBorder)
                    .font(UXFont.caption())
                    .frame(maxWidth: 170)
                    .onSubmit { createPalette() }
                    .accessibilityLabel("New palette name")
                Button("Create") { createPalette() }
                    .font(UXFont.captionEmphasis())
                    .foregroundColor(canCreatePalette ? UXColors.ember : UXColors.textMuted)
                    .buttonStyle(.plain)
                    .disabled(!canCreatePalette)
                if !utilities.colorPickerHistory.isEmpty {
                    Button("From history") { createPaletteFromHistory() }
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                        .buttonStyle(.plain)
                        .help("Create a palette holding every colour in Recent")
                }
                Spacer()
            }
            .frame(minHeight: 24)

            if let paletteError {
                Text(paletteError)
                    .font(UXFont.micro())
                    .foregroundColor(UXStatus.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .confirmationDialog(
            "Delete this palette?",
            isPresented: Binding(get: { palettePendingDelete != nil },
                                 set: { if !$0 { palettePendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let id = palettePendingDelete { utilities.deleteColorPalette(id) }
                palettePendingDelete = nil
            }
            Button("Cancel", role: .cancel) { palettePendingDelete = nil }
        } message: {
            Text("The colours stay in Recent; only the named set is removed.")
        }
    }

    private func paletteRow(_ palette: ColorPalette) -> some View {
        HStack(spacing: 6) {
            Text(palette.name)
                .font(UXFont.captionEmphasis())
                .foregroundColor(UXColors.textPrimary)
                .lineLimit(1)
            Text("\(palette.hexes.count)")
                .font(UXFont.micro())
                .foregroundColor(UXColors.textMuted)
            HStack(spacing: 2) {
                ForEach(palette.hexes.prefix(8), id: \.self) { hex in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Self.color(fromHex: hex))
                        .frame(width: 10, height: 10)
                }
            }
            Spacer()
            Button("Copy CSS") { copyPaletteCSS(palette) }
                .font(UXFont.microLabel())
                .foregroundColor(UXColors.textSecondary)
                .buttonStyle(.plain)
                .disabled(palette.hexes.isEmpty)
                .help("Copy this palette as CSS variables")
            Button("Add current") { addCurrentToPalette(palette) }
                .font(UXFont.micro())
                .foregroundColor(UXColors.textSecondary)
                .buttonStyle(.plain)
                .disabled(selectedHex == nil)
                .help("Add the picked colour to this palette")
            Button {
                palettePendingDelete = palette.id
            } label: {
                Image(systemName: "trash")
                    .font(UXFont.caption())
                    .foregroundColor(UXColors.textSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Delete this palette")
            .accessibilityLabel("Delete palette \(palette.name)")
        }
        .padding(.vertical, 2)
        .frame(minHeight: 24)
    }

    private func createPalette() {
        if utilities.createColorPalette(named: newPaletteName) {
            newPaletteName = ""
            paletteError = nil
        } else {
            paletteError = "That name is empty or already used."
        }
    }

    private func createPaletteFromHistory() {
        let typed = newPaletteName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = typed.isEmpty
            ? "Picked \(Date().formatted(date: .abbreviated, time: .shortened))"
            : typed
        if utilities.createColorPaletteFromHistory(named: name) {
            newPaletteName = ""
            paletteError = nil
            AppNotifications.send(title: name,
                                  body: "Palette saved from \(utilities.colorPickerHistory.count) recent colours.",
                                  sound: false)
        } else {
            paletteError = "That name is already used."
        }
    }

    private func copyPaletteCSS(_ palette: ColorPalette) {
        guard !palette.hexes.isEmpty else { return }
        let prefix = palette.name.lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" }
        utilities.copyToClipboard(palette.cssVariables(prefix: prefix.isEmpty ? "palette" : prefix),
                                  addToHistory: false)
        AppNotifications.send(title: palette.name, body: "CSS variables copied.", sound: false)
    }

    private func addCurrentToPalette(_ palette: ColorPalette) {
        guard let hex = selectedHex else { return }
        let added = utilities.addColor(hex, toPalette: palette.id)
        AppNotifications.send(title: palette.name,
                              body: added ? "\(hex) added." : "\(hex) is already in this palette.",
                              sound: false)
    }
}
