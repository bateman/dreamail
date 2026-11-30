import Foundation
import GRDB

/// Mute on this Mac only. The Gmail API has no usable mute (Gmail refuses
/// the `MUTED` label), so DreaMail keeps Gmail's behaviour itself:
///
/// - Muting archives the conversation on Gmail (INBOX removed, which the
///   API allows) and records `MailThread.mutedAt` here.
/// - Mail that arrives later in a muted conversation skips the Inbox: the
///   derive leaves out its INBOX, and the same messages are archived on
///   Gmail through the edit queue (`PendingThreadOp`, sent ahead of the next
///   sync), so Gmail web agrees once it lands.
/// - Gmail's documented exceptions (support.google.com/mail/answer/16594169,
///   "You can still receive a message in your inbox if"): the message is
///   only sent to you, or someone adds you to "To" or "Cc". Such a message
///   keeps INBOX; the conversation stays muted (assumption: the page does
///   not say it unmutes). The third exception, mail sent to a Google Group
///   you are in, cannot be told from the headers: such mail stays archived.
///
/// "You" is the account's own address (send-as aliases are not).
///
/// Only mail Gmail received after the mute is filtered (`Message.date` is
/// Gmail's internalDate): the messages the conversation held when it was
/// muted are archived by the mute's own Gmail edit, and a move back to the
/// Inbox on gmail.com is not fought.
enum MutedThreads {
    /// The messages, newest first as the derive reads them, with INBOX left
    /// out of those the mute files away.
    static func applying(mutedAt: Date?, accountId: String, to messages: [Message]) -> [Message] {
        guard let mutedAt else { return messages }
        let filed = filedAway(mutedAt: mutedAt, accountId: accountId, messages: messages)
        guard !filed.isEmpty else { return messages }
        return messages.map { m in
            guard filed.contains(m.gmailId) else { return m }
            var edited = m
            edited.labelIds = SyncEngine.applyLabelDelta(labelIds: m.labelIds, add: [], remove: ["INBOX"])
            return edited
        }
    }

    /// Gmail ids of the messages that hold INBOX but that Gmail's mute would
    /// have kept out of it. `messages` in any order.
    static func filedAway(mutedAt: Date, accountId: String, messages: [Message]) -> Set<String> {
        let me = accountId.lowercased()
        let chronological = messages.sorted { $0.date < $1.date }
        var filed = Set<String>()
        for (index, m) in chronological.enumerated()
        where m.date > mutedAt && SyncEngine.labelIdsContain(m.labelIds, "INBOX") {
            if isOnlyToMe(m, me: me) { continue }
            if addsMe(m, earlier: chronological[..<index], me: me) { continue }
            filed.insert(m.gmailId)
        }
        return filed
    }

    /// Lowercased mailboxes on To and Cc.
    static func recipients(_ m: Message) -> [String] {
        (MessageParser.splitAddresses(m.toHeader) + MessageParser.splitAddresses(m.ccHeader))
            .map { MessageParser.emailAddress($0).lowercased() }
            .filter { !$0.isEmpty }
    }

    /// "The message is only sent to you": To and Cc name you and no one else.
    static func isOnlyToMe(_ m: Message, me: String) -> Bool {
        // shortcut: send-as aliases are not "you", so mail addressed only to
        // an alias stays archived (the mute errs on the quiet side).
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

    /// Archives on Gmail what the derive filed away, through the edit
    /// queue (folded into the thread's queued edit when there is one). Every
    /// derive until history reports the archive sees the same messages: an
    /// archive already queued is not queued again, so the row cannot grow.
    static func queueArchive(_ db: Database, accountId: String, gmailThreadId: String,
                             mutedAt: Date?, messages: [Message]) throws {
        guard let mutedAt else { return }
        let filed = filedAway(mutedAt: mutedAt, accountId: accountId, messages: messages)
        guard !filed.isEmpty else { return }
        let change = RemoteThreadChange.modifyMessages(ids: filed.sorted(), remove: ["INBOX"])
        let queued = try PendingThreadOp
            .filter(Column("accountId") == accountId && Column("gmailThreadId") == gmailThreadId)
            .fetchOne(db)?.change
        if let queued, queued == change || queued.steps.contains(change) { return }
        try PendingThreadOp.enqueue(db, accountId: accountId, gmailThreadId: gmailThreadId,
                                    change: change)
    }
}

private extension RemoteThreadChange {
    var steps: [RemoteThreadChange] {
        if case .sequence(let steps) = self { return steps }
        return [self]
    }
}
