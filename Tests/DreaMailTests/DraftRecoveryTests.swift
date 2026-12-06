import XCTest
import GRDB

/// DEC-157: a compose card's text is written to its own table before each
/// save to Gmail, so a refused autosave followed by a crash or force quit
/// does not lose it. Never the Outbox; moved there at launch. Gmail path
/// only. The save runs over a stub URLProtocol; `MailStore` and the compose
/// window are not in this target, so their wiring is read from the source.
@MainActor
final class DraftRecoveryTests: XCTestCase {

    private let account = "alice@example.org"
    private let card = UUID()
    private let draftsURL = "https://gmail.googleapis.com/gmail/v1/users/me/drafts"
    private let file = MIMEBuilder.Attachment(filename: "plan.txt", mimeType: "text/plain",
                                              data: Data("p".utf8))

    private var session: URLSession!
    private var gmail: GmailClient!

    override func setUp() async throws {
        try await super.setUp()
        FilterStubProtocol.state.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FilterStubProtocol.self]
        session = URLSession(configuration: config)
        gmail = GmailClient(accountEmail: account, testSession: session, testAccessToken: "t")
    }

    override func tearDown() async throws {
        session.invalidateAndCancel()
        FilterStubProtocol.state.reset()
        try await super.tearDown()
    }

    private func makeDB() throws -> DatabaseQueue {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        try q.write { db in
            for id in [self.account, "bob@example.org"] {
                try Account(id: id, displayName: id, historyId: nil, lastSyncAt: nil,
                            senderName: "").insert(db)
            }
        }
        return q
    }

    private func draft(_ body: String = "Unsaved text", id: Int64? = nil,
                       account: String? = nil) -> LocalDraft {
        let at = Date(timeIntervalSince1970: 1_900_000_000)
        return LocalDraft(id: id, accountId: account ?? self.account, fromEmail: "",
                          toHeader: "bob@example.net", ccHeader: "", bccHeader: "",
                          subject: "Plan", body: body, replyToMessageId: nil, forward: false,
                          replacingDraftId: "\(self.account):g1", attachmentsJSON: Data(),
                          createdAt: at, updatedAt: at)
    }

    private func copy(_ body: String = "Unsaved text", id: Int64? = nil,
                      account: String? = nil) -> DraftRecovery.Copy {
        .init(id: card, draft: draft(body, id: id, account: account), attachments: [file])
    }

    private func count(_ q: DatabaseQueue, _ table: String) throws -> Int {
        try q.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM \(table)") ?? 0 }
    }

    /// The card's save to Gmail as `saveDraft` makes it.
    private func save(_ q: DatabaseQueue, _ copy: DraftRecovery.Copy?,
                      scrubs: inout Int) async throws -> GmailClient.GDraftRef {
        var calls = 0
        defer { scrubs = calls }
        return try await DraftRecovery.guarding(copy, in: q, scrub: { calls += 1 }) {
            try await self.gmail.createDraft(raw: Data("raw".utf8))
        }
    }

    private func reply(_ status: Int, times: Int = 1) {
        let body = status == 200 ? #"{"id":"d2","message":{"id":"g2","threadId":"t2"}}"#
                                 : #"{"error":{"code":\#(status),"message":"refused"}}"#
        FilterStubProtocol.state.replies = Array(
            repeating: .init(method: "POST", url: draftsURL, status: status, body: body), count: times)
    }

    // MARK: - The save to Gmail

    func testGmailConfirmsTheSaveAndTheCopyGoes() async throws {
        let q = try makeDB()
        reply(200)
        var scrubs = 0
        let created = try await save(q, copy(), scrubs: &scrubs)
        XCTAssertEqual(created.message.id, "g2")
        XCTAssertEqual(try count(q, "draftRecoveryCopy"), 0)
        XCTAssertEqual(try count(q, "localDraft"), 0)
        XCTAssertEqual(scrubs, 2, "after the write and after the deletion")
    }

    /// 500, 503, 429 and 401: the copy stays, and it is not in the Outbox.
    func testARefusedSaveKeepsTheCopyOutOfTheOutbox() async throws {
        for status in [500, 503, 429, 401] {
            let q = try makeDB()
            reply(status, times: 10)
            var scrubs = 0
            do {
                _ = try await save(q, copy(), scrubs: &scrubs)
                XCTFail("\(status) must throw")
            } catch {}
            XCTAssertEqual(try count(q, "draftRecoveryCopy"), 1, "\(status)")
            XCTAssertEqual(try count(q, "localDraft"), 0, "\(status): never the Outbox")
            XCTAssertEqual(scrubs, 1, "\(status)")
            FilterStubProtocol.state.reset()
        }
    }

    /// Written before Gmail is asked: with no reply at all, it is there.
    func testTheCopyIsOnDiskBeforeTheCall() async throws {
        let q = try makeDB()
        var sawCopy = false
        _ = try? await DraftRecovery.guarding(copy(), in: q, scrub: {}) {
            sawCopy = try self.count(q, "draftRecoveryCopy") == 1
            throw URLError(.cannotConnectToHost)
        }
        XCTAssertTrue(sawCopy)
    }

    /// Not a compose card (the Outbox flush): nothing written.
    func testWithoutACardNothingIsWritten() async throws {
        let q = try makeDB()
        reply(500, times: 10)
        var scrubs = 0
        _ = try? await save(q, nil, scrubs: &scrubs)
        XCTAssertEqual(try count(q, "draftRecoveryCopy"), 0)
        XCTAssertEqual(scrubs, 0)
    }

    /// A removed account: no copy, and the save still goes to Gmail.
    func testAFailedWriteDoesNotHoldUpTheSave() async throws {
        let q = try makeDB()
        reply(200)
        var scrubs = 0
        _ = try await save(q, copy(account: "gone@example.org"), scrubs: &scrubs)
        XCTAssertEqual(try count(q, "draftRecoveryCopy"), 0)
    }

    // MARK: - Launch

    func testASurvivingCopyMovesToTheOutboxWithItsFiles() async throws {
        let q = try makeDB()
        reply(500, times: 10)
        var scrubs = 0
        _ = try? await save(q, copy(), scrubs: &scrubs)
        let moved = try await q.write { try DraftRecovery.moveToOutbox($0) }
        XCTAssertEqual(moved, 1)
        let fetched = try await q.read { db in try LocalDraft.fetchOne(db) }
        let row = try XCTUnwrap(fetched)
        XCTAssertEqual(row.body, "Unsaved text")
        XCTAssertEqual(row.attachments.map(\.filename), ["plan.txt"])
        XCTAssertEqual(row.replacingDraftId, "\(account):g1", "the upload replaces the card's last Gmail draft")
        XCTAssertEqual(try count(q, "draftRecoveryCopy"), 0)
    }

    /// A card reopened from the Outbox: its row is updated, not doubled.
    func testACopyOfAnOutboxDraftUpdatesThatRow() throws {
        let q = try makeDB()
        try q.write { db in
            let outbox = self.draft("Offline text")
            try outbox.insert(db)
            try DraftRecovery.write(db, self.copy("Newer text", id: db.lastInsertedRowID))
            XCTAssertEqual(try DraftRecovery.moveToOutbox(db), 1)
            XCTAssertEqual(try LocalDraft.fetchAll(db).map(\.body), ["Newer text"])
        }
    }

    /// Encrypt off, a refused save leaves a copy; Encrypt on deletes it
    /// at once (`toggleEncrypt`, below): nothing reaches the Outbox.
    func testEncryptOnAfterARefusedSaveLeavesNothingToRecover() async throws {
        let q = try makeDB()
        reply(500, times: 10)
        var scrubs = 0
        _ = try? await save(q, copy(), scrubs: &scrubs)
        XCTAssertEqual(try count(q, "draftRecoveryCopy"), 1)
        _ = try await q.write { try DraftRecovery.delete($0, id: self.card) }
        let moved = try await q.write { try DraftRecovery.moveToOutbox($0) }
        XCTAssertEqual(moved, 0)
        XCTAssertEqual(try count(q, "localDraft"), 0)
    }

    // MARK: - Deleted means gone (DEC-019)

    func testRemovingTheAccountDeletesItsCopiesOnly() throws {
        let q = try makeDB()
        try q.write { db in
            try DraftRecovery.write(db, self.copy())
            try DraftRecovery.write(db, .init(id: UUID(), draft: self.draft(account: "bob@example.org"),
                                              attachments: []))
            try AccountLifecycle.purgeAccount(db, id: self.account)
            XCTAssertEqual(try String.fetchAll(db, sql: "SELECT accountId FROM draftRecoveryCopy"),
                           ["bob@example.org"])
        }
    }

    func testTheAccountRowCascadesToItsCopies() throws {
        let q = try makeDB()
        try q.write { db in
            try DraftRecovery.write(db, self.copy())
            try db.execute(sql: "DELETE FROM account WHERE id = ?", arguments: [self.account])
        }
        XCTAssertEqual(try count(q, "draftRecoveryCopy"), 0)
    }

    // MARK: - Wiring the tests cannot drive (MailStore, the compose window)

    private func section(_ text: String, from start: String, to end: String,
                         file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let a = try XCTUnwrap(text.range(of: start), start, file: file, line: line)
        let b = try XCTUnwrap(text.range(of: end, range: a.upperBound..<text.endIndex), end, file: file, line: line)
        return String(text[a.upperBound..<b.lowerBound])
    }

    private func source(_ path: String) throws -> String {
        try ForkIdentityTests.repoFile(path)
    }

    /// `saveDraft` makes both Gmail calls inside `guarding`; `persistDraft`
    /// hands it the card's row on the Gmail path only, and deletes the
    /// copy in the transaction that writes the Outbox row.
    func testTheStoreGuardsEveryCreateAndTheOutboxTakesOverTheCopy() throws {
        let store = try source("Sources/DreaMail/App/MailStore+Compose.swift")
        let save = try section(store, from: "func saveDraft(from accountId: String", to: "let newLocalId =")
        let guarded = try section(save, from: "created = try await DraftRecovery.guarding(", to: "\n            }\n")
        XCTAssertEqual(guarded.components(separatedBy: "gmail.createDraft(").count - 1, 2)
        XCTAssertEqual(save.components(separatedBy: "gmail.createDraft(").count - 1, 2)
        let persist = try section(store, from: "func persistDraft(", to: "// MARK: - Recovery copies")
        let offline = try XCTUnwrap(persist.range(of: "if !isOffline {"))
        let handed = try XCTUnwrap(persist.range(of: "recoveryCopy: row) else { return .failed }"))
        XCTAssertLessThan(offline.lowerBound, handed.lowerBound)
        XCTAssertTrue(persist.contains("if let composingRequestId { try DraftRecovery.delete(db, id: composingRequestId) }\n                return saved"))
        XCTAssertTrue(persist.contains("if composingRequestId != nil { AppDatabase.shared.scheduleScrub() }"))
        XCTAssertEqual(store.components(separatedBy: "DraftRecovery.write(").count - 1, 0, "only through guarding")
    }

    /// The window deletes the copy at once when it closes, when its text
    /// is erased, when Encrypt goes on, before any save with Encrypt on,
    /// and while the OpenPGP default may still turn Encrypt on.
    func testTheComposeWindowDeletesTheCopy() throws {
        let compose = try source("Sources/DreaMail/UI/ComposeView.swift")
        let delete = "store.deleteDraftRecoveryCopy(request.id)"
        let close = try section(compose, from: "private func close() {", to: "store.clearComposeRequest()")
        XCTAssertTrue(close.contains(delete))
        // A save in flight at Send fails after `close()`: its copy goes too.
        let failed = try section(compose, from: "        case .failed:\n", to: "draftStatus = .failed")
        XCTAssertTrue(failed.contains("if ComposeFinish.dropsLateDraftSave(finish) {\n                \(delete)"))
        let toggle = try section(compose, from: "private func toggleEncrypt() {", to: "} else if hasContent {")
        let on = try XCTUnwrap(toggle.range(of: "if encryptOn {"))
        let deleted = try XCTUnwrap(toggle.range(of: delete))
        let task = try XCTUnwrap(toggle.range(of: "Task {"))
        XCTAssertLessThan(on.lowerBound, deleted.lowerBound)
        XCTAssertLessThan(deleted.lowerBound, task.lowerBound, "synchronously, before any save")
        let encrypted = try section(compose, from: "private func performEncryptedPersist(silent: Bool) async {",
                                    to: "guard !store.demoMode else {")
        XCTAssertTrue(encrypted.contains(delete))
        let persist = try section(compose, from: "private func performPersist(silent: Bool, syncAfter: Bool) async {",
                                  to: "if encryptsOutgoing { return await performEncryptedPersist(silent: silent) }")
        XCTAssertTrue(try section(persist, from: "guard hasContent else {", to: "return").contains(delete))
        XCTAssertTrue(try section(persist, from: "guard !silent else {", to: "return").contains(delete))
        XCTAssertFalse(compose.contains("DraftRecovery."), "the window never writes a copy")
    }

    /// At launch, before the Outbox is listed or uploaded.
    func testLaunchMovesCopiesBeforeTheOutboxUploads() throws {
        let app = try source("Sources/DreaMail/App/MailStore.swift")
        let startup = try section(app, from: "private func runDeferredStartupWork() async {", to: "await startPolling()")
        let recover = try XCTUnwrap(startup.range(of: "recoverDraftCopies()"))
        let outbox = try XCTUnwrap(startup.range(of: "reloadLocalDrafts()"))
        XCTAssertLessThan(recover.lowerBound, outbox.lowerBound)
    }
}
