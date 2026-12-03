import XCTest
import GRDB

/// DEC-124: older mail loaded from Gmail while scrolling, kept on the Mac.
/// The paging rules are pure; storage runs on a migrated in-memory database;
/// the Gmail calls run over a stub transport.
final class OlderMailTests: XCTestCase {

    private let account = "ada@example.com"

    private func makeDB() throws -> DatabaseQueue {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        return q
    }

    private func message(_ gmailId: String, thread: String, daysAgo: Double,
                         labels: String = "INBOX") -> Message {
        Message(
            id: "\(account):\(gmailId)", accountId: account, gmailId: gmailId,
            threadId: "\(account):\(thread)", fromHeader: "Sam <sam@example.com>",
            toHeader: account, ccHeader: "", subject: "Example",
            date: Date().addingTimeInterval(-daysAgo * 86_400), snippet: "",
            bodyText: "", bodyHTML: nil, messageIdHeader: "<\(gmailId)@example.com>",
            referencesHeader: "", labelIds: labels, isUnread: false, hasAttachment: false)
    }

    /// Stores messages and derives their threads, as `fetchOlderPage` does.
    private func store(_ db: Database, _ messages: [Message]) throws {
        _ = try SyncEngine.upsertPending(
            db, items: messages.map { .init(message: $0, attachments: []) })
        try SyncEngine.deriveThreads(db, for: Set(messages.map(\.threadId)), accountId: account)
    }

    // MARK: - What Gmail is asked for

    func testEachServerBackedViewHasItsGmailListing() {
        XCTAssertEqual(OlderMail.spec(for: .inbox)?.labelIds, ["INBOX"])
        XCTAssertEqual(OlderMail.spec(for: .account(account)),
                       .init(query: nil, labelIds: ["INBOX"], accountId: account))
        XCTAssertEqual(OlderMail.spec(for: .promotions)?.labelIds, ["INBOX", "CATEGORY_PROMOTIONS"])
        XCTAssertEqual(OlderMail.spec(for: .sent)?.labelIds, ["SENT"])
        XCTAssertEqual(OlderMail.spec(for: .allMail), .init(query: nil, labelIds: [], accountId: nil))
        XCTAssertEqual(OlderMail.spec(for: .labels)?.query, "has:userlabels")
        XCTAssertEqual(OlderMail.spec(for: .label(account: account, labelId: "Label_1", name: "x")),
                       .init(query: nil, labelIds: ["Label_1"], accountId: account))
        for local: MailboxView in [.starred, .spam, .trash, .snoozed, .reminders,
                                   .scheduled, .outbox, .saved(1, "v")] {
            XCTAssertNil(OlderMail.spec(for: local), "\(local) has nothing more on Gmail")
        }
    }

    func testQueryAddsBeforeOneSecondPastTheBound() {
        let spec = OlderMail.Spec(query: "has:userlabels", labelIds: [], accountId: nil)
        let bound = Date(timeIntervalSince1970: 1_700_000_000.6)
        XCTAssertEqual(OlderMail.query(spec, before: bound), "has:userlabels before:1700000001")
        XCTAssertNil(OlderMail.query(.init(query: nil, labelIds: ["INBOX"], accountId: nil),
                                     before: nil))
    }

    /// Old starred mail (always kept) sits far below the window: paging from
    /// it would skip everything between. The bound never goes past the
    /// window's start.
    func testBoundNeverSkipsMailBetweenWindowAndOldStarredRow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let windowStart = now.addingTimeInterval(-90 * 86_400)
        let starredTwoYearsAgo = now.addingTimeInterval(-730 * 86_400)
        XCTAssertEqual(OlderMail.bound(oldestShown: starredTwoYearsAgo, windowDays: 90, now: now),
                       windowStart)
        let recent = now.addingTimeInterval(-10 * 86_400)
        XCTAssertEqual(OlderMail.bound(oldestShown: recent, windowDays: 90, now: now), recent)
        XCTAssertEqual(OlderMail.bound(oldestShown: nil, windowDays: 90, now: now), windowStart)
    }

    func testTargetsSkipExhaustedEverythingAndNothingAccounts() {
        let inbox = OlderMail.spec(for: .inbox)!
        let windows = ["a@example.com": 90, "b@example.com": 0,
                       "c@example.com": SyncEngine.windowNothing, "d@example.com": 30]
        XCTAssertEqual(
            OlderMail.targets(spec: inbox, activeAccount: nil, accounts: Array(windows.keys).sorted(),
                              exhausted: ["d@example.com"], windowDays: { windows[$0]! }),
            ["a@example.com"])
        XCTAssertEqual(
            OlderMail.targets(spec: inbox, activeAccount: "d@example.com",
                              accounts: Array(windows.keys), exhausted: [],
                              windowDays: { windows[$0]! }),
            ["d@example.com"])
    }

    /// Unified inbox: the account whose oldest row is newest pages next, so
    /// no page lands above rows already scrolled past.
    func testNextAccountIsTheOneEndingTheList() {
        let now = Date()
        let shown = ["a@example.com": now.addingTimeInterval(-120 * 86_400),
                     "b@example.com": now.addingTimeInterval(-400 * 86_400)]
        XCTAssertEqual(OlderMail.nextAccount(["a@example.com", "b@example.com"], oldestShown: shown),
                       "a@example.com")
        XCTAssertEqual(OlderMail.nextAccount(["b@example.com", "c@example.com"], oldestShown: shown),
                       "c@example.com", "an account with nothing shown comes first")
        XCTAssertNil(OlderMail.nextAccount([], oldestShown: shown))
    }

    func testFirstChunkIsSmallThenTens() {
        XCTAssertEqual(OlderMail.chunks(25), [0..<3, 3..<13, 13..<23, 23..<25])
        XCTAssertEqual(OlderMail.chunks(2), [0..<2])
        XCTAssertEqual(OlderMail.chunks(0), [])
    }

    func testPagingRecordsTokensUntilGmailHasNoMore() {
        var paging = OlderMail.Paging()
        paging.record(account: account, nextPageToken: "p2")
        XCTAssertEqual(paging.tokens[account], "p2")
        XCTAssertFalse(paging.exhausted.contains(account))
        paging.record(account: account, nextPageToken: nil)
        XCTAssertNil(paging.tokens[account])
        XCTAssertTrue(paging.exhausted.contains(account))
        XCTAssertEqual(OlderMail.phase(after: nil, allDone: true), .exhausted)
        XCTAssertEqual(OlderMail.phase(after: nil, allDone: false), .idle)
    }

    // MARK: - Merge without duplicates

    func testPageSkipsCachedThreadsAndRepeatedIds() throws {
        XCTAssertEqual(
            OlderMail.threadsToFetch(listed: ["t1", "t2", "t1", "t3"], cached: ["t2"]),
            ["t1", "t3"])
        let q = try makeDB()
        try q.write { db in
            try Account(id: self.account, displayName: "A", historyId: nil,
                        lastSyncAt: nil, senderName: "").save(db)
            try self.store(db, [self.message("m1", thread: "t1", daysAgo: 10)])
        }
        let cached = try q.read { db in
            try SyncEngine.cachedGmailThreadIds(db, accountId: self.account,
                                                gmailThreadIds: ["t1", "t2"])
        }
        XCTAssertEqual(cached, ["t1"])
    }

    /// A page stored twice (a chunk landing after a sync wrote the same
    /// conversation) leaves one thread row per conversation, in list order.
    func testStoringAnOverlappingPageKeepsOneRowPerConversation() throws {
        let q = try makeDB()
        let page = [message("m1", thread: "t1", daysAgo: 120),
                    message("m2", thread: "t1", daysAgo: 119, labels: "SENT"),
                    message("m3", thread: "t2", daysAgo: 121)]
        try q.write { db in
            try Account(id: self.account, displayName: "A", historyId: nil,
                        lastSyncAt: nil, senderName: "").save(db)
            try self.store(db, page)
            try self.store(db, Array(page.prefix(2)))
        }
        let rows = try q.read { db in
            try MailThread.order(sql: ThreadListQuery.orderSQL).fetchAll(db)
        }
        XCTAssertEqual(rows.map(\.gmailThreadId), ["t1", "t2"])
        XCTAssertEqual(rows.first?.messageCount, 2)
        XCTAssertEqual(rows.first?.lastDate.timeIntervalSince1970 ?? 0,
                       page[1].date.timeIntervalSince1970, accuracy: 0.01,
                       "your reply dates the conversation")
    }

    // MARK: - Kept on the Mac

    /// Loaded mail lies outside the window. No pass with an unchanged window
    /// prunes; a window change does, and keeps starred mail.
    func testRoutinePassKeepsLoadedMailWindowChangeRemovesIt() throws {
        XCTAssertFalse(WindowBackfill.prunesLocalMail(storedWindow: 90, days: 90))
        XCTAssertFalse(WindowBackfill.prunesLocalMail(storedWindow: 90, days: 0))
        XCTAssertTrue(WindowBackfill.prunesLocalMail(storedWindow: 90, days: 30))

        let q = try makeDB()
        try q.write { db in
            try Account(id: self.account, displayName: "A", historyId: nil,
                        lastSyncAt: nil, senderName: "").save(db)
            try self.store(db, [self.message("recent", thread: "r", daysAgo: 5),
                                self.message("loaded", thread: "l", daysAgo: 200),
                                self.message("star", thread: "s", daysAgo: 200,
                                             labels: "INBOX STARRED")])
            try SyncEngine.pruneMessages(
                db, accountId: self.account,
                olderThan: Date().addingTimeInterval(-30 * 86_400))
        }
        let left = try q.read { db in
            try String.fetchAll(db, sql: "SELECT gmailId FROM message ORDER BY gmailId")
        }
        XCTAssertEqual(left, ["recent", "star"])
    }

    // MARK: - Gmail calls and offline

    private func stubClient() -> (GmailClient, URLSession) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OlderMailStubProtocol.self]
        let session = URLSession(configuration: config)
        return (GmailClient(accountEmail: account, testSession: session,
                            testAccessToken: "test-token"), session)
    }

    func testListThreadsAsksForOnePageOfTheViewNeverSpamOrTrash() async throws {
        OlderMailStubProtocol.state.set(.reply(#"{"threads":[{"id":"t9"}],"nextPageToken":"n2"}"#))
        let (client, session) = stubClient()
        defer { session.invalidateAndCancel() }
        let list = try await client.listThreads(
            query: "before:1700000001", labelIds: ["INBOX"], pageToken: "n1",
            maxResults: OlderMail.pageSize)
        XCTAssertEqual(list.threads?.map(\.id), ["t9"])
        XCTAssertEqual(list.nextPageToken, "n2")
        let url = try XCTUnwrap(OlderMailStubProtocol.state.lastURL)
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(
            url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value) })
        XCTAssertTrue(url.path.hasSuffix("/users/me/threads"))
        XCTAssertEqual(items["q"], "before:1700000001")
        XCTAssertEqual(items["labelIds"], "INBOX")
        XCTAssertEqual(items["pageToken"], "n1")
        XCTAssertEqual(items["maxResults"], "50")
        XCTAssertNil(items["includeSpamTrash"] ?? nil)
    }

    func testNoNetworkMeansOfflineFooterAndNoRetry() async throws {
        OlderMailStubProtocol.state.set(.fail(URLError(.notConnectedToInternet)))
        let (client, session) = stubClient()
        defer { session.invalidateAndCancel() }
        var failure: Error?
        do {
            _ = try await client.listThreads(query: nil, labelIds: ["INBOX"], pageToken: nil,
                                             maxResults: OlderMail.pageSize)
        } catch { failure = error }
        let error = try XCTUnwrap(failure)
        let phase = OlderMail.phase(after: error, allDone: false)
        XCTAssertEqual(phase, .offline)
        var paging = OlderMail.Paging()
        paging.phase = phase
        XCTAssertNotEqual(paging.phase, .idle, "only .idle starts a fetch: no retry loop")
        XCTAssertEqual(OlderMail.phase(after: GmailError.http(500, ""), allDone: false), .idle,
                       "a server error is shown, not read as offline")
    }
}

/// One canned outcome for every request, plus the last URL asked for.
final class OlderMailStubProtocol: URLProtocol {
    enum Outcome { case reply(String), fail(URLError) }

    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var outcome: Outcome = .fail(URLError(.cannotConnectToHost))
        private var url: URL?
        func set(_ o: Outcome) { lock.withLock { outcome = o; url = nil } }
        var lastURL: URL? { lock.withLock { url } }
        func take(_ u: URL) -> Outcome { lock.withLock { url = u; return outcome } }
    }

    static let state = State()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        switch Self.state.take(url) {
        case .fail(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .reply(let body):
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
