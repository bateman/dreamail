import AppKit
import Foundation

enum LLMClientError: LocalizedError {
    case missingCredential
    /// Status plus the provider's own error message, when the body had one.
    case http(Int, String? = nil)
    case keychainUnavailable
    case untrustedEndpoint(String)
    /// The build has the AI features switched off (`AIFeatures`).
    case aiDisabled
    /// The stored key or sign-in belongs to another origin than this request.
    case credentialNotAuthorized(String)

    var errorDescription: String? {
        switch self {
        case .missingCredential:
            return "No API key or sign-in for this provider. Add one in Settings → AI."
        case .http(let code, let detail):
            if let detail, !detail.isEmpty {
                if code == 0 { return detail }
                return "The model provider returned HTTP \(code): \(detail)"
            }
            return "The model provider returned HTTP \(code)."
        case .keychainUnavailable:
            return "Keychain is unavailable. Unlock your Mac and try again."
        case .untrustedEndpoint(let host):
            return "Mail would go to \(host). Open Settings → AI, edit this provider, and confirm that host."
        case .aiDisabled:
            return AIFeatures.disabledMessage
        case .credentialNotAuthorized(let origin):
            return "The saved key or sign-in for this provider was not given for \(origin). Enter the API key again, or sign in again, to use it there."
        }
    }
}

/// Pure retry policy for provider requests. Streaming retries are only safe
/// before the first event, so the client applies this around request setup and
/// status handling, never around the event pump itself.
enum LLMRetryPolicy {
    static let maxAttempts = 3

    static func shouldRetry(status: Int) -> Bool {
        [408, 409, 429, 500, 502, 503, 504, 529].contains(status)
    }

    static func shouldRetry(urlError: URLError) -> Bool {
        [.networkConnectionLost, .timedOut, .cannotConnectToHost].contains(urlError.code)
    }

    /// `attempt` is zero-based and names the delay after that failed attempt.
    /// Provider retry headers take precedence over the local exponential plan.
    static func delay(attempt: Int, retryAfter: String? = nil,
                      retryAfterMilliseconds: String? = nil,
                      randomUnit: Double) -> TimeInterval {
        if let milliseconds = retryAfterMilliseconds.flatMap(Double.init) {
            return min(30, max(0, milliseconds / 1_000))
        }
        if let seconds = retryAfter.flatMap(Double.init) {
            return min(30, max(0, seconds))
        }
        let base = min(30, 0.5 * pow(2, Double(max(0, attempt))))
        let jitter = min(1, max(0, randomUnit))
        return min(30, base * (0.5 + jitter * 0.5))
    }
}

/// What actually reaches the network for every AI request: provider chat
/// and model listing, provider sign-in and token refresh, and the Ollama
/// daemon. Production uses `live`; tests inject a recorder to prove which
/// requests were (not) made.
struct LLMTransport: Sendable {
    var data: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    var bytes: @Sendable (URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse)

    /// The network gate: with `enabled` false every call throws
    /// `LLMClientError.aiDisabled` before `base` sees the request.
    static func gated(enabled: Bool, _ base: LLMTransport) -> LLMTransport {
        LLMTransport(
            data: { request in
                guard enabled else { throw LLMClientError.aiDisabled }
                return try await base.data(request)
            },
            bytes: { request in
                guard enabled else { throw LLMClientError.aiDisabled }
                return try await base.bytes(request)
            })
    }

    /// `URLSession` with `LLMRedirectGuard`: a redirect is followed only on
    /// the request's own origin.
    static let session = LLMTransport(
        data: { try await LLMRedirectGuard.session.data(for: $0) },
        bytes: { try await LLMRedirectGuard.session.bytes(for: $0) })

    /// What the app uses: the redirect-guarded session behind the build's
    /// `AIFeatures` switch.
    static let live = gated(enabled: AIFeatures.isEnabled, session)
}

/// Refuses a redirect to another origin (scheme, host or port). URLSession
/// would otherwise follow a 307/308 and resend the body (mail text) and every
/// custom header, `x-api-key` and `Authorization` included, to wherever the
/// server points. The redirect response is returned unfollowed, so the
/// caller sees a non-2xx status.
final class LLMRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    static let session = URLSession(configuration: .default, delegate: LLMRedirectGuard(),
                                    delegateQueue: nil)

    static func allows(from original: URL?, to target: URL?) -> Bool {
        guard let original, let target,
              let from = LLMRemotePolicy.origin(of: original.absoluteString),
              let to = LLMRemotePolicy.origin(of: target.absoluteString) else { return false }
        return from == to
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        let original = task.originalRequest?.url ?? task.currentRequest?.url
        completionHandler(Self.allows(from: original, to: request.url) ? request : nil)
    }
}

/// One streaming client for every provider kind. Builds requests with the
/// pure wire codecs, streams SSE/NDJSON lines through the matching
/// StreamState, refreshes OAuth tokens on 401 (single retry).
///
/// Every request goes through `authorize` and the transport, and the
/// transport is only reached while `enabled` (the build's `AIFeatures`
/// switch): with the switch off nothing is built, no credential is read and
/// nothing is sent.
actor LLMClient {
    static let shared = LLMClient()

    /// Reads one Keychain item. Injected so tests can hold a "saved" key.
    typealias SecretReader = @Sendable (String) -> KeychainReadResult

    /// Fixture builds (demo, UI tests) never touch the Keychain.
    static let keychainSecrets: SecretReader = { key in
        guard OAuthConfig.usesKeychain(environment: ProcessInfo.processInfo.environment) else {
            return .notFound
        }
        return Keychain.read(key)
    }

    let enabled: Bool
    private let transport: LLMTransport
    private let secrets: SecretReader
    private let defaults: UserDefaults

    init(enabled: Bool = AIFeatures.isEnabled,
         transport: LLMTransport = .live,
         secrets: @escaping SecretReader = LLMClient.keychainSecrets,
         defaults: UserDefaults = .standard) {
        self.enabled = enabled
        self.transport = transport
        self.secrets = secrets
        self.defaults = defaults
    }

    /// `task` selects the stored thinking effort (every provider) and, for
    /// local models, the output cap. `toolChoiceNone` keeps `tools` on the
    /// wire (history may hold tool blocks) but asks for a plain answer.
    func stream(messages: [LLMMessage], tools: [LLMToolSpec],
                config: LLMProviderConfig, model: String,
                task: LLMTask, maxOutputTokens: Int? = nil,
                toolChoiceNone: Bool = false) -> AsyncThrowingStream<LLMEvent, Error> {
        AsyncThrowingStream { continuation in
            let streamTask = Task {
                do {
                    try await self.run(messages: messages, tools: tools, config: config,
                                       model: model, task: task,
                                       maxOutputTokens: maxOutputTokens,
                                       toolChoiceNone: toolChoiceNone) { event in
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in streamTask.cancel() }
        }
    }

    private func run(messages: [LLMMessage], tools: [LLMToolSpec],
                     config: LLMProviderConfig, model: String, task: LLMTask,
                     maxOutputTokens: Int?,
                     toolChoiceNone: Bool,
                     yield: @Sendable (LLMEvent) -> Void) async throws {
        guard enabled else { throw LLMClientError.aiDisabled }
        var attempt = 0
        while true {
            try Task.checkCancellation()
            let prepared = try await buildRequest(messages: messages, tools: tools,
                                                 config: config, model: model, task: task,
                                                 maxOutputTokens: maxOutputTokens,
                                                 toolChoiceNone: toolChoiceNone)
            let request = prepared.request
            let pair: (URLSession.AsyncBytes, URLResponse)
            do {
                pair = try await transport.bytes(request)
            } catch let error as URLError {
                guard attempt + 1 < LLMRetryPolicy.maxAttempts,
                      LLMRetryPolicy.shouldRetry(urlError: error) else { throw error }
                try await Self.waitBeforeRetry(attempt: attempt)
                attempt += 1
                continue
            }
            let bytes = pair.0
            let response = pair.1
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                if config.kind == .ollama, let failure = Ollama.chatFailure(status: status, model: model) {
                    throw failure
                }
                // The body names the rejected field ("thinking.type", "messages.3
                // .content"). Without it a 400 is undiagnosable from the UI.
                let detail = await Self.errorDetail(from: bytes)
                guard attempt + 1 < LLMRetryPolicy.maxAttempts,
                      LLMRetryPolicy.shouldRetry(status: status) else {
                    throw LLMClientError.http(status, detail)
                }
                let headers = Self.stringHeaders(from: response)
                try await Self.waitBeforeRetry(
                    attempt: attempt,
                    retryAfter: headers["retry-after"],
                    retryAfterMilliseconds: headers["retry-after-ms"])
                attempt += 1
                continue
            }

            // Once this pump starts, events may already have reached the UI.
            // A transport failure after that point is never replayed.
            switch config.kind {
            case .openAICompatible:
                if prepared.useResponses {
                    var state = OpenAIResponses.StreamState()
                    try await pump(bytes: bytes,
                                   consume: { state.consume(line: $0) },
                                   finalFlush: { state.abandon() },
                                   yield: yield)
                } else {
                    var state = OpenAIWire.StreamState()
                    try await pump(bytes: bytes,
                                   consume: { state.consume(line: $0) },
                                   finalFlush: { state.consume(line: "data: [DONE]") },
                                   yield: yield)
                }
            case .anthropic:
                var state = AnthropicWire.StreamState()
                try await pump(bytes: bytes,
                               consume: { state.consume(line: $0) },
                               finalFlush: { state.finalEvents() },
                               yield: yield)
            case .ollama:
                var state = OllamaChatWire.StreamState()
                try await pump(bytes: bytes,
                               consume: { state.consume(line: $0) },
                               finalFlush: { [.done(stopReason: "stop", usage: nil)] },
                               yield: yield)
            }
            return
        }
    }

    /// Reads a failed response's body (capped) and pulls out the provider's
    /// message. Never throws: the status is the error, the body is a bonus.
    private static func errorDetail(from bytes: URLSession.AsyncBytes) async -> String? {
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= LLMErrorBody.maxBytes { break }
            }
        } catch {}
        return LLMErrorBody.message(from: data)
    }

    /// Feeds every line of the response to `consume`, forwards the events, and
    /// guarantees exactly one `.done`: `finalFlush` runs when the body ends
    /// without a terminator, and any extra `.done` is dropped. Callers can
    /// therefore always wait for `.done` and never hang.
    private func pump(bytes: URLSession.AsyncBytes,
                      consume: (String) -> [LLMEvent],
                      finalFlush: () -> [LLMEvent],
                      yield: @Sendable (LLMEvent) -> Void) async throws {
        var deduper = LLMDoneDeduper()
        func emit(_ events: [LLMEvent]) throws {
            for event in deduper.accept(events) {
                if case .error(let message) = event {
                    throw LLMClientError.http(0, message)
                }
                yield(event)
            }
        }
        // Not `bytes.lines`: that also splits at U+2028/U+2029/U+0085, which
        // JSON allows raw inside a string. See `LLMLineSplitter`.
        var splitter = LLMLineSplitter()
        for try await byte in bytes {
            if let line = splitter.append(byte) { try emit(consume(line)) }
        }
        if let line = splitter.finish() { try emit(consume(line)) }
        if !deduper.sawDone { try emit(finalFlush()) }
        if !deduper.sawDone { try emit([.done(stopReason: "stop", usage: nil)]) }
    }

    private static func stringHeaders(from response: URLResponse) -> [String: String] {
        guard let response = response as? HTTPURLResponse else { return [:] }
        return response.allHeaderFields.reduce(into: [String: String]()) { result, pair in
            guard let key = pair.key as? String, let value = pair.value as? String else { return }
            result[key.lowercased()] = value
        }
    }

    private static func waitBeforeRetry(attempt: Int,
                                        retryAfter: String? = nil,
                                        retryAfterMilliseconds: String? = nil) async throws {
        try Task.checkCancellation()
        let unit = Double.random(in: 0...1)
        let seconds = LLMRetryPolicy.delay(
            attempt: attempt, retryAfter: retryAfter,
            retryAfterMilliseconds: retryAfterMilliseconds, randomUnit: unit)
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private struct PreparedRequest {
        let request: URLRequest
        /// True when this body is a Responses request. The parser must match it.
        let useResponses: Bool
    }

    private func buildRequest(messages: [LLMMessage], tools: [LLMToolSpec],
                              config: LLMProviderConfig, model: String,
                              task: LLMTask,
                              maxOutputTokens: Int?,
                              toolChoiceNone: Bool) async throws -> PreparedRequest {
        // Before anything else: the Ollama branch below may ask the daemon
        // about the model, which is a request of its own.
        try authorize(config: config)
        let thinking = Ollama.thinking(for: task)
        let hosted = config.kind == .ollama || LLMHostedThinking.supports(model)
            ? thinking : .modelDefault
        let useResponses = config.kind == .openAICompatible && OpenAIResponses.usesResponses(
            host: LLMRemotePolicy.host(of: config.baseURL),
            model: model, hasTools: !tools.isEmpty, thinking: hosted)
        let path = useResponses
            ? LLMEndpoint.responsesPath(base: config.baseURL)
            : LLMEndpoint.chatPath(kind: config.kind, base: config.baseURL)
        let body: Data
        switch config.kind {
        case .openAICompatible:
            if useResponses {
                body = try OpenAIResponses.requestBody(
                    model: model, messages: messages, tools: tools,
                    thinking: hosted, toolChoiceNone: toolChoiceNone)
            } else {
                let openRouter = LLMRemotePolicy.host(of: config.baseURL) == "openrouter.ai"
                body = try OpenAIWire.requestBody(model: model, messages: messages, tools: tools,
                                                  thinking: hosted, openRouter: openRouter,
                                                  toolChoiceNone: toolChoiceNone)
            }
        case .anthropic:
            let anthropicMaxTokens = LLMHostedThinking.anthropicMaxTokens(
                model: model, thinking: hosted)
            body = try AnthropicWire.requestBody(model: model, messages: messages,
                                                 tools: tools, maxTokens: anthropicMaxTokens,
                                                 thinking: hosted,
                                                 toolChoiceNone: toolChoiceNone)
        case .ollama:
            // A thinking *level* on a model without the capability fails the
            // request, so fall back to the model's own default there. `off` is
            // always safe and needs no check.
            var localThinking = thinking
            if case .level = localThinking, await !Ollama.supportsThinking(model: model) {
                localThinking = .modelDefault
            }
            body = try OllamaChatWire.requestBody(
                model: model, messages: messages, tools: tools,
                keepAliveSeconds: Ollama.keepAliveSeconds,
                contextTokens: Ollama.contextTokens,
                thinking: localThinking,
                maxOutputTokens: maxOutputTokens ?? Ollama.maxOutputTokens(for: task),
                toolChoiceNone: toolChoiceNone)
            await Ollama.LoadedModels.shared.note(model)
        }
        guard let url = URL(string: path) else { throw LLMClientError.http(0) }
        try validateEndpoint(url, kind: config.kind)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if useResponses {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        }
        request.httpBody = body
        try applyAuth(to: &request, config: config, model: model,
                      thinking: hosted, hasTools: !tools.isEmpty)
        return PreparedRequest(request: request, useResponses: useResponses)
    }

    /// The one check before any request to a provider: generation, model
    /// listing, and the connection check a model listing doubles as.
    ///
    /// - the build must have the AI features on;
    /// - a custom host needs consent for its full origin (scheme, host and
    ///   port); `sheetConsent` is the origin the user is confirming right now
    ///   in an unsaved provider sheet;
    /// - a saved key or sign-in goes only to the origin it was given for
    ///   (`LLMProviderStore.credentialMayBeSent`), so an edited Base URL
    ///   cannot carry it to a new host before the user enters it again (F-12).
    ///   `typedKey` is a key the user typed in the sheet for this Base URL:
    ///   it is not a saved credential, so it needs no record.
    ///
    /// Runs before any credential is read and before anything is sent.
    func authorize(config: LLMProviderConfig, sheetConsent: String? = nil,
                   typedKey: String? = nil) throws {
        guard enabled else { throw LLMClientError.aiDisabled }
        let origin = LLMRemotePolicy.origin(of: config.baseURL)
        let consented = LLMProviderStore.hasHostConsent(for: config, from: defaults)
            || (origin != nil && sheetConsent == origin)
        guard consented else {
            throw LLMClientError.untrustedEndpoint(
                LLMRemotePolicy.host(of: config.baseURL) ?? config.baseURL)
        }
        // Ollama is keyless: there is no credential to bind.
        let usesTypedKey = typedKey != nil && config.authMode == .apiKey
        if config.kind != .ollama, !usesTypedKey,
           !LLMProviderStore.credentialMayBeSent(for: config, from: defaults) {
            throw LLMClientError.credentialNotAuthorized(origin ?? config.baseURL)
        }
    }

    private func validateEndpoint(_ url: URL, kind: LLMProviderKind) throws {
        if kind == .ollama {
            try Ollama.validateEndpoint(url)
        } else {
            try LLMEndpoint.validate(url)
        }
    }

    private func applyAuth(to request: inout URLRequest, config: LLMProviderConfig,
                           model: String? = nil,
                           thinking: LLMThinking = .modelDefault,
                           hasTools: Bool = false,
                           typedKey: String? = nil) throws {
        if config.kind == .ollama { return } // local, keyless
        switch config.authMode {
        case .apiKey:
            let key = try typedKey ?? requiredSecret(LLMProviderStore.keychainKey(for: config.id))
            switch config.kind {
            case .anthropic:
                request.setValue(key, forHTTPHeaderField: "x-api-key")
                applyAnthropicVersionHeaders(to: &request,
                                             model: model, thinking: thinking, hasTools: hasTools)
            default:
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
        case .oauth(.openRouter):
            // An OpenRouter sign-in made before DEC-162: a minted API key.
            let tokens = try requiredTokens(providerID: config.id)
            request.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
        case .oauth:
            // Removed subscription sign-ins (DEC-162); the launch migration
            // turns these rows into API-key mode, so this is only a backstop.
            throw LLMClientError.missingCredential
        }
    }

    /// Thinking + tools needs interleaved thinking, so a thinking Ask AI
    /// turn can call tools.
    private func applyAnthropicVersionHeaders(to request: inout URLRequest,
                                              model: String?,
                                              thinking: LLMThinking, hasTools: Bool) {
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        var betas: [String] = []
        if hasTools, case .level = thinking,
           !(model.map { LLMHostedThinking.usesAdaptive($0) } ?? false) {
            betas.append("interleaved-thinking-2025-05-14")
        }
        if !betas.isEmpty {
            request.setValue(betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta")
        }
    }

    /// A locked or otherwise unreadable Keychain is not a missing credential:
    /// reporting it as one would tell the user to sign in again and throw away
    /// a sign-in that is still there.
    private func requiredSecret(_ key: String) throws -> String {
        switch secrets(key) {
        case .value(let value): return value
        case .notFound: throw LLMClientError.missingCredential
        case .unavailable: throw LLMClientError.keychainUnavailable
        }
    }

    private func requiredTokens(providerID: UUID) throws -> LLMOAuthTokens {
        let json = try requiredSecret(LLMProviderStore.oauthKeychainKey(for: providerID))
        guard let tokens = try? JSONDecoder().decode(LLMOAuthTokens.self, from: Data(json.utf8))
        else { throw LLMClientError.missingCredential }
        return tokens
    }

    /// Model listing for the Settings "Fetch models" button.
    ///
    /// `sheetConsent`: the origin the user has just confirmed in the provider
    /// sheet, before saving. It stands in for stored consent for that origin
    /// only; it never authorises a saved credential for a new origin.
    /// `typedKey`: the API key in the sheet's field, used instead of the
    /// saved one and never stored by this call (Save stores it).
    func listModels(config: LLMProviderConfig,
                    sheetConsent: String? = nil,
                    typedKey: String? = nil) async throws -> [String] {
        let typedKey = typedKey.flatMap { $0.isEmpty ? nil : $0 }
        try authorize(config: config, sheetConsent: sheetConsent, typedKey: typedKey)
        let path = LLMEndpoint.modelsPath(kind: config.kind, base: config.baseURL)
        guard let url = URL(string: path) else { throw LLMClientError.http(0) }
        try validateEndpoint(url, kind: config.kind)
        var request = URLRequest(url: url)
        try applyAuth(to: &request, config: config, typedKey: typedKey)
        let (data, response) = try await transport.data(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw LLMClientError.http(status, LLMErrorBody.message(from: data))
        }
        return LLMEndpoint.modelNames(fromJSONObject: try? JSONSerialization.jsonObject(with: data))
    }

    /// OpenRouter's key exchange takes JSON. Static because the sign-in
    /// flow runs outside the actor; the gated `live` transport refuses it
    /// with AI off.
    static func postJSON(_ urlString: String, _ body: [String: String],
                         transport: LLMTransport = .live) async throws -> Data {
        guard let url = URL(string: urlString) else { throw LLMClientError.http(0) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await transport.data(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw LLMClientError.http(status) }
        return data
    }
}

/// Raised when the loopback sign-in cannot run or finish.
enum LLMOAuthFlowError: LocalizedError {
    case signInUnavailable(reason: String)

    var errorDescription: String? {
        switch self {
        case .signInUnavailable(let reason):
            return "Sign in with OpenRouter did not finish: \(reason). Paste an API key instead."
        }
    }
}

/// Sign in with OpenRouter: PKCE + loopback redirect, reusing the listener
/// the Google OAuth flow uses. Returns the API key OpenRouter mints for this
/// app; the caller stores it like a pasted key.
@MainActor
enum LLMOAuthFlow {
    static func signInOpenRouter(enabled: Bool = AIFeatures.isEnabled) async throws -> String {
        // No loopback listener, no browser, no key request with AI off.
        guard enabled else { throw LLMClientError.aiDisabled }
        guard OAuthConfig.usesKeychain(environment: ProcessInfo.processInfo.environment) else {
            throw LLMClientError.keychainUnavailable
        }
        let pkce = LLMOAuth.PKCE.generate()
        // OpenRouter does not echo OAuth state. A unique callback path is
        // the CSRF stand-in.
        let callbackPath = "/callback/\(UUID().uuidString)"
        let service = OAuthService()
        let port: UInt16
        let codeTask: Task<String, Error>
        do {
            (port, codeTask) = try service.startLoopbackListener(
                expectedState: "", expectedPath: callbackPath)
        } catch {
            throw LLMOAuthFlowError.signInUnavailable(reason: error.localizedDescription)
        }
        let redirectURI = LLMOAuth.redirectURI(port: port, path: callbackPath)
        NSWorkspace.shared.open(LLMOAuth.authorizeURL(redirectURI: redirectURI,
                                                      challenge: pkce.challenge))
        let code: String
        do {
            code = try await codeTask.value
        } catch {
            codeTask.cancel()
            throw LLMOAuthFlowError.signInUnavailable(reason: error.localizedDescription)
        }
        let data = try await LLMClient.postJSON(
            LLMOAuth.keyEndpoint, LLMOAuth.keyRequestBody(code: code, verifier: pkce.verifier))
        return try LLMOAuth.parseKey(from: data)
    }
}
