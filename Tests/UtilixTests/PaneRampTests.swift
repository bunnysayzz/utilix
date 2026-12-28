import Foundation

#if DEBUG
@testable import UtilixCore

// Pane ramp contract tests (1.0.62).
//
// These exist because the palette's utility panes had drifted: 364 hand-written
// `.font(.system(size:))` call sites across 15 distinct sizes in
// CommandPaletteView alone (11pt 153 times, 9pt to 42pt inside single panes),
// and three pane files with no UXFont between them at all. Design tokens only
// stay true if something fails when the next pane reaches for a raw number,
// and the suite is the only place that can see it: the sizes compile fine, they
// just look wrong.
//
// Same shape as PipelineContractTests: read the real sources, assert the
// contract. Two rules, both from DESIGN.md and AGENTS.md:
//
//   1. the type floor is 10pt, everywhere, including glyphs (the only
//      documented exception was a 9pt page counter inside a fixed capsule and
//      it is gone);
//   2. a pane uses a `UXFont` rung, not a hand-written size. Container-
//      proportional glyphs are the deliberate exception: an emoji cell, an
//      annotation tool or a hero circle owns its glyph size, so the size is
//      derived from the container and cannot be a ramp rung.
func runPaneRampTests() {

    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // Tests/UtilixTests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // repo root

    /// Every Swift file in Sources/, so the floor rule cannot be dodged by
    /// moving code into a new file.
    func sourceFiles() -> [URL] {
        let sources = root.appendingPathComponent("Sources")
        guard let walker = FileManager.default.enumerator(at: sources,
                                                          includingPropertiesForKeys: nil) else { return [] }
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    /// Files that may still write a font size, with the count and the reason.
    /// The count is the honest part: a new raw size in one of these files fails
    /// this test until it is either converted or listed here with a reason.
    let rawSizeAllowance: [String: (count: Int, reason: String)] = [
        "CommandPaletteView.swift": (1, "paneHeroIcon derives its glyph from the circle diameter"),
        "AIChatView.swift": (2, "composer and sparkle glyphs scale with a `size:` parameter"),
        "QuickTools.swift": (3, "emoji cells and preview swatches scale with the grid cell"),
        "ScreenshotAnnotate.swift": (1, "the annotation tool glyph scales with its button state"),
        "WebChatView.swift": (1, "the warning glyph pairs with a fixed 44pt tile"),
    ]

    /// Adaptive surfaces that still thread their own `scale` through a raw size
    /// instead of using `UXType`. Pinned at today's count so the debt cannot
    /// grow while it waits: converting one LOWERS its number here, and a new
    /// raw size in one of them fails the test immediately. They are the
    /// popover and Settings, which is exactly where the surface language is
    /// still undecided (see the light-mode finding recorded in audit/15), so
    /// sweeping them here would pre-empt that decision.
    let deferredAllowance: [String: (count: Int, reason: String)] = [
        "ContentView.swift": (24, "menu-bar popover, awaiting the surface decision"),
        "PreferencesWindow.swift": (23, "Settings, awaiting the surface decision"),
        "FeedbackPopoverView.swift": (3, "shown over the popover"),
        "PreferencesUtilityDetail.swift": (2, "Settings utility page"),
        "ShortcutSettingsUI.swift": (1, "Settings shortcut row"),
        "CommandHotkeySettings.swift": (1, "Settings shortcut row"),
    ]

    /// Files where a font size is the component's own business: `UXFont` and
    /// `UXType` are defined here, and shared components size glyphs from their
    /// own parameters like the allowed panes do.
    let componentFiles: Set<String> = ["DesignSystem.swift", "UIComponents.swift"]

    func rawSizeCount(in text: String) -> Int {
        text.components(separatedBy: ".font(.system(size:").count - 1
    }

    T.run("no source file writes a font size below the 10pt type floor") {
        var offenders: [String] = []
        for file in sourceFiles() {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            // Only the literal `size:` argument matters; a computed size (a
            // glyph derived from its container) cannot be checked statically and
            // is governed by the ramp test below.
            for line in text.components(separatedBy: .newlines) where line.contains(".font(.system(size:") {
                guard let range = line.range(of: "size: ") else { continue }
                let rest = line[range.upperBound...]
                guard let digits = rest.prefix(while: { $0.isNumber || $0 == "." }).nilIfEmpty else { continue }
                if let value = Double(digits), value < 10 {
                    offenders.append("\(file.lastPathComponent): \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        T.expect(offenders.isEmpty,
                 "type floor is 10pt (AGENTS.md, DESIGN.md); below it: \(offenders.joined(separator: " | "))")
    }

    T.run("palette panes use a UXFont rung instead of hand-written sizes") {
        for file in sourceFiles() {
            let name = file.lastPathComponent
            guard !componentFiles.contains(name) else { continue }
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let count = rawSizeCount(in: text)
            if let deferred = deferredAllowance[name] {
                T.expect(count <= deferred.count,
                         "\(name) writes \(count) raw font sizes, up from the pinned \(deferred.count) (\(deferred.reason)); use a UXType rung (sectionTitle, rowTitle, body, caption, label, micro, stat)"
                         + "; converting one lowers the pin in deferredAllowance")
                continue
            }
            let allowed = rawSizeAllowance[name]?.count ?? 0
            T.expectEqual(count, allowed,
                          "\(name) writes \(count) raw font sizes, allowance is \(allowed)"
                          + (allowed == 0
                             ? "; use a UXFont rung (paneTitle, paneBody, paneEmphasis, caption, captionEmphasis, micro, microLabel, metric, metricMono, display, statValue, paneGlyph, headerGlyph, mono, shortcut)"
                             : "; adding one means adding it to rawSizeAllowance with a reason"))
        }
    }

    T.run("the pane ramp defines the rungs the panes rely on") {
        // A rung that gets renamed away while panes still call it is a compile
        // error, so this pins the opposite failure: a rung that exists but is
        // never used, i.e. leftover ramp surface nobody adopted.
        let design = try! T.unwrap(
            try? String(contentsOf: root.appendingPathComponent("Sources/DesignSystem.swift"), encoding: .utf8),
            "cannot read Sources/DesignSystem.swift")
        let rungs = ["paneTitle", "paneBody", "paneEmphasis", "micro", "captionEmphasis",
                     "paneGlyph", "headerGlyph", "metric", "metricMono", "display", "statValue"]
        var used: Set<String> = []
        for file in sourceFiles() where file.lastPathComponent != "DesignSystem.swift" {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for rung in rungs where text.contains("UXFont.\(rung)()") {
                used.insert(rung)
            }
        }
        for rung in rungs {
            T.expect(design.contains("static func \(rung)()"),
                     "UXFont.\(rung)() is missing from DesignSystem.swift")
            T.expect(used.contains(rung),
                     "UXFont.\(rung)() is defined but no pane uses it; drop the rung or adopt it")
        }
    }
}

private extension String.SubSequence {
    /// `nil` for an empty slice: a computed size never reaches the floor check.
    var nilIfEmpty: String? { isEmpty ? nil : String(self) }
}
#endif
