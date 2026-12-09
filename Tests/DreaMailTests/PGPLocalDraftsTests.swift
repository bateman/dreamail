import XCTest
import GRDB

/// Drafts of encrypted messages (DEC-097, plan item 8): with Encrypt on a
/// draft is saved on this Mac only (never a Gmail draft, never the Outbox),
/// reopens with Encrypt on, and the Gmail draft it had is deleted only once
/// the local copy is saved. A queued encrypted message keeps only its
/// encrypted bytes. With the switch off nothing changes.
final class PGPLocalDraftsTests: XCTestCase {

    private let account = "alice@example.org"

    private func makeDB() throws -> DatabaseQueue {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        try q.write { db in
            try Account(id: self.account, displayName: "Alice", historyId: nil, lastSyncAt: nil,
                        senderName: "").insert(db)
        }
        return q
    }

    private func draft(id: Int64? = nil, body: String = "The secret plan\n") -> EncryptedDraft {
        let at = Date(timeIntervalSince1970: 1_900_000_000)
        return EncryptedDraft(
            id: id, accountId: account, fromEmail: account,
            toHeader: "Bob <bob@example.net>", ccHeader: "carol@example.net", bccHeader: "",
            subject: "Quarterly plan", body: body, replyToMessageId: "\(account):m1",
            forward: false, forwardAll: false,
            attachmentsJSON: ScheduledSend.encodeAttachments([
                .init(filename: "plan.txt", mimeType: "text/plain", data: Data("p".utf8)),
            ]),
            signatureStyle: nil, signed: false, createdAt: at, updatedAt: at)
    }

    private let gmailDraft = (accountId: "alice@example.org", gmailMessageId: "g42")
    private let offline = URLError(.notConnectedToInternet)

    private func pending(_ q: DatabaseQueue) async throws -> [PendingDraftDeletion] {
        try await q.read { try PGPLocalDrafts.pendingDeletions($0) }
    }

    /// An encrypted PGP/MIME message as the compose window queues it: To,
    /// Cc and Subject in clear in its headers, the rest armored.
    private let encryptedRaw = Data("""
        From: Alice <alice@example.org>\r
        To: =?UTF-8?Q?Bob_B=C3=A9?= <bob@example.net>, carol@example.net\r
        Subject: Quarterly plan\r
        Content-Type: multipart/encrypted; protocol="application/pgp-encrypted"; boundary="b1"\r
        \r
        --b1\r
        Content-Type: application/pgp-encrypted\r
        \r
        Version: 1\r
        --b1\r
        Content-Type: application/octet-stream\r
        \r
        -----BEGIN PGP MESSAGE-----\r
        TEST ONLY\r
        -----END PGP MESSAGE-----\r
        --b1--\r

        """.utf8)

    private func scheduled(raw: Data?) -> ScheduledSend {
        ScheduledSend(id: nil, accountId: account, fromEmail: account,
                      toHeader: "Bob <bob@example.net>", ccHeader: "carol@example.net",
                      bccHeader: "dave@example.net", subject: "Quarterly plan", body: "The secret plan\n",
                      sendAt: Date(timeIntervalSince1970: 1_900_000_000), replyToMessageId: nil,
                      forward: false, replacingDraftId: nil,
                      attachmentsJSON: ScheduledSend.encodeAttachments([
                        .init(filename: "plan.txt", mimeType: "text/plain", data: Data("p".utf8)),
                      ]),
                      createdAt: Date(), messageId: "<1@example.org>", signatureStyle: nil, rawMessage: raw)
    }

    // MARK: - Saved on this Mac, reopened as it was

    func testADraftRoundTripsThroughTheDatabase() async throws {
        let q = try makeDB()
        let saved = try await PGPLocalDrafts.save(draft(), retiring: nil, in: q)
        XCTAssertNotNil(saved.draft.id)
        XCTAssertNil(saved.deletion, "no Gmail draft, nothing to delete")
        let all = try await q.read { try PGPLocalDrafts.all($0, enabled: true) }
        XCTAssertEqual(all, [saved.draft])
        let back = try XCTUnwrap(all.first)
        XCTAssertEqual(back.body, "The secret plan\n")
        XCTAssertEqual(back.toHeader, "Bob <bob@example.net>")
        XCTAssertEqual(back.ccHeader, "carol@example.net")
        XCTAssertEqual(back.attachments.map(\.filename), ["plan.txt"])
        XCTAssertEqual(back.replyToMessageId, "\(account):m1")
        XCTAssertFalse(back.signed, "Sign as it was")

        // Later saves of the same window update the row in place.
        var edited = back
        edited.body = "The new plan\n"
        edited.signed = true
        let again = try await PGPLocalDrafts.save(edited, retiring: nil, in: q)
        XCTAssertEqual(again.draft.id, back.id)
        let rows = try await q.read { try EncryptedDraft.fetchAll($0) }
        XCTAssertEqual(rows.map(\.body), ["The new plan\n"])
        XCTAssertEqual(rows.map(\.signed), [true])
    }

    func testASaveAfterTheRowWasDiscardedWritesItAgain() async throws {
        let q = try makeDB()
        let saved = try await PGPLocalDrafts.save(draft(), retiring: nil, in: q)
        try await q.write { db in _ = try EncryptedDraft.deleteOne(db, key: saved.draft.id) }
        let again = try await PGPLocalDrafts.save(saved.draft, retiring: nil, in: q)
        XCTAssertNotNil(again.draft.id)
        let count = try await q.read { try EncryptedDraft.fetchCount($0) }
        XCTAssertEqual(count, 1, "the text is on disk, not lost")
    }

    func testDraftsFollowTheAccountPickedInTheSidebar() {
        var other = draft()
        other.accountId = "bob@example.net"
        let all = [draft(), other]
        XCTAssertEqual(PGPLocalDrafts.visible(all, accountId: nil), all, "unified: every account")
        XCTAssertEqual(PGPLocalDrafts.visible(all, accountId: account).map(\.accountId), [account])
        XCTAssertEqual(PGPLocalDrafts.visible(all, accountId: "carol@example.net"), [])
    }

    // MARK: - The Gmail draft goes only after the local save, and is never forgotten

    func testTheGmailDraftIsRecordedWithTheSaveAndDeletedAfterIt() async throws {
        let q = try makeDB()
        let saved = try await PGPLocalDrafts.save(draft(), retiring: gmailDraft, in: q)
        let deletion = try XCTUnwrap(saved.deletion)
        XCTAssertEqual(deletion.accountId, account)
        XCTAssertEqual(deletion.gmailMessageId, "g42")
        XCTAssertEqual(deletion.messageId, "\(account):g42")
        var asked: [(String, String)] = []
        var draftsWhenAsked = -1
        let outcome = await PGPLocalDrafts.retire(deletion, in: q) { account, gmailId in
            asked.append((account, gmailId))
            draftsWhenAsked = (try? await q.read { try EncryptedDraft.fetchCount($0) }) ?? -1
        }
        XCTAssertEqual(outcome, .deleted)
        XCTAssertEqual(asked.map(\.0), [account])
        XCTAssertEqual(asked.map(\.1), ["g42"])
        XCTAssertEqual(draftsWhenAsked, 1, "the local copy was on disk before Gmail was asked")
        let left = try await pending(q)
        XCTAssertEqual(left, [])
        // Recorded once per draft, however many saves name it.
        _ = try await PGPLocalDrafts.save(saved.draft, retiring: gmailDraft, in: q)
        _ = try await PGPLocalDrafts.save(saved.draft, retiring: gmailDraft, in: q)
        let again = try await pending(q)
        XCTAssertEqual(again.count, 1)
    }

    func testAFailedLocalSaveRecordsNoDeletion() async throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)   // no account row: the save is refused
        do {
            _ = try await PGPLocalDrafts.save(draft(), retiring: gmailDraft, in: q)
            XCTFail("the save should fail")
        } catch {}
        let left = try await pending(q)
        XCTAssertEqual(left, [], "the Gmail draft stays when the text could not be saved here")
    }

    /// Offline: the local save succeeds, the deletion does not. Whatever
    /// then happens to the encrypted draft (sent, scheduled, discarded: each
    /// deletes its row), the Gmail draft stays recorded until Gmail confirms.
    func testOfflineTheGmailDraftOutlivesTheEncryptedDraft() async throws {
        for ending in ["send", "schedule", "discard"] {
            let q = try makeDB()
            let saved = try await PGPLocalDrafts.save(draft(), retiring: gmailDraft, in: q)
            let deletion = try XCTUnwrap(saved.deletion)
            let offline = self.offline
            let first = await PGPLocalDrafts.retire(deletion, in: q) { _, _ in throw offline }
            XCTAssertEqual(first, .offline, ending)
            // As `scheduleSend(retiringEncryptedID:)`: the row goes in the
            // same transaction as the scheduled message.
            let queued: ScheduledSend? = ending == "schedule"
                ? scheduled(raw: encryptedRaw).keepingOnlyEncryptedRaw() : nil
            let draftId = saved.draft.id
            try await q.write { db in
                try queued?.insert(db)
                _ = try EncryptedDraft.deleteOne(db, key: draftId)
            }
            var left = try await pending(q)
            XCTAssertEqual(left.map(\.gmailMessageId), ["g42"], ending)
            // Back online: the retry deletes it and forgets it.
            var asked = 0
            let next = try XCTUnwrap(left.first)
            let later = await PGPLocalDrafts.retire(next, in: q) { _, _ in asked += 1 }
            XCTAssertEqual(later, .deleted, ending)
            XCTAssertEqual(asked, 1, ending)
            left = try await pending(q)
            XCTAssertEqual(left, [], ending)
        }
    }

    func testServerErrorsWaitAndPermanentRefusalsGiveUp() async throws {
        let q = try makeDB()
        let saved = try await PGPLocalDrafts.save(draft(), retiring: gmailDraft, in: q)
        let deletion = try XCTUnwrap(saved.deletion)
        for code in [500, 503, 429, 401] {
            let outcome = await PGPLocalDrafts.retire(deletion, in: q) { _, _ in throw GmailError.http(code, "") }
            XCTAssertEqual(outcome, .waiting, "\(code)")
        }
        // Gmail's rate limits come as 403 too: they wait, however many.
        for reason in ["rateLimitExceeded", "userRateLimitExceeded"] {
            for _ in 0...PGPLocalDrafts.maxPermanentFailures {
                let body = #"{"error":{"code":403,"errors":[{"reason":"\#(reason)"}]}}"#
                let outcome = await PGPLocalDrafts.retire(deletion, in: q) { _, _ in throw GmailError.http(403, body) }
                XCTAssertEqual(outcome, .waiting, reason)
            }
        }
        var left = try await pending(q)
        XCTAssertEqual(left.map(\.permanentFailures), [0], "transient: not counted")
        for attempt in 1...PGPLocalDrafts.maxPermanentFailures {
            let rows = try await pending(q)
            let current = try XCTUnwrap(rows.first)
            let outcome = await PGPLocalDrafts.retire(current, in: q) { _, _ in throw GmailError.http(403, "") }
            XCTAssertEqual(outcome, attempt < PGPLocalDrafts.maxPermanentFailures ? .waiting : .gaveUp)
        }
        left = try await pending(q)
        XCTAssertEqual(left, [], "no retry at every poll for ever")
        XCTAssertFalse(PGPLocalDrafts.isPermanent(GmailError.http(404, "")))
        XCTAssertFalse(PGPLocalDrafts.isPermanent(offline))
    }

    func testMarkingNothingWithoutARowId() async throws {
        let q = try makeDB()
        let orphan = PendingDraftDeletion(id: nil, accountId: account, gmailMessageId: "g1", createdAt: Date())
        var asked = 0
        let outcome = await PGPLocalDrafts.retire(orphan, in: q) { _, _ in asked += 1 }
        XCTAssertEqual(outcome, .waiting)
        XCTAssertEqual(asked, 0)
    }

    // MARK: - Account removal and the switch

    func testRemovingTheAccountDeletesItsDraftsAndDeletions() async throws {
        let q = try makeDB()
        _ = try await PGPLocalDrafts.save(draft(), retiring: gmailDraft, in: q)
        try await q.write { db in try AccountLifecycle.purgeAccount(db, id: self.account) }
        let drafts = try await q.read { try EncryptedDraft.fetchCount($0) }
        let deletions = try await q.read { try PendingDraftDeletion.fetchCount($0) }
        XCTAssertEqual(drafts, 0)
        XCTAssertEqual(deletions, 0, "a removed account's drafts are not retried")
    }

    func testTheAccountRowCascadesToItsDraftsAndDeletions() async throws {
        let q = try makeDB()
        _ = try await PGPLocalDrafts.save(draft(), retiring: gmailDraft, in: q)
        try await q.write { db in _ = try Account.deleteOne(db, key: self.account) }
        let drafts = try await q.read { try EncryptedDraft.fetchCount($0) }
        let deletions = try await q.read { try PendingDraftDeletion.fetchCount($0) }
        XCTAssertEqual(drafts, 0)
        XCTAssertEqual(deletions, 0)
    }

    func testSwitchedOffNoEncryptedDraftIsListed() async throws {
        let q = try makeDB()
        _ = try await PGPLocalDrafts.save(draft(), retiring: nil, in: q)
        let off = try await q.read { try PGPLocalDrafts.all($0, enabled: false) }
        XCTAssertEqual(off, [], "a build without OpenPGP never reopens one in a plain compose")
    }

    // MARK: - Queued encrypted messages keep only the encrypted bytes

    func testAnEncryptedScheduledRowHasNoCleartextColumns() async throws {
        XCTAssertTrue(PGPComposeEncryption.isEncrypted(raw: encryptedRaw))
        let row = scheduled(raw: encryptedRaw).keepingOnlyEncryptedRaw()
        XCTAssertTrue(row.holdsEncryptedRaw)
        XCTAssertEqual(row.toHeader, "")
        XCTAssertEqual(row.ccHeader, "")
        XCTAssertEqual(row.bccHeader, "")
        XCTAssertEqual(row.body, "")
        XCTAssertTrue(row.attachments.isEmpty)
        XCTAssertEqual(row.rawMessage, encryptedRaw, "sent exactly as encrypted")
        XCTAssertEqual(row.subject, "Quarterly plan", "in clear in the message too")
        XCTAssertEqual(row.messageId, "<1@example.org>")
        // The list reads the To line from the message's own headers.
        XCTAssertEqual(row.displayToHeader, "Bob Bé <bob@example.net>, carol@example.net")

        // As stored.
        let q = try makeDB()
        try await q.write { db in try row.insert(db) }
        // `Row` is not Sendable, and Swift 6.4 picks the async `read` here:
        // copy the columns out inside the closure.
        let stored = try await q.read { db -> (to: String?, cc: String?, bcc: String?, body: String?,
                                               attachments: Data?)? in
            guard let fetched = try Row.fetchOne(
                db, sql: "SELECT toHeader, ccHeader, bccHeader, body, attachmentsJSON FROM scheduledSend")
            else { return nil }
            return (fetched["toHeader"], fetched["ccHeader"], fetched["bccHeader"], fetched["body"],
                    fetched["attachmentsJSON"])
        }
        XCTAssertEqual(stored?.to, "")
        XCTAssertEqual(stored?.cc, "")
        XCTAssertEqual(stored?.bcc, "")
        XCTAssertEqual(stored?.body, "")
        XCTAssertEqual(stored?.attachments, ScheduledSend.encodeAttachments([]))
    }

    func testSignedAndPlainScheduledRowsAreUnchanged() {
        let signed = Data("Content-Type: multipart/signed; boundary=\"s\"\r\nTo: bob@example.net\r\n\r\n--s--\r\n".utf8)
        for raw in [signed, nil] {
            let row = scheduled(raw: raw)
            XCTAssertFalse(row.holdsEncryptedRaw)
            XCTAssertEqual(row.keepingOnlyEncryptedRaw(), row)
            XCTAssertEqual(row.displayToHeader, row.toHeader)
        }
    }

    /// A long header block (a References line copied from a long thread,
    /// many recipients) does not hide the encrypted Content-Type.
    func testLongHeadersStillReadAsEncrypted() {
        let refs = (0..<4000).map { "<\($0)@example.net>" }.joined(separator: " ")
        XCTAssertGreaterThan(refs.utf8.count, 64 * 1024)
        var raw = Data("References: \(refs)\r\n".utf8)
        raw.append(encryptedRaw)
        XCTAssertTrue(PGPComposeEncryption.isEncrypted(raw: raw))
        let row = scheduled(raw: raw)
        XCTAssertTrue(row.holdsEncryptedRaw)
        XCTAssertEqual(row.keepingOnlyEncryptedRaw().body, "")
        XCTAssertFalse(PGPComposeEncryption.canReopenInCompose(row: row, pgpEnabled: true))
        // A bare-LF header block ends at its first empty line.
        let lf = Data("To: bob@example.net\nContent-Type: multipart/encrypted; boundary=b\n\nbody\r\n\r\nx".utf8)
        XCTAssertTrue(scheduled(raw: lf).holdsEncryptedRaw)
    }

    /// Only the encrypted bytes are kept, so an encrypted scheduled row is
    /// never edited back into compose, in any build; a signed or plain one
    /// still is.
    func testAnEncryptedScheduledRowNeverReopensInCompose() {
        let encrypted = scheduled(raw: encryptedRaw).keepingOnlyEncryptedRaw()
        XCTAssertFalse(PGPComposeEncryption.canReopenInCompose(row: encrypted, pgpEnabled: true))
        XCTAssertFalse(PGPComposeEncryption.canReopenInCompose(row: encrypted, pgpEnabled: false))
        let signed = Data("Content-Type: multipart/signed\r\n\r\nx".utf8)
        XCTAssertTrue(PGPComposeEncryption.canReopenInCompose(row: scheduled(raw: signed), pgpEnabled: false))
        XCTAssertTrue(PGPComposeEncryption.canReopenInCompose(row: scheduled(raw: nil), pgpEnabled: false))
    }

    func testV75AddsTheTableAndDropsTheCleartextOfEarlierEncryptedRows() throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q, upTo: "v74")
        try q.write { db in
            try Account(id: self.account, displayName: "Alice", historyId: nil, lastSyncAt: nil,
                        senderName: "").insertIntoEarlierSchema(db)
            XCTAssertFalse(try db.tableExists("encryptedDraft"))
            try self.scheduled(raw: self.encryptedRaw).insertIntoEarlierSchema(db)
            try self.scheduled(raw: nil).insertIntoEarlierSchema(db)
        }
        try AppDatabase.migrator.migrate(q)
        try q.read { db in
            XCTAssertTrue(try db.tableExists("encryptedDraft"))
            XCTAssertTrue(try db.tableExists("pendingDraftDeletion"))
            XCTAssertTrue(try AppDatabase.migrator.hasCompletedMigrations(db))
            let rows = try ScheduledSend.order(Column("id")).fetchAll(db)
            XCTAssertEqual(rows.count, 2)
            XCTAssertEqual(rows[0].body, "")
            XCTAssertEqual(rows[0].toHeader, "")
            XCTAssertEqual(rows[0].bccHeader, "")
            XCTAssertTrue(rows[0].attachments.isEmpty)
            XCTAssertEqual(rows[0].rawMessage, self.encryptedRaw)
            XCTAssertEqual(rows[1].body, "The secret plan\n", "a plain row keeps its fields")
            XCTAssertEqual(rows[1].bccHeader, "dave@example.net")
        }
    }

    // MARK: - With Encrypt on, nothing goes to Gmail or the Outbox

    private func section(_ text: String, from start: String, to end: String,
                         file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let a = try XCTUnwrap(text.range(of: start), start, file: file, line: line)
        let b = try XCTUnwrap(text.range(of: end, range: a.upperBound..<text.endIndex), end, file: file, line: line)
        return String(text[a.upperBound..<b.lowerBound])
    }

    /// Every save of the compose window goes through `performPersist`,
    /// which with Encrypt on hands it to the local path before any Gmail or
    /// Outbox writer; the local path calls neither.
    func testWithEncryptOnNoDraftsCreateOrUpdateAndNoOutboxRow() throws {
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        let persist = try section(compose, from: "private func performPersist(silent: Bool, syncAfter: Bool) async {",
                                  to: "private var attachmentSourcesStillLoading: [Message] {")
        let local = try XCTUnwrap(persist.range(of: "if encryptsOutgoing { return await performEncryptedPersist(silent: silent) }"))
        for writer in ["store.persistDraft(", "store.saveDraft("] {
            let at = try XCTUnwrap(persist.range(of: writer), writer)
            XCTAssertLessThan(local.lowerBound, at.lowerBound, writer)
        }
        // After its last await, the Gmail path checks again.
        XCTAssertTrue(persist.contains("guard !encryptsOutgoing && !holdsPlaintextForPGPDefault else {"))
        // The only Gmail and Outbox writers of the window are those two.
        for writer in ["store.persistDraft(", "store.saveDraft("] {
            XCTAssertEqual(compose.components(separatedBy: writer).count - 1, 1, writer)
        }
        let encrypted = try section(compose, from: "private func performEncryptedPersist(silent: Bool) async {",
                                    to: "private func retireEncryptedDraft() {")
        XCTAssertTrue(encrypted.contains("store.persistEncryptedDraft("))
        for writer in ["persistDraft(", "saveDraft(", "LocalDraft(id:", "createDraft", "updateDraft"] {
            XCTAssertFalse(encrypted.contains(writer), writer)
        }

        let store = try ForkIdentityTests.repoFile("Sources/DreaMail/App/MailStore+Compose.swift")
        let save = try section(store, from: "func persistEncryptedDraft(", to: "func editEncryptedDraft(")
        XCTAssertTrue(save.contains("guard PGPFeatures.isEnabled, !demoMode, cacheAcceptsWrites(silent: silent) else { return nil }"))
        XCTAssertTrue(save.contains("saved = try await PGPLocalDrafts.save(draft, retiring: retiring, in: db)"))
        // Writers of Gmail drafts and of Outbox rows (the Outbox copy is
        // only deleted, `deleteLocalDraft`).
        for writer in ["saveDraft(", "persistDraft(", "LocalDraft(id:", "LocalDraft.insert", "createDraft",
                       "updateDraft", ".insert(", ".update(db"] {
            XCTAssertFalse(save.contains(writer), writer)
        }
        // The Outbox upload reads the Outbox table only.
        let flush = try section(store, from: "func flushLocalDrafts() async {", to: "// MARK: - Encrypted drafts")
        XCTAssertFalse(flush.contains("EncryptedDraft"))
        XCTAssertFalse(flush.contains("encryptedDraft"))
        let lib = try ForkIdentityTests.repoFile("Sources/DreaMail/PGP/PGPLocalDrafts.swift")
        let outbox = try NSRegularExpression(pattern: #"(?<![A-Za-z])(LocalDraft|localDraft)\b"#)
        XCTAssertEqual(outbox.numberOfMatches(in: lib, range: NSRange(lib.startIndex..., in: lib)), 0,
                       "the Outbox is never touched here")
        for gmail in ["GmailClient", "createDraft", "updateDraft", "client("] {
            XCTAssertFalse(lib.contains(gmail), gmail)
        }
        // Every scheduled row is written through `scheduled(at:)`, which
        // keeps only the encrypted bytes of an encrypted message.
        XCTAssertTrue(store.contains("rawMessage: rawMessage)\n                // Encrypted: only the encrypted bytes are stored.\n                .keepingOnlyEncryptedRaw()"))
        let built = try NSRegularExpression(pattern: #"(?<![A-Za-z])ScheduledSend\("#)
        XCTAssertEqual(built.numberOfMatches(in: store, range: NSRange(store.startIndex..., in: store)), 1,
                       "built in one place")
    }

    /// The window's own order: the Outbox copy and the Gmail draft are
    /// retired from the saved row, after `persistEncryptedDraft` returned;
    /// a send, schedule or discard deletes the local copy too; a save to
    /// Gmail with Encrypt off supersedes it.
    func testTheComposeWindowRetiresCopiesOnlyAfterTheLocalSave() throws {
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        let encrypted = try section(compose, from: "private func performEncryptedPersist(silent: Bool) async {",
                                    to: "private func retireEncryptedDraft() {")
        let saved = try XCTUnwrap(encrypted.range(of: "guard let saved = await store.persistEncryptedDraft("))
        for retire in ["localDraft = nil", "replacingDraft = nil", "serverDraftGone = true"] {
            let at = try XCTUnwrap(encrypted.range(of: retire), retire)
            XCTAssertLessThan(saved.lowerBound, at.lowerBound, retire)
        }
        XCTAssertTrue(encrypted.contains("if let server, liveDraft?.id == server.id {"))
        // Sign is part of what was saved: changing it saves again.
        XCTAssertTrue(compose.contains("? (encryptedDraft?.signed == signsOutgoing && liveDraft == nil && localDraft == nil)"))
        XCTAssertTrue(compose.contains("signOn.toggle()\n                            // An encrypted draft keeps Sign as it is\n                            // (`lastSaveMatchesEncryption`).\n                            scheduleAutosave()"))
        let store = try ForkIdentityTests.repoFile("Sources/DreaMail/App/MailStore+Compose.swift")
        let save = try section(store, from: "func persistEncryptedDraft(", to: "func editEncryptedDraft(")
        let written = try XCTUnwrap(save.range(of: "saved = try await PGPLocalDrafts.save("))
        let failed = try XCTUnwrap(save.range(of: "return nil\n        }"))
        for after in ["if let outboxCopy { deleteLocalDraft(outboxCopy, silent: true) }",
                      "if let deletion = saved.deletion { Task { await self.retireServerDraft(deletion) } }"] {
            let at = try XCTUnwrap(save.range(of: after), after)
            XCTAssertLessThan(written.lowerBound, at.lowerBound, after)
            XCTAssertLessThan(failed.lowerBound, at.lowerBound, "a failed save returns before: \(after)")
        }
        XCTAssertFalse(save.contains("await retireServerDraft("), "the card is not held while Gmail deletes")
        // The recorded Gmail draft is never forgotten with the encrypted
        // draft: removing that row, or scheduling its message, leaves the
        // record; only a confirmed deletion (or a give-up) drops it, and the
        // local copy of the Gmail draft goes only once Gmail confirmed.
        let delete = try section(store, from: "func deleteEncryptedDraft(", to: "func retireServerDraft(")
        let schedule0 = try section(store, from: "func scheduleSend(_ p: PendingSend,", to: "func editScheduledSend(")
        for body in [delete, schedule0] {
            XCTAssertFalse(body.contains("PendingDraftDeletion"))
            XCTAssertFalse(body.contains("pendingDraftDeletion"))
        }
        let retire = try section(store, from: "func retireServerDraft(", to: "func retryServerDraftDeletions(")
        let deleted = try XCTUnwrap(retire.range(of: "case .deleted:"))
        let local = try XCTUnwrap(retire.range(of: "removeLocalDraftMessage(local"))
        XCTAssertLessThan(deleted.lowerBound, local.lowerBound)
        XCTAssertEqual(retire.components(separatedBy: "removeLocalDraftMessage(").count - 1, 1)
        // One remote delete for both paths.
        XCTAssertTrue(retire.contains("try await self.deleteRemoteDraft(accountId: account, gmailMessageId: gmailId)"))
        let underlying = try section(store, from: "func deleteUnderlyingDraft(", to: "func deleteRemoteDraft(")
        XCTAssertTrue(underlying.contains("try await deleteRemoteDraft(accountId: draftMessage.accountId,"))
        XCTAssertEqual(store.components(separatedBy: ".listDrafts()").count - 1, 1)

        // Send, schedule and discard take the local copy along.
        let send = try section(compose, from: "private func send() {", to: "// MARK: OpenPGP signing and encryption")
        XCTAssertTrue(send.contains("retireEncryptedDraft()"))
        let protected = try section(compose, from: "private func finishProtected(", to: "private func signPassphraseSheet(")
        XCTAssertTrue(protected.contains("retireEncryptedDraft()\n                store.queueSend(pending)"))
        XCTAssertTrue(protected.contains("retiringEncryptedID: encryptedDraft?.id"))
        let schedule = try section(compose, from: "private func scheduleSend(at date: Date) {", to: "\n    }\n")
        XCTAssertTrue(schedule.contains("retiringEncryptedID: encryptedDraft?.id"))
        let discard = try section(compose, from: "private func discardAndCloseImmediately() {", to: "close()")
        XCTAssertTrue(discard.contains("store.deleteEncryptedDraft(encryptedDraft"))
        XCTAssertEqual(compose.components(separatedBy: "if !encryptsOutgoing { retireEncryptedDraft() }").count - 1, 2,
                       "after a save that reached Gmail or the Outbox")
        // Reopened from Drafts with Encrypt on, and Sign as it was.
        XCTAssertTrue(compose.contains("if PGPFeatures.isEnabled, let local = request.encryptedDraft {\n                encryptOn = true\n                signOn = local.signed"))
        XCTAssertTrue(store.contains("request.encryptedDraft = row\n        openCompose(request)"))
        let edit = try section(store, from: "func editEncryptedDraft(", to: "func deleteEncryptedDraft(")
        XCTAssertTrue(edit.contains("guard PGPFeatures.isEnabled else { return }"))
    }

    func testTheReconnectFlushRetriesTheGmailDeletions() throws {
        let sync = try ForkIdentityTests.repoFile("Sources/DreaMail/App/MailStore+Sync.swift")
        XCTAssertTrue(sync.contains("await flushLocalDrafts()\n        await retryServerDraftDeletions()"))
    }
}
