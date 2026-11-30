import XCTest
import GRDB

/// Mute on this Mac only (`MutedThreads`): a new message in a muted
/// conversation is archived again on sync, locally and on Gmail through the
/// edit queue, unless Gmail's documented exceptions keep it in the Inbox.
final class MutedThreadsTests: XCTestCase {
    private let account = "me@example.com"
    private let mutedAt = Date(timeIntervalSince1970: 1_700_000_500)

    // MARK: - Fixtures

    private func key(_ id: String) -> String { "\(account):\(id)" }

    private func makeDB() throws -> DatabaseQueue {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        try q.write { db in
            try Account(id: self.account, displayName: "Me", historyId: nil,
                        lastSyncAt: nil, senderName: "").save(db)
        }
        return q
    }

    private func message(_ thread: String, _ n: Int, labels: String = "INBOX UNREAD",
                         from: String = "ann@example.com",
                         to: String? = nil, cc: String = "",
                         date: Date) -> Message {
        Message(id: "\(account):m-\(thread)-\(n)", accountId: account,
                gmailId: "m-\(thread)-\(n)", threadId: key(thread),
                fromHeader: from, toHeader: to ?? "\(account), bob@example.com",
                ccHeader: cc, bccHeader: "",
                subject: "Plans", date: date, snippet: "", bodyText: "",
                bodyHTML: nil, messageIdHeader: "", referencesHeader: "",
                labelIds: labels, isUnread: labels.contains("UNREAD"),
                hasAttachment: false)
    }

    private func insert(_ q: DatabaseQueue, _ m: Message) throws {
        try q.write { db in
            try m.insert(db)
            try SyncEngine.deriveThreads(db, for: [m.threadId], accountId: self.account)
        }
    }

    /// A conversation of one message, muted at `mutedAt`, with Gmail's
    /// history of the archive applied (the message has lost INBOX).
    private func mutedConversation(_ q: DatabaseQueue, _ id: String = "t1") throws {
        try insert(q, message(id, 0, labels: "UNREAD", date: mutedAt.addingTimeInterval(-60)))
        try q.write { db in
            let before = try XCTUnwrap(MailThread.fetchOne(db, key: self.key(id)))
            var muted = before
            ConversationAction.mute.apply(&muted, now: self.mutedAt)
            try OptimisticThreadWrite.updateChangedColumns(db, from: before, to: muted)
        }
    }

    private func thread(_ q: DatabaseQueue, _ id: String = "t1") throws -> MailThread {
        try XCTUnwrap(try q.read { try MailThread.fetchOne($0, key: self.key(id)) })
    }

    private func queued(_ q: DatabaseQueue) throws -> [String: RemoteThreadChange] {
        try q.read { db in
            Dictionary(uniqueKeysWithValues: try PendingThreadOp.fetchAll(db).compactMap { row in
                row.change.map { (row.gmailThreadId, $0) }
            })
        }
    }

    private func badge(_ q: DatabaseQueue) throws -> Int {
        try q.read {
            try SidebarCounts.fetch(db: $0, activeAccount: nil, badgeAccount: nil,
                                    now: Date(), hideCategories: []).badge
        }
    }

    // MARK: - Re-archive on sync

    /// A reply to everyone arrives with INBOX: DreaMail files it away, as
    /// Gmail's mute would, and queues the archive of that message for Gmail.
    func testNewMessageInMutedConversationIsArchivedAgain() throws {
        let q = try makeDB()
        try mutedConversation(q)
        let badgeBefore = try badge(q)
        try insert(q, message("t1", 1, date: mutedAt.addingTimeInterval(60)))

        let row = try thread(q)
        XCTAssertTrue(row.isMuted)
        XCTAssertFalse(row.inInbox, "the reply must not bring it back to the Inbox")
        XCTAssertTrue(row.isUnread)
        XCTAssertEqual(try badge(q), badgeBefore, "nor raise the badge")
        XCTAssertEqual(try queued(q)["t1"],
                       .modifyMessages(ids: ["m-t1-1"], add: [], remove: ["INBOX"]),
                       "only the new message is archived on Gmail, never with MUTED")
        let candidates = try q.read { try NewMailNotifications.unreadInboxCandidates($0, now: Date()) }
        XCTAssertFalse(candidates.contains { $0.id == self.key("t1") }, "nor notify")
    }

    /// Once Gmail took the archive (history removes INBOX), nothing more
    /// is queued and the conversation stays archived.
    func testConfirmedArchiveQueuesNothingMore() throws {
        let q = try makeDB()
        try mutedConversation(q)
        try insert(q, message("t1", 1, date: mutedAt.addingTimeInterval(60)))
        try q.write { db in
            try db.execute(sql: "DELETE FROM pendingThreadOp")
            try db.execute(sql: "UPDATE message SET labelIds = 'UNREAD' WHERE gmailId = 'm-t1-1'")
            try SyncEngine.deriveThreads(db, for: [self.key("t1")], accountId: self.account)
        }
        XCTAssertFalse(try thread(q).inInbox)
        XCTAssertEqual(try queued(q), [:])
    }

    /// Not muted: the same reply lands in the Inbox and nothing is queued.
    func testUnmutedConversationGetsItsReplyInTheInbox() throws {
        let q = try makeDB()
        try mutedConversation(q)
        try q.write { db in
            let before = try XCTUnwrap(MailThread.fetchOne(db, key: self.key("t1")))
            var unmuted = before
            ConversationAction.unmute.apply(&unmuted)
            try OptimisticThreadWrite.updateChangedColumns(db, from: before, to: unmuted)
        }
        try insert(q, message("t1", 1, date: mutedAt.addingTimeInterval(60)))
        let row = try thread(q)
        XCTAssertFalse(row.isMuted)
        XCTAssertTrue(row.inInbox)
        XCTAssertEqual(try queued(q), [:])
    }

    /// Gmail: "The message is only sent to you." It reaches the Inbox and
    /// the conversation stays muted.
    func testMessageOnlyToMeReachesTheInbox() throws {
        let q = try makeDB()
        try mutedConversation(q)
        try insert(q, message("t1", 1, to: "Me <\(account)>", date: mutedAt.addingTimeInterval(60)))
        let row = try thread(q)
        XCTAssertTrue(row.inInbox)
        XCTAssertTrue(row.isMuted)
        XCTAssertEqual(try queued(q), [:])
    }

    /// Gmail: "Someone adds you to the To or Cc fields."
    func testBeingAddedToCcReachesTheInbox() throws {
        let q = try makeDB()
        try insert(q, message("t1", 0, labels: "UNREAD", to: "list@example.com",
                              date: mutedAt.addingTimeInterval(-60)))
        try q.write { db in
            let before = try XCTUnwrap(MailThread.fetchOne(db, key: self.key("t1")))
            var muted = before
            ConversationAction.mute.apply(&muted, now: self.mutedAt)
            try OptimisticThreadWrite.updateChangedColumns(db, from: before, to: muted)
        }
        // Still not addressed to me: filed away.
        try insert(q, message("t1", 1, to: "list@example.com", date: mutedAt.addingTimeInterval(60)))
        XCTAssertFalse(try thread(q).inInbox)
        // Someone adds me to Cc.
        try insert(q, message("t1", 2, to: "list@example.com", cc: "Me <\(account)>",
                              date: mutedAt.addingTimeInterval(120)))
        let row = try thread(q)
        XCTAssertTrue(row.inInbox)
        XCTAssertTrue(row.isMuted)
        XCTAssertEqual(try queued(q)["t1"],
                       .modifyMessages(ids: ["m-t1-1"], add: [], remove: ["INBOX"]),
                       "the earlier reply stays archived")
    }

    /// Already on To with others, and still: not "added", so filed away.
    func testStayingOnToIsNotBeingAdded() {
        let first = message("t1", 0, date: mutedAt.addingTimeInterval(-60))
        let reply = message("t1", 1, date: mutedAt.addingTimeInterval(60))
        XCTAssertEqual(MutedThreads.filedAway(mutedAt: mutedAt, accountId: account,
                                              messages: [reply, first]),
                       ["m-t1-1"])
    }

    /// The messages the conversation held when it was muted are archived
    /// by the mute's own Gmail edit; the filter leaves them alone, so a move
    /// back to the Inbox on gmail.com is not fought.
    func testMessagesFromBeforeTheMuteAreLeftAlone() {
        let old = message("t1", 0, date: mutedAt.addingTimeInterval(-60))
        XCTAssertEqual(MutedThreads.filedAway(mutedAt: mutedAt, accountId: account,
                                              messages: [old]), [])
        XCTAssertEqual(MutedThreads.applying(mutedAt: nil, accountId: account, to: [old]), [old])
    }

    /// Account removal: the mute is a thread column, gone with the account
    /// (DEC-019); the other account keeps its own.
    func testAccountRemovalPurgesTheMutes() throws {
        let q = try makeDB()
        try mutedConversation(q)
        let other = "other@example.com"
        try q.write { db in
            try Account(id: other, displayName: "O", historyId: nil,
                        lastSyncAt: nil, senderName: "").save(db)
            var t = try XCTUnwrap(MailThread.fetchOne(db, key: self.key("t1")))
            t.id = "\(other):t1"
            t.accountId = other
            try t.insert(db)
            try AccountLifecycle.purgeAccount(db, id: self.account)
        }
        try q.read { db in
            XCTAssertEqual(try String.fetchAll(db, sql: "SELECT id FROM thread WHERE mutedAt IS NOT NULL"),
                           ["\(other):t1"])
        }
    }
}

/// v77: "Snoozed in Gmail" is gone (the API exposes no snooze), and local
/// snoozes keep working across the migration.
final class LocalSnoozeMigrationTests: XCTestCase {
    func testV77DropsGmailSnoozeAndKeepsLocalSnoozes() throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q, upTo: "v76")
        let wake = Date(timeIntervalSince1970: 1_900_000_000)
        try q.write { db in
            try Account(id: "a@example.com", displayName: "A", historyId: nil,
                        lastSyncAt: nil, senderName: "").insert(db)
            for (id, snooze, gmail) in [("local", wake as Date?, 0), ("gmail", nil, 1)] {
                try db.execute(sql: """
                    INSERT INTO thread (id, accountId, gmailThreadId, subject, snippet, fromDisplay,
                                        lastDate, isUnread, isStarred, inInbox, inTrash, labelIds,
                                        snoozeUntil, participants, messageCount, hasAttachment,
                                        gmailSnoozed)
                    VALUES (?, 'a@example.com', ?, 'S', '', 'F', ?, 0, 0, 0, 0, '', ?, 'F', 1, 0, ?)
                    """, arguments: ["a@example.com:\(id)", id, wake, snooze, gmail])
            }
        }
        try AppDatabase.migrator.migrate(q)
        try q.read { db in
            let columns = try db.columns(in: "thread").map(\.name)
            XCTAssertFalse(columns.contains("gmailSnoozed"))
            XCTAssertTrue(columns.contains("mutedAt"))
            XCTAssertFalse(try db.indexes(on: "thread").contains { $0.name == "thread_gmail_snoozed" })

            let before = wake.addingTimeInterval(-60)
            XCTAssertEqual(try ThreadListQuery.snoozed(now: before).fetchAll(db).map(\.gmailThreadId),
                           ["local"], "only the snooze set here is listed")
            XCTAssertEqual(try ThreadListQuery.dueSnoozes(now: before).fetchCount(db), 0)
            XCTAssertEqual(try ThreadListQuery.dueSnoozes(now: wake.addingTimeInterval(1))
                .fetchAll(db).map(\.gmailThreadId), ["local"], "it comes back at its time")
            XCTAssertNil(try MailThread.fetchOne(db, key: "a@example.com:local")?.mutedAt)
        }
    }
}
