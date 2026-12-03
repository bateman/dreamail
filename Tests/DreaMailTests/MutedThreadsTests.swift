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
        try insert(q, message(id, 0, labels: "UNREAD", date: mutedAt.addingTimeInterval(-600)))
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

    private func record(_ q: DatabaseQueue, _ id: String = "t1") throws -> MutedThread? {
        try q.read { try MutedThreads.record($0, accountId: self.account, gmailThreadId: id) }
    }

    /// Gmail's history: the message lost (or regained) INBOX.
    private func gmailSets(_ q: DatabaseQueue, _ gmailId: String, labels: String) throws {
        try q.write { db in
            try db.execute(sql: "UPDATE message SET labelIds = ? WHERE gmailId = ?",
                           arguments: [labels, gmailId])
            try SyncEngine.deriveThreads(db, for: [self.key("t1")], accountId: self.account)
        }
    }

    // MARK: - Re-archive on sync

    /// A reply to everyone arrives with INBOX: DreaMail files it away, as
    /// Gmail's mute would, and queues the archive of that message for Gmail.
    func testNewMessageInMutedConversationIsArchivedAgain() throws {
        let q = try makeDB()
        try mutedConversation(q)
        XCTAssertNotNil(try record(q), "the mute is recorded")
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

    /// Once Gmail took the archive, nothing more is queued, the watermark
    /// moves, and the conversation stays archived.
    func testConfirmedArchiveQueuesNothingMore() throws {
        let q = try makeDB()
        try mutedConversation(q)
        let replyDate = mutedAt.addingTimeInterval(60)
        try insert(q, message("t1", 1, date: replyDate))
        try q.write { try $0.execute(sql: "DELETE FROM pendingThreadOp") }
        try gmailSets(q, "m-t1-1", labels: "UNREAD")
        XCTAssertFalse(try thread(q).inInbox)
        XCTAssertEqual(try queued(q), [:])
        XCTAssertEqual(try record(q)?.confirmedThrough, replyDate)
    }

    /// The same derive repeated (history replays, other label changes)
    /// does not grow the queued row; a second reply extends it in place.
    func testQueuedArchiveDoesNotGrow() throws {
        let q = try makeDB()
        try mutedConversation(q)
        try insert(q, message("t1", 1, date: mutedAt.addingTimeInterval(60)))
        try q.write { db in
            try SyncEngine.deriveThreads(db, for: [self.key("t1")], accountId: self.account)
            try SyncEngine.deriveThreads(db, for: [self.key("t1")], accountId: self.account)
        }
        XCTAssertEqual(try queued(q)["t1"],
                       .modifyMessages(ids: ["m-t1-1"], add: [], remove: ["INBOX"]))
        try insert(q, message("t1", 2, date: mutedAt.addingTimeInterval(120)))
        XCTAssertEqual(try queued(q)["t1"],
                       .modifyMessages(ids: ["m-t1-1", "m-t1-2"], add: [], remove: ["INBOX"]))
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
        XCTAssertNil(try record(q), "unmute removes the record")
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
                              date: mutedAt.addingTimeInterval(-600)))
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
        let first = message("t1", 0, date: mutedAt.addingTimeInterval(-600))
        let reply = message("t1", 1, date: mutedAt.addingTimeInterval(60))
        let mute = MutedThread(accountId: account, gmailThreadId: "t1", mutedAt: mutedAt)
        XCTAssertEqual(MutedThreads.verdict(mute, accountId: account, messages: [reply, first]).filed,
                       ["m-t1-1"])
    }

    /// The messages the conversation held when it was muted are archived
    /// by the mute's own Gmail edit; the filter leaves them alone.
    func testMessagesFromBeforeTheMuteAreLeftAlone() {
        let old = message("t1", 0, date: mutedAt.addingTimeInterval(-600))
        let mute = MutedThread(accountId: account, gmailThreadId: "t1", mutedAt: mutedAt)
        XCTAssertEqual(MutedThreads.verdict(mute, accountId: account, messages: [old]),
                       MutedThreads.Verdict())
    }

    /// Mail received just before the mute by Gmail's clock (this Mac's
    /// clock may run ahead) still counts as later mail.
    func testClockMarginCoversMailJustBeforeTheMute() {
        let early = message("t1", 1, date: mutedAt.addingTimeInterval(-30))
        let mute = MutedThread(accountId: account, gmailThreadId: "t1", mutedAt: mutedAt)
        XCTAssertEqual(MutedThreads.verdict(mute, accountId: account, messages: [early]).filed,
                       ["m-t1-1"])
    }

    // MARK: - Moved back, refused, pruned

    /// A reply DreaMail archived (Gmail confirmed it) holds INBOX again:
    /// moved to the Inbox on gmail.com or the phone. As Gmail's "Move to
    /// inbox", that unmutes, and DreaMail does not archive it again.
    func testMoveToInboxElsewhereUnmutes() throws {
        let q = try makeDB()
        try mutedConversation(q)
        try insert(q, message("t1", 1, date: mutedAt.addingTimeInterval(60)))
        try q.write { try $0.execute(sql: "DELETE FROM pendingThreadOp") }
        try gmailSets(q, "m-t1-1", labels: "UNREAD")
        try gmailSets(q, "m-t1-1", labels: "INBOX UNREAD")
        let row = try thread(q)
        XCTAssertTrue(row.inInbox)
        XCTAssertFalse(row.isMuted)
        XCTAssertNil(try record(q))
        XCTAssertEqual(try queued(q), [:])
    }

    /// An older reply still on its way to the archive and a newer own reply
    /// (no INBOX): the watermark must not pass the pending one, or its
    /// INBOX would read as "moved back" on the next derive.
    func testPendingArchiveIsNotTakenForAMoveBack() throws {
        let q = try makeDB()
        try mutedConversation(q)
        try insert(q, message("t1", 1, date: mutedAt.addingTimeInterval(60)))
        try insert(q, message("t1", 2, labels: "SENT", from: account,
                              to: "ann@example.com", date: mutedAt.addingTimeInterval(120)))
        try q.write { db in
            try SyncEngine.deriveThreads(db, for: [self.key("t1")], accountId: self.account)
        }
        let row = try thread(q)
        XCTAssertTrue(row.isMuted)
        XCTAssertFalse(row.inInbox)
        XCTAssertEqual(try record(q)?.confirmedThrough, mutedAt.addingTimeInterval(-600),
                       "the watermark stops before the reply still on its way")
    }

    /// Muted, no later mail, then moved to the Inbox on gmail.com: once
    /// Gmail had the mute's archive, INBOX on those messages is a move back.
    func testMoveToInboxElsewhereWithoutLaterMailUnmutes() throws {
        let q = try makeDB()
        try mutedConversation(q)
        try q.write { db in
            try SyncEngine.deriveThreads(db, for: [self.key("t1")], accountId: self.account)
        }
        XCTAssertEqual(try record(q)?.confirmedThrough, mutedAt.addingTimeInterval(-600))
        try gmailSets(q, "m-t1-0", labels: "INBOX UNREAD")
        let row = try thread(q)
        XCTAssertTrue(row.inInbox)
        XCTAssertFalse(row.isMuted)
        XCTAssertNil(try record(q))
    }

    /// Before Gmail has the mute's archive, INBOX on the old messages is
    /// that archive on its way, not a move back.
    func testUnconfirmedMuteIsNotTakenForAMoveBack() throws {
        let q = try makeDB()
        try insert(q, message("t1", 0, date: mutedAt.addingTimeInterval(-600)))
        try q.write { db in
            let before = try XCTUnwrap(MailThread.fetchOne(db, key: self.key("t1")))
            var muted = before
            ConversationAction.mute.apply(&muted, now: self.mutedAt)
            try OptimisticThreadWrite.updateChangedColumns(db, from: before, to: muted)
            try SyncEngine.deriveThreads(db, for: [self.key("t1")], accountId: self.account)
        }
        XCTAssertTrue(try thread(q).isMuted)
        XCTAssertNil(try record(q)?.confirmedThrough)
        XCTAssertEqual(try queued(q), [:], "the old message is the mute's own edit, not filed")
    }

    /// A message in the Spam is not "archived": its "Not spam" (INBOX back)
    /// must not read as a move to the Inbox.
    func testNotSpamIsNotAMoveBack() throws {
        let q = try makeDB()
        try mutedConversation(q)
        try insert(q, message("t1", 1, labels: "SPAM UNREAD", date: mutedAt.addingTimeInterval(60)))
        try insert(q, message("t1", 2, labels: "UNREAD", date: mutedAt.addingTimeInterval(120)))
        try gmailSets(q, "m-t1-1", labels: "INBOX UNREAD")
        let row = try thread(q)
        XCTAssertTrue(row.isMuted)
        XCTAssertFalse(row.inInbox, "the message out of spam is filed away like new mail")
        XCTAssertEqual(try queued(q)["t1"],
                       .modifyMessages(ids: ["m-t1-1"], add: [], remove: ["INBOX"]))
    }

    /// A refused row that also holds the user's own edit is not taken for
    /// a refusal of the archive: nothing is kept in the Inbox for good.
    func testRefusalOfAFoldedRowKeepsNothing() throws {
        let q = try makeDB()
        try mutedConversation(q)
        try insert(q, message("t1", 1, date: mutedAt.addingTimeInterval(60)))
        let folded = RemoteThreadChange.ordered([
            .modifyMessages(ids: ["m-t1-1"], remove: ["INBOX"]), .modify(add: ["Label_9"]),
        ])
        try q.write { db in
            try MutedThreads.keep(db, accountId: self.account, gmailThreadId: "t1", refused: folded)
        }
        XCTAssertNil(try record(q)?.keptThrough)
    }

    // MARK: - Undo (the store runs `ConversationActionRun.restore`)

    private func act(_ q: DatabaseQueue, _ action: ConversationAction) throws -> ConversationActionRun {
        let run = ConversationActionRun(action, targets: [try thread(q)])
        try q.write { db in
            for (before, after) in zip(run.targets, run.acted) {
                try OptimisticThreadWrite.updateChangedColumns(db, from: before, to: after)
            }
        }
        return run
    }

    private func undo(_ q: DatabaseQueue, _ run: ConversationActionRun) throws {
        try q.write { db in
            for group in run.undoGroups {
                for base in group.threads {
                    var restored = base
                    run.restore(&restored)
                    try OptimisticThreadWrite.updateChangedColumns(db, from: base, to: restored)
                }
            }
        }
    }

    func testUndoOfMuteEndsTheMute() throws {
        let q = try makeDB()
        try insert(q, message("t1", 0, date: mutedAt.addingTimeInterval(-600)))
        let run = try act(q, .mute)
        XCTAssertNotNil(try record(q))
        XCTAssertEqual(run.undoGroups.map { $0.change }, [.modify(add: ["INBOX"], remove: [])])
        try undo(q, run)
        let row = try thread(q)
        XCTAssertTrue(row.inInbox)
        XCTAssertFalse(row.isMuted)
        XCTAssertNil(try record(q), "no chip and no archiving of later replies")
    }

    func testUndoOfUnmuteMutesAgain() throws {
        let q = try makeDB()
        try mutedConversation(q)
        let run = try act(q, .unmute)
        XCTAssertNil(try record(q))
        try undo(q, run)
        XCTAssertTrue(try thread(q).isMuted)
        XCTAssertEqual(try record(q)?.mutedAt, mutedAt)
    }

    /// Gmail refused the queued archive: the reply goes back to the Inbox
    /// (`keptThrough`) and is not queued again, so the refusal is reported
    /// once, not at every sync.
    func testRefusedArchiveIsNotQueuedAgain() throws {
        let q = try makeDB()
        try mutedConversation(q)
        try insert(q, message("t1", 1, date: mutedAt.addingTimeInterval(60)))
        let refused = try XCTUnwrap(try queued(q)["t1"])
        // What `MailStore.rederiveThreadFromMessages` does after the drop.
        try q.write { db in
            try db.execute(sql: "DELETE FROM pendingThreadOp")
            try MutedThreads.keep(db, accountId: self.account, gmailThreadId: "t1", refused: refused)
            try OptimisticThreadWrite.rederiveOrDelete(db, threadId: self.key("t1"),
                                                       accountId: self.account)
        }
        let row = try thread(q)
        XCTAssertTrue(row.inInbox)
        XCTAssertTrue(row.isMuted)
        XCTAssertEqual(try queued(q), [:])
        // A later reply is filed again.
        try insert(q, message("t1", 2, date: mutedAt.addingTimeInterval(120)))
        XCTAssertEqual(try queued(q)["t1"],
                       .modifyMessages(ids: ["m-t1-2"], add: [], remove: ["INBOX"]))
    }

    /// The thread row goes (a prune, an orphan cleanup); the record stays,
    /// so a later reply comes back muted and archived.
    func testMuteSurvivesTheThreadRowGoing() throws {
        let q = try makeDB()
        try mutedConversation(q)
        try q.write { db in
            try db.execute(sql: "DELETE FROM message")
            try db.execute(sql: "DELETE FROM thread")
        }
        try insert(q, message("t1", 1, date: mutedAt.addingTimeInterval(60)))
        let row = try thread(q)
        XCTAssertTrue(row.isMuted)
        XCTAssertFalse(row.inInbox)
    }

    /// Deleted on Gmail (history `messagesDeleted`, gone from the listing):
    /// once the conversation has no message left, its mute record goes
    /// ("deleted means gone"). A partial delete keeps it.
    func testMailDeletedOnGmailTakesTheMuteWithIt() throws {
        let q = try makeDB()
        try mutedConversation(q)
        try insert(q, message("t1", 1, labels: "UNREAD", date: mutedAt.addingTimeInterval(60)))
        // What `SyncEngine` does for Gmail-side deletes.
        func gmailDeletes(_ ids: [String]) throws {
            try q.write { db in
                let keys = try SyncEngine.deleteMessages(db, localIds: ids.map { "\(self.account):\($0)" })
                try MutedThreads.forgetEmptied(db, accountId: self.account, threadKeys: keys)
            }
        }
        try gmailDeletes(["m-t1-1"])
        XCTAssertNotNil(try record(q), "one message is still there")
        try gmailDeletes(["m-t1-0"])
        XCTAssertNil(try record(q))
    }

    /// A prune by date ("Keep mail from") deletes only this Mac's copy: the
    /// mail is still on Gmail and the mute stays for its next reply.
    func testPruneKeepsTheMute() throws {
        let q = try makeDB()
        try mutedConversation(q)
        try q.write { db in
            try SyncEngine.pruneMessages(db, accountId: self.account, olderThan: nil)
            try SyncEngine.removeOrphanedThreads(db, accountId: self.account, keys: [self.key("t1")])
        }
        XCTAssertNotNil(try record(q))
    }

    /// Account removal: the mutes go with the account (DEC-019); the other
    /// account keeps its own.
    func testAccountRemovalPurgesTheMutes() throws {
        let q = try makeDB()
        try mutedConversation(q)
        let other = "other@example.com"
        try q.write { db in
            try Account(id: other, displayName: "O", historyId: nil,
                        lastSyncAt: nil, senderName: "").save(db)
            try MutedThread(accountId: other, gmailThreadId: "t1", mutedAt: self.mutedAt).insert(db)
            try AccountLifecycle.purgeAccount(db, id: self.account)
        }
        try q.read { db in
            XCTAssertEqual(try MutedThread.fetchAll(db).map(\.accountId), [other])
            XCTAssertEqual(try MailThread.filter(Column("accountId") == self.account).fetchCount(db), 0)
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
                        lastSyncAt: nil, senderName: "").insertIntoEarlierSchema(db)
            for (id, snooze, gmail) in [("local", wake as Date?, 0), ("gmail", nil, 1), ("muted", nil, 0)] {
                try db.execute(sql: """
                    INSERT INTO thread (id, accountId, gmailThreadId, subject, snippet, fromDisplay,
                                        lastDate, isUnread, isStarred, inInbox, inTrash, labelIds,
                                        snoozeUntil, participants, messageCount, hasAttachment,
                                        gmailSnoozed)
                    VALUES (?, 'a@example.com', ?, 'S', '', 'F', ?, 0, 0, 0, 0, ?, ?, 'F', 1, 0, ?)
                    """, arguments: ["a@example.com:\(id)", id, wake,
                                     id == "muted" ? "MUTED UNREAD" : "", snooze, gmail])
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
            // Gmail's MUTED label, if a conversation still has it, counts as
            // a mute from the migration on.
            XCTAssertNotNil(try MailThread.fetchOne(db, key: "a@example.com:muted")?.mutedAt)
            XCTAssertEqual(try MutedThread.fetchAll(db).map(\.gmailThreadId), ["muted"])
        }
    }
}
