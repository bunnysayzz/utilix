import Foundation

// MARK: - ChatContextBudget
//
// Audit batch 7: `AIModel.contextWindow` was declared per model and read by
// nothing, so a long conversation was sent in full and failed at the provider
// with whatever error the API happened to return, mid-conversation. The fix is
// a budget: estimate the history in tokens, keep the newest turns that fit,
// and tell the user in the transcript when turns were left out.
//
// These are pure rules (no networking, no state) so the arithmetic and the
// tool-pair invariant are pinned by tests. The full history is never mutated;
// only the copy handed to the wire is trimmed, so the user's transcript keeps
// every message.

enum ChatContextBudget {

    /// Characters per token, held at the pessimistic end of the usual English
    /// rule of thumb (~4) because code, JSON and paths run denser than prose.
    static let charactersPerToken = 3.5

    /// Per-message framing overhead (role, separators) the provider adds.
    static let perMessageOverhead = 4

    /// A vision image is sent as a data URL and billed as tiles, not as text.
    /// High-detail images reach roughly 1,100 tokens; 850 is the middle of the
    /// range and errs toward trimming earlier rather than failing later.
    static let tokensPerImage = 850

    /// Headroom left under the model's window. The estimate above is
    /// deliberately rough, so a tenth of the window is cheaper than being
    /// wrong on the side that breaks the request.
    static let safetyFraction = 0.9

    struct FitResult {
        /// What to hand the wire: the system prompt (when present) plus the
        /// newest messages that fit.
        let messages: [ChatMessage]
        /// How many messages were left out of this request.
        let droppedCount: Int
        let estimatedTokens: Int
        let budgetTokens: Int

        var didTrim: Bool { droppedCount > 0 }
    }

    /// Rough tokens for one message, including its images.
    static func estimatedTokens(of message: ChatMessage) -> Int {
        let text = Int((Double(message.content.count) / charactersPerToken).rounded(.up))
        let images = (message.imageData?.count ?? 0) * tokensPerImage
        let toolCalls = message.toolCalls.count * perMessageOverhead
        return text + images + toolCalls + perMessageOverhead
    }

    static func estimatedTokens(of messages: [ChatMessage]) -> Int {
        messages.reduce(0) { $0 + estimatedTokens(of: $1) }
    }

    /// The token budget the history may use for a request: the model's window
    /// minus room for the reply, minus the safety fraction. Never returns less
    /// than a single small message, so a tiny window still sends something.
    static func budget(contextWindow: Int, reserveForReply: Int) -> Int {
        let raw = max(contextWindow - reserveForReply, 256)
        return max(Int(Double(raw) * safetyFraction), 256)
    }

    /// Trims `history` to fit. The system prompt (when the history starts with
    /// one) is always kept: it carries the model identity and the tool rules,
    /// and dropping it would change behavior rather than just shorten it.
    ///
    /// The kept tail never starts on a `.tool` message. A tool result is only
    /// valid next to the assistant turn that requested it, and providers reject
    /// an orphaned one with a 400 rather than answering, so trimming has to
    /// respect the pair.
    static func fit(_ history: [ChatMessage],
                    contextWindow: Int,
                    reserveForReply: Int) -> FitResult {
        let budget = budget(contextWindow: contextWindow, reserveForReply: reserveForReply)
        let hasSystem = history.first?.role == .system
        let system = hasSystem ? [history[0]] : []
        let rest = hasSystem ? Array(history.dropFirst()) : history
        let systemCost = estimatedTokens(of: system)

        guard !rest.isEmpty else {
            return FitResult(messages: history,
                             droppedCount: 0,
                             estimatedTokens: systemCost,
                             budgetTokens: budget)
        }

        var kept: [ChatMessage] = []
        var spent = systemCost
        for message in rest.reversed() {
            let cost = estimatedTokens(of: message)
            // The newest message is kept whatever it costs: an over-budget
            // request that the provider can answer beats an empty one.
            if !kept.isEmpty && spent + cost > budget { break }
            kept.insert(message, at: 0)
            spent += cost
        }

        // Drop orphaned tool results from the head of the kept tail.
        while let first = kept.first, first.role == .tool {
            spent -= estimatedTokens(of: first)
            kept.removeFirst()
        }

        return FitResult(messages: system + kept,
                         droppedCount: rest.count - kept.count,
                         estimatedTokens: spent,
                         budgetTokens: budget)
    }

    /// What the user is told when turns were left out. Names the count and
    /// where the turns went, so the model apparently "forgetting" the start of
    /// the conversation is explained rather than mysterious.
    static func notice(for result: FitResult) -> String {
        let turns = result.droppedCount == 1 ? "1 earlier message" : "\(result.droppedCount) earlier messages"
        return "This conversation outgrew the model's \(formattedTokens(result.budgetTokens))-token working window, "
            + "so \(turns) \(result.droppedCount == 1 ? "was" : "were") left out of this reply. "
            + "They stay in your history below, and starting a new chat restores full context."
    }

    /// Composer readout: how much of the model's window this conversation is
    /// using. Audit batch 7: the pane showed the model and the stream but
    /// never the size, so a chat about to start dropping old turns looked like
    /// any other. Built from the same estimator the trimmer uses, so the
    /// number cannot disagree with the behavior. Pure, unit-tested.
    static func usageText(used: Int, window: Int) -> String {
        "\(formattedTokens(max(0, used))) of \(formattedTokens(window)) tokens"
    }

    /// Whether the history has passed the usable budget, i.e. the next request
    /// will leave turns out. Drives the readout's warning tint only.
    /// Pure, unit-tested.
    static func isOverBudget(used: Int, window: Int, reserveForReply: Int) -> Bool {
        used > budget(contextWindow: window, reserveForReply: reserveForReply)
    }

    /// Compact token counts: 1048576 reads as "1.0M", not a wall of digits.
    static func formattedTokens(_ tokens: Int) -> String {
        if tokens >= 1_000_000 {
            return String(format: "%.1fM", Double(tokens) / 1_000_000)
        }
        if tokens >= 1_000 {
            return String(format: "%.0fk", Double(tokens) / 1_000)
        }
        return "\(tokens)"
    }
}
