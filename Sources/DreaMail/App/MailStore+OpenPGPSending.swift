import Foundation

/// OpenPGP messages go out through Gmail's SMTP server (DEC-104): Gmail's
/// API rebuilds a message's MIME before delivering it, which breaks RFC 3156
/// signatures and encrypted messages. Everything else still uses the API.
extension MailStore {
    /// Whether `accountId` has Google's permission to send OpenPGP mail.
    func hasOpenPGPSendPermission(accountId: String) -> Bool {
        OpenPGPSendAuthorization.isGranted(accountId: accountId)
    }

    /// The separate consent in the browser, for this account only, on an
    /// explicit user action (first OpenPGP send, or Settings → OpenPGP).
    func allowOpenPGPSending(accountId: String) async throws {
        try await OpenPGPSendAuthorization.request(accountId: accountId, steps: .live)
    }

    /// Forgets the permission on this Mac. The grant itself stays in the
    /// Google account until the user removes it there, as for Calendar.
    func removeOpenPGPSendPermission(accountId: String) {
        Keychain.delete(OpenPGPSendAuthorization.keychainKey(accountId: accountId))
    }

    /// Sends `raw` as it is from `accountId`'s mailbox over SMTP. A refused
    /// token forgets the permission, so the next send asks for it again.
    func sendOverSMTP(raw: Data, accountId: String) async throws {
        // A message SMTP cannot carry fails here, before any network.
        _ = try GmailSMTP.envelope(of: raw)
        let token = try await OpenPGPSendAuthorization.accessToken(accountId: accountId)
        let transport = try await NWSMTPTransport.connect()
        do {
            try await GmailSMTP.send(raw: raw, user: accountId, accessToken: token, over: transport)
        } catch SMTPError.authenticationFailed {
            removeOpenPGPSendPermission(accountId: accountId)
            throw SMTPError.authenticationFailed
        }
    }

    /// Gmail files a message sent over SMTP in Sent by itself. Waits until
    /// the API lists it (by its Message-ID, with backoff), then syncs, so
    /// the thread, labels and Sent list update as after an API send.
    /// Nothing is inserted: the copy Gmail filed is the only one.
    func adoptSentCopy(messageId: String?, accountId: String) async {
        if let messageId, let query = SendThreading.rfc822MessageIdQuery(messageId) {
            for delay in [1, 2, 4, 8, 16] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                let page = try? await client(for: accountId).listMessages(query: query, maxResults: 1)
                if !(page?.messages ?? []).isEmpty { break }
            }
        }
        await sync(accountId: accountId)
    }
}
