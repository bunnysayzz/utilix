import CryptoKit
import Foundation
import LocalAuthentication
import Security

// MARK: - API Key Manager
// Encrypted-DB vault (full-DB model, user-approved interim): API secrets
// live AES-GCM sealed in secrets.sqlite, the DEK lives on this Mac only
// (secrets/ sidecar, 0600, memory-only after load). Add once: survives
// restart + update, zero system prompts (no SecItem* on the hot path
// after the one-time Keychain migration).
// Provides auto-detection of AI providers based on key prefixes.
//
// Multi-key vault (AgentOS-style): any number of providers can be configured
// at once, one key per provider. Exactly one provider is "active" and drives
// chat; switching providers swaps in that provider's key and fetches the
// models actually available there.
//
// Security posture: OBFUSCATED, not OS-protected (see SecretsVault). A
// future Keychain pass stores the DEK as one `db_dek` item; seal/open +
// schema stay untouched.

class APIKeyManager: ObservableObject {
    static let shared = APIKeyManager()

    // MARK: - Published State (active provider)
    @Published var currentProvider: AIProvider?
    @Published var currentAPIKey: String = ""
    @Published var availableModels: [AIModel] = []
    @Published var selectedModel: AIModel? {
        didSet { persistModelSelection() }
    }
    @Published var keyStatus: KeyStatus = .none
    @Published var isLoadingModels: Bool = false
    /// Last model-list fetch failure (offline, bad gateway). Shown inline;
    /// the last-good list stays on screen instead of blanking.
    @Published var modelsError: String? = nil

    // MARK: - Published State (multi-key vault)
    @Published private(set) var configuredProviders: [AIProvider] = []
    @Published private(set) var providerStatuses: [AIProvider: KeyStatus] = [:]
    @Published private(set) var providerKeyPreviews: [AIProvider: String] = [:]
    /// Human-readable error from the last add attempt (unknown format / all tests failed).
    @Published var addError: String?
    /// Remaining candidates when the auto-probe cap missed: the user picks
    /// their provider instead of the secret spraying further. Nil normally.
    @Published var candidatePicker: CandidatePickerState?

    /// Unprobed remainder of a candidate list: the key that missed plus the
    /// hosts never sent it. The picker probes exactly one on user choice.
    struct CandidatePickerState: Equatable {
        let key: String
        let candidates: [AIProvider]
    }

    // MARK: - Vault Config (legacy Keychain names + DB account prefix)
    private static let serviceName = "com.utilix.menubar.ai"
    /// Account prefix for per-provider vault rows ("key_<providerRawValue>",
    /// kept for snapshot/stitch continuity + the one-time migrator).
    /// UpdateSafety reads this (names only, never secrets) for pre-update
    /// snapshots, keep internal (same module), never public API.
    static let keyAccountPrefix = "key_"
    private static let activeProviderDefaultsKey = "aiActiveProviderRaw"
    private static let modelSelectionDefaultsKey = "aiModelSelectionByProvider"
    private static let validatedDefaultsKey = "aiValidatedProviders"
    private static let customBaseURLDefaultsKey = "aiCustomOpenAIBaseURL"
    private static let customDefaultModelDefaultsKey = "aiCustomOpenAIDefaultModel"
    /// Lazy-vault cache (masked previews + provider list, NEVER secrets):
    /// lets load() restore the vault UI without any vault I/O, so
    /// launch / reopen / palette toggle stay silent.
    /// Secrets are read only on unlock (first chat send) or explicit user
    /// actions (add / switch / test).
    private static let cachedProvidersKey = "aiCachedProviders"
    private static let cachedPreviewsKey = "aiCachedPreviews"
    private static let legacyMigrationDoneKey = "aiLegacyMigrationDone"
    /// One-time Keychain→DB migration flag (full-DB vault): after this is
    /// set, every per-provider `key_*` item is sealed in secrets.sqlite and
    /// deleted, and the hot path never touches SecItem* again.
    private static let secretsDBMigrationDoneKey = "aiSecretsDBMigrated"

    // Legacy single-key layout (migrated on first launch after the update)
    private static let legacyAccountName = "api_key"
    private static let legacyProviderAccountName = "provider"
    private static let legacyModelAccountName = "selected_model"
    private static let legacyProviderDefaultsKey = "aiProviderRaw"
    private static let legacyModelDefaultsKey = "aiSelectedModelId"

    /// Fetched model lists per provider so switching back never re-fetches.
    private var modelCache: [AIProvider: [AIModel]] = [:]
    /// Guards overlapping add-key probes so a second paste can't be
    /// overwritten by the first probe's late completion.
    private var detectGeneration = 0
    /// The in-flight detect task: cancelled on a new paste or Cancel, so
    /// the engine's TaskGroup stops instead of burning the full budget.
    private var detectTask: Task<Void, Never>?
    /// Tracks an in-flight model fetch so rapid switches don't stack requests.
    private var modelsFetchInFlight: AIProvider?

    // MARK: - Initialization
    init() {
        load()
    }

    // MARK: - Key Status
    enum KeyStatus: Equatable {
        case none
        case detecting
        case valid(provider: AIProvider)
        case invalid(reason: String)
        case untested
    }

    // MARK: - Introspection
    var hasConfiguredKeys: Bool { !configuredProviders.isEmpty }

    func isConfigured(_ provider: AIProvider) -> Bool {
        configuredProviders.contains(provider)
    }

    // MARK: - Provider Detection
    static func detectProvider(from key: String) -> AIProvider? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)

        // Unambiguous prefixes from the AgentOS signature table.
        if trimmed.hasPrefix("dsk-") {
            return .agentRouter
        } else if trimmed.hasPrefix("dinfra_") {
            return .deepInfra
        } else if trimmed.hasPrefix("hyp-") {
            return .hyperbolic
        } else if trimmed.hasPrefix("nvita-") {
            return .novita
        } else if trimmed.hasPrefix("v2Sq") {
            return .mistral
        } else if trimmed.hasPrefix("ghp_") {
            return .githubModels
        } else if trimmed.hasPrefix("sk-proj-") {
            return .openAI
        }

        if trimmed.hasPrefix("sk-ant-") {
            return .anthropic
        } else if trimmed.hasPrefix("gsk_") {
            return .groq
        } else if trimmed.hasPrefix("sk-or-v1-") {
            return .openRouter
        } else if trimmed.hasPrefix("AIzaSy") {
            return .google
        } else if trimmed.hasPrefix("csk-") {
            return .cerebras
        } else if trimmed.hasPrefix("hf_") {
            return .huggingFace
        } else if trimmed.hasPrefix("nvapi-") {
            return .nvidiaNIM
        } else if trimmed.hasPrefix("tgp_") {
            return .togetherAI
        } else if trimmed.hasPrefix("fw_") {
            return .fireworks
        } else if trimmed.hasPrefix("apf_") {
            return .apiFreeLLM
        } else if trimmed.hasPrefix("llmapi_") {
            return .llmAPI
        } else if trimmed.hasPrefix("github_pat_") {
            return .githubModels
        } else if trimmed.hasPrefix("cfut_") || trimmed.contains("cfut_") {
            return .cloudflare
        } else if trimmed.hasPrefix("shuttle-") {
            return .shuttleAI
        } else if trimmed.hasPrefix("sk_live_") {
            return .hyperbolic
        } else if trimmed.hasPrefix("sk_") {
            return .novita
        } else if trimmed.hasPrefix("sk-moon-") {
            return .moonshotAI
        } else if trimmed.hasPrefix("nb-") {
            return .nebius
        } else if trimmed.hasPrefix("up_") {
            return .upstage
        } else if trimmed.hasPrefix("co-") {
            // Cohere compat keys. Must precede the dot catch-all (zhipu)
            // below, findCandidates already orders them this way.
            return .cohere
        } else if trimmed.hasPrefix("naga-") {
            return .nagaAI
        } else if trimmed.hasPrefix("pplx-") {
            return .perplexity
        } else if trimmed.hasPrefix("xai-") {
            return .xAI
        } else if trimmed.hasPrefix("lep-") {
            return .lepton
        } else if trimmed.hasPrefix("fl-") {
            return .friendli
        } else if trimmed.hasPrefix("morph-") {
            return .morph
        } else if trimmed.hasPrefix("as-") {
            return .anyscale
        } else if trimmed.hasPrefix("in-") {
            return .inferencenet
        } else if trimmed.hasPrefix("arc-") {
            return .arcee
        } else if trimmed.hasPrefix("ps-") {
            return .parasail
        } else if trimmed.hasPrefix("im-") {
            return .infermatic
        } else if trimmed.hasPrefix("fls-") {
            return .featherless
        } else if trimmed.hasPrefix("ch-") {
            return .chutes
        } else if trimmed.contains(".") {
            return .zhipu
        } else if trimmed.hasPrefix("sk-") {
            if trimmed.count == 67 {
                return .swiftRouter
            } else if trimmed.count == 35 {
                let hexPart = trimmed.dropFirst(3)
                let hexChars = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
                if hexPart.unicodeScalars.allSatisfy({ hexChars.contains($0) }) {
                    return .deepSeek
                }
            }
            return .openAI
        }

        // UUID check for Kluster AI & SambaNova
        if trimmed.count == 36 && trimmed.split(separator: "-").count == 5 {
            return .klusterAI
        }

        // Mistral check: 32 alphanumeric chars
        if trimmed.count == 32 {
            let isAlphaNumeric = trimmed.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
            if isAlphaNumeric {
                return .mistral
            }
        }

        return nil
    }

    // MARK: - Add Key (auto-detect + live validation + save)
    func addKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        addError = nil
        candidatePicker = nil

        guard !trimmed.isEmpty else {
            keyStatus = .none
            return
        }

        // Find candidate providers
        let candidates = Self.findCandidates(for: trimmed)

        if candidates.isEmpty {
            keyStatus = .invalid(reason: "Unknown key format. Use a supported provider or the custom endpoint.")
            addError = "Could not identify this key. If it's from a custom service (OpenRouter-style proxy, local server), use the Custom OpenAI-Compatible section below."
            return
        }

        // Set temporary state while testing
        keyStatus = .detecting
        print("🔑 Candidates for key: \(candidates.map { $0.displayName }.joined(separator: ", "))")

        detectGeneration += 1
        let generation = detectGeneration
        detectTask?.cancel()
        detectTask = Task {
            await detectAndSave(key: trimmed, candidates: candidates, generation: generation)
        }
    }

    /// Cancels an in-flight Add-key detect (Settings Cancel button). The
    /// engine's TaskGroup cancels with it; the generation guard below drops
    /// any late verdicts that slip through.
    func cancelDetect() {
        detectTask?.cancel()
        detectTask = nil
        detectGeneration += 1
        if keyStatus == .detecting {
            keyStatus = .none
            addError = nil
        }
    }

    /// The engine only ever auto-probes the top of the ranked list, the
    /// secret is not sprayed across every plausible host. The remainder
    /// surface in the candidate picker (Settings) instead. Bare-token hosts
    /// (ai21/Qianfan/Ark/StepFun/Hunyuan) are picker-only: with no prefix
    /// evidence they never enter the auto-probe set on their own.
    static func autoProbeSet(for candidates: [AIProvider]) -> [AIProvider] {
        let eligible = candidates.filter { !isPickerOnly($0) }
        return Array(eligible.prefix(AIProviderProbe.probeCap))
    }

    /// Hosts with no detectable key shape: offered in the picker, never
    /// auto-probed without prefix evidence.
    static func isPickerOnly(_ provider: AIProvider) -> Bool {
        switch provider {
        case .ai21, .baiduQianfan, .byteDance, .stepFun, .tencentHunyuan:
            return true
        default:
            return false
        }
    }

    /// Tests the top-ranked candidates in parallel waves and saves the key
    /// under the lowest-rank host that accepts it. Deterministic winner
    /// (rank, not arrival order). Hosts past the probe cap are never sent
    /// the secret, they surface in `candidatePicker` instead.
    /// Stale generations (a newer paste started while this probe was in
    /// flight) never overwrite newer state.
    private func detectAndSave(key: String, candidates: [AIProvider], generation: Int) async {
        let probed = Self.autoProbeSet(for: candidates)
        let remainder = Array(candidates.dropFirst(probed.count))
        let detected: AIProvider?
        // Phase A: cheap GET {base}/models filter in one parallel wave ,
        // 401/403 rejects out immediately without the chat POST.
        let accepts = await AIProviderProbe.firstAccept(candidates: probed, maxConcurrent: AIProviderProbe.maxConcurrent) { provider in
            await Self.probeModelsEndpoint(key: key, provider: provider)
        }
        if let match = accepts, await APIKeyManager.checkProviderConnection(key: key, provider: match) {
            detected = match
        } else {
            detected = nil
        }
        let workingProvider = detected
        let overflow = remainder

        await MainActor.run {
            // A newer add-key attempt started while we probed, drop this
            // stale result instead of overwriting the newer flow.
            guard generation == self.detectGeneration else { return }
            guard let provider = workingProvider else {
                if !overflow.isEmpty {
                    // Top hosts rejected it, but lower-ranked candidates
                    // were never probed: let the user pick instead of
                    // spraying the secret further.
                    candidatePicker = CandidatePickerState(key: key, candidates: overflow)
                    keyStatus = .none
                    addError = "Top providers rejected this key, pick yours below, or use the custom endpoint."
                    print("🔑 Auto-probe missed; offering \(overflow.count) remaining candidates")
                } else {
                    keyStatus = .invalid(reason: "API call failed. Check your key and try again.")
                    addError = "No provider accepted this key. Verify it and try again."
                    print("❌ Real chat test returned no content for any candidate")
                }
                return
            }
            guard saveSecretToDB(key: key, provider: provider) else {
                keyStatus = .invalid(reason: "Could not save the key, nothing was registered.")
                addError = "Could not save the key (vault unavailable). Nothing was registered."
                print("❌ Secrets DB save failed; provider NOT registered")
                return
            }
            candidatePicker = nil
            registerAndSelect(provider: provider, key: key, status: .valid(provider: provider))
            markValidated(provider)
            print("✅ API key validated and saved for \(provider.displayName)")
        }
    }

    /// Probes ONE provider for a manually picked candidate (picker row).
    /// Single direct probe, no fan-out, no cap needed.
    func probePickedCandidate(provider: AIProvider) {
        guard let state = candidatePicker else { return }
        let key = state.key
        candidatePicker = nil
        addError = nil
        keyStatus = .detecting
        detectGeneration += 1
        let generation = detectGeneration
        detectTask?.cancel()
        detectTask = Task {
            let phaseA = await Self.probeModelsEndpoint(key: key, provider: provider)
            // No captured var: the ternary binds a fresh let (Sendable-safe),
            // so the @Sendable MainActor hop below reads an immutable Bool.
            let accepted = phaseA == .accepted
                ? await APIKeyManager.checkProviderConnection(key: key, provider: provider)
                : false
            await MainActor.run {
                guard generation == self.detectGeneration else { return }
                guard accepted else {
                    self.keyStatus = .invalid(reason: "That provider rejected the key.")
                    self.addError = "\(provider.displayName) rejected this key. Try another candidate or the custom endpoint."
                    return
                }
                guard self.saveSecretToDB(key: key, provider: provider) else {
                    self.keyStatus = .invalid(reason: "Could not save the key, nothing was registered.")
                    self.addError = "Could not save the key (vault unavailable). Nothing was registered."
                    return
                }
                self.registerAndSelect(provider: provider, key: key, status: .valid(provider: provider))
                self.markValidated(provider)
            }
        }
    }

    // MARK: - Candidate Discovery
    static func findCandidates(for key: String) -> [AIProvider] {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Check exact unambiguous prefixes (incl. the AgentOS table)
        if trimmed.hasPrefix("dsk-") {
            return [.agentRouter]
        } else if trimmed.hasPrefix("dinfra_") {
            return [.deepInfra]
        } else if trimmed.hasPrefix("hyp-") {
            return [.hyperbolic]
        } else if trimmed.hasPrefix("nvita-") {
            return [.novita]
        } else if trimmed.hasPrefix("v2Sq") {
            return [.mistral]
        } else if trimmed.hasPrefix("ghp_") {
            return [.githubModels]
        } else if trimmed.hasPrefix("sk-proj-") {
            return [.openAI]
        }
        if trimmed.hasPrefix("sk-ant-") {
            return [.anthropic]
        } else if trimmed.hasPrefix("gsk_") {
            return [.groq]
        } else if trimmed.hasPrefix("sk-or-v1-") {
            return [.openRouter]
        } else if trimmed.hasPrefix("AIzaSy") {
            return [.google]
        } else if trimmed.hasPrefix("csk-") {
            return [.cerebras]
        } else if trimmed.hasPrefix("hf_") {
            return [.huggingFace]
        } else if trimmed.hasPrefix("nvapi-") {
            return [.nvidiaNIM]
        } else if trimmed.hasPrefix("tgp_") {
            return [.togetherAI]
        } else if trimmed.hasPrefix("fw_") {
            return [.fireworks]
        } else if trimmed.hasPrefix("apf_") {
            return [.apiFreeLLM]
        } else if trimmed.hasPrefix("llmapi_") {
            return [.llmAPI]
        } else if trimmed.hasPrefix("github_pat_") {
            return [.githubModels]
        } else if trimmed.hasPrefix("cfut_") || trimmed.contains("cfut_") {
            return [.cloudflare]
        } else if trimmed.hasPrefix("shuttle-") {
            return [.shuttleAI]
        } else if trimmed.hasPrefix("sk_live_") {
            return [.hyperbolic]
        } else if trimmed.hasPrefix("sk_") {
            return [.novita]
        } else if trimmed.hasPrefix("sk-moon-") {
            return [.moonshotAI]
        } else if trimmed.hasPrefix("nb-") {
            return [.nebius]
        } else if trimmed.hasPrefix("up_") {
            return [.upstage]
        } else if trimmed.contains(".") {
            return [.zhipu]
        } else if trimmed.hasPrefix("co-") {
            return [.cohere]
        } else if trimmed.hasPrefix("naga-") {
            return [.nagaAI]
        } else if trimmed.hasPrefix("pplx-") {
            return [.perplexity]
        } else if trimmed.hasPrefix("xai-") {
            return [.xAI]
        } else if trimmed.hasPrefix("lep-") {
            return [.lepton]
        } else if trimmed.hasPrefix("fl-") {
            return [.friendli]
        } else if trimmed.hasPrefix("morph-") {
            return [.morph]
        } else if trimmed.hasPrefix("as-") {
            return [.anyscale]
        } else if trimmed.hasPrefix("in-") {
            return [.inferencenet]
        } else if trimmed.hasPrefix("arc-") {
            return [.arcee]
        } else if trimmed.hasPrefix("ps-") {
            return [.parasail]
        } else if trimmed.hasPrefix("im-") {
            return [.infermatic]
        } else if trimmed.hasPrefix("fls-") {
            return [.featherless]
        } else if trimmed.hasPrefix("ch-") {
            return [.chutes]
        }

        // Batch 2 prefixes route directly above; all Bearer-only, no auth
        // branches needed.

        // Batch 1 additions: all Bearer-only OpenAI-compat hosts, so no
        // per-provider auth branches needed in checkProviderConnection.
        // No unambiguous public prefix documented for these seven, they
        // join the ambiguous fan-outs below instead of inventing patterns.
        // (ai21 keys are bare tokens; Qwen/DashScope, Qianfan, Ark, MiniMax,
        // Reka, StepFun likewise publish no stable public prefix.)
        // Batch 2 prefixes (lep-/fl-/morph-/as-/in-/arc-/ps-/im-/fls-/ch-)
        // route directly above; all Bearer-only, no auth branches needed.

        // 2. Check ambiguous patterns
        if trimmed.hasPrefix("sk-") {
            if trimmed.count == 67 {
                return [.swiftRouter, .openAI]
            } else if trimmed.count == 35 {
                let hexPart = trimmed.dropFirst(3)
                let hexChars = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
                if hexPart.unicodeScalars.allSatisfy({ hexChars.contains($0) }) {
                    return [.deepSeek, .openAI]
                }
            }
            // Generic sk- key. Batch 1 hosts (Qwen DashScope sk-…,
            // MiniMax, Reka) issue undetectable sk- keys too, they join the
            // ranked fan-out; the probe cap + picker bound the exposure.
            return [.openAI, .siliconFlow, .aiHubMix, .togetherAI, .openRouter, .deepSeek, .nagaAI, .zukijourney, .xAI,
                    .alibabaQwen, .minimax, .reka]
        }

        // UUID check for Kluster AI & SambaNova
        if trimmed.count == 36 && trimmed.split(separator: "-").count == 5 {
            return [.klusterAI, .sambaNova]
        }

        // Mistral / DeepInfra / AIML API check: 32 alphanumeric chars
        if trimmed.count == 32 {
            let isAlphaNumeric = trimmed.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
            if isAlphaNumeric {
                return [.mistral, .deepInfra, .aimlAPI]
            }
        }

        // Bare-token hosts with no public prefix (Batch 1): ai21, Qianfan
        // (bce-v3/… contains slashes, never matches above), Ark, StepFun.
        // Offered only as picker candidates, never auto-probed blind.
        // (Qwen/DashScope, MiniMax, Reka already ride the sk- fan-out.)
        if isBareTokenKey(trimmed) {
            return [.ai21, .baiduQianfan, .byteDance, .stepFun, .tencentHunyuan]
        }

        return []
    }

    /// Bare API tokens (letters/digits plus - _ / . :) with no provider
    /// prefix, the shape ai21/Qianfan/Ark/StepFun/Hunyuan keys arrive in.
    /// Picker-only: these never enter the auto-probe set on their own.
    static func isBareTokenKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 16, trimmed.count <= 128 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_/:."))
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// Registers a newly validated provider (if unknown) and activates it.
    /// Explicit user action (just pasted a key): sealed into the DB vault,
    /// and the vault cache persists so the next launch restores freely.
    private func registerAndSelect(provider: AIProvider, key: String, status: KeyStatus) {
        if !configuredProviders.contains(provider) {
            configuredProviders.append(provider)
            configuredProviders.sort {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
        }
        providerStatuses[provider] = status
        persistVaultCache()
        selectProvider(provider, keyOverride: key, status: status)
    }

    // MARK: - Switch Active Provider
    /// Makes `provider` the active one. Loads its key from the DB vault and
    /// presents its models (fetched lazily when not already cached).
    /// Explicit user action (tapped a provider row): reads the vault freely
    /// (DB = silent by construction). Never called from load/appear/toggle/
    /// snapshot/verify.
    func selectProvider(_ provider: AIProvider, keyOverride: String? = nil, status: KeyStatus? = nil) {
        guard isConfigured(provider) else { return }

        let key: String
        if let override = keyOverride {
            key = override
        } else if let stored = Self.readSecretFromDB(provider: provider) {
            key = stored
        } else {
            return
        }

        currentProvider = provider
        currentAPIKey = key
        isVaultUnlocked = true
        providerKeyPreviews[provider] = Self.keyPreview(key)
        keyStatus = status ?? providerStatuses[provider] ?? .untested
        UserDefaults.standard.set(provider.rawValue, forKey: Self.activeProviderDefaultsKey)
        persistVaultCache()

        presentModels(for: provider, key: key)
    }

    /// Populates `availableModels` from the per-provider cache or fetches them.
    /// Never blanks the list or wipes the saved choice on a failed fetch:
    /// the last-good list stays up with an error badge instead.
    private func presentModels(for provider: AIProvider, key: String) {
        if let cached = modelCache[provider], !cached.isEmpty {
            availableModels = cached.sorted { $0.tier.rawValue < $1.tier.rawValue }
            restoreModelSelection(for: provider)
        }
        modelsError = nil
        Task { await self.fetchModels(for: provider, key: key) }
    }

    // MARK: - Remove a Provider
    /// Deletes the DB row + all cached state. Explicit user action behind a
    /// confirm dialog (Settings → AI Settings → trash). Also sweeps any
    /// pre-migration Keychain leftover so a never-scanned item can't
    /// re-appear as a phantom key. (Post-migration there is nothing
    /// provider-shaped in the Keychain; the sweep is belt.)
    func removeProvider(_ provider: AIProvider) {
        Self.deleteSecretFromDB(provider: provider)
        // Belt: a pre-migration item (scan never ran) must not survive a
        // per-provider delete as a phantom re-appearing key.
        Self.deleteKeyFromKeychain(provider: provider)
        configuredProviders.removeAll { $0 == provider }
        providerStatuses.removeValue(forKey: provider)
        providerKeyPreviews.removeValue(forKey: provider)
        modelCache.removeValue(forKey: provider)
        clearValidatedFlag(provider)
        removeModelSelection(for: provider)
        persistVaultCache()
        if provider == .customOpenAI {
            UserDefaults.standard.removeObject(forKey: Self.customBaseURLDefaultsKey)
            UserDefaults.standard.removeObject(forKey: Self.customDefaultModelDefaultsKey)
        }
        print("🗑️ Removed API key for \(provider.displayName)")

        guard currentProvider == provider else { return }

        currentProvider = nil
        currentAPIKey = ""
        availableModels = []
        selectedModel = nil
        keyStatus = .none

        if let next = configuredProviders.first {
            selectProvider(next)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.activeProviderDefaultsKey)
        }
    }

    // MARK: - Test a Stored Key
    /// Explicit user action (Test button): reads the DB row silently, probes
    /// the network. Missing/corrupt rows report failure, never a prompt.
    func testConnection(for provider: AIProvider, completion: ((Bool) -> Void)? = nil) {
        guard let key = Self.readSecretFromDB(provider: provider) else {
            completion?(false)
            return
        }
        Task {
            let ok = await APIKeyManager.checkProviderConnection(key: key, provider: provider)
            await MainActor.run {
                providerStatuses[provider] = ok
                    ? .valid(provider: provider)
                    : .invalid(reason: "Connection failed")
                if currentProvider == provider {
                    keyStatus = providerStatuses[provider] ?? .untested
                }
                if ok { self.markValidated(provider) } else { self.clearValidatedFlag(provider) }
                completion?(ok)
            }
        }
    }

    // MARK: - Refresh Models for the Active Provider
    func refreshActiveModels() {
        guard let provider = currentProvider, !currentAPIKey.isEmpty else { return }
        Task { await fetchModels(for: provider, key: currentAPIKey) }
    }

    /// Lazy first-load for AI surfaces: fetches the active provider's models
    /// only when actually needed (first chat send after unlock), never at
    /// app launch, appear, or toggle. No-op when locked (no secret yet),
    /// cached, or already fetching. Callers must ensure unlock first.
    func ensureModelsLoaded() {
        guard let provider = currentProvider, !currentAPIKey.isEmpty else { return }
        if let cached = modelCache[provider], !cached.isEmpty { return }
        if modelsFetchInFlight != nil { return }
        Task { await fetchModels(for: provider, key: currentAPIKey) }
    }

    // MARK: - Single Provider Verification Request
    /// Cheap Phase-A filter: GET {base}/models with a short timeout, mapped
    /// through the shared classify table. 401/403 rejects out without the
    /// expensive chat POST; only accepts reach Phase B. Never logs the key.
    static func probeModelsEndpoint(key: String, provider: AIProvider) async -> ProbeSignal {
        let service = AIService(apiKey: key, provider: provider)
        guard let url = URL(string: "\(service.resolvedBaseURL)/models") else {
            return .inconclusive
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5.0
        request.httpMethod = "GET"
        if provider == .anthropic {
            request.addValue(service.resolvedAPIKey, forHTTPHeaderField: "x-api-key")
            request.addValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            request.addValue("Bearer \(service.resolvedAPIKey)", forHTTPHeaderField: "Authorization")
        }
        if provider == .openRouter {
            request.addValue("Utilix/1.0", forHTTPHeaderField: "HTTP-Referer")
            request.addValue("Utilix Mac Utility", forHTTPHeaderField: "X-Title")
        }
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            return AIProviderProbe.classifyGetStatus(status, rank: 0).signal
        } catch {
            return .inconclusive
        }
    }

    private static func checkProviderConnection(key: String, provider: AIProvider) async -> Bool {
        if provider == .customOpenAI {
            // Custom endpoints verify by listing models, no chat probe that
            // would need a provider-specific model id.
            let service = AIService(apiKey: key, provider: provider)
            return (try? await service.validateKey()) ?? false
        }

        let service = AIService(apiKey: key, provider: provider)

        do {
            guard let url = URL(string: "\(service.resolvedBaseURL)/chat/completions") else { return false }
            var request = URLRequest(url: url)
            request.timeoutInterval = 6.0
            request.httpMethod = "POST"

            if provider == .anthropic {
                guard let anthropicUrl = URL(string: "\(service.resolvedBaseURL)/messages") else { return false }
                request.url = anthropicUrl
                request.addValue(service.resolvedAPIKey, forHTTPHeaderField: "x-api-key")
                request.addValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
                request.addValue("application/json", forHTTPHeaderField: "Content-Type")
            } else {
                request.addValue("Bearer \(service.resolvedAPIKey)", forHTTPHeaderField: "Authorization")
                request.addValue("application/json", forHTTPHeaderField: "Content-Type")
            }

            if provider == .openRouter {
                request.addValue("Utilix/1.0", forHTTPHeaderField: "HTTP-Referer")
                request.addValue("Utilix Mac Utility", forHTTPHeaderField: "X-Title")
            }

            let modelId = service.defaultModelId()
            let messages: [[String: Any]] = [["role": "user", "content": "Reply with exactly: OK"]]
            var body: [String: Any] = [
                "model": modelId,
                "messages": messages,
                "max_tokens": 5,
                "temperature": 0.0
            ]

            if provider == .anthropic {
                // Current Claude models reject non-default sampling parameters.
                body = [
                    "model": modelId,
                    "messages": messages,
                    "max_tokens": 5
                ]
            }

            request.httpBody = try JSONSerialization.data(withJSONObject: body)

            // Shared session (no per-probe session to leak); the request
            // timeout above bounds the probe.
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else { return false }

            if httpResponse.statusCode == 200 {
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if json["choices"] != nil || json["content"] != nil {
                        return true
                    }
                }
            }
            // R7: non-200 probe outcomes collapse to a generic failure in
            // the UI; keep the status in diagnostics (debug-only, never the
            // key, which is not logged anywhere on this path).
            print("🔑 Connection probe for \(provider.displayName): HTTP \(httpResponse.statusCode)")
            return false
        } catch {
            print("🔑 Connection probe for \(provider.displayName) failed: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Fetch Available Models
    func fetchModels() async {
        guard let provider = currentProvider, !currentAPIKey.isEmpty else { return }
        await fetchModels(for: provider, key: currentAPIKey)
    }

    private func fetchModels(for provider: AIProvider, key: String) async {
        // Dedup: a rapid provider switch while a fetch is in flight reuses
        // the in-flight result instead of stacking network requests.
        if modelsFetchInFlight == provider { return }
        modelsFetchInFlight = provider
        defer { modelsFetchInFlight = nil }
        await MainActor.run { isLoadingModels = true }

        do {
            let service = AIService(apiKey: key, provider: provider)
            let models = try await service.listModels()

            await MainActor.run {
                modelCache[provider] = models
                // Remember the first model as the chat fallback for custom
                // endpoints (used only if the model list is ever unavailable).
                if provider == .customOpenAI, let first = models.first,
                   UserDefaults.standard.string(forKey: Self.customDefaultModelDefaultsKey) == nil {
                    UserDefaults.standard.set(first.id, forKey: Self.customDefaultModelDefaultsKey)
                }
                // Only surface the models when the user is still on this provider
                // (a switch may have happened while the request was in flight).
                if currentProvider == provider {
                    availableModels = models.sorted { $0.tier.rawValue < $1.tier.rawValue }
                    restoreModelSelection(for: provider)
                    modelsError = nil
                }
                isLoadingModels = false
                print("📦 Loaded \(models.count) models from \(provider.displayName)")
            }
        } catch {
            await MainActor.run {
                isLoadingModels = false
                // Keep the last-good list; say why it's stale.
                if currentProvider == provider {
                    modelsError = "Couldn't refresh the model list (\(error.localizedDescription)). Showing last known models."
                }
                print("❌ Failed to fetch models: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Model Selection Helpers
    /// Picks the saved model for `provider`, falling back to a sensible default.
    private func restoreModelSelection(for provider: AIProvider) {
        // Empty list (offline fetch failed): keep the current selection ,
        // nil-ing here used to delete the saved choice via didSet.
        guard !availableModels.isEmpty else { return }
        let savedId = savedModelId(for: provider)
        if let id = savedId, let match = availableModels.first(where: { $0.id == id }) {
            selectedModel = match
        } else {
            selectedModel = availableModels.first(where: { $0.tier == .premium }) ?? availableModels.first
        }
    }

    private func savedModelId(for provider: AIProvider) -> String? {
        let dict = UserDefaults.standard.dictionary(forKey: Self.modelSelectionDefaultsKey) as? [String: String]
        return dict?[provider.rawValue]
    }

    private func persistModelSelection() {
        guard let provider = currentProvider else { return }
        var dict = UserDefaults.standard.dictionary(forKey: Self.modelSelectionDefaultsKey) as? [String: String] ?? [:]
        if let model = selectedModel {
            dict[provider.rawValue] = model.id
        } else {
            dict.removeValue(forKey: provider.rawValue)
        }
        UserDefaults.standard.set(dict, forKey: Self.modelSelectionDefaultsKey)
    }

    private func removeModelSelection(for provider: AIProvider) {
        var dict = UserDefaults.standard.dictionary(forKey: Self.modelSelectionDefaultsKey) as? [String: String] ?? [:]
        dict.removeValue(forKey: provider.rawValue)
        UserDefaults.standard.set(dict, forKey: Self.modelSelectionDefaultsKey)
    }

    // MARK: - Validity Flags
    private func markValidated(_ provider: AIProvider) {
        setValidatedFlag(provider, valid: true)
    }

    private func clearValidatedFlag(_ provider: AIProvider) {
        setValidatedFlag(provider, valid: false)
    }

    private func setValidatedFlag(_ provider: AIProvider, valid: Bool) {
        var dict = UserDefaults.standard.dictionary(forKey: Self.validatedDefaultsKey) as? [String: Bool] ?? [:]
        dict[provider.rawValue] = valid
        UserDefaults.standard.set(dict, forKey: Self.validatedDefaultsKey)
    }

    private static func wasValidated(_ provider: AIProvider) -> Bool {
        let dict = UserDefaults.standard.dictionary(forKey: validatedDefaultsKey) as? [String: Bool]
        return dict?[provider.rawValue] ?? false
    }

    // MARK: - Vault access state (retry slot for unreadable rows)
    //
    // Pre-migration this distinguished "never configured" from "macOS is
    // blocking reads". Post-migration DB reads are silent by construction
    // (file + in-memory DEK, no prompt family): retryKeychainAccess (Retry
    // button) re-scans the DB and heals previews, and the vestigial banner
    // is the only reader. Kept (not deleted): ripping the type out touches
    // the banner, prefs, tests, and snapshot docs for zero runtime gain.
    enum KeychainAccess: Equatable {
        case ok
        case blocked(providers: [AIProvider])
    }

    /// Nil = not probed yet / post-migration clean (banner hidden).
    @Published private(set) var keychainAccess: KeychainAccess? = nil

    /// Main-thread writer for the background probe result (the probe itself
    /// is nonisolated + Sendable-safe; the publish must hop to main).
    /// Vestigial post-migration (no background prober left); kept for API
    /// stability with the banner.
    @MainActor func setProbedKeychainAccess(_ access: KeychainAccess) {
        keychainAccess = access
    }

    /// Retry unreadable rows (user clicked Retry). Post-migration the DB
    /// holds the secrets and reads are silent by construction, so this
    /// re-scans the DB and heals previews (kept so the banner's button
    /// never dead-ends on old installs).
    func retryKeychainAccess() {
        healBlockedReads()
        let remaining = configuredProviders.filter { Self.readSecretFromDB(provider: $0) == nil }
        keychainAccess = remaining.isEmpty ? .ok : .blocked(providers: remaining)
        if keychainAccess == .ok { healBlockedReads() }
    }

    /// Silent probe of every configured provider (legacy Keychain path).
    /// MIGRATOR/DIAGNOSTIC-ONLY post-migration: the hot path never probes
    /// (DB reads can't block). Kept for the pre-migration window + the
    /// isAccessBlocked unit tests. Never logs secrets.
    nonisolated static func probeKeychainAccess(configured: [AIProvider], interactive: Bool) -> KeychainAccess {
        var blocked: [AIProvider] = []
        for provider in configured {
            let status = readStatus(account: keychainAccount(for: provider), interactive: interactive)
            if status == errSecSuccess { continue }
            if isAccessBlocked(status) { blocked.append(provider) }
            // errSecItemNotFound (truly gone) is NOT blocked: stitch owns it.
        }
        return blocked.isEmpty ? .ok : .blocked(providers: blocked)
    }

    /// OSStatus values that mean "can't read without UI / wrong ACL" (never
    /// a missing item). Maps the same family Omi + tokemon handle.
    nonisolated static func isAccessBlocked(_ status: OSStatus) -> Bool {
        status == errSecInteractionNotAllowed
            || status == errSecAuthFailed
            || status == errSecUserCanceled
            || status == errSecMissingEntitlement
    }

    private static func readStatus(account: String, interactive: Bool) -> OSStatus {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: false,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if !interactive {
            // LocalAuthentication is already imported transitively; use the
            // string key form to avoid a new import for one call site.
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }
        return SecItemCopyMatching(query as CFDictionary, nil)
    }

    /// Re-read previously unreadable rows and restore the active session
    /// without asking the user to re-enter anything. DB-first (silent):
    /// falls back to the Keychain only for the pre-migration window where
    /// items still exist there.
    private func healBlockedReads() {
        for provider in configuredProviders {
            let key = Self.readSecretFromDB(provider: provider)
                ?? Self.readKeyFromKeychain(provider: provider)
            guard let key else { continue }
            providerKeyPreviews[provider] = Self.keyPreview(key)
            if currentProvider == nil || currentAPIKey.isEmpty {
                currentProvider = provider
                currentAPIKey = key
                keyStatus = providerStatuses[provider] ?? .untested
            } else if currentProvider == provider {
                currentAPIKey = key
            }
        }
    }

    // MARK: - Vault lock state (lazy vault)

    /// True once the vault has read live secrets this session (first chat
    /// send or an explicit user action). Before that, currentAPIKey is
    /// empty BY DESIGN even when keys are configured: the composer shows
    /// "locked" instead of "no keys", and the first send attempt unlocks.
    @Published private(set) var isVaultUnlocked = false

    /// Locked (keys configured, secrets not yet read this session) vs
    /// empty (nothing ever configured) vs ready (secret in memory).
    /// Drives the chat banner + composer state; pure over cached state.
    enum VaultUIState: Equatable {
        case empty
        case locked(providerCount: Int)
        case ready
    }

    var vaultUIState: VaultUIState {
        if !currentAPIKey.isEmpty { return .ready }
        if configuredProviders.isEmpty { return .empty }
        return .locked(providerCount: configuredProviders.count)
    }

    /// Unlock for chat: reads the ACTIVE provider's secret (DB, silent —
    /// no prompt family exists on this path), then heals session state.
    /// Called from the chat Send path only, never from appear, toggle,
    /// launch, snapshot, or verify. Returns true when a secret is in
    /// memory afterwards.
    @discardableResult
    func ensureUnlockedForChat() -> Bool {
        if !currentAPIKey.isEmpty { return true }
        // One-time legacy migration rides the first interactive unlock,
        // never launch (it reads/writes SecItem*).
        runLegacyMigrationIfNeeded()
        // One-time Keychain→DB migration rides the same unlock: seals every
        // `key_*` item into secrets.sqlite (verify-before-delete), then the
        // hot path is DB-only forever.
        runSecretsDBMigrationIfNeeded()
        // Migration may have registered a provider (adopt the choice).
        if currentProvider == nil, let first = configuredProviders.first {
            currentProvider = first
            keyStatus = providerStatuses[first] ?? .untested
            UserDefaults.standard.set(first.rawValue, forKey: Self.activeProviderDefaultsKey)
        }
        guard let provider = currentProvider, configuredProviders.contains(provider) else { return false }
        // DB read: silent by construction (file + in-memory DEK, no OS
        // prompt possible). A corrupt row reads as missing for THIS
        // provider only; siblings stay live.
        guard let key = Self.readSecretFromDB(provider: provider) else {
            return false
        }
        currentAPIKey = key
        // Heal ALL siblings now (the old code healed only the active one
        // and only after a Grant): one DB pass, no prompts possible.
        healDBReads(active: provider)
        providerKeyPreviews[provider] = Self.keyPreview(key)
        keyStatus = providerStatuses[provider] ?? .untested
        keychainAccess = nil
        isVaultUnlocked = true
        persistVaultCache()
        return true
    }

    /// Decrypts every other configured provider from the DB into previews
    /// (and adopts the active secret's siblings for session state). Silent:
    /// file reads + in-memory DEK, no prompt family exists on this path.
    private func healDBReads(active: AIProvider) {
        for provider in configuredProviders where provider != active {
            guard let key = Self.readSecretFromDB(provider: provider) else { continue }
            providerKeyPreviews[provider] = Self.keyPreview(key)
            if currentProvider == provider, currentAPIKey.isEmpty {
                currentAPIKey = key
            }
        }
    }

    /// Silent single-provider reachability (legacy Keychain path).
    /// MIGRATOR-ONLY post-migration. Never shows UI (Omi
    /// DesktopKeychainStore pattern). Unit-tested via isAccessBlocked; this
    /// wrapper is the SecItem seam.
    enum SilentProbe: Equatable { case ok, blocked, missing }

    nonisolated static func probeSilent(provider: AIProvider) -> SilentProbe {
        let status = readStatus(account: keychainAccount(for: provider), interactive: false)
        if status == errSecSuccess { return .ok }
        if isAccessBlocked(status) { return .blocked }
        return .missing
    }

    /// Persists the non-secret vault cache (provider list + masked previews)
    /// so the next launch restores the UI without touching SecItem*.
    private func persistVaultCache() {
        let raws = configuredProviders.map(\.rawValue).sorted()
        UserDefaults.standard.set(raws, forKey: Self.cachedProvidersKey)
        UserDefaults.standard.set(currentPreviewsByRaw(), forKey: Self.cachedPreviewsKey)
    }

    /// Restores provider list + previews from cache (no secrets, no vault
    /// I/O). Pure over the passed defaults (unit-tested).
    nonisolated static func cachedVault(from defaults: UserDefaults = .standard) -> (providers: [AIProvider], previews: [String: String]) {
        let raws = defaults.stringArray(forKey: cachedProvidersKey) ?? []
        let providers = raws.compactMap { AIProvider(rawValue: $0) }
        let previews = defaults.dictionary(forKey: cachedPreviewsKey) as? [String: String] ?? [:]
        return (providers, previews)
    }

    // MARK: - Secret I/O (DB-first, Keychain only for one-time migration)
    //
    // Full-DB vault: secrets live AES-GCM sealed in secrets.sqlite.
    // saveSecretToDB / readSecretFromDB / deleteSecretFromDB are the ONLY
    // secret paths the app uses after migration. The keychain* variants
    // below survive for the one-time migrator (and explicit diagnostics)
    // and must never be called from load/appear/toggle/snapshot/verify.

    /// In-memory DEK for this launch (loaded lazily, never persisted).
    /// Nil when the vault was never unlocked this session AND no provider
    /// was ever added (fresh profile): reads then report missing, saves
    /// create the DEK inputs.
    private static var sessionDEK: SymmetricKey?

    /// AppSupport base dir for the vault (isolated per build via
    /// MemoryManager, so UTILIX_APPDATA_DIR test builds never touch prod).
    private static func vaultAppSupportURL() -> URL {
        MemoryManager.shared.appSupportURL
    }

    /// Saves a secret to the DB (seal + write + decrypt-verify round-trip).
    /// Returns false when the DB/DEK is unavailable — callers must NOT
    /// register the provider then (no phantom "connected" rows).
    @discardableResult
    private func saveSecretToDB(key: String, provider: AIProvider) -> Bool {
        guard let blob = Self.sealSecret(key, provider: provider) else { return false }
        guard let db = Self.openSecretsDB() else { return false }
        defer { db.closeAll() }
        do {
            try db.secrets.save(provider: provider.rawValue, blob: blob)
        } catch {
            print("❌ Secrets DB save failed for \(provider.rawValue): \(error)")
            return false
        }
        // Verify-before-trust: a write we can't read back is a missing row,
        // never a live provider.
        guard Self.readSecretFromDB(provider: provider) == key else {
            print("❌ Secrets DB verify failed for \(provider.rawValue)")
            return false
        }
        return true
    }

    /// Reads + decrypts one provider's secret. Nil = missing row, corrupt
    /// row, or unavailable DEK. Silent (file + memory, no prompt family).
    private static func readSecretFromDB(provider: AIProvider) -> String? {
        guard let key = loadSessionDEK() else { return nil }
        guard let db = openSecretsDB() else { return nil }
        defer { db.closeAll() }
        guard let blob = (try? db.secrets.load(provider: provider.rawValue)) ?? nil else {
            return nil
        }
        guard let plain = try? SecretsVault.open(blob, key: key),
              let secret = String(data: plain, encoding: .utf8),
              !secret.isEmpty else {
            // Corrupt/tampered row: dead for THIS provider, siblings live.
            // (Single loud line carries the provider name, never bytes.)
            print("⚠️ Secrets DB row unreadable for \(provider.rawValue) (corrupt or re-created DEK), treating as missing")
            return nil
        }
        return secret
    }

    private static func deleteSecretFromDB(provider: AIProvider) {
        guard let db = openSecretsDB() else { return }
        defer { db.closeAll() }
        try? db.secrets.remove(provider: provider.rawValue)
    }

    /// Every provider with a readable DB row (names only, no secrets).
    /// DB-first replacement for the old Keychain-enum diagnostics path.
    private static func storedDBProviders() -> [AIProvider] {
        guard let db = openSecretsDB() else { return [] }
        defer { db.closeAll() }
        let raws = (try? db.secrets.providers()) ?? []
        return raws.compactMap { AIProvider(rawValue: $0) }
    }

    // MARK: Seal / DEK / DB plumbing (private)

    private static func sealSecret(_ key: String, provider: AIProvider) -> Data? {
        guard let dek = loadSessionDEK(createIfMissing: true),
              let plain = key.data(using: .utf8) else { return nil }
        do {
            return try SecretsVault.seal(plain, key: dek)
        } catch {
            print("❌ Secrets seal failed for \(provider.rawValue): \(error)")
            return nil
        }
    }

    /// Loads the session DEK (cached in memory). createIfMissing=true on
    /// save paths (first-ever add creates the inputs); reads pass false so
    /// a fresh profile reports missing instead of minting a DEK.
    private static func loadSessionDEK(createIfMissing: Bool = false) -> SymmetricKey? {
        if let cached = sessionDEK { return cached }
        let url = vaultAppSupportURL()
        if !createIfMissing, !SecretsDEKStore.exists(appSupportURL: url) { return nil }
        guard let dek = try? SecretsDEKStore.loadOrCreate(appSupportURL: url) else {
            return nil
        }
        sessionDEK = dek
        return dek
    }

    private static func openSecretsDB() -> SQLiteDatabase? {
        let db = SQLiteDatabase(baseDirectory: vaultAppSupportURL())
        do {
            _ = try db.secrets.openSecretsOnly()
            return db
        } catch {
            // Per-domain isolation: the caller treats this as missing rows;
            // the open path recreates the file alone on next openAll.
            print("⚠️ Secrets DB unavailable (\(error)), treating vault rows as missing")
            return nil
        }
    }

    /// In-memory vault account names for the configured providers.
    /// Snapshot-safe: no vault read, so the pre-update capture and the
    /// post-update verify stay silent.
    func configuredKeyAccounts() -> [String] {
        configuredProviders.map { Self.keychainAccount(for: $0) }.sorted()
    }

    /// Account name for one provider's vault row ("key_<providerRawValue>",
    /// kept for snapshot/stitch continuity + the one-time migrator).
    /// Used by the one-time DB migrator, snapshot/stitch (names only), and
    /// diagnostics, never by the hot path.
    private static func keychainAccount(for provider: AIProvider) -> String {
        return keyAccountPrefix + provider.rawValue
    }

    /// Saves to the legacy Keychain. MIGRATOR-ONLY now (legacy single-key
    /// fan-out during runLegacyMigrationIfNeeded, which predates the DB
    /// flag): all live save paths seal into secrets.sqlite. Kept
    /// ACL-preserving (in-place SecItemUpdate) so a legacy retry never
    /// resets grants.
    /// Callers must NOT register the provider on false (phantom-row rule).
    @discardableResult
    private func saveKeyToKeychain(key: String, provider: AIProvider) -> Bool {
        let account = Self.keychainAccount(for: provider)
        guard let keyData = key.data(using: .utf8) else { return false }

        // In-place update first: preserves the existing ACL/partition list.
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceName,
            kSecAttrAccount as String: account
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary,
                                         [kSecValueData as String: keyData] as CFDictionary)
        if updateStatus == errSecSuccess {
            print("🔐 API key updated in Keychain (\(account), ACL preserved)")
            return true
        }
        if updateStatus != errSecItemNotFound {
            // Blocked (locked/ACL) or otherwise failed: NEVER delete the
            // existing item to "retry", that turns a recoverable block into
            // permanent secret loss (Omi DesktopKeychainStore rule).
            print("❌ Keychain update failed: \(updateStatus)")
            return false
        }

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceName,
            kSecAttrAccount as String: account,
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecSuccess {
            print("🔐 API key saved to Keychain (\(account))")
            return true
        } else {
            print("❌ Keychain save failed: \(status)")
            return false
        }
    }

    private static func readKeyFromKeychain(provider: AIProvider) -> String? {
        return readKeychainItem(account: keychainAccount(for: provider))
    }

    private static func readKeychainItem(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value
    }

    private static func deleteKeyFromKeychain(provider: AIProvider) {
        deleteKeychainItem(account: keychainAccount(for: provider))
    }

    private static func deleteKeychainItem(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceName,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// Vault account names for every legacy Keychain provider item
    /// (e.g. "key_agentrouter"). NAMES ONLY, secrets are never read here.
    /// Legacy live-enum path (touches SecItem*): kept for explicit,
    /// user-initiated diagnostics + the one-time DB migrator only.
    /// Snapshot/verify/load paths use configuredKeyAccounts() (in-memory,
    /// prompt-free) instead.
    static func storedKeyAccounts() -> [String] {
        allStoredProviders().map { keychainAccount(for: $0) }.sorted()
    }

    /// Enumerates every legacy Keychain item and returns its provider, in
    /// the order Keychain returns them (newest first). Callers sort.
    /// Internal (same module): UpdateSafety snapshots provider presence
    /// pre-update via the accounts variant below.
    static func allStoredProviders() -> [AIProvider] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceName,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess else { return [] }

        let items = result as? [[String: Any]] ?? []
        var providers: [AIProvider] = []
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String,
                  account.hasPrefix(keyAccountPrefix) else { continue }
            let raw = String(account.dropFirst(keyAccountPrefix.count))
            if let provider = AIProvider(rawValue: raw) {
                providers.append(provider)
            }
        }
        return providers
    }

    // MARK: - Post-update stitch (UpdateSafety verify path)
    //
    // When a pre-update snapshot lists providers the current vault does NOT
    // (DB row missing after a recreate, or a pre-migration Keychain enum
    // miss), the vault must not blank: re-list each missing provider as
    // .untested with its PREVIOUS preview/validated flag, so the UI shows
    // what was there. The secrets themselves are untouched, if the key
    // material is truly gone the row reads "untested" and re-validates on
    // next use; if only the enum drifted, the next read succeeds and the
    // row heals to valid.
    //
    // Conservative by construction: only ADDS placeholders for snapshot-
    // listed providers. Never writes secrets, never deletes, never touches
    // providers absent from the snapshot.
    func stitchMissingProviders(_ raws: [String],
                                previews: [String: String],
                                validated: [String: Bool]) {
        var changed = false
        for raw in raws {
            guard let provider = AIProvider(rawValue: raw),
                  !configuredProviders.contains(provider) else { continue }
            configuredProviders.append(provider)
            providerStatuses[provider] = .untested
            if let preview = previews[raw] {
                providerKeyPreviews[provider] = preview
            }
            if validated[raw] == true {
                setValidatedFlag(provider, valid: true)
                providerStatuses[provider] = .valid(provider: provider)
            }
            changed = true
            print("🧵 Update stitch: restored \(provider.displayName) as untested (snapshot-listed, vault enum missed)")
        }
        if changed {
            configuredProviders.sort {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
            // Active restore mirrors load(): prefer the snapshot's saved
            // choice only when it names a (now present) provider.
            if currentProvider == nil, let first = configuredProviders.first {
                currentProvider = first
                keyStatus = providerStatuses[first] ?? .untested
            }
        }
    }

    /// Previous previews for stitching (provider raw → masked preview).
    /// Masked strings only, safe to persist in the snapshot.
    func currentPreviewsByRaw() -> [String: String] {
        var out: [String: String] = [:]
        for (provider, preview) in providerKeyPreviews {
            out[provider.rawValue] = preview
        }
        return out
    }

    /// Previous validated flags for stitching (provider raw → was-valid).
    func currentValidatedByRaw() -> [String: Bool] {
        var out: [String: Bool] = [:]
        for provider in configuredProviders {
            if case .valid = providerStatuses[provider] {
                out[provider.rawValue] = true
            }
        }
        return out
    }

    // MARK: - Load (startup)
    /// Cache-only: restores the vault UI (provider list, masked previews,
    /// validated flags, active selection) from UserDefaults WITHOUT any
    /// vault I/O, so launch / reopen / palette toggle stay silent.
    /// Secrets enter memory only on unlock (first chat send) or explicit
    /// user actions. Both migrations ride the first unlock (one-time
    /// flags), never at load.
    private func load() {
        let cached = Self.cachedVault()
        configuredProviders = cached.providers.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        for provider in configuredProviders {
            providerStatuses[provider] = Self.wasValidated(provider) ? .valid(provider: provider) : .untested
            if let preview = cached.previews[provider.rawValue] {
                providerKeyPreviews[provider] = preview
            }
        }

        // Restore the active provider, preferring the saved choice.
        // currentAPIKey stays empty until unlock: locked, not missing.
        var active: AIProvider?
        if let raw = UserDefaults.standard.string(forKey: Self.activeProviderDefaultsKey),
           let provider = AIProvider(rawValue: raw),
           configuredProviders.contains(provider) {
            active = provider
        }
        if active == nil { active = configuredProviders.first }

        guard let chosen = active else { return }
        UserDefaults.standard.set(chosen.rawValue, forKey: Self.activeProviderDefaultsKey)
        currentProvider = chosen
        keyStatus = providerStatuses[chosen] ?? .untested

        // No network on startup: validation + model list load lazily on first
        // AI use (ensureModelsLoaded) so launch never waits on providers.
    }

    /// One-time legacy migration, runs inside the first unlock, never at
    /// load. Moves the pre-vault single key into the per-provider layout
    /// and clears stale preference items.
    /// Idempotent via legacyMigrationDoneKey; safe to call on every unlock.
    private func runLegacyMigrationIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: Self.legacyMigrationDoneKey) else { return }
        // Remove the provider/model preference items old builds stored in
        // the Keychain (deletes are prompt-free).
        deleteLegacyPreferenceKeychainItems()
        migrateLegacySingleKey()
        UserDefaults.standard.set(true, forKey: Self.legacyMigrationDoneKey)
    }

    // MARK: - Legacy Migration
    /// Pre-vault single key → per-provider layout. Now lands in the DB: the
    /// save path below seals into secrets.sqlite, and the Keychain item is
    /// dropped only after the DB round-trip verifies (verify-before-delete).
    private func migrateLegacySingleKey() {
        guard let legacyKey = Self.readKeychainItem(account: Self.legacyAccountName) else {
            // No legacy key, still clear the stale defaults if present.
            UserDefaults.standard.removeObject(forKey: Self.legacyProviderDefaultsKey)
            UserDefaults.standard.removeObject(forKey: Self.legacyModelDefaultsKey)
            return
        }

        let provider: AIProvider?
        if let raw = UserDefaults.standard.string(forKey: Self.legacyProviderDefaultsKey),
           let resolved = AIProvider(rawValue: raw) {
            provider = resolved
        } else {
            provider = Self.detectProvider(from: legacyKey)
        }

        if let provider {
            if Self.readSecretFromDB(provider: provider) == nil {
                saveSecretToDB(key: legacyKey, provider: provider)
            }
            // Adopt the legacy model choice as this provider's saved model.
            if let legacyModel = UserDefaults.standard.string(forKey: Self.legacyModelDefaultsKey) {
                var dict = UserDefaults.standard.dictionary(forKey: Self.modelSelectionDefaultsKey) as? [String: String] ?? [:]
                dict[provider.rawValue] = legacyModel
                UserDefaults.standard.set(dict, forKey: Self.modelSelectionDefaultsKey)
            }
            print("🔁 Migrated legacy API key to \(provider.displayName)")
        }

        // Drop the legacy item only when the key actually lives at its new
        // home, a failed save must not destroy the only copy.
        if let provider, Self.readSecretFromDB(provider: provider) != nil {
            Self.deleteKeychainItem(account: Self.legacyAccountName)
        }
        UserDefaults.standard.removeObject(forKey: Self.legacyProviderDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.legacyModelDefaultsKey)
    }

    private static func keychainItemExists(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceName,
            kSecAttrAccount as String: account
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    /// Removes the provider/model Keychain entries written by older builds.
    /// Deletes are prompt-free.
    private func deleteLegacyPreferenceKeychainItems() {
        for account in [Self.legacyProviderAccountName, Self.legacyModelAccountName] {
            Self.deleteKeychainItem(account: account)
        }
    }

    // MARK: - SecretsDB one-time migration (Keychain → encrypted DB)
    //
    // Runs inside the first unlock post-upgrade, never launch: for every
    // configured/cached provider with a `key_*` Keychain item, seal → write
    // DB row → decrypt-verify → delete the Keychain item. Crash-safe +
    // idempotent: sealed+verified rows are skipped on re-run, failures keep
    // the Keychain item (retry next unlock, never data loss).
    // Runs BEFORE the legacy single-key migration so a legacy key that was
    // already fanned out to a per-provider item migrates exactly once.
    private func runSecretsDBMigrationIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: Self.secretsDBMigrationDoneKey) else { return }
        // Providers worth scanning: live list + cached list (a settings
        // reset can empty the live list while Keychain items still exist).
        var raws = Set(configuredProviders.map(\.rawValue))
        raws.formUnion(Self.cachedVault().providers.map(\.rawValue))
        var migrated: [AIProvider] = []
        for raw in raws.sorted() {
            guard let provider = AIProvider(rawValue: raw) else { continue }
            // Already sealed+verified: skip without touching the Keychain.
            if Self.readSecretFromDB(provider: provider) != nil {
                if Self.keychainItemExists(account: Self.keychainAccount(for: provider)) {
                    Self.deleteKeychainItem(account: Self.keychainAccount(for: provider))
                }
                continue
            }
            // No Keychain item (or unreadable): nothing to migrate for this
            // provider. DB stays authoritative; a blocked read is NOT healed
            // by deleting anything.
            guard let secret = Self.readKeyFromKeychain(provider: provider) else { continue }
            guard saveSecretToDB(key: secret, provider: provider) else {
                print("⚠️ Secrets migration deferred for \(raw) (DB save failed, Keychain item kept)")
                continue
            }
            Self.deleteKeychainItem(account: Self.keychainAccount(for: provider))
            migrated.append(provider)
            print("🔁 Migrated \(provider.displayName) key to encrypted DB")
        }
        // Adopt migrated providers into the live list (fixes the "empty
        // vault after reset-wiped cache" case: keys exist, UI listed none).
        var changed = false
        for provider in migrated where !configuredProviders.contains(provider) {
            configuredProviders.append(provider)
            providerStatuses[provider] = Self.wasValidated(provider) ? .valid(provider: provider) : .untested
            if let secret = Self.readSecretFromDB(provider: provider) {
                providerKeyPreviews[provider] = Self.keyPreview(secret)
            }
            changed = true
        }
        if changed {
            configuredProviders.sort {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
            persistVaultCache()
        }
        // The flag means "scan ran", not "every item moved": providers added
        // while the DB was unavailable migrate on the next unlock's scan…
        // except the flag would skip that scan. So: set the flag only when
        // no Keychain provider items remain; otherwise re-scan next unlock.
        let remaining = raws.compactMap { AIProvider(rawValue: $0) }
            .filter { Self.keychainItemExists(account: Self.keychainAccount(for: $0)) }
        if remaining.isEmpty {
            UserDefaults.standard.set(true, forKey: Self.secretsDBMigrationDoneKey)
        } else {
            print("⚠️ Secrets migration incomplete (\(remaining.map(\.rawValue).joined(separator: ", ")) still in Keychain), will retry next unlock")
        }
    }

    // MARK: - Clear All Data
    /// Explicit user action (Settings → AI Settings → Clear All AI Data,
    /// confirmed): deletes DB rows + DEK sidecar + legacy Keychain leftovers
    /// + all cached state. Without the sidecar the blobs are opaque forever.
    /// Copy in the confirm dialog must say keys are unrecoverable (see
    /// AISettingsTab.clearDataSection), never "removed from this Mac".
    func clearAll() {
        for provider in configuredProviders {
            Self.deleteSecretFromDB(provider: provider)
            // Belt: a pre-migration item (scan never ran) must not survive
            // "Clear Everything" as a phantom re-appearing key.
            Self.deleteKeyFromKeychain(provider: provider)
        }
        Self.deleteKeychainItem(account: Self.legacyAccountName)
        SecretsDEKStore.destroy(appSupportURL: Self.vaultAppSupportURL())
        Self.sessionDEK = nil

        configuredProviders = []
        providerStatuses = [:]
        providerKeyPreviews = [:]
        modelCache = [:]
        currentProvider = nil
        currentAPIKey = ""
        isVaultUnlocked = false
        keychainAccess = nil
        availableModels = []
        selectedModel = nil
        keyStatus = .none
        addError = nil

        for key in [Self.activeProviderDefaultsKey, Self.modelSelectionDefaultsKey,
                    Self.validatedDefaultsKey, Self.legacyProviderDefaultsKey, Self.legacyModelDefaultsKey,
                    Self.customBaseURLDefaultsKey, Self.customDefaultModelDefaultsKey,
                    Self.cachedProvidersKey, Self.cachedPreviewsKey] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        print("🗑️ API key data cleared")
    }

    // MARK: - Key Preview
    /// Masks a key for display: first 6 chars, ellipsis, last 4 chars.
    static func keyPreview(_ key: String) -> String {
        guard key.count > 12 else {
            return String(key.prefix(4)) + "…"
        }
        let head = key.prefix(6)
        let tail = key.suffix(4)
        return "\(head)…\(tail)"
    }

    // MARK: - Custom OpenAI-Compatible Endpoint
    // For services that speak the OpenAI protocol but issue their own key
    // formats and hostnames (AgentRouter, OpenRouter-style proxies, local
    // servers like LM Studio). One custom slot is kept; adding a new endpoint
    // replaces the previous custom key and URL.

    static var customOpenAIBaseURL: String? {
        UserDefaults.standard.string(forKey: Self.customBaseURLDefaultsKey)
    }

    static var customOpenAIHost: String? {
        guard let base = customOpenAIBaseURL, let url = URL(string: base) else { return nil }
        return url.host
    }

    static var customOpenAIDefaultModelId: String? {
        UserDefaults.standard.string(forKey: Self.customDefaultModelDefaultsKey)
    }

    /// Normalizes a base URL: trims slashes, requires https by default, and
    /// appends `/v1` when the user only pasted a bare host. Plain `http` is
    /// accepted ONLY with explicit opt-in (S2: a Bearer key over cleartext
    /// HTTP leaks to any network observer, local dev servers like LM Studio
    /// pass `allowInsecureHTTP: true` deliberately).
    static func normalizeCustomBaseURL(_ raw: String, allowInsecureHTTP: Bool = false) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        guard let url = URL(string: s),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || (scheme == "http" && allowInsecureHTTP)),
              url.host != nil else { return nil }
        let path = url.path
        if path.isEmpty || path == "/" {
            s += "/v1"
        }
        return s
    }

    /// Validates a key against `GET {base}/models` and stores it as the
    /// custom endpoint. The base URL is saved first so AIService can resolve
    /// it during validation. Plain-http needs `allowInsecureHTTP` (S2) ,
    /// otherwise the failure message says so instead of a vague "enter URL".
    func addCustomProvider(key: String, baseURL: String, allowInsecureHTTP: Bool = false,
                           completion: ((Bool, String?) -> Void)? = nil) {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedURL.lowercased().hasPrefix("http://"), !allowInsecureHTTP {
            completion?(false, "Plain http sends your key unencrypted, use https, or tick “Allow insecure http” for a local server you trust.")
            return
        }
        guard !trimmedKey.isEmpty, let normalized = Self.normalizeCustomBaseURL(baseURL, allowInsecureHTTP: allowInsecureHTTP) else {
            completion?(false, "Enter the base URL (e.g. https://host/v1) and the API key.")
            return
        }

        UserDefaults.standard.set(normalized, forKey: Self.customBaseURLDefaultsKey)
        Task {
            let service = AIService(apiKey: trimmedKey, provider: .customOpenAI)
            let ok = (try? await service.validateKey()) ?? false
            await MainActor.run {
                guard ok else {
                    UserDefaults.standard.removeObject(forKey: Self.customBaseURLDefaultsKey)
                    completion?(false, "Could not connect to \(normalized). Check the URL and key, then try again.")
                    return
                }
                guard self.saveSecretToDB(key: trimmedKey, provider: .customOpenAI) else {
                    completion?(false, "Could not save the key (vault unavailable). Nothing was registered.")
                    return
                }
                self.registerAndSelect(provider: .customOpenAI, key: trimmedKey, status: .valid(provider: .customOpenAI))
                self.markValidated(.customOpenAI)
                print("✅ Custom OpenAI-compatible endpoint added (\(normalized))")
                completion?(true, nil)
            }
        }
    }
}

// MARK: - AI Provider
enum AIProvider: String, CaseIterable, Codable, Identifiable {
    case openAI = "openai"
    case anthropic = "anthropic"
    case google = "google"
    case groq = "groq"
    case openRouter = "openrouter"
    case cerebras = "cerebras"
    case huggingFace = "huggingface"
    case nvidiaNIM = "nvidia_nim"
    case togetherAI = "together_ai"
    case fireworks = "fireworks"
    case deepSeek = "deepseek"
    case apiFreeLLM = "apifreellm"
    case llmAPI = "llmapi"
    case mistral = "mistral"
    case githubModels = "github_models"
    case cloudflare = "cloudflare"
    case shuttleAI = "shuttleai"
    case klusterAI = "kluster_ai"
    case zhipu = "zhipu_zai"
    case sambaNova = "sambanova"
    case hyperbolic = "hyperbolic"
    case novita = "novita"
    case swiftRouter = "swiftrouter"
    case siliconFlow = "siliconflow"
    case cohere = "cohere"
    case nagaAI = "naga_ai"
    case aiHubMix = "aihubmix"
    case deepInfra = "deepinfra"
    case aimlAPI = "aiml_api"
    case xAI = "xai"
    case perplexity = "perplexity"
    case zukijourney = "zukijourney"
    case moonshotAI = "moonshot"
    case nebius = "nebius"
    case upstage = "upstage"
    case agentRouter = "agentrouter"
    // MARK: Batch 1, frontier + China direct (Bearer-only, OpenAI-compat
    // chat/completions; base URLs from the foisalislambd/all-llm-provider-list
    // directory, cross-checked against official docs where noted).
    case ai21 = "ai21"
    case alibabaQwen = "alibaba_qwen"
    case baiduQianfan = "baidu_qianfan"
    case byteDance = "bytedance_doubao"
    case minimax = "minimax"
    case reka = "reka"
    case stepFun = "stepfun"
    case tencentHunyuan = "tencent_hunyuan"
    // MARK: Batch 2, inference hosts (all Bearer-only OpenAI-compat;
    // base URLs from the foisalislambd/all-llm-provider-list directory).
    // Prefix evidence where documented; the rest ride the ambiguous
    // fan-outs or the bare-token picker (never invented prefixes).
    case lepton = "lepton"
    case friendli = "friendli"
    case morph = "morph"
    case anyscale = "anyscale"
    case inferencenet = "inferencenet"
    case arcee = "arcee"
    case parasail = "parasail"
    case infermatic = "infermatic"
    case featherless = "featherless"
    case chutes = "chutes"
    // MARK: Batch 3, gateways + sovereign/EU + misc Bearer-only hosts.
    // /models liveness was probed 2026-09-14 (200/401 = live route;
    // 404/DNS = dead, excluded): requesty/helicone/vercel/cortecs/
    // llmgateway/zenmux/opencode-zen/akash/atlas/ionet/nextbit/venice/
    // wafer/ovh/switchpoint(axiom path? no, ppq.ai)/discounted pass;
    // unify/lemondata/relace DNS-dead; nlpcloud/coze/frogbot/sagg 404.
    case requesty = "requesty"
    case helicone = "helicone_gateway"
    case vercelGateway = "vercel_gateway"
    case cortecs = "cortecs"
    case llmGateway = "llmgateway"
    case zenmux = "zenmux"
    case opencodeZen = "opencode_zen"
    case akash = "akash"
    case atlasCloud = "atlascloud"
    case ionet = "ionet"
    case nextbit = "nextbit"
    case venice = "venice"
    case wafer = "wafer"
    case ovhcloud = "ovhcloud"
    case switchpoint = "switchpoint"
    case discountedTokens = "discounted_tokens"
    case customOpenAI = "custom_openai"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .google: return "Google Gemini"
        case .groq: return "Groq"
        case .openRouter: return "OpenRouter"
        case .cerebras: return "Cerebras"
        case .huggingFace: return "Hugging Face"
        case .nvidiaNIM: return "NVIDIA NIM"
        case .togetherAI: return "Together AI"
        case .fireworks: return "Fireworks AI"
        case .deepSeek: return "DeepSeek"
        case .apiFreeLLM: return "APIFreeLLM"
        case .llmAPI: return "LLM API"
        case .mistral: return "Mistral AI"
        case .githubModels: return "GitHub Models"
        case .cloudflare: return "Cloudflare AI"
        case .shuttleAI: return "ShuttleAI"
        case .klusterAI: return "Kluster AI"
        case .zhipu: return "Zhipu Z.ai"
        case .sambaNova: return "SambaNova"
        case .hyperbolic: return "Hyperbolic"
        case .novita: return "Novita AI"
        case .swiftRouter: return "SwiftRouter"
        case .siliconFlow: return "SiliconFlow"
        case .cohere: return "Cohere"
        case .nagaAI: return "Naga AI"
        case .aiHubMix: return "AIHubMix"
        case .deepInfra: return "DeepInfra"
        case .aimlAPI: return "AIML API"
        case .xAI: return "xAI Grok"
        case .perplexity: return "Perplexity"
        case .zukijourney: return "ZukiJourney"
        case .moonshotAI: return "Moonshot AI (Kimi)"
        case .nebius: return "Nebius"
        case .upstage: return "Upstage"
        case .agentRouter: return "AgentRouter (DeepSeek V4)"
        case .ai21: return "AI21 Labs"
        case .alibabaQwen: return "Alibaba Qwen"
        case .baiduQianfan: return "Baidu Qianfan"
        case .byteDance: return "ByteDance Doubao"
        case .minimax: return "MiniMax"
        case .reka: return "Reka AI"
        case .stepFun: return "StepFun"
        case .tencentHunyuan: return "Tencent Hunyuan"
        case .lepton: return "Lepton AI"
        case .friendli: return "FriendliAI"
        case .morph: return "Morph LLM"
        case .anyscale: return "Anyscale"
        case .inferencenet: return "InferenceNet"
        case .arcee: return "Arcee AI"
        case .parasail: return "Parasail"
        case .infermatic: return "Infermatic"
        case .featherless: return "Featherless"
        case .chutes: return "Chutes"
        case .requesty: return "Requesty"
        case .helicone: return "Helicone Gateway"
        case .vercelGateway: return "Vercel AI Gateway"
        case .cortecs: return "Cortecs"
        case .llmGateway: return "LLM Gateway"
        case .zenmux: return "ZenMux"
        case .opencodeZen: return "OpenCode Zen"
        case .akash: return "Akash ML"
        case .atlasCloud: return "Atlas Cloud"
        case .ionet: return "io.net"
        case .nextbit: return "NextBit"
        case .venice: return "Venice"
        case .wafer: return "Wafer"
        case .ovhcloud: return "OVHcloud AI"
        case .switchpoint: return "Switchpoint"
        case .discountedTokens: return "Discounted Tokens"
        case .customOpenAI: return "Custom OpenAI-Compatible"
        }
    }

    var icon: String {
        switch self {
        case .openAI: return "brain.head.profile"
        case .anthropic: return "sparkle"
        case .google: return "star.fill"
        case .groq: return "bolt.fill"
        case .openRouter: return "arrow.triangle.branch"
        case .cerebras: return "bolt.ring.closed"
        case .huggingFace: return "face.smiling.fill"
        case .nvidiaNIM: return "cpu.fill"
        case .togetherAI: return "network"
        case .fireworks: return "burst.fill"
        case .deepSeek: return "cube.fill"
        case .apiFreeLLM: return "gift.fill"
        case .llmAPI: return "link"
        case .mistral: return "wind"
        case .githubModels: return "terminal.fill"
        case .cloudflare: return "cloud.fill"
        case .shuttleAI: return "paperplane.fill"
        case .klusterAI: return "rectangle.3.group.fill"
        case .zhipu: return "shield.checkerboard"
        case .sambaNova: return "waveform.path.ecg"
        case .hyperbolic: return "chart.xyaxis.line"
        case .novita: return "circle.grid.3x3.fill"
        case .swiftRouter: return "bolt.horizontal.fill"
        case .siliconFlow: return "wind"
        case .cohere: return "app.gift"
        case .nagaAI: return "flame.fill"
        case .aiHubMix: return "shuffle"
        case .deepInfra: return "square.stack.3d.down.right"
        case .aimlAPI: return "waveform"
        case .xAI: return "x.squareroot"
        case .perplexity: return "magnifyingglass.circle.fill"
        case .zukijourney: return "airplane"
        case .moonshotAI: return "moon.fill"
        case .nebius: return "cube.transparent"
        case .upstage: return "arrow.up.circle.fill"
        case .agentRouter: return "bolt.circle.fill"
        case .ai21: return "book.fill"
        case .alibabaQwen: return "cloud.fill"
        case .baiduQianfan: return "pawprint.fill"
        case .byteDance: return "music.note"
        case .minimax: return "m.square.fill"
        case .reka: return "r.square.fill"
        case .stepFun: return "stairs"
        case .tencentHunyuan: return "t.square.fill"
        case .lepton: return "atom"
        case .friendli: return "face.smiling"
        case .morph: return "wand.and.stars"
        case .anyscale: return "scale.3d"
        case .inferencenet: return "network.badge.shield.half.filled"
        case .arcee: return "a.square.fill"
        case .parasail: return "sailboat.fill"
        case .infermatic: return "gearshape.2.fill"
        case .featherless: return "feather"
        case .chutes: return "water.waves"
        case .requesty: return "arrow.triangle.swap"
        case .helicone: return "binoculars.fill"
        case .vercelGateway: return "triangle.fill"
        case .cortecs: return "c.square.fill"
        case .llmGateway: return "door.left.hand.open"
        case .zenmux: return "z.square.fill"
        case .opencodeZen: return "o.square.fill"
        case .akash: return "server.rack"
        case .atlasCloud: return "globe.americas.fill"
        case .ionet: return "circle.grid.cross.fill"
        case .nextbit: return "n.square.fill"
        case .venice: return "building.columns.fill"
        case .wafer: return "cpu"
        case .ovhcloud: return "cloud"
        case .switchpoint: return "arrow.left.arrow.right"
        case .discountedTokens: return "tag.fill"
        case .customOpenAI: return "puzzlepiece.extension"
        }
    }

    var baseURL: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .google: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .groq: return "https://api.groq.com/openai/v1"
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .cerebras: return "https://api.cerebras.ai/v1"
        case .huggingFace: return "https://router.huggingface.co/v1"
        case .nvidiaNIM: return "https://integrate.api.nvidia.com/v1"
        case .togetherAI: return "https://api.together.xyz/v1"
        case .fireworks: return "https://api.fireworks.ai/inference/v1"
        case .deepSeek: return "https://api.deepseek.com/v1"
        case .apiFreeLLM: return "https://apifreellm.com/api/v1/chat"
        case .llmAPI: return "https://api.llmapi.ai/v1"
        case .mistral: return "https://api.mistral.ai/v1"
        case .githubModels: return "https://models.inference.ai.azure.com"
        case .cloudflare: return "https://api.cloudflare.com/client/v4/accounts"
        case .shuttleAI: return "https://api.shuttleai.com/v1"
        case .klusterAI: return "https://api.kluster.ai/v1"
        case .zhipu: return "https://open.bigmodel.cn/api/paas/v4"
        case .sambaNova: return "https://api.sambanova.ai/v1"
        case .hyperbolic: return "https://api.hyperbolic.xyz/v1"
        case .novita: return "https://api.novita.ai/v3/openai"
        case .swiftRouter: return "https://api.swiftrouter.com/v1"
        case .siliconFlow: return "https://api.siliconflow.cn/v1"
        case .cohere: return "https://api.cohere.com/compatibility/v1"
        case .nagaAI: return "https://api.naga.ac/v1"
        case .aiHubMix: return "https://aihubmix.com/v1"
        case .deepInfra: return "https://api.deepinfra.com/v1/openai"
        case .aimlAPI: return "https://api.aimlapi.com/v1"
        case .xAI: return "https://api.x.ai/v1"
        case .perplexity: return "https://api.perplexity.ai"
        case .zukijourney: return "https://api.zukijourney.com/v1"
        case .moonshotAI: return "https://api.moonshot.ai/v1"
        case .nebius: return "https://api.tokenfactory.nebius.com/v1"
        case .upstage: return "https://api.upstage.ai/v1/solar"
        case .agentRouter: return "https://agentrouter-5c61ba90b667.herokuapp.com/v1"
        // Batch 1: frontier + China direct. Qwen uses the legacy shared
        // DashScope intl domain (no workspace id needed); Qianfan v2 takes
        // `bce-v3/ALTAK-…` Bearer keys; Volcengine Ark + Hunyuan are stock
        // OpenAI-compat; QianwenAI (Qianwen) + StepFun per official docs.
        case .ai21: return "https://api.ai21.com/studio/v1"
        case .alibabaQwen: return "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"
        case .baiduQianfan: return "https://qianfan.baidubce.com/v2"
        case .byteDance: return "https://ark.cn-beijing.volces.com/api/v3"
        case .minimax: return "https://api.minimax.io/v1"
        case .reka: return "https://api.reka.ai/v1"
        case .stepFun: return "https://api.stepfun.com/v1"
        case .tencentHunyuan: return "https://api.hunyuan.cloud.tencent.com/v1"
        // Batch 2: inference hosts (directory URLs, all https).
        case .lepton: return "https://api.lepton.ai/v1"
        case .friendli: return "https://api.friendli.ai/serverless/v1"
        case .morph: return "https://api.morphllm.com/v1"
        case .anyscale: return "https://api.endpoints.anyscale.com/v1"
        case .inferencenet: return "https://api.inference.net/v1"
        case .arcee: return "https://conductor.arcee.ai/v1"
        case .parasail: return "https://api.saas.parasail.io/v1"
        case .infermatic: return "https://api.totalgpt.ai"
        case .featherless: return "https://api.featherless.ai/v1"
        case .chutes: return "https://llm.chutes.ai/v1"
        // Batch 3: gateways + sovereign/EU (all https, route-verified).
        case .requesty: return "https://router.requesty.ai/v1"
        case .helicone: return "https://ai-gateway.helicone.ai/v1"
        case .vercelGateway: return "https://ai-gateway.vercel.sh/v1"
        case .cortecs: return "https://api.cortecs.ai/v1"
        case .llmGateway: return "https://api.llmgateway.io/v1"
        case .zenmux: return "https://zenmux.ai/api/v1"
        case .opencodeZen: return "https://opencode.ai/zen/v1"
        case .akash: return "https://api.akashml.com/v1"
        case .atlasCloud: return "https://api.atlascloud.ai/v1"
        case .ionet: return "https://api.intelligence.io.solutions/api/v1"
        case .nextbit: return "https://api.nextbit256.com/v1"
        case .venice: return "https://api.venice.ai/api/v1"
        case .wafer: return "https://pass.wafer.ai/v1"
        case .ovhcloud: return "https://oai.endpoints.kepler.ai.cloud.ovh.net/v1"
        case .switchpoint: return "https://api.ppq.ai"
        case .discountedTokens: return "https://discountedtokens.com/v1"
        case .customOpenAI: return APIKeyManager.customOpenAIBaseURL ?? "https://api.openai.com/v1"
        }
    }

    var accentColor: String {
        switch self {
        case .openAI: return "10A37F"      // OpenAI green
        case .anthropic: return "D4A27F"    // Anthropic orange
        case .google: return "4285F4"       // Google blue
        case .groq: return "F55036"         // Groq red
        case .openRouter: return "6366F1"   // OpenRouter indigo
        case .cerebras: return "E3B34C"     // Cerebras gold
        case .huggingFace: return "FFD21E"  // HuggingFace yellow
        case .nvidiaNIM: return "76B900"    // Nvidia green
        case .togetherAI: return "4F46E5"   // Indigo
        case .fireworks: return "E63946"    // Red-pink
        case .deepSeek: return "2D68C4"     // DeepSeek blue
        case .apiFreeLLM: return "10A37F"   // Green
        case .llmAPI: return "4F46E5"       // Indigo
        case .mistral: return "F07300"      // Mistral orange
        case .githubModels: return "24292E" // Black/Dark gray
        case .cloudflare: return "F38020"   // Orange
        case .shuttleAI: return "FF5733"    // Red-orange
        case .klusterAI: return "6D28D9"    // Purple
        case .zhipu: return "3B82F6"        // Blue
        case .sambaNova: return "D97706"    // Amber
        case .hyperbolic: return "EC4899"   // Pink
        case .novita: return "8B5CF6"       // Violet
        case .swiftRouter: return "10B981"  // Emerald
        case .siliconFlow: return "3B82F6"
        case .cohere: return "10B981"
        case .nagaAI: return "EF4444"
        case .aiHubMix: return "6366F1"
        case .deepInfra: return "8B5CF6"
        case .aimlAPI: return "EC4899"
        case .xAI: return "000000"
        case .perplexity: return "10A37F"
        case .zukijourney: return "F59E0B"
        case .moonshotAI: return "6C5CE7"
        case .nebius: return "A259FF"
        case .upstage: return "E11D48"
        case .agentRouter: return "7C3AED"
        case .ai21: return "1F6FEB"
        case .alibabaQwen: return "FF6A00"
        case .baiduQianfan: return "2932D1"
        case .byteDance: return "00D8FF"
        case .minimax: return "E60012"
        case .reka: return "0EA5E9"
        case .stepFun: return "14B8A6"
        case .tencentHunyuan: return "0052D9"
        case .lepton: return "7C3AED"
        case .friendli: return "F59E0B"
        case .morph: return "10B981"
        case .anyscale: return "3B82F6"
        case .inferencenet: return "06B6D4"
        case .arcee: return "EF4444"
        case .parasail: return "0EA5E9"
        case .infermatic: return "8B5CF6"
        case .featherless: return "A78BFA"
        case .chutes: return "22C55E"
        case .requesty: return "F43F5E"
        case .helicone: return "0EA5E9"
        case .vercelGateway: return "000000"
        case .cortecs: return "10B981"
        case .llmGateway: return "6366F1"
        case .zenmux: return "8B5CF6"
        case .opencodeZen: return "1F6FEB"
        case .akash: return "EF4444"
        case .atlasCloud: return "3B82F6"
        case .ionet: return "22C55E"
        case .nextbit: return "F59E0B"
        case .venice: return "F97316"
        case .wafer: return "06B6D4"
        case .ovhcloud: return "000E9C"
        case .switchpoint: return "EC4899"
        case .discountedTokens: return "10B981"
        case .customOpenAI: return "6366F1"
        }
    }
}

// MARK: - AI Model
struct AIModel: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let provider: AIProvider
    let tier: Tier
    let contextWindow: Int

    enum Tier: Int, Codable, Comparable {
        case premium = 0
        case fast = 1
        case budget = 2

        static func < (lhs: AIModel.Tier, rhs: AIModel.Tier) -> Bool {
            lhs.rawValue < rhs.rawValue
        }

        var icon: String {
            switch self {
            case .premium: return "🟣"
            case .fast: return "🔵"
            case .budget: return "🟢"
            }
        }

        var label: String {
            switch self {
            case .premium: return "Premium"
            case .fast: return "Fast"
            case .budget: return "Budget"
            }
        }
    }

    // Well-known model definitions for when /models endpoint isn't available
    static let wellKnown: [AIProvider: [AIModel]] = [
        .openAI: [
            AIModel(id: "gpt-4o", name: "GPT-4o", provider: .openAI, tier: .premium, contextWindow: 128000),
            AIModel(id: "gpt-4o-mini", name: "GPT-4o Mini", provider: .openAI, tier: .fast, contextWindow: 128000),
            AIModel(id: "gpt-4-turbo", name: "GPT-4 Turbo", provider: .openAI, tier: .premium, contextWindow: 128000),
        ],
        .anthropic: [
            AIModel(id: "claude-opus-4-8", name: "Claude Opus 4.8", provider: .anthropic, tier: .premium, contextWindow: 1000000),
            AIModel(id: "claude-sonnet-4-6", name: "Claude Sonnet 4.6", provider: .anthropic, tier: .premium, contextWindow: 1000000),
            AIModel(id: "claude-haiku-4-5", name: "Claude Haiku 4.5", provider: .anthropic, tier: .fast, contextWindow: 200000),
        ],
        .google: [
            AIModel(id: "gemini-2.5-pro", name: "Gemini 2.5 Pro", provider: .google, tier: .premium, contextWindow: 1048576),
            AIModel(id: "gemini-2.5-flash", name: "Gemini 2.5 Flash", provider: .google, tier: .fast, contextWindow: 1048576),
        ],
        .groq: [
            AIModel(id: "llama-3.3-70b-versatile", name: "Llama 3.3 70B", provider: .groq, tier: .budget, contextWindow: 128000),
            AIModel(id: "llama-3.1-8b-instant", name: "Llama 3.1 8B", provider: .groq, tier: .budget, contextWindow: 128000),
        ],
        .openRouter: [
            AIModel(id: "openai/gpt-4o", name: "GPT-4o (via OR)", provider: .openRouter, tier: .premium, contextWindow: 128000),
            AIModel(id: "anthropic/claude-sonnet-4", name: "Claude Sonnet 4 (via OR)", provider: .openRouter, tier: .premium, contextWindow: 200000),
            AIModel(id: "google/gemini-2.5-flash", name: "Gemini Flash (via OR)", provider: .openRouter, tier: .fast, contextWindow: 1048576),
        ],
        .cerebras: [
            AIModel(id: "llama3.1-8b", name: "Llama 3.1 8B", provider: .cerebras, tier: .budget, contextWindow: 128000),
            AIModel(id: "llama3.1-70b", name: "Llama 3.1 70B", provider: .cerebras, tier: .budget, contextWindow: 128000),
        ],
        .huggingFace: [
            AIModel(id: "meta-llama/Llama-3.3-70B-Instruct", name: "Llama 3.3 70B", provider: .huggingFace, tier: .premium, contextWindow: 128000),
            AIModel(id: "Qwen/Qwen2.5-7B-Instruct", name: "Qwen 2.5 7B", provider: .huggingFace, tier: .fast, contextWindow: 128000),
        ],
        .nvidiaNIM: [
            AIModel(id: "meta/llama-3.1-8b-instruct", name: "Llama 3.1 8B", provider: .nvidiaNIM, tier: .budget, contextWindow: 128000),
            AIModel(id: "nvidia/llama-3.1-nemotron-70b-instruct", name: "Nemotron 70B", provider: .nvidiaNIM, tier: .premium, contextWindow: 128000),
        ],
        .togetherAI: [
            AIModel(id: "meta-llama/Llama-3.3-70B-Instruct-Turbo", name: "Llama 3.3 70B Turbo", provider: .togetherAI, tier: .premium, contextWindow: 128000),
            AIModel(id: "Qwen/Qwen2.5-72B-Instruct-Turbo", name: "Qwen 2.5 72B Turbo", provider: .togetherAI, tier: .premium, contextWindow: 128000),
        ],
        .fireworks: [
            AIModel(id: "accounts/fireworks/models/llama-v3p3-70b-instruct", name: "Llama 3.3 70B", provider: .fireworks, tier: .premium, contextWindow: 128000),
        ],
        .deepSeek: [
            AIModel(id: "deepseek-chat", name: "DeepSeek V3", provider: .deepSeek, tier: .premium, contextWindow: 64000),
            AIModel(id: "deepseek-reasoner", name: "DeepSeek R1", provider: .deepSeek, tier: .premium, contextWindow: 64000),
        ],
        .apiFreeLLM: [
            AIModel(id: "apifreellm", name: "APIFreeLLM Default", provider: .apiFreeLLM, tier: .fast, contextWindow: 8192),
        ],
        .llmAPI: [
            AIModel(id: "gpt-4o", name: "GPT-4o", provider: .llmAPI, tier: .premium, contextWindow: 128000),
            AIModel(id: "gpt-4o-mini", name: "GPT-4o Mini", provider: .llmAPI, tier: .fast, contextWindow: 128000),
        ],
        .mistral: [
            AIModel(id: "open-mistral-nemo", name: "Mistral Nemo", provider: .mistral, tier: .fast, contextWindow: 128000),
            AIModel(id: "mistral-large-latest", name: "Mistral Large", provider: .mistral, tier: .premium, contextWindow: 128000),
        ],
        .githubModels: [
            AIModel(id: "gpt-4o-mini", name: "GPT-4o Mini", provider: .githubModels, tier: .fast, contextWindow: 128000),
            AIModel(id: "gpt-4o", name: "GPT-4o", provider: .githubModels, tier: .premium, contextWindow: 128000),
        ],
        .cloudflare: [
            AIModel(id: "@cf/meta/llama-3.1-8b-instruct", name: "Llama 3.1 8B", provider: .cloudflare, tier: .fast, contextWindow: 8192),
        ],
        .shuttleAI: [
            AIModel(id: "gpt-oss-20b", name: "GPT OSS 20B", provider: .shuttleAI, tier: .fast, contextWindow: 8192),
        ],
        .klusterAI: [
            AIModel(id: "deepseek-r1", name: "DeepSeek R1", provider: .klusterAI, tier: .premium, contextWindow: 64000),
        ],
        .zhipu: [
            AIModel(id: "glm-4.5-air", name: "GLM 4.5 Air", provider: .zhipu, tier: .premium, contextWindow: 128000),
        ],
        .sambaNova: [
            AIModel(id: "Meta-Llama-3.3-70B-Instruct", name: "Llama 3.3 70B", provider: .sambaNova, tier: .premium, contextWindow: 128000),
        ],
        .hyperbolic: [
            AIModel(id: "meta-llama/Meta-Llama-3.1-70B-Instruct", name: "Llama 3.1 70B", provider: .hyperbolic, tier: .premium, contextWindow: 128000),
        ],
        .novita: [
            AIModel(id: "meta-llama/llama-3.3-70b-instruct", name: "Llama 3.3 70B", provider: .novita, tier: .premium, contextWindow: 128000),
        ],
        .swiftRouter: [
            AIModel(id: "gpt-4o", name: "GPT-4o", provider: .swiftRouter, tier: .premium, contextWindow: 128000),
            AIModel(id: "claude-3-5-sonnet", name: "Claude 3.5 Sonnet", provider: .swiftRouter, tier: .premium, contextWindow: 200000),
        ],
        .siliconFlow: [
            AIModel(id: "Qwen/Qwen2.5-7B-Instruct", name: "Qwen 2.5 7B", provider: .siliconFlow, tier: .fast, contextWindow: 32000),
            AIModel(id: "deepseek-ai/DeepSeek-V3", name: "DeepSeek V3", provider: .siliconFlow, tier: .premium, contextWindow: 64000)
        ],
        .cohere: [
            AIModel(id: "command-r7b-12-2024", name: "Command R7B", provider: .cohere, tier: .fast, contextWindow: 128000)
        ],
        .nagaAI: [
            AIModel(id: "glm-4.5-air", name: "GLM 4.5 Air", provider: .nagaAI, tier: .fast, contextWindow: 128000)
        ],
        .aiHubMix: [
            AIModel(id: "gpt-4o-mini", name: "GPT-4o Mini", provider: .aiHubMix, tier: .fast, contextWindow: 128000)
        ],
        .deepInfra: [
            AIModel(id: "meta-llama/Meta-Llama-3.1-70B-Instruct", name: "Llama 3.1 70B", provider: .deepInfra, tier: .premium, contextWindow: 128000)
        ],
        .aimlAPI: [
            AIModel(id: "gpt-4o", name: "GPT-4o", provider: .aimlAPI, tier: .premium, contextWindow: 128000)
        ],
        .xAI: [
            AIModel(id: "grok-2-1212", name: "Grok 2", provider: .xAI, tier: .premium, contextWindow: 128000)
        ],
        .perplexity: [
            AIModel(id: "sonar", name: "Sonar Online", provider: .perplexity, tier: .premium, contextWindow: 128000)
        ],
        .zukijourney: [
            AIModel(id: "gpt-4o", name: "GPT-4o", provider: .zukijourney, tier: .premium, contextWindow: 128000)
        ],
        .moonshotAI: [
            AIModel(id: "moonshot-v1-128k", name: "Moonshot v1 128K", provider: .moonshotAI, tier: .premium, contextWindow: 128000),
            AIModel(id: "moonshot-v1-32k", name: "Moonshot v1 32K", provider: .moonshotAI, tier: .fast, contextWindow: 32000),
            AIModel(id: "moonshot-v1-8k", name: "Moonshot v1 8K", provider: .moonshotAI, tier: .fast, contextWindow: 8192),
        ],
        .nebius: [
            AIModel(id: "meta-llama/Meta-Llama-3.1-70B-Instruct", name: "Llama 3.1 70B", provider: .nebius, tier: .premium, contextWindow: 128000),
        ],
        .upstage: [
            AIModel(id: "solar-pro-2-preview", name: "Solar Pro 2", provider: .upstage, tier: .premium, contextWindow: 128000),
        ],
        .agentRouter: [
            AIModel(id: "deepseek/deepseek-v4-flash", name: "DeepSeek V4 Flash", provider: .agentRouter, tier: .fast, contextWindow: 128000),
            AIModel(id: "deepseek/deepseek-v4-pro", name: "DeepSeek V4 Pro", provider: .agentRouter, tier: .premium, contextWindow: 128000),
        ],
        // Batch 1 fallbacks: live /models is the source of truth; these
        // 1-2 current IDs each only cover offline/first-run.
        .ai21: [
            AIModel(id: "jamba-large", name: "Jamba Large", provider: .ai21, tier: .premium, contextWindow: 256000),
            AIModel(id: "jamba-mini", name: "Jamba Mini", provider: .ai21, tier: .fast, contextWindow: 256000),
        ],
        .alibabaQwen: [
            AIModel(id: "qwen-max", name: "Qwen Max", provider: .alibabaQwen, tier: .premium, contextWindow: 32000),
            AIModel(id: "qwen-plus", name: "Qwen Plus", provider: .alibabaQwen, tier: .fast, contextWindow: 128000),
        ],
        .baiduQianfan: [
            AIModel(id: "ernie-4.0-turbo-8k", name: "ERNIE 4.0 Turbo", provider: .baiduQianfan, tier: .premium, contextWindow: 128000),
            AIModel(id: "ernie-speed-8k", name: "ERNIE Speed", provider: .baiduQianfan, tier: .fast, contextWindow: 128000),
        ],
        .byteDance: [
            AIModel(id: "doubao-pro-4k", name: "Doubao Pro", provider: .byteDance, tier: .premium, contextWindow: 128000),
            AIModel(id: "doubao-lite-4k", name: "Doubao Lite", provider: .byteDance, tier: .fast, contextWindow: 128000),
        ],
        .minimax: [
            AIModel(id: "MiniMax-M2", name: "MiniMax M2", provider: .minimax, tier: .premium, contextWindow: 200000),
            AIModel(id: "MiniMax-M2.1", name: "MiniMax M2.1", provider: .minimax, tier: .fast, contextWindow: 200000),
        ],
        .reka: [
            AIModel(id: "reka-core", name: "Reka Core", provider: .reka, tier: .premium, contextWindow: 128000),
            AIModel(id: "reka-flash", name: "Reka Flash", provider: .reka, tier: .fast, contextWindow: 128000),
        ],
        .stepFun: [
            AIModel(id: "step-2-16k", name: "Step 2", provider: .stepFun, tier: .premium, contextWindow: 16000),
            AIModel(id: "step-1-flash", name: "Step 1 Flash", provider: .stepFun, tier: .fast, contextWindow: 32000),
        ],
        .tencentHunyuan: [
            AIModel(id: "hunyuan-turbo", name: "Hunyuan Turbo", provider: .tencentHunyuan, tier: .premium, contextWindow: 256000),
            AIModel(id: "hunyuan-lite", name: "Hunyuan Lite", provider: .tencentHunyuan, tier: .fast, contextWindow: 256000),
        ],
        // Batch 2 fallbacks: inference hosts serve fast-changing open-weight
        // catalogs, live /models decides; one stable ID each as backstop.
        .lepton: [
            AIModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", provider: .lepton, tier: .premium, contextWindow: 128000),
        ],
        .friendli: [
            AIModel(id: "llama-3.1-8b", name: "Llama 3.1 8B", provider: .friendli, tier: .fast, contextWindow: 128000),
        ],
        .morph: [
            AIModel(id: "morph-qwen35-397b", name: "Morph Qwen 397B", provider: .morph, tier: .premium, contextWindow: 128000),
        ],
        .anyscale: [
            AIModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", provider: .anyscale, tier: .premium, contextWindow: 128000),
        ],
        .inferencenet: [
            AIModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", provider: .inferencenet, tier: .premium, contextWindow: 128000),
        ],
        .arcee: [
            AIModel(id: "trinity-large", name: "Trinity Large", provider: .arcee, tier: .premium, contextWindow: 128000),
        ],
        .parasail: [
            AIModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", provider: .parasail, tier: .premium, contextWindow: 128000),
        ],
        .infermatic: [
            AIModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", provider: .infermatic, tier: .premium, contextWindow: 128000),
        ],
        .featherless: [
            AIModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", provider: .featherless, tier: .premium, contextWindow: 128000),
        ],
        .chutes: [
            AIModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", provider: .chutes, tier: .premium, contextWindow: 128000),
        ],
        // Batch 3 fallbacks: gateways route hundreds of models and sovereign
        // hosts mirror open-weight catalogs, live /models decides; one
        // stable ID each as backstop.
        .requesty: [
            AIModel(id: "gpt-4o-mini", name: "GPT-4o Mini", provider: .requesty, tier: .fast, contextWindow: 128000),
        ],
        .helicone: [
            AIModel(id: "gpt-4o-mini", name: "GPT-4o Mini", provider: .helicone, tier: .fast, contextWindow: 128000),
        ],
        .vercelGateway: [
            AIModel(id: "gpt-4o-mini", name: "GPT-4o Mini", provider: .vercelGateway, tier: .fast, contextWindow: 128000),
        ],
        .cortecs: [
            AIModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", provider: .cortecs, tier: .premium, contextWindow: 128000),
        ],
        .llmGateway: [
            AIModel(id: "gpt-4o-mini", name: "GPT-4o Mini", provider: .llmGateway, tier: .fast, contextWindow: 128000),
        ],
        .zenmux: [
            AIModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", provider: .zenmux, tier: .premium, contextWindow: 128000),
        ],
        .opencodeZen: [
            AIModel(id: "gpt-4o-mini", name: "GPT-4o Mini", provider: .opencodeZen, tier: .fast, contextWindow: 128000),
        ],
        .akash: [
            AIModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", provider: .akash, tier: .premium, contextWindow: 128000),
        ],
        .atlasCloud: [
            AIModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", provider: .atlasCloud, tier: .premium, contextWindow: 128000),
        ],
        .ionet: [
            AIModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", provider: .ionet, tier: .premium, contextWindow: 128000),
        ],
        .nextbit: [
            AIModel(id: "qwen-3-35b", name: "Qwen 3 35B", provider: .nextbit, tier: .premium, contextWindow: 32000),
        ],
        .venice: [
            AIModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", provider: .venice, tier: .premium, contextWindow: 128000),
        ],
        .wafer: [
            AIModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", provider: .wafer, tier: .premium, contextWindow: 128000),
        ],
        .ovhcloud: [
            AIModel(id: "llama-3.1-70b", name: "Llama 3.1 70B", provider: .ovhcloud, tier: .premium, contextWindow: 128000),
        ],
        .switchpoint: [
            AIModel(id: "gpt-4o-mini", name: "GPT-4o Mini", provider: .switchpoint, tier: .fast, contextWindow: 128000),
        ],
        .discountedTokens: [
            AIModel(id: "gpt-4o-mini", name: "GPT-4o Mini", provider: .discountedTokens, tier: .fast, contextWindow: 128000),
        ],
    ]
}
