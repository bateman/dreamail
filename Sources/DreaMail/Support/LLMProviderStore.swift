import Foundation

/// Which app feature a model call belongs to. Each task can use a
/// different provider/model (cheap local triage, hosted drafting).
enum LLMTask: String, CaseIterable, Sendable {
    case drafts, summaries, triage, askAI, handle
    /// Inline writing suggestions (Smart Compose-style).
    case suggest
}

struct LLMTaskAssignment: Codable, Equatable, Sendable {
    var providerID: UUID
    var model: String
}

/// Persists provider metadata in UserDefaults (never secrets — those live
/// in the Keychain under names derived here) and per-task model choices.
enum LLMProviderStore {
    static let defaultsKey = "llm.providers"
    /// Stable id for the built-in Ollama row so task assignments and
    /// defaults survive re-creation.
    static let builtInOllamaID = UUID(uuidString: "00000000-0000-0000-0000-00000000011A")!

    static func builtInOllama() -> LLMProviderConfig {
        LLMProviderConfig(id: builtInOllamaID, kind: .ollama, label: "Ollama (local)",
                          baseURL: Ollama.baseURL, defaultModel: Ollama.model,
                          authMode: .apiKey)
    }

    /// The built-in Ollama row is present while "Use Ollama" is on and
    /// always reflects the live `Ollama` settings; stored rows never shadow it.
    static func load(from defaults: UserDefaults = .standard) -> [LLMProviderConfig] {
        var providers: [LLMProviderConfig] = []
        if let data = defaults.data(forKey: defaultsKey) {
            providers = decodeProviders(from: data).filter { $0.id != builtInOllamaID }
        }
        return Ollama.isEnabled(defaults) ? providers + [builtInOllama()] : providers
    }

    /// True when the user stored a task on the built-in Ollama row.
    static func hasOllamaAssignment(from defaults: UserDefaults = .standard) -> Bool {
        LLMTask.allCases.contains { storedAssignment(for: $0, from: defaults)?.providerID == builtInOllamaID }
    }

    private static func storedAssignment(for task: LLMTask,
                                         from defaults: UserDefaults) -> LLMTaskAssignment? {
        defaults.data(forKey: assignmentKey(for: task))
            .flatMap { try? JSONDecoder().decode(LLMTaskAssignment.self, from: $0) }
    }

    /// Decodes the stored array. One bad row must not discard the others,
    /// which would orphan Keychain secrets, so fall back to a per-row pass.
    static func decodeProviders(from data: Data) -> [LLMProviderConfig] {
        let decoder = JSONDecoder()
        if let stored = try? decoder.decode([LLMProviderConfig].self, from: data) {
            return stored
        }
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else {
            return []
        }
        return rows.compactMap { row in
            guard let rowData = try? JSONSerialization.data(withJSONObject: row) else {
                return nil
            }
            return try? decoder.decode(LLMProviderConfig.self, from: rowData)
        }
    }

    static func save(_ providers: [LLMProviderConfig],
                     to defaults: UserDefaults = .standard) {
        let stored = providers.filter { $0.id != builtInOllamaID }
        if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: defaultsKey)
        }
    }

    struct HostedPreset {
        let label: String
        let kind: LLMProviderKind
        let baseURL: String
        /// Where the vendor hands out API keys (Settings → AI → API keys).
        let keyPage: String
        /// Shown if the provider's /models endpoint fails; saving a key
        /// must not fail just because listing did.
        let fallbackModels: [String]
    }

    /// The vendors with an API key row in Settings → AI, in display order.
    static let hostedVendors: [LLMOAuthVendor] = [.claude, .chatGPT, .gemini, .grok, .openRouter]

    static func hostedPreset(for vendor: LLMOAuthVendor) -> HostedPreset {
        switch vendor {
        case .claude:
            return HostedPreset(
                label: "Anthropic", kind: .anthropic,
                baseURL: "https://api.anthropic.com",
                keyPage: "https://console.anthropic.com/settings/keys",
                fallbackModels: ["claude-opus-5", "claude-sonnet-5", "claude-haiku-4-5"])
        case .chatGPT:
            return HostedPreset(
                label: "OpenAI", kind: .openAICompatible,
                baseURL: "https://api.openai.com/v1",
                keyPage: "https://platform.openai.com/api-keys",
                fallbackModels: [
                    "gpt-6.1-sol", "gpt-6-sol", "gpt-6-luna",
                    "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna",
                    "gpt-5.5", "gpt-5.4", "gpt-5.4-mini", "gpt-5.3-codex-spark",
                    "gpt-5", "gpt-5-mini",
                ])
        case .grok:
            return HostedPreset(
                label: "xAI", kind: .openAICompatible,
                baseURL: "https://api.x.ai/v1",
                keyPage: "https://console.x.ai",
                fallbackModels: [
                    "grok-4.6",
                    "grok-4.1-fast",
                ])
        case .gemini:
            return HostedPreset(
                label: "Google Gemini", kind: .openAICompatible,
                baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
                keyPage: "https://aistudio.google.com/apikey",
                fallbackModels: [
                    "gemini-3.7-flash",
                    "gemini-3.6-flash",
                    "gemini-3.5-flash",
                    "gemini-3.5-flash-lite",
                    "gemini-3.1-pro",
                    "gemini-3.1-pro-preview",
                    "gemini-3.1-flash-lite",
                ])
        case .openRouter:
            return HostedPreset(
                label: "OpenRouter", kind: .openAICompatible,
                baseURL: "https://openrouter.ai/api/v1",
                keyPage: "https://openrouter.ai/settings/keys",
                fallbackModels: [
                    "anthropic/claude-opus-5",
                    "anthropic/claude-sonnet-5",
                    "openai/gpt-5",
                    "google/gemini-3.7-flash",
                    "x-ai/grok-4.6",
                ])
        }
    }

    /// The stored provider row for one hosted vendor: a row on the vendor's
    /// shipped host, whatever its auth mode. A row left without a key by
    /// `retireRemovedSignIns` comes first, so the key pasted for the vendor
    /// reaches the tasks assigned to it.
    static func hostedProvider(for vendor: LLMOAuthVendor,
                               in providers: [LLMProviderConfig],
                               defaults: UserDefaults = .standard) -> LLMProviderConfig? {
        let rows = providers.filter { shippedVendor(of: $0) == vendor }
        return rows.first { signInRemovedNotice(for: $0.id, from: defaults) != nil } ?? rows.first
    }

    /// Add provider: the stored row of the vendor shipped at `kind` and
    /// `baseURL`, whose key "API keys" manages. One row per vendor, so Add
    /// opens that row instead of adding a second; nil for a custom endpoint.
    static func existingVendorRow(kind: LLMProviderKind, baseURL: String,
                                  in providers: [LLMProviderConfig]) -> LLMProviderConfig? {
        let probe = LLMProviderConfig(id: UUID(), kind: kind, label: "", baseURL: baseURL,
                                      defaultModel: "", authMode: .apiKey)
        return shippedVendor(of: probe).flatMap { hostedProvider(for: $0, in: providers) }
    }

    /// The vendor whose shipped origin (scheme, host, port) and kind this row
    /// has, else nil: a row moved to a custom host is not that vendor's, so
    /// a key typed for the vendor never goes there.
    static func shippedVendor(of row: LLMProviderConfig) -> LLMOAuthVendor? {
        guard let vendor = AskAIModelMenu.hostedVendor(of: row) else { return nil }
        let preset = hostedPreset(for: vendor)
        guard row.kind == preset.kind,
              let origin = LLMRemotePolicy.origin(of: row.baseURL),
              origin == LLMRemotePolicy.origin(of: preset.baseURL) else { return nil }
        return vendor
    }

    /// The row `Settings → AI → API keys` saves for `vendor`: the existing
    /// row turned to API-key mode (id, label, models and pins kept, so task
    /// assignments still point at it), or a new row on the shipped host.
    static func hostedKeyRow(for vendor: LLMOAuthVendor, existing: LLMProviderConfig?,
                             fetched: [String], newID: UUID = UUID()) -> LLMProviderConfig {
        let preset = hostedPreset(for: vendor)
        var row = existing ?? LLMProviderConfig(
            id: newID, kind: preset.kind, label: preset.label, baseURL: preset.baseURL,
            defaultModel: preset.fallbackModels[0], authMode: .apiKey)
        row.authMode = .apiKey
        var models = Set(row.models ?? [])
        models.formUnion(fetched)
        models.formUnion(preset.fallbackModels)
        row.models = models.sorted()
        row.defaultModel = AskAIModelMenu.preferredDefault(for: row)
        return row
    }

    // MARK: - Removed subscription sign-ins (DEC-162)

    static func signInRemovedKey(for id: UUID) -> String { "llm.signInRemoved.\(id.uuidString)" }

    /// The line shown on a provider whose subscription sign-in was removed,
    /// until an API key is saved for it.
    static func signInRemovedNotice(for id: UUID,
                                    from defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: signInRemovedKey(for: id)).map {
            "Sign-in with \($0) subscription is no longer supported: paste an API key."
        }
    }

    static func clearSignInRemovedNotice(for id: UUID, from defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: signInRemovedKey(for: id))
    }

    /// Run once per launch, before any model call. A row signed in with
    /// Claude, ChatGPT or Grok (borrowed CLI client ids) loses its tokens:
    /// `deleteSecret` removes the Keychain item, the sign-in origin record
    /// goes, and the row becomes API-key mode with no key. Its id stays, so
    /// task assignments keep pointing at it, and it shows the notice until a
    /// key is saved. OpenRouter sign-ins are a documented flow and stay.
    /// `deleteSecret` returns false when the item may still be there (a
    /// locked Keychain): that row is left for the next launch to retry.
    static func retireRemovedSignIns(defaults: UserDefaults = .standard,
                                     deleteSecret: (String) -> Bool) {
        var list = load(from: defaults)
        var changed = false
        for index in list.indices {
            guard case .oauth(let vendor) = list[index].authMode, vendor != .openRouter else {
                continue
            }
            let id = list[index].id
            guard deleteSecret(oauthKeychainKey(for: id)) else { continue }
            setCredentialOrigin(nil, for: id, .signIn, to: defaults)
            defaults.set(signInName(vendor), forKey: signInRemovedKey(for: id))
            list[index].authMode = .apiKey
            changed = true
        }
        if changed { save(list, to: defaults) }
    }

    private static func signInName(_ vendor: LLMOAuthVendor) -> String {
        switch vendor {
        case .claude: return "Claude"
        case .chatGPT: return "ChatGPT"
        case .grok: return "Grok"
        case .gemini: return "Google Gemini"
        case .openRouter: return "OpenRouter"
        }
    }

    /// Rows of the shipped vendors that can answer: on the vendor's own
    /// origin (never a custom endpoint), and not left without a key by
    /// `retireRemovedSignIns`. Synchronous, no Keychain read: a row is only
    /// ever saved with its key or sign-in.
    static func connectedHostedProviders(from defaults: UserDefaults = .standard)
        -> [LLMProviderConfig] {
        load(from: defaults).filter {
            shippedVendor(of: $0) != nil
                && defaults.string(forKey: signInRemovedKey(for: $0.id)) == nil
        }
    }

    static func keychainKey(for id: UUID) -> String { "llm.key.\(id.uuidString)" }
    static func oauthKeychainKey(for id: UUID) -> String { "llm.oauth.\(id.uuidString)" }
    static func hostConsentKey(for id: UUID) -> String { "llm.hostConsent.\(id.uuidString)" }

    static func consentedHost(for id: UUID,
                              from defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: hostConsentKey(for: id))
    }

    static func setConsentedHost(_ host: String?, for id: UUID,
                                 to defaults: UserDefaults = .standard) {
        let key = hostConsentKey(for: id)
        if let host, !host.isEmpty {
            defaults.set(host.lowercased(), forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    /// The full origin (`scheme://host:port`) a stored consent record
    /// authorises, or nil.
    ///
    /// Older versions stored the bare host. Such a record says nothing about
    /// scheme or port, so it migrates to exactly one origin: the one of the
    /// provider row saved under the same id, and only when that row's host is
    /// the recorded host. It never follows an edited, unsaved Base URL, and
    /// never a row whose host has since changed (F-06).
    static func consentedOrigin(for id: UUID,
                                from defaults: UserDefaults = .standard) -> String? {
        guard let stored = consentedHost(for: id, from: defaults), !stored.isEmpty else {
            return nil
        }
        if stored.contains("://") { return stored }
        guard let row = load(from: defaults).first(where: { $0.id == id }),
              LLMRemotePolicy.host(of: row.baseURL) == stored else { return nil }
        return LLMRemotePolicy.origin(of: row.baseURL)
    }

    /// Preset hosts do not need consent. A custom host must match the
    /// consented origin exactly: changing scheme, host or port needs a new
    /// confirm, also for a legacy host-only record (see `consentedOrigin`).
    static func hasHostConsent(for config: LLMProviderConfig,
                               from defaults: UserDefaults = .standard) -> Bool {
        guard LLMRemotePolicy.sendsMailOffDevice(config) else { return true }
        guard let origin = LLMRemotePolicy.origin(of: config.baseURL),
              let host = LLMRemotePolicy.host(of: config.baseURL) else { return false }
        if LLMRemotePolicy.isKnownHost(host) { return true }
        return consentedOrigin(for: config.id, from: defaults) == origin
    }

    /// What the provider sheet persists on Save: the origin the user
    /// confirmed, but only if it is still the origin being saved. `confirmed`
    /// is the origin the consent toggle was turned on for; `saving` is the
    /// custom origin of the Base URL at save time (nil for a preset or
    /// loopback host). Anything else clears the record.
    static func consentToSave(confirmed: String?, saving: String?) -> String? {
        guard let saving, confirmed == saving else { return nil }
        return saving
    }

    // MARK: - Credential origin (F-12)

    /// Which of the provider's two secrets a record is about: the API key
    /// (`llm.key.<id>`) or the sign-in tokens (`llm.oauth.<id>`). Each has
    /// its own origin record, so signing in for a new origin never
    /// authorises an old key there, nor the other way round.
    enum Credential: String, CaseIterable, Sendable {
        case apiKey = "keyOrigin"
        case signIn = "oauthOrigin"

        init(_ mode: LLMAuthMode) {
            switch mode {
            case .apiKey: self = .apiKey
            case .oauth: self = .signIn
            }
        }
    }

    static func credentialOriginKey(for id: UUID, _ credential: Credential) -> String {
        "llm.\(credential.rawValue).\(id.uuidString)"
    }

    /// Records the origin a key or sign-in was given for. Called on Save,
    /// after the credential itself is written; nil clears the record.
    static func setCredentialOrigin(_ origin: String?, for id: UUID, _ credential: Credential,
                                    to defaults: UserDefaults = .standard) {
        let key = credentialOriginKey(for: id, credential)
        if let origin, !origin.isEmpty {
            defaults.set(origin.lowercased(), forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    static func clearCredentialOrigins(for id: UUID, from defaults: UserDefaults = .standard) {
        for credential in Credential.allCases {
            setCredentialOrigin(nil, for: id, credential, to: defaults)
        }
    }

    /// Before a provider row is saved with a new Base URL: binds each secret
    /// that has no record yet to the origin of the row it was saved with, so
    /// the row's new URL cannot later authorise it by fallback.
    static func pinCredentialOrigins(for id: UUID, from defaults: UserDefaults = .standard) {
        guard let row = load(from: defaults).first(where: { $0.id == id }),
              let origin = LLMRemotePolicy.origin(of: row.baseURL) else { return }
        for credential in Credential.allCases
        where defaults.string(forKey: credentialOriginKey(for: id, credential)) == nil {
            setCredentialOrigin(origin, for: id, credential, to: defaults)
        }
    }

    /// The origin one of this provider's saved secrets may be sent to: the
    /// one recorded when it was saved or, for a secret saved before records
    /// existed, the origin of the provider row it was saved with.
    static func authorizedCredentialOrigin(for id: UUID, _ credential: Credential,
                                           from defaults: UserDefaults = .standard) -> String? {
        if let recorded = defaults.string(forKey: credentialOriginKey(for: id, credential)),
           !recorded.isEmpty {
            return recorded
        }
        guard let row = load(from: defaults).first(where: { $0.id == id }) else { return nil }
        return LLMRemotePolicy.origin(of: row.baseURL)
    }

    /// True when a request for `config` may carry the secret its auth mode
    /// uses: its Base URL has exactly that secret's authorised origin.
    static func credentialMayBeSent(for config: LLMProviderConfig,
                                    from defaults: UserDefaults = .standard) -> Bool {
        guard let origin = LLMRemotePolicy.origin(of: config.baseURL) else { return false }
        return authorizedCredentialOrigin(for: config.id, Credential(config.authMode),
                                          from: defaults) == origin
    }

    static func assignmentKey(for task: LLMTask) -> String { "llm.task.\(task.rawValue)" }

    static func assignment(for task: LLMTask,
                           from defaults: UserDefaults = .standard) -> LLMTaskAssignment {
        let stored: LLMTaskAssignment
        if let decoded = storedAssignment(for: task, from: defaults),
           decoded.providerID != builtInOllamaID || Ollama.isEnabled(defaults) {
            stored = decoded
        } else if task == .handle {
            // Handle with AI rides on the Ask AI model until the user
            // picks its own in Settings.
            return assignment(for: .askAI, from: defaults)
        } else if task == .suggest {
            return defaultSuggestAssignment(from: defaults)
        } else {
            return defaultAssignment(for: task, from: defaults)
        }
        let resolved = resolvedAssignment(stored, from: defaults)
        if resolved != stored {
            setAssignment(resolved, for: task, to: defaults)
        }
        return resolved
    }

    /// A task the user never assigned (or assigned to Ollama while Ollama is
    /// off) runs on the first connected hosted provider, triage on its
    /// fastest model (one call per message); Ollama only when it is on and
    /// no hosted provider is connected (DEC-162, DEC-167). With neither,
    /// the Ollama row is named but `load` does not list it, so the task
    /// resolves to no provider and asks for one.
    static func defaultAssignment(for task: LLMTask,
                                  from defaults: UserDefaults = .standard) -> LLMTaskAssignment {
        guard let hosted = connectedHostedProviders(from: defaults).first else {
            return LLMTaskAssignment(providerID: builtInOllamaID, model: Ollama.model)
        }
        let model = AskAIModelMenu.preferredDefault(for: hosted)
        guard task == .triage else { return LLMTaskAssignment(providerID: hosted.id, model: model) }
        let available = AskAIModelMenu.models(for: hosted, floor: nil).models
        return LLMTaskAssignment(
            providerID: hosted.id,
            model: LLMFastModel.fastVariant(of: model, available: available) ?? model)
    }

    /// After a provider is removed: tasks stored on it go back to the
    /// default, so they move to another connected hosted provider, else
    /// Ollama when it is on.
    static func dropAssignments(to providerID: UUID, from defaults: UserDefaults = .standard) {
        for task in LLMTask.allCases {
            guard let data = defaults.data(forKey: assignmentKey(for: task)),
                  let stored = try? JSONDecoder().decode(LLMTaskAssignment.self, from: data),
                  stored.providerID == providerID else { continue }
            defaults.removeObject(forKey: assignmentKey(for: task))
        }
    }

    /// Writing suggestions ride on the drafts provider until the user picks
    /// their own model, but on its smallest, fastest model: each pause costs
    /// a request. Ollama keeps the drafts model (local, nothing to save).
    static func defaultSuggestAssignment(from defaults: UserDefaults = .standard) -> LLMTaskAssignment {
        let drafts = assignment(for: .drafts, from: defaults)
        guard let provider = load(from: defaults).first(where: { $0.id == drafts.providerID }),
              provider.kind != .ollama else { return drafts }
        let available = AskAIModelMenu.models(for: provider, floor: nil).models
        let fast = LLMFastModel.fastVariant(of: drafts.model, available: available)
        return LLMTaskAssignment(providerID: drafts.providerID, model: fast ?? drafts.model)
    }

    /// Replaces a stored model that browse no longer offers with the
    /// vendor's current default, so Settings and the task runner agree.
    static func resolvedAssignment(_ stored: LLMTaskAssignment,
                                   from defaults: UserDefaults = .standard) -> LLMTaskAssignment {
        let providers = load(from: defaults)
        guard let provider = providers.first(where: { $0.id == stored.providerID }),
              provider.kind != .ollama else { return stored }
        if AskAIModelMenu.isBrowseWorthy(stored.model) { return stored }
        let model = AskAIModelMenu.preferredDefault(for: provider)
        guard !model.isEmpty, model != stored.model else { return stored }
        return LLMTaskAssignment(providerID: stored.providerID, model: model)
    }

    static func setAssignment(_ assignment: LLMTaskAssignment, for task: LLMTask,
                              to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(assignment) {
            defaults.set(data, forKey: assignmentKey(for: task))
        }
    }
}
