import Foundation
#if DEBUG
@testable import UtilixCore

/// AgentRouter (DeepSeek V4 via OpenAI-compatible proxy) wiring.
/// The base URL is hardcoded in code, the user only ever pastes the key,
/// which lives in the Keychain and must never appear in source.
func runAgentRouterTests() {

    // MARK: Endpoint (hardcoded, user never types it)

    T.run("agentRouter base URL is the live v1 endpoint") {
        let base = AIProvider.agentRouter.baseURL
        T.expectEqual(base, "https://agentrouter-5c61ba90b667.herokuapp.com/v1")
        T.expect(base.hasPrefix("https://"), "must be https")
        T.expectFalse(base.contains("deepseek-console"), "stale endpoint must be gone")
    }

    T.run("agentRouter endpoint URLs are well-formed") {
        let base = AIProvider.agentRouter.baseURL
        T.expect(URL(string: "\(base)/models") != nil, "/models URL invalid")
        T.expect(URL(string: "\(base)/chat/completions") != nil, "/chat/completions URL invalid")
        T.expectFalse(base.hasSuffix("/"), "no trailing slash (callers append paths)")
    }

    T.run("service resolves the hardcoded endpoint, not user input") {
        let service = AIService(apiKey: "dsk-test", provider: .agentRouter)
        T.expectEqual(service.resolvedBaseURL, AIProvider.agentRouter.baseURL)
    }

    // MARK: Key routing (dsk- keys probe ONLY AgentRouter)

    T.run("dsk- key routes solely to agentRouter") {
        T.expectEqual(APIKeyManager.detectProvider(from: "dsk-abc123"), .agentRouter)
        T.expectEqual(APIKeyManager.findCandidates(for: "dsk-abc123"), [.agentRouter])
    }

    T.run("key material passes through unmangled, never embedded") {
        // The key travels Keychain -> Authorization header only. The provider
        // must not rewrite it (Cloudflare-style splitting) or bake one in.
        let key = "dsk-abc123"
        let service = AIService(apiKey: key, provider: .agentRouter)
        T.expectEqual(service.resolvedAPIKey, key)
    }

    // MARK: Models (autodetect list + fallback)

    T.run("default model is a known flash model") {
        let service = AIService(apiKey: "dsk-test", provider: .agentRouter)
        T.expectEqual(service.defaultModelId(), "deepseek/deepseek-v4-flash")
    }

    T.run("well-known fallback covers the console models") {
        let ids = (AIModel.wellKnown[.agentRouter] ?? []).map(\.id)
        T.expect(ids.contains("deepseek/deepseek-v4-flash"), "flash fallback missing")
        T.expect(ids.contains("deepseek/deepseek-v4-pro"), "pro fallback missing")
        for model in AIModel.wellKnown[.agentRouter] ?? [] {
            T.expectEqual(model.provider, .agentRouter, "\(model.id) misfiled")
            T.expect(model.contextWindow > 0, "\(model.id) has no context window")
        }
    }

    T.run("provider metadata is complete for settings UI") {
        T.expectEqual(AIProvider.agentRouter.displayName, "AgentRouter (DeepSeek V4)")
        T.expectFalse(AIProvider.agentRouter.icon.isEmpty, "missing icon")
        T.expectFalse(AIProvider.agentRouter.accentColor.isEmpty, "missing accent")
    }
}
#endif
