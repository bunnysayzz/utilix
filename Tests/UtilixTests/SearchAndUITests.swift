import Foundation
import AppKit
import SwiftUI
#if DEBUG
@testable import UtilixCore

func runSearchAndUITests() {

    // MARK: Fuzzy matching

    T.run("fuzzy match: exact") {
        T.expect(SearchMatching.fuzzyMatch("trash", "trash"))
    }

    T.run("fuzzy match: subsequence") {
        T.expect(SearchMatching.fuzzyMatch("kpawk", "keep awake"))
        T.expect(SearchMatching.fuzzyMatch("clip", "clipboard history"))
    }

    T.run("fuzzy match: non-match and ordering") {
        T.expectFalse(SearchMatching.fuzzyMatch("xyz", "keep awake"))
        T.expectFalse(SearchMatching.fuzzyMatch("awakek", "keep awake"), "order matters")
    }

    T.run("fuzzy match: empty query matches everything") {
        T.expect(SearchMatching.fuzzyMatch("", "anything"))
        T.expect(SearchMatching.fuzzyMatch("", ""))
    }

    T.run("fuzzy match: query longer than text fails") {
        T.expectFalse(SearchMatching.fuzzyMatch("abc", "ab"))
    }

    // MARK: Edge glow configuration

    T.run("edge glow width mapping") {
        T.expectEqual(EdgeGlowWidth.thin.thickness, 4)
        T.expectEqual(EdgeGlowWidth.medium.thickness, 8)
        T.expectEqual(EdgeGlowWidth.thick.thickness, 14)
        T.expectEqual(EdgeGlowWidth.ultra.thickness, 20)
    }

    T.run("edge glow closest width") {
        T.expectEqual(EdgeGlowWidth.closest(to: 4), .thin)
        T.expectEqual(EdgeGlowWidth.closest(to: 5), .thin)
        T.expectEqual(EdgeGlowWidth.closest(to: 9), .medium)
        T.expectEqual(EdgeGlowWidth.closest(to: 13), .thick)
        T.expectEqual(EdgeGlowWidth.closest(to: 100), .ultra)
    }

    T.run("edge glow theme presets are unique and complete") {
        let names = EdgeGlowTheme.presets.map(\.name)
        T.expectEqual(names.count, Set(names).count)
        T.expectFalse(EdgeGlowTheme.presets.isEmpty)
        for theme in EdgeGlowTheme.presets {
            T.expectFalse(theme.colors.isEmpty, theme.name)
        }
    }

    // MARK: Color hex parsing

    T.run("color hex parsing") {
        let red = try T.unwrap(NSColor(Color(hex: "#FF0000")).usingColorSpace(.sRGB))
        T.expectClose(Double(red.redComponent), 1.0, accuracy: 0.01)
        T.expectClose(Double(red.greenComponent), 0.0, accuracy: 0.01)

        let noHash = try T.unwrap(NSColor(Color(hex: "00FF00")).usingColorSpace(.sRGB))
        T.expectClose(Double(noHash.greenComponent), 1.0, accuracy: 0.01)
    }

    // MARK: Model tier ordering

    T.run("model tier ordering") {
        T.expect(AIModel.Tier.premium < .fast)
        T.expect(AIModel.Tier.fast < .budget)
    }

    // MARK: Color picker hex conversion

    T.run("color picker: hex string from NSColor") {
        let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        T.expectEqual(ColorPickerPane.hexString(of: red), "#FF0000")
        let navy = NSColor(srgbRed: 0.1, green: 0.2, blue: 0.6, alpha: 1)
        T.expectEqual(ColorPickerPane.hexString(of: navy), "#1A3399")
    }

    T.run("color picker: non-sRGB colors convert through sRGB") {
        let deviceGray = NSColor(deviceWhite: 0.5, alpha: 1)
        let hex = ColorPickerPane.hexString(of: deviceGray)
        T.expect(hex.hasPrefix("#"), "got \(hex)")
        T.expectEqual(hex.count, 7)
    }

    // MARK: Page pager math (Search ⇄ AI strip)

    T.run("pager clamp: mid-strip travel passes through") {
        T.expectEqual(CommandPaletteView.pageClampedOffset(base: 0, translation: -120, pageWidth: 400), -120)
        T.expectEqual(CommandPaletteView.pageClampedOffset(base: -400, translation: 120, pageWidth: 400), -280)
    }

    T.run("pager clamp: past either end holds the edge still") {
        T.expectEqual(CommandPaletteView.pageClampedOffset(base: 0, translation: 60, pageWidth: 400), 0)
        T.expectEqual(CommandPaletteView.pageClampedOffset(base: -400, translation: -60, pageWidth: 400), -400)
        T.expectEqual(CommandPaletteView.pageClampedOffset(base: 0, translation: 0, pageWidth: 400), 0)
        T.expectEqual(CommandPaletteView.pageClampedOffset(base: -400, translation: 0, pageWidth: 400), -400)
    }

    T.run("pager outcome: jitter under the dead zone resets silently") {
        T.expectEqual(CommandPaletteView.pageDragOutcome(isAIMode: false, travel: 5, pageWidth: 400, flicked: false), .silentReset)
        T.expectEqual(CommandPaletteView.pageDragOutcome(isAIMode: false, travel: -5, pageWidth: 400, flicked: true), .silentReset)
        T.expectEqual(CommandPaletteView.pageDragOutcome(isAIMode: true, travel: 5, pageWidth: 400, flicked: false), .silentReset)
    }

    T.run("pager outcome: swipes into the empty side are silent no-ops") {
        // Search page, swipe right (nothing left of Search): silent even far/flicked.
        T.expectEqual(CommandPaletteView.pageDragOutcome(isAIMode: false, travel: 100, pageWidth: 400, flicked: false), .silentReset)
        T.expectEqual(CommandPaletteView.pageDragOutcome(isAIMode: false, travel: 300, pageWidth: 400, flicked: true), .silentReset)
        // AI page, swipe left (nothing right of AI): silent even far/flicked.
        T.expectEqual(CommandPaletteView.pageDragOutcome(isAIMode: true, travel: -100, pageWidth: 400, flicked: false), .silentReset)
        T.expectEqual(CommandPaletteView.pageDragOutcome(isAIMode: true, travel: -300, pageWidth: 400, flicked: true), .silentReset)
    }

    T.run("pager outcome: commit bar flips pages") {
        // Width 400: commit at 168, flick floor at 32.
        T.expectEqual(CommandPaletteView.pageDragOutcome(isAIMode: false, travel: -200, pageWidth: 400, flicked: false), .flipToAI)
        T.expectEqual(CommandPaletteView.pageDragOutcome(isAIMode: true, travel: 200, pageWidth: 400, flicked: false), .flipToSearch)
        T.expectEqual(CommandPaletteView.pageDragOutcome(isAIMode: false, travel: -100, pageWidth: 400, flicked: false), .snapBack)
        T.expectEqual(CommandPaletteView.pageDragOutcome(isAIMode: true, travel: 100, pageWidth: 400, flicked: false), .snapBack)
    }

    T.run("pager outcome: flicks flip on short travel, not below the floor") {
        T.expectEqual(CommandPaletteView.pageDragOutcome(isAIMode: false, travel: -40, pageWidth: 400, flicked: true), .flipToAI)
        T.expectEqual(CommandPaletteView.pageDragOutcome(isAIMode: false, travel: -20, pageWidth: 400, flicked: true), .snapBack)
        T.expectEqual(CommandPaletteView.pageDragOutcome(isAIMode: true, travel: 40, pageWidth: 400, flicked: true), .flipToSearch)
    }
}
#endif
