import Foundation
import SwiftUI
import AppKit
import GRDB

extension MailStore {
    // MARK: - Sending

    /// A composed message waiting out the undo-send window.
    struct PendingSend {
        /// Gmail API mailbox (OAuth account) — owns the threadId for replies.
        let accountId: String
        /// Address written in From: (primary or send-as of `accountId`).
        /// Empty means the primary (`accountId`).
        var fromEmail: String = ""
        let to: String
        let cc: String
        let bcc: String
        let subject: String
        let body: String
        let replyTo: Message?
        let forward: Bool
        /// Gmail Forward all — restored into the compose banner; HTML upgrade
        /// still re-detects from the body package if this is wrong/missing.
        var forwardAll: Bool = false
        let attachments: [MIMEBuilder.Attachment]
        let replacingDraft: Message?
        /// Stable across the undo window and any offline/scheduled replay.
        var messageId: String = MIMEBuilder.makeMessageID()
        /// How the signature goes out (`ComposeSignatureStyle`); `body`
        /// carries a rendered signature's text block for text/plain.
        /// Nil: none recorded (a row from an earlier build; MCP reads the
        /// draft's own marker instead).
        var signatureStyle: ComposeSignatureStyle? = nil
        /// The final message, already OpenPGP-signed or encrypted before the
        /// undo window started (DEC-097): sent exactly as it is, by the undo
        /// window, a scheduled send or a replay, with no passphrase asked
        /// again. Nil: the message is built from the fields above at send
        /// time.
        var rawMessage: Data? = nil
        /// Whether `rawMessage` was also signed, for undo to restore Sign
        /// as it was. In memory only; nil (a scheduled row) reads as signed.
        var rawMessageSigned: Bool? = nil
        /// The fields above hold the message as written, so it can come
        /// back into compose. False for one read back from an encrypted
        /// scheduled row, which keeps only `rawMessage` (analysis 6.5).
        var restorable = true
        /// The quote decrypted from an encrypted original, as put in: what
        /// turning Encrypt off must remove first once it is back in
        /// compose (plan item 9). In memory only; nil: none.
        var decryptedQuote: String? = nil
        /// The row showing this message in its conversation during the
        /// undo window (`SentEcho`). In memory only; nil: none shown.
        var echo: Message? = nil
        /// Plain text mode: sent as text/plain only, as Gmail does.
        var plainText = false
        /// Gmail label ids put on the sent message (compose "⋮" → Label).
        var labelIds: [String] = []

        /// Effective From identity email.
        var effectiveFromEmail: String {
            fromEmail.isEmpty ? accountId : fromEmail
        }

        var restoredCompose: ComposeRequest {
            ComposeRequest(replyTo: replyTo, forward: forward, forwardAll: forwardAll,
                           editDraft: replacingDraft, restore: self)
        }

        func scheduled(at date: Date) -> ScheduledSend {
            ScheduledSend(
                id: nil, accountId: accountId, fromEmail: effectiveFromEmail,
                toHeader: to, ccHeader: cc,
                bccHeader: bcc, subject: subject, body: body, sendAt: date,
                replyToMessageId: replyTo?.id, forward: forward,
                replacingDraftId: replacingDraft?.id,
                attachmentsJSON: ScheduledSend.encodeAttachments(attachments),
                createdAt: Date(), messageId: messageId,
                signatureStyle: signatureStyle?.storageValue,
                plainText: plainText, labelIds: labelIds.joined(separator: " "),
                rawMessage: rawMessage)
                // Encrypted: only the encrypted bytes are stored.
                .keepingOnlyEncryptedRaw()
        }
    }

    /// Queue a message: it actually sends after `undoSendWindow` unless undone.
    func queueSend(_ pending: PendingSend) {
        guard !demoMode else {
            showNotice("Sending is disabled in the demo inbox")
            return
        }
        // A second send flushes the first immediately — one window at a time.
        if let previous = takePendingSend() {
            Task { await self.performSend(previous) }
        }
        setPendingDraftSuppressed(pending.replacingDraft, suppressed: true)
        var pending = pending
        pending.echo = insertSentEcho(for: pending)
        undoTimer?.invalidate()
        undoTimer = nil
        triageUndo = nil
        let id = UUID()
        let undo = UndoAction(id: id, label: "Sending…") { [weak self] in
            guard self?.sendWindow?.undo.id == id else { return }
            self?.cancelPendingSend()
        }
        let timer = Timer.scheduledTimer(withTimeInterval: Self.undoSendWindow,
                                         repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.sendWindow?.undo.id == id else { return }
                await self.flushPendingSend()
            }
        }
        sendWindow = SendWindow(message: pending, undo: undo, timer: timer)
    }

    /// Gmail's "Send + archive": the conversation replied to is archived
    /// as `e` does (auto-advance included) once its reply is queued. The
    /// send's own Undo stays the toast shown, as in Gmail. Nothing happens
    /// when the message was not queued (the demo inbox).
    func archiveAfterSend(threadId: String, messageId: String) {
        guard sendWindow?.message.messageId == messageId else { return }
        guard let thread = threads.first(where: { $0.id == threadId }) else {
            // shortcut: archives from the list on screen only; a reply sent
            // after switching folders says so instead of loading the thread.
            showNotice("Sent. Archive the conversation from its folder.")
            return
        }
        archive(thread)
        triageUndo = nil
        undoTimer?.invalidate()
        undoTimer = nil
    }

    /// Undo: pull the message back into compose, nothing sent. While the
    /// open card holds encrypted text saved nowhere, undo still sends
    /// nothing, and the message waits to come back until that card closes:
    /// neither is lost.
    func cancelPendingSend() {
        guard let p = takePendingSend() else { return }
        removeSentEcho(p.echo)
        setPendingDraftSuppressed(p.replacingDraft, suppressed: false)
        if composeHoldsUnsavedEncryptedText {
            undoneSendsWaiting.append(p)
            showNotice(PGPComposeEncryption.undoneWaitsNotice)
            return
        }
        composeRequest = p.restoredCompose
    }

    /// Whether `p` may come back into the compose window: not an encrypted
    /// message read back from Scheduled, which keeps only its encrypted
    /// bytes, nor one in a build without OpenPGP, where compose would save
    /// it to Gmail and send it in cleartext.
    private func reopensInCompose(_ p: PendingSend) -> Bool {
        p.restorable
            && PGPComposeEncryption.canReopenInCompose(raw: p.rawMessage, pgpEnabled: PGPFeatures.isEnabled)
    }

    /// `p` as a Scheduled row due now.
    private func insertScheduledNow(_ p: PendingSend) throws {
        let row = p.scheduled(at: Date())
        try db.write { db in
            try AccountLifecycle.requireLiveAccount(db, id: row.accountId)
            try row.insert(db)
        }
    }

    /// Keep `p` in Scheduled, due now, when it can never come back into
    /// compose (encrypted, in a build without OpenPGP): the sweep sends it,
    /// still encrypted, or holds it with its retry backoff, and the user
    /// can send it now or delete it there.
    private func parkInScheduled(_ p: PendingSend) {
        do {
            try insertScheduledNow(p)
        } catch {
            lastError = "Couldn’t keep the unsent message: \(error.localizedDescription)"
            return
        }
        reloadScheduledSends()
        showNotice(PGPComposeEncryption.keptInScheduledNotice)
    }

    /// Send the queued message now (window elapsed, or the app is quitting).
    func flushPendingSend() async {
        guard let p = takePendingSend() else { return }
        await performSend(p)
    }

    private func takePendingSend() -> PendingSend? {
        let window = sendWindow
        window?.timer.invalidate()
        sendWindow = nil
        return window?.message
    }

    private enum SendOutcome {
        case sent
        /// No network: the caller decides where the message waits.
        case deferredOffline
        /// Gmail rejected it; the message is back in compose with the error.
        case failed
        /// Gmail's SMTP server said "later" (4xx) to an OpenPGP message:
        /// it waits in Scheduled and is tried again (DEC-104).
        case deferredRetry
    }

    /// Undo window elapsed. Offline, the message moves to the Scheduled list
    /// as "waiting for connection" and goes out on reconnect — the composer
    /// does not reopen with an error the user can do nothing about.
    private func performSend(_ p: PendingSend) async {
        let outcome = await attemptSend(p)
        // Not sent: it must not stay looking sent in its conversation.
        if outcome != .sent { removeSentEcho(p.echo) }
        switch outcome {
        case .sent, .failed:
            break
        case .deferredOffline:
            queueSendForReconnect(p)
        case .deferredRetry:
            queueSendForReconnect(p, notice: Self.smtpRetryNotice)
        }
    }

    private func attemptSend(_ p: PendingSend) async -> SendOutcome {
        do {
            try await deliver(p)
            return .sent
        } catch {
            if OfflinePolicy.shouldDefer(error) {
                isOffline = true
                return .deferredOffline
            }
            // A 4xx, or a broken exchange after the message was handed
            // over: kept in Scheduled, whose sweep checks Sent before any
            // new try. Never back into compose, where it could go twice.
            if let smtp = error as? SMTPError, smtp.isTemporary || smtp == .outcomeUnknown {
                return .deferredRetry
            }
            restoreFailedSend(p, error: error)
            return .failed
        }
    }

    /// Hand `p` to Gmail. Throws with nothing changed locally, so the caller
    /// decides where an unsent message waits.
    private func deliver(_ p: PendingSend) async throws {
        let sentId = try await send(from: p.accountId, fromEmail: p.effectiveFromEmail,
                                    to: p.to, cc: p.cc, bcc: p.bcc,
                                    subject: p.subject, body: p.body, replyTo: p.replyTo,
                                    forward: p.forward,
                                    attachments: p.attachments, replacingDraft: p.replacingDraft,
                                    messageId: p.messageId, signatureStyle: p.signatureStyle,
                                    plainText: p.plainText,
                                    rawMessage: p.rawMessage, replacingEcho: p.echo)
        if !p.labelIds.isEmpty {
            // Not awaited: the message is sent, a failed label is only said.
            Task { await self.labelSentMessage(p, gmailId: sentId) }
        }
        isOffline = false
        setPendingDraftSuppressed(p.replacingDraft, suppressed: false)
        showNotice("Sent")
    }

    /// Bring a message Gmail would not take back into compose so nothing is
    /// lost. Replaces whatever the compose card holds — callers that can
    /// fail in the background must check the card is free first.
    private func restoreFailedSend(_ p: PendingSend, error: Error) {
        setPendingDraftSuppressed(p.replacingDraft, suppressed: false)
        lastError = "Send failed: \(error.localizedDescription)"
        // An encrypted message without OpenPGP in this build can never
        // come back into compose: kept in Scheduled. A card holding
        // encrypted text saved nowhere: the message waits, as on undo, and
        // opens when that card closes (nothing written, nothing resent).
        guard reopensInCompose(p) else { return parkInScheduled(p) }
        if composeHoldsUnsavedEncryptedText {
            undoneSendsWaiting.append(p)
            showNotice(PGPComposeEncryption.undoneWaitsNotice)
            return
        }
        composeRequest = p.restoredCompose
    }

    /// Mailbox whose Gmail API actually carries `p` — the same resolution
    /// `send` applies. The sent copy lives there, and an auth failure is
    /// that account's.
    private func apiAccountId(for p: PendingSend) -> String {
        SendIdentityResolver.apiAccountId(
            requested: p.accountId,
            replyAccountId: p.forward ? nil : p.replyTo?.accountId,
            draftAccountId: p.replacingDraft?.accountId)
    }

    /// Park a send that found no network: a scheduled row due *now*, which
    /// the reconnect flush and the poll backstop both pick up.
    private static let smtpRetryNotice = "Not sent yet — DreaMail checks Sent and tries again"

    private func queueSendForReconnect(_ p: PendingSend,
                                       notice: String = OfflinePolicy.queuedSendNotice) {
        do {
            try insertScheduledNow(p)
        } catch {
            restoreFailedSend(p, error: error)
            return
        }
        reloadScheduledSends()
        // The scheduled row now owns this draft until it is sent, edited, or discarded.
        setPendingDraftSuppressed(p.replacingDraft, suppressed: false)
        showNotice(notice)
    }

    /// Update the local visibility before compose opens/closes. The underlying
    /// Gmail draft remains untouched until `send` commits after the Undo window.
    private func setPendingDraftSuppressed(_ draft: Message?, suppressed: Bool) {
        guard let draft else { return }
        if suppressed {
            pendingSendDraftIds.insert(draft.id)
        } else {
            pendingSendDraftIds.remove(draft.id)
        }
        applyDraftSuppression(threadHints: [draft.id: draft.threadId])
    }

    /// Recompute the hidden-draft sets from their two sources: the send in
    /// flight (`pendingSendDraftIds`) and the scheduled rows. Releasing one
    /// source never unhides a draft the other still owns — a message that
    /// went from the undo window to "waiting for connection" stays hidden.
    ///
    /// - Parameter threadHints: draft id → thread id for drafts the caller
    ///   holds in hand. Autosave can pass a fresh stand-in before the next
    ///   sync has inserted that row locally, so the table cannot be asked.
    private func applyDraftSuppression(threadHints: [String: String] = [:]) {
        let wanted = ScheduledDraftSuppression.suppressedDraftIds(
            pendingSendDraftIds: pendingSendDraftIds,
            scheduledDraftIds: scheduledSends.map(\.replacingDraftId))
        var threadByDraft = suppressedDraftThreadByMessageId
        var touchedThreads = Set(threadHints.values)
        for id in ScheduledDraftSuppression.staleThreadEntries(
            suppressed: wanted, threadByDraft: threadByDraft) {
            if let threadId = threadByDraft.removeValue(forKey: id) {
                touchedThreads.insert(threadId)
            }
        }
        let missing = ScheduledDraftSuppression.draftsMissingThread(
            suppressed: wanted, threadByDraft: threadByDraft)
        if !missing.isEmpty {
            var found = threadHints.filter { missing.contains($0.key) }
            let unknown = missing.subtracting(found.keys)
            if !unknown.isEmpty {
                let rows: [Row] = (try? db.read { db in
                    try Row.fetchAll(
                        db,
                        sql: """
                            SELECT id, threadId FROM message
                            WHERE id IN (\(unknown.map { _ in "?" }.joined(separator: ",")))
                            """,
                        arguments: StatementArguments(Array(unknown)))
                }) ?? []
                for row in rows { found[row["id"]] = row["threadId"] }
            }
            for (id, threadId) in found {
                threadByDraft[id] = threadId
                touchedThreads.insert(threadId)
            }
        }
        // Suppression is applied to the payload the repository *returns*, never
        // baked into what it caches, so this invalidates no content revision.
        // Both sets are published — the open pane re-reads off them and hits
        // the same warm entry. Assign only on change: every reload of the
        // scheduled rows comes through here.
        if threadByDraft != suppressedDraftThreadByMessageId {
            suppressedDraftThreadByMessageId = threadByDraft
        }
        if wanted != suppressedDraftMessageIds {
            suppressedDraftMessageIds = wanted
        }
        for threadId in touchedThreads {
            _ = refreshDraftThreadSuppression(threadId)
        }
    }

    /// Drafts is thread-based, but suppression is message-based. Hide a row
    /// only when the thread has drafts and every one is pending; an unrelated
    /// sibling draft must remain reachable during another draft's Undo window.
    private func refreshDraftThreadSuppression(_ threadId: String) -> Bool {
        let draftIds: [String] = (try? db.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT id
                    FROM message
                    WHERE threadId = ?
                      AND (' ' || labelIds || ' ') LIKE '% DRAFT %'
                    """,
                arguments: [threadId])
        }) ?? []
        // Autosave may hand queueSend a fresh draft stand-in before the next
        // mailbox sync has inserted that row locally. Include pending IDs from
        // the in-memory map so a lone fresh draft still hides its Drafts row.
        let pendingDraftIds = suppressedDraftThreadByMessageId.compactMap {
            $0.value == threadId ? $0.key : nil
        }
        let knownDraftIds = Array(Set(draftIds).union(pendingDraftIds))
        let shouldSuppress = PendingDraftVisibility.suppressesThread(
            draftMessageIds: knownDraftIds,
            suppressing: suppressedDraftMessageIds)
        if shouldSuppress {
            return suppressedDraftThreadIds.insert(threadId).inserted
        }
        return suppressedDraftThreadIds.remove(threadId) != nil
    }

    // MARK: - Scheduled sends (send later)


    func reloadScheduledSends() {
        scheduledSends = (try? db.read {
            try ScheduledSend.order(Column("sendAt")).fetchAll($0)
        }) ?? []
        let holds = ScheduledSendPolicy.prune(scheduledSendHolds,
                                              keeping: scheduledSends.compactMap(\.id))
        if holds != scheduledSendHolds { scheduledSendHolds = holds }
        // Each row hides the draft it was composed from; a row that is gone
        // (edited, discarded, sent, restored to compose) releases it.
        applyDraftSuppression()
        armScheduledSendTimer()
    }

    /// The due-sweep is talking to Gmail about this row right now. Pulling
    /// it into compose (or into the undo-send window) at that moment would
    /// let the same message go out twice, so the row actions wait it out.
    private func isScheduledSendInFlight(_ s: ScheduledSend) -> Bool {
        guard let id = s.id, id == scheduledSendInFlightRowId else { return false }
        showNotice("This message is being sent right now")
        return true
    }

    /// Persist a composed message to go out at `date`. Survives relaunch;
    /// anything overdue sends on next launch.
    func scheduleSend(_ p: PendingSend, at date: Date, retiringLocalID: Int64?,
                      retiringEncryptedID: Int64? = nil) -> Bool {
        guard !demoMode else {
            showNotice("Scheduled sending is disabled in the demo inbox")
            return false
        }
        let row = p.scheduled(at: date)
        do {
            try db.write { db in
                try AccountLifecycle.requireLiveAccount(db, id: row.accountId)
                try row.insert(db)
                if let retiringLocalID { _ = try LocalDraft.deleteOne(db, key: retiringLocalID) }
                if let retiringEncryptedID { _ = try EncryptedDraft.deleteOne(db, key: retiringEncryptedID) }
            }
        } catch {
            lastError = "Couldn’t schedule this message: \(error.localizedDescription)"
            return false
        }
        if let retiringLocalID {
            if composingLocalDraftId == retiringLocalID { composingLocalDraftId = nil }
            reloadLocalDrafts()
        }
        if let retiringEncryptedID {
            if composingEncryptedDraftId == retiringEncryptedID { composingEncryptedDraftId = nil }
            reloadEncryptedDrafts()
        }
        reloadScheduledSends()
        // The autosaved draft may not be in the message table yet; hand over
        // its thread so the Drafts row hides as well as the draft card.
        if let draft = p.replacingDraft {
            applyDraftSuppression(threadHints: [draft.id: draft.threadId])
        }
        showNotice("Scheduled — sends \(SendSchedule.describe(date))")
        return true
    }

    /// Pull a scheduled message back into compose (nothing is lost).
    func editScheduledSend(_ s: ScheduledSend) {
        // An encrypted message cannot be edited: only its encrypted bytes
        // are kept (and in a build without OpenPGP compose would save and
        // send it in cleartext). Send now or delete.
        guard PGPComposeEncryption.canReopenInCompose(row: s, pgpEnabled: PGPFeatures.isEnabled) else {
            showNotice(PGPComposeEncryption.cannotEditEncryptedNotice)
            return
        }
        guard composeMayBeReplaced(), takeScheduledSend(s) else { return }
        let p = pendingSend(from: s)
        composeRequest = p.restoredCompose
    }

    /// Skip the wait: goes through the normal undo-send window, except an
    /// encrypted message in a build without OpenPGP, which could not come
    /// back into compose on undo: it goes now, as it is.
    func sendScheduledNow(_ s: ScheduledSend) {
        guard takeScheduledSend(s) else { return }
        let p = pendingSend(from: s)
        guard reopensInCompose(p) else {
            showNotice("Sending…")
            Task { await self.performSend(p) }
            return
        }
        queueSend(p)
    }

    func discardScheduledSend(_ s: ScheduledSend) {
        if takeScheduledSend(s) { showNotice("Scheduled message discarded") }
    }

    /// Only hand off a message after claiming its durable queue row.
    private func takeScheduledSend(_ s: ScheduledSend) -> Bool {
        // Read-only cache (F-02): the row could not be claimed, so neither
        // "Send now", edit nor discard can hand the message off.
        guard !isScheduledSendInFlight(s), let id = s.id,
              cacheAcceptsWrites() else { return false }
        do {
            let removed = try db.write { db in try ScheduledSend.deleteOne(db, key: id) }
            reloadScheduledSends()
            return removed
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    private func pendingSend(from s: ScheduledSend) -> PendingSend {
        // The referenced messages may have been pruned since; threading
        // headers then simply fall away. Bodies live off-row (v24) — use
        // messageBody so ReplyComposer/ForwardComposer can still match the
        // quote and emit Gmail-style HTML.
        let replyTo = s.replyToMessageId.flatMap { messageBody(id: $0) }
        let draft = s.replacingDraftId.flatMap { messageBody(id: $0) }
        let messageId = s.messageId.isEmpty ? MIMEBuilder.makeMessageID() : s.messageId
        if s.messageId.isEmpty, let id = s.id {
            try? db.write { db in
                try db.execute(
                    sql: "UPDATE scheduledSend SET messageId = ? WHERE id = ?",
                    arguments: [messageId, id])
            }
        }
        return PendingSend(accountId: s.accountId, fromEmail: s.effectiveFromEmail,
                           to: s.toHeader, cc: s.ccHeader,
                           bcc: s.bccHeader, subject: s.subject, body: s.body,
                           replyTo: replyTo, forward: s.forward,
                           attachments: s.attachments, replacingDraft: draft,
                           messageId: messageId,
                           signatureStyle: s.signatureStyle.map(ComposeSignatureStyle.init(storageValue:)),
                           rawMessage: s.rawMessage,
                           restorable: !s.holdsEncryptedRaw,
                           plainText: s.plainText,
                           labelIds: s.labelIds.split(separator: " ").map(String.init))
    }

    private func armScheduledSendTimer() {
        scheduledSendTimer?.invalidate()
        scheduledSendTimer = nil
        // A due row stays put when the send found no network (or is held
        // for sign-in / a retry), so the 1s floor would re-arm this timer
        // once a second for as long as that lasts.
        let holds = scheduledSendHolds
        let rows = scheduledSends.map { row in
            (sendAt: row.sendAt, held: row.id.map { holds[$0] != nil } ?? false)
        }
        guard let delay = ScheduledSendPolicy.timerDelay(rows: rows, isOffline: isOffline) else {
            return
        }
        scheduledSendTimer = Timer.scheduledTimer(withTimeInterval: delay,
                                                  repeats: false) { [weak self] _ in
            Task { @MainActor in await self?.fireDueScheduledSends() }
        }
        // Tight: the user chose this send time (see `TimerTolerance`).
        scheduledSendTimer?.tolerance = TimerTolerance.forInterval(
            delay, cap: TimerTolerance.scheduledSendCap)
    }

    /// Send everything whose time has come.
    ///
    /// A row leaves the schedule only when Gmail has the message, or when it
    /// is handed back to a free compose card (`ScheduledSendPolicy`):
    /// - no network: the row stays ("Waiting for connection") and the sweep
    ///   stops — the rest would fail the same way;
    /// - dead sign-in, rate limit, server error: the row stays and the rest
    ///   of that account is skipped, so one account cannot starve another;
    /// - outright rejection: back into compose, unless the card is already
    ///   holding something (a second restore would replace the first and
    ///   lose it) — then the row stays until the card is free.
    ///
    /// Every attempt, including a retry after an ambiguous 5xx or timeout,
    /// first asks Gmail whether the stable Message-ID already arrived.
    func fireDueScheduledSends() async {
        // Read-only cache (F-02): a sent row could not be removed, so the
        // next tick would send the same message again. Also reached from the
        // one-shot send timer and startup, not only the poll.
        guard !demoMode, !isShuttingDown, !scheduledSendFlushInFlight,
              cacheAcceptsWrites(silent: true) else { return }
        scheduledSendFlushInFlight = true
        defer { scheduledSendFlushInFlight = false }
        let due = scheduledSends.filter { $0.sendAt <= Date() }
        guard !due.isEmpty else { return }
        var holds = scheduledSendHolds
        var blockedAccounts: [String: ScheduledSendPolicy.Hold] = [:]
        sweep: for s in due {
            guard !isShuttingDown else { break }
            // `due` is a snapshot; Edit / Send Now / Discard during an
            // earlier row's network call may have taken this one away.
            guard let rowId = s.id,
                  scheduledSends.contains(where: { $0.id == rowId }) else { continue }
            let previous = holds[rowId]
            let now = Date()
            let p = pendingSend(from: s)
            let account = apiAccountId(for: p)
            // An account already known to need sign-in is not asked again:
            // each try would hit Google's token endpoint with a dead token.
            let blocked = accountsNeedingReauth.contains(account)
                ? ScheduledSendPolicy.Hold.signIn : blockedAccounts[account]
            if let blocked {
                holds[rowId] = .next(blocked, previous: previous, now: now)
                continue
            }
            scheduledSendInFlightRowId = rowId
            defer { scheduledSendInFlightRowId = nil }

            var action: ScheduledSendPolicy.Action?
            var failure: Error?
            switch await sentCheck(p) {
            case .sent:
                // An earlier attempt reached Gmail after all. `send` threw
                // before its cleanup, so the draft it replaced is still
                // there and would read as an unsent message.
                _ = try? await db.write { db in try ScheduledSend.deleteOne(db, key: rowId) }
                holds[rowId] = nil
                if let draft = p.replacingDraft {
                    await deleteUnderlyingDraft(draft, silent: true)
                }
                continue
            case .notSent:
                // Gmail may not have filed an SMTP send in Sent yet.
                if p.rawMessage != nil,
                   ScheduledSendPolicy.waitsForSentCopy(lastSMTPAttempt: smtpAttemptAt[p.messageId], now: now) {
                    holds[rowId] = .next(.retry, previous: previous, now: now)
                    continue
                }
            case .unknown(let error):
                failure = error
                action = ScheduledSendPolicy.action(
                    afterSentCheckFailure: error, failingSince: previous?.since, now: now)
            }
            if action == nil {
                do {
                    try await deliver(p)
                    _ = try? await db.write { db in try ScheduledSend.deleteOne(db, key: rowId) }
                    holds[rowId] = nil
                    let detailAccounts = await notificationDetailAccounts()
                    Notifier.notify(NotificationContent.scheduledSent(
                        accountId: s.accountId, rowId: rowId, subject: s.subject,
                        showDetails: detailAccounts.contains(s.accountId)))
                    continue
                } catch {
                    failure = error
                    action = ScheduledSendPolicy.action(
                        // Held in Scheduled, as with an open card, when it
                        // cannot come back into compose.
                        afterSendFailure: error, composeIsOpen: composeRequest != nil || !reopensInCompose(p),
                        failingSince: previous?.since, now: now)
                }
            }
            switch action {
            case .stopSweep:
                isOffline = true
                break sweep
            case .hold(let hold):
                if hold == .signIn { requireReauthorization(for: account) }
                // Banner once per streak, not once per retry.
                if hold == .rejected || hold == .sendPermission, previous?.hold != hold, let failure {
                    lastError = "Scheduled send failed: \(failure.localizedDescription)"
                }
                if hold.blocksAccount { blockedAccounts[account] = hold }
                holds[rowId] = .next(hold, previous: previous, now: now)
            case .restoreToCompose:
                // Compose first, row second: a failed delete leaves a row
                // that is rejected again, never a message that is nowhere.
                if let failure { restoreFailedSend(p, error: failure) }
                _ = try? await db.write { db in try ScheduledSend.deleteOne(db, key: rowId) }
                holds[rowId] = nil
            case nil:
                break
            }
        }
        if holds != scheduledSendHolds { scheduledSendHolds = holds }
        reloadScheduledSends()
    }

    /// Returns the sent message's Gmail id (nil when sent over SMTP).
    @discardableResult
    func send(from accountId: String, fromEmail: String = "",
              to: String, cc: String, bcc: String = "", subject: String,
              body: String, replyTo message: Message? = nil, forward: Bool = false,
              attachments: [MIMEBuilder.Attachment] = [],
              replacingDraft draft: Message? = nil,
              messageId: String? = nil,
              signatureStyle: ComposeSignatureStyle? = nil,
              plainText: Bool = false,
              rawMessage: Data? = nil,
              replacingEcho echo: Message? = nil) async throws -> String? {
        // As Gmail: an entry that is not an address stops the send before
        // anything leaves the Mac (the header would drop it otherwise).
        if let invalid = RecipientCheck.firstInvalid(to: to, cc: cc, bcc: bcc) { throw invalid }
        // For a forward, `message` is the forwarded original: it supplies the
        // HTML body below, but must not thread the send into its conversation.
        let threadParent = forward ? nil : message
        let apiAccountId = SendIdentityResolver.apiAccountId(
            requested: accountId,
            replyAccountId: threadParent?.accountId,
            draftAccountId: draft?.accountId)
        // A signed or encrypted message goes out as it was made: nothing is
        // rebuilt (or changed) after signing or encrypting.
        let raw = PGPComposeSigning.outgoingRaw(signed: rawMessage) {
            let built = outgoingMessage(
                from: accountId, fromEmail: fromEmail, to: to, cc: cc, bcc: bcc,
                subject: subject, body: body, replyTo: message, forward: forward,
                attachments: attachments, replacingDraft: draft,
                messageId: messageId ?? MIMEBuilder.makeMessageID(),
                signatureStyle: signatureStyle, plainText: plainText)
            return MIMEBuilder.build(built.envelope, built.content)
        }
        // A reply keeps its thread; so does a draft that lives in one — but
        // only when the local composite is owned by apiAccountId. Stale /
        // foreign threadIds used to 404 messages.send (compose shows
        // "Send failed: Gmail API error 404").
        let gmailThreadId = SendThreading.apiThreadId(
            localThreadId: SendThreading.localThreadId(
                replyThreadId: threadParent?.threadId,
                draftThreadId: draft?.threadId),
            apiAccountId: apiAccountId)
        // A signed or encrypted message (`rawMessage`, made only by Sign or
        // Encrypt in compose) goes through SMTP, which delivers its bytes
        // as they are; the API would rebuild its MIME (DEC-104). Gmail
        // threads it by its In-Reply-To and References headers.
        var sent: GMessageList.Ref?
        if rawMessage != nil {
            try await sendOverSMTP(raw: raw, accountId: apiAccountId, messageId: messageId)
        } else {
            let gmail = client(for: apiAccountId)
            do {
                sent = try await gmail.send(raw: raw, threadId: gmailThreadId)
            } catch {
                // Thread gone on the server (deleted draft-only conversation,
                // pruned history, etc.): still deliver as a new conversation.
                guard gmailThreadId != nil, SendThreading.isNotFound(error) else { throw error }
                sent = try await gmail.send(raw: raw, threadId: nil)
            }
        }
        if let draft { await deleteUnderlyingDraft(draft, silent: true) }
        // Before the sync starts: it must find the stored message, never
        // the echo beside it.
        if let echo { await adoptSentMessage(sent, accountId: apiAccountId, replacingEcho: echo) }
        // Not awaited: a sync pass can queue behind a long one, and the
        // caller must drop its scheduled/outbox row the moment Gmail has
        // the message, or a quit in between would send it again.
        if rawMessage != nil {
            Task { await self.adoptSentCopy(accountId: apiAccountId) }
        } else {
            Task { await self.sync(accountId: apiAccountId) }
        }
        return sent?.id
    }

    /// Puts the labels picked in compose on the sent message, as Gmail
    /// does. A message that went over SMTP (OpenPGP) has no id from the
    /// send: it is looked up by its Message-ID.
    private func labelSentMessage(_ p: PendingSend, gmailId: String?) async {
        let account = apiAccountId(for: p)
        let gmail = client(for: account)
        do {
            var id = gmailId
            // Gmail indexes an SMTP send after a few seconds (`adoptSentCopy`).
            if let query = SendThreading.rfc822MessageIdQuery(p.messageId) {
                for _ in 0..<4 where id == nil {
                    try await Task.sleep(for: .seconds(3))
                    id = try await gmail.listMessages(query: query, maxResults: 1).messages?.first?.id
                }
            }
            guard let id else {
                lastError = "Sent, but the labels couldn’t be added: the sent message wasn’t found yet"
                return
            }
            try await gmail.modifyMessage(id: id, add: p.labelIds)
            await sync(accountId: account)
        } catch {
            lastError = "Sent, but the labels couldn’t be added: \(error.localizedDescription)"
        }
    }

    /// The message `send` builds from these fields, as envelope and
    /// content: the plain send joins them (`MIMEBuilder.build`), signing
    /// signs the content and wraps it (`signedRawMessage`).
    private func outgoingMessage(from accountId: String, fromEmail: String,
                                 to: String, cc: String, bcc: String, subject: String,
                                 body: String, replyTo message: Message?, forward: Bool,
                                 attachments: [MIMEBuilder.Attachment],
                                 replacingDraft draft: Message?, messageId: String,
                                 signatureStyle: ComposeSignatureStyle?, plainText: Bool = false)
        -> (envelope: MIMEBuilder.Envelope, content: MIMEBuilder.Content,
            apiAccountId: String, identityEmail: String) {
        let threadParent = forward ? nil : message
        // Replies must send through the mailbox that owns the thread.
        // A mismatched From account used to pass a foreign threadId → Gmail 404.
        // Brand-new mail (even with an autosave draft on another mailbox)
        // honors `accountId` so a From change is not rewritten to the
        // original mailbox's default send-as.
        let apiAccountId = SendIdentityResolver.apiAccountId(
            requested: accountId,
            replyAccountId: threadParent?.accountId,
            draftAccountId: draft?.accountId)
        let identityEmail = fromEmail.isEmpty ? apiAccountId : fromEmail
        // No style given (a draft sent as it is): the one the draft was
        // saved with; none recorded anywhere is an earlier build's (#79).
        let style = signatureStyle ?? ComposeSignature.markedStyle(in: draft?.bodyHTML) ?? .legacy
        let bodyHTML = htmlAlternative(body: body,
                                       forwardOf: forward ? message : nil,
                                       replyTo: forward ? nil : message,
                                       draft: draft, accountId: accountId,
                                       signatureStyle: style)
        let envelope = MIMEBuilder.Envelope(
            from: fromHeader(accountId: apiAccountId, fromEmail: identityEmail),
            to: to, cc: cc, bcc: bcc, subject: subject,
            inReplyTo: threadParent?.messageIdHeader,
            references: threadParent?.referencesHeader ?? draft?.referencesHeader,
            messageId: messageId)
        // text/plain as Gmail writes it (`label <url>`, `*bold*`, no other
        // markers); the HTML part keeps the formatting. Drafts keep the
        // Markdown (`saveDraft`): they reopen from it.
        // Plain text mode: text/plain only, as Gmail sends it.
        let content = MIMEBuilder.Content(bodyText: Markdown.sentPlainText(body, emphasis: plainText ? "" : "*"),
                                          bodyHTML: plainText ? nil : bodyHTML, attachments: attachments)
        return (envelope, content, apiAccountId, identityEmail)
    }

    /// `p` as an OpenPGP-signed message (RFC 3156), built and signed now,
    /// before the undo window starts, with the key of the address it is
    /// sent from (DEC-097). `passphrase` nil: the one remembered for
    /// signing, if still fresh. Throws, with nothing sent or stored, when
    /// it cannot be signed; the caller keeps the message in compose.
    func signedRawMessage(for p: PendingSend, passphrase: Data?) async throws -> Data {
        let built = outgoingMessage(
            from: p.accountId, fromEmail: p.effectiveFromEmail, to: p.to, cc: p.cc, bcc: p.bcc,
            subject: p.subject, body: p.body, replyTo: p.replyTo, forward: p.forward,
            attachments: p.attachments, replacingDraft: p.replacingDraft,
            messageId: p.messageId, signatureStyle: p.signatureStyle, plainText: p.plainText)
        return try await openPGP.signedMessage(built.envelope, built.content,
                                               accountId: built.apiAccountId,
                                               address: built.identityEmail,
                                               passphrase: passphrase)
    }

    /// `p` as an OpenPGP-encrypted message (RFC 3156), built and encrypted
    /// now, before the undo window starts, to its To and Cc recipients and
    /// the sender, and with `sign` signed inside by the key of the address
    /// it is sent from (DEC-097). `passphrase` (for `sign`) nil: the one
    /// remembered for signing. Throws, with nothing sent or stored, when it
    /// cannot be encrypted (a recipient without a usable key, any Bcc); the
    /// caller keeps the message in compose and never sends it unencrypted.
    func encryptedRawMessage(for p: PendingSend, sign: Bool, passphrase: Data?) async throws -> Data {
        let built = outgoingMessage(
            from: p.accountId, fromEmail: p.effectiveFromEmail, to: p.to, cc: p.cc, bcc: p.bcc,
            subject: p.subject, body: p.body, replyTo: p.replyTo, forward: p.forward,
            attachments: p.attachments, replacingDraft: p.replacingDraft,
            messageId: p.messageId, signatureStyle: p.signatureStyle, plainText: p.plainText)
        return try await openPGP.encryptedMessage(built.envelope, built.content,
                                                  accountId: built.apiAccountId,
                                                  address: built.identityEmail,
                                                  sign: sign, passphrase: passphrase)
    }

    private enum SentCheck {
        case sent
        case notSent
        /// The lookup itself failed; whether Gmail has the message is unknown.
        case unknown(Error)
    }

    /// A send timeout (or 5xx) is ambiguous: Gmail may have accepted the
    /// message while the client saw a failure. Search by the stable RFC id
    /// before replaying a persisted send. A lookup that fails is reported
    /// as such — treating it as "not sent" is how a retry becomes a
    /// duplicate (`ScheduledSendPolicy.action(afterSentCheckFailure:)`).
    private func sentCheck(_ pending: PendingSend) async -> SentCheck {
        guard let query = SendThreading.rfc822MessageIdQuery(pending.messageId) else {
            return .notSent
        }
        do {
            // The mailbox `send` used, which for a reply is the thread's
            // owner and not necessarily `pending.accountId`.
            let page = try await client(for: apiAccountId(for: pending)).listMessages(
                query: query, maxResults: 1)
            return (page.messages ?? []).isEmpty ? .notSent : .sent
        } catch {
            return .unknown(error)
        }
    }

    /// HTML alternative for an outgoing message:
    /// 1. Untouched forward quote → original HTML under user text
    /// 2. Untouched reply quote → Gmail-style gmail_quote + original HTML
    /// 3. Unedited draft body → preserved draft HTML
    /// 4. Signature, no quote → authored text + `gmail_signature` block
    /// 5. Markdown body → rendered HTML (bold, headers, math, lists, …)
    /// 6. Otherwise → ComposeLinks linkification (markdown links + bare URLs)
    ///
    /// Forward single vs Forward-all is resolved by
    /// `ForwardComposer.matchHTMLUpgrade` (all-package first — see that
    /// method; drafts are excluded from Forward-all). Replies use
    /// `ReplyComposer` so nested history isn't re-markdown'd as `>` lines.
    ///
    /// Then the signature's look by `signatureStyle` (`OutgoingHTML.build`);
    /// a draft records the style on its signature block.
    private func htmlAlternative(body: String, forwardOf original: Message?,
                                 replyTo replyParent: Message? = nil,
                                 draft: Message?, accountId: String,
                                 signatureStyle: ComposeSignatureStyle,
                                 marksDraft: Bool = false) -> String? {
        // An encrypted message is quoted from its decrypted text, which the
        // body already carries: Gmail's copy of it (the ciphertext) is never
        // rebuilt into the HTML part (analysis 5.1). Not as the original,
        // and not as a turn of a forwarded conversation.
        let thread = (original.map { messages(inThread: $0.threadId) } ?? [])
            .filter { !openPGP.isEncryptedOriginal($0) }
        let quoted = [original, replyParent].compactMap { $0 }
        if quoted.contains(where: { openPGP.isEncryptedOriginal($0) }) {
            return OutgoingHTML.build(body: body, forwardOf: nil, replyTo: nil, draft: draft, threadMessages: [],
                                      signatures: signatureBook.signatures(for: accountId),
                                      style: signatureStyle, marksDraft: marksDraft)
        }
        return OutgoingHTML.build(body: body, forwardOf: original, replyTo: replyParent, draft: draft,
                           threadMessages: thread,
                           signatures: signatureBook.signatures(for: accountId),
                           style: signatureStyle, marksDraft: marksDraft)
    }

    /// Saves compose state as a real Gmail draft (shows up in Gmail too).
    /// Replaces `replacing` when re-saving an edited draft.
    /// - Parameter silent: skip the success toast (autosave / status UI owns feedback).
    /// - Parameter syncAfter: refresh local DB after save. Defaults to `!silent`
    ///   so autosave stays light; dismiss paths pass `true` so Drafts/thread
    ///   rows match Gmail (no stale "continue draft" after replace).
    /// - Returns: a lightweight Message stand-in for the new draft so the
    ///   next autosave can replace it without waiting on a full sync.
    @discardableResult
    func saveDraft(from accountId: String, fromEmail: String = "",
                   to: String, cc: String, bcc: String = "", subject: String,
                   body: String, replyTo message: Message? = nil, forward: Bool = false,
                   attachments: [MIMEBuilder.Attachment] = [],
                   replacing draft: Message? = nil,
                   silent: Bool = false,
                   syncAfter: Bool? = nil,
                   composingRequestId: UUID? = nil,
                   signatureStyle: ComposeSignatureStyle? = nil,
                   recoveryCopy: LocalDraft? = nil) async throws -> Message? {
        let shouldSync = syncAfter ?? !silent
        guard !demoMode else {
            if !silent { showNotice("Drafts aren't saved in the demo inbox") }
            return nil
        }
        // Read-only cache (F-02): Gmail would get a new draft on every
        // autosave that the cache could not adopt, so remote drafts pile up
        // and drift from local. Autosaves stay quiet; the persistent
        // indicator already says why.
        guard cacheAcceptsWrites(silent: silent) else { return nil }
        // Same rules as send(): a forward's original doesn't thread the
        // draft, but supplies the HTML body when the quote is untouched.
        let threadParent = forward ? nil : message
        // Same mailbox rule as send(): replies stay put; new mail follows
        // the selected From even when replacing a draft on another mailbox.
        let apiAccountId = SendIdentityResolver.apiAccountId(
            requested: accountId,
            replyAccountId: threadParent?.accountId,
            draftAccountId: draft?.accountId)
        let identityEmail = fromEmail.isEmpty ? apiAccountId : fromEmail
        let raw = MIMEBuilder.build(
            from: fromHeader(accountId: apiAccountId, fromEmail: identityEmail),
            to: to, cc: cc, bcc: bcc, subject: subject, bodyText: body,
            bodyHTML: htmlAlternative(body: body,
                                      forwardOf: forward ? message : nil,
                                      replyTo: forward ? nil : message,
                                      draft: draft, accountId: accountId,
                                      signatureStyle: signatureStyle ?? .legacy,
                                      marksDraft: true),
            inReplyTo: threadParent?.messageIdHeader,
            references: threadParent?.referencesHeader ?? draft?.referencesHeader,
            attachments: attachments
        )
        let gmailThreadId = SendThreading.apiThreadId(
            localThreadId: SendThreading.localThreadId(
                replyThreadId: threadParent?.threadId,
                draftThreadId: draft?.threadId),
            apiAccountId: apiAccountId)
        do {
            let gmail = client(for: apiAccountId)
            let created: GmailClient.GDraftRef
            // When createDraft 404s on a stale threadId we retry without it;
            // the stand-in must then use Gmail's *new* thread, not the dead one.
            var keptExistingThread = gmailThreadId != nil
            // The card's text is on disk before Gmail is asked, and its copy
            // goes as soon as Gmail has it, so a crash in what follows cannot
            // upload it a second time (DEC-157).
            let copy = composingRequestId.flatMap { id in
                recoveryCopy.map { DraftRecovery.Copy(id: id, draft: $0, attachments: attachments) }
            }
            created = try await DraftRecovery.guarding(
                copy, in: db, scrub: { AppDatabase.shared.scheduleScrub() }
            ) {
                do {
                    return try await gmail.createDraft(raw: raw, threadId: gmailThreadId)
                } catch {
                    // Same 404 fallback as send: stale draft thread → save as new.
                    guard gmailThreadId != nil, SendThreading.isNotFound(error) else { throw error }
                    keptExistingThread = false
                    return try await gmail.createDraft(raw: raw, threadId: nil)
                }
            }
            let newLocalId = "\(apiAccountId):\(created.message.id)"
            // Claim the new id for the open editor before its row can appear
            // locally, so the orange draft card and the long-thread banner
            // never flash under the editor that owns this draft.
            if let composingRequestId {
                noteComposingDraft(newLocalId, requestId: composingRequestId)
            }
            // Write the real new draft locally and drop the old one in one
            // transaction. The Drafts row and the open conversation then stay
            // in place across autosaves (see `SyncEngine.replaceLocalDraft`).
            // One messages.get per save; a failure falls back to the old
            // delete-only path and the next sync fills the row in.
            let swapped = await adoptSavedDraft(gmailMessageId: created.message.id,
                                                accountId: apiAccountId, replacing: draft)
            if let draft {
                await deleteUnderlyingDraft(draft, silent: true,
                                            removeLocal: swapped == nil)
            }
            // An entry that is not an address is kept in the draft
            // (`DraftRecipients`) and named only at Send, as in Gmail.
            if !silent { showNotice("Draft saved — find it in Drafts") }
            if shouldSync {
                // Not awaited: a save must not wait behind a queued sync pass.
                Task { await self.sync(accountId: apiAccountId) }
            }
            if let swapped { return swapped }
            // Stand-in for replace chaining. Prefer the local account-prefixed
            // id we already know only when Gmail actually accepted that thread.
            let localThreadId: String
            if keptExistingThread,
               let known = threadParent?.threadId ?? draft?.threadId {
                localThreadId = known
            } else {
                localThreadId = "\(apiAccountId):\(created.message.threadId)"
            }
            return Message(
                id: "\(apiAccountId):\(created.message.id)",
                accountId: apiAccountId,
                gmailId: created.message.id,
                threadId: localThreadId,
                fromHeader: fromHeader(accountId: apiAccountId, fromEmail: identityEmail),
                toHeader: to, ccHeader: cc, bccHeader: bcc,
                subject: subject, date: Date(), snippet: String(body.prefix(120)),
                bodyText: body, bodyHTML: nil,
                messageIdHeader: "",
                // Carry the chain forward: the next replace builds References
                // from this when there is no reply parent to read it from.
                referencesHeader: threadParent?.referencesHeader
                    ?? draft?.referencesHeader ?? "",
                labelIds: "DRAFT", isUnread: false, hasAttachment: !attachments.isEmpty)
        } catch {
            // Always surface close-path failures (silent=false). Autosave keeps
            // lastError clean and uses the in-card "Draft not saved" status.
            // Connectivity failures never reach the banner: the caller keeps
            // the draft locally instead (see `persistDraft`).
            if !silent, OfflinePolicy.surfacesSyncFailure(error) {
                lastError = "Draft not saved: \(error.localizedDescription)"
            }
            throw error
        }
    }

    /// Fetch the draft Gmail just created and swap it in for `old` locally.
    /// Returns the stored message (full headers and body, for the next
    /// replace), or nil when the fetch or write failed — the caller then
    /// removes `old` the old way and relies on the next sync.
    private func adoptSavedDraft(gmailMessageId: String, accountId: String,
                                 replacing old: Message?) async -> Message? {
        do {
            let g = try await client(for: accountId).getMessage(id: gmailMessageId, format: "full")
            let (parsed, atts) = MessageParser.parse(g, accountId: accountId)
            guard ForwardComposer.isLiveDraft(parsed.labelIds) else { return nil }
            let touched = try await db.write { db in
                try SyncEngine.replaceLocalDraft(
                    db, replacing: old,
                    with: .init(message: parsed, attachments: atts, headersOnly: false))
            }
            applyThreadContentChange(.threads(touched))
            for threadId in touched {
                await threadDetailRepository.drop(threadId: threadId)
            }
            refreshListRows(forDraftThreads: touched)
            return parsed
        } catch {
            return nil
        }
    }

    /// Show `p` in its conversation at once, as Gmail does, while the undo
    /// window runs. Nil when Gmail starts a new conversation for it (a new
    /// message, a forward) or it is OpenPGP: its plaintext is never stored.
    private func insertSentEcho(for p: PendingSend) -> Message? {
        guard p.rawMessage == nil else { return nil }
        let built = outgoingMessage(
            from: p.accountId, fromEmail: p.effectiveFromEmail, to: p.to, cc: p.cc, bcc: p.bcc,
            subject: p.subject, body: p.body, replyTo: p.replyTo, forward: p.forward,
            attachments: p.attachments, replacingDraft: p.replacingDraft,
            messageId: p.messageId, signatureStyle: p.signatureStyle, plainText: p.plainText)
        guard let threadId = SentEcho.threadId(
            replyThreadId: p.forward ? nil : p.replyTo?.threadId,
            draftThreadId: p.replacingDraft?.threadId,
            apiAccountId: built.apiAccountId) else { return nil }
        let echo = SentEcho.message(threadId: threadId, accountId: built.apiAccountId,
                                    envelope: built.envelope, content: built.content)
        guard let touched = try? db.write({ try SentEcho.insert($0, echo) }) else { return nil }
        showLocalThreadChange(touched)
        return echo
    }

    /// Undo, or a send that did not go: the conversation is as before.
    private func removeSentEcho(_ echo: Message?) {
        guard let echo,
              (try? db.write({ try SentEcho.remove($0, echo) })) == true else { return }
        showLocalThreadChange([echo.threadId])
    }

    /// Swap `echo` for the message Gmail stored, in one transaction. When
    /// it cannot be read, the echo goes and the sync brings the message.
    private func adoptSentMessage(_ sent: GMessageList.Ref?, accountId: String,
                                  replacingEcho echo: Message) async {
        // Quitting: the next launch drops the echo, the sync brings the message.
        guard let sent, !isShuttingDown,
              let g = try? await client(for: accountId).getMessage(id: sent.id, format: "full")
        else { return removeSentEcho(echo) }
        let (parsed, atts) = MessageParser.parse(g, accountId: accountId)
        guard let touched = try? await db.write({ db in
            try SyncEngine.replaceLocalDraft(
                db, replacing: echo, with: .init(message: parsed, attachments: atts))
        }) else { return removeSentEcho(echo) }
        showLocalThreadChange(touched)
    }

    /// Echoes a quit or a crash left behind (`SentEcho.removeAll`).
    func removeLeftoverSentEchoes() {
        guard let touched = try? db.write({ try SentEcho.removeAll($0) }),
              !touched.isEmpty else { return }
        showLocalThreadChange(touched)
    }

    /// Repaint the reading pane and the list rows of conversations whose
    /// message rows were just written here, not by a sync.
    private func showLocalThreadChange(_ touched: Set<String>) {
        applyThreadContentChange(.threads(touched))
        Task {
            for threadId in touched { await threadDetailRepository.drop(threadId: threadId) }
        }
        refreshListRows(forDraftThreads: touched)
    }

    /// Patch the loaded list after an autosave swap without a full reload,
    /// so selection and scroll stay put while the user types. A thread that
    /// is new to the Drafts list (first save of a new compose, or Gmail
    /// moved the draft) needs a reload to be inserted in order.
    private func refreshListRows(forDraftThreads ids: Set<String>) {
        let rows = (try? db.read { db in
            try MailThread.filter(ids.contains(Column("id"))).fetchAll(db)
        }) ?? []
        let byId = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        var updated = threads
        var missingFromDrafts = false
        for id in ids {
            let idx = updated.firstIndex(where: { $0.id == id })
            switch (idx, byId[id]) {
            case let (idx?, row?): updated[idx] = row
            case let (idx?, nil): updated.remove(at: idx)
            case (nil, let row?): if row.inDrafts { missingFromDrafts = true }
            case (nil, nil): break
            }
        }
        if updated != threads { threads = updated }
        if missingFromDrafts, selectedView == .drafts { reloadThreads() }
    }

    /// Where a compose draft ended up.
    enum DraftSaveOutcome {
        /// A real Gmail draft (the replace chain continues from it).
        case uploaded(Message)
        /// No network: kept in the Outbox; `flushLocalDrafts` uploads it.
        case keptLocally(LocalDraft)
        /// Gmail rejected it (lastError set on the close path).
        case failed
    }

    /// `saveDraft` with the offline fallback the composer needs: a draft that
    /// cannot reach Gmail is written to `localDraft` (updating `local` in
    /// place when this compose already owns an Outbox row) so closing the
    /// card on a plane never drops the text. A later save that *does* reach
    /// Gmail deletes the Outbox row.
    func persistDraft(from accountId: String, fromEmail: String = "",
                      to: String, cc: String, bcc: String = "", subject: String,
                      body: String, replyTo message: Message? = nil, forward: Bool = false,
                      forwardAll: Bool = false,
                      attachments: [MIMEBuilder.Attachment] = [],
                      replacing draft: Message? = nil,
                      local: LocalDraft? = nil,
                      silent: Bool = false,
                      syncAfter: Bool? = nil,
                      composingRequestId: UUID? = nil,
                      signatureStyle: ComposeSignatureStyle? = nil) async -> DraftSaveOutcome {
        // Read-only cache (F-02): neither Gmail (see saveDraft) nor the
        // Outbox (a local write) can take the draft.
        guard cacheAcceptsWrites(silent: silent) else { return .failed }
        // Set when Gmail was reachable but refused the save on the close path.
        var rejection: Error?
        // The Outbox row, also the card's recovery copy (DEC-157). The files
        // are encoded inside the database write that stores them, off main.
        let now = Date()
        var row = local ?? LocalDraft(
            id: nil, accountId: accountId, fromEmail: fromEmail,
            toHeader: to, ccHeader: cc, bccHeader: bcc, subject: subject, body: body,
            replyToMessageId: message?.id, forward: forward, forwardAll: forwardAll,
            replacingDraftId: draft?.id, attachmentsJSON: Data(),
            createdAt: now, updatedAt: now, signatureStyle: signatureStyle?.storageValue)
        row.accountId = accountId
        row.fromEmail = fromEmail
        row.toHeader = to; row.ccHeader = cc; row.bccHeader = bcc
        row.subject = subject; row.body = body
        row.replyToMessageId = message?.id
        row.forward = forward; row.forwardAll = forwardAll
        row.replacingDraftId = draft?.id
        row.signatureStyle = signatureStyle?.storageValue
        row.updatedAt = now
        if !isOffline {
            do {
                guard let saved = try await saveDraft(
                    from: accountId, fromEmail: fromEmail, to: to, cc: cc, bcc: bcc,
                    subject: subject, body: body, replyTo: message, forward: forward,
                    attachments: attachments, replacing: draft, silent: silent,
                    syncAfter: syncAfter,
                    composingRequestId: composingRequestId,
                    signatureStyle: signatureStyle,
                    recoveryCopy: row) else { return .failed }
                if let local { deleteLocalDraft(local, silent: true) }
                isOffline = false
                return .uploaded(saved)
            } catch {
                guard DraftSavePolicy.keepsDraftLocally(error: error, closing: !silent)
                else { return .failed }
                if DraftSavePolicy.marksOffline(error) { isOffline = true }
                else { rejection = error }
            }
        }
        let stored: LocalDraft
        let pending = row
        do {
            stored = try await db.write { db -> LocalDraft in
                try AccountLifecycle.requireLiveAccount(db, id: pending.accountId)
                var saved = pending
                saved.attachmentsJSON = ScheduledSend.encodeAttachments(attachments)
                // Update in place only while the row is still there. The
                // reconnect flush (or a Discard) can retire it between two
                // autosaves; `update` would then throw and the composer would
                // report "Draft not saved" with the text nowhere on disk.
                var exists = false
                if let id = saved.id {
                    exists = try LocalDraft.filter(Column("id") == id).fetchCount(db) > 0
                }
                if exists {
                    try saved.update(db)
                } else {
                    // Read the rowid back explicitly: the composer keys every
                    // later autosave on it, and a nil id would stack copies.
                    saved.id = nil
                    try saved.insert(db)
                    saved.id = db.lastInsertedRowID
                }
                // The Outbox holds the text now; its recovery copy goes.
                if let composingRequestId { try DraftRecovery.delete(db, id: composingRequestId) }
                return saved
            }
        } catch {
            if !silent { lastError = "Draft not saved: \(error.localizedDescription)" }
            return .failed
        }
        if composingRequestId != nil { AppDatabase.shared.scheduleScrub() }
        reloadLocalDrafts()
        if let rejection {
            // `saveDraft` bannered "Draft not saved"; the text is in the Outbox now.
            lastError = DraftSavePolicy.keptAfterRejectionMessage(rejection)
        } else if !silent {
            showNotice(OfflinePolicy.localDraftNotice)
        }
        return .keptLocally(stored)
    }

    // MARK: - Recovery copies (DEC-157)

    /// The card closed, erased its text, or Encrypt went on (or may): its
    /// copy goes at once. Written (and deleted once Gmail has the draft) by
    /// `saveDraft` through `DraftRecovery.guarding`.
    func deleteDraftRecoveryCopy(_ id: UUID) {
        guard (try? db.write({ try DraftRecovery.delete($0, id: id) })) == true else { return }
        AppDatabase.shared.scheduleScrub()
    }

    /// At launch, before the Outbox uploads: the copies a crash or force
    /// quit left behind become Outbox drafts (`DraftRecovery.moveToOutbox`).
    func recoverDraftCopies() {
        guard !demoMode, cacheAcceptsWrites(silent: true) else { return }
        do {
            _ = try db.write { try DraftRecovery.moveToOutbox($0) }
            AppDatabase.shared.scheduleScrub()
        } catch {
            NSLog("DreaMail: draft recovery copies not moved (%@)", DiagnosticLog.describe(error))
        }
    }

    // MARK: - Outbox (drafts saved offline)

    func reloadLocalDrafts() {
        localDrafts = (try? db.read {
            try LocalDraft.order(Column("updatedAt").desc).fetchAll($0)
        }) ?? []
    }

    /// Reopen an Outbox draft in compose. The row stays until the editor
    /// uploads or discards it; autosave keeps updating it while offline.
    func editLocalDraft(_ local: LocalDraft) {
        let replyTo = local.replyToMessageId.flatMap { messageBody(id: $0) }
        let draft = local.replacingDraftId.flatMap { messageBody(id: $0) }
        let restore = PendingSend(accountId: local.accountId, fromEmail: local.effectiveFromEmail,
                                  to: local.toHeader, cc: local.ccHeader,
                                  bcc: local.bccHeader, subject: local.subject, body: local.body,
                                  replyTo: replyTo, forward: local.forward,
                                  forwardAll: local.forwardAll,
                                  attachments: local.attachments, replacingDraft: draft,
                                  signatureStyle: local.signatureStyle.map(ComposeSignatureStyle.init(storageValue:)))
        var request = ComposeRequest(replyTo: replyTo, forward: local.forward,
                                     forwardAll: local.forwardAll,
                                     editDraft: draft, restore: restore)
        request.localDraft = local
        openCompose(request)
    }

    func deleteLocalDraft(_ local: LocalDraft, silent: Bool = false) {
        guard let id = local.id else { return }
        try? db.write { db in _ = try LocalDraft.deleteOne(db, key: id) }
        if composingLocalDraftId == id { composingLocalDraftId = nil }
        reloadLocalDrafts()
        if !silent { showNotice("Offline draft discarded") }
    }

    /// Upload Outbox drafts as real Gmail drafts, oldest first, skipping the
    /// one open in compose (its editor owns it). Stops at the first
    /// connectivity failure. One Drafts-mailbox sync afterwards so the
    /// uploaded rows appear where the user expects them.
    func flushLocalDrafts() async {
        // Read-only cache (F-02): an uploaded draft could not leave the
        // Outbox, so the next flush would upload it again. Also reached from
        // the Outbox list's button, hence the notice.
        guard !demoMode, !isShuttingDown, !localDraftFlushInFlight,
              cacheAcceptsWrites() else { return }
        localDraftFlushInFlight = true
        defer { localDraftFlushInFlight = false }
        let rows = (try? await db.read {
            try LocalDraft.order(Column("createdAt")).fetchAll($0)
        }) ?? []
        guard !rows.isEmpty else {
            if !localDrafts.isEmpty { reloadLocalDrafts() }
            return
        }
        // One refused draft never holds up the others (DEC-130): only a lost
        // connection or a sign-in to renew stops the run.
        var lastTried: LocalDraft?
        let report = await OutboxUpload.run(
            rows.filter { $0.id != composingLocalDraftId },
            isCancelled: { isShuttingDown },
            needsReauthorization: AccountLifecycle.isReauthRequired
        ) { local in
            lastTried = local
            let replyTo = local.replyToMessageId.flatMap { messageBody(id: $0) }
            let draft = local.replacingDraftId.flatMap { messageBody(id: $0) }
            guard try await saveDraft(
                from: local.accountId, fromEmail: local.fromEmail, to: local.toHeader,
                cc: local.ccHeader, bcc: local.bccHeader, subject: local.subject,
                body: local.body, replyTo: replyTo, forward: local.forward,
                attachments: local.attachments, replacing: draft, silent: true,
                syncAfter: false,
                signatureStyle: local.signatureStyle.map(ComposeSignatureStyle.init(storageValue:))) != nil
            else { return false }
            isOffline = false
            deleteLocalDraft(local, silent: true)
            return true
        }
        switch report.stoppedBy {
        case .offline: isOffline = true
        case .reauthorization: if let lastTried { requireReauthorization(for: lastTried.accountId) }
        case nil: break
        }
        // Reported once per draft and edit: the next flush retries it quietly.
        let fresh = report.rejected.filter { entry in
            guard let id = entry.row.id else { return true }
            return reportedOutboxRejections[id] != entry.row.updatedAt
        }
        for entry in fresh { if let id = entry.row.id { reportedOutboxRejections[id] = entry.row.updatedAt } }
        if fresh.count == 1 {
            lastError = OutboxUpload.rejectionMessage(subject: fresh[0].row.subject,
                                                      reason: fresh[0].error.localizedDescription)
        } else if fresh.count > 1 {
            lastError = OutboxUpload.rejectionMessage(count: fresh.count)
        }
        for account in Set(report.uploaded.map(\.accountId)) {
            await syncDraftMailbox(account)
        }
        // Entries that are not addresses travel in the draft
        // (`DraftRecipients`): no banner for them, as in Gmail.
        if !report.uploaded.isEmpty {
            let count = report.uploaded.count
            showNotice(count == 1 ? "Offline draft uploaded to Drafts"
                                  : "\(count) offline drafts uploaded to Drafts")
        }
    }

    // MARK: - Encrypted drafts (on this Mac only, DEC-097)

    func reloadEncryptedDrafts() {
        encryptedDrafts = (try? db.read {
            try PGPLocalDrafts.all($0, enabled: PGPFeatures.isEnabled)
        }) ?? []
    }

    /// The encrypted drafts Drafts shows: those of the account picked in
    /// the sidebar, or all of them in the unified view.
    var visibleEncryptedDrafts: [EncryptedDraft] {
        PGPLocalDrafts.visible(encryptedDrafts, accountId: activeAccountId)
    }

    /// Saves the draft of an encrypted message on this Mac only: never to
    /// Gmail and never to the Outbox (analysis 6.5). Once it is saved, and
    /// only then, the Outbox copy (`outboxCopy`, cleartext waiting to
    /// upload) goes, and the Gmail draft the message had (`server`) is
    /// deleted, as Gmail's Discard draft does: recorded with the save, and
    /// tried again until Gmail no longer has it, whatever becomes of the
    /// encrypted draft. Nil when it could not be saved; nothing was deleted
    /// or recorded then.
    func persistEncryptedDraft(_ draft: EncryptedDraft, server: Message?,
                               outboxCopy: LocalDraft?, silent: Bool) async -> EncryptedDraft? {
        guard PGPFeatures.isEnabled, !demoMode, cacheAcceptsWrites(silent: silent) else { return nil }
        let retiring = server.map { (accountId: $0.accountId, gmailMessageId: $0.gmailId) }
        let saved: (draft: EncryptedDraft, deletion: PendingDraftDeletion?)
        do {
            saved = try await PGPLocalDrafts.save(draft, retiring: retiring, in: db)
        } catch {
            if !silent { lastError = "Draft not saved: \(error.localizedDescription)" }
            return nil
        }
        // An update leaves the earlier text in the log until a checkpoint.
        AppDatabase.shared.scheduleScrub()
        if let outboxCopy { deleteLocalDraft(outboxCopy, silent: true) }
        reloadEncryptedDrafts()
        // Not awaited: the card stops pointing at the Gmail draft as soon
        // as this returns, so a save to Gmail (Encrypt turned off meanwhile)
        // makes a new draft instead of updating the one being deleted. The
        // record retries a delete that fails.
        if let deletion = saved.deletion { Task { await self.retireServerDraft(deletion) } }
        if !silent { showNotice(EncryptedDraft.savedNotice) }
        return saved.draft
    }

    /// Reopen an encrypted draft in compose, with Encrypt on (and Sign as
    /// it was). The row stays until the editor sends or discards it.
    func editEncryptedDraft(_ row: EncryptedDraft) {
        guard PGPFeatures.isEnabled else { return }
        // Already open: that card comes forward; two editors on one row
        // would overwrite each other.
        if let id = row.id, composingEncryptedDraftId == id, composeRequest != nil {
            if composeMinimized { composeMode = .expanded }
            return
        }
        let replyTo = row.replyToMessageId.flatMap { messageBody(id: $0) }
        let restore = PendingSend(accountId: row.accountId, fromEmail: row.effectiveFromEmail,
                                  to: row.toHeader, cc: row.ccHeader, bcc: row.bccHeader,
                                  subject: row.subject, body: row.body,
                                  replyTo: replyTo, forward: row.forward, forwardAll: row.forwardAll,
                                  attachments: row.attachments, replacingDraft: nil,
                                  signatureStyle: row.signatureStyle.map(ComposeSignatureStyle.init(storageValue:)))
        var request = ComposeRequest(replyTo: replyTo, forward: row.forward, forwardAll: row.forwardAll,
                                     restore: restore)
        request.encryptedDraft = row
        openCompose(request)
    }

    /// Delete an encrypted draft (Discard, or its message was sent or
    /// scheduled). A Gmail draft it replaced keeps its own record
    /// (`PendingDraftDeletion`) until Gmail no longer has it.
    func deleteEncryptedDraft(_ row: EncryptedDraft, silent: Bool = false) {
        guard let id = row.id else { return }
        try? db.write { db in _ = try EncryptedDraft.deleteOne(db, key: id) }
        if composingEncryptedDraftId == id { composingEncryptedDraftId = nil }
        reloadEncryptedDrafts()
        if !silent { showNotice(EncryptedDraft.discardedNotice) }
    }

    /// One try at a recorded Gmail draft. Its local row goes only once
    /// Gmail no longer has it: until then the draft is still there, and a
    /// row removed earlier would come back with the next sync anyway.
    @discardableResult
    func retireServerDraft(_ pending: PendingDraftDeletion) async -> PGPLocalDrafts.RetireOutcome {
        guard !demoMode else { return .waiting }
        let outcome = await PGPLocalDrafts.retire(pending, in: db) { account, gmailId in
            try await self.deleteRemoteDraft(accountId: account, gmailMessageId: gmailId)
        }
        switch outcome {
        case .deleted:
            let localId = pending.messageId
            let found = try? await db.read { db in try Message.filter(Column("id") == localId).fetchOne(db) }
            if let local = found, ForwardComposer.isLiveDraft(local.labelIds) {
                removeLocalDraftMessage(local, refreshList: selectedView == .drafts)
            }
        case .offline:
            isOffline = true
        case .waiting, .gaveUp:
            break
        }
        return outcome
    }

    /// Delete the Gmail drafts still recorded (`PendingDraftDeletion`),
    /// oldest first; stops at the first connectivity failure. Called with
    /// the offline flushes. Not gated on the switch: the table is empty
    /// unless a build with OpenPGP recorded one, and such a draft must go
    /// whatever build runs now.
    func retryServerDraftDeletions() async {
        guard !demoMode, !isShuttingDown, cacheAcceptsWrites(silent: true) else { return }
        let rows = (try? await db.read { try PGPLocalDrafts.pendingDeletions($0) }) ?? []
        for row in rows {
            guard !isShuttingDown else { break }
            if await retireServerDraft(row) == .offline { break }
        }
    }

    /// Lightweight sync after a silent autosave session ends (✕ / Esc / replace).
    func syncDraftMailbox(_ accountId: String) async {
        guard !demoMode, !accountId.isEmpty else { return }
        await sync(accountId: accountId)
    }

    // MARK: - Draft management

    /// Newest non-draft in a thread — thin wrapper over
    /// `ForwardComposer.newestSentMessage` for callers that already hold the store.
    func newestSentMessage(inThread threadId: String) -> Message? {
        ForwardComposer.newestSentMessage(in: messages(inThread: threadId))
    }

    /// Newest draft in a thread.
    func newestDraft(inThread threadId: String) -> Message? {
        ForwardComposer.newestDraft(in: messages(inThread: threadId))
    }

    /// A thread that is nothing but an unsent draft — opening it should hop
    /// straight into compose, not the reading pane.
    /// Draft replies inside real conversations still open the thread.
    /// Discarded `DRAFT TRASH` rows alone are trash, not a live draft-only hop.
    func isDraftOnly(_ thread: MailThread) -> Bool {
        // `inDrafts` ignores discarded DRAFT+TRASH in the historical union.
        guard thread.inDrafts else { return false }
        let suppressed = suppressedDraftMessageIds
        return (try? db.read { db in
            try DraftThreadQuery.isDraftOnly(
                db: db, threadId: thread.id, suppressing: suppressed)
        }) ?? false
    }

    /// Opens a specific draft back into compose. Reply drafts recover the
    /// parent message so send still attaches In-Reply-To and the Gmail-style
    /// HTML upgrade; forward / brand-new-compose drafts leave replyTo nil.
    func editDraft(_ draft: Message) {
        guard ForwardComposer.isLiveDraft(draft.labelIds) else { return }
        let msgs = messages(inThread: draft.threadId)
        // Prefer the in-memory full body when the card was header-only.
        let full = messageBody(id: draft.id) ?? draft
        let parent = Self.replyParent(forDraft: full, inThread: msgs)
        openCompose(ComposeRequest(replyTo: parent, editDraft: full))
    }

    /// Draft ids currently open in a compose editor. The in-thread draft card
    /// and the slim draft banner hide these so Continue doesn't leave a
    /// duplicate of the editor's own content in the conversation.
    var composingDraftMessageIds: Set<String> {
        composingDraftIdsByRequest.values.reduce(into: Set<String>()) {
            $0.formUnion($1)
        }
    }

    /// Compose claims the draft it is editing (and each autosave replacement).
    /// Late autosaves from a card that was already replaced/closed are ignored
    /// so a dead requestId cannot permanently re-hide the draft card.
    func noteComposingDraft(_ id: String?, requestId: UUID) {
        guard let id else { return }
        guard ComposingDraftVisibility.acceptsComposingNote(
            requestId: requestId,
            activeComposeRequestId: composeRequest?.id) else { return }
        composingDraftIdsByRequest[requestId, default: []].insert(id)
    }

    /// Compose card unmounted — its draft card may show again.
    func endComposingDrafts(requestId: UUID) {
        composingDraftIdsByRequest.removeValue(forKey: requestId)
    }

    /// Opens the newest draft in a thread (list/context-menu / top-banner entry).
    /// Prefer a live draft that is not already open in compose so the
    /// long-thread banner (shown when a sibling is unsent) doesn't re-open
    /// the draft you're already editing.
    func editDraft(inThread thread: MailThread) {
        let msgs = messages(inThread: thread.id)
        let composing = composingDraftMessageIds
        let candidate = msgs
            .filter { ForwardComposer.isLiveDraft($0.labelIds) }
            .filter { !composing.contains($0.id) }
            .max(by: { $0.date < $1.date })
            ?? newestDraft(inThread: thread.id)
        guard let draft = candidate else { return }
        // The draft is already open (its Drafts row now stays put while
        // compose autosaves). Reopening would remount the editor on an id
        // the outgoing card is about to replace — two drafts. Show the
        // open card instead.
        if ComposingDraftVisibility.reusesOpenCompose(
            draftId: draft.id, composingDraftIds: composing,
            hasOpenCompose: composeRequest != nil) {
            if composeMinimized { composeMode = .expanded }
            return
        }
        editDraft(draft)
    }

    /// Latest non-draft message to thread a reopened reply draft against.
    /// Nil for forward drafts (body carries the forward marker / Fwd: subject)
    /// and for draft-only threads (new compose never left the box).
    static func replyParent(forDraft draft: Message, inThread msgs: [Message]) -> Message? {
        ComposeDrafts.replyParent(forDraft: draft, inThread: msgs)
    }

    /// Deletes the Gmail draft behind a local draft message.
    ///
    /// Local row is removed first so Discard cannot leave a stuck card when
    /// `drafts.list` has no match (orphaned local, already-trashed DRAFT, race
    /// after replace). Remote delete is best-effort after that.
    /// `removeLocal: false` when the caller already dropped the row (the
    /// autosave swap); only the remote delete runs then.
    func deleteUnderlyingDraft(_ draftMessage: Message, silent: Bool = false,
                               removeLocal: Bool = true) async {
        if removeLocal {
            removeLocalDraftMessage(draftMessage, refreshList: !silent)
        }

        guard !demoMode else {
            if !silent { showNotice("Draft deleted") }
            return
        }

        do {
            try await deleteRemoteDraft(accountId: draftMessage.accountId,
                                        gmailMessageId: draftMessage.gmailId)
            if !silent {
                showNotice("Draft deleted")
                await sync(accountId: draftMessage.accountId)
            }
        } catch {
            // Local is already gone for this session. A failed remote delete
            // can still resurrect the row on the next successful sync; the
            // non-silent path surfaces lastError so the user knows.
            if !silent { lastError = error.localizedDescription }
        }
    }

    /// Delete the Gmail draft whose message is `gmailMessageId`. Returns
    /// normally when Gmail no longer has it (deleted now, or no list match:
    /// already gone on the server); throws when Gmail could not be asked
    /// or refused.
    func deleteRemoteDraft(accountId: String, gmailMessageId: String) async throws {
        let client = client(for: accountId)
        let refs = try await client.listDrafts().map { (id: $0.id, messageId: $0.message.id) }
        guard let draftId = ForwardComposer.remoteDraftId(forGmailMessageId: gmailMessageId, drafts: refs)
        else { return }
        do {
            try await client.deleteDraft(id: draftId)
        } catch {
            // Gone between the list and the delete.
            guard SendThreading.isNotFound(error) else { throw error }
        }
    }

    /// Drop a draft message row and re-derive (or delete) its thread so the
    /// open reading pane and denorm flags update without waiting on history.
    /// Extracted static core is unit-tested against an in-memory DB.
    private func removeLocalDraftMessage(_ draftMessage: Message, refreshList: Bool) {
        let threadId = draftMessage.threadId
        let accountId = draftMessage.accountId
        let outcome = (try? db.write { db in
            try SyncEngine.deleteLocalMessage(
                db, messageId: draftMessage.id, threadId: threadId, accountId: accountId)
        }) ?? .missing
        guard outcome != .missing else { return }
        applyThreadContentChange(.threads([threadId]))
        Task { await threadDetailRepository.drop(threadId: threadId) }
        if refreshList {
            reloadThreads()
        } else if outcome == .threadDeleted {
            // Silent paths (send / replace) leave selection alone so the
            // follow-up sync can re-seat the thread without yanking to row 0.
            threads.removeAll { $0.id == threadId }
        } else if let updated = try? db.read({ try MailThread.fetchOne($0, key: threadId) }),
                  let idx = threads.firstIndex(where: { $0.id == threadId }) {
            threads[idx] = updated
        }
    }

    /// Discard a specific draft (card-level Discard / confirmed alert).
    func deleteDraft(_ draft: Message) {
        Task { await deleteUnderlyingDraft(draft) }
    }

    /// Discard the newest draft in a thread (list context menu).
    func deleteDraft(inThread thread: MailThread) {
        guard let draft = newestDraft(inThread: thread.id) else { return }
        deleteDraft(draft)
    }

    /// Download every attachment on a message into a folder the user picks.
    func saveAllAttachments(_ attachments: [AttachmentRow], message: Message) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save \(attachments.count) Attachments Here"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        Task {
            do {
                for att in attachments {
                    let data = try await downloadAttachment(att, message: message)
                    let dest = Self.availableAttachmentURL(
                        in: dir, filename: MessageParser.safeFilename(att.filename))
                    try data.write(to: dest, options: .atomic)
                    AttachmentCache.markQuarantined(dest)
                }
                await MainActor.run {
                    showNotice("Saved \(attachments.count) attachments")
                    NSWorkspace.shared.activateFileViewerSelecting([dir])
                }
            } catch {
                await MainActor.run { self.lastError = error.localizedDescription }
            }
        }
    }
}
