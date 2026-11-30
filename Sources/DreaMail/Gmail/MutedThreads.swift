import Foundation
import GRDB

/// A conversation muted on this Mac (v77). The record of the mute: it
/// outlives the thread row (a prune or an orphan cleanup deletes the row,
/// a later message brings it back muted) and goes with the account.
/// `MailThread.mutedAt` mirrors it for the lists and menus.
struct MutedThread: Codable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "mutedThread"
    var accountId: String
    var gmailThreadId: String
    var mutedAt: Date
    /// Newest message of the conversation's oldest run seen archived on
    /// Gmail (`MutedThreads.verdict`). One of them holding INBOX again was
    /// moved back to the Inbox (gmail.com, the phone): as in Gmail, that
    /// unmutes.
    var confirmedThrough: Date? = nil
    /// Newest message Gmail refused to archive: those stay in the Inbox and
    /// are not queued again.
    var keptThrough: Date? = nil

    static func createTable(_ db: Database) throws {
        try db.create(table: databaseTableName) { t in
            t.column("accountId", .text).notNull()
                .references("account", onDelete: .cascade)
            t.column("gmailThreadId", .text).notNull()
            t.column("mutedAt", .datetime).notNull()
            t.column("confirmedThrough", .datetime)
            t.column("keptThrough", .datetime)
            t.primaryKey(["accountId", "gmailThreadId"])
        }
    }
}

/// Mute on this Mac only. The Gmail API has no usable mute (Gmail refuses
/// the `MUTED` label), so DreaMail keeps Gmail's behaviour itself:
///
/// - Muting archives the conversation on Gmail (INBOX removed, which the
///   API allows) and records a `MutedThread`.
/// - Mail that arrives later in a muted conversation skips the Inbox: the
///   derive leaves out its INBOX, and the same messages are archived on
///   Gmail through the edit queue (`PendingThreadOp`), so Gmail web agrees
///   once it lands.
/// - Gmail's documented exceptions (support.google.com/mail/answer/16594169,
///   "You can still receive a message in your inbox if"): the message is
///   only sent to you, or someone adds you to "To" or "Cc". Such a message
///   keeps INBOX; the conversation stays muted (assumption: the page does
///   not say it unmutes). The third exception, mail sent to a Google Group
///   you are in, cannot be told from the headers: such mail stays archived.
/// - A message DreaMail archived that holds INBOX again was moved back to
///   the Inbox elsewhere: the conversation is unmuted, as Gmail's "Move to
///   inbox" does. A message Gmail refused to archive stays in the Inbox.
///
/// "You" is the account's own address (send-as aliases are not).
///
/// Only mail Gmail received after the mute (`Message.date` is Gmail's
/// internalDate, less `clockMargin`) is looked at: the messages the
/// conversation held when it was muted are archived by the mute's own edit.
enum MutedThreads {
    /// This Mac's clock against Gmail's: mail received this long before the
    /// mute counts as later mail (re-archiving it is harmless).
    static let clockMargin: TimeInterval = 120

    struct Verdict: Equatable {
        /// Messages to keep out of the Inbox, and to archive on Gmail.
        var filed: Set<String> = []
        /// The record's `confirmedThrough` after this derive.
        var confirmedThrough: Date?
        /// Moved back to the Inbox elsewhere: the mute ends.
        var unmute = false
    }

    /// What the mute does to these messages (any order).
    ///
    /// The watermark `confirmedThrough` moves over the oldest run of
    /// messages that are all archived (no INBOX, TRASH or SPAM), the ones
    /// from before the mute included, once Gmail has their archive: a
    /// conversation moved back to the Inbox elsewhere, with or without later
    /// mail, then reads as such and unmutes. Anything else stops the run: a
    /// message still on its way to the archive (it would read as "moved
    /// back" next time) or one in the Trash or Spam (its restore is not a
    /// move to the Inbox). Only mail after the mute is ever filed away.
    static func verdict(_ mute: MutedThread, accountId: String, messages: [Message]) -> Verdict {
        let me = accountId.lowercased()
        let floor = mute.mutedAt.addingTimeInterval(-clockMargin)
        let chronological = messages.sorted { $0.date < $1.date }
        var verdict = Verdict(confirmedThrough: mute.confirmedThrough)
        var settled: Date?
        var runOpen = true
        for (index, m) in chronological.enumerated() {
            let later = m.date > floor
            if later, isOnlyToMe(m, me: me) || addsMe(m, earlier: chronological[..<index], me: me) {
                continue
            }
            if let kept = mute.keptThrough, m.date <= kept, later { continue }
            let labels = m.labelIds
            if SyncEngine.labelIdsContain(labels, "TRASH") || SyncEngine.labelIdsContain(labels, "SPAM") {
                runOpen = false
                continue
            }
            guard SyncEngine.labelIdsContain(labels, "INBOX") else {
                if runOpen { settled = m.date }
                continue
            }
            if let confirmed = mute.confirmedThrough, m.date <= confirmed {
                return Verdict(confirmedThrough: mute.confirmedThrough, unmute: true)
            }
            runOpen = false
            if later { verdict.filed.insert(m.gmailId) }
        }
        if let settled {
            verdict.confirmedThrough = max(mute.confirmedThrough ?? settled, settled)
        }
        return verdict
    }

    /// A change that takes INBOX away: the mute's own Gmail edit (a thread
    /// modify) or its archive of later mail (a message modify).
    static func removesInbox(_ change: RemoteThreadChange) -> Bool {
        change.steps.contains { step in
            switch step {
            case .modify(_, let remove), .modifyMessages(_, _, let remove): return remove.contains("INBOX")
            default: return false
            }
        }
    }

    /// The messages with INBOX left out of the filed ones.
    static func applying(_ filed: Set<String>, to messages: [Message]) -> [Message] {
        guard !filed.isEmpty else { return messages }
        return messages.map { m in
            guard filed.contains(m.gmailId) else { return m }
            var edited = m
            edited.labelIds = SyncEngine.applyLabelDelta(labelIds: m.labelIds, add: [], remove: ["INBOX"])
            return edited
        }
    }

    /// Lowercased mailboxes on To and Cc.
    static func recipients(_ m: Message) -> [String] {
        (MessageParser.splitAddresses(m.toHeader) + MessageParser.splitAddresses(m.ccHeader))
            .map { MessageParser.emailAddress($0).lowercased() }
            .filter { !$0.isEmpty }
    }

    /// "The message is only sent to you": To and Cc name you and no one else.
    static func isOnlyToMe(_ m: Message, me: String) -> Bool {
        // shortcut: send-as aliases and address variants (dots, +tags,
        // googlemail.com) are not "you": such mail stays archived.
        let to = recipients(m)
        return !to.isEmpty && to.allSatisfy { $0 == me }
    }

    /// "Someone adds you to the To or Cc fields": you are on To or Cc and
    /// were not on the previous message someone else sent. With no earlier
    /// message there is nothing you were added to.
    static func addsMe(_ m: Message, earlier: ArraySlice<Message>, me: String) -> Bool {
        guard recipients(m).contains(me) else { return false }
        guard let previous = earlier.last(where: {
            MessageParser.emailAddress($0.fromHeader).lowercased() != me
        }) else { return false }
        return !recipients(previous).contains(me)
    }

    // MARK: - Database

    static func record(_ db: Database, accountId: String, gmailThreadId: String) throws -> MutedThread? {
        try MutedThread.fetchOne(db, key: ["accountId": accountId, "gmailThreadId": gmailThreadId])
    }

    /// The thread row's `mutedAt` changed (mute, unmute, undo, Move to
    /// inbox): the record follows. A new mute starts with no watermarks.
    static func store(_ db: Database, thread: MailThread) throws {
        let existing = try record(db, accountId: thread.accountId, gmailThreadId: thread.gmailThreadId)
        guard let mutedAt = thread.mutedAt else {
            _ = try existing?.delete(db)
            return
        }
        guard existing?.mutedAt != mutedAt else { return }
        try MutedThread(accountId: thread.accountId, gmailThreadId: thread.gmailThreadId,
                        mutedAt: mutedAt).save(db)
    }

    static func forget(_ db: Database, accountId: String, gmailThreadId: String) throws {
        _ = try record(db, accountId: accountId, gmailThreadId: gmailThreadId)?.delete(db)
    }

    /// Mail deleted on Gmail (history `messagesDeleted`, gone from the
    /// listing, a 404): the records of the conversations it left with no
    /// message go ("deleted means gone"). Not for a prune by date: that
    /// mail is still on Gmail, and the mute is kept for its next reply.
    static func forgetEmptied(_ db: Database, accountId: String, threadKeys: Set<String>) throws {
        let prefix = "\(accountId):"
        for key in threadKeys where key.hasPrefix(prefix) {
            let gone = try Message.filter(Column("threadId") == key).fetchCount(db) == 0
            if gone {
                try forget(db, accountId: accountId, gmailThreadId: String(key.dropFirst(prefix.count)))
            }
        }
    }

    /// Gmail refused `refused`: the messages of its mute archive stay in the
    /// Inbox (`keptThrough`), so the derive that follows does not queue them
    /// again and the refusal is reported once.
    static func keep(_ db: Database, accountId: String, gmailThreadId: String,
                     refused: RemoteThreadChange) throws {
        guard var mute = try record(db, accountId: accountId, gmailThreadId: gmailThreadId) else { return }
        // Only a row that is nothing but the mute's archive: a refusal of a
        // row folded with the user's own edit may be that edit's fault, and
        // the archive is queued again alone by the derive that follows.
        guard refused.steps.allSatisfy(isMuteArchive) else { return }
        let ids = refused.steps.flatMap { step -> [String] in
            guard case .modifyMessages(let ids, let add, let remove) = step,
                  add.isEmpty, remove == ["INBOX"] else { return [] }
            return ids.map { "\(accountId):\($0)" }
        }
        guard !ids.isEmpty else { return }
        guard let newest = try Message.select(max(Column("date")), as: Date.self)
            .filter(ids.contains(Column("id"))).fetchOne(db) else { return }
        mute.keptThrough = max(mute.keptThrough ?? newest, newest)
        try mute.update(db)
    }

    /// The derive's side effects: the record's watermark, the end of the
    /// mute, and the Gmail archive of what was filed (through the edit
    /// queue). Every derive until history reports the archive sees the same
    /// messages: an archive already queued is not queued again, and one
    /// that covers more messages replaces the one it extends.
    static func settle(_ db: Database, _ mute: MutedThread, verdict: Verdict) throws {
        if verdict.unmute {
            try mute.delete(db)
            return
        }
        if verdict.confirmedThrough != mute.confirmedThrough {
            var updated = mute
            updated.confirmedThrough = verdict.confirmedThrough
            try updated.update(db)
        }
        guard !verdict.filed.isEmpty else { return }
        let change = RemoteThreadChange.modifyMessages(ids: verdict.filed.sorted(), remove: ["INBOX"])
        if var row = try PendingThreadOp
            .filter(Column("accountId") == mute.accountId && Column("gmailThreadId") == mute.gmailThreadId)
            .fetchOne(db), let queued = row.change {
            var steps = queued.steps
            if steps.contains(change) { return }
            if let i = steps.firstIndex(where: { isArchive($0, within: verdict.filed) }) {
                steps[i] = change
                row.changeJSON = PendingThreadOp.encode(RemoteThreadChange.ordered(steps))
                row.updatedAt = Date()
                try row.update(db)
                return
            }
        }
        try PendingThreadOp.enqueue(db, accountId: mute.accountId,
                                    gmailThreadId: mute.gmailThreadId, change: change)
    }

    private static func isMuteArchive(_ step: RemoteThreadChange) -> Bool {
        guard case .modifyMessages(_, let add, let remove) = step else { return false }
        return add.isEmpty && remove == ["INBOX"]
    }

    private static func isArchive(_ step: RemoteThreadChange, within filed: Set<String>) -> Bool {
        guard case .modifyMessages(let ids, let add, let remove) = step else { return false }
        return add.isEmpty && remove == ["INBOX"] && Set(ids).isSubset(of: filed)
    }
}

extension RemoteThreadChange {
    /// The steps of a sequence, or the change itself.
    var steps: [RemoteThreadChange] {
        if case .sequence(let steps) = self { return steps }
        return [self]
    }
}
