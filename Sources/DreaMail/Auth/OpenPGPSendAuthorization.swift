import Foundation

/// Google's permission to send one account's OpenPGP messages through
/// Gmail's SMTP server (DEC-104). SMTP with OAuth (XOAUTH2) accepts only
/// the full-mail scope, `https://mail.google.com/`, which the Gmail sign-in
/// does not ask for.
///
/// Desktop apps cannot extend an existing grant (see `CalendarAuthorization`),
/// so this is a second consent with only this scope and its own refresh
/// token, asked for one account at a time: when the user first sends a
/// signed or encrypted message from it, or allows it in Settings → OpenPGP.
/// The Gmail sign-in and its token never change; an account that does not
/// use OpenPGP is never asked.
enum OpenPGPSendAuthorization {
    static let scope = "https://mail.google.com/"

    /// The refresh token's Keychain key, next to the Gmail and Calendar ones.
    static func keychainKey(accountId: String) -> String {
        "smtpRefreshToken.\(accountId)"
    }

    /// Whether a token response's `scope` field includes the SMTP scope.
    /// The user may untick it on the consent screen.
    static func grantsSMTP(_ scopeField: String?) -> Bool {
        (scopeField ?? "").split(whereSeparator: \.isWhitespace).contains { $0 == scope }
    }

    /// What the consent is for, before the browser opens.
    static func explanation(accountId: String) -> String {
        "Gmail changes signed and encrypted messages sent through its API, so recipients can’t verify "
            + "or read them. DreaMail sends them through Gmail’s mail server (SMTP) instead, which needs "
            + "Google’s full-mail permission for \(accountId). DreaMail uses it only to send your "
            + "signed or encrypted messages. Google asks in your browser."
    }

    /// The compose error when the consent did not give the permission.
    static func refusedMessage(_ error: Error) -> String {
        "Sign and Encrypt need Google’s permission to send OpenPGP mail from this account "
            + "(\(error.localizedDescription)). The message was not sent; turn off Sign and Encrypt "
            + "to send it without OpenPGP."
    }

    struct Tokens: Sendable {
        var refreshToken: String
        var accessToken: String
        var grantedScopes: String?
    }

    /// The steps the request takes, injected so tests run without Google,
    /// a browser or the Keychain.
    struct Steps: Sendable {
        var authorize: @Sendable (_ scopes: [String], _ loginHint: String) async throws -> Tokens
        var signedInEmail: @Sendable (_ accessToken: String) async throws -> String
        var saveRefreshToken: @Sendable (_ token: String, _ accountId: String) throws -> Void
    }

    /// Asks Google for the permission, for `accountId` only, on an explicit
    /// user action. The token is kept only when it belongs to that account
    /// and grants the SMTP scope.
    static func request(accountId: String, steps: Steps) async throws {
        let tokens = try await steps.authorize([scope, CalendarScope.identity], accountId)
        let email = try await steps.signedInEmail(tokens.accessToken)
        guard email.caseInsensitiveCompare(accountId) == .orderedSame else {
            throw OpenPGPSendPermissionError.wrongAccount
        }
        guard grantsSMTP(tokens.grantedScopes) else { throw OpenPGPSendPermissionError.notGranted }
        try steps.saveRefreshToken(tokens.refreshToken, accountId)
    }

    /// Whether the account has a saved permission. A Keychain that cannot
    /// be read answers true: the send then fails with the Keychain's own
    /// error instead of asking for a consent that already exists.
    static func isGranted(accountId: String,
                          read: (String) -> KeychainReadResult = { Keychain.read($0) }) -> Bool {
        if case .notFound = read(keychainKey(accountId: accountId)) { return false }
        return true
    }

    /// A fresh access token for one send. Not cached: it is used for one
    /// AUTH command and dropped. A refresh token Google no longer accepts
    /// is forgotten, so the next send asks for the permission again.
    static func accessToken(
        accountId: String,
        read: (String) -> KeychainReadResult = { Keychain.read($0) },
        refresh: (String) async throws -> String = {
            try await OAuthService.refreshAccessToken(refreshToken: $0).token
        },
        forget: (String) -> Void = { Keychain.delete($0) }
    ) async throws -> String {
        let key = keychainKey(accountId: accountId)
        let stored: String
        switch read(key) {
        case .value(let value): stored = value
        case .notFound: throw OpenPGPSendPermissionError.notGranted
        case .unavailable(let status): throw KeychainError.status(status)
        }
        do {
            return try await refresh(stored)
        } catch OAuthError.invalidGrant {
            forget(key)
            throw OpenPGPSendPermissionError.notGranted
        }
    }
}

enum OpenPGPSendPermissionError: LocalizedError, Equatable {
    /// No permission saved, or Google withdrew it.
    case notGranted
    /// The browser consented for another Google account.
    case wrongAccount

    var errorDescription: String? {
        switch self {
        case .notGranted:
            return "DreaMail isn’t allowed to send OpenPGP mail for this account. Allow it, or turn off Sign and Encrypt to send without OpenPGP."
        case .wrongAccount:
            return "Google gave the permission for a different account. Try again and choose this account in the browser."
        }
    }
}

extension OpenPGPSendAuthorization.Steps {
    /// The app's steps: the loopback OAuth flow, userinfo and the Keychain.
    static let live = OpenPGPSendAuthorization.Steps(
        authorize: { scopes, hint in
            let token = try await OAuthService().authorize(scopes: scopes, loginHint: hint)
            guard let refresh = token.refresh_token else {
                throw OAuthError.tokenExchangeFailed("no refresh_token returned")
            }
            return .init(refreshToken: refresh, accessToken: token.access_token,
                         grantedScopes: token.scope)
        },
        signedInEmail: { access in
            var req = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!)
            req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await GoogleHTTP.session.data(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let email = (try? GoogleUserInfo.decode(data))?.email, !email.isEmpty else {
                throw OpenPGPSendPermissionError.notGranted
            }
            return email
        },
        saveRefreshToken: { token, accountId in
            try Keychain.set(token, forKey: OpenPGPSendAuthorization.keychainKey(accountId: accountId))
        })
}
