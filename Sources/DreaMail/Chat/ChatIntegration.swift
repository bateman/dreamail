import Foundation
import Observation
import Security

/// One account's Chat connection, as Settings shows it.
enum ChatAccountStatus: Equatable, Sendable {
    /// The build has no Chat integration: nothing is shown.
    case off
    /// Not a personal Gmail account: Chat is not offered (DEC-116).
    case notOffered
    case notConnected
    case connected
    /// Google no longer accepts the grant (revoked, or the 7-day Testing
    /// expiry). Reconnecting fixes it.
    case needsConsent
    /// Google refused the account or the app (403): with its reason token.
    case unavailable(String)
}

/// The counts Settings shows after connecting. Memory only.
enum ChatCountsState: Equatable, Sendable {
    case counting
    case counted(ChatCounts)
    case failed(String)
}

/// The Chat folder's only door for the UI (PR 1: connect, disconnect,
/// count). Nothing of Chat is stored but the refresh token in the Keychain;
/// the counts live in memory. Logs nothing. With the switch off, or for an
/// account that is not personal, every method refuses before any request,
/// Keychain read or browser.
@MainActor
@Observable
final class ChatIntegration {
    static let shared = ChatIntegration(dependencies: .live)

    struct Dependencies {
        var enabled: Bool
        var steps: ChatAuthorization.Steps
        var transport: ChatTransport
        var readRefreshToken: ChatTokenSource.ReadRefreshToken
        var refresh: ChatTokenSource.Refresh
        /// Deletes the account's Chat refresh token; the Keychain status.
        var deleteRefreshToken: @Sendable (_ accountId: String) -> OSStatus

        static let live = Dependencies(
            enabled: ChatFeatures.isEnabled,
            steps: .live,
            transport: .live,
            readRefreshToken: { Keychain.read($0) },
            refresh: { try await OAuthService.refreshTokenResponse(refreshToken: $0) },
            deleteRefreshToken: {
                Keychain.deleteReportingStatus(ChatAuthorization.keychainKey(accountId: $0))
            })
    }

    /// Accounts with a saved Chat token, as last seen.
    private(set) var connected: Set<String> = []
    private(set) var needingConsent: Set<String> = []
    /// Google refused the account or the app: the reason token.
    private(set) var refused: [String: String] = [:]
    /// Accounts whose Chat consent is open in the browser.
    private(set) var connecting: Set<String> = []
    private(set) var counts: [String: ChatCountsState] = [:]

    let deps: Dependencies
    @ObservationIgnored private var tokenSources: [String: ChatTokenSource] = [:]
    /// No Chat request for the account before this time (rate limit).
    @ObservationIgnored private(set) var pausedUntil: [String: Date] = [:]
    /// Bumped by connect, disconnect and removal: work started before must
    /// not write its results back.
    @ObservationIgnored private var generation: [String: Int] = [:]
    let now: @MainActor () -> Date

    /// When Google says to slow down without saying for how long.
    static let defaultPause: TimeInterval = 60
    /// A Retry-After longer than this is not taken at its word (§9).
    static let maxPause: TimeInterval = 900

    init(dependencies: Dependencies, now: @escaping @MainActor () -> Date = { Date() }) {
        deps = dependencies
        self.now = now
    }

    func status(for accountId: String) -> ChatAccountStatus {
        guard deps.enabled else { return .off }
        guard ChatFeatures.isOffered(accountId: accountId) else { return .notOffered }
        guard connected.contains(accountId) else { return .notConnected }
        if needingConsent.contains(accountId) { return .needsConsent }
        if let reason = refused[accountId] { return .unavailable(reason) }
        return .connected
    }

    /// Whether the account has a saved Chat token. No Keychain read with
    /// the switch off or for an account Chat is not offered to.
    func load(accountId: String) {
        guard deps.enabled, ChatFeatures.isOffered(accountId: accountId) else { return }
        switch deps.readRefreshToken(ChatAuthorization.keychainKey(accountId: accountId)) {
        case .notFound: connected.remove(accountId)
        case .value, .unavailable: connected.insert(accountId)
        }
    }

    /// The separate Chat consent in the browser, on an explicit user
    /// action, then the counts. False when a consent for the account is
    /// already open (nothing was done).
    @discardableResult
    func connect(accountId: String) async throws -> Bool {
        guard deps.enabled else { throw ChatError.switchedOff }
        guard ChatFeatures.isOffered(accountId: accountId) else { throw ChatError.notOffered }
        guard !connecting.contains(accountId) else { return false }
        connecting.insert(accountId)
        defer { connecting.remove(accountId) }
        let started = generation[accountId, default: 0]
        _ = try await ChatAuthorization.request(accountId: accountId, enabled: deps.enabled,
                                                steps: deps.steps)
        // The account was removed (or disconnected) while the browser was
        // open: the token just saved must not outlive it (DEC-019).
        guard generation[accountId, default: 0] == started else {
            _ = deps.deleteRefreshToken(accountId)
            return false
        }
        generation[accountId, default: 0] += 1
        // A new token source, not an await on the old one: nothing may run
        // between the generation check and marking the account connected.
        tokenSources[accountId] = nil
        connected.insert(accountId)
        needingConsent.remove(accountId)
        refused[accountId] = nil
        pausedUntil[accountId] = nil
        counts[accountId] = nil
        await count(accountId: accountId)
        return true
    }

    /// Forgets the token first, so nothing can use it, then the memory.
    /// The grant stays live at Google until C-129 shows that revoking it
    /// leaves the Gmail sign-in alone (§14).
    func disconnect(accountId: String) async throws {
        guard deps.enabled else { throw ChatError.switchedOff }
        let status = deps.deleteRefreshToken(accountId)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ChatError.keychainUnavailable(status)
        }
        await forget(accountId: accountId)
    }

    /// Account removal and disconnect: the account leaves memory. The
    /// Keychain token goes with the account purge.
    func forget(accountId: String) async {
        generation[accountId, default: 0] += 1
        await tokenSources[accountId]?.invalidate()
        tokenSources[accountId] = nil
        connected.remove(accountId)
        needingConsent.remove(accountId)
        refused[accountId] = nil
        pausedUntil[accountId] = nil
        counts[accountId] = nil
    }

    /// Counts the account's conversations and unread ones. Nothing is
    /// stored and no name or content is kept: only two numbers.
    func count(accountId: String) async {
        guard status(for: accountId) == .connected else { return }
        if let until = pausedUntil[accountId], until > now() {
            counts[accountId] = .failed(ChatError.rateLimited(retryAfter: nil).localizedDescription)
            return
        }
        let started = generation[accountId, default: 0]
        counts[accountId] = .counting
        let tokens = tokenSource(accountId)
        let result: Result<ChatCounts, Error>
        do {
            let grant = try await tokens.currentGrant()
            result = .success(try await ChatClient(grant: grant, tokens: tokens, transport: deps.transport)
                .counts(isCurrent: { [weak self] in await self?.isCurrent(accountId, started) ?? false }))
        } catch {
            result = .failure(error)
        }
        guard generation[accountId, default: 0] == started else { return }
        switch result {
        case .success(let value):
            counts[accountId] = .counted(value)
        case .failure(let error):
            noteFailure(error, accountId: accountId)
        }
    }

    private func isCurrent(_ accountId: String, _ started: Int) -> Bool {
        generation[accountId, default: 0] == started
    }

    private func noteFailure(_ error: Error, accountId: String) {
        let chatError = error as? ChatError
        switch chatError {
        case .notGranted?:
            needingConsent.insert(accountId)
            counts[accountId] = nil
        case .rateLimited(let retryAfter)?:
            pausedUntil[accountId] = now().addingTimeInterval(min(retryAfter ?? Self.defaultPause, Self.maxPause))
            counts[accountId] = .failed(Self.message(for: error))
        case .some(let e) where e.isRefusal:
            if case .http(_, let reason) = e { refused[accountId] = reason ?? "PERMISSION_DENIED" }
            counts[accountId] = nil
        default:
            counts[accountId] = .failed(Self.message(for: error))
        }
    }

    /// One sentence for the UI, never a response body: an OAuth failure
    /// can carry the token endpoint's body, so it is not repeated.
    static func message(for error: Error) -> String {
        if let chat = error as? ChatError { return chat.localizedDescription }
        if error is OAuthError { return "Google did not complete the Chat sign-in. Try again." }
        if error is URLError { return "Google Chat could not be reached. Check your connection and try again." }
        return "Google Chat could not be read."
    }

    private func tokenSource(_ accountId: String) -> ChatTokenSource {
        if let source = tokenSources[accountId] { return source }
        let source = ChatTokenSource(accountId: accountId, enabled: deps.enabled,
                                     readRefreshToken: deps.readRefreshToken, refresh: deps.refresh)
        tokenSources[accountId] = source
        return source
    }
}
