import Foundation
import GRDB
import Observation
import Security

/// One account's Contacts connection, as Settings shows it.
enum ContactsAccountStatus: Equatable, Sendable {
    case notConnected
    case connected
    /// Google no longer accepts the grant (revoked, or the 7-day Testing
    /// expiry). Reconnecting fixes it.
    case needsConsent
}

/// The Contacts folder's only door for the app: connect, disconnect, sync
/// and the cached contacts completion reads. The cache is `ContactsStore`,
/// in the encrypted database. A failed sync is logged through
/// `DiagnosticLog` (account tag, source, status and reason token only):
/// names and addresses stay on screen. Without a consent nothing here runs and completion is mined
/// mail only.
@MainActor
@Observable
final class ContactsIntegration {
    static let shared = ContactsIntegration(dependencies: .live)

    /// Least time between two syncs of one account. The mail poll runs
    /// about every minute; contacts change far less often.
    static let minimumInterval: TimeInterval = 5 * 60

    struct Dependencies {
        var database: @MainActor () -> any DatabaseWriter
        var steps: ContactsAuthorization.Steps
        var send: PeopleClient.Send
        var readRefreshToken: ContactsTokenSource.ReadRefreshToken
        var refresh: ContactsTokenSource.Refresh
        /// Deletes the account's Contacts refresh token; the Keychain status.
        var deleteRefreshToken: @Sendable (_ accountId: String) -> OSStatus
        /// Contacts' photos (DEC-161); the demo serves drawn ones.
        var photoTransport: AccountPhotoTransport = .live

        static let live = Dependencies(
            database: { AppDatabase.shared.dbPool },
            steps: ContactsAuthorization.live,
            send: { try await GoogleHTTP.session.data(for: $0) },
            readRefreshToken: { Keychain.read($0) },
            refresh: { try await OAuthService.refreshAccessToken(refreshToken: $0) },
            deleteRefreshToken: {
                Keychain.deleteReportingStatus(ContactsAuthorization.keychainKey(accountId: $0))
            })
    }

    /// Granted scopes by connected account, read from the database.
    private(set) var grants: [String: ContactsGrant] = [:]
    private(set) var needingConsent: Set<String> = []
    /// Accounts whose Contacts consent is open in the browser.
    private(set) var connecting: Set<String> = []
    /// The cached contacts of every connected account.
    private(set) var saved: [PeopleContact] = []
    private(set) var other: [PeopleContact] = []
    /// Their photos, fetched for the people shown.
    let photos: ContactPhotos

    let deps: Dependencies
    let now: @MainActor () -> Date
    @ObservationIgnored private var tokenSources: [String: ContactsTokenSource] = [:]
    @ObservationIgnored private(set) var lastSync: [String: Date] = [:]
    /// No request for the account before this time (rate limit, failures).
    @ObservationIgnored private(set) var pausedUntil: [String: Date] = [:]
    @ObservationIgnored private var failuresInARow: [String: Int] = [:]
    /// Accounts whose sync runs: the panel says "Syncing" while it has
    /// nothing to show yet.
    private(set) var syncing: Set<String> = []
    /// The last sync's failure, in plain words, by account; gone with the
    /// next sync that works. Settings and the empty panel show it.
    private(set) var syncErrors: [String: String] = [:]
    /// Asked to sync while one ran (a reconnect's first sync): one more
    /// pass when it ends.
    @ObservationIgnored private var syncAgain: Set<String> = []
    /// Bumped by connect, disconnect and removal: work started before must
    /// not write its results back.
    @ObservationIgnored private var generation: [String: Int] = [:]

    init(dependencies: Dependencies, now: @escaping @MainActor () -> Date = { Date() }) {
        deps = dependencies
        self.now = now
        photos = ContactPhotos(database: dependencies.database, transport: dependencies.photoTransport, now: now)
    }

    func status(for accountId: String) -> ContactsAccountStatus {
        guard grants[accountId] != nil else { return .notConnected }
        return needingConsent.contains(accountId) ? .needsConsent : .connected
    }

    /// The grants and the cached contacts, from the database.
    func reload() async {
        let decoded = Set(photos.images.keys)
        let read: ([String: ContactsGrant], [PeopleContact], (sources: [ContactPhotoSource], images: [String: Data]))
        do {
            read = try await deps.database().read { db in
                (try ContactsStore.grants(db), try ContactsStore.contacts(db),
                 try ContactPhotoStore.sources(db, decoded: decoded))
            }
        } catch {
            DiagnosticLog.contactsSyncFailure(account: nil, source: "cache", error: error)
            return
        }
        grants = read.0
        saved = read.1.filter { $0.source == .saved }
        other = read.1.filter { $0.source == .other }
        photos.load(read.2.sources, images: read.2.images)
    }

    /// The separate Contacts consent in the browser, on an explicit user
    /// action, then a full sync. False when a consent for the account is
    /// already open, or the account went meanwhile.
    @discardableResult
    func connect(accountId: String) async throws -> Bool {
        guard !connecting.contains(accountId) else { return false }
        connecting.insert(accountId)
        defer { connecting.remove(accountId) }
        let started = generation[accountId, default: 0]
        let grant = try await ContactsAuthorization.request(accountId: accountId, steps: deps.steps)
        // The account was removed (or disconnected) while the browser was
        // open: the token just saved must not outlive it (DEC-019).
        guard generation[accountId, default: 0] == started else {
            _ = deps.deleteRefreshToken(accountId)
            return false
        }
        generation[accountId, default: 0] += 1
        await tokenSources.removeValue(forKey: accountId)?.invalidate()
        try await deps.database().write {
            try ContactsStore.connect($0, accountId: accountId, grant: grant)
        }
        needingConsent.remove(accountId)
        syncErrors[accountId] = nil
        pausedUntil[accountId] = nil
        failuresInARow[accountId] = nil
        lastSync[accountId] = nil
        await reload()
        await sync(accountId: accountId)
        return true
    }

    /// Forgets the token first, so nothing can use it, then the rows and
    /// the memory. The grant stays live at Google, as for Calendar and Chat
    /// (revoking could also revoke the Gmail access of the same client).
    func disconnect(accountId: String) async throws {
        let status = deps.deleteRefreshToken(accountId)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ContactsError.keychainUnavailable(status)
        }
        try await deps.database().write { try ContactsStore.forget($0, accountId: accountId) }
        await forget(accountId: accountId)
    }

    /// Account removal and disconnect: the memory of the account. The rows
    /// and the Keychain token go with the account purge.
    func forget(accountId: String) async {
        generation[accountId, default: 0] += 1
        await tokenSources.removeValue(forKey: accountId)?.invalidate()
        grants[accountId] = nil
        needingConsent.remove(accountId)
        syncErrors[accountId] = nil
        pausedUntil[accountId] = nil
        failuresInARow[accountId] = nil
        lastSync[accountId] = nil
        // A running sync ends on its own: the generation keeps its results out.
        syncAgain.remove(accountId)
        await reload()
    }

    /// After each mail sync: every connected account whose last sync is
    /// older than `minimumInterval`.
    func syncIfDue(accountIds: [String]) async {
        for accountId in accountIds where grants[accountId] != nil {
            if let last = lastSync[accountId], now().timeIntervalSince(last) < Self.minimumInterval { continue }
            await sync(accountId: accountId)
        }
    }

    /// One account's sources, each from its sync token (full without one,
    /// or when Google says it expired). Asked while one runs, it runs once
    /// more after it.
    func sync(accountId: String) async {
        guard grants[accountId] != nil else { return }
        guard !syncing.contains(accountId) else {
            syncAgain.insert(accountId)
            return
        }
        repeat {
            await syncOnce(accountId: accountId)
        } while syncAgain.remove(accountId) != nil
    }

    private func syncOnce(accountId: String) async {
        guard let grant = grants[accountId], !needingConsent.contains(accountId) else { return }
        // A grant row that allows no source would sync nothing, silently.
        guard grant.isUsable else {
            needingConsent.insert(accountId)
            return
        }
        if let paused = pausedUntil[accountId], paused > now() { return }
        syncing.insert(accountId)
        defer { syncing.remove(accountId) }
        let started = generation[accountId, default: 0]
        lastSync[accountId] = now()
        let tokens = tokenSource(accountId)
        let db = deps.database()
        // A source's failure still lets the other one sync.
        var failure: Error?
        for source in grant.sources {
            do {
                let token = try await db.read {
                    try ContactsStore.syncToken($0, accountId: accountId, source: source)
                }
                let outcome = try await PeopleClient.sync(source, syncToken: token,
                                                          accessToken: { try await tokens.token() },
                                                          send: deps.send)
                guard generation[accountId, default: 0] == started else { return }
                try await db.write {
                    try ContactsStore.apply($0, accountId: accountId, source: source, outcome: outcome)
                }
            } catch {
                guard generation[accountId, default: 0] == started else { return }
                DiagnosticLog.contactsSyncFailure(account: accountId, source: source.rawValue, error: error)
                // The account's errors (rate limit, sign-in, Keychain) stop
                // the pass and win; any other is this source's.
                switch error as? ContactsError {
                case .rateLimited, .notGranted, .unauthorized, .keychainUnavailable:
                    failure = error
                default:
                    failure = failure ?? error
                    continue
                }
                break
            }
        }
        if let failure {
            noteFailure(failure, accountId: accountId, tokens: tokens)
        } else {
            failuresInARow[accountId] = nil
            syncErrors[accountId] = nil
        }
        await reload()
    }

    private func noteFailure(_ error: Error, accountId: String, tokens: ContactsTokenSource) {
        // A missing permission shows as "needs permission" instead.
        syncErrors[accountId] = (error as? ContactsError) == .notGranted ? nil : Self.message(for: error)
        switch error as? ContactsError {
        case .notGranted:
            needingConsent.insert(accountId)
        case .unauthorized:
            Task { await tokens.expire() }
        default:
            let failures = failuresInARow[accountId, default: 0] + 1
            failuresInARow[accountId] = failures
            var retryAfter: TimeInterval?
            if case .rateLimited(let after) = error as? ContactsError { retryAfter = after }
            pausedUntil[accountId] = now().addingTimeInterval(
                Self.backoff(retryAfter: retryAfter, failuresInARow: failures))
        }
    }

    /// Rate limits and failures in a row: one minute, doubling, at most an
    /// hour; never shorter than Google's `Retry-After`.
    static func backoff(retryAfter: TimeInterval?, failuresInARow: Int) -> TimeInterval {
        let doubling = 60 * pow(2, Double(max(0, min(failuresInARow - 1, 6))))
        return max(min(retryAfter ?? 0, 86_400), min(3600, doubling))
    }

    private func tokenSource(_ accountId: String) -> ContactsTokenSource {
        if let source = tokenSources[accountId] { return source }
        let source = ContactsTokenSource(accountId: accountId, readRefreshToken: deps.readRefreshToken,
                                         refresh: deps.refresh)
        tokenSources[accountId] = source
        return source
    }

    /// An error as the banner, Settings and the panel show it: never a
    /// server body.
    static func message(for error: Error) -> String {
        if let oauth = error as? OAuthError {
            switch oauth {
            case .tokenExchangeFailed, .authorizationDenied:
                return "Google did not complete the Contacts sign-in. Try again."
            default:
                return oauth.localizedDescription
            }
        }
        if let contacts = error as? ContactsError { return contacts.errorDescription ?? "Google Contacts failed." }
        if error is URLError { return "DreaMail couldn't reach Google Contacts. Check the connection." }
        // Anything else (database, Keychain) may carry SQL or a path in
        // its description: a fixed sentence; the log has the code.
        return "Something went wrong with Google Contacts. Try again later."
    }
}
