import Foundation

/// The Google Contacts actions of Settings → Accounts and the contacts sync
/// (DEC-145). Each goes through `ContactsIntegration`, the Contacts
/// folder's only door. Nothing is logged.
extension MailStore {
    /// The demo inbox's contacts come from its own integration, over a fake
    /// transport and an in-memory database: never the network.
    var peopleContacts: ContactsIntegration {
        demoMode ? ContactsDemo.integration : .shared
    }

    /// Launch: the cached contacts, for completion before the first sync.
    /// The demo reads its fixed contacts at once.
    func loadPeopleContacts() {
        let people = peopleContacts
        let demo = demoMode
        Task {
            await people.reload()
            if demo { await people.syncIfDue(accountIds: [DemoSeed.account]) }
        }
    }

    /// After each mail sync: an incremental sync of the connected accounts
    /// (`ContactsIntegration.minimumInterval` apart). Never blocks mail.
    func syncPeopleContacts() {
        guard !demoMode, !isShuttingDown else { return }
        let ids = accounts.map(\.id)
        Task { await ContactsIntegration.shared.syncIfDue(accountIds: ids) }
    }

    func connectContacts(accountId: String) async {
        guard !demoMode else { return }
        do {
            if try await ContactsIntegration.shared.connect(accountId: accountId) {
                showNotice("Google Contacts connected for \(accountId)")
            }
        } catch {
            lastError = ContactsIntegration.message(for: error)
        }
    }

    func disconnectContacts(accountId: String) async {
        guard !demoMode else { return }
        do {
            try await ContactsIntegration.shared.disconnect(accountId: accountId)
            showNotice("Google Contacts disconnected for \(accountId)")
        } catch {
            lastError = ContactsIntegration.message(for: error)
        }
    }

    /// DEC-161: a message cached before v99 recorded its DMARC pass but not
    /// the domain; when it is shown and its sender has a contact photo, one
    /// `format=metadata` read (headers only) stores that domain. Once per
    /// message (a failure is not retried this session); until known, the
    /// photo stays off (fail closed). The same read stores the BIMI domain
    /// of a message cached before v105 (DEC-207).
    func backfillSenderAuthDomain(_ message: Message) async {
        guard !demoMode, message.senderAuth == true,
              (message.senderAuthDomain ?? senderAuthDomains[message.id]) == nil
                || (message.senderBimiDomain ?? senderBimiDomains[message.id]) == nil,
              senderAuthBackfills.insert(message.id).inserted else { return }
        guard let fetched = try? await client(for: message.accountId)
            .getMessage(id: message.gmailId, format: "metadata") else { return }
        let stored = try? await db.write {
            (try MessageAvatar.storeSenderAuthDomain($0, messageId: message.id, from: fetched),
             try MessageAvatar.storeSenderBimiDomain($0, messageId: message.id, from: fetched))
        }
        if let auth = stored?.0 { senderAuthDomains[message.id] = auth }
        if let bimi = stored?.1 { senderBimiDomains[message.id] = bimi }
    }

    /// Account removal: the integration's memory of the account goes with
    /// it (DEC-019). The rows and the Keychain token go with the purge.
    func forgetContacts(accountId: String) {
        Task { await ContactsIntegration.shared.forget(accountId: accountId) }
    }
}
