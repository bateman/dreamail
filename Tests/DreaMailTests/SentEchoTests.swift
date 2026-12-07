import XCTest
import GRDB

/// A reply shows in its conversation during the undo-send window
/// (`SentEcho`), goes on Undo or a failed send, and is replaced, never
/// doubled, by the message Gmail stores.
final class SentEchoTests: XCTestCase {
    private let account = "a@x.com"
    private var thread: String { "\(account):t1" }

    private func makeDB() throws -> DatabaseQueue {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        try q.write { db in
            try Account(id: account, displayName: "A", historyId: nil,
                        lastSyncAt: nil, senderName: "").insert(db)
            let inbound = Message(
                id: "\(account):m1", accountId: account, gmailId: "m1", threadId: thread,
                fromHeader: "Bob <b@x.com>", toHeader: account, ccHeader: "", subject: "Hi",
                date: Date(timeIntervalSince1970: 100), snippet: "hello there",
                bodyText: "hello there", bodyHTML: nil, messageIdHeader: "<m1@x.com>",
                referencesHeader: "", labelIds: "INBOX", isUnread: false, hasAttachment: false)
            try SyncEngine.upsertDerivingThreads(
                db, items: [.init(message: inbound, attachments: [])], accountId: account)
        }
        return q
    }

    private func echo(date: Date = Date(timeIntervalSince1970: 200)) -> Message {
        SentEcho.message(
            threadId: thread, accountId: account,
            envelope: .init(from: "Ann <\(account)>", to: "b@x.com", subject: "Re: Hi",
                            inReplyTo: "<m1@x.com>", references: "<m1@x.com>",
                            messageId: "<e1@dreamail.local>"),
            content: .init(bodyText: "Thanks,\n  see you", bodyHTML: "<p>Thanks</p>"),
            date: date)
    }

    func testShownInItsConversationAtOnce() throws {
        let q = try makeDB()
        let e = echo()
        try q.write { db in
            XCTAssertEqual(try SentEcho.insert(db, e), [thread])
            let row = try XCTUnwrap(try MailThread.fetchOne(db, key: thread))
            XCTAssertEqual(row.snippet, "Thanks, see you")
            XCTAssertEqual(row.lastDate, e.date)
            XCTAssertEqual(row.messageCount, 2)
            XCTAssertTrue(row.participants.contains("me"))
            XCTAssertTrue(row.inSent)
            XCTAssertEqual(try MessageBody.fetchOne(db, key: e.id)?.bodyHTML, "<p>Thanks</p>")
        }
        XCTAssertTrue(e.gmailId.hasPrefix(SentEcho.idPrefix))
    }

    func testUndoOrFailureRestoresTheConversation() throws {
        let q = try makeDB()
        let before = try q.read { try MailThread.fetchOne($0, key: thread) }
        let e = echo()
        try q.write { db in
            _ = try SentEcho.insert(db, e)
            XCTAssertTrue(try SentEcho.remove(db, e))
            XCTAssertFalse(try SentEcho.remove(db, e), "a second removal is a no-op")
            XCTAssertNil(try Message.fetchOne(db, key: e.id))
            XCTAssertEqual(try MailThread.fetchOne(db, key: thread), before)
        }
    }

    func testStoredMessageReplacesTheEchoWithoutDuplicate() throws {
        let q = try makeDB()
        let e = echo()
        var real = e
        real.id = "\(account):s1"
        real.gmailId = "s1"
        try q.write { db in
            _ = try SentEcho.insert(db, e)
            try SyncEngine.replaceLocalDraft(db, replacing: e,
                                             with: .init(message: real, attachments: []))
            let ids = try String.fetchAll(
                db, sql: "SELECT id FROM message WHERE threadId = ? ORDER BY date", arguments: [thread])
            XCTAssertEqual(ids, ["\(account):m1", real.id])
            XCTAssertEqual(try MailThread.fetchOne(db, key: thread)?.messageCount, 2)
        }
    }

    func testLeftoversAreRemovedAtLaunch() throws {
        let q = try makeDB()
        try q.write { db in
            _ = try SentEcho.insert(db, echo())
            XCTAssertEqual(try SentEcho.removeAll(db), [thread])
            XCTAssertEqual(try Message.filter(Column("threadId") == thread).fetchCount(db), 1)
            XCTAssertEqual(try SentEcho.removeAll(db), [])
        }
    }

    /// The send paths that do not deliver take the echo out (read from
    /// the source: they need Gmail to run).
    func testEveryUnsentPathRemovesTheEcho() throws {
        let store = try ForkIdentityTests.repoFile("Sources/DreaMail/App/MailStore+Compose.swift")
        let undo = try XCTUnwrap(store.range(of: "func cancelPendingSend() {"))
        let undoEnd = try XCTUnwrap(store.range(of: "\n    }\n", range: undo.upperBound..<store.endIndex))
        XCTAssertTrue(store[undo.upperBound..<undoEnd.lowerBound].contains("removeSentEcho(p.echo)"))
        let perform = try XCTUnwrap(store.range(of: "private func performSend(_ p: PendingSend) async {"))
        let body = store[perform.upperBound...]
        XCTAssertLessThan(
            try XCTUnwrap(body.range(of: "if outcome != .sent { removeSentEcho(p.echo) }")).lowerBound,
            try XCTUnwrap(body.range(of: "switch outcome {")).lowerBound)
        XCTAssertTrue(store.contains("rawMessage: p.rawMessage, replacingEcho: p.echo)"),
                      "a delivered message replaces its echo")
    }

    func testOnlyAConversationOfTheSendingMailbox() {
        XCTAssertEqual(SentEcho.threadId(replyThreadId: thread, draftThreadId: nil,
                                         apiAccountId: account), thread)
        XCTAssertEqual(SentEcho.threadId(replyThreadId: nil, draftThreadId: thread,
                                         apiAccountId: account), thread)
        // A new message or a forward: Gmail starts a new conversation.
        XCTAssertNil(SentEcho.threadId(replyThreadId: nil, draftThreadId: nil,
                                       apiAccountId: account))
        XCTAssertNil(SentEcho.threadId(replyThreadId: "c@y.com:t9", draftThreadId: nil,
                                       apiAccountId: account))
    }
}
