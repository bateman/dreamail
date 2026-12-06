import AppKit
import Foundation
import GRDB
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
    /// Connected with the PR 1 consent (list and count only): reading the
    /// conversations needs new permissions, so a new consent (§6.2).
    case needsUpgrade
    /// Google refused the account or the app (403): with its reason token.
    case unavailable(String)
}

/// The Chat folder's only door for the UI: connect, disconnect, the cached
/// conversations, opening one, marking read, and the polling of `ChatSync`.
/// The cache is `ChatStore`, in the encrypted database; this object holds
/// what the views show, read from it. Logs nothing. With the switch off, or
/// for an account that is not personal, every method refuses before any
/// request, Keychain read or browser.
@MainActor
@Observable
final class ChatIntegration {
    static let shared = ChatIntegration(dependencies: .live)

    struct Dependencies {
        var enabled: Bool
        var database: @MainActor () -> any DatabaseWriter
        var steps: ChatAuthorization.Steps
        var transport: ChatTransport
        var readRefreshToken: ChatTokenSource.ReadRefreshToken
        var refresh: ChatTokenSource.Refresh
        /// Deletes the account's Chat refresh token; the Keychain status.
        var deleteRefreshToken: @Sendable (_ accountId: String) -> OSStatus
        /// GIFs' hosts, under the remote-image rules (DEC-144).
        var gifTransport: RemoteImageTransport = .live
        /// Linked web pages and their images, under the same rules (DEC-147).
        var linkTransport: RemoteImageTransport = .live
        /// People's photos: the account photo's own session (no token, no
        /// cookies, no redirects).
        var avatarTransport: AccountPhotoTransport = .live

        static let live = Dependencies(
            enabled: ChatFeatures.isEnabled,
            database: { AppDatabase.shared.dbPool },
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
    var needingUpgrade: Set<String> = []
    /// Google refused the account or the app: the reason token.
    private(set) var refused: [String: String] = [:]
    /// Accounts whose Chat consent is open in the browser.
    private(set) var connecting: Set<String> = []
    /// Each account's grant as the last poll found it: whether it sends,
    /// and whether a new consent would add sending or reactions (DEC-141).
    private(set) var grants: [String: ChatGrant] = [:]

    /// The cached conversations of the connected accounts, as the list
    /// shows them.
    private(set) var spaces: [ChatSpaceItem] = []
    /// The open conversation's cached messages, by `ChatSpaceItem.id`.
    var messages: [String: [ChatMessageItem]] = [:]
    /// The open conversation's members, for @mentions (DEC-150).
    var members: [String: [ChatMember]] = [:]
    /// Last complete poll per account: the staleness note.
    private(set) var polledAt: [String: Date] = [:]
    /// A failure the panel names, per account; never a response body.
    var failures: [String: String] = [:]
    /// People's stored photos, by "account|users/{id}".
    private(set) var avatars: [String: NSImage] = [:]

    let deps: Dependencies
    @ObservationIgnored var tokenSources: [String: ChatTokenSource] = [:]
    /// No Chat request for the account before this time (rate limit, or
    /// failures in a row).
    @ObservationIgnored private(set) var pausedUntil: [String: Date] = [:]
    /// Rate limits and server failures in a row: the backoff's exponent.
    @ObservationIgnored var failuresInARow: [String: Int] = [:]
    /// Bumped by connect, disconnect and removal: work started before must
    /// not write its results back.
    @ObservationIgnored var generation: [String: Int] = [:]
    /// Bumped when an edit or a delete starts and ends: a message list read
    /// meanwhile may predate it and is not stored (DEC-154).
    @ObservationIgnored var changes: [String: Int] = [:]
    /// Messages deleted (or being deleted) here: no file copy is kept for them.
    @ObservationIgnored var deletedMessages: Set<String> = []
    /// Accounts whose read states were all read since launch (§12).
    @ObservationIgnored var swept: Set<String> = []
    /// Accounts with a list poll running: one at a time per account.
    @ObservationIgnored var refreshing: Set<String> = []
    /// The conversation open in the panel: its messages are kept loaded.
    @ObservationIgnored var openKey: (accountId: String, space: String)?
    @ObservationIgnored var syncTask: Task<Void, Never>?
    /// The panel's memory of an account (drafts, unsent messages, who
    /// reacted) goes with it: set by `ChatShell`.
    @ObservationIgnored var onForget: (@MainActor (String) -> Void)?
    /// Google refused the account: the panel drops its files (set by
    /// `ChatShell`).
    @ObservationIgnored var onRefusal: (@MainActor (String) -> Void)?
    @ObservationIgnored var pollRequested = false
    /// Attachment downloads in flight (`maxMediaReads`).
    @ObservationIgnored var mediaReads = 0
    @ObservationIgnored var avatarsLoaded = false
    /// Link previews being fetched, by "account|url": each once at a time.
    @ObservationIgnored var linkPreviewsLoading: Set<String> = []
    @ObservationIgnored var lastMediaStart = Date.distantPast
    let now: @MainActor () -> Date

    init(dependencies: Dependencies, now: @escaping @MainActor () -> Date = { Date() }) {
        deps = dependencies
        self.now = now
    }

    func status(for accountId: String) -> ChatAccountStatus {
        guard deps.enabled else { return .off }
        guard ChatFeatures.isOffered(accountId: accountId) else { return .notOffered }
        guard connected.contains(accountId) else { return .notConnected }
        if needingConsent.contains(accountId) { return .needsConsent }
        if needingUpgrade.contains(accountId) { return .needsUpgrade }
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
    /// action, then a first poll. False when a consent for the account is
    /// already open (nothing was done).
    @discardableResult
    func connect(accountId: String) async throws -> Bool {
        guard deps.enabled else { throw ChatError.switchedOff }
        guard ChatFeatures.isOffered(accountId: accountId) else { throw ChatError.notOffered }
        guard !connecting.contains(accountId) else { return false }
        connecting.insert(accountId)
        defer { connecting.remove(accountId) }
        let started = generation[accountId, default: 0]
        let connection = try await ChatAuthorization.request(accountId: accountId, enabled: deps.enabled,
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
        grants[accountId] = connection.grant
        connected.insert(accountId)
        needingConsent.remove(accountId)
        needingUpgrade.remove(accountId)
        refused[accountId] = nil
        pausedUntil[accountId] = nil
        failuresInARow[accountId] = nil
        failures[accountId] = nil
        swept.remove(accountId)
        // The cache's row: a removal meanwhile deletes it (or the account
        // row is already gone and the insert fails), a disconnect too.
        do {
            try await deps.database().write {
                try ChatStore.connect($0, accountId: accountId, userName: connection.userName)
            }
        } catch {
            failures[accountId] = Self.message(for: error)
            return true
        }
        await refresh(accountId: accountId)
        return true
    }

    /// Forgets the token first, so nothing can use it, then the cache and
    /// the memory. The grant stays live at Google until C-129 shows that
    /// revoking it leaves the Gmail sign-in alone (§14).
    func disconnect(accountId: String) async throws {
        guard deps.enabled else { throw ChatError.switchedOff }
        let status = deps.deleteRefreshToken(accountId)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ChatError.keychainUnavailable(status)
        }
        await forget(accountId: accountId)
    }

    /// Account removal and disconnect: the account's cache rows (the
    /// removal's purge deletes them too, through `account`) and its memory.
    /// The Keychain token goes with the account purge.
    func forget(accountId: String) async {
        generation[accountId, default: 0] += 1
        onForget?(accountId)
        connected.remove(accountId)
        needingConsent.remove(accountId)
        needingUpgrade.remove(accountId)
        refused[accountId] = nil
        pausedUntil[accountId] = nil
        failuresInARow[accountId] = nil
        failures[accountId] = nil
        polledAt[accountId] = nil
        grants[accountId] = nil
        refreshing.remove(accountId)
        swept.remove(accountId)
        spaces.removeAll { $0.accountId == accountId }
        messages = messages.filter { !$0.key.hasPrefix(accountId + "|") }
        members = members.filter { !$0.key.hasPrefix(accountId + "|") }
        avatars = avatars.filter { !$0.key.hasPrefix(accountId + "|") }
        if openKey?.accountId == accountId { openKey = nil }
        let source = tokenSources.removeValue(forKey: accountId)
        await source?.invalidate()
        if deps.enabled {
            try? await deps.database().write { try ChatStore.forget($0, accountId: accountId) }
        }
        // The copies of files opened from Chat (the images went with the
        // cache rows).
        _ = await Task.detached(priority: .utility) { AttachmentCache.removeChat(accountId: accountId) }.value
    }

    /// Sending is on for the account: connected, with `chat.messages.create`.
    func canSend(_ accountId: String) -> Bool {
        status(for: accountId) == .connected && grants[accountId]?.canSend == true
    }

    /// Reactions are on for the account: connected, with
    /// `chat.messages.reactions`. Without it they show read-only.
    func canReact(_ accountId: String) -> Bool {
        status(for: accountId) == .connected && grants[accountId]?.canReact == true
    }

    /// Editing and deleting the user's own messages is on for the account:
    /// connected, with `chat.messages` (DEC-154). Without it the menu has
    /// neither.
    func canEditOwn(_ accountId: String) -> Bool {
        status(for: accountId) == .connected && grants[accountId]?.canEditOwn == true
    }

    /// Connected before sending and reactions (or with them unticked):
    /// reading goes on; Settings offers to reconnect.
    func needsWriteScopes(_ accountId: String) -> Bool {
        status(for: accountId) == .connected && grants[accountId]?.lacksWriteScopes == true
    }

    /// The known grant cannot send: the panel asks to reconnect. Unknown
    /// until the first token refresh (only the refresh token is stored, not
    /// its scopes): nothing is asked then.
    func needsSendScope(_ accountId: String) -> Bool {
        status(for: accountId) == .connected && grants[accountId]?.canSend == false
    }

    /// The grant a token refresh named (polls, `ChatSync`).
    func noteGrant(_ grant: ChatGrant, accountId: String) { grants[accountId] = grant }

    // MARK: What the views read

    /// The cache read again into `spaces`, the open conversation's
    /// `messages` and `polledAt`. Only connected accounts are shown.
    func reload() async {
        guard deps.enabled else { return }
        let open = openKey
        let read = try? await deps.database().read { db in
            try (ChatStore.spaces(db),
                 ChatAccountRecord.fetchAll(db),
                 open.map { try ChatStore.messages(db, accountId: $0.accountId, space: $0.space) },
                 open.map { try ChatStore.mentionMembers(db, accountId: $0.accountId, space: $0.space) })
        }
        guard let read else { return }
        // Set only when changed: the open conversation is read every 3 s,
        // and a read that changed nothing must not redraw the panel.
        let listed = read.0.filter { connected.contains($0.accountId) }
        if spaces != listed { spaces = listed }
        let polled = Dictionary(read.1.compactMap { row in row.polledAt.map { (row.accountId, $0) } },
                                uniquingKeysWith: { a, _ in a })
        if polledAt != polled { polledAt = polled }
        if let open, let list = read.2, openKey.map({ $0 == open }) == true {
            let key = open.accountId + "|" + open.space
            let shown = [key: list]
            if messages != shown { messages = shown }
            let people = [key: read.3 ?? []]
            if members != people { members = people }
        }
        if !avatarsLoaded { await loadAvatars() }
    }

    /// The stored photos into `avatars`: at the first reload, then after a
    /// refresh stores one.
    func loadAvatars() async {
        guard deps.enabled,
              let stored = try? await deps.database().read({ try ChatStore.avatarImages($0) }) else { return }
        avatarsLoaded = true
        avatars = stored.compactMapValues { NSImage(data: $0) }
    }

    /// Settings' line: "29 conversations, 2 unread", from the cache the
    /// polling keeps; nil before the first poll.
    func summary(accountId: String) -> String? {
        guard polledAt[accountId] != nil else { return nil }
        let listed = spaces.filter { $0.accountId == accountId && !$0.isBotDm }
        let conversations = listed.count == 1 ? "1 conversation" : "\(listed.count) conversations"
        return "\(conversations), \(listed.filter(\.unread).count) unread"
    }

    // MARK: Failures

    /// A rate limit or failures in a row pause the account (backoff);
    /// Google refusing the grant marks it as needing consent (the cache
    /// stays read-only, 7 days at most); Google refusing the account or the
    /// app wipes its cache at once (DEC-119). Being offline is no failure.
    /// Messages carry no response body.
    func noteFailure(_ error: Error, accountId: String) async {
        let at = now()
        switch error as? ChatError {
        case .notGranted?:
            needingConsent.insert(accountId)
            failures[accountId] = nil
            try? await deps.database().write { try ChatStore.markLost($0, accountId: accountId, at: at) }
        case .rateLimited(let retryAfter)?:
            pause(accountId, retryAfter: retryAfter)
            failures[accountId] = Self.busyMessage
        case .some(let e) where e.isRefusal:
            if case .http(_, let reason) = e { refused[accountId] = reason ?? "PERMISSION_DENIED" }
            failures[accountId] = nil
            try? await deps.database().write { try ChatStore.wipe($0, accountId: accountId) }
            avatars = avatars.filter { !$0.key.hasPrefix(accountId + "|") }
            // The panel's files too; typed text stays (reconnecting fixes it).
            onRefusal?(accountId)
            _ = await Task.detached(priority: .utility) { AttachmentCache.removeChat(accountId: accountId) }.value
            await reload()
        case .http(let code, _)? where code >= 500:
            skipRound(accountId)
        case .http(let code, _)? where code >= 400:
            // A request Google keeps refusing (400, 409…): named, and backed
            // off, not sent again every 3 s.
            failures[accountId] = Self.message(for: error)
            skipRound(accountId)
        default:
            if error is CancellationError { break }
            if TransientNetworkError.isTransient(error) {
                skipRound(accountId)
            } else {
                failures[accountId] = Self.message(for: error)
            }
        }
    }

    /// A server failure or a timeout skips this round; two in a row start
    /// the backoff (§9.2).
    private func skipRound(_ accountId: String) {
        if failuresInARow[accountId, default: 0] >= 1 {
            pause(accountId, retryAfter: nil)
        } else {
            failuresInARow[accountId] = 1
        }
    }

    private func pause(_ accountId: String, retryAfter: TimeInterval?) {
        let attempt = failuresInARow[accountId, default: 0] + 1
        failuresInARow[accountId] = attempt
        pausedUntil[accountId] = now().addingTimeInterval(ChatPolling.backoff(
            attempt: attempt, retryAfter: retryAfter, jitter: Double.random(in: 0...1)))
    }

    func isPaused(_ accountId: String) -> Bool {
        (pausedUntil[accountId] ?? .distantPast) > now()
    }

    /// A poll that worked: the backoff starts again from the beginning.
    func noteSuccess(_ accountId: String) {
        failuresInARow[accountId] = nil
        pausedUntil[accountId] = nil
        failures[accountId] = nil
    }

    static let busyMessage = "Google Chat is busy. DreaMail will try again shortly."

    /// One sentence for the UI, never a response body: an OAuth failure
    /// can carry the token endpoint's body, so it is not repeated.
    static func message(for error: Error) -> String {
        if let chat = error as? ChatError { return chat.localizedDescription }
        if error is OAuthError { return "Google did not complete the Chat sign-in. Try again." }
        if error is URLError { return "Google Chat could not be reached. Check your connection and try again." }
        return "Google Chat could not be read."
    }

    func isCurrent(_ accountId: String, _ started: Int) -> Bool {
        generation[accountId, default: 0] == started
    }

    func tokenSource(_ accountId: String) -> ChatTokenSource {
        if let source = tokenSources[accountId] { return source }
        let source = ChatTokenSource(accountId: accountId, enabled: deps.enabled,
                                     readRefreshToken: deps.readRefreshToken, refresh: deps.refresh)
        tokenSources[accountId] = source
        return source
    }
}
