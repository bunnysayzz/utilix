import Foundation
#if DEBUG
@testable import UtilixCore

/// Audit batch 7: `contextWindow` was declared per model and never read, so a
/// long conversation went to the provider in full and failed there. These pin
/// the budget arithmetic, the tool-pair invariant the providers enforce, and
/// the wording of the notice.
func runChatContextBudgetTests() {

    func msg(_ role: ChatMessage.Role, _ content: String) -> ChatMessage {
        ChatMessage(role: role, content: content)
    }

    // MARK: Estimation

    T.run("estimated tokens grow with content and never read as zero") {
        let short = ChatContextBudget.estimatedTokens(of: msg(.user, "hi"))
        let long = ChatContextBudget.estimatedTokens(of: msg(.user, String(repeating: "a", count: 4000)))
        T.expect(short > 0)
        T.expect(long > short)
        T.expect(long > 1000, "4000 characters is over a thousand tokens")
    }

    T.run("an attached image is counted as images, not as text") {
        let plain = ChatContextBudget.estimatedTokens(of: msg(.user, "look"))
        let withImage = ChatContextBudget.estimatedTokens(
            of: ChatMessage(role: .user, content: "look", imageData: [Data([0x1])])
        )
        T.expect(withImage - plain >= ChatContextBudget.tokensPerImage,
                 "the image must dominate the estimate, got \(withImage - plain)")
    }

    T.run("the budget leaves room for the reply and a margin") {
        let budget = ChatContextBudget.budget(contextWindow: 100_000, reserveForReply: 4_000)
        T.expect(budget < 96_000, "the reply reservation is subtracted")
        T.expect(budget > 80_000, "and it is not crippled: got \(budget)")
    }

    T.run("a tiny window still yields a usable budget instead of zero or negative") {
        T.expect(ChatContextBudget.budget(contextWindow: 500, reserveForReply: 4000) >= 256)
        T.expect(ChatContextBudget.budget(contextWindow: 0, reserveForReply: 0) >= 256)
    }

    // MARK: Fitting

    T.run("a short conversation is sent whole, with no notice") {
        let history = [msg(.system, "system"), msg(.user, "one"), msg(.assistant, "two")]
        let fitted = ChatContextBudget.fit(history, contextWindow: 128_000, reserveForReply: 2048)
        T.expect(fitted.didTrim == false)
        T.expectEqual(fitted.messages.count, 3)
        T.expectEqual(fitted.droppedCount, 0)
    }

    T.run("the system prompt survives a trim") {
        let history = [msg(.system, "you are Utilix")] + (0..<200).map { i in
            msg(i % 2 == 0 ? .user : .assistant, String(repeating: "x", count: 800) + "\(i)")
        }
        let fitted = ChatContextBudget.fit(history, contextWindow: 8_000, reserveForReply: 1024)
        T.expect(fitted.didTrim)
        T.expectEqual(fitted.messages.first?.role, .system)
        T.expectEqual(fitted.messages.first?.content, "you are Utilix")
    }

    T.run("trimming keeps the newest turns, not the oldest") {
        let history = [msg(.system, "s")] + (0..<100).map { i in msg(.user, "turn \(i) " + String(repeating: "y", count: 400)) }
        let fitted = ChatContextBudget.fit(history, contextWindow: 8_000, reserveForReply: 1024)
        T.expect(fitted.didTrim)
        T.expect(fitted.messages.last?.content.contains("turn 99") == true,
                 "the newest turn must always be present")
        T.expect(fitted.messages.contains { $0.content.contains("turn 0 ") } == false,
                 "the oldest turns are the ones dropped")
    }

    T.run("a trimmed tail never begins on an orphaned tool result") {
        // A tool result depends on the assistant turn that requested it;
        // providers reject an orphan with a 400 rather than answering.
        var history: [ChatMessage] = [msg(.system, "s")]
        for i in 0..<40 {
            history.append(msg(.user, "ask \(i) " + String(repeating: "z", count: 500)))
            history.append(ChatMessage(role: .assistant, content: "", toolCalls: [
                ToolCallResult(id: "c\(i)", name: "read_file", arguments: "{}")
            ]))
            history.append(ChatMessage(role: .tool, content: "result \(i)", toolCallId: "c\(i)"))
        }
        let fitted = ChatContextBudget.fit(history, contextWindow: 6_000, reserveForReply: 1024)
        T.expect(fitted.didTrim)
        let firstAfterSystem = fitted.messages.dropFirst().first
        T.expect(firstAfterSystem?.role != .tool,
                 "kept history starts on a \(firstAfterSystem?.role.rawValue ?? "nothing") message")
    }

    T.run("an empty history survives the fit") {
        let fitted = ChatContextBudget.fit([], contextWindow: 8_000, reserveForReply: 1024)
        T.expectEqual(fitted.messages.count, 0)
        T.expect(fitted.didTrim == false)
    }

    T.run("an oversized newest message is still sent rather than producing an empty request") {
        let history = [msg(.system, "s"), msg(.user, String(repeating: "q", count: 100_000))]
        let fitted = ChatContextBudget.fit(history, contextWindow: 8_000, reserveForReply: 2048)
        T.expectEqual(fitted.messages.count, 2)
        T.expectEqual(fitted.messages.last?.role, .user)
    }

    T.run("the notice names the count and never claims the history was lost") {
        let history = [msg(.system, "s")] + (0..<60).map { i in msg(.user, "m\(i) " + String(repeating: "w", count: 500)) }
        let fitted = ChatContextBudget.fit(history, contextWindow: 8_000, reserveForReply: 1024)
        let notice = ChatContextBudget.notice(for: fitted)
        T.expect(notice.contains("\(fitted.droppedCount)"), "the count is stated: \(notice)")
        T.expect(notice.contains("stay in your history"), "the user is told nothing was deleted")
        T.expect(notice.contains("new chat"), "and offered the way to restore full context")
    }

    T.run("a single dropped message reads as singular") {
        let result = ChatContextBudget.FitResult(messages: [], droppedCount: 1,
                                                 estimatedTokens: 10, budgetTokens: 8000)
        let notice = ChatContextBudget.notice(for: result)
        T.expect(notice.contains("1 earlier message was"), "got: \(notice)")
    }

    T.run("token counts are formatted compactly") {
        T.expectEqual(ChatContextBudget.formattedTokens(512), "512")
        T.expectEqual(ChatContextBudget.formattedTokens(128_000), "128k")
        T.expectEqual(ChatContextBudget.formattedTokens(1_048_576), "1.0M")
    }

    T.run("every well-known model context window yields a workable budget") {
        for (_, models) in AIModel.wellKnown {
            for model in models {
                let budget = ChatContextBudget.budget(contextWindow: model.contextWindow,
                                                      reserveForReply: 2048)
                T.expect(budget > 0, "\(model.id) has no usable budget")
            }
        }
    }

    T.run("composer meter reads tokens of the window, and flags the trim point") {
        T.expectEqual(ChatContextBudget.usageText(used: 0, window: 128_000),
                      "0 of 128k tokens")
        T.expectEqual(ChatContextBudget.usageText(used: 12_400, window: 128_000),
                      "12k of 128k tokens")
        T.expectEqual(ChatContextBudget.usageText(used: 1_048_576, window: 1_048_576),
                      "1.0M of 1.0M tokens")
        // A negative estimate is nonsense from the caller, not a negative
        // number in front of the user.
        T.expectEqual(ChatContextBudget.usageText(used: -5, window: 128_000),
                      "0 of 128k tokens")

        // The flag must agree exactly with the trimmer's boundary: at the
        // budget the request still fits, one token past it does not.
        let window = 8_192
        let reserve = 2_048
        let budget = ChatContextBudget.budget(contextWindow: window, reserveForReply: reserve)
        T.expectFalse(ChatContextBudget.isOverBudget(used: budget, window: window, reserveForReply: reserve))
        T.expect(ChatContextBudget.isOverBudget(used: budget + 1, window: window, reserveForReply: reserve))
        T.expectFalse(ChatContextBudget.isOverBudget(used: 10, window: window, reserveForReply: reserve))
    }

    T.run("the reply reserve readout matches what the service actually sends") {
        // One clamp, one source: the meter must not compute a different budget
        // from the request it is describing.
        let name = "utilix.tests.aiService.replyReserve"
        UserDefaults.standard.removePersistentDomain(forName: name)
        let defaults = UserDefaults(suiteName: name)!
        defer { UserDefaults.standard.removePersistentDomain(forName: name) }

        T.expectEqual(AIService.configuredMaxTokens(defaults: defaults), 2048)
        defaults.set(4096.0, forKey: AIService.maxTokensKey)
        T.expectEqual(AIService.configuredMaxTokens(defaults: defaults), 4096)
        // Hand-edited defaults must not send unbounded completions.
        defaults.set(999_999.0, forKey: AIService.maxTokensKey)
        T.expectEqual(AIService.configuredMaxTokens(defaults: defaults), 8192)
        defaults.set(0.0, forKey: AIService.maxTokensKey)
        T.expectEqual(AIService.configuredMaxTokens(defaults: defaults), 1)
    }
}
#endif
