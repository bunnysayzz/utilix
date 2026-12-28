import AppKit
import ApplicationServices
import NaturalLanguage

// MARK: - Translate Engine (pure prompt/language logic + selection grab)
//
// Translates via the user's own AI provider (AIService): no new network code,
// no new entitlement. Prompt shape follows yetone/openai-translator
// (role + command + content, "reply with the result only"); UX mirrors
// Raycast Translate (detect-by-default, manual override, paste/type-back
// delivery). Adapted concepts, original code.

/// Supported target languages (code → display name).
enum TranslateLanguage: String, CaseIterable, Identifiable {
    case english = "en"
    case spanish = "es"
    case french = "fr"
    case german = "de"
    case italian = "it"
    case portuguese = "pt"
    case dutch = "nl"
    case russian = "ru"
    case chineseSimplified = "zh-Hans"
    case chineseTraditional = "zh-Hant"
    case japanese = "ja"
    case korean = "ko"
    case arabic = "ar"
    case hindi = "hi"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .english: return "English"
        case .spanish: return "Spanish"
        case .french: return "French"
        case .german: return "German"
        case .italian: return "Italian"
        case .portuguese: return "Portuguese"
        case .dutch: return "Dutch"
        case .russian: return "Russian"
        case .chineseSimplified: return "Chinese (Simplified)"
        case .chineseTraditional: return "Chinese (Traditional)"
        case .japanese: return "Japanese"
        case .korean: return "Korean"
        case .arabic: return "Arabic"
        case .hindi: return "Hindi"
        }
    }

    /// Best-effort match from an NLLanguage (nil-safe: no force unwraps).
    static func match(_ language: NLLanguage?) -> TranslateLanguage? {
        guard let language else { return nil }
        switch language {
        case .english: return .english
        case .spanish: return .spanish
        case .french: return .french
        case .german: return .german
        case .italian: return .italian
        case .portuguese: return .portuguese
        case .dutch: return .dutch
        case .russian: return .russian
        case .japanese: return .japanese
        case .korean: return .korean
        case .arabic: return .arabic
        case .hindi: return .hindi
        case .simplifiedChinese: return .chineseSimplified
        case .traditionalChinese: return .chineseTraditional
        default: return nil
        }
    }
}

enum TranslateMode: String, CaseIterable, Identifiable {
    case translate, polish, summarize

    var id: String { rawValue }

    var title: String {
        switch self {
        case .translate: return "Translate"
        case .polish: return "Polish"
        case .summarize: return "Summarize"
        }
    }
}

struct TranslatePrompt: Equatable {
    let system: String
    let user: String
}

enum TranslateEngine {

    /// Builds the (system, user) pair. Temperature is forced low by the
    /// caller (0.2), never the chat creativity slider.
    static func build(text: String, source: TranslateLanguage?,
                      target: TranslateLanguage, mode: TranslateMode) -> TranslatePrompt {
        let sourceName = source?.displayName ?? "auto-detected language"
        switch mode {
        case .translate:
            return TranslatePrompt(
                system: "You are a professional translation engine. Translate the text to \(target.displayName) without explanation.",
                user: "Translate the following \(sourceName) text to \(target.displayName). Only reply the result and nothing else:\n\n\(text)")
        case .polish:
            return TranslatePrompt(
                system: "You are an expert translator. Edit text to improve clarity, conciseness, and coherence, matching native expression.",
                user: "Polish the following \(sourceName) text. Only reply the result and nothing else:\n\n\(text)")
        case .summarize:
            return TranslatePrompt(
                system: "You are a professional text summarizer. Summarize concisely.",
                user: "Summarize the following \(sourceName) text in \(target.displayName), as concisely as possible. Only reply the result and nothing else:\n\n\(text)")
        }
    }

    /// Advanced prompt: glossary terms + formality + placeholder masking
    /// (TranslateBatch). Masking runs before the prompt so `{vars}`, `%@`,
    /// and tags cross the model untouched; callers unmask the result.
    /// Defaults (empty glossary, auto formality) behave exactly like build.
    static func buildAdvanced(text: String, source: TranslateLanguage?,
                              target: TranslateLanguage, mode: TranslateMode,
                              glossary: [String: String] = [:],
                              formality: TranslateFormality = .auto) -> (prompt: TranslatePrompt, table: [String]) {
        let (masked, table) = TranslateBatch.protect(text)
        var base = build(text: masked, source: source, target: target, mode: mode)
        let extra = TranslateBatch.glossaryBlock(glossary)
            + TranslateBatch.formalityLine(formality, language: target.displayName)
        if !extra.isEmpty {
            base = TranslatePrompt(system: base.system + "\n" + extra.trimmingCharacters(in: .whitespacesAndNewlines),
                                   user: base.user)
        }
        return (base, table)
    }

    /// Picks the effective target: preferred language, unless the source is
    /// already that (then fall back to English, or Spanish when the source
    /// is English and preferred is English, always a real conversion).
    static func pickTarget(source: TranslateLanguage?,
                           preferred: TranslateLanguage) -> TranslateLanguage {
        guard let source else { return preferred }
        if source != preferred { return preferred }
        return preferred == .english ? .spanish : .english
    }

    /// Detects the dominant language on-device (no network).
    static func detect(_ text: String) -> TranslateLanguage? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text.prefix(2000).description)
        return TranslateLanguage.match(recognizer.dominantLanguage)
    }

    // MARK: - Selection grab (background-hotkey path)

    /// Where grabbed text came from (for honest UI + fallback order).
    enum GrabSource {
        case accessibility
        case clipboardCopy
        case clipboardHistory
    }

    /// Reads the frontmost app's selected text via AX. Nil when untrusted,
    /// empty, or a secure field (password inputs correctly yield nothing).
    /// First grab without the grant fires the one-shot OS prompt (same as
    /// Auto-Type's Start). Must run on main (NSWorkspace/AX reads).
    static func grabSelectedText() -> String? {
        guard AccessibilityPermission.ensureTrustedPrompt() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        var focusedApp: AnyObject?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, &focusedApp) == .success,
              let app = focusedApp,
              CFGetTypeID(app) == AXUIElementGetTypeID() else { return nil }
        // Unchecked-cast replacement: wrap the validated CF object via
        // AXUIElementCreateWithPid-style bridging through Unmanaged. The
        // type-ID guard above is the validation; this just re-wraps.
        let appElement = unsafeDowncast(app, to: AXUIElement.self)
        var focusedWindow: AnyObject?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindow) == .success,
              let window = focusedWindow,
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        let windowElement = unsafeDowncast(window, to: AXUIElement.self)
        var focusedElement: AnyObject?
        guard AXUIElementCopyAttributeValue(windowElement, kAXFocusedUIElementAttribute as CFString, &focusedElement) == .success,
              let element = focusedElement,
              CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
        let uiElement = unsafeDowncast(element, to: AXUIElement.self)
        var selected: AnyObject?
        guard AXUIElementCopyAttributeValue(uiElement, kAXSelectedTextAttribute as CFString, &selected) == .success,
              let text = selected as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    /// Copy for an empty grab: denied explains permission, trusted blames
    /// the selection (denied used to masquerade as "select text first").
    /// Pure so the pane button and the ⌥T hotkey never drift apart.
    static func emptyGrabMessage(trusted: Bool, pasteHint: String) -> String {
        trusted
            ? "Select text in any app first, or paste it \(pasteHint)."
            : "Needs Accessibility permission to read other apps, grant it in Settings → Permissions, or paste it \(pasteHint)."
    }

    /// Fallback: synthesizes Cmd+C and reads what landed. Returns nil when
    /// the pasteboard didn't change (nothing was selected), never clobbers
    /// signal with stale clipboard content. Same one-shot prompt rule as
    /// grabSelectedText above.
    static func grabViaCopy() -> String? {
        guard AccessibilityPermission.ensureTrustedPrompt() else { return nil }
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: false) else {
            return nil
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        // Brief settle for the target app to serve the copy.
        Thread.sleep(forTimeInterval: 0.15)
        guard pasteboard.changeCount != before,
              let text = pasteboard.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}

// MARK: - Streaming session (one-shot translate/polish/summarize run)

/// Owns a single translation run: prompt → stream → result. Held by Utilities
/// (like pomodoro) so hotkey, palette, and agent flows share one runner.
final class TranslateSession: ObservableObject {
    private static let targetKey = "utilix_translate_target"
    private static let modeKey = "utilix_translate_mode"
    private static let formalityKey = "utilix_translate_formality"
    private static let glossaryKey = "utilix_translate_glossary"

    @Published var sourceText: String = ""
    @Published var target: TranslateLanguage = .spanish {
        didSet { UserDefaults.standard.set(target.rawValue, forKey: Self.targetKey) }
    }
    @Published var mode: TranslateMode = .translate {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) }
    }
    /// Formality flag appended to the prompt (auto = no flag). Persisted.
    @Published var formality: TranslateFormality = .auto {
        didSet { UserDefaults.standard.set(formality.rawValue, forKey: Self.formalityKey) }
    }
    /// Glossary pairs (source → required target term), persisted as JSON.
    /// Empty = no prompt block (buildAdvanced behaves like build).
    @Published var glossary: [String: String] = [:]
    @Published var resultText: String = ""
    @Published var isTranslating: Bool = false
    @Published var error: String? = nil
    @Published var detectedSource: TranslateLanguage? = nil
    /// Fired with the final text (headless/clipboard-copy flows observe this;
    /// the pane reads resultText directly).
    var onComplete: ((String) -> Void)? = nil
    /// Exact-match memory (session-only): identical (source, target, mode,
    /// formality, glossary) repeats skip the model (P5).
    var memory = TranslationMemory()
    /// Recent runs for re-use (Tier-3 JSON, last 20, oversized skipped).
    @Published var history: [TranslationRecord] = []
    static let historyKey = "utilix.translate.history"

    private var task: Task<Void, Never>?

    init() {
        if let raw = UserDefaults.standard.string(forKey: Self.targetKey),
           let saved = TranslateLanguage(rawValue: raw) {
            // didSet doesn't fire in init, assign directly then persist.
            _target = Published(initialValue: saved)
        }
        if let rawMode = UserDefaults.standard.string(forKey: Self.modeKey),
           let savedMode = TranslateMode(rawValue: rawMode) {
            _mode = Published(initialValue: savedMode)
        }
        if let rawForm = UserDefaults.standard.string(forKey: Self.formalityKey),
           let savedForm = TranslateFormality(rawValue: rawForm) {
            _formality = Published(initialValue: savedForm)
        }
        if let data = UserDefaults.standard.data(forKey: Self.glossaryKey),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            _glossary = Published(initialValue: saved)
        }
        if let hdata = UserDefaults.standard.data(forKey: Self.historyKey),
           let saved = try? JSONDecoder().decode([TranslationRecord].self, from: hdata) {
            _history = Published(initialValue: saved)
        }
    }

    /// Persists a glossary edit (add/replace; pass nil value to remove).
    /// Empty glossary removes the key so resets stay clean.
    func setGlossaryTerm(source: String, target term: String?) {
        let key = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        if let term = term?.trimmingCharacters(in: .whitespacesAndNewlines), !term.isEmpty {
            glossary[key] = term
        } else {
            glossary.removeValue(forKey: key)
        }
        persistGlossary()
    }

    func clearGlossary() {
        glossary = [:]
        persistGlossary()
    }

    /// Records a completed run (both model completions and memory hits
    /// funnel here). Oversized/empty results skip silently per engine rule.
    func recordHistory(source: String, target: String, mode: String, result: String) {
        history = TranslationHistory.append(history, TranslationRecord(
            date: Date(), source: source, target: target, mode: mode, result: result))
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: Self.historyKey)
        }
    }

    /// Refills the composer from a record (review, never auto-run: the
    /// user presses Translate again deliberately).
    func reuse(_ record: TranslationRecord) {
        stop()
        sourceText = record.source
        resultText = record.result
        error = nil
    }

    /// Drops all records (Settings-adjacent data management lives here,
    /// next to the glossary clear).
    func clearHistory() {
        history = []
        UserDefaults.standard.removeObject(forKey: Self.historyKey)
    }

    private func persistGlossary() {
        if glossary.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.glossaryKey)
        } else if let data = try? JSONEncoder().encode(glossary) {
            UserDefaults.standard.set(data, forKey: Self.glossaryKey)
        }
    }

    /// Memory key for the current run configuration (glossary folded in
    /// sorted so key order never matters).
    private func memoryKey(for text: String, target: TranslateLanguage) -> (source: String, target: String, mode: String) {
        let gloss = glossary.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }.joined(separator: "|")
        return (source: text, target: "\(target.rawValue)#\(formality.rawValue)#\(gloss)", mode: mode.rawValue)
    }

    func stop() {
        task?.cancel()
        task = nil
        isTranslating = false
    }

    /// Runs the current sourceText. Temperature is forced low (0.2), the
    /// chat creativity slider must never drive translations.
    func run(apiKey: String, provider: AIProvider) {
        let text = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            error = "Add an AI provider key in Settings → AI Settings first."
            return
        }
        guard !text.isEmpty else {
            error = "Nothing to translate, grab a selection or paste text."
            return
        }
        guard text.utf8.count <= Utilities.maxClipboardItemBytes else {
            error = "Text is too large (max 256KB)."
            return
        }
        stop()
        error = nil
        resultText = ""
        detectedSource = TranslateEngine.detect(text)
        let effectiveTarget = TranslateEngine.pickTarget(source: detectedSource, preferred: target)
        // Exact-match memory: identical configuration repeats skip the
        // model (records on completion below, P5).
        let memKey = memoryKey(for: text, target: effectiveTarget)
        if let cached = memory.lookup(source: memKey.source, target: memKey.target, mode: memKey.mode) {
            resultText = cached
            recordHistory(source: text, target: effectiveTarget.displayName,
                          mode: mode.rawValue, result: cached)
            onComplete?(cached)
            return
        }
        // Siri suggestion signal (declared in NSUserActivityTypes).
        let activity = NSUserActivity(activityType: "com.utilix.translate")
        activity.title = "Translate to \(effectiveTarget.displayName)"
        activity.becomeCurrent()
        // Advanced prompt: glossary + formality + placeholder masking.
        // Defaults (empty glossary, auto formality) behave like build.
        let advanced = TranslateEngine.buildAdvanced(
            text: text, source: detectedSource,
            target: effectiveTarget, mode: mode,
            glossary: glossary, formality: formality)
        let prompt = advanced.prompt
        let maskTable = advanced.table
        isTranslating = true
        task = Task { [weak self] in
            guard let self else { return }
            let service = AIService(apiKey: apiKey, provider: provider)
            service.temperature = 0.2
            service.streamingEnabled = true
            let messages = [
                ChatMessage(role: .system, content: prompt.system),
                ChatMessage(role: .user, content: prompt.user),
            ]
            await service.streamChat(
                messages: messages,
                tools: nil,
                onToken: { token in
                    Task { @MainActor in
                        guard !Task.isCancelled else { return }
                        self.resultText += token
                    }
                },
                onToolCall: { _ in },
                onComplete: { _ in
                    Task { @MainActor in
                        // Unmask placeholders before surfacing (protect ran
                        // pre-prompt; the raw model text carries tokens).
                        let final = TranslateBatch.unmask(self.resultText, table: maskTable)
                        self.resultText = final
                        self.memory.record(source: memKey.source, target: memKey.target,
                                           mode: memKey.mode, result: final)
                        self.recordHistory(source: text, target: effectiveTarget.displayName,
                                           mode: self.mode.rawValue, result: final)
                        self.isTranslating = false
                        self.task = nil
                        self.onComplete?(final)
                    }
                },
                onError: { err in
                    Task { @MainActor in
                        self.error = err.localizedDescription
                        self.isTranslating = false
                        self.task = nil
                    }
                })
        }
    }
}

// MARK: - Translation history (recent runs, re-runnable)
//
// The session only ever held the latest result: re-running yesterday's
// translation meant re-pasting it. History keeps the last 20 (source +
// target + mode + result) as Tier-3 JSON; oversized pairs skip recording
// rather than storing truncated text that would copy back as a surprise.

struct TranslationRecord: Equatable, Codable {
    var date: Date
    var source: String
    var target: String
    var mode: String
    var result: String
}

enum TranslationHistory {
    static let maxRecords = 20
    /// Source+result budget per record (UserDefaults stays small; bigger
    /// pairs simply aren't recorded, never truncated).
    static let maxBytes = 32 * 1024

    static func fits(source: String, result: String) -> Bool {
        source.utf8.count + result.utf8.count <= maxBytes
    }

    static func append(_ records: [TranslationRecord], _ record: TranslationRecord) -> [TranslationRecord] {
        guard !record.result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return records }
        guard fits(source: record.source, result: record.result) else { return records }
        // Same input re-run refreshes (moves to the end), no duplicates.
        var out = records.filter {
            !($0.source == record.source && $0.target == record.target && $0.mode == record.mode)
        }
        out.append(record)
        if out.count > maxRecords { out = Array(out.suffix(maxRecords)) }
        return out
    }
}
