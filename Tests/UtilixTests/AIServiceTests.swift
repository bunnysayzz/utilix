import Foundation
#if DEBUG
@testable import UtilixCore

func runAIServiceTests() {

    // MARK: Cloudflare key parsing

    T.run("cloudflare key with account id first") {
        let service = AIService(apiKey: "myaccount123:cfut_secrettoken", provider: .cloudflare)
        T.expectEqual(service.resolvedBaseURL, "https://api.cloudflare.com/client/v4/accounts/myaccount123/ai/v1")
        T.expectEqual(service.resolvedAPIKey, "cfut_secrettoken")
    }

    T.run("cloudflare key with token first") {
        let service = AIService(apiKey: "cfut_secrettoken:myaccount123", provider: .cloudflare)
        T.expectEqual(service.resolvedBaseURL, "https://api.cloudflare.com/client/v4/accounts/myaccount123/ai/v1")
        T.expectEqual(service.resolvedAPIKey, "cfut_secrettoken")
    }

    T.run("non-cloudflare key passes through unchanged") {
        let service = AIService(apiKey: "sk-plain", provider: .openAI)
        T.expectEqual(service.resolvedBaseURL, AIProvider.openAI.baseURL)
        T.expectEqual(service.resolvedAPIKey, "sk-plain")
    }

    // MARK: Default models

    T.run("every provider has a non-empty default model") {
        // .customOpenAI resolves its model from the stored endpoint at runtime,
        // so it is exempt here (it gets one as soon as models are fetched).
        for provider in AIProvider.allCases where provider != .customOpenAI {
            let service = AIService(apiKey: "key", provider: provider)
            T.expectFalse(service.defaultModelId().isEmpty, "\(provider)")
        }
    }

    // MARK: Custom endpoint URL normalization

    T.run("custom base URL normalization appends /v1 to bare hosts") {
        T.expectEqual(APIKeyManager.normalizeCustomBaseURL("https://host.example.com/v1"), "https://host.example.com/v1")
        T.expectEqual(APIKeyManager.normalizeCustomBaseURL("https://host.example.com/"), "https://host.example.com/v1")
        T.expectEqual(APIKeyManager.normalizeCustomBaseURL("https://host.example.com"), "https://host.example.com/v1")
    }

    T.run("custom base URL normalization rejects garbage") {
        T.expectNil(APIKeyManager.normalizeCustomBaseURL("not a url"))
        T.expectNil(APIKeyManager.normalizeCustomBaseURL("ftp://host.example.com"))
        T.expectNil(APIKeyManager.normalizeCustomBaseURL(""))
    }

    T.run("custom base URL rejects plain http without opt-in") {
        // S2: a Bearer key over cleartext HTTP leaks on the wire, http
        // needs the explicit local-server opt-in, never by default.
        T.expectNil(APIKeyManager.normalizeCustomBaseURL("http://localhost:1234/v1"))
        T.expectEqual(APIKeyManager.normalizeCustomBaseURL("http://localhost:1234/v1", allowInsecureHTTP: true),
                      "http://localhost:1234/v1")
        T.expectEqual(APIKeyManager.normalizeCustomBaseURL("http://localhost:1234", allowInsecureHTTP: true),
                      "http://localhost:1234/v1")
    }

    T.run("anthropic default model is not a retired snapshot") {
        // Guards against regressing to a retired model ID, which silently
        // breaks the whole Anthropic path with 404s.
        let service = AIService(apiKey: "key", provider: .anthropic)
        T.expectFalse(service.defaultModelId().contains("20250514"), "sonnet-4 snapshot is retired")
        T.expectFalse(service.defaultModelId().contains("3-5"), "claude 3.5 models are retired")
    }

    T.run("google default model is not the retired 2.0-flash") {
        // gemini-2.0-flash was shut down 2026-06-01, requests to the
        // retired ID error immediately, and the S1 x-goog-api-key auth on
        // the OpenAI-compat route 404'd for every key, so Add & Validate
        // rejected even good Gemini keys.
        let service = AIService(apiKey: "key", provider: .google)
        T.expectEqual(service.defaultModelId(), "gemini-2.5-flash")
        T.expectFalse(service.defaultModelId().contains("2.0-flash"), "2.0-flash is retired")
        T.expectEqual(service.resolvedBaseURL, "https://generativelanguage.googleapis.com/v1beta/openai")
    }

    // MARK: ChatMessage → OpenAI wire format

    T.run("openai dictionary for a plain user message") {
        let dict = ChatMessage(role: .user, content: "hello").toOpenAIDictionary()
        T.expectEqual(dict["role"] as? String, "user")
        T.expectEqual(dict["content"] as? String, "hello")
        T.expectNil(dict["tool_calls"], "plain message must not carry tool_calls")
    }

    T.run("openai dictionary for a tool result") {
        let dict = ChatMessage(role: .tool, content: "result", toolCallId: "call_1").toOpenAIDictionary()
        T.expectEqual(dict["role"] as? String, "tool")
        T.expectEqual(dict["tool_call_id"] as? String, "call_1")
    }

    T.run("openai dictionary for an assistant message with tool calls") {
        let call = ToolCallResult(id: "call_1", name: "get_battery_info", arguments: "{}")
        let dict = ChatMessage(role: .assistant, content: "", toolCalls: [call]).toOpenAIDictionary()

        let toolCalls = try T.unwrap(dict["tool_calls"] as? [[String: Any]])
        T.expectEqual(toolCalls.count, 1)
        T.expectEqual(toolCalls.first?["id"] as? String, "call_1")
        let function = try T.unwrap(toolCalls.first?["function"] as? [String: Any])
        T.expectEqual(function["name"] as? String, "get_battery_info")
    }

    T.run("openai dictionary for a user message with an image") {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let dict = ChatMessage(role: .user, content: "what is this?", imageData: [png]).toOpenAIDictionary()

        let parts = try T.unwrap(dict["content"] as? [[String: Any]])
        T.expectEqual(parts.count, 2)
        T.expectEqual(parts.first?["type"] as? String, "image_url")
        T.expectEqual(parts.last?["type"] as? String, "text")
    }

    // MARK: ChatMessage → Anthropic wire format

    T.run("anthropic dictionary for a tool result") {
        let dict = ChatMessage(role: .tool, content: "42 items", toolCallId: "toolu_1").toAnthropicDictionary()

        // Anthropic has no "tool" role, results go back as user content blocks
        T.expectEqual(dict["role"] as? String, "user")
        let blocks = try T.unwrap(dict["content"] as? [[String: Any]])
        T.expectEqual(blocks.first?["type"] as? String, "tool_result")
        T.expectEqual(blocks.first?["tool_use_id"] as? String, "toolu_1")
    }

    T.run("anthropic dictionary for an assistant message with tool calls") {
        // Anthropic requires tool_use blocks on the assistant turn so that a
        // following tool_result can reference them, without this the API
        // rejects every tool round-trip.
        let call = ToolCallResult(id: "toolu_1", name: "get_clipboard", arguments: "{\"limit\": 3}")
        let dict = ChatMessage(role: .assistant, content: "Checking your clipboard.", toolCalls: [call]).toAnthropicDictionary()

        T.expectEqual(dict["role"] as? String, "assistant")
        let blocks = try T.unwrap(dict["content"] as? [[String: Any]])
        T.expectEqual(blocks.count, 2)
        T.expectEqual(blocks.first?["type"] as? String, "text")

        let toolUse = try T.unwrap(blocks.last)
        T.expectEqual(toolUse["type"] as? String, "tool_use")
        T.expectEqual(toolUse["id"] as? String, "toolu_1")
        T.expectEqual(toolUse["name"] as? String, "get_clipboard")
        let input = try T.unwrap(toolUse["input"] as? [String: Any])
        T.expectEqual(input["limit"] as? Int, 3)
    }

    T.run("anthropic dictionary with only tool calls has no empty text block") {
        let call = ToolCallResult(id: "toolu_2", name: "get_battery_info", arguments: "")
        let dict = ChatMessage(role: .assistant, content: "", toolCalls: [call]).toAnthropicDictionary()

        let blocks = try T.unwrap(dict["content"] as? [[String: Any]])
        T.expectEqual(blocks.count, 1, "empty text must not produce an empty text block")
        T.expectEqual(blocks.first?["type"] as? String, "tool_use")
    }

    // MARK: Error messages

    T.run("error messages are human readable") {        T.expectEqual(AIServiceError.httpError(statusCode: 401).errorDescription, "Invalid API key")
        T.expectEqual(AIServiceError.httpError(statusCode: 429).errorDescription, "Rate limit exceeded")
        T.expectEqual(AIServiceError.httpError(statusCode: 503).errorDescription, "Server error (503)")
        T.expectEqual(AIServiceError.providerError(message: "boom").errorDescription, "boom")
        T.expectEqual(AIServiceError.noAPIKey.errorDescription, "No API key configured")
    }

    T.run("anthropic validation: 200 valid, 401/403 invalid, rest throws") {
        // The old `statusCode != 401` registered dead keys as valid on
        // 500/429/400 and chat failed later with the user blaming the model.
        T.expect(try AIService.validateAnthropicStatus(200))
        T.expectFalse(try AIService.validateAnthropicStatus(401))
        T.expectFalse(try AIService.validateAnthropicStatus(403))
        for code in [400, 404, 429, 500, 529] {
            do {
                _ = try AIService.validateAnthropicStatus(code)
                T.fail("\(code) must throw, not validate either way")
            } catch let e as AIServiceError {
                T.expectEqual(e, .httpError(statusCode: code))
            } catch {
                T.fail("wrong error type for \(code): \(error)")
            }
        }
    }

    T.run("generation prefs drive the service") {
        let d = UserDefaults.standard
        let oldT = d.object(forKey: AIService.temperatureKey)
        let oldM = d.object(forKey: AIService.maxTokensKey)
        let oldS = d.object(forKey: AIService.streamResponsesKey)
        defer {
            if let oldT { d.set(oldT, forKey: AIService.temperatureKey) } else { d.removeObject(forKey: AIService.temperatureKey) }
            if let oldM { d.set(oldM, forKey: AIService.maxTokensKey) } else { d.removeObject(forKey: AIService.maxTokensKey) }
            if let oldS { d.set(oldS, forKey: AIService.streamResponsesKey) } else { d.removeObject(forKey: AIService.streamResponsesKey) }
        }
        d.set(0.0, forKey: AIService.temperatureKey)
        d.set(512.0, forKey: AIService.maxTokensKey)
        d.set(false, forKey: AIService.streamResponsesKey)
        let s = AIService(apiKey: "test", provider: .openAI)
        T.expectEqual(s.temperature, 0.0)
        T.expectEqual(s.maxTokens, 512)
        T.expectFalse(s.streamingEnabled)
        // Out-of-range values clamp instead of reaching the API.
        d.set(9.9, forKey: AIService.temperatureKey)
        d.set(-4.0, forKey: AIService.maxTokensKey)
        let clamped = AIService(apiKey: "test", provider: .openAI)
        T.expectEqual(clamped.temperature, 2.0)
        T.expectEqual(clamped.maxTokens, 1)
        // Oversized values clamp to the slider ceiling, never unbounded.
        d.set(100000.0, forKey: AIService.maxTokensKey)
        T.expectEqual(AIService(apiKey: "test", provider: .openAI).maxTokens, 8192)
    }
}
#endif
