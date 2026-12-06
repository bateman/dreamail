import XCTest
import GRDB

/// DEC-157: a compose card's text is written to its own table before each
/// save to Gmail, so a refused autosave followed by a crash or force quit
/// does not lose it. Never the Outbox; moved there at launch only when it
/// is newer than the Gmail draft it replaces. Gmail path only.
final class DraftRecoveryTests: XCTestCase {

    private let account = "alice@example.org"
    private let card = UUID()
    private let saveTime = Date(timeIntervalSince1970: 1_900_000_000)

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

    private func draft(_ body: String = "Unsaved text", replacing: String? = nil,
                       id: Int64? = nil, account: String? = nil) -> LocalDraft {
        LocalDraft(id: id, accountId: account ?? self.account, fromEmail: "",
                   toHeader: "bob@example.net", ccHeader: "", bccHeader: "",
                   subject: "Plan", body: body, replyToMessageId: nil, forward: false,
                   replacingDraftId: replacing,
                   attachmentsJSON: ScheduledSend.encodeAttachments([]),
                   createdAt: saveTime, updatedAt: saveTime)
    }

    /// A cached Gmail draft `gmailId` dated `date`.
    private func cacheGmailDraft(_ db: Database, gmailId: String, date: Date) throws {
        _ = try SyncEngine.upsertPending(db, items: [.init(
            message: Message(
                id: "\(account):\(gmailId)", accountId: account, gmailId: gmailId,
                threadId: "\(account):t1", fromHeader: account, toHeader: "bob@example.net",
                ccHeader: "", subject: "Plan", date: date, snippet: "", bodyText: "Old text",
                bodyHTML: nil, messageIdHeader: "", referencesHeader: "", labelIds: "DRAFT",
                isUnread: false, hasAttachment: false),
            attachments: [])])
    }

    private func count(_ db: Database, _ table: String) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table)") ?? 0
    }

    // MARK: - The table

    func testACopyIsOverwrittenPerCardAndNeverInTheOutbox() throws {
        let q = try makeDB()
        try q.write { db in
            try DraftRecovery.write(db, id: self.card, draft: self.draft("First"))
            try DraftRecovery.write(db, id: self.card, draft: self.draft("Second", replacing: "\(self.account):g1"))
            XCTAssertEqual(try self.count(db, "draftRecoveryCopy"), 1)
            XCTAssertEqual(try self.count(db, "localDraft"), 0, "the copy is not the Outbox")
            let copy = try XCTUnwrap(try DraftRecoveryCopy.fetchOne(db, key: self.card.uuidString))
            XCTAssertEqual(copy.draftId, "\(self.account):g1")
            XCTAssertEqual(try JSONDecoder().decode(LocalDraft.self, from: copy.content).body, "Second")
        }
    }

    func testDeletingReportsWhetherThereWasACopy() throws {
        let q = try makeDB()
        try q.write { db in
            try DraftRecovery.write(db, id: self.card, draft: self.draft())
            XCTAssertTrue(try DraftRecovery.delete(db, id: self.card))
            XCTAssertFalse(try DraftRecovery.delete(db, id: self.card))
        }
    }

    func testNoCopyForARemovedAccount() throws {
        let q = try makeDB()
        try q.write { db in
            XCTAssertThrowsError(try DraftRecovery.write(db, id: self.card, draft: self.draft(account: "gone@example.org")))
        }
    }

    // MARK: - Launch

    func testWithNoGmailDraftTheCopyMovesToTheOutbox() throws {
        let q = try makeDB()
        try q.write { db in
            try DraftRecovery.write(db, id: self.card, draft: self.draft())
            XCTAssertEqual(try DraftRecovery.moveToOutbox(db), 1)
            XCTAssertEqual(try LocalDraft.fetchAll(db).map(\.body), ["Unsaved text"])
            XCTAssertEqual(try self.count(db, "draftRecoveryCopy"), 0)
        }
    }

    func testACopyNewerThanTheGmailDraftMovesToTheOutboxAndReplacesIt() throws {
        let q = try makeDB()
        try q.write { db in
            try self.cacheGmailDraft(db, gmailId: "g1", date: self.saveTime.addingTimeInterval(-60))
            try DraftRecovery.write(db, id: self.card, draft: self.draft(replacing: "\(self.account):g1"))
            XCTAssertEqual(try DraftRecovery.moveToOutbox(db), 1)
            let row = try XCTUnwrap(try LocalDraft.fetchOne(db))
            XCTAssertEqual(row.replacingDraftId, "\(self.account):g1", "the upload replaces the Gmail draft")
            XCTAssertEqual(try self.count(db, "draftRecoveryCopy"), 0)
        }
    }

    func testACopyNotNewerThanTheGmailDraftIsDropped() throws {
        let q = try makeDB()
        try q.write { db in
            try self.cacheGmailDraft(db, gmailId: "g1", date: self.saveTime.addingTimeInterval(60))
            try DraftRecovery.write(db, id: self.card, draft: self.draft(replacing: "\(self.account):g1"))
            XCTAssertEqual(try DraftRecovery.moveToOutbox(db), 0)
            XCTAssertEqual(try self.count(db, "localDraft"), 0)
            XCTAssertEqual(try self.count(db, "draftRecoveryCopy"), 0)
        }
    }

    /// A card reopened from the Outbox: its row is updated, not doubled.
    func testACopyOfAnOutboxDraftUpdatesThatRow() throws {
        let q = try makeDB()
        try q.write { db in
            var outbox = self.draft("Offline text")
            try outbox.insert(db)
            outbox.id = db.lastInsertedRowID   // as `persistDraft` reads it back
            try DraftRecovery.write(db, id: self.card, draft: self.draft("Newer text", id: outbox.id))
            XCTAssertEqual(try DraftRecovery.moveToOutbox(db), 1)
            XCTAssertEqual(try LocalDraft.fetchAll(db).map(\.body), ["Newer text"])
        }
    }

    // MARK: - Deleted means gone (DEC-019)

    func testRemovingTheAccountDeletesItsCopiesOnly() throws {
        let q = try makeDB()
        try q.write { db in
            try DraftRecovery.write(db, id: self.card, draft: self.draft())
            try DraftRecovery.write(db, id: UUID(), draft: self.draft(account: "bob@example.org"))
            try AccountLifecycle.purgeAccount(db, id: self.account)
            XCTAssertEqual(try String.fetchAll(db, sql: "SELECT accountId FROM draftRecoveryCopy"),
                           ["bob@example.org"])
        }
    }

    func testTheAccountRowCascadesToItsCopies() throws {
        let q = try makeDB()
        try q.write { db in
            try DraftRecovery.write(db, id: self.card, draft: self.draft())
            try db.execute(sql: "DELETE FROM account WHERE id = ?", arguments: [self.account])
            XCTAssertEqual(try self.count(db, "draftRecoveryCopy"), 0)
        }
    }

    // MARK: - Wiring in the store and the compose window

    private func section(_ text: String, from start: String, to end: String,
                         file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let a = try XCTUnwrap(text.range(of: start), start, file: file, line: line)
        let b = try XCTUnwrap(text.range(of: end, range: a.upperBound..<text.endIndex), end, file: file, line: line)
        return String(text[a.upperBound..<b.lowerBound])
    }

    private func store() throws -> String {
        try ForkIdentityTests.repoFile("Sources/DreaMail/App/MailStore+Compose.swift")
    }

    /// Written and awaited before Gmail is asked, on the Gmail path only.
    func testTheCopyIsWrittenBeforeTheCallToGmail() throws {
        let persist = try section(store(), from: "func persistDraft(", to: "// MARK: - Recovery copies")
        let write = try XCTUnwrap(persist.range(
            of: "if let composingRequestId { await writeDraftRecoveryCopy(row, id: composingRequestId) }"))
        let offline = try XCTUnwrap(persist.range(of: "if !isOffline {"))
        let gmail = try XCTUnwrap(persist.range(of: "try await saveDraft("))
        XCTAssertLessThan(offline.lowerBound, write.lowerBound, "offline the Outbox takes it directly")
        XCTAssertLessThan(write.lowerBound, gmail.lowerBound)
        // The one writer of copies in the app.
        XCTAssertEqual(try store().components(separatedBy: "writeDraftRecoveryCopy(").count - 1, 2,
                       "its definition and the call above")
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        XCTAssertFalse(compose.contains("writeDraftRecoveryCopy("))
        XCTAssertFalse(compose.contains("DraftRecovery."))
    }

    /// Gmail confirmed the save: the copy goes before anything else can fail.
    func testTheCopyIsDeletedOnceGmailCreatedTheDraft() throws {
        let save = try section(store(), from: "func saveDraft(from accountId: String", to: "let newLocalId =")
        let created = try XCTUnwrap(save.range(of: "created = try await gmail.createDraft(raw: raw, threadId: nil)"))
        let deleted = try XCTUnwrap(save.range(of: "if let composingRequestId { deleteDraftRecoveryCopy(composingRequestId) }"))
        XCTAssertLessThan(created.lowerBound, deleted.lowerBound)
    }

    /// 401, 429 and 5xx during autosave: no Outbox row, so the copy stays.
    func testARefusedAutosaveKeepsTheCopy() throws {
        for error in [GmailError.http(401, "invalid credentials"), GmailError.http(429, "rate limit"),
                      GmailError.http(500, "backend"), GmailError.http(503, "unavailable")] {
            XCTAssertFalse(DraftSavePolicy.keepsDraftLocally(error: error, closing: false), "\(error)")
        }
        let persist = try section(store(), from: "func persistDraft(", to: "// MARK: - Recovery copies")
        let refused = try section(persist, from: "} catch {", to: "else { return .failed }")
        XCTAssertFalse(refused.contains("DraftRecovery"))
        XCTAssertFalse(refused.contains("deleteDraftRecoveryCopy"))
        // Kept in the Outbox instead: deleted in the same transaction.
        XCTAssertTrue(persist.contains("if let composingRequestId { try DraftRecovery.delete(db, id: composingRequestId) }\n                return saved"))
    }

    /// Every write and deletion of a copy schedules the scrub.
    func testTheScrubFollowsEveryWriteAndDeletion() throws {
        let recovery = try section(store(), from: "// MARK: - Recovery copies", to: "// MARK: - Outbox")
        XCTAssertEqual(recovery.components(separatedBy: "AppDatabase.shared.scheduleScrub()").count - 1, 3)
        let persist = try section(store(), from: "func persistDraft(", to: "// MARK: - Recovery copies")
        XCTAssertTrue(persist.contains("if composingRequestId != nil { AppDatabase.shared.scheduleScrub() }"))
    }

    /// Encrypt on: no copy is written (the window saves on this Mac before
    /// `persistDraft`), and turning it on deletes the copy.
    func testEncryptOnWritesNoCopyAndDeletesTheOne() throws {
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        let persist = try section(compose, from: "private func performPersist(silent: Bool, syncAfter: Bool) async {",
                                  to: "private var attachmentSourcesStillLoading: [Message] {")
        let local = try XCTUnwrap(persist.range(of: "if encryptsOutgoing { return await performEncryptedPersist(silent: silent) }"))
        let gmail = try XCTUnwrap(persist.range(of: "store.persistDraft("))
        XCTAssertLessThan(local.lowerBound, gmail.lowerBound)
        let encrypted = try section(compose, from: "private func performEncryptedPersist(silent: Bool) async {",
                                    to: "private func retireEncryptedDraft() {")
        XCTAssertTrue(encrypted.contains("composingRequestId: request.id) else {"))
        let save = try section(store(), from: "func persistEncryptedDraft(", to: "func editEncryptedDraft(")
        let written = try XCTUnwrap(save.range(of: "saved = try await PGPLocalDrafts.save("))
        let deleted = try XCTUnwrap(save.range(of: "if let composingRequestId { deleteDraftRecoveryCopy(composingRequestId) }"))
        XCTAssertLessThan(written.lowerBound, deleted.lowerBound, "only once the encrypted draft is saved")
    }

    /// Sent, scheduled, discarded or saved and closed: the copy goes.
    func testClosingTheCardDeletesTheCopy() throws {
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        let close = try section(compose, from: "private func close() {", to: "store.clearComposeRequest()")
        XCTAssertTrue(close.contains("store.deleteDraftRecoveryCopy(request.id)"))
    }

    /// At launch, before the Outbox is listed or uploaded.
    func testLaunchMovesCopiesBeforeTheOutboxUploads() throws {
        let app = try ForkIdentityTests.repoFile("Sources/DreaMail/App/MailStore.swift")
        let startup = try section(app, from: "private func runDeferredStartupWork() async {", to: "await startPolling()")
        let recover = try XCTUnwrap(startup.range(of: "recoverDraftCopies()"))
        let outbox = try XCTUnwrap(startup.range(of: "reloadLocalDrafts()"))
        XCTAssertLessThan(recover.lowerBound, outbox.lowerBound)
    }
}
