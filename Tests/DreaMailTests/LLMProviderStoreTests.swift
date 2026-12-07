import XCTest

final class LLMProviderStoreTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "LLMProviderStoreTests")!
        defaults.removePersistentDomain(forName: "LLMProviderStoreTests")
    }

    func testLoadWithNothingStoredReturnsBuiltInOllamaRowWhileOllamaIsOn() {
        // Switch not decided yet, no task on Ollama: no row.
        XCTAssertTrue(LLMProviderStore.load(from: defaults).isEmpty)
        Ollama.setEnabled(true, defaults)
        let providers = LLMProviderStore.load(from: defaults)
        XCTAssertEqual(providers.count, 1)
        XCTAssertEqual(providers[0].kind, .ollama)
        XCTAssertEqual(providers[0].id, LLMProviderStore.builtInOllamaID)
    }

    func testSaveThenLoadRoundTripsAndKeepsOllamaRow() {
        let grok = LLMProviderConfig(
            id: UUID(), kind: .openAICompatible, label: "Grok",
            baseURL: "https://api.x.ai/v1", defaultModel: "grok-4-0709",
            authMode: .apiKey)
        Ollama.setEnabled(true, defaults)
        LLMProviderStore.save([grok], to: defaults)
        let loaded = LLMProviderStore.load(from: defaults)
        XCTAssertTrue(loaded.contains(grok))
        XCTAssertTrue(loaded.contains { $0.kind == .ollama })
    }

    func testLoadKeepsValidRowsWhenOneStoredRowIsGarbage() {
        let good = LLMProviderConfig(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            kind: .openAICompatible, label: "Grok",
            baseURL: "https://api.x.ai/v1", defaultModel: "grok-4-0709",
            authMode: .apiKey)
        let goodJSON = String(data: try! JSONEncoder().encode(good), encoding: .utf8)!
        let json = "[\(goodJSON),{\"id\":\"66666666-7777-8888-9999-AAAAAAAAAAAA\"}]"
        defaults.set(Data(json.utf8), forKey: LLMProviderStore.defaultsKey)
        Ollama.setEnabled(true, defaults)

        let loaded = LLMProviderStore.load(from: defaults)
        XCTAssertEqual(loaded.count, 2)
        XCTAssertTrue(loaded.contains(good))
        XCTAssertTrue(loaded.contains { $0.id == LLMProviderStore.builtInOllamaID })
    }

    func testKeychainKeyNamesDeriveFromID() {
        let id = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        XCTAssertEqual(LLMProviderStore.keychainKey(for: id),
                       "llm.key.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
        XCTAssertEqual(LLMProviderStore.oauthKeychainKey(for: id),
                       "llm.oauth.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
        XCTAssertEqual(LLMProviderStore.hostConsentKey(for: id),
                       "llm.hostConsent.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
    }

    func testHostConsentMatchesExactHostAndFailsClosedOnChange() {
        let id = UUID()
        let custom = LLMProviderConfig(
            id: id, kind: .openAICompatible, label: "Proxy",
            baseURL: "https://llm.evil.example/v1", defaultModel: "x",
            authMode: .apiKey)
        XCTAssertFalse(LLMProviderStore.hasHostConsent(for: custom, from: defaults))
        // A legacy host-only record covers the origin of the row saved with
        // it, and nothing else (F-06; see LLMConsentOriginTests).
        LLMProviderStore.save([custom], to: defaults)
        LLMProviderStore.setConsentedHost("llm.evil.example", for: id, to: defaults)
        XCTAssertTrue(LLMProviderStore.hasHostConsent(for: custom, from: defaults))
        var moved = custom
        moved.baseURL = "https://other.evil.example/v1"
        XCTAssertFalse(LLMProviderStore.hasHostConsent(for: moved, from: defaults))
        let grok = LLMProviderConfig(
            id: UUID(), kind: .openAICompatible, label: "Grok",
            baseURL: "https://api.x.ai/v1", defaultModel: "grok-4.6",
            authMode: .apiKey)
        XCTAssertTrue(LLMProviderStore.hasHostConsent(for: grok, from: defaults))
        let broken = LLMProviderConfig(
            id: UUID(), kind: .openAICompatible, label: "Bad",
            baseURL: "not a url", defaultModel: "x", authMode: .apiKey)
        XCTAssertFalse(LLMProviderStore.hasHostConsent(for: broken, from: defaults))
    }

    func testHostConsentMatchesOriginIncludingPort() {
        let id = UUID()
        let custom = LLMProviderConfig(
            id: id, kind: .openAICompatible, label: "Proxy",
            baseURL: "https://llm.evil.example/v1", defaultModel: "x",
            authMode: .apiKey)
        LLMProviderStore.setConsentedHost(
            LLMRemotePolicy.origin(of: custom.baseURL), for: id, to: defaults)
        XCTAssertTrue(LLMProviderStore.hasHostConsent(for: custom, from: defaults))
        var moved = custom
        moved.baseURL = "https://llm.evil.example:8443/v1"
        XCTAssertFalse(LLMProviderStore.hasHostConsent(for: moved, from: defaults))
        moved.baseURL = "http://llm.evil.example/v1"
        XCTAssertFalse(LLMProviderStore.hasHostConsent(for: moved, from: defaults))
    }

    func testTaskAssignmentDefaultsToBuiltInOllamaAndRoundTrips() {
        let unset = LLMProviderStore.assignment(for: .drafts, from: defaults)
        XCTAssertEqual(unset.providerID, LLMProviderStore.builtInOllamaID)
        let custom = LLMTaskAssignment(providerID: UUID(), model: "claude-sonnet-5")
        LLMProviderStore.setAssignment(custom, for: .drafts, to: defaults)
        XCTAssertEqual(LLMProviderStore.assignment(for: .drafts, from: defaults), custom)
    }

    func testHandleTaskFallsBackToAskAIAssignmentUntilSet() {
        let askAI = LLMTaskAssignment(providerID: UUID(), model: "claude-opus-5")
        LLMProviderStore.setAssignment(askAI, for: .askAI, to: defaults)
        XCTAssertEqual(LLMProviderStore.assignment(for: .handle, from: defaults), askAI)
        let own = LLMTaskAssignment(providerID: UUID(), model: "claude-sonnet-5")
        LLMProviderStore.setAssignment(own, for: .handle, to: defaults)
        XCTAssertEqual(LLMProviderStore.assignment(for: .handle, from: defaults), own)
    }

    func testStaleAssignmentMigratesToPreferredDefault() {
        let grok = LLMProviderConfig(
            id: UUID(), kind: .openAICompatible, label: "Grok",
            baseURL: "https://api.x.ai/v1", defaultModel: "grok-4.2",
            authMode: .oauth(.grok), models: ["grok-4.2", "grok-4.1-fast", "grok-4"])
        LLMProviderStore.save([grok], to: defaults)
        LLMProviderStore.setAssignment(
            LLMTaskAssignment(providerID: grok.id, model: "grok-4.2"),
            for: .drafts, to: defaults)
        let resolved = LLMProviderStore.assignment(for: .drafts, from: defaults)
        XCTAssertEqual(resolved.providerID, grok.id)
        XCTAssertEqual(resolved.model, "grok-4.6")
        XCTAssertEqual(LLMProviderStore.assignment(for: .drafts, from: defaults).model,
                       "grok-4.6")
    }

    func testHostedPresetAndLookup() {
        let preset = LLMProviderStore.hostedPreset(for: .grok)
        XCTAssertEqual(preset.kind, .openAICompatible)
        XCTAssertEqual(preset.baseURL, "https://api.x.ai/v1")
        XCTAssertEqual(preset.fallbackModels.first, "grok-4.6")
        XCTAssertTrue(preset.fallbackModels.contains("grok-4.1-fast"))
        XCTAssertFalse(preset.fallbackModels.contains("grok-4.2"))

        let geminiPreset = LLMProviderStore.hostedPreset(for: .gemini)
        XCTAssertEqual(geminiPreset.kind, .openAICompatible)
        XCTAssertEqual(geminiPreset.baseURL, "https://generativelanguage.googleapis.com/v1beta/openai")
        XCTAssertEqual(geminiPreset.fallbackModels.first, "gemini-3.7-flash")
        XCTAssertTrue(geminiPreset.fallbackModels.contains("gemini-3.5-flash"))
        XCTAssertFalse(geminiPreset.fallbackModels.contains { $0.hasPrefix("gemini-1.") || $0.hasPrefix("gemini-2.") })

        let connected = LLMProviderConfig(
            id: UUID(), kind: .anthropic, label: "Claude",
            baseURL: "https://api.anthropic.com", defaultModel: "claude-opus-5",
            authMode: .oauth(.claude), models: ["claude-opus-5"])
        XCTAssertEqual(
            LLMProviderStore.hostedProvider(for: .claude, in: [connected])?.id,
            connected.id)
        XCTAssertNil(LLMProviderStore.hostedProvider(for: .grok, in: [connected]))
        XCTAssertNil(LLMProviderStore.hostedProvider(for: .gemini, in: [connected]))

        let openRouterPreset = LLMProviderStore.hostedPreset(for: .openRouter)
        XCTAssertEqual(openRouterPreset.kind, .openAICompatible)
        XCTAssertEqual(openRouterPreset.baseURL, "https://openrouter.ai/api/v1")
        XCTAssertEqual(openRouterPreset.label, "OpenRouter")
        let chatPreset = LLMProviderStore.hostedPreset(for: .chatGPT)
        XCTAssertEqual(Array(chatPreset.fallbackModels.prefix(3)),
                       ["gpt-6.1-sol", "gpt-6-sol", "gpt-6-luna"])
        XCTAssertTrue(chatPreset.fallbackModels.contains("gpt-5.6-sol"))
        XCTAssertTrue(openRouterPreset.fallbackModels.contains("openai/gpt-5"))
        XCTAssertFalse(openRouterPreset.fallbackModels.contains("openai/gpt-4o"))
        XCTAssertFalse(LLMProviderStore.hostedPreset(for: .claude)
            .fallbackModels.contains("claude-3-5-haiku"))
        let openRouter = LLMProviderConfig(
            id: UUID(), kind: .openAICompatible, label: "OpenRouter",
            baseURL: "https://openrouter.ai/api/v1", defaultModel: "openai/gpt-4o",
            authMode: .oauth(.openRouter))
        XCTAssertEqual(
            LLMProviderStore.hostedProvider(for: .openRouter, in: [openRouter])?.id,
            openRouter.id)
        XCTAssertNil(LLMProviderStore.hostedProvider(for: .openRouter, in: [connected]))
    }

    func testAddProviderFindsTheVendorRowItWouldDuplicate() {
        let anthropic = LLMProviderConfig(
            id: UUID(), kind: .anthropic, label: "Anthropic",
            baseURL: "https://api.anthropic.com", defaultModel: "claude-opus-5",
            authMode: .apiKey)
        let rows = [anthropic]
        XCTAssertEqual(LLMProviderStore.existingVendorRow(
            kind: .anthropic, baseURL: "https://api.anthropic.com", in: rows)?.id, anthropic.id)
        XCTAssertNil(LLMProviderStore.existingVendorRow(
            kind: .openAICompatible, baseURL: "https://api.openai.com/v1", in: rows))
        // A custom OpenAI-compatible endpoint is never a vendor row.
        XCTAssertNil(LLMProviderStore.existingVendorRow(
            kind: .openAICompatible, baseURL: "https://api.groq.com/openai/v1", in: rows))
    }

    func testProviderRowWithoutModelsFieldStillDecodes() throws {
        let json = """
        [{"id":"11111111-2222-3333-4444-555555555555","kind":"anthropic",        "label":"Claude","baseURL":"https://api.anthropic.com",        "defaultModel":"claude-opus-5","authMode":{"apiKey":{}}}]
        """
        let rows = LLMProviderStore.decodeProviders(from: Data(json.utf8))
        XCTAssertEqual(rows.count, 1)
        XCTAssertNil(rows[0].models)
    }

    // MARK: - DEC-162

    private func claudeSignIn() -> LLMProviderConfig {
        LLMProviderConfig(
            id: UUID(), kind: .anthropic, label: "Claude",
            baseURL: "https://api.anthropic.com", defaultModel: "claude-opus-5",
            authMode: .oauth(.claude), models: ["claude-opus-5", "claude-haiku-4-5"])
    }

    func testRemovedSignInsLoseTheirTokensAndKeepTheirTasks() {
        let claude = claudeSignIn()
        let openRouter = LLMProviderConfig(
            id: UUID(), kind: .openAICompatible, label: "OpenRouter",
            baseURL: "https://openrouter.ai/api/v1", defaultModel: "openai/gpt-5",
            authMode: .oauth(.openRouter))
        LLMProviderStore.save([claude, openRouter], to: defaults)
        LLMProviderStore.setCredentialOrigin("https://api.anthropic.com:443", for: claude.id,
                                             .signIn, to: defaults)
        let drafts = LLMTaskAssignment(providerID: claude.id, model: "claude-opus-5")
        LLMProviderStore.setAssignment(drafts, for: .drafts, to: defaults)

        var deleted: [String] = []
        LLMProviderStore.retireRemovedSignIns(defaults: defaults) { deleted.append($0); return true }

        XCTAssertEqual(deleted, [LLMProviderStore.oauthKeychainKey(for: claude.id)])
        let rows = LLMProviderStore.load(from: defaults)
        XCTAssertEqual(rows.first { $0.id == claude.id }?.authMode, .apiKey)
        XCTAssertEqual(rows.first { $0.id == openRouter.id }?.authMode, .oauth(.openRouter))
        XCTAssertNil(defaults.string(forKey: LLMProviderStore.credentialOriginKey(
            for: claude.id, .signIn)))
        XCTAssertEqual(LLMProviderStore.assignment(for: .drafts, from: defaults), drafts)
        XCTAssertEqual(LLMProviderStore.signInRemovedNotice(for: claude.id, from: defaults),
                       "Sign-in with Claude subscription is no longer supported: paste an API key.")
        XCTAssertNil(LLMProviderStore.signInRemovedNotice(for: openRouter.id, from: defaults))
        // A row left without a key is not a connected provider.
        XCTAssertEqual(LLMProviderStore.connectedHostedProviders(from: defaults).map(\.id),
                       [openRouter.id])

        // Once is enough: a second launch deletes nothing.
        deleted = []
        LLMProviderStore.retireRemovedSignIns(defaults: defaults) { deleted.append($0); return true }
        XCTAssertEqual(deleted, [])
    }

    func testALockedKeychainLeavesTheRowForTheNextLaunch() {
        let claude = claudeSignIn()
        LLMProviderStore.save([claude], to: defaults)
        LLMProviderStore.retireRemovedSignIns(defaults: defaults) { _ in false }
        XCTAssertEqual(LLMProviderStore.load(from: defaults).first?.authMode, .oauth(.claude))
        XCTAssertNil(LLMProviderStore.signInRemovedNotice(for: claude.id, from: defaults))
        LLMProviderStore.retireRemovedSignIns(defaults: defaults) { _ in true }
        XCTAssertEqual(LLMProviderStore.load(from: defaults).first?.authMode, .apiKey)
    }

    // MARK: - "Use Ollama" (DEC-167)

    private func xaiKeyRow() -> LLMProviderConfig {
        LLMProviderConfig(id: UUID(), kind: .openAICompatible, label: "xAI",
                          baseURL: "https://api.x.ai/v1", defaultModel: "grok-4.6",
                          authMode: .apiKey, models: ["grok-4.6"])
    }

    func testOllamaOffHidesTheRowAndMovesItsTasksToTheHostedProvider() {
        let xai = xaiKeyRow()
        LLMProviderStore.save([xai], to: defaults)
        let local = LLMTaskAssignment(providerID: LLMProviderStore.builtInOllamaID, model: "llama3.2")
        LLMProviderStore.setAssignment(local, for: .drafts, to: defaults)
        // Undecided: the stored Ollama task keeps Ollama on.
        XCTAssertTrue(Ollama.isEnabled(defaults))
        XCTAssertEqual(LLMProviderStore.assignment(for: .drafts, from: defaults), local)

        Ollama.setEnabled(false, defaults)
        XCTAssertEqual(LLMProviderStore.load(from: defaults).map(\.id), [xai.id])
        XCTAssertEqual(LLMProviderStore.assignment(for: .drafts, from: defaults).providerID, xai.id)
        // The stored choice is kept: on again, the task is back on Ollama.
        Ollama.setEnabled(true, defaults)
        XCTAssertEqual(LLMProviderStore.assignment(for: .drafts, from: defaults), local)
    }

    func testOllamaOffWithoutAHostedProviderNamesNoListedProvider() {
        Ollama.setEnabled(false, defaults)
        let assignment = LLMProviderStore.assignment(for: .triage, from: defaults)
        XCTAssertFalse(LLMProviderStore.load(from: defaults).contains { $0.id == assignment.providerID })
    }

    func testFirstCheckDecidesTheSwitchOnce() async {
        struct Refused: Error {}
        await Ollama.decideEnabledIfNeeded(defaults) { throw LLMClientError.aiDisabled }
        XCTAssertNil(defaults.object(forKey: Ollama.enabledKey), "AI off: nothing sent, nothing decided")
        await Ollama.decideEnabledIfNeeded(defaults) { throw Refused() }
        XCTAssertEqual(defaults.object(forKey: Ollama.enabledKey) as? Bool, false)
        // Decided: a later answer does not change it.
        await Ollama.decideEnabledIfNeeded(defaults) {}
        XCTAssertFalse(Ollama.isEnabled(defaults))

        defaults.removeObject(forKey: Ollama.enabledKey)
        await Ollama.decideEnabledIfNeeded(defaults) {}
        XCTAssertTrue(Ollama.isEnabled(defaults))

        // A task already on Ollama turns it on without asking Ollama.
        defaults.removeObject(forKey: Ollama.enabledKey)
        LLMProviderStore.setAssignment(
            LLMTaskAssignment(providerID: LLMProviderStore.builtInOllamaID, model: "llama3.2"),
            for: .askAI, to: defaults)
        await Ollama.decideEnabledIfNeeded(defaults) { XCTFail("no probe"); throw Refused() }
        XCTAssertTrue(Ollama.isEnabled(defaults))
    }

    func testCustomHostsAreNeitherTheVendorRowNorTheDefault() {
        let proxy = LLMProviderConfig(
            id: UUID(), kind: .openAICompatible, label: "OpenRouter proxy",
            baseURL: "https://llm.example.com/v1", defaultModel: "x",
            authMode: .oauth(.openRouter))
        LLMProviderStore.save([proxy], to: defaults)
        XCTAssertNil(LLMProviderStore.hostedProvider(for: .openRouter, in: [proxy]))
        XCTAssertTrue(LLMProviderStore.connectedHostedProviders(from: defaults).isEmpty)
        XCTAssertEqual(LLMProviderStore.assignment(for: .triage, from: defaults).providerID,
                       LLMProviderStore.builtInOllamaID)
    }

    func testUnassignedTasksUseTheConnectedHostedProvider() {
        var claude = claudeSignIn()
        claude.authMode = .apiKey
        LLMProviderStore.save([claude], to: defaults)
        XCTAssertEqual(LLMProviderStore.assignment(for: .drafts, from: defaults),
                       LLMTaskAssignment(providerID: claude.id, model: "claude-opus-5"))
        XCTAssertEqual(LLMProviderStore.assignment(for: .askAI, from: defaults).providerID,
                       claude.id)
        // Triage and writing suggestions: the fastest model of that provider.
        XCTAssertEqual(LLMProviderStore.assignment(for: .triage, from: defaults),
                       LLMTaskAssignment(providerID: claude.id, model: "claude-haiku-4-5"))
        XCTAssertEqual(LLMProviderStore.assignment(for: .suggest, from: defaults),
                       LLMTaskAssignment(providerID: claude.id, model: "claude-haiku-4-5"))
        // A stored choice still wins.
        let local = LLMTaskAssignment(providerID: LLMProviderStore.builtInOllamaID, model: "llama3.2")
        LLMProviderStore.setAssignment(local, for: .triage, to: defaults)
        XCTAssertEqual(LLMProviderStore.assignment(for: .triage, from: defaults), local)
    }

    func testUnassignedTasksStayOnOllamaWithoutAConnectedProvider() {
        let claude = claudeSignIn()
        LLMProviderStore.save([claude], to: defaults)
        LLMProviderStore.retireRemovedSignIns(defaults: defaults) { _ in true }
        XCTAssertEqual(LLMProviderStore.assignment(for: .triage, from: defaults).providerID,
                       LLMProviderStore.builtInOllamaID)
    }

    func testRemovingAProviderMovesItsTasksToAnotherConnectedOne() {
        var claude = claudeSignIn()
        claude.authMode = .apiKey
        let xai = LLMProviderConfig(
            id: UUID(), kind: .openAICompatible, label: "xAI",
            baseURL: "https://api.x.ai/v1", defaultModel: "grok-4.6", authMode: .apiKey,
            models: ["grok-4.6"])
        LLMProviderStore.save([claude, xai], to: defaults)
        LLMProviderStore.setAssignment(LLMTaskAssignment(providerID: claude.id, model: "claude-opus-5"),
                                       for: .drafts, to: defaults)
        let kept = LLMTaskAssignment(providerID: xai.id, model: "grok-4.6")
        LLMProviderStore.setAssignment(kept, for: .summaries, to: defaults)

        LLMProviderStore.save([xai], to: defaults)
        LLMProviderStore.dropAssignments(to: claude.id, from: defaults)

        XCTAssertEqual(LLMProviderStore.assignment(for: .drafts, from: defaults).providerID, xai.id)
        XCTAssertEqual(LLMProviderStore.assignment(for: .summaries, from: defaults), kept)
        LLMProviderStore.save([], to: defaults)
        LLMProviderStore.dropAssignments(to: xai.id, from: defaults)
        XCTAssertEqual(LLMProviderStore.assignment(for: .summaries, from: defaults).providerID,
                       LLMProviderStore.builtInOllamaID)
    }

    func testSavingAKeyKeepsTheRowAndTurnsItToAPIKeyMode() {
        let claude = claudeSignIn()
        let row = LLMProviderStore.hostedKeyRow(for: .claude, existing: claude,
                                                fetched: ["claude-sonnet-5"])
        XCTAssertEqual(row.id, claude.id)
        XCTAssertEqual(row.label, "Claude")
        XCTAssertEqual(row.authMode, .apiKey)
        XCTAssertTrue(row.models?.contains("claude-sonnet-5") ?? false)
        XCTAssertEqual(LLMProviderStore.hostedProvider(for: .claude, in: [claude])?.id, claude.id)
        // A keyed row and a retired sign-in on the same host: the key goes
        // to the retired row, whose tasks are failing.
        var keyed = claudeSignIn()
        keyed.authMode = .apiKey
        LLMProviderStore.save([keyed, claude], to: defaults)
        LLMProviderStore.retireRemovedSignIns(defaults: defaults) { _ in true }
        XCTAssertEqual(LLMProviderStore.hostedProvider(
            for: .claude, in: LLMProviderStore.load(from: defaults), defaults: defaults)?.id,
                       claude.id)
        LLMProviderStore.clearSignInRemovedNotice(for: claude.id, from: defaults)
        XCTAssertEqual(LLMProviderStore.hostedProvider(
            for: .claude, in: LLMProviderStore.load(from: defaults), defaults: defaults)?.id,
                       keyed.id)

        let id = UUID()
        let fresh = LLMProviderStore.hostedKeyRow(for: .chatGPT, existing: nil, fetched: [], newID: id)
        XCTAssertEqual(fresh.id, id)
        XCTAssertEqual(fresh.label, "OpenAI")
        XCTAssertEqual(fresh.baseURL, "https://api.openai.com/v1")
        XCTAssertEqual(fresh.authMode, .apiKey)
        XCTAssertFalse(fresh.defaultModel.isEmpty)
        for vendor in LLMProviderStore.hostedVendors {
            XCTAssertTrue(LLMProviderStore.hostedPreset(for: vendor).keyPage.hasPrefix("https://"))
        }
    }
}
