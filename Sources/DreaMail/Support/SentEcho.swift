import Foundation
import GRDB

/// A reply shown in its conversation the moment Send is pressed, as Gmail
/// does, while the undo-send window runs. It is a local message row whose
/// Gmail id starts with `idPrefix`: Undo or a send that does not go deletes
/// it, and the message Gmail stores replaces it in one transaction, so the
/// conversation never shows it twice. Pure over a `Database` — unit-tested.
enum SentEcho {
    static let idPrefix = "dreamail-echo-"

    static func isEcho(_ message: Message) -> Bool { message.gmailId.hasPrefix(idPrefix) }

    /// The local conversation `send` threads the message into, or nil when
    /// Gmail starts a new one (a new message, a forward) or the thread
    /// belongs to another mailbox (`SendThreading.apiThreadId`).
    static func threadId(replyThreadId: String?, draftThreadId: String?,
                         apiAccountId: String) -> String? {
        guard let local = SendThreading.localThreadId(replyThreadId: replyThreadId,
                                                      draftThreadId: draftThreadId),
              local.contains(":"),
              SendThreading.apiThreadId(localThreadId: local, apiAccountId: apiAccountId) != nil
        else { return nil }
        return local
    }

    /// The row `envelope` and `content` show as until Gmail has the message.
    static func message(threadId: String, accountId: String,
                        envelope: MIMEBuilder.Envelope, content: MIMEBuilder.Content,
                        date: Date = Date()) -> Message {
        let gmailId = idPrefix + UUID().uuidString.lowercased()
        let snippet = content.bodyText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return Message(
            id: "\(accountId):\(gmailId)", accountId: accountId, gmailId: gmailId,
            threadId: threadId, fromHeader: envelope.from,
            toHeader: envelope.to, ccHeader: envelope.cc, bccHeader: envelope.bcc,
            subject: envelope.subject, date: date, snippet: String(snippet.prefix(200)),
            bodyText: content.bodyText, bodyHTML: content.bodyHTML,
            messageIdHeader: envelope.messageId ?? "",
            referencesHeader: envelope.references ?? "",
            labelIds: "SENT", isUnread: false, hasAttachment: !content.attachments.isEmpty,
            // Parsed, no header: the pane asks Gmail for nothing.
            listUnsubscribe: "")
    }

    /// Writes `echo` and re-derives its conversation (snippet, date, "me").
    static func insert(_ db: Database, _ echo: Message) throws -> Set<String> {
        try SyncEngine.upsertDerivingThreads(
            db, items: [.init(message: echo, attachments: [])], accountId: echo.accountId)
    }

    /// Takes `echo` out of its conversation; false when it was already gone.
    static func remove(_ db: Database, _ echo: Message) throws -> Bool {
        try SyncEngine.deleteLocalMessage(
            db, messageId: echo.id, threadId: echo.threadId, accountId: echo.accountId) != .missing
    }

    /// Every echo a quit or a crash left behind: the sync brings the sent
    /// ones back from Gmail. Returns the conversations touched. A range
    /// of the primary key per account: `gmailId` has no index.
    static func removeAll(_ db: Database) throws -> Set<String> {
        var echoes: [Message] = []
        for account in try String.fetchAll(db, sql: "SELECT id FROM account") {
            echoes += try Message.fetchAll(
                db, sql: "SELECT * FROM message WHERE id >= ? AND id < ?",
                arguments: ["\(account):\(idPrefix)", "\(account):dreamail-echo."])
        }
        for echo in echoes { _ = try remove(db, echo) }
        return Set(echoes.map(\.threadId))
    }
}
