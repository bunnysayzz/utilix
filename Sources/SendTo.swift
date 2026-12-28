import Foundation

// MARK: - Send-To Bus (cross-utility chaining, v1)
// Every result card offers Copy + Send to… instead of forcing manual
// copy-paste round-trips (audit P0). v1 targets live in Utilities so no
// view-state refactor is needed; DevTools/AutoType/Translate drafts join
// once they move to shared stores (follow-up, not this slice).
//
// Acceptance is payload-aware and honest: image/file rows hide text-only
// targets instead of showing disabled confusion.

enum SendTarget: String, CaseIterable, Identifiable {
    case tempNote
    case snippet
    case autoType
    case translate
    case devTools

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .tempNote: return "Temp Note"
        case .snippet: return "New Snippet"
        case .autoType: return "Auto Type draft"
        case .translate: return "Translate input"
        case .devTools: return "DevTools input"
        }
    }

    var icon: String {
        switch self {
        case .tempNote: return "square.and.pencil"
        case .snippet: return "note.text"
        case .autoType: return "keyboard"
        case .translate: return "character.bubble"
        case .devTools: return "hammer"
        }
    }

    /// Which clipboard payloads can flow here. Text/RTF go everywhere;
    /// images/files carry no pasteable text in v1 (snippet image import is
    /// a separate flow via addSnippetFromImage). Draft targets (autoType /
    /// translate / devTools) take text-like payloads as working input.
    func accepts(_ payload: ClipboardItem.ClipboardPayload) -> Bool {
        switch self {
        case .tempNote, .snippet, .autoType, .translate, .devTools:
            return payload == .text || payload == .rtf
        }
    }

    /// Plain strings (DevTools output, OCR, color hex, converter answer)
    /// are always sendable to both v1 targets.
    var acceptsPlainText: Bool { true }
}
