import Foundation

// MARK: - OutputRouter
// Pure cross-utility chaining engine (Foundation-only, no AppKit/SwiftUI).
//
// Pattern adapted from IvanMathy/Boop (output of one tool becomes input of
// the next, errors name the failing step) + Raycast Action Panel push
// navigation (a send leaves a receipt so the user can jump back to source).
// See SendTo.swift for the UI-facing target enum; this file owns the
// routing rules so they are unit-testable without views.

// Payload kinds that can flow between utilities. Text covers DevTools
// output, OCR text, color hex, converter answers, translated strings.
// Image/file travel as summaries/paths only, never raw bytes, so note
// and snippet stores keep their byte caps.
enum OutputKind: String, Equatable {
    case text
    case richText
    case imageSummary
    case fileList
}

// Where a value came from. The receipt carries this back so the result
// card can offer "Jump to <source>".
struct OutputSource: Equatable {
    var utilityID: String
    var label: String
    var itemID: String?

    init(utilityID: String, label: String, itemID: String? = nil) {
        self.utilityID = utilityID
        self.label = label
        self.itemID = itemID
    }
}

// A send leaves this receipt: source -> target + timestamp. Stored on the
// sender side (lastSendReceipt) for the back-link.
struct SendReceipt: Equatable {
    var source: OutputSource
    var targetID: String
    var targetLabel: String
    var date: Date

    init(source: OutputSource, targetID: String, targetLabel: String, date: Date = Date()) {
        self.source = source
        self.targetID = targetID
        self.targetLabel = targetLabel
        self.date = date
    }
}

enum OutputRouter {
    /// Max plain-text bytes accepted by any target. Mirrors the snippet
    /// cap so chained sends can never overflow a store. Callers surface
    /// the rejection with a message; never silently truncate.
    static let maxChainBytes = 256 * 1024

    /// Which target IDs may receive this payload kind. Text-like kinds go
    /// everywhere; summaries stay out of text-only drafts that would store
    /// a placeholder instead of pasteable content.
    /// NOTE: the two branches intentionally return the same value today
    /// (the SendTo.accepts gate on the clipboard row already filters
    /// payloads at the call site). Kept as a switch so a future text-only
    /// draft can diverge without touching callers.
    static func eligibleTargets(for kind: OutputKind, all: [String]) -> [String] {
        switch kind {
        case .text, .richText:
            return all
        case .imageSummary, .fileList:
            // Draft editors (autotype/translate/devtools) accept summaries
            // as working text; note/snippet creation from a summary is
            // allowed too since richSummary is honest human-readable text.
            return all
        }
    }

    /// Validates a chain step before any store is touched. Returns nil when
    /// the send may proceed, or a human-readable reason when it must not.
    /// Checks: blank input, oversize input, unknown target.
    static func rejectionReason(text: String, targetID: String, knownTargets: [String]) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Nothing to send, the result is empty." }
        if trimmed.utf8.count > maxChainBytes {
            return "Too large to send (\(trimmed.utf8.count) bytes > \(maxChainBytes))."
        }
        if !knownTargets.contains(targetID) {
            return "Unknown send target."
        }
        return nil
    }

    /// Builds the receipt for a successful send.
    static func receipt(source: OutputSource, targetID: String, targetLabel: String) -> SendReceipt {
        SendReceipt(source: source, targetID: targetID, targetLabel: targetLabel)
    }
}
