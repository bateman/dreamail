import GRDB
import XCTest

/// Chat schedule send (DEC-153): when a message fires, late at launch,
/// one request id per message, cancel and edit, and the purges with the
/// account and the space. The demo's fake transport; an in-memory database.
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
            try ChatStore.saveSpaces(db, accountId: ChatDemo.account, spaces: [
                GChatSpace(name: "spaces/demoBo", spaceType: "DIRECT_MESSAGE", singleUserBotDm: nil,
                           lastActiveTime: "2026-12-01T09:00:00Z", displayName: nil),
            ])
        }
        return q
    }

    private func shell(_ db: DatabaseQueue? = nil,
                       _ net: ChatShellTests.FlakyTransport = .init()) -> ChatShell {
        shell(db, transport: net.transport)
    }

    private func shell(_ db: DatabaseQueue?, transport: ChatTransport) -> ChatShell {
        ChatShell(demo: true, demoTransport: transport, scheduleDatabase: db.map { q in { q } },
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

    private func scheduleDraft(_ chat: ChatShell, _ text: String, in seconds: TimeInterval = 60) async -> Bool {
        chat.drafts[bo] = text
        return await chat.schedule(bo, at: now.addingTimeInterval(seconds))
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
        let refused = await chat.schedule(bo, at: now)
        XCTAssertFalse(refused, "a time in the past is refused")
        let scheduled = await chat.schedule(bo, at: now.addingTimeInterval(120))
        XCTAssertTrue(scheduled)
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

    /// Two due together, from the timer: the second post is not cancelled
    /// when the first one's end re-arms the timer.
    func testTheTimerPostsTwoDueTogether() async throws {
        let net = ChatShellTests.FlakyTransport()
        let inner = net.transport
        let strict = ChatTransport { request in
            try Task.checkCancellation()
            return try await inner.data(request)
        }
        let q = try makeDB(), chat = shell(q, transport: strict)
        let first = await scheduleDraft(chat, "one", in: 1)
        let second = await scheduleDraft(chat, "two", in: 1)
        XCTAssertTrue(first && second)
        now = now.addingTimeInterval(2)
        for _ in 0..<60 where !chat.scheduledMessages.isEmpty || net.requests.count < 2 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(net.requests.count, 2)
        XCTAssertTrue(chat.scheduledMessages.isEmpty, "both sent: \(chat.scheduledMessages.map(\.failure))")
        XCTAssertTrue(try stored(q).isEmpty)
    }

    func testMentionsGoOnTheWire() async throws {
        let chat = shell()
        chat.mentionPicks[bo] = [ChatCompose.Pick(token: "@Bo", user: "users/bo")]
        let scheduled = await scheduleDraft(chat, "Hi @Bo")
        XCTAssertTrue(scheduled)
        XCTAssertNil(chat.mentionPicks[bo])
        await chat.post(try XCTUnwrap(chat.scheduled(in: bo).first))
        XCTAssertEqual(chat.demoSentText, "Hi <users/bo>")
    }

    /// Edit puts the text back and pauses the row: rescheduling replaces it,
    /// sending the field drops it, an abandoned edit keeps it.
    func testEditKeepsTheRowUntilReplaced() async throws {
        let q = try makeDB(), net = ChatShellTests.FlakyTransport(), chat = shell(q, net)
        let pick = ChatCompose.Pick(token: "@Bo", user: "users/bo")
        chat.mentionPicks[bo] = [pick]
        _ = await scheduleDraft(chat, "Hi @Bo")
        let row = try XCTUnwrap(chat.scheduled(in: bo).first)

        chat.drafts[bo] = "typing"
        chat.editScheduled(row)
        XCTAssertEqual(chat.drafts[bo], "typing", "the text being written is never replaced")
        XCTAssertFalse(chat.isEditing(row))

        chat.drafts[bo] = nil
        chat.editScheduled(row)
        XCTAssertEqual(chat.drafts[bo], "Hi @Bo")
        XCTAssertEqual(chat.mentionPicks[bo], [pick])
        XCTAssertTrue(chat.isEditing(row))
        XCTAssertEqual(chat.scheduled(in: bo), [row], "still there, paused")
        now = now.addingTimeInterval(120)
        await chat.fireDue()
        XCTAssertTrue(net.requests.isEmpty, "paused while edited")

        chat.drafts[bo] = "Hi @Bo, later"
        let replaced = await chat.schedule(bo, at: now.addingTimeInterval(60))
        XCTAssertTrue(replaced)
        XCTAssertEqual(try stored(q).map(\.draft), ["Hi @Bo, later"], "the edit replaced it")
        XCTAssertEqual(chat.scheduled(in: bo).count, 1)

        let edited = try XCTUnwrap(chat.scheduled(in: bo).first)
        chat.editScheduled(edited)
        await chat.send(bo)
        for _ in 0..<20 where !chat.scheduledMessages.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(chat.scheduledMessages.isEmpty, "sent from the field: the row goes")
        XCTAssertTrue(try stored(q).isEmpty)
        XCTAssertEqual(net.requests.count, 1, "sent once")

        _ = await scheduleDraft(chat, "abandoned")
        chat.editScheduled(try XCTUnwrap(chat.scheduled(in: bo).first))
        chat.drafts[bo] = nil
        XCTAssertEqual(try stored(q).map(\.draft), ["abandoned"], "an abandoned edit keeps it")
        let relaunched = shell(q, net)
        await relaunched.reloadScheduled()
        XCTAssertEqual(relaunched.scheduledMessages.map(\.draft), ["abandoned"])
        XCTAssertFalse(relaunched.isEditing(relaunched.scheduledMessages[0]), "scheduled again at launch")
    }

    func testCancelDeletesIt() async throws {
        let q = try makeDB(), chat = shell(q)
        _ = await scheduleDraft(chat, "later")
        await chat.cancelScheduled(try XCTUnwrap(chat.scheduled(in: bo).first))
        XCTAssertTrue(chat.scheduled(in: bo).isEmpty)
        XCTAssertTrue(try stored(q).isEmpty)
    }

    func testFilesAreRefused() async {
        let chat = shell()
        chat.uploads[bo] = [ChatUpload(name: "a.txt", contentType: "text/plain", size: 1, file: nil, state: .waiting)]
        XCTAssertNotNil(chat.scheduleOffReason(bo))
        let scheduled = await scheduleDraft(chat, "with a file")
        XCTAssertFalse(scheduled)
        XCTAssertEqual(chat.drafts[bo], "with a file")
    }

    /// A failure stays "Not sent" with Retry; each attempt carries the same
    /// id, so Google never posts it twice.
    func testFailureStaysWithRetryUnderOneRequestId() async throws {
        let q = try makeDB(), net = ChatShellTests.FlakyTransport(), chat = shell(q, net)
        _ = await scheduleDraft(chat, "once")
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
        await chat.post(failed)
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
        await chat.reloadScheduled()
        XCTAssertEqual(chat.scheduledMessages.map(\.draft), ["old", "recent", "later"], "loaded, soonest first")
        await chat.fireDue()
        XCTAssertEqual(messageIds(net), ["client-recent"])
        XCTAssertEqual(try stored(q).map(\.messageId).sorted(), ["client-later", "client-old"])
        XCTAssertEqual(chat.scheduled(in: bo).first { $0.draft == "old" }?.failure, ChatSchedule.missed)
        XCTAssertNil(chat.scheduled(in: bo).first { $0.draft == "later" }?.failure)
    }

    /// One row that cannot be read is deleted; the others still load.
    func testABadRowNeverHidesTheOthers() async throws {
        let q = try makeDB(), later = now.addingTimeInterval(60)
        try await q.write { db in
            try ChatScheduledRecord(messageId: "client-good", accountId: ChatDemo.account,
                                    spaceName: "spaces/demoBo", draft: "good",
                                    sendAt: later).insert(db)
            try db.execute(sql: """
                INSERT INTO googleChatScheduled (messageId, accountId, spaceName, draft, picks, sendAt)
                VALUES ('client-bad', ?, 'spaces/demoBo', 'bad', 'not json', ?)
                """, arguments: [ChatDemo.account, later])
        }
        let chat = shell(q)
        await chat.reloadScheduled()
        XCTAssertEqual(chat.scheduledMessages.map(\.draft), ["good"])
        XCTAssertEqual(try stored(q).map(\.messageId), ["client-good"], "the bad one is deleted")
    }

    func testPurgedWithTheAccountAndTheSwitchOff() async throws {
        let q = try makeDB(), chat = shell(q)
        _ = await scheduleDraft(chat, "later")
        chat.forget(accountId: ChatDemo.account)
        XCTAssertTrue(chat.scheduledMessages.isEmpty, "the memory goes")
        try await q.write { try ChatStore.forget($0, accountId: ChatDemo.account) }
        XCTAssertTrue(try stored(q).isEmpty, "disconnect cascades")

        let again = try makeDB(), other = shell(again)
        _ = await scheduleDraft(other, "later")
        let at = now
        try await again.write { try ChatStore.purgeAtLaunch($0, enabled: false, now: at) }
        XCTAssertTrue(try stored(again).isEmpty, "the switch off")

        let removed = try makeDB(), third = shell(removed)
        _ = await scheduleDraft(third, "later")
        _ = try await removed.write { try Account.deleteOne($0, key: ChatDemo.account) }
        XCTAssertTrue(try stored(removed).isEmpty, "account removal")
    }

    /// The space goes (left, Google refusing the account, the lost-grant
    /// purge): its rows go from the database and from memory.
    func testPurgedWithTheSpace() async throws {
        let left = try makeDB(), chat = shell(left)
        _ = await scheduleDraft(chat, "later")
        try await left.write { try ChatStore.deleteSpace($0, accountId: ChatDemo.account, space: "spaces/demoBo") }
        XCTAssertTrue(try stored(left).isEmpty, "leaving the space cascades")
        await chat.fireDue()
        XCTAssertTrue(chat.scheduledMessages.isEmpty, "and the timer's read drops it from memory")

        let refused = try makeDB(), other = shell(refused)
        _ = await scheduleDraft(other, "later")
        try await refused.write { try ChatStore.wipe($0, accountId: ChatDemo.account) }
        other.dropFiles(accountId: ChatDemo.account)
        XCTAssertTrue(try stored(refused).isEmpty, "Google refusing the account")
        XCTAssertTrue(other.scheduledMessages.isEmpty)

        let lost = try makeDB(), third = shell(lost)
        _ = await scheduleDraft(third, "later")
        let lostAt = now
        try await lost.write { db in
            try ChatStore.markLost(db, accountId: ChatDemo.account, at: lostAt.addingTimeInterval(-8 * 24 * 3600))
            try ChatStore.purge(db, now: lostAt)
        }
        XCTAssertTrue(try stored(lost).isEmpty, "the lost-grant purge")
    }
}
