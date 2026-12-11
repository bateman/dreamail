import Foundation
import AppKit
import GRDB

/// Actions on one message of an open conversation (`MessageActions`): the
/// star in its header and its "More" menu. Label edits go through the one
/// per-message path (`editMessageLabels`, `messages.batchModify`); nothing
/// here deletes a message permanently. What each action decides is
/// `MessageActionPlan`, tested against the database.
extension MailStore {
    /// Gmail's star on this message only (its STARRED label), toggled from
    /// its stored state when the action runs: a quick second click undoes
    /// the first instead of starring again. The conversation shows as
    /// starred while any of its messages is.
    func toggleMessageStar(_ message: Message) {
        runMessageAction(message) { state in
            guard let edit = MessageActionPlan.toggleStar(state) else { return nil }
            return self.editMessageLabels([(row: state.row, ids: edit.ids)], add: edit.add,
                                          remove: edit.remove, foldThreadFlags: true)
        }
    }

    /// Star conversations as Gmail does from the list: only the latest
    /// message of each (`MessageActionPlan.latestToStar`), through the
    /// per-message path, so the star shows on that message when the
    /// conversation opens. One action at a time, as the header star.
    func starLatestMessages(_ targets: [MailThread]) {
        guard !isShuttingDown, !targets.isEmpty else { return }
        let pool = db
        let previous = messageActionTail
        messageActionTail = Task { @MainActor [weak self] in
            _ = await previous?.value
            let latest = (try? await pool.read { db in
                try MessageActionPlan.latestToStarIds(db, threads: targets)
            }) ?? [:]
            guard let self, !self.isShuttingDown else { return }
            // No message to name (none stored, drafts only, or the read
            // failed): the whole conversation, as before, rather than no star.
            let unnamed = targets.filter { latest[$0.id] == nil }
            if !unnamed.isEmpty {
                self.mutateThreads(unnamed, remote: .modify(add: ["STARRED"]), alwaysChained: true,
                                   local: { $0.isStarred = true })
            }
            let edits = targets.compactMap { row in latest[row.id].map { (row: row, ids: [$0]) } }
            _ = await self.editMessageLabels(edits, add: ["STARRED"], remove: [],
                                             foldThreadFlags: true)?.value
        }
    }

    /// Unstar as Gmail: the star comes off every message of each
    /// conversation. On the same tail as `starLatestMessages`, so a quick
    /// star then unstar is stored and sent in that order; the remote change
    /// is chained after the star's. The message rows lose STARRED too
    /// (`TrashedMessages.applyMessageEdit` folds the unstarred thread row
    /// into them), so the open conversation's headers show no star.
    func unstarEveryMessage(_ targets: [MailThread]) {
        guard !isShuttingDown, !targets.isEmpty else { return }
        showStarOptimistically(targets, starred: false)
        let pool = db
        let previous = messageActionTail
        messageActionTail = Task { @MainActor [weak self] in
            _ = await previous?.value
            guard let self, !self.isShuttingDown else { return }
            let acted = self.mutateThreads(targets, remote: .modify(remove: ["STARRED"]),
                                           alwaysChained: true, local: { $0.isStarred = false })
            guard !acted.isEmpty else { return }
            let persisted = self.threadMutationPersistenceTask
            _ = await persisted?.value
            do {
                try await pool.write { db in
                    for row in acted {
                        try TrashedMessages.applyMessageEdit(db, thread: row, ids: [],
                                                             add: [], remove: [])
                    }
                }
                self.applyThreadContentChange(.threads(Set(acted.map(\.id))))
            } catch {
                self.lastError = "Couldn't save the local change: \(error.localizedDescription)"
            }
            self.scheduleThreadMutationReconciliation()
        }
    }

    /// "Delete": to the Trash, this message only. The
    /// conversation stays where it is while another of its messages is
    /// outside the Trash (DEC-081); deleting its last message (with no
    /// live draft left) trashes the conversation, with that action's own
    /// undo.
    func trashMessage(_ message: Message) {
        // `[self]`: the strong capture this one-shot body always had, now
        // explicit, because the undo below captures `self` weakly
        // (#ImplicitStrongCapture, Swift 6.4).
        runMessageAction(message) { [self] state in
            switch MessageActionPlan.delete(state) {
            case .none:
                return nil
            case .conversation:
                self.trash(state.row)
                return nil
            case .message(let edit, let undo):
                let written = self.editMessageLabels([(row: state.row, ids: edit.ids)], add: edit.add,
                                                     remove: edit.remove, foldThreadFlags: true)
                self.offerUndo("Message moved to Trash") { [weak self] in
                    guard let self else { return }
                    self.runMessageAction(message) { [weak self] state in
                        self?.editMessageLabels([(row: state.row, ids: undo.ids)], add: undo.add,
                                                remove: undo.remove, foldThreadFlags: true)
                    }
                }
                return written
            }
        }
    }

    /// "Mark as unread": this message and the later ones `shown`
    /// (the open conversation, oldest first). The conversation stays open.
    func markUnreadFromHere(_ message: Message, shown: [Message]) {
        let ids = MessageActions.unreadFromHereIds(in: shown, from: message.id)
        guard !ids.isEmpty else { return }
        pinReadStateKeep([message.threadId])
        markedUnreadSinceOpen.insert(message.threadId)
        runMessageAction(message) { state in
            self.editMessageLabels([(row: state.row, ids: ids)], add: ["UNREAD"], remove: [],
                                   foldThreadFlags: true)
        }
    }

    /// "Report spam" / "Report not spam" from a message's menu: the
    /// conversation's own action (`markSpam`, `markNotSpam`), with its undo.
    /// Refused for a message in the Trash: the conversation's live messages
    /// are not on screen (DEC-081).
    func reportSpam(_ message: Message, spam: Bool) {
        runMessageAction(message) { state in
            guard MessageActionPlan.allowsConversationAction(state) else { return nil }
            if spam { self.markSpam(state.row) } else { self.markNotSpam(state.row) }
            return nil
        }
    }

    /// Runs `body` with the message's stored state (`MessageActionPlan.State`),
    /// one action at a time: each reads after the previous one's local
    /// write, so two quick clicks see each other.
    private func runMessageAction(_ message: Message,
                                  _ body: @escaping @MainActor (MessageActionPlan.State) -> Task<Void, Never>?) {
        guard !isShuttingDown else { return }
        let pool = db
        let previous = messageActionTail
        messageActionTail = Task { @MainActor [weak self] in
            _ = await previous?.value
            let loaded = try? await pool.read { db in
                try MessageActionPlan.State.load(db, message: message)
            }
            guard let self, !self.isShuttingDown, var state = loaded ?? nil else { return }
            // The list's copy can hold a thread edit not stored yet.
            if let listed = self.threads.first(where: {
                $0.id == state.row.id && !self.isPartlyTrashedRow($0)
            }) {
                state.row = listed
            }
            _ = await body(state)?.value
        }
    }

    // MARK: - Forward as attachment

    /// Gmail's "Forward as attachment": a new compose, From the first
    /// message's account, with each message attached as its raw original.
    /// Compose fetches the originals (`originalMessage`); Send waits.
    func forwardAsAttachment(_ messages: [Message]) {
        guard let first = messages.first else { return }
        openCompose(ComposeRequest(replyTo: nil, attachedMessages: messages,
                                   preferredAccountId: first.accountId))
    }

    /// From the list (a row's menu, the selection's More): every message
    /// of each conversation, oldest first, drafts left out so unsent text
    /// never leaves the box, as Forward all; Trash rules as the reading
    /// pane's (`TrashedMessages.shown`). Headers only, bodies not read.
    func forwardAsAttachment(threads: [MailThread]) {
        let messages = (try? db.read { db in
            try threads.flatMap { thread in
                let rows = try Message.filter(Column("threadId") == thread.id)
                    .order(Column("date")).fetchAll(db)
                return ForwardComposer.forwardableMessages(
                    TrashedMessages.shown(rows, threadInTrash: thread.inTrash))
            }
        }) ?? []
        forwardAsAttachment(messages)
    }

    // MARK: - Show original, Download message

    /// The message exactly as Gmail holds it (`format=raw`), in memory
    /// only. Not in the fictional inbox, which has no Gmail behind it.
    func originalMessage(_ message: Message) async throws -> Data {
        if demoMode {
            throw GmailError.http(0, "The original isn't available in the fictional inbox.")
        }
        return try await client(for: message.accountId).getRawMessage(id: message.gmailId)
    }

    /// "Download message": the original as an .eml file where the user
    /// chooses, through the system save panel. `original` when the caller
    /// already holds it ("Show original").
    func downloadMessage(_ message: Message, original: Data? = nil) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = MessageActions.downloadFilename(subject: message.subject)
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        Task {
            do {
                let data: Data
                if let original { data = original } else { data = try await originalMessage(message) }
                let values = try? destination.resourceValues(forKeys: [.isSymbolicLinkKey])
                if values?.isSymbolicLink == true {
                    throw CocoaError(.fileWriteNoPermission)
                }
                try data.write(to: destination, options: .atomic)
                AttachmentCache.markQuarantined(destination)
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch {
                lastError = "Couldn't download the message: \(error.localizedDescription)"
            }
        }
    }
}
