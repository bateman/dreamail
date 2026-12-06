import GRDB
import XCTest

/// Chat schedule send (DEC-153): when a message fires, late at launch,
/// one request id per message, cancel and edit, and the purge with the
/// account. The demo's fake transport; an in-memory database.
@MainActor
final class ChatScheduleTests: XCTestCase {
    private let bo = ChatDemo.account + "|spaces/demoBo"
    private var now = Date(timeIntervalSince1970: 1_796_126_400)

    private func makeDB() throws -> DatabaseQueue {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        try q.write { db in
            try Account(id: ChatDemo.account, displayName: "Demo", historyId: nil, lastSyncAt: nil,
                        senderName: "Demo").insert(db)
            try ChatStore.connect(db, accountId: ChatDemo.account, userName: "users/me")
        }
        return q
    }

    private func shell(_ db: DatabaseQueue? = nil,
                       _ net: ChatShellTests.FlakyTransport = .init()) -> ChatShell {
        ChatShell(demo: true, demoTransport: net.transport, scheduleDatabase: db.map { q in { q } },
                  scheduleClock: { [unowned self] in now })
    }

    private func stored(_ q: DatabaseQueue) throws -> [ChatScheduledRecord] {
        try q.read { try ChatScheduledRecord.fetchAll($0) }
    }

    private func messageIds(_ net: ChatShellTests.FlakyTransport) -> [String] {
        net.requests.compactMap { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let id = items.first { $0.name == "messageId" }?.value
            XCTAssertEqual(id, items.first { $0.name == "requestId" }?.value, "the request id is the message id")
            return id
        }
    }

    func testTheActionByLateness() {
        XCTAssertEqual(ChatSchedule.action(sendAt: now.addingTimeInterval(1), now: now), .wait)
        XCTAssertEqual(ChatSchedule.action(sendAt: now, now: now), .send)
        XCTAssertEqual(ChatSchedule.action(sendAt: now.addingTimeInterval(-ChatSchedule.grace), now: now), .send)
        XCTAssertEqual(ChatSchedule.action(sendAt: now.addingTimeInterval(-ChatSchedule.grace - 1), now: now),
                       .miss)
    }

    func testTheTimerSleepsToTheNextAtMostAMinute() {
        func row(_ at: TimeInterval, failure: String? = nil) -> ChatScheduledRecord {
            ChatScheduledRecord(messageId: "client-\(at)", accountId: "a", spaceName: "spaces/s", draft: "x",
                                sendAt: now.addingTimeInterval(at), failure: failure)
        }
        XCTAssertNil(ChatSchedule.delay([], now: now))
        XCTAssertNil(ChatSchedule.delay([row(5, failure: "Not sent")], now: now), "a failed one does not wake it")
        XCTAssertEqual(ChatSchedule.delay([row(30), row(5)], now: now), 5)
        XCTAssertEqual(ChatSchedule.delay([row(3600)], now: now), ChatSchedule.recheck)
        XCTAssertEqual(ChatSchedule.delay([row(-5)], now: now), 15, "past due, waiting for a way to send")
    }

    func testScheduleKeepsTheDraftAndFiresAtItsTime() async throws {
        let q = try makeDB(), net = ChatShellTests.FlakyTransport(), chat = shell(q, net)
        chat.drafts[bo] = "  Ciao *Bo*  "
        chat.replyThread[bo] = "spaces/demoBo/threads/t"
        let before = chat.messages[bo]?.count ?? 0
        XCTAssertFalse(chat.schedule(bo, at: now), "a time in the past is refused")
        XCTAssertTrue(chat.schedule(bo, at: now.addingTimeInterval(120)))
        XCTAssertNil(chat.drafts[bo], "the field clears")
        XCTAssertNil(chat.replyThread[bo])
        let row = try XCTUnwrap(chat.scheduled(in: bo).first)
        XCTAssertEqual(row.draft, "Ciao *Bo*")
        XCTAssertEqual(row.threadName, "spaces/demoBo/threads/t")
        XCTAssertEqual(try stored(q), [row], "kept in the database")

        await chat.fireDue()
        XCTAssertTrue(net.requests.isEmpty, "not before its time")
        now = now.addingTimeInterval(121)
        await chat.fireDue()
        XCTAssertEqual(messageIds(net), [row.messageId])
        XCTAssertEqual(chat.messages[bo]?.count, before + 1)
        XCTAssertEqual(chat.messages[bo]?.last?.state, .sent)
        XCTAssertEqual(chat.messages[bo]?.last?.text, "Ciao *Bo*")
        XCTAssertTrue(chat.scheduled(in: bo).isEmpty)
        XCTAssertTrue(try stored(q).isEmpty, "gone once sent")
    }

    func testMentionsGoOnTheWireAndComeBackOnEdit() async throws {
        let net = ChatShellTests.FlakyTransport(), chat = shell(nil, net)
        let pick = ChatCompose.Pick(token: "@Bo", user: "users/bo")
        chat.drafts[bo] = "Hi @Bo"
        chat.mentionPicks[bo] = [pick]
        XCTAssertTrue(chat.schedule(bo, at: now.addingTimeInterval(60)))
        let row = try XCTUnwrap(chat.scheduled(in: bo).first)

        chat.drafts[bo] = "typing"
        chat.editScheduled(row)
        XCTAssertEqual(chat.drafts[bo], "typing", "the text being written is never replaced")
        XCTAssertEqual(chat.scheduled(in: bo).count, 1)

        chat.drafts[bo] = nil
        chat.editScheduled(row)
        XCTAssertEqual(chat.drafts[bo], "Hi @Bo")
        XCTAssertEqual(chat.mentionPicks[bo], [pick])
        XCTAssertTrue(chat.scheduled(in: bo).isEmpty, "edit takes it out of the schedule")

        XCTAssertTrue(chat.schedule(bo, at: now.addingTimeInterval(60)))
        await chat.sendScheduledNow(try XCTUnwrap(chat.scheduled(in: bo).first))
        XCTAssertEqual(chat.demoSentText, "Hi <users/bo>")
    }

    func testCancelDeletesIt() throws {
        let q = try makeDB(), chat = shell(q)
        chat.drafts[bo] = "later"
        XCTAssertTrue(chat.schedule(bo, at: now.addingTimeInterval(60)))
        chat.cancelScheduled(try XCTUnwrap(chat.scheduled(in: bo).first))
        XCTAssertTrue(chat.scheduled(in: bo).isEmpty)
        XCTAssertTrue(try stored(q).isEmpty)
    }

    func testFilesAreRefused() {
        let chat = shell()
        chat.drafts[bo] = "with a file"
        chat.uploads[bo] = [ChatUpload(name: "a.txt", contentType: "text/plain", size: 1, file: nil, state: .waiting)]
        XCTAssertNotNil(chat.scheduleOffReason(bo))
        XCTAssertFalse(chat.schedule(bo, at: now.addingTimeInterval(60)))
        XCTAssertEqual(chat.drafts[bo], "with a file")
    }

    /// A failure stays "Not sent" with Retry; each attempt carries the same
    /// id, so Google never posts it twice.
    func testFailureStaysWithRetryUnderOneRequestId() async throws {
        let q = try makeDB(), net = ChatShellTests.FlakyTransport(), chat = shell(q, net)
        chat.drafts[bo] = "once"
        XCTAssertTrue(chat.schedule(bo, at: now.addingTimeInterval(60)))
        net.failing = true
        now = now.addingTimeInterval(60)
        await chat.fireDue()
        let failed = try XCTUnwrap(chat.scheduled(in: bo).first)
        XCTAssertEqual(failed.failure, ChatSchedule.failed)
        XCTAssertEqual(try stored(q).first?.failure, ChatSchedule.failed)
        XCTAssertFalse(chat.messages[bo]?.contains { $0.id == failed.messageId } ?? true,
                       "shown once, as the scheduled row")
        await chat.fireDue()
        XCTAssertEqual(net.requests.count, 1, "a failed one is not tried again by itself")

        net.failing = false
        await chat.sendScheduledNow(failed)
        XCTAssertEqual(Set(messageIds(net)), [failed.messageId])
        XCTAssertEqual(net.requests.count, 2)
        XCTAssertTrue(try stored(q).isEmpty)
    }

    /// At launch: one due a few minutes ago goes, one long overdue waits as
    /// "Not sent at the scheduled time", one later waits; a post cut short
    /// by a quit is sent again under its own id.
    func testLateAtLaunch() async throws {
        let q = try makeDB()
        func row(_ id: String, _ offset: TimeInterval) -> ChatScheduledRecord {
            ChatScheduledRecord(messageId: "client-\(id)", accountId: ChatDemo.account, spaceName: "spaces/demoBo",
                                draft: id, sendAt: now.addingTimeInterval(offset))
        }
        let rows = [row("recent", -5 * 60), row("old", -3 * 3600), row("later", 3600)]
        try await q.write { db in for r in rows { try r.insert(db) } }
        let net = ChatShellTests.FlakyTransport(), chat = shell(q, net)
        XCTAssertEqual(chat.scheduledMessages.map(\.draft), ["old", "recent", "later"], "loaded, soonest first")
        await chat.fireDue()
        XCTAssertEqual(messageIds(net), ["client-recent"])
        XCTAssertEqual(try stored(q).map(\.messageId).sorted(), ["client-later", "client-old"])
        XCTAssertEqual(chat.scheduled(in: bo).first { $0.draft == "old" }?.failure, ChatSchedule.missed)
        XCTAssertNil(chat.scheduled(in: bo).first { $0.draft == "later" }?.failure)
    }

    func testPurgedWithTheAccountAndTheSwitchOff() throws {
        let q = try makeDB(), chat = shell(q)
        chat.drafts[bo] = "later"
        XCTAssertTrue(chat.schedule(bo, at: now.addingTimeInterval(60)))
        chat.forget(accountId: ChatDemo.account)
        XCTAssertTrue(chat.scheduledMessages.isEmpty, "the memory goes")
        try q.write { try ChatStore.forget($0, accountId: ChatDemo.account) }
        XCTAssertTrue(try stored(q).isEmpty, "disconnect cascades")

        let again = try makeDB(), other = shell(again)
        other.drafts[bo] = "later"
        XCTAssertTrue(other.schedule(bo, at: now.addingTimeInterval(60)))
        try again.write { try ChatStore.purgeAtLaunch($0, enabled: false, now: now) }
        XCTAssertTrue(try stored(again).isEmpty, "the switch off")

        let removed = try makeDB(), third = shell(removed)
        third.drafts[bo] = "later"
        XCTAssertTrue(third.schedule(bo, at: now.addingTimeInterval(60)))
        _ = try removed.write { try Account.deleteOne($0, key: ChatDemo.account) }
        XCTAssertTrue(try stored(removed).isEmpty, "account removal")
    }
}
