import Foundation
import SwiftUI
import AppKit
import GRDB

extension MailStore {
    // MARK: - Account lifecycle

    func addAccount(reauthorizing hint: String? = nil) {
        // `make run` / UI tests are deliberately Keychain-free, ad-hoc fixture
        // processes backed by a known database key and isolated directory.
        // Never let real OAuth data cross that boundary; relaunching with
        // DEMO=0 requires stable signing before any real account connects.
        guard !AccountLifecycle.blocksDemoConnect(
            usesFixtureDatabaseKey: AppDatabase.usesFixtureDatabaseKey(
                environment: ProcessInfo.processInfo.environment)) else {
            lastError = AccountLifecycle.demoConnectBlockedMessage
            return
        }
        guard !isShuttingDown, !connectingAccount else { return }
        // Read-only cache (F-02): refuse before OAuth, or the refresh token
        // lands in the Keychain and the account insert then fails, leaving
        // an orphan token for an account the app never shows.
        guard cacheAcceptsWrites() else { return }
        // `[self]`: the task holds the store until sign-in ends, as it did
        // when `self` was captured implicitly; Swift 6.4 wants it spelled out
        // because `store:` below captures it weakly (#ImplicitStrongCapture).
        accountSignInTask = Task { [self] in
            defer { accountSignInTask = nil }
            do {
                let pool = db
                guard let info = try await AccountSignIn.connect(
                    authorize: { try await OAuthService().signIn(loginHint: hint) },
                    profile: { access in
                        var req = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!)
                        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
                        let (data, _) = try await GoogleHTTP.session.data(for: req)
                        let profile = try GoogleUserInfo.decode(data)
                        guard let email = profile.email else { throw URLError(.badServerResponse) }
                        return AccountSignIn.Profile(
                            email: email, name: profile.name, picture: profile.picture)
                    },
                    store: { @MainActor [weak self] refresh, info in
                        guard let self else { return false }
                        // A successful connection replaces the fictional
                        // mailbox. Exit only after OAuth succeeds, so
                        // cancelling sign-in leaves the demo session intact.
                        // An account whose removal has not finished must not
                        // come back with a fresh token.
                        guard !AccountLifecycle.pendingRemovals().contains(info.email) else {
                            throw AccountSignIn.Failure.removalPending
                        }
                        guard !self.demoMode || self.exitDemoMode() else { return false }
                        // Read before the token is stored: on a failed write,
                        // a new account's token goes again; a reauthorized
                        // account keeps its row and the new token, and stays
                        // flagged for reauthorization until a sync succeeds.
                        let isNew = try await pool.read { db in
                            try Account.fetchOne(db, key: info.email) == nil
                        }
                        try Keychain.set(refresh, forKey: "refreshToken.\(info.email)")
                        // The shared client may hold an access token from the
                        // old sign-in (other scopes, or a different grant).
                        await GmailClient.shared(accountEmail: info.email).forgetAccessToken()
                        do {
                            try await pool.write { db in
                                let existing = try Account.fetchOne(db, key: info.email)
                                let account = AccountLifecycle.accountAfterSignIn(
                                    email: info.email, name: info.name, existing: existing)
                                if existing != nil {
                                    try account.update(db)
                                } else {
                                    try account.insert(db)
                                }
                            }
                        } catch {
                            if isNew { Keychain.delete("refreshToken.\(info.email)") }
                            throw error
                        }
                        return true
                    }) else { return }
                accountsNeedingReauth.remove(info.email)
                reloadAccounts()
                // Sign-in already returned the photo URL; fetch it in the
                // background, never holding up the first sync.
                let picture = info.picture
                refreshAccountPhoto(accountId: info.email, force: true) { picture }
                // The account is stored: "Connecting…" ends here (the
                // `defer` above), and the first sync runs as background work.
                startFirstSync(accountId: info.email)
            } catch {
                if !Task.isCancelled { lastError = error.localizedDescription }
            }
        }
    }

    /// Gives up a sign-in still waiting for the browser or the profile.
    /// Nothing is stored: the loopback listener closes and the token, if
    /// any arrived, is dropped. Once the account is being stored, it
    /// finishes (see `AccountSignIn`).
    func cancelAccountSignIn() {
        accountSignInTask?.cancel()
    }

    /// The new account's send-as identities and first sync, tracked per
    /// account so quit and account removal cancel and await it like the
    /// other syncs. Mail appears in the list page by page as it is stored.
    private func startFirstSync(accountId: String) {
        guard !isShuttingDown else { return }
        let previous = firstSyncTasks[accountId]?.task
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            // A reauthorization of an account whose first sync still runs:
            // let that one end, then pass again (the engine coalesces).
            await previous?.value
            guard let self else { return }
            defer {
                if self.firstSyncTasks[accountId]?.id == id {
                    self.firstSyncTasks[accountId] = nil
                }
            }
            guard !Task.isCancelled, !self.isShuttingDown else { return }
            await self.refreshSendIdentities(accountId: accountId)
            await self.refreshGmailSignatures(accountId: accountId, force: true)
            // Own addresses are filtered at rank time. The new primary is
            // already in `ownEmailAddresses` before send-as returns, so
            // setSendIdentities sees no change and would not re-rank.
            self.rerankContacts()
            guard !Task.isCancelled else { return }
            await self.sync(accountId: accountId)
        }
        firstSyncTasks[accountId] = FirstSyncHandle(id: id, task: task)
    }

    func removeAccount(_ id: String) {
        if demoMode, id == DemoSeed.account {
            _ = exitDemoMode()
            return
        }
        // Read-only cache (F-02): refuse before anything changes, so the
        // removal cannot fail halfway on a cache that refuses every write.
        guard cacheAcceptsWrites() else { return }
        // A sign-in still running could store this account again after the
        // purge (a reauthorization of it): finish or cancel it first.
        guard !connectingAccount else {
            lastError = AccountLifecycle.removalWhileConnectingMessage
            return
        }
        // Marked now, not after the sync is cancelled: a sign-in of this
        // address in that window must already see the removal (it refuses
        // a pending one). Idempotent; a failed purge clears it again.
        AccountLifecycle.markRemovalPending(id)
        let pool = db
        // Stop the account's sync first: a pass still running would write
        // rows for an account that is being deleted. Drop the account from
        // `accounts` now so late sync errors, reauth requests and attachment
        // downloads for it are ignored (see `isKnownAccount`).
        let engine = engines[id]
        // The first sync of an account added moments ago: cancelled now,
        // awaited below with the engine's pass.
        let firstSync = firstSyncTasks.removeValue(forKey: id)?.task
        firstSync?.cancel()
        // An older-mail page (DEC-124) runs outside the pass: stopped too.
        let olderMailFetch = stopOlderMailFetch()
        // Taken now: the snooze release runs after the purge, with the
        // sign-in still in the Keychain until `removeOutsideDatabase`.
        let gmail = client(for: id)
        let reachable = !isOffline
        accounts.removeAll { $0.id == id }
        // DEC-019: its edits recorded for a running backfill leave memory
        // (after the account left `accounts`: no new edit is recorded for
        // it; again after the purge, below), and its backlog date.
        LocalThreadEdits.shared.forget(accountId: id)
        calendarInviteCache.forget(accountId: id)
        newMailNotifications.forgetBacklog(accountId: id)
        lastMailNotification[id] = nil
        forgetAccountPhoto(id)
        forgetSignatureSettingsAccount(id)
        signatureSync[id] = nil
        // OpenPGP passphrase and results of the account leave memory.
        openPGP.forget(accountId: id)
        // DEC-019: the account's Gmail filters leave memory with it.
        filterCache.forget(account: id)
        syncHealth.forget(account: id)
        lastSyncError[id] = nil
        // Same for the Google Calendar integration's memory of it (again
        // after the purge, below).
        forgetCalendar(accountId: id)
        forgetChat(accountId: id)
        forgetContacts(accountId: id)
        forgetDrive(accountId: id)
        leaveScope(ofRemovedAccount: id)
        PendingLabelColorEdits.shared.forgetAccount(id)
        Task { @MainActor [weak self] in
            await engine?.cancelSync()
            await firstSync?.value
            await olderMailFetch?.value
            // The database purge comes first because it is the step that can
            // fail. On failure nothing irreversible has happened yet: the
            // sign-in, notifications and attachment copies are still there,
            // the account comes back on reload, and the user is told. The
            // account row and its queued edits, offline drafts, scheduled
            // sends, triage rows, saved views and Ask AI chats go in one
            // transaction. Then the account's DreaMail snoozes go back to
            // Gmail's Inbox (they would stay archived for good), within a
            // short deadline, before the sign-in is deleted.
            let outcome = await AccountLifecycle.runRemoval(
                markPending: { AccountLifecycle.markRemovalPending(id) },
                purge: {
                    try await pool.write { db in
                        try AccountLifecycle.purgeAccountReturningSnoozes(db, id: id)
                    }
                },
                clearPending: { AccountLifecycle.clearRemovalPending(id) },
                release: { snoozed in
                    await SnoozeRelease.release(snoozed, reachable: reachable) {
                        try await gmail.modifyThread(id: $0, add: ["INBOX"])
                    }
                },
                removeOutside: { await Self.removeOutsideDatabase(accountId: id) })
            guard case .removed(let notReleased) = outcome else {
                guard let self, !self.isShuttingDown else { return }
                self.reloadAccounts()
                self.lastError = AccountLifecycle.removalFailedMessage
                return
            }
            // After the Keychain delete: the next token request finds no
            // refresh token and fails, instead of reusing the cached one.
            await GmailClient.shared(accountEmail: id).forgetAccessToken()
            // And again for Calendar, now that its rows and token are gone:
            // a check that reloaded them between the first forget and the
            // purge leaves nothing behind.
            self?.forgetCalendar(accountId: id)
            self?.forgetChat(accountId: id)
            self?.forgetContacts(accountId: id)
            self?.forgetDrive(accountId: id)
            LocalThreadEdits.shared.forget(accountId: id)
            // The purge zeroed the account's rows in their pages
            // (secure_delete); fold those pages out of the WAL and truncate it
            // now rather than in a few seconds. A reader holding the log makes
            // this a partial pass; the scrub the purge scheduled retries.
            _ = await Task.detached(priority: .utility) {
                AppDatabase.shared.checkpoint()
            }.value
            guard let self, !self.isShuttingDown else { return }
            // Recent searches are not tagged by account; any of them may be
            // about this one's mail.
            self.clearRecentSearches()
            // A chat open in the panel may have been deleted with the account;
            // its transcript must not stay on screen or in memory.
            await self.askAIController?.discardConversationIfPurged(removedAccount: id)
            // The account's mail cascades away with it; any payload cached for
            // one of its conversations must not outlive the rows behind it.
            self.applyThreadContentChange(.everything)
            self.engines[id] = nil
            self.clients[id] = nil
            self.accountsNeedingReauth.remove(id)
            self.reloadAccounts()
            self.sendIdentities.removeAll { $0.accountId == id }
            self.reloadThreads()
            // The Scheduled, Outbox and encrypted draft lists held rows
            // for this account.
            self.reloadScheduledSends()
            self.reloadLocalDrafts()
            self.reloadEncryptedDrafts()
            // Its signatures cascaded away with it.
            self.reloadSignatures()
            // Own-address set changed — drop the weight map and re-mine.
            self.rebuildContacts(forceFull: true)
            await self.reloadPendingThreadOpCount()
            if let note = SnoozeRelease.notReleasedMessage(notReleased) {
                self.lastError = note
            }
        }
    }

    /// Launch-time cleanup of what an interrupted or partly failed removal
    /// left behind (F-04): rows a late write (an open composer, an in-flight
    /// edit or triage result) stored after its account's purge, removals
    /// whose purge committed but whose sign-in, notifications or copies were
    /// not deleted yet, and attachment folders of accounts that are gone.
    ///
    /// Which accounts exist is read here, in the same transaction as the row
    /// purge, never taken from an in-memory list: a failed read sweeps
    /// nothing, rather than taking every account for removed.
    func sweepRemovedAccountResidueOnce() {
        guard !Self.residueSwept else { return }
        Self.residueSwept = true
        // Not a database write, so also on a read-only cache.
        LegacyHTTPCache.retire()
        // From here on, a deleted message's copies outside the database go
        // with it (the scrub after each deletion drains the queue).
        AppDatabase.shared.deletedMessageHandler = Self.removeOutsideDatabase(deletedMail:)
        // A fictional mailbox lists none of the real accounts or keys: the
        // sweep would take them all for removed (sign-ins, OpenPGP secret
        // keys, attachment copies of the Debug app under `make demo`).
        guard AccountLifecycle.sweepsLaunchResidue(environment: ProcessInfo.processInfo.environment)
        else { return }
        guard cacheAcceptsWrites(silent: true) else { return }
        AppDatabase.shared.scheduleScrub()
        let pool = db
        let pending = AccountLifecycle.pendingRemovals()
        Task { @MainActor in
            typealias Sweep = (live: [String], removals: (finish: [String], stale: [String]),
                               cached: [String: Set<String>])
            guard let result = try? await pool.write({ db -> Sweep in
                try AccountLifecycle.purgeOrphanRows(db)
                let live = try AccountLifecycle.liveAccountIds(db)
                return (live: live,
                        removals: try AccountLifecycle.removalsToFinish(db, pending: pending),
                        cached: try AttachmentCache.cachedMessageFolders(db, accounts: live))
            }) else { return }
            for id in result.removals.stale { AccountLifecycle.clearRemovalPending(id) }
            for id in result.removals.finish { await Self.removeOutsideDatabase(accountId: id) }
            // OpenPGP secret keys whose row is gone (a delete cut short).
            await PGPCenter.sweepSecretKeys(database: pool)
            let (live, cached) = (result.live, result.cached)
            _ = await Task.detached(priority: .utility) {
                AttachmentCache.removeOrphans(liveAccounts: live)
                // Copies of messages deleted before the queue existed, or
                // while the handler was not set yet.
                for (account, keep) in cached {
                    AttachmentCache.removeMessages(ofAccount: account, keeping: keep)
                }
            }.value
        }
    }

    /// The copies kept outside the database of what was deleted from it:
    /// the attachment copies of messages that are gone, and the
    /// notifications of threads with no message left.
    nonisolated private static func removeOutsideDatabase(
        deletedMail removal: DeletedMessageResidue.Removal
    ) {
        for message in removal.messages {
            AttachmentCache.removeMessage(accountId: message.accountId, gmailMessageId: message.gmailId)
        }
        Notifier.removeNotifications(withIdentifiers: removal.threads.flatMap {
            NotificationContent.threadIdentifiers(accountId: $0.accountId, threadId: $0.threadId)
        })
    }

    private static var residueSwept = false

    /// Everything of a purged account outside the database (F-04): the
    /// sign-ins (Gmail, Calendar, Chat, Contacts, SMTP and Drive), its preferences, notifications and
    /// attachment copies. Then the removal is no longer pending. A copy a failed delete leaves goes
    /// at the next launch (`sweepRemovedAccountResidueOnce`).
    private static func removeOutsideDatabase(accountId id: String) async {
        Keychain.delete("refreshToken.\(id)")
        Keychain.delete(CalendarAuthorization.keychainKey(accountId: id))
        Keychain.delete(ChatAuthorization.keychainKey(accountId: id))
        Keychain.delete(ContactsAuthorization.keychainKey(accountId: id))
        Keychain.delete(SMTPSendAuthorization.keychainKey(accountId: id))
        Keychain.delete(DriveAuthorization.keychainKey(accountId: id))
        // DEC-019: its OpenPGP secret keys (the certificates went with the
        // database purge).
        PGPCenter.removeSecretKeys(accountId: id)
        AccountLifecycle.clearAccountDefaults(accountId: id)
        Notifier.removeNotifications(forAccount: id)
        _ = await Task.detached(priority: .utility) {
            AttachmentCache.removeAccount(id)
        }.value
        AccountLifecycle.clearRemovalPending(id)
    }

    /// Nothing may stay scoped to an account that no longer exists: the
    /// list would be empty, the switcher would still name the address, and
    /// the dock badge would count nothing.
    private func leaveScope(ofRemovedAccount id: String) {
        let viewAccount: String?
        switch selectedView {
        case .account(let account), .label(let account, _, _):
            viewAccount = account
        case .saved(let viewId, _):
            viewAccount = savedViews.first { $0.id == viewId }?.accountId
        default:
            viewAccount = nil
        }
        if AccountLifecycle.viewIsScopedToRemovedAccount(viewAccount: viewAccount, removed: id) {
            selectedView = .inbox
        }
        // DEC-019: every remembered view of it leaves memory, before the
        // switch below could restore one (its saved views and labels are
        // still loaded until the purge ends).
        sidebarSelections.forget(
            account: id,
            savedViewIds: Set(savedViews.filter { $0.accountId == id }.compactMap(\.id)))
        if AccountLifecycle.activeAccountAfterRemoval(active: activeAccountId, removed: id)
            != activeAccountId {
            setActiveAccount(nil)
        }
        let badgeRaw = Self.badgeScope.rawValue
        if AccountLifecycle.badgeScopeRawAfterRemoval(raw: badgeRaw, removed: id) != badgeRaw {
            // The reload at the end of `removeAccount` recounts the badge.
            Self.badgeScope = .all
        }
    }

    /// - Parameter interactive: The failure came from a sync the user asked
    ///   for. Background and follow-up failures raise the banner only the
    ///   first time (see `AccountLifecycle.presentsReauthBanner`).
    func requireReauthorization(for accountID: String, interactive: Bool = false) {
        // A sync that ends after its account was removed must not bring the
        // account back as a reauthorization request.
        guard isKnownAccount(accountID) else { return }
        let newlyFlagged = accountsNeedingReauth.insert(accountID).inserted
        guard AccountLifecycle.presentsReauthBanner(
            newlyFlagged: newlyFlagged, interactive: interactive) else { return }
        presentedError = ErrorRecovery.reauthorizationRequired(for: accountID)
    }

    /// Record a sync failure banner and remember which account set it so a
    /// later success for that account can clear it without wiping send errors.
    func setSyncFailureError(_ message: String, accountId: String) {
        guard isKnownAccount(accountId) else { return }
        presentedError = ErrorRecovery.retry(message, accountID: accountId)
    }

    // MARK: - Profile photos

    /// Shows the photos stored in the database for the current accounts.
    /// Runs when the account set changes and after a refresh stores one.
    func loadAccountPhotos() async {
        let pool = db
        let stored = (try? await pool.read { try AccountPhotoRefresher.loadAll($0) }) ?? [:]
        guard !Task.isCancelled, !isShuttingDown else { return }
        let live = Set(accounts.map(\.id))
        let next = stored.filter { live.contains($0.key) }
        loadedPhotoAccountIds = live
        guard next != accountPhotoData else { return }
        accountPhotoData = next
        accountPhotos = next.compactMapValues { NSImage(data: $0) }
    }

    /// Tracked like the other database tasks, so quit cancels and awaits it.
    func scheduleAccountPhotoLoad() {
        photoLoadTask?.cancel()
        photoLoadTask = Task { [weak self] in await self?.loadAccountPhotos() }
    }

    /// Removal: stop the account's refresh and drop its photo from memory.
    func forgetAccountPhoto(_ accountId: String) {
        photoRefreshTasks.removeValue(forKey: accountId)?.task.cancel()
        photoNextCheck[accountId] = nil
        accountPhotoData[accountId] = nil
        if accountPhotos[accountId] != nil { accountPhotos[accountId] = nil }
        loadedPhotoAccountIds.remove(accountId)
    }

    /// Post-sync entry point. Checked in memory first, so an idle sync makes
    /// no database read and starts no task until the account's next refresh
    /// is due (a day, or an hour after a failure with no photo yet).
    func refreshAccountPhotoIfDue(accountId: String) {
        if let next = photoNextCheck[accountId], Date() < next { return }
        refreshAccountPhoto(accountId: accountId, force: false)
    }

    /// Fetches the account's own Google profile photo in the background and
    /// stores it with the account. `force` is sign-in or the Settings
    /// command; `picture` is the URL sign-in already has (otherwise it comes
    /// from userinfo). Silent on failure: the stored photo, or the initial
    /// disc, stays. The task is tracked: quit and account removal cancel it.
    func refreshAccountPhoto(accountId: String, force: Bool,
                             picture: (@Sendable () async throws -> String?)? = nil) {
        guard !isShuttingDown, isKnownAccount(accountId) else { return }
        let previous = photoRefreshTasks[accountId]?.task
        // A refresh already running covers a due check. A forced one waits
        // for it and then runs, so sign-in or the Settings command is not
        // lost behind a routine check.
        if previous != nil, !force { return }
        let client = client(for: accountId)
        // Demo and fixture processes (`make run`, UI tests) make no request.
        let offline = demoMode || AppDatabase.usesFixtureDatabaseKey(
            environment: ProcessInfo.processInfo.environment)
        let refresher = AccountPhotoRefresher(db: db, isDemo: { offline })
        let id = UUID()
        let task = Task(priority: .utility) { [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            let result = await refresher.refreshScheduling(accountId: accountId, force: force) {
                if let picture { return try await picture() }
                return try await client.userInfo().picture
            }
            await self?.finishAccountPhotoRefresh(accountId: accountId, id: id, result: result)
        }
        photoRefreshTasks[accountId] = AccountPhotoRefreshHandle(id: id, task: task)
    }

    private func finishAccountPhotoRefresh(accountId: String, id: UUID,
                                           result: AccountPhotoRefresher.Result) async {
        if photoRefreshTasks[accountId]?.id == id { photoRefreshTasks[accountId] = nil }
        guard !isShuttingDown, isKnownAccount(accountId) else { return }
        photoNextCheck[accountId] = result.nextDue ?? .distantFuture
        if case .stored = result.outcome { await loadAccountPhotos() }
    }

    /// True while `accountId` is still in `accounts`. Late results for a
    /// removed account are ignored.
    func isKnownAccount(_ accountId: String) -> Bool {
        accounts.contains { $0.id == accountId }
    }

    func clearSyncFailureErrorIfNeeded(for accountId: String) {
        guard presentedError?.accountID == accountId else { return }
        lastError = nil
    }
}
