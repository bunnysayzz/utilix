import Foundation

// MARK: - AI Service
// Pure-Swift, zero-dependency LLM networking layer.
// Supports OpenAI, Anthropic, Google Gemini, Groq, and OpenRouter APIs.
// Features: SSE streaming, tool/function calling, and provider abstraction.

class AIService: ObservableObject {
    
    // MARK: - Properties
    let apiKey: String
    let provider: AIProvider
    
    // MARK: - Dynamic Resolution Helpers
    var resolvedBaseURL: String {
        if provider == .cloudflare {
            let parts = apiKey.components(separatedBy: ":")
            let accountID = parts.count > 1 ? (parts[1].hasPrefix("cfut_") ? parts[0] : parts[1]) : "ACCOUNT_ID"
            return "https://api.cloudflare.com/client/v4/accounts/\(accountID)/ai/v1"
        }
        if provider == .customOpenAI {
            // Stored when the user adds their custom endpoint in Preferences.
            return APIKeyManager.customOpenAIBaseURL ?? "https://api.openai.com/v1"
        }
        return provider.baseURL
    }
    
    var resolvedAPIKey: String {
        if provider == .cloudflare {
            let parts = apiKey.components(separatedBy: ":")
            return parts.count > 1 ? (parts[1].hasPrefix("cfut_") ? parts[1] : parts[0]) : apiKey
        }
        return apiKey
    }
    
    // Configuration
    var temperature: Double = 0.7
    var maxTokens: Int = 2048
    var streamingEnabled: Bool = true

    /// UserDefaults keys shared with Settings → AI Settings. Single source so
    /// the UI and the service can never spell them apart.
    static let temperatureKey = "aiTemperature"
    static let maxTokensKey = "aiMaxTokens"
    static let streamResponsesKey = "aiStreamResponses"
    static let autoApproveSafeKey = "aiAutoApproveSafe"

    /// Read-only tools skip the approval dialog only while the user leaves
    /// "Auto-approve safe tools" on (default off, consent-first for fresh
    /// installs; existing choices are preserved). Flipping it off routes even
    /// safe tools through the normal consent flow.
    static var autoApprovesSafeTools: Bool {
        UserDefaults.standard.object(forKey: autoApproveSafeKey) as? Bool ?? false
    }

    /// The reply reserve for the current settings, clamped exactly as `init`
    /// clamps it. Static so a readout (the chat context meter) can compute the
    /// same budget the trimmer uses without holding a service instance, and so
    /// the two can never drift apart. Pinned by test.
    static func configuredMaxTokens(defaults: UserDefaults = .standard) -> Int {
        guard let m = defaults.object(forKey: maxTokensKey) as? Double else { return 2048 }
        return min(max(1, Int(m)), 8192)
    }

    /// Idle timeouts so a hung validate/list can never stall prefs/startup
    /// for the 60s URLSession default. Streaming gets a generous ceiling;
    /// user Stop still cancels immediately via Task cancellation.
    private static let quickTimeout: TimeInterval = 15
    private static let streamTimeout: TimeInterval = 300
    
    // MARK: - Initialization
    /// Generation prefs live in Settings → AI Settings (@AppStorage) and are
    /// read here, the single construction point for every chat, probe, and
    /// validation call, so the sliders actually drive behavior. Pinned by test.
    init(apiKey: String, provider: AIProvider) {
        self.apiKey = apiKey
        self.provider = provider
        let defaults = UserDefaults.standard
        if let t = defaults.object(forKey: Self.temperatureKey) as? Double {
            self.temperature = min(max(t, 0), 2)
        }
        // Upper clamp matches the Settings slider ceiling (256...8192):
        // hand-edited defaults must not send unbounded completions.
        self.maxTokens = Self.configuredMaxTokens(defaults: defaults)
        self.streamingEnabled = defaults.object(forKey: Self.streamResponsesKey) as? Bool ?? true
    }
    
    // MARK: - Validate Key
    func validateKey() async throws -> Bool {
        switch provider {
        case .anthropic:
            return try await validateAnthropicKey()
        case .google:
            return try await validateGoogleKey()
        case .apiFreeLLM:
            // Same cheap probe as every other host (GET .. + 200): a
            // non-empty check used to register dead keys as valid (P6).
            return try await validateAPIFreeLLMKey()
        default:
            // OpenAI-compatible providers (OpenAI, Groq, OpenRouter)
            return try await validateOpenAICompatibleKey()
        }
    }
    
    private func validateOpenAICompatibleKey() async throws -> Bool {
        guard let url = URL(string: "\(resolvedBaseURL)/models") else { throw AIServiceError.invalidResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.quickTimeout
        request.httpMethod = "GET"
        request.addValue("Bearer \(resolvedAPIKey)", forHTTPHeaderField: "Authorization")
        
        if provider == .openRouter {
            request.addValue("Utilix/1.0", forHTTPHeaderField: "HTTP-Referer")
            request.addValue("Utilix Mac Utility", forHTTPHeaderField: "X-Title")
        }
        
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else { return false }
        return httpResponse.statusCode == 200
    }
    
    private func validateGoogleKey() async throws -> Bool {
        // Google's OpenAI-compat endpoint (the app's baseURL for .google)
        // authenticates with `Authorization: Bearer`, verified live:
        // x-goog-api-key / ?key= / no-auth all 404 on this route, Bearer
        // reaches it. Key still never touches the URL (S1 rationale holds).
        guard let url = URL(string: "\(resolvedBaseURL)/models") else { throw AIServiceError.invalidResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.quickTimeout
        request.httpMethod = "GET"
        request.addValue("Bearer \(resolvedAPIKey)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else { return false }
        return httpResponse.statusCode == 200
    }

    /// APIFreeLLM validation: the chat route is a POST-only endpoint (no
    /// /models to probe), so validation sends a minimal 1-token probe with
    /// the same headers/body shape as chat. 200 = valid; 401/403 = bad key;
    /// anything else throws honestly (never a silent non-empty check).
    private func validateAPIFreeLLMKey() async throws -> Bool {
        guard let url = URL(string: resolvedBaseURL) else { throw AIServiceError.invalidResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.quickTimeout
        request.httpMethod = "POST"
        request.addValue("Bearer \(resolvedAPIKey)", forHTTPHeaderField: "Authorization")
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["message": "hi", "model": "apifreellm"]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else { return false }
        switch httpResponse.statusCode {
        case 200: return true
        case 401, 403: return false
        default: throw AIServiceError.httpError(statusCode: httpResponse.statusCode)
        }
    }
    
    private func validateAnthropicKey() async throws -> Bool {
        guard let url = URL(string: "\(resolvedBaseURL)/messages") else { throw AIServiceError.invalidResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.quickTimeout
        request.httpMethod = "POST"
        request.addValue(resolvedAPIKey, forHTTPHeaderField: "x-api-key")
        request.addValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")

        // Minimal request to test key validity
        let body: [String: Any] = [
            "model": "claude-haiku-4-5",
            "max_tokens": 1,
            "messages": [["role": "user", "content": "hi"]]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else { return false }
        // Verdict table (shared with validateAnthropicStatus, unit-tested):
        // 200 = key works; 401/403 = bad key (false, no throw — "invalid key"
        // is a normal outcome, not an error); 429/5xx = key unproven, throw
        // honestly instead of registering a dead key as valid (the old
        // `!= 401` counted 500/429/400 as valid and chat failed later).
        return try Self.validateAnthropicStatus(httpResponse.statusCode)
    }

    /// Pure verdict for an Anthropic validation probe. 200 → true;
    /// 401/403 → false; anything else → throw (rate-limit, outage, or bad
    /// request prove nothing about the key — failing OPEN registered dead
    /// keys as "valid" and the user blamed the model at chat time).
    /// Unit-tested (no network in the suite).
    static func validateAnthropicStatus(_ statusCode: Int) throws -> Bool {
        switch statusCode {
        case 200: return true
        case 401, 403: return false
        default: throw AIServiceError.httpError(statusCode: statusCode)
        }
    }
    
    // MARK: - List Models
    func listModels() async throws -> [AIModel] {
        switch provider {
        case .anthropic:
            return try await listAnthropicModels()

        case .google:
            return try await listGoogleModels()
            
        case .apiFreeLLM:
            return AIModel.wellKnown[.apiFreeLLM] ?? []
            
        default:
            return try await listOpenAICompatibleModels()
        }
    }
    
    private func listAnthropicModels() async throws -> [AIModel] {
        guard let url = URL(string: "\(resolvedBaseURL)/models") else {
            return AIModel.wellKnown[.anthropic] ?? []
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.quickTimeout
        request.httpMethod = "GET"
        request.addValue(resolvedAPIKey, forHTTPHeaderField: "x-api-key")
        request.addValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let (data, _) = try await URLSession.shared.data(for: request)

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let modelsArray = json["data"] as? [[String: Any]] else {
            return AIModel.wellKnown[.anthropic] ?? []
        }

        let models = modelsArray.compactMap { modelDict -> AIModel? in
            guard let id = modelDict["id"] as? String else { return nil }
            // AgentRouter sends `name`; some proxies send `display_name`.
            let name = (modelDict["display_name"] as? String)
                ?? (modelDict["name"] as? String)
                ?? formatModelName(id)
            return AIModel(
                id: id,
                name: name,
                provider: .anthropic,
                tier: determineTier(for: id),
                contextWindow: 200000
            )
        }

        return models.isEmpty ? (AIModel.wellKnown[.anthropic] ?? []) : models
    }

    private func listOpenAICompatibleModels() async throws -> [AIModel] {
        guard let url = URL(string: "\(resolvedBaseURL)/models") else {
            return AIModel.wellKnown[provider] ?? []
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.quickTimeout
        request.httpMethod = "GET"
        request.addValue("Bearer \(resolvedAPIKey)", forHTTPHeaderField: "Authorization")
        
        if provider == .openRouter {
            request.addValue("Utilix/1.0", forHTTPHeaderField: "HTTP-Referer")
        }
        
        let (data, _) = try await URLSession.shared.data(for: request)
        
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let modelsArray = json["data"] as? [[String: Any]] else {
            return AIModel.wellKnown[provider] ?? []
        }
        
        let models = modelsArray.compactMap { modelDict -> AIModel? in
            guard let id = modelDict["id"] as? String else { return nil }
            
            // Filter to only chat-capable models
            let lid = id.lowercased()
            let isChatModel = lid.contains("gpt") || lid.contains("llama") || lid.contains("claude") ||
                              lid.contains("gemini") || lid.contains("mixtral") || lid.contains("qwen") ||
                              lid.contains("deepseek") || lid.contains("grok") || lid.contains("command") ||
                              lid.contains("glm") || lid.contains("phi") || lid.contains("mistral") ||
                              lid.contains("nemotron") || lid.contains("hermes") || provider != .openAI
            guard isChatModel else { return nil }
            
            let tier = determineTier(for: id)
            let contextWindow = (modelDict["context_length"] as? Int) ?? 128000
            
            return AIModel(
                id: id,
                name: formatModelName(id),
                provider: provider,
                tier: tier,
                contextWindow: contextWindow
            )
        }
        
        return models.isEmpty ? (AIModel.wellKnown[provider] ?? []) : models
    }
    
    private func listGoogleModels() async throws -> [AIModel] {
        // Same Bearer rule as validateGoogleKey, key never in the URL, and
        // x-goog-api-key 404s on the OpenAI-compat route (verified live).
        guard let url = URL(string: "\(resolvedBaseURL)/models") else {
            return AIModel.wellKnown[.google] ?? []
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.quickTimeout
        request.httpMethod = "GET"
        request.addValue("Bearer \(resolvedAPIKey)", forHTTPHeaderField: "Authorization")
        
        let (data, _) = try await URLSession.shared.data(for: request)
        
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let modelsArray = json["models"] as? [[String: Any]] else {
            return AIModel.wellKnown[.google] ?? []
        }
        
        let models = modelsArray.compactMap { modelDict -> AIModel? in
            guard let name = modelDict["name"] as? String,
                  name.contains("gemini") else { return nil }
            
            let id = name.replacingOccurrences(of: "models/", with: "")
            let tier = determineTier(for: id)
            
            return AIModel(
                id: id,
                name: formatModelName(id),
                provider: .google,
                tier: tier,
                contextWindow: 1048576
            )
        }
        
        return models.isEmpty ? (AIModel.wellKnown[.google] ?? []) : models
    }
    
    // MARK: - Chat Completion (Streaming)
    func streamChat(
        messages: [ChatMessage],
        tools: [AgentTool]? = nil,
        onToken: @escaping (String) -> Void,
        onToolCall: @escaping (ToolCallResult) -> Void,
        onComplete: @escaping (ChatMessage) -> Void,
        onError: @escaping (Error) -> Void
    ) async {
        // "Stream responses" off means: still one request, but words arrive
        // with the final message instead of ticking in. The token sink is
        // swallowed (onComplete still delivers everything), so no separate
        // non-streaming networking path is needed per provider.
        let tokenSink: (String) -> Void = streamingEnabled ? onToken : { _ in }
        switch provider {
        case .anthropic:
            await streamAnthropicChat(messages: messages, tools: tools,
                                       onToken: tokenSink, onToolCall: onToolCall,
                                       onComplete: onComplete, onError: onError)
        case .apiFreeLLM:
            await queryAPIFreeLLMChat(messages: messages,
                                       onToken: tokenSink,
                                       onComplete: onComplete,
                                       onError: onError)
        default:
            // All OpenAI-compatible providers (OpenAI, Google Gemini, Groq, Cerebras, etc.)
            await streamOpenAIChat(messages: messages, tools: tools,
                                    onToken: tokenSink, onToolCall: onToolCall,
                                    onComplete: onComplete, onError: onError)
        }
    }
    

    // MARK: - OpenAI-Compatible Streaming
    private func streamOpenAIChat(
        messages: [ChatMessage],
        tools: [AgentTool]?,
        onToken: @escaping (String) -> Void,
        onToolCall: @escaping (ToolCallResult) -> Void,
        onComplete: @escaping (ChatMessage) -> Void,
        onError: @escaping (Error) -> Void
    ) async {
        let modelId = APIKeyManager.shared.selectedModel?.id ?? defaultModelId()
        guard let url = URL(string: "\(resolvedBaseURL)/chat/completions") else {
            await MainActor.run { onError(AIServiceError.invalidResponse) }
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.streamTimeout
        request.httpMethod = "POST"
        request.addValue("Bearer \(resolvedAPIKey)", forHTTPHeaderField: "Authorization")
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        
        if provider == .openRouter {
            request.addValue("Utilix/1.0", forHTTPHeaderField: "HTTP-Referer")
            request.addValue("Utilix Mac Utility", forHTTPHeaderField: "X-Title")
        }
        
        var body: [String: Any] = [
            "model": modelId,
            "messages": messages.map { $0.toOpenAIDictionary() },
            "stream": true,
            "temperature": temperature,
            "max_tokens": maxTokens
        ]
        
        if let tools = tools, !tools.isEmpty {
            body["tools"] = tools.map { $0.toOpenAIDictionary() }
            body["tool_choice"] = "auto"
        }
        
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } catch {
            await MainActor.run { onError(error) }
            return
        }

        do {
            let (asyncBytes, response) = try await URLSession.shared.bytes(for: request)

            guard let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200 else {
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
                print("❌ API request failed (HTTP \(statusCode))")
                await MainActor.run { onError(AIServiceError.httpError(statusCode: statusCode)) }
                return
            }
            
            var fullContent = ""
            var toolCallBuffers: [String: ToolCallBuffer] = [:]
            var dispatchedToolCalls = false

            for try await line in asyncBytes.lines {
                try Task.checkCancellation()
                guard line.hasPrefix("data: ") else { continue }
                let payload = String(line.dropFirst(6))

                if payload == "[DONE]" { break }

                guard let data = payload.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    continue
                }

                // HTTP-200 error envelopes (proxy-style {"error": ...} with
                // no choices): the old parser skipped them and ended the turn
                // with an empty reply + no error, tool calls silently died.
                if let proxyMessage = SSEToolCallParsing.errorMessage(in: json) {
                    await MainActor.run { onError(AIServiceError.providerError(message: proxyMessage)) }
                    return
                }

                guard let choices = json["choices"] as? [[String: Any]],
                      let firstChoice = choices.first,
                      let delta = firstChoice["delta"] as? [String: Any] else {
                    continue
                }

                // Handle content tokens
                if let content = delta["content"] as? String {
                    fullContent += content
                    await MainActor.run { onToken(content) }
                }

                // Handle tool calls
                if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                    for tc in toolCalls {
                        let index = tc["index"] as? Int ?? 0
                        let id = tc["id"] as? String
                        let function = tc["function"] as? [String: Any]
                        let name = function?["name"] as? String
                        // Reference servers stream arguments as a String;
                        // some proxies send the decoded object, normalize
                        // instead of dropping (empty-args calls).
                        let argChunk = SSEToolCallParsing.normalizeArguments(function?["arguments"])

                        let key = "\(index)"

                        if toolCallBuffers[key] == nil {
                            toolCallBuffers[key] = ToolCallBuffer(
                                id: id ?? UUID().uuidString,
                                name: name ?? "",
                                arguments: ""
                            )
                        }

                        if let name = name, !name.isEmpty {
                            toolCallBuffers[key]?.name = name
                        }
                        if !argChunk.isEmpty {
                            toolCallBuffers[key]?.arguments += argChunk
                        }
                    }
                }

                // Message-level tool_calls (some proxies put the complete
                // call on the message instead of streaming deltas): seed the
                // buffers so the end-of-stream dispatch below still fires.
                if let message = firstChoice["message"] as? [String: Any],
                   let messageCalls = message["tool_calls"] as? [[String: Any]] {
                    for (offset, tc) in messageCalls.enumerated() {
                        let function = tc["function"] as? [String: Any]
                        let name = function?["name"] as? String ?? ""
                        let args = SSEToolCallParsing.normalizeArguments(function?["arguments"])
                        let key = "msg-\(offset)"
                        if toolCallBuffers[key] == nil {
                            toolCallBuffers[key] = ToolCallBuffer(
                                id: tc["id"] as? String ?? UUID().uuidString,
                                name: name,
                                arguments: args
                            )
                        }
                    }
                }

                // Check for finish_reason
                if let finishReason = firstChoice["finish_reason"] as? String {
                    if finishReason == "tool_calls" {
                        // Process all buffered tool calls (index order, named
                        // only, no phantom `Unknown tool ''`).
                        dispatchedToolCalls = true
                        for buffer in SSEToolCallParsing.named(SSEToolCallParsing.ordered(toolCallBuffers)) {
                            let result = ToolCallResult(
                                id: buffer.id,
                                name: buffer.name,
                                arguments: buffer.arguments
                            )
                            await MainActor.run { onToolCall(result) }
                        }
                    }
                }
            }

            // Providers that stream tool calls but end with finish_reason
            // "stop" (tool JSON arrived as deltas/content instead): dispatch
            // whatever was buffered so the agent loop still sees them.
            if !dispatchedToolCalls && !toolCallBuffers.isEmpty {
                for buffer in SSEToolCallParsing.named(SSEToolCallParsing.ordered(toolCallBuffers)) {
                    let result = ToolCallResult(id: buffer.id, name: buffer.name, arguments: buffer.arguments)
                    await MainActor.run { onToolCall(result) }
                }
            }

            let completeMessage = ChatMessage(
                role: .assistant,
                content: fullContent,
                toolCalls: toolCallBuffers.values.map {
                    ToolCallResult(id: $0.id, name: $0.name, arguments: $0.arguments)
                }
            )
            await MainActor.run { onComplete(completeMessage) }

        } catch {
            if Self.isCancellation(error) { return }
            await MainActor.run { onError(error) }
        }
    }

    // MARK: - Anthropic Streaming
    private func streamAnthropicChat(
        messages: [ChatMessage],
        tools: [AgentTool]?,
        onToken: @escaping (String) -> Void,
        onToolCall: @escaping (ToolCallResult) -> Void,
        onComplete: @escaping (ChatMessage) -> Void,
        onError: @escaping (Error) -> Void
    ) async {
        let modelId = APIKeyManager.shared.selectedModel?.id ?? defaultModelId()
        guard let url = URL(string: "\(resolvedBaseURL)/messages") else {
            await MainActor.run { onError(AIServiceError.invalidResponse) }
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.streamTimeout
        request.httpMethod = "POST"
        request.addValue(resolvedAPIKey, forHTTPHeaderField: "x-api-key")
        request.addValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        
        // Convert messages to Anthropic format (separate system message)
        let systemMessage = messages.first(where: { $0.role == .system })?.content ?? ""
        let userMessages = messages.filter { $0.role != .system }.map { $0.toAnthropicDictionary() }
        
        var body: [String: Any] = [
            "model": modelId,
            "messages": userMessages,
            "max_tokens": maxTokens,
            "stream": true
        ]
        
        if !systemMessage.isEmpty {
            body["system"] = systemMessage
        }
        
        if let tools = tools, !tools.isEmpty {
            body["tools"] = tools.map { $0.toAnthropicDictionary() }
        }
        
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } catch {
            await MainActor.run { onError(error) }
            return
        }

        do {
            let (asyncBytes, response) = try await URLSession.shared.bytes(for: request)

            guard let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200 else {
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
                print("❌ Anthropic API request failed (HTTP \(statusCode))")
                await MainActor.run { onError(AIServiceError.httpError(statusCode: statusCode)) }
                return
            }
            
            var fullContent = ""
            var currentToolId = ""
            var currentToolName = ""
            var currentToolArgs = ""
            var toolCalls: [ToolCallResult] = []
            
            for try await line in asyncBytes.lines {
                try Task.checkCancellation()
                guard line.hasPrefix("data: ") else { continue }
                let payload = String(line.dropFirst(6))
                
                guard let data = payload.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    continue
                }
                
                let eventType = json["type"] as? String ?? ""
                
                switch eventType {
                case "content_block_start":
                    if let contentBlock = json["content_block"] as? [String: Any],
                       contentBlock["type"] as? String == "tool_use" {
                        currentToolId = contentBlock["id"] as? String ?? UUID().uuidString
                        currentToolName = contentBlock["name"] as? String ?? ""
                        currentToolArgs = ""
                    }
                    
                case "content_block_delta":
                    if let delta = json["delta"] as? [String: Any] {
                        if let text = delta["text"] as? String {
                            fullContent += text
                            await MainActor.run { onToken(text) }
                        }
                        if let partialJson = delta["partial_json"] as? String {
                            currentToolArgs += partialJson
                        } else if let inputJson = delta["input_json"] {
                            // input_json_delta variant: same accumulation,
                            // normalized like the OpenAI path.
                            currentToolArgs += SSEToolCallParsing.normalizeArguments(inputJson)
                        }
                    }
                    
                case "content_block_stop":
                    if !currentToolName.isEmpty {
                        let result = ToolCallResult(
                            id: currentToolId,
                            name: currentToolName,
                            arguments: currentToolArgs
                        )
                        toolCalls.append(result)
                        await MainActor.run { onToolCall(result) }
                        currentToolName = ""
                        currentToolArgs = ""
                    }
                    
                case "error":
                    // Mid-stream API error event, surface it instead of finishing "successfully"
                    let errorInfo = json["error"] as? [String: Any]
                    let message = errorInfo?["message"] as? String ?? "The AI provider reported an error."
                    await MainActor.run { onError(AIServiceError.providerError(message: message)) }
                    return

                case "message_stop":
                    break

                default:
                    break
                }
            }

            let completeMessage = ChatMessage(role: .assistant, content: fullContent, toolCalls: toolCalls)
            await MainActor.run { onComplete(completeMessage) }

        } catch {
            if Self.isCancellation(error) { return }
            await MainActor.run { onError(error) }
        }
    }
    
    // MARK: - APIFreeLLM Custom Chat
    private func queryAPIFreeLLMChat(
        messages: [ChatMessage],
        onToken: @escaping (String) -> Void,
        onComplete: @escaping (ChatMessage) -> Void,
        onError: @escaping (Error) -> Void
    ) async {
        let content = messages.last?.content ?? ""
        let modelId = APIKeyManager.shared.selectedModel?.id ?? "apifreellm"
        
        guard let url = URL(string: resolvedBaseURL) else {
            onError(AIServiceError.invalidResponse)
            return
        }
        
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.quickTimeout
        request.httpMethod = "POST"
        request.addValue("Bearer \(resolvedAPIKey)", forHTTPHeaderField: "Authorization")
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        
        let body: [String: Any] = [
            "message": content,
            "model": modelId
        ]
        
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 500
                await MainActor.run { onError(AIServiceError.httpError(statusCode: code)) }
                return
            }

            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let responseText = json["response"] as? String {
                await MainActor.run {
                    onToken(responseText)
                    onComplete(ChatMessage(role: .assistant, content: responseText))
                }
            } else {
                await MainActor.run { onError(AIServiceError.invalidResponse) }
            }
        } catch {
            if Self.isCancellation(error) { return }
            await MainActor.run { onError(error) }
        }
    }
    
    // MARK: - Helpers
    /// A user-initiated stop cancels the task; that must not surface as an error.
    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        return (error as? URLError)?.code == .cancelled
    }

    func defaultModelId() -> String {
        switch provider {
        case .openAI: return "gpt-4o-mini"
        case .anthropic: return "claude-sonnet-4-6"
        // gemini-2.0-flash was shut down 2026-06-01 (Google deprecation
        // table → gemini-3.x-flash). 2.5-flash has no shutdown date; the
        // live models endpoint + well-known 2.5-pro both stay current.
        case .google: return "gemini-2.5-flash"
        case .groq: return "llama-3.3-70b-versatile"
        case .openRouter: return "meta-llama/llama-3.3-70b-instruct:free"
        case .cerebras: return "llama3.3-70b"
        case .huggingFace: return "meta-llama/Llama-3.3-70B-Instruct"
        case .nvidiaNIM: return "meta/llama-3.1-8b-instruct"
        case .togetherAI: return "meta-llama/Llama-3.3-70B-Instruct-Turbo"
        case .fireworks: return "accounts/fireworks/models/llama-v3p3-70b-instruct"
        case .deepSeek: return "deepseek-chat"
        case .apiFreeLLM: return "apifreellm"
        case .llmAPI: return "gpt-4o"
        case .mistral: return "open-mistral-nemo"
        case .githubModels: return "gpt-4o-mini"
        case .cloudflare: return "@cf/meta/llama-3.1-8b-instruct"
        case .shuttleAI: return "gpt-oss-20b"
        case .klusterAI: return "deepseek-r1"
        case .zhipu: return "glm-4.5-air"
        case .sambaNova: return "Meta-Llama-3.3-70B-Instruct"
        case .hyperbolic: return "meta-llama/Meta-Llama-3.1-70B-Instruct"
        case .novita: return "meta-llama/llama-3.3-70b-instruct"
        case .swiftRouter: return "gpt-4o"
        case .siliconFlow: return "Qwen/Qwen2.5-7B-Instruct"
        case .cohere: return "command-r7b-12-2024"
        case .nagaAI: return "glm-4.5-air"
        case .aiHubMix: return "gpt-4o-mini"
        case .deepInfra: return "meta-llama/Meta-Llama-3.1-70B-Instruct"
        case .aimlAPI: return "gpt-4o"
        case .xAI: return "grok-2-1212"
        case .perplexity: return "sonar"
        case .zukijourney: return "gpt-4o"
        case .moonshotAI: return "moonshot-v1-128k"
        case .nebius: return "meta-llama/Meta-Llama-3.1-70B-Instruct"
        case .upstage: return "solar-pro-2-preview"
        case .agentRouter: return "deepseek/deepseek-v4-flash"
        case .ai21: return "jamba-large"
        case .alibabaQwen: return "qwen-plus"
        case .baiduQianfan: return "ernie-speed-8k"
        case .byteDance: return "doubao-lite-4k"
        case .minimax: return "MiniMax-M2.1"
        case .reka: return "reka-flash"
        case .stepFun: return "step-1-flash"
        case .tencentHunyuan: return "hunyuan-lite"
        case .lepton: return "llama-3.3-70b"
        case .friendli: return "llama-3.1-8b"
        case .morph: return "morph-qwen35-397b"
        case .anyscale: return "llama-3.3-70b"
        case .inferencenet: return "llama-3.3-70b"
        case .arcee: return "trinity-large"
        case .parasail: return "llama-3.3-70b"
        case .infermatic: return "llama-3.3-70b"
        case .featherless: return "llama-3.3-70b"
        case .chutes: return "llama-3.3-70b"
        case .requesty: return "gpt-4o-mini"
        case .helicone: return "gpt-4o-mini"
        case .vercelGateway: return "gpt-4o-mini"
        case .cortecs: return "llama-3.3-70b"
        case .llmGateway: return "gpt-4o-mini"
        case .zenmux: return "llama-3.3-70b"
        case .opencodeZen: return "gpt-4o-mini"
        case .akash: return "llama-3.3-70b"
        case .atlasCloud: return "llama-3.3-70b"
        case .ionet: return "llama-3.3-70b"
        case .nextbit: return "qwen-3-35b"
        case .venice: return "llama-3.3-70b"
        case .wafer: return "llama-3.3-70b"
        case .ovhcloud: return "llama-3.1-70b"
        case .switchpoint: return "gpt-4o-mini"
        case .discountedTokens: return "gpt-4o-mini"
        case .customOpenAI: return APIKeyManager.customOpenAIDefaultModelId ?? ""
        }
    }
    
    private func determineTier(for modelId: String) -> AIModel.Tier {
        let id = modelId.lowercased()
        if id.contains("mini") || id.contains("flash") || id.contains("haiku") || id.contains("8b") {
            return .fast
        }
        if id.contains("llama") || id.contains("mixtral") || id.contains("qwen") {
            return .budget
        }
        return .premium
    }
    
    private func formatModelName(_ id: String) -> String {
        // Strip provider prefix for OpenRouter models
        let cleaned = id.components(separatedBy: "/").last ?? id
        return cleaned
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .capitalized
    }
}

// MARK: - Error Types
enum AIServiceError: Error, LocalizedError, Equatable {
    case httpError(statusCode: Int)
    case invalidResponse
    case noAPIKey
    case providerNotConfigured
    case providerError(message: String)

    var errorDescription: String? {
        switch self {
        case .httpError(let code):
            switch code {
            case 401: return "Invalid API key"
            case 403: return "Access denied"
            case 429: return "Rate limit exceeded"
            case 500...599: return "Server error (\(code))"
            default: return "HTTP error \(code)"
            }
        case .invalidResponse: return "Invalid response from AI provider"
        case .noAPIKey: return "No API key configured"
        case .providerNotConfigured: return "AI provider not configured"
        case .providerError(let message): return message
        }
    }
}

// MARK: - Chat Message Model
struct ChatMessage: Identifiable {
    let id: String
    let role: Role
    let content: String
    var toolCalls: [ToolCallResult]
    var toolCallId: String?
    var imageData: [Data]?  // PNG image data for vision API
    
    enum Role: String, Codable {
        case system
        case user
        case assistant
        case tool
    }
    
    init(role: Role, content: String, toolCalls: [ToolCallResult] = [], toolCallId: String? = nil, imageData: [Data]? = nil) {
        self.id = UUID().uuidString
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolCallId = toolCallId
        self.imageData = imageData
    }
    
    func toOpenAIDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "role": role.rawValue
        ]
        
        // Multi-modal content (images + text) for user messages
        if role == .user, let images = imageData, !images.isEmpty {
            var contentParts: [[String: Any]] = []
            for imgData in images {
                let base64 = imgData.base64EncodedString()
                contentParts.append([
                    "type": "image_url",
                    "image_url": ["url": "data:image/png;base64,\(base64)"]
                ])
            }
            contentParts.append([
                "type": "text",
                "text": content
            ])
            dict["content"] = contentParts
        } else {
            dict["content"] = content
        }
        
        if role == .tool, let toolCallId = toolCallId {
            dict["tool_call_id"] = toolCallId
        }
        
        if !toolCalls.isEmpty && role == .assistant {
            dict["tool_calls"] = toolCalls.map { tc in
                [
                    "id": tc.id,
                    "type": "function",
                    "function": [
                        "name": tc.name,
                        "arguments": tc.arguments
                    ]
                ] as [String: Any]
            }
        }
        
        return dict
    }
    
    func toAnthropicDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "role": role == .tool ? "user" : role.rawValue,
        ]
        
        if role == .tool, let toolCallId = toolCallId {
            dict["content"] = [
                [
                    "type": "tool_result",
                    "tool_use_id": toolCallId,
                    "content": content
                ]
            ]
        } else if role == .assistant, !toolCalls.isEmpty {
            // Anthropic requires tool_use blocks on the assistant turn so that
            // subsequent tool_result blocks can reference them.
            var contentParts: [[String: Any]] = []
            if !content.isEmpty {
                contentParts.append(["type": "text", "text": content])
            }
            for tc in toolCalls {
                var input: [String: Any] = [:]
                if let data = tc.arguments.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    input = parsed
                }
                contentParts.append([
                    "type": "tool_use",
                    "id": tc.id,
                    "name": tc.name,
                    "input": input
                ])
            }
            dict["content"] = contentParts
        } else if role == .user, let images = imageData, !images.isEmpty {
            // Anthropic multi-modal format
            var contentParts: [[String: Any]] = []
            for imgData in images {
                let base64 = imgData.base64EncodedString()
                contentParts.append([
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": "image/png",
                        "data": base64
                    ]
                ])
            }
            contentParts.append([
                "type": "text",
                "text": content
            ])
            dict["content"] = contentParts
        } else {
            dict["content"] = content
        }
        
        return dict
    }
}

// MARK: - Tool Call Buffers
struct ToolCallBuffer {
    let id: String
    var name: String
    var arguments: String
}

/// Pure SSE tool-call helpers (OpenAI-compatible `delta.tool_calls` shape).
/// Static + Foundation-only so unit tests can prove proxy-robustness without
/// networking. Proxied models (AgentRouter/DeepSeek, OpenRouter, etc.) drift
/// from the reference shape: HTTP-200 error envelopes, object-form
/// arguments, tool JSON streamed as content with finish_reason "stop", and
/// out-of-order multi-call chunks. The live parsers below delegate here.
enum SSEToolCallParsing {
    /// Error message when a 200-chunk carries an error envelope instead of
    /// choices (OpenRouter-style proxies). Nil when this is a normal chunk.
    static func errorMessage(in json: [String: Any]) -> String? {
        if let err = json["error"] as? [String: Any],
           let message = err["message"] as? String, !message.isEmpty {
            return message
        }
        if let err = json["error"] as? String, !err.isEmpty {
            return err
        }
        return nil
    }

    /// Normalizes one `function.arguments` value to the JSON string the
    /// executor parses. Reference servers send a String; some proxies send
    /// the decoded object (or a number/bool), dropping those silently
    /// produced empty-args calls. Non-string values re-encode (fragments
    /// allowed, so scalars survive verbatim); null/NSNull becomes "" (no
    /// args) rather than the literal "null".
    static func normalizeArguments(_ value: Any?) -> String {
        guard let value else { return "" }
        if let s = value as? String { return s }
        if value is NSNull { return "" }
        if let data = try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed),
           let s = String(data: data, encoding: .utf8) {
            return s
        }
        return ""
    }

    /// Sorts buffered calls by chunk index (the buffers dict is keyed by
    /// index-as-string but iterated unordered, parallel-call order used to
    /// be nondeterministic, mis-ordering `remainingToolCalls`).
    static func ordered(_ buffers: [String: ToolCallBuffer]) -> [ToolCallBuffer] {
        buffers.sorted { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) }.map(\.value)
    }

    /// Drops phantom empty-name buffers (malformed deltas used to surface as
    /// `Unknown tool ''` in the transcript).
    static func named(_ buffers: [ToolCallBuffer]) -> [ToolCallBuffer] {
        buffers.filter { !$0.name.isEmpty }
    }
}

struct ToolCallResult: Identifiable {
    let id: String
    let name: String
    let arguments: String
}
