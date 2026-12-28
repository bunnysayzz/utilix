import Foundation

// MARK: - Typed App Settings (Phase 1: persistence separation)
//
// Why this exists: `settings.json` was an untyped `[String: Any]` bag with
// ~40 flat keys and no schema version, and it carried 64KB of user data
// (`utilix_macvision_last`) that got rewritten on every toggle. One corrupt
// write risked all prefs; user data and settings overlapped.
//
// Shape: nested Codable with `schemaVersion` for forward migration. On-disk
// JSON stays the SAME flat dict (plus `utilix_settings_schema`) so existing
// installs migrate without loss, this type is the in-code contract, not a
// file-format break. (Architecture: modular monolith, App → Features → Core;
// cf. SaneBar's single-orchestrator + small-services split and Cotabby's
// App/UI/Services boundaries, researched before choosing folders over SPM.)

// Current settings schema. Bump when adding/removing/renaming keys, with a
// migration in `init(legacyDict:)`.
enum AppSettingsSchema {
    static let current = 1
    static let versionKey = "utilix_settings_schema"
    /// User-data key that must NOT live in settings (migrated to its own
    /// file by PersistenceService). Kept here so load/save stay honest.
    static let legacyLastCaptureKey = "utilix_macvision_last"
}

/// How Mac Vision captures: drag a rectangle, or read the whole display.
/// Top-level (not nested in Utilities) so Settings, the palette, the
/// popover and the tests all see the same type. Stored as
/// "area"/"fullScreen" in settings; unknown values decode to area so a
/// corrupt or future value never breaks capture.
enum MacVisionCaptureMode: String, Codable, CaseIterable, Equatable {
    case area
    case fullScreen

    var label: String {
        switch self {
        case .area: return "Select area"
        case .fullScreen: return "Full screen"
        }
    }

    static func decode(_ raw: String?) -> MacVisionCaptureMode {
        guard let raw else { return .area }
        return MacVisionCaptureMode(rawValue: raw) ?? .area
    }
}

struct AppearanceSettings: Codable, Equatable {
    var popoverWidth: Double = 260
    var popoverHeight: Double = 350
    var textScale: Double = 1.0
    var menuBarLiveTitle: Bool = false

    /// Clamp ranges shared with the Appearance sliders (PreferencesWindow)
    /// and the load path: corrupt values load/persist verbatim without
    /// this (a 5000pt width used to survive a relaunch).
    static let widthRange = 200.0...400.0
    static let heightRange = 250.0...600.0
    static let textScaleRange = 0.8...1.5

    var clamped: AppearanceSettings {
        var copy = self
        copy.popoverWidth = min(max(copy.popoverWidth, Self.widthRange.lowerBound), Self.widthRange.upperBound)
        copy.popoverHeight = min(max(copy.popoverHeight, Self.heightRange.lowerBound), Self.heightRange.upperBound)
        copy.textScale = min(max(copy.textScale, Self.textScaleRange.lowerBound), Self.textScaleRange.upperBound)
        return copy
    }
}

struct ClipboardSettings: Codable, Equatable {
    var historyLimit: Int = 100
    var ignoredApps: [String] = []
    var ignorePatterns: [String] = []
    var retainDays: Int = 30
    var captureImages: Bool = true
    var captureFiles: Bool = true
    var captureRichText: Bool = true
    var clearOnLock: Bool = false
    var recordRemote: Bool = true
    /// On-the-fly compression: downscale pasted images over the codec cap
    /// so what pastes matches the stored size. OFF by default (rewriting
    /// the user's pasteboard unasked is the kind of surprise this app
    /// doesn't do).
    var compressOnCopy: Bool = false
}

struct FeatureToggles: Codable, Equatable {
    // Fresh-install contract: everything ON except Calendar (which would
    // fire the OS Calendars prompt with zero user intent — it asks on
    // first pane open instead). Stored choices always win; these are
    // missing-key defaults only.
    var keepAwake = true
    var clipboard = true
    var snippets = true
    var qrGenerator = true
    var tempNote = true
    var emoji = true
    var devTools = true
    var colorPicker = true
    var pomodoro = true
    var autoTyping = true
    var windowSnap = true
    var gifRecorder = true
    var screenRuler = true
    var systemMonitor = true
    var screenshot = true
    var macVision = true
    var translate = true
    var calendar = false
    var speedTest = true
    var defaultBrowser = true
    var emptyTrash = true
    var fileCompressor = true
    var batchRename = true
    var batteryHealth = true
    var networkMonitor = true
    var publicIP = true

    /// Enabled-row count (drives the fresh-install popover height).
    var enabledCount: Int {
        [keepAwake, clipboard, snippets, qrGenerator, tempNote, emoji,
         devTools, colorPicker, pomodoro, autoTyping, windowSnap,
         gifRecorder, screenRuler, systemMonitor, screenshot, macVision, translate, calendar, speedTest,
         defaultBrowser, emptyTrash, fileCompressor, batchRename,
         batteryHealth, networkMonitor, publicIP].filter { $0 }.count
    }
}

/// Fresh-install popover height from the enabled-row count (pure,
/// unit-tested). ~12pt per row over a 260pt chrome base, clamped to the
/// slider range — a full 23-row install lands mid-range, never maxed.
/// Manual resizes are stored and never recomputed (see init(legacyDict:)).
enum PopoverSizing {
    static func defaultHeight(enabledCount: Int) -> Double {
        let h = 260.0 + 12.0 * Double(max(0, enabledCount))
        return min(max(h, AppearanceSettings.heightRange.lowerBound),
                   AppearanceSettings.heightRange.upperBound)
    }
}

struct AutoTypeSettings: Codable, Equatable {
    var keyDelayMs: Double = 25
    var startDelaySec: Double = 0.6
    var clearAutoIndent: Bool = true
}

/// Typed equivalent of the legacy settings dict. Defaults match
/// `Utilities.loadUtilitySettings()` exactly so migration is behavior-
/// preserving (fresh-install set: everything ON except Calendar, which
/// stays opt-in so the OS prompt fires on first pane open, never at
/// launch; stored choices always win).
struct AppSettings: Codable, Equatable {
    var schemaVersion: Int = AppSettingsSchema.current
    var appearance = AppearanceSettings()
    var clipboard = ClipboardSettings()
    var toggles = FeatureToggles()
    var autoType = AutoTypeSettings()
    var macVisionAppendToClipboard: Bool = false
    /// OCR layout choices, persisted (audit MV1): these were session-only, so
    /// someone who turned paragraph stitching on got it back off tomorrow with
    /// no explanation. Defaults match OcrPostprocessOptions.defaults.
    var macVisionKeepLineBreaks: Bool = true
    var macVisionDehyphenate: Bool = true
    var macVisionStitchParagraphs: Bool = false
    /// Mac Vision capture mode, persisted: drag a rectangle (default), or
    /// read the whole display. Unknown stored values decode to area.
    var macVisionCaptureMode: MacVisionCaptureMode = .area
    /// Raw InterfaceMode string ("both"/"paletteOnly"/"menuBarOnly").
    /// Unknown values decode to "both" (same as InterfaceMode.decode).
    var interfaceModeRaw: String = "both"

    static var defaults: AppSettings { AppSettings() }

    /// Fresh defaults (memberwise synthesis is suppressed by the legacy
    /// bridge below, so this keeps `AppSettings()` working).
    init() {}

    // MARK: Legacy bridge (on-disk format unchanged)

    /// Build typed settings from a legacy `[String: Any]` dict. Unknown keys
    /// are ignored; missing keys keep defaults; out-of-range numbers clamp
    /// (same clamps as Utilities). Never fails, worst case is defaults.
    init(legacyDict dict: [String: Any]) {
        self.init()
        if let v = dict[AppSettingsSchema.versionKey] as? Int { schemaVersion = v }

        var a = AppearanceSettings()
        if let v = dict["utilix_popover_width"] as? Double { a.popoverWidth = v }
        else if let v = dict["utilix_popover_width"] as? CGFloat { a.popoverWidth = Double(v) }
        else if let v = dict["utilix_popover_width"] as? Int { a.popoverWidth = Double(v) }
        if let v = dict["utilix_popover_height"] as? Double { a.popoverHeight = v }
        else if let v = dict["utilix_popover_height"] as? CGFloat { a.popoverHeight = Double(v) }
        else if let v = dict["utilix_popover_height"] as? Int { a.popoverHeight = Double(v) }
        if let v = dict["utilix_text_scale"] as? Double { a.textScale = v }
        else if let v = dict["utilix_text_scale"] as? CGFloat { a.textScale = Double(v) }
        if let v = dict["utilix_menubar_live"] as? Bool { a.menuBarLiveTitle = v }
        appearance = a.clamped

        var c = ClipboardSettings()
        if let v = dict["utilix_clipboard_limit"] as? Int { c.historyLimit = min(max(v, 5), 500) }
        if let v = dict["utilix_clipboard_ignored"] as? [String] { c.ignoredApps = v }
        if let v = dict["utilix_clipboard_patterns"] as? [String] { c.ignorePatterns = v }
        if let v = dict["utilix_clipboard_retain_days"] as? Int { c.retainDays = min(max(v, 0), 365) }
        if let v = dict["utilix_clipboard_images"] as? Bool { c.captureImages = v }
        if let v = dict["utilix_clipboard_files"] as? Bool { c.captureFiles = v }
        if let v = dict["utilix_clipboard_rtf"] as? Bool { c.captureRichText = v }
        if let v = dict["utilix_clipboard_clear_lock"] as? Bool { c.clearOnLock = v }
        if let v = dict["utilix_clipboard_remote"] as? Bool { c.recordRemote = v }
        if let v = dict["utilix_clipboard_compress_on_copy"] as? Bool { c.compressOnCopy = v }
        clipboard = c

        var t = FeatureToggles()
        func b(_ key: String, _ current: Bool) -> Bool { dict[key] as? Bool ?? current }
        t.keepAwake = b("utilix_keepAwake_enabled", true)
        t.clipboard = b("utilix_clipboard_enabled", true)
        t.snippets = b("utilix_snippets_enabled", true)
        t.qrGenerator = b("utilix_qrgenerator_enabled", true)
        t.tempNote = b("utilix_tempnote_enabled", true)
        t.batchRename = b("utilix_batchrename_enabled", true)
        t.emoji = b("utilix_emoji_enabled", true)
        t.devTools = b("utilix_devtools_enabled", true)
        t.colorPicker = b("utilix_colorpicker_enabled", true)
        t.pomodoro = b("utilix_pomodoro_enabled", true)
        t.autoTyping = b("utilix_autotyping_enabled", true)
        t.windowSnap = b("utilix_windowsnap_enabled", true)
        t.gifRecorder = b("utilix_gifrecorder_enabled", true)
        t.screenRuler = b("utilix_screenruler_enabled", true)
        t.systemMonitor = b("utilix_systemmonitor_enabled", true)
        t.screenshot = b("utilix_screenshot_enabled", true)
        t.macVision = b("utilix_macvision_enabled", true)
        t.translate = b("utilix_translate_enabled", true)
        t.calendar = b("utilix_calendar_enabled", false)
        t.batteryHealth = b("utilix_battery_enabled", true)
        t.networkMonitor = b("utilix_network_enabled", true)
        t.publicIP = b("utilix_publicip_enabled", true)
        t.speedTest = b("utilix_speedtest_enabled", true)
        t.defaultBrowser = b("utilix_defaultbrowser_enabled", true)
        t.emptyTrash = b("utilix_trash_enabled", true)
        t.fileCompressor = b("utilix_filecompressor_enabled", true)
        toggles = t
        // Fresh installs (no stored height) get a height that fits the
        // enabled rows; a manual slider size is never recomputed, and
        // later toggle changes never shrink the popover under the user.
        if dict["utilix_popover_height"] == nil {
            var fresh = appearance
            fresh.popoverHeight = PopoverSizing.defaultHeight(enabledCount: t.enabledCount)
            appearance = fresh.clamped
        }

        var at = AutoTypeSettings()
        if let v = dict["utilix_autotype_key_ms"] as? Double { at.keyDelayMs = v }
        else if let v = dict["utilix_autotype_key_ms"] as? Int { at.keyDelayMs = Double(v) }
        else if let speedRaw = dict["utilix_autotype_speed"] as? String {
            // One-way migration from the old segmented speed picker (same
            // mapping Utilities used: reuse AutoTypeSpeed when available).
            at.keyDelayMs = AutoTypeSettings.migratedKeyDelay(from: speedRaw) ?? at.keyDelayMs
        }
        if let v = dict["utilix_autotype_start_delay"] as? Double { at.startDelaySec = v }
        else if let v = dict["utilix_autotype_start_delay"] as? Int { at.startDelaySec = Double(v) }
        if let v = dict["utilix_autotype_clear_indent"] as? Bool { at.clearAutoIndent = v }
        autoType = at

        if let v = dict["utilix_macvision_append_clipboard"] as? Bool { macVisionAppendToClipboard = v }
        if let v = dict["utilix_macvision_keep_breaks"] as? Bool { macVisionKeepLineBreaks = v }
        if let v = dict["utilix_macvision_dehyphenate"] as? Bool { macVisionDehyphenate = v }
        if let v = dict["utilix_macvision_stitch_paragraphs"] as? Bool { macVisionStitchParagraphs = v }
        if let v = dict["utilix_macvision_capture_mode"] as? String { macVisionCaptureMode = MacVisionCaptureMode.decode(v) }
        if let v = dict["utilix_interface_mode"] as? String,
           ["both", "paletteOnly", "menuBarOnly"].contains(v) {
            interfaceModeRaw = v
        }
        // NOTE: `utilix_macvision_last` deliberately NOT read here, user
        // data lives in its own file (PersistenceService.lastCapture).
        // NOTE: `utilix_edgeglow_enabled` deliberately not stored (single
        // source of truth is EdgeGlowManager, same as Utilities).
    }

    /// Flatten back to the legacy on-disk shape (same keys Utilities wrote),
    /// plus the schema key. Excludes `utilix_macvision_last` by design.
    func toLegacyDict() -> [String: Any] {
        [
            AppSettingsSchema.versionKey: schemaVersion,
            "utilix_popover_width": appearance.popoverWidth,
            "utilix_popover_height": appearance.popoverHeight,
            "utilix_text_scale": appearance.textScale,
            "utilix_menubar_live": appearance.menuBarLiveTitle,
            "utilix_clipboard_limit": clipboard.historyLimit,
            "utilix_clipboard_ignored": clipboard.ignoredApps,
            "utilix_clipboard_patterns": clipboard.ignorePatterns,
            "utilix_clipboard_retain_days": clipboard.retainDays,
            "utilix_clipboard_images": clipboard.captureImages,
            "utilix_clipboard_files": clipboard.captureFiles,
            "utilix_clipboard_rtf": clipboard.captureRichText,
            "utilix_clipboard_clear_lock": clipboard.clearOnLock,
            "utilix_clipboard_remote": clipboard.recordRemote,
            "utilix_clipboard_compress_on_copy": clipboard.compressOnCopy,
            "utilix_keepAwake_enabled": toggles.keepAwake,
            "utilix_clipboard_enabled": toggles.clipboard,
            "utilix_snippets_enabled": toggles.snippets,
            "utilix_qrgenerator_enabled": toggles.qrGenerator,
            "utilix_tempnote_enabled": toggles.tempNote,
            "utilix_batchrename_enabled": toggles.batchRename,
            "utilix_emoji_enabled": toggles.emoji,
            "utilix_devtools_enabled": toggles.devTools,
            "utilix_colorpicker_enabled": toggles.colorPicker,
            "utilix_pomodoro_enabled": toggles.pomodoro,
            "utilix_autotyping_enabled": toggles.autoTyping,
            "utilix_windowsnap_enabled": toggles.windowSnap,
            "utilix_gifrecorder_enabled": toggles.gifRecorder,
            "utilix_screenruler_enabled": toggles.screenRuler,
            "utilix_systemmonitor_enabled": toggles.systemMonitor,
            "utilix_screenshot_enabled": toggles.screenshot,
            "utilix_autotype_key_ms": autoType.keyDelayMs,
            "utilix_autotype_start_delay": autoType.startDelaySec,
            "utilix_autotype_clear_indent": autoType.clearAutoIndent,
            "utilix_macvision_enabled": toggles.macVision,
            "utilix_translate_enabled": toggles.translate,
            "utilix_calendar_enabled": toggles.calendar,
            "utilix_macvision_append_clipboard": macVisionAppendToClipboard,
            "utilix_macvision_keep_breaks": macVisionKeepLineBreaks,
            "utilix_macvision_dehyphenate": macVisionDehyphenate,
            "utilix_macvision_stitch_paragraphs": macVisionStitchParagraphs,
            "utilix_macvision_capture_mode": macVisionCaptureMode.rawValue,
            "utilix_battery_enabled": toggles.batteryHealth,
            "utilix_network_enabled": toggles.networkMonitor,
            "utilix_publicip_enabled": toggles.publicIP,
            "utilix_interface_mode": interfaceModeRaw,
            "utilix_speedtest_enabled": toggles.speedTest,
            "utilix_defaultbrowser_enabled": toggles.defaultBrowser,
            "utilix_trash_enabled": toggles.emptyTrash,
            "utilix_filecompressor_enabled": toggles.fileCompressor,
        ]
    }
}

extension AutoTypeSettings {
    /// Maps the retired segmented speed names to key delays without pulling
    /// UI types into Core (mirrors AutoTypeSpeed.migratedKeyDelayMs exactly:
    /// relaxed→15, normal→7, fast→5).
    static func migratedKeyDelay(from raw: String) -> Double? {
        switch raw {
        case "relaxed": return 15
        case "normal": return 7
        case "fast": return 5
        default: return nil
        }
    }
}
