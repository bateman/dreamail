import Foundation

/// Google's permission to use one account's Drive (DEC-209): saving
/// received attachments, moving them, and (compose) inserting and sharing
/// Drive files. The full `drive` scope, because listing the user's folders
/// and moving or sharing files DreaMail did not create needs it; `drive.file`
/// sees only files the app made. Restricted, as `chat.messages`: it works
/// with the user's own OAuth client, DreaMail's model.
///
/// Desktop apps cannot extend an existing grant (see `CalendarAuthorization`),
/// so this is a second consent with only this scope and its own refresh
/// token, asked for one account at a time at its first Drive action. The
/// Gmail sign-in and its token never change; an account that never uses
/// Drive is never asked.
enum DriveAuthorization {
    static let scope = "https://www.googleapis.com/auth/drive"

    /// The refresh token's Keychain key, next to the Gmail and Calendar ones.
    static func keychainKey(accountId: String) -> String {
        "driveRefreshToken.\(accountId)"
    }

    /// Whether a token response's `scope` field includes the Drive scope.
    /// The user may untick it on the consent screen; `drive.file` or
    /// `drive.readonly` alone do not count.
    static func grantsDrive(_ scopeField: String?) -> Bool {
        (scopeField ?? "").split(whereSeparator: \.isWhitespace).contains { $0 == scope }
    }

    /// What the consent is for, before the browser opens.
    static func explanation(accountId: String) -> String {
        "To save attachments to Google Drive and organize them, DreaMail needs access to the Drive of "
            + "\(accountId). DreaMail uses it only when you add, move, insert or share a file. "
            + "Google asks in your browser."
    }

    /// The same browser consent, userinfo check and token response as the
    /// Calendar grant; only where the token is saved differs.
    typealias Steps = CalendarAuthorization.Steps

    /// Asks Google for the permission, for `accountId` only, on an explicit
    /// user action. The token is kept only when it belongs to that account
    /// and grants the Drive scope.
    static func request(accountId: String, steps: Steps) async throws {
        let tokens = try await steps.authorize([scope, CalendarScope.identity], accountId)
        let email: String
        do {
            email = try await steps.signedInEmail(tokens.accessToken)
        } catch is CalendarError {
            // Its texts name Calendar.
            throw DriveError.accountUnchecked
        }
        guard email.caseInsensitiveCompare(accountId) == .orderedSame else {
            throw DriveError.wrongAccount
        }
        guard grantsDrive(tokens.grantedScopes) else { throw DriveError.notGranted }
        try steps.saveRefreshToken(tokens.refreshToken, accountId)
    }

    /// Whether the account has a saved permission. A Keychain that cannot
    /// be read answers true: the action then fails with the Keychain's own
    /// error instead of asking for a consent that already exists.
    static func isGranted(accountId: String,
                          read: (String) -> KeychainReadResult = { Keychain.read($0) }) -> Bool {
        if case .notFound = read(keychainKey(accountId: accountId)) { return false }
        return true
    }
}

extension DriveAuthorization.Steps {
    /// The app's steps: Calendar's browser consent and userinfo check, with
    /// the token saved under the Drive key.
    static let drive = DriveAuthorization.Steps(
        authorize: CalendarAuthorization.Steps.live.authorize,
        signedInEmail: CalendarAuthorization.Steps.live.signedInEmail,
        saveRefreshToken: { token, accountId in
            try Keychain.set(token, forKey: DriveAuthorization.keychainKey(accountId: accountId))
        })
}

/// The Drive access token of one account, from its own refresh token.
/// Cached until shortly before it expires, so a folder list and a move do
/// not each call the token endpoint. A refresh token Google no longer
/// accepts is forgotten: the next action asks for the permission again.
actor DriveTokenSource {
    typealias Refresh = @Sendable (String) async throws -> (token: String, expiresIn: Int)

    private let accountId: String
    private let read: @Sendable (String) -> KeychainReadResult
    private let refresh: Refresh
    private let forget: @Sendable (String) -> Void
    private var cache = AccessTokenCache()

    init(accountId: String,
         read: @escaping @Sendable (String) -> KeychainReadResult = { Keychain.read($0) },
         refresh: @escaping Refresh = { try await OAuthService.refreshAccessToken(refreshToken: $0) },
         forget: @escaping @Sendable (String) -> Void = { Keychain.delete($0) }) {
        self.accountId = accountId
        self.read = read
        self.refresh = refresh
        self.forget = forget
    }

    func token() async throws -> String {
        if let token = cache.token(now: Date()) { return token }
        let key = DriveAuthorization.keychainKey(accountId: accountId)
        let stored: String
        switch read(key) {
        case .value(let value): stored = value
        case .notFound: throw DriveError.notGranted
        case .unavailable(let status): throw KeychainError.status(status)
        }
        let generation = cache.generation
        do {
            let result = try await refresh(stored)
            cache.store(result.token, expiresIn: result.expiresIn, now: Date(), generation: generation)
            return result.token
        } catch OAuthError.invalidGrant {
            forget(key)
            throw DriveError.notGranted
        }
    }

    /// The server rejected the token (401).
    func expire() { cache.expire() }
}
