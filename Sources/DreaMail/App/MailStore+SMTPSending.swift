import Foundation

/// signed or encrypted messages go out through Gmail's SMTP server (DEC-104): Gmail's
/// API rebuilds a message's MIME before delivering it, which breaks RFC 3156
/// signatures and encrypted messages. Everything else still uses the API.
extension MailStore {
    /// Whether `accountId` has Google's permission to send signed or encrypted mail.
    func hasOpenPGPSendPermission(accountId: String) -> Bool {
        SMTPSendAuthorization.isGranted(accountId: accountId)
    }

    /// The separate consent in the browser, for this account only, on an
    /// explicit user action (first signed or encrypted send, or Settings).
    func allowOpenPGPSending(accountId: String) async throws {
        try await SMTPSendAuthorization.request(accountId: accountId, steps: .openPGPSending)
    }

    /// Forgets the permission on this Mac. The grant itself stays in the
    /// Google account until the user removes it there, as for Calendar.
    func removeOpenPGPSendPermission(accountId: String) {
        Keychain.delete(SMTPSendAuthorization.keychainKey(accountId: accountId))
    }

    /// Sends `raw` as it is from `accountId`'s mailbox over SMTP. A refused
    /// token forgets the permission, so the next send asks for it again.
    func sendOverSMTP(raw: Data, accountId: String, messageId: String?) async throws {
        // A message SMTP cannot carry fails here, before any network.
        _ = try GmailSMTP.envelope(of: raw)
        let token = try await SMTPSendAuthorization.accessToken(accountId: accountId)
        let transport = try await NWSMTPTransport.connect()
        if let messageId { smtpAttemptAt[messageId] = Date() }
        do {
            try await GmailSMTP.send(raw: raw, user: accountId, accessToken: token, over: transport)
        } catch SMTPError.authenticationFailed {
            removeOpenPGPSendPermission(accountId: accountId)
            throw SMTPError.authenticationFailed
        }
    }

    /// Gmail files a message sent over SMTP in Sent by itself, a moment
    /// later: a short wait, then a sync updates the thread, labels and Sent
    /// list as after an API send. Nothing is inserted: the copy Gmail filed
    /// is the only one.
    func adoptSentCopy(accountId: String) async {
        try? await Task.sleep(for: .seconds(3))
        await sync(accountId: accountId)
    }
}
