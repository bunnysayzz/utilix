import Foundation
#if DEBUG
@testable import UtilixCore

func runAPIKeyManagerTests() {

    // MARK: Provider detection (unambiguous prefixes)

    T.run("detects providers from unambiguous prefixes") {
        let cases: [(String, AIProvider)] = [
            ("sk-ant-api03-abcdef", .anthropic),
            ("gsk_abcdef", .groq),
            ("sk-or-v1-abcdef", .openRouter),
            ("AIzaSyABCDEF", .google),
            ("csk-abcdef", .cerebras),
            ("hf_abcdef", .huggingFace),
            ("nvapi-abcdef", .nvidiaNIM),
            ("tgp_abcdef", .togetherAI),
            ("fw_abcdef", .fireworks),
            ("apf_abcdef", .apiFreeLLM),
            ("llmapi_abcdef", .llmAPI),
            ("github_pat_abcdef", .githubModels),
            ("cfut_abcdef", .cloudflare),
            ("shuttle-abcdef", .shuttleAI),
            ("sk_live_abcdef", .hyperbolic),
            ("sk_abcdef", .novita),
        ]
        for (key, expected) in cases {
            T.expectEqual(APIKeyManager.detectProvider(from: key), expected, "key \(key)")
        }
    }

    T.run("detection ignores surrounding whitespace") {
        T.expectEqual(APIKeyManager.detectProvider(from: "  sk-ant-abc \n"), .anthropic)
    }

    T.run("generic sk- key defaults to OpenAI") {
        T.expectEqual(APIKeyManager.detectProvider(from: "sk-" + String(repeating: "a", count: 45)), .openAI)
    }

    T.run("UUID-shaped key detects Kluster AI") {
        T.expectEqual(APIKeyManager.detectProvider(from: UUID().uuidString), .klusterAI)
    }

    T.run("32-char alphanumeric key detects Mistral") {
        T.expectEqual(APIKeyManager.detectProvider(from: String(repeating: "a1B2", count: 8)), .mistral)
    }

    T.run("empty or garbage key detects nothing") {
        T.expectNil(APIKeyManager.detectProvider(from: ""))
        T.expectNil(APIKeyManager.detectProvider(from: "???!!!"))
    }

    T.run("detects providers added from the AgentOS detect table") {
        T.expectEqual(APIKeyManager.detectProvider(from: "sk-moon-v1-abc"), .moonshotAI)
        T.expectEqual(APIKeyManager.detectProvider(from: "nb-jwt-abc"), .nebius)
        T.expectEqual(APIKeyManager.detectProvider(from: "up_abcdef"), .upstage)
        T.expectEqual(APIKeyManager.detectProvider(from: "dsk-582d856cdd5d4573b1105b6aadaf87fe"), .agentRouter)
        T.expectEqual(APIKeyManager.detectProvider(from: "dinfra_abc"), .deepInfra)
        T.expectEqual(APIKeyManager.detectProvider(from: "hyp-abc"), .hyperbolic)
        T.expectEqual(APIKeyManager.detectProvider(from: "nvita-abc"), .novita)
        T.expectEqual(APIKeyManager.detectProvider(from: "v2Sq_abc"), .mistral)
    }

    T.run("sk-moon keys are not swallowed by the generic sk- rule") {
        T.expectEqual(APIKeyManager.findCandidates(for: "sk-moon-v1-abc"), [.moonshotAI])
        T.expectEqual(APIKeyManager.findCandidates(for: "nb-jwt-abc"), [.nebius])
        T.expectEqual(APIKeyManager.findCandidates(for: "up_abcdef"), [.upstage])
        T.expectEqual(APIKeyManager.findCandidates(for: "dsk-582d856cdd5d4573b1105b6aadaf87fe"), [.agentRouter])
        T.expectEqual(APIKeyManager.findCandidates(for: "sk-proj-abc"), [.openAI])
        T.expectEqual(APIKeyManager.findCandidates(for: "ghp_abc"), [.githubModels])
    }

    // MARK: Key preview masking

    T.run("key preview masks the middle of a key") {
        let preview = APIKeyManager.keyPreview("sk-ant-api03-abcdefgh")
        T.expectEqual(preview, "sk-ant…efgh")
        T.expectFalse(preview.contains("api03"), "preview must not leak the middle of the key")
    }

    T.run("key preview degrades gracefully for short keys") {
        T.expectEqual(APIKeyManager.keyPreview("abc"), "abc…")
    }

    // MARK: Vault access classification (vestigial pre-migration slot)

    T.run("keychain blocked statuses cover the prompt family") {
        // errSecItemNotFound (truly gone) is NOT blocked: the stitch path
        // owns it. Everything that means "would prompt / wrong ACL" is.
        // Post-migration the DB path never produces these (silent by
        // construction); the classifier stays for the one-time migrator.
        T.expect(APIKeyManager.isAccessBlocked(errSecInteractionNotAllowed))
        T.expect(APIKeyManager.isAccessBlocked(errSecAuthFailed))
        T.expect(APIKeyManager.isAccessBlocked(errSecUserCanceled))
        T.expect(APIKeyManager.isAccessBlocked(errSecMissingEntitlement))
        T.expectFalse(APIKeyManager.isAccessBlocked(errSecItemNotFound))
        T.expectFalse(APIKeyManager.isAccessBlocked(errSecSuccess))
    }

    T.run("empty vault probes ok without touching secrets") {
        // No configured providers → nothing to block, banner stays hidden.
        T.expectEqual(APIKeyManager.probeKeychainAccess(configured: [], interactive: false), .ok)
    }

    // MARK: Lazy vault (no vault I/O at load; unlock on send)

    T.run("cached vault restores providers + previews without secrets") {
        // Cache round-trips the non-secret UI state; unknown raws drop,
        // and no secret material is ever representable in the cache.
        let suite = UserDefaults(suiteName: "UtilixTestVaultCache")!
        suite.removePersistentDomain(forName: "UtilixTestVaultCache")
        suite.set(["openai", "bogus-provider", "anthropic"], forKey: "aiCachedProviders")
        suite.set(["openai": "sk-ant…efgh"], forKey: "aiCachedPreviews")
        let cached = APIKeyManager.cachedVault(from: suite)
        T.expectEqual(cached.providers, [.openAI, .anthropic])
        T.expectEqual(cached.previews["openai"], "sk-ant…efgh")
        T.expectEqual(cached.previews["anthropic"], nil)
        suite.removePersistentDomain(forName: "UtilixTestVaultCache")
    }

    T.run("empty vault cache restores nothing") {
        let suite = UserDefaults(suiteName: "UtilixTestVaultCacheEmpty")!
        suite.removePersistentDomain(forName: "UtilixTestVaultCacheEmpty")
        let cached = APIKeyManager.cachedVault(from: suite)
        T.expect(cached.providers.isEmpty)
        T.expect(cached.previews.isEmpty)
        suite.removePersistentDomain(forName: "UtilixTestVaultCacheEmpty")
    }

    // MARK: Candidate discovery

    T.run("unambiguous key yields a single candidate") {
        T.expectEqual(APIKeyManager.findCandidates(for: "sk-ant-abc"), [.anthropic])
        T.expectEqual(APIKeyManager.findCandidates(for: "gsk_abc"), [.groq])
    }

    T.run("ambiguous sk- key puts OpenAI first") {
        // Candidates are probed sequentially with a short-circuit on success,
        // so the most likely provider must come first to minimize how many
        // hosts ever see the user's key.
        let candidates = APIKeyManager.findCandidates(for: "sk-" + String(repeating: "x", count: 45))
        T.expectEqual(candidates.first, .openAI)
        T.expect(candidates.count > 1, "ambiguous key should keep fallback candidates")
    }

    T.run("unknown key shape yields no candidates") {
        T.expect(APIKeyManager.findCandidates(for: "??!!").isEmpty)
    }

    T.run("candidate lists contain no duplicates") {
        let keys = [
            "sk-" + String(repeating: "x", count: 45),
            UUID().uuidString,
            String(repeating: "a1B2", count: 8),
        ]
        for key in keys {
            let candidates = APIKeyManager.findCandidates(for: key)
            T.expectEqual(candidates.count, Set(candidates).count, "duplicates for \(key)")
        }
    }

    // MARK: Provider metadata completeness

    T.run("every provider has display name, icon, and https base URL") {
        for provider in AIProvider.allCases {
            T.expectFalse(provider.displayName.isEmpty, "\(provider) missing display name")
            T.expectFalse(provider.icon.isEmpty, "\(provider) missing icon")
            T.expect(URL(string: provider.baseURL) != nil, "\(provider) baseURL invalid")
            T.expect(provider.baseURL.hasPrefix("https://"), "\(provider) baseURL not https")
        }
    }

    T.run("well-known models are filed under their own provider") {
        for (provider, models) in AIModel.wellKnown {
            T.expectFalse(models.isEmpty, "\(provider) has an empty well-known list")
            for model in models {
                T.expectEqual(model.provider, provider, "\(model.id) misfiled under \(provider)")
                T.expectFalse(model.id.isEmpty, "empty model id under \(provider)")
                T.expect(model.contextWindow > 0, "\(model.id) has no context window")
            }
        }
    }

    T.run("detect and candidates agree on unambiguous prefixes (no drift)") {
        // findCandidates once drifted on co-/naga-/pplx-/xai- (present in
        // candidates, absent from detect), legacy migration silently
        // failed for those providers. Parity test locks them together.
        let keys = [
            "sk-ant-abc", "gsk_abc", "sk-or-v1-abc", "AIzaSyABC", "csk-abc",
            "hf_abc", "nvapi-abc", "tgp_abc", "fw_abc", "apf_abc",
            "llmapi_abc", "github_pat_abc", "cfut_abc", "shuttle-abc",
            "sk_live_abc", "sk_abc", "sk-moon-v1-abc", "nb-jwt-abc",
            "up_abc", "dsk-abc", "dinfra_abc", "hyp-abc", "nvita-abc",
            "v2Sq_abc", "ghp_abc", "sk-proj-abc",
            "co-abc", "naga-abc", "pplx-abc", "xai-abc",
            "lep-abc", "fl-abc", "morph-abc", "as-abc", "in-abc",
            "arc-abc", "ps-abc", "im-abc", "fls-abc", "ch-abc",
        ]
        for key in keys {
            let detected = APIKeyManager.detectProvider(from: key)
            let candidates = APIKeyManager.findCandidates(for: key)
            T.expect(detected != nil, "detect misses \(key)")
            T.expectEqual(candidates.first, detected, "drift on \(key)")
        }
    }

    T.run("batch 1 providers resolve metadata + models") {
        let batch1: [(AIProvider, String)] = [
            (.ai21, "jamba-large"), (.alibabaQwen, "qwen-plus"),
            (.baiduQianfan, "ernie-speed-8k"), (.byteDance, "doubao-lite-4k"),
            (.minimax, "MiniMax-M2.1"), (.reka, "reka-flash"),
            (.stepFun, "step-1-flash"), (.tencentHunyuan, "hunyuan-lite"),
        ]
        for (provider, modelId) in batch1 {
            T.expectEqual(AIService(apiKey: "k", provider: provider).defaultModelId(), modelId, "\(provider)")
            T.expectFalse(AIModel.wellKnown[provider]?.isEmpty ?? true, "\(provider) missing wellKnown")
        }
    }

    T.run("sk- fan-out includes undetectable batch 1 hosts") {
        let candidates = APIKeyManager.findCandidates(for: "sk-" + String(repeating: "x", count: 45))
        for p in [AIProvider.alibabaQwen, .minimax, .reka] {
            T.expect(candidates.contains(p), "\(p) missing from sk- fan-out")
        }
        // Cap still bounds the exposure: only the top hosts get probed.
        T.expect(APIKeyManager.autoProbeSet(for: candidates).count <= AIProviderProbe.probeCap)
    }

    T.run("bare-token hosts are picker-only, never auto-probed") {
        for p in [AIProvider.ai21, .baiduQianfan, .byteDance, .stepFun, .tencentHunyuan] {
            T.expect(APIKeyManager.isPickerOnly(p), "\(p) must be picker-only")
        }
        T.expectFalse(APIKeyManager.isPickerOnly(.openAI))
        T.expect(APIKeyManager.isBareTokenKey("bce-v3/ALTAK-abc123XYZ890"))
        T.expectFalse(APIKeyManager.isBareTokenKey("??!!"))
        T.expectFalse(APIKeyManager.isBareTokenKey("short"))
        // A bare token still yields candidates (picker), but none auto-probed.
        let candidates = APIKeyManager.findCandidates(for: "bce-v3/ALTAK-abc123XYZ890")
        T.expect(candidates.contains(.baiduQianfan))
        T.expect(APIKeyManager.autoProbeSet(for: candidates).isEmpty, "bare-token must not auto-probe")
    }

    T.run("batch 2 inference hosts resolve metadata + models") {
        let batch2: [(AIProvider, String)] = [
            (.lepton, "llama-3.3-70b"), (.friendli, "llama-3.1-8b"),
            (.morph, "morph-qwen35-397b"), (.anyscale, "llama-3.3-70b"),
            (.inferencenet, "llama-3.3-70b"), (.arcee, "trinity-large"),
            (.parasail, "llama-3.3-70b"), (.infermatic, "llama-3.3-70b"),
            (.featherless, "llama-3.3-70b"), (.chutes, "llama-3.3-70b"),
        ]
        for (provider, modelId) in batch2 {
            T.expectEqual(AIService(apiKey: "k", provider: provider).defaultModelId(), modelId, "\(provider)")
            T.expectFalse(AIModel.wellKnown[provider]?.isEmpty ?? true, "\(provider) missing wellKnown")
        }
    }

    T.run("batch 3 gateways + sovereign hosts resolve metadata + models") {
        // Every batch 3 /models route was liveness-probed 2026-09-14
        // (200/401 = live; DNS-dead and 404 hosts were excluded).
        let batch3: [(AIProvider, String)] = [
            (.requesty, "gpt-4o-mini"), (.helicone, "gpt-4o-mini"),
            (.vercelGateway, "gpt-4o-mini"), (.cortecs, "llama-3.3-70b"),
            (.llmGateway, "gpt-4o-mini"), (.zenmux, "llama-3.3-70b"),
            (.opencodeZen, "gpt-4o-mini"), (.akash, "llama-3.3-70b"),
            (.atlasCloud, "llama-3.3-70b"), (.ionet, "llama-3.3-70b"),
            (.nextbit, "qwen-3-35b"), (.venice, "llama-3.3-70b"),
            (.wafer, "llama-3.3-70b"), (.ovhcloud, "llama-3.1-70b"),
            (.switchpoint, "gpt-4o-mini"), (.discountedTokens, "gpt-4o-mini"),
        ]
        for (provider, modelId) in batch3 {
            T.expectEqual(AIService(apiKey: "k", provider: provider).defaultModelId(), modelId, "\(provider)")
            T.expectFalse(AIModel.wellKnown[provider]?.isEmpty ?? true, "\(provider) missing wellKnown")
        }
        T.expectEqual(AIProvider.allCases.count, 71)
    }
}
#endif
