import Foundation

/// Google's permission to send one account's signed or encrypted messages through
/// Gmail's SMTP server (DEC-104). SMTP with OAuth (XOAUTH2) accepts only
/// the full-mail scope, `https://mail.google.com/`, which the Gmail sign-in
/// does not ask for.
///
/// Desktop apps cannot extend an existing grant (see `CalendarAuthorization`),
/// so this is a second consent with only this scope and its own refresh
/// token, asked for one account at a time: when the user first sends a
/// signed or encrypted message from it, or allows it in Settings.
/// The Gmail sign-in and its token never change; an account that does not
/// sign or encrypt is never asked.
enum SMTPSendAuthorization {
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
    /// With Encrypt on it never suggests sending in clear (DEC-097).
    static func refusedMessage(_ error: Error, encrypting: Bool) -> String {
        let head = "The message was not sent: \(error.localizedDescription)"
        return encrypting ? head : head + " To send it unsigned, turn off Sign."
    }

    /// Under "Remove" in Settings: what removing does, and does not, do.
    static let removeNote = "Forgets the permission on this Mac; to withdraw it from Google, "
        + "use your Google Account’s third-party access page."

    /// The same browser consent, userinfo check and token response as the
    /// Calendar grant (`CalendarAuthorization.Steps`); only where the token
    /// is saved differs.
    typealias Steps = CalendarAuthorization.Steps

    /// Asks Google for the permission, for `accountId` only, on an explicit
    /// user action. The token is kept only when it belongs to that account
    /// and grants the SMTP scope.
    static func request(accountId: String, steps: Steps) async throws {
        let tokens = try await steps.authorize([scope, CalendarScope.identity], accountId)
        let email: String
        do {
            email = try await steps.signedInEmail(tokens.accessToken)
        } catch let error as CalendarError {
            // Its texts name Calendar: said here without it.
            throw SMTPSendPermissionError.accountUnchecked(error)
        }
        guard email.caseInsensitiveCompare(accountId) == .orderedSame else {
            throw SMTPSendPermissionError.wrongAccount
        }
        guard grantsSMTP(tokens.grantedScopes) else { throw SMTPSendPermissionError.notGranted }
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
        case .notFound: throw SMTPSendPermissionError.notGranted
        case .unavailable(let status): throw KeychainError.status(status)
        }
        do {
            return try await refresh(stored)
        } catch OAuthError.invalidGrant {
            forget(key)
            throw SMTPSendPermissionError.notGranted
        }
    }
}

enum SMTPSendPermissionError: LocalizedError, Equatable {
    /// No permission saved, or Google withdrew it.
    case notGranted
    /// The browser consented for another Google account.
    case wrongAccount
    /// Google did not say which account consented (network, 5xx).
    case accountUnchecked(CalendarError)

    var errorDescription: String? {
        switch self {
        case .notGranted:
            return "DreaMail isn’t allowed to send signed or encrypted mail for this account. "
                + "Allow it at the next signed or encrypted send, or in Settings, where your signing keys are."
        case .wrongAccount:
            return "Google recorded the permission for a different Google account, not this one. "
                + "Try again and choose this account in the browser; you can remove the other "
                + "account’s permission on its Google Account third-party access page."
        case .accountUnchecked:
            return "Google didn’t confirm which account gave the permission. Try again."
        }
    }
}

extension SMTPSendAuthorization.Steps {
    /// The app's steps: Calendar's browser consent and userinfo check, with
    /// the token saved under the SMTP key.
    static let openPGPSending = CalendarAuthorization.Steps(
        authorize: CalendarAuthorization.Steps.live.authorize,
        signedInEmail: CalendarAuthorization.Steps.live.signedInEmail,
        saveRefreshToken: { token, accountId in
            try Keychain.set(token, forKey: SMTPSendAuthorization.keychainKey(accountId: accountId))
        })
}
