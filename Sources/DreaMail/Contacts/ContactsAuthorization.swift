import Foundation

/// Google Contacts OAuth scopes (DEC-145). Read and write for saved
/// contacts, so editing them later needs no new consent; read-only for
/// "Other contacts". No directory scope.
enum ContactsScope {
    static let prefix = "https://www.googleapis.com/auth/"
    /// Every Contacts scope starts with this; nothing else is kept in a grant.
    static let contactsPrefix = prefix + "contacts"
    /// people.connections.list (and, later, editing).
    static let contacts = prefix + "contacts"
    /// Also accepted by people.connections.list; never asked for, only
    /// recognised.
    static let contactsReadOnly = prefix + "contacts.readonly"
    /// otherContacts.list.
    static let otherReadOnly = prefix + "contacts.other.readonly"

    /// Exactly what the consent asks for (the owner's choice, 5 Dec 2026).
    static let consent = [contacts, otherReadOnly]

    /// Asked for with the Contacts scopes so the grant can be checked
    /// against the account it is for. Non-sensitive; already part of the
    /// Gmail sign-in.
    static let identity = prefix + "userinfo.email"
}

/// What one account's Contacts grant allows. Google lets the user untick
/// scopes on the consent screen, so the grant is what the token response
/// says, not what was asked for.
struct ContactsGrant: Equatable, Sendable {
    let scopes: Set<String>

    init(scopes: Set<String>) {
        self.scopes = scopes.filter { $0.hasPrefix(ContactsScope.contactsPrefix) }
    }

    /// The token response's space-separated `scope` field.
    init(grantedScopeField field: String?) {
        self.init(scopes: Set((field ?? "").split(whereSeparator: \.isWhitespace).map(String.init)))
    }

    var canReadSaved: Bool {
        !scopes.isDisjoint(with: [ContactsScope.contacts, ContactsScope.contactsReadOnly])
    }

    var canReadOther: Bool { scopes.contains(ContactsScope.otherReadOnly) }

    var isUsable: Bool { canReadSaved || canReadOther }

    /// The sources this grant can sync.
    var sources: [ContactSource] {
        (canReadSaved ? [.saved] : []) + (canReadOther ? [.other] : [])
    }
}

/// Where a contact comes from: the user's saved contacts or Google's
/// "Other contacts" (people the user wrote to).
enum ContactSource: String, Codable, Sendable, CaseIterable {
    case saved, other
}

enum ContactsError: LocalizedError, Equatable {
    /// No grant, or not the scope a call needs (unticked, withdrawn,
    /// revoked or expired).
    case notGranted
    /// The consent was given for another Google account.
    case wrongAccount
    /// 401: the access token was refused; the next sync gets a new one.
    case unauthorized
    /// 429, or 403 with a rate-limit reason.
    case rateLimited(retryAfter: TimeInterval?)
    /// The sync token is older than 7 days: a full sync is needed.
    case expiredSyncToken
    case keychainUnavailable(OSStatus)
    /// Any other HTTP failure: the status and Google's reason token, never
    /// the body (it can repeat names and addresses).
    case http(Int, reason: String?)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .notGranted: return "Google Contacts is not connected for this account."
        case .wrongAccount:
            return "Contacts access was given for a different Google account. Try again and pick the same account."
        case .unauthorized: return "Google refused the Contacts sign-in. DreaMail will try again."
        case .rateLimited: return "Google Contacts asked DreaMail to slow down. It will try again later."
        case .expiredSyncToken: return "Google Contacts asked for a full sync."
        case .keychainUnavailable(let status):
            return "DreaMail couldn't read the saved Contacts sign-in (Keychain error \(status))."
        case .http(403, let reason?) where CalendarError.apiNotEnabledReasons.contains(reason):
            return "Google People API is not enabled for this app's Google Cloud project."
        case .http(let code, let reason):
            return "Google Contacts error \(code)" + (reason.map { " (\($0))" } ?? "")
        case .badResponse: return "Google Contacts sent a response DreaMail could not read."
        }
    }

    /// Maps a non-2xx response. Pure, for the hostless tests. Only Google's
    /// reason token comes out of the body.
    static func classify(status: Int, body: Data, retryAfterHeader: String?) -> ContactsError {
        let reason = CalendarError.reason(in: body)
        // The sync guide's sample says 410; the API reference names the
        // reason (on a 400). Either means "sync again in full".
        if status == 410 || (status == 400 && Self.namesExpiredToken(body)) {
            return .expiredSyncToken
        }
        switch status {
        case 401: return .unauthorized
        case 429: return .rateLimited(retryAfter: CalendarError.retryAfter(retryAfterHeader))
        case 403:
            if let reason, reason.lowercased().contains("ratelimitexceeded")
                || ["quotaExceeded", "RESOURCE_EXHAUSTED", "RATE_LIMIT_EXCEEDED"].contains(reason) {
                return .rateLimited(retryAfter: CalendarError.retryAfter(retryAfterHeader))
            }
            if let reason, ["insufficientPermissions", "ACCESS_TOKEN_SCOPE_INSUFFICIENT",
                            "PERMISSION_DENIED"].contains(reason) {
                return .notGranted
            }
            return .http(403, reason: reason)
        default:
            return .http(status, reason: reason)
        }
    }

    private static func namesExpiredToken(_ body: Data) -> Bool {
        String(decoding: body.prefix(64 * 1024), as: UTF8.self).contains("EXPIRED_SYNC_TOKEN")
    }
}

/// The separate Contacts sign-in, as the Calendar and Chat ones (DEC-104,
/// DEC-117): a second consent with only the Contacts scopes and its own
/// refresh token. The Gmail sign-in and its token never change.
enum ContactsAuthorization {
    /// The Contacts refresh token's Keychain key, next to the Gmail,
    /// Calendar and Chat ones.
    static func keychainKey(accountId: String) -> String {
        "contactsRefreshToken.\(accountId)"
    }

    struct Tokens: Sendable {
        var refreshToken: String
        var accessToken: String
        /// The token response's `scope` field.
        var grantedScopes: String?
    }

    /// The steps the request takes, injected so tests run without Google,
    /// a browser or the Keychain.
    struct Steps: Sendable {
        var authorize: @Sendable (_ scopes: [String], _ loginHint: String) async throws -> Tokens
        var signedInEmail: @Sendable (_ accessToken: String) async throws -> String
        var saveRefreshToken: @Sendable (_ token: String, _ accountId: String) throws -> Void
    }

    /// Asks Google for Contacts access for one account, on an explicit user
    /// action only. The token is kept only when it belongs to `accountId`
    /// and allows reading saved or other contacts.
    static func request(accountId: String, steps: Steps) async throws -> ContactsGrant {
        let tokens = try await steps.authorize(ContactsScope.consent + [ContactsScope.identity], accountId)
        let email = try await steps.signedInEmail(tokens.accessToken)
        guard email.caseInsensitiveCompare(accountId) == .orderedSame else {
            throw ContactsError.wrongAccount
        }
        let grant = ContactsGrant(grantedScopeField: tokens.grantedScopes)
        guard grant.isUsable else { throw ContactsError.notGranted }
        try steps.saveRefreshToken(tokens.refreshToken, accountId)
        return grant
    }

    /// The app's steps: the loopback OAuth flow, the userinfo lookup and
    /// the Keychain, under the Contacts key.
    static let live = Steps(
        authorize: { scopes, hint in
            let token = try await OAuthService().authorize(scopes: scopes, loginHint: hint)
            guard let refresh = token.refresh_token else {
                throw OAuthError.tokenExchangeFailed("no refresh_token returned")
            }
            return .init(refreshToken: refresh, accessToken: token.access_token, grantedScopes: token.scope)
        },
        signedInEmail: { access in
            var req = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!)
            req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await GoogleHTTP.session.data(for: req)
            return try email(fromUserInfo: data, response: response)
        },
        saveRefreshToken: { token, accountId in
            try Keychain.set(token, forKey: keychainKey(accountId: accountId))
        })

    /// The address in a userinfo response, only from a 200 that names one.
    static func email(fromUserInfo data: Data, response: URLResponse) throws -> String {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw status == 401 ? ContactsError.notGranted
                                : ContactsError.http(status, reason: CalendarError.reason(in: data))
        }
        guard let email = (try? GoogleUserInfo.decode(data))?.email, !email.isEmpty else {
            throw ContactsError.badResponse
        }
        return email
    }
}

/// The Contacts access token of one account, from its own refresh token
/// (`ContactsAuthorization.keychainKey`).
actor ContactsTokenSource {
    typealias ReadRefreshToken = @Sendable (String) -> KeychainReadResult
    typealias Refresh = @Sendable (String) async throws -> (token: String, expiresIn: Int)

    private let accountId: String
    private let readRefreshToken: ReadRefreshToken
    private let refresh: Refresh
    private var cache = AccessTokenCache()
    private let now: @Sendable () -> Date

    init(accountId: String, readRefreshToken: @escaping ReadRefreshToken,
         refresh: @escaping Refresh, now: @escaping @Sendable () -> Date = { Date() }) {
        self.accountId = accountId
        self.readRefreshToken = readRefreshToken
        self.refresh = refresh
        self.now = now
    }

    func token() async throws -> String {
        if let token = cache.token(now: now()) { return token }
        let generation = cache.generation
        let stored: String
        switch readRefreshToken(ContactsAuthorization.keychainKey(accountId: accountId)) {
        case .value(let value): stored = value
        case .notFound: throw ContactsError.notGranted
        case .unavailable(let status): throw ContactsError.keychainUnavailable(status)
        }
        let result: (token: String, expiresIn: Int)
        do {
            result = try await refresh(stored)
        } catch OAuthError.invalidGrant {
            // Revoked, or the 7-day Testing expiry: mail is not affected.
            throw ContactsError.notGranted
        }
        if cache.store(result.token, expiresIn: result.expiresIn, now: now(), generation: generation) {
            return result.token
        }
        return try await token()
    }

    func expire() { cache.expire() }

    func invalidate() { cache.invalidate() }
}
