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

    private func draft(id: Int64? = nil, body: String = "The secret plan\n",
                       serverGmailId: String? = nil) -> EncryptedDraft {
        let at = Date(timeIntervalSince1970: 1_900_000_000)
        return EncryptedDraft(
            id: id, accountId: account, fromEmail: account,
            toHeader: "Bob <bob@example.net>", ccHeader: "carol@example.net", bccHeader: "",
            subject: "Quarterly plan", body: body, replyToMessageId: "\(account):m1",
            forward: false, forwardAll: false,
            attachmentsJSON: ScheduledSend.encodeAttachments([
                .init(filename: "plan.txt", mimeType: "text/plain", data: Data("p".utf8)),
            ]),
            signatureStyle: nil, signed: false,
            serverDraftAccountId: serverGmailId == nil ? nil : account, serverDraftGmailId: serverGmailId,
            createdAt: at, updatedAt: at)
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
        var deletions = 0
        let saved = try await PGPLocalDrafts.save(draft(), in: q) { _, _ in deletions += 1; return true }
        XCTAssertNotNil(saved.id)
        XCTAssertEqual(deletions, 0, "no Gmail draft recorded, nothing to delete")
        let all = try await q.read { try PGPLocalDrafts.all($0, enabled: true) }
        XCTAssertEqual(all, [saved])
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
        let again = try await PGPLocalDrafts.save(edited, in: q) { _, _ in true }
        XCTAssertEqual(again.id, back.id)
        let rows = try await q.read { try EncryptedDraft.fetchAll($0) }
        XCTAssertEqual(rows.map(\.body), ["The new plan\n"])
    }

    func testASaveAfterTheRowWasDiscardedWritesItAgain() async throws {
        let q = try makeDB()
        let saved = try await PGPLocalDrafts.save(draft(), in: q) { _, _ in true }
        try await q.write { db in _ = try EncryptedDraft.deleteOne(db, key: saved.id) }
        let again = try await PGPLocalDrafts.save(saved, in: q) { _, _ in true }
        XCTAssertNotNil(again.id)
        let count = try await q.read { try EncryptedDraft.fetchCount($0) }
        XCTAssertEqual(count, 1, "the text is on disk, not lost")
    }

    // MARK: - The Gmail draft goes only after the local save

    func testTheGmailDraftIsDeletedOnlyOnceTheLocalCopyIsSaved() async throws {
        let q = try makeDB()
        var asked: [(String, String)] = []
        var rowsWhenAsked = -1
        let saved = try await PGPLocalDrafts.save(draft(serverGmailId: "g42"), in: q) { account, gmailId in
            asked.append((account, gmailId))
            rowsWhenAsked = (try? await q.read { try EncryptedDraft.fetchCount($0) }) ?? -1
            return true
        }
        XCTAssertEqual(asked.map(\.0), [account])
        XCTAssertEqual(asked.map(\.1), ["g42"])
        XCTAssertEqual(rowsWhenAsked, 1, "the local copy was on disk before Gmail was asked")
        XCTAssertNil(saved.serverDraftGmailId)
        let stored = try await q.read { try EncryptedDraft.fetchOne($0) }
        XCTAssertNil(stored?.serverDraftGmailId)
        XCTAssertNil(stored?.serverDraftAccountId)
        let waiting = try await q.read { try PGPLocalDrafts.awaitingServerDelete($0) }
        XCTAssertEqual(waiting, [])
    }

    func testAFailedLocalSaveDeletesNothing() async throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)   // no account row: the save is refused
        var asked = 0
        do {
            _ = try await PGPLocalDrafts.save(draft(serverGmailId: "g42"), in: q) { _, _ in asked += 1; return true }
            XCTFail("the save should fail")
        } catch {}
        XCTAssertEqual(asked, 0, "the Gmail draft stays when the text could not be saved here")
    }

    func testAGmailDraftThatCouldNotBeDeletedStaysRecordedForTheRetry() async throws {
        let q = try makeDB()
        let saved = try await PGPLocalDrafts.save(draft(serverGmailId: "g42"), in: q) { _, _ in false }
        XCTAssertEqual(saved.serverDraftGmailId, "g42")
        XCTAssertEqual(saved.serverDraftMessageId, "\(account):g42")
        var waiting = try await q.read { try PGPLocalDrafts.awaitingServerDelete($0) }
        XCTAssertEqual(waiting.map(\.id), [saved.id])

        // The next save of the window tries again, even with no draft passed.
        var asked: [String] = []
        let next = PGPLocalDrafts.recording(serverDraftAccountId: nil, gmailId: nil, in: saved)
        XCTAssertEqual(next.serverDraftGmailId, "g42", "nothing passed: what the row recorded stays")
        _ = try await PGPLocalDrafts.save(next, in: q) { _, gmailId in asked.append(gmailId); return true }
        XCTAssertEqual(asked, ["g42"])
        waiting = try await q.read { try PGPLocalDrafts.awaitingServerDelete($0) }
        XCTAssertEqual(waiting, [])
    }

    func testMarkingDeletedLeavesANewerGmailDraftRecorded() throws {
        let q = try makeDB()
        let id = try q.write { db in try PGPLocalDrafts.write(db, self.draft(serverGmailId: "g2")).id }
        try q.write { db in try PGPLocalDrafts.markServerDraftDeleted(db, id: XCTUnwrap(id), gmailId: "g1") }
        XCTAssertEqual(try q.read { try EncryptedDraft.fetchOne($0)?.serverDraftGmailId }, "g2")
        try q.write { db in try PGPLocalDrafts.markServerDraftDeleted(db, id: XCTUnwrap(id), gmailId: "g2") }
        XCTAssertNil(try q.read { try EncryptedDraft.fetchOne($0)?.serverDraftGmailId })
    }

    // MARK: - Account removal and the switch

    func testRemovingTheAccountDeletesItsEncryptedDrafts() async throws {
        let q = try makeDB()
        _ = try await PGPLocalDrafts.save(draft(), in: q) { _, _ in true }
        try await q.write { db in try AccountLifecycle.purgeAccount(db, id: self.account) }
        let count = try await q.read { try EncryptedDraft.fetchCount($0) }
        XCTAssertEqual(count, 0)
    }

    func testTheAccountRowCascadesToItsEncryptedDrafts() async throws {
        let q = try makeDB()
        _ = try await PGPLocalDrafts.save(draft(), in: q) { _, _ in true }
        try await q.write { db in _ = try Account.deleteOne(db, key: self.account) }
        let count = try await q.read { try EncryptedDraft.fetchCount($0) }
        XCTAssertEqual(count, 0)
    }

    func testSwitchedOffNoEncryptedDraftIsListed() async throws {
        let q = try makeDB()
        _ = try await PGPLocalDrafts.save(draft(), in: q) { _, _ in true }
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
        let stored = try await q.read { db in
            try Row.fetchOne(db, sql: "SELECT toHeader, ccHeader, bccHeader, body, attachmentsJSON FROM scheduledSend")
        }
        XCTAssertEqual(stored?["toHeader"], "")
        XCTAssertEqual(stored?["ccHeader"], "")
        XCTAssertEqual(stored?["bccHeader"], "")
        XCTAssertEqual(stored?["body"], "")
        XCTAssertEqual(stored?["attachmentsJSON"], ScheduledSend.encodeAttachments([]))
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
                        senderName: "").insert(db)
            XCTAssertFalse(try db.tableExists("encryptedDraft"))
            try self.scheduled(raw: self.encryptedRaw).insert(db)
            try self.scheduled(raw: nil).insert(db)
        }
        try AppDatabase.migrator.migrate(q)
        try q.read { db in
            XCTAssertTrue(try db.tableExists("encryptedDraft"))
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
        XCTAssertTrue(persist.contains("// Encrypt turned on while the attachments loaded: nothing goes to"))
        // The only Gmail and Outbox writers of the window are those two.
        for writer in ["store.persistDraft(", "store.saveDraft("] {
            XCTAssertEqual(compose.components(separatedBy: writer).count - 1, 1, writer)
        }
        let encrypted = try section(compose, from: "private func performEncryptedPersist(silent: Bool) async {",
                                    to: "private func retireEncryptedDraft() {")
        XCTAssertTrue(encrypted.contains("store.persistEncryptedDraft("))
        for writer in ["persistDraft(", "saveDraft(", "LocalDraft(", "createDraft", "updateDraft"] {
            XCTAssertFalse(encrypted.contains(writer), writer)
        }

        let store = try ForkIdentityTests.repoFile("Sources/DreaMail/App/MailStore+Compose.swift")
        let save = try section(store, from: "func persistEncryptedDraft(", to: "func editEncryptedDraft(")
        XCTAssertTrue(save.contains("guard PGPFeatures.isEnabled, !demoMode, cacheAcceptsWrites(silent: silent) else { return nil }"))
        XCTAssertTrue(save.contains("PGPLocalDrafts.save(row, in: db)"))
        for writer in ["saveDraft(", "persistDraft(", "LocalDraft(", "createDraft", "updateDraft", ".insert("] {
            XCTAssertFalse(save.contains(writer), writer)
        }
        // The Outbox upload reads the Outbox table only.
        let flush = try section(store, from: "func flushLocalDrafts() async {", to: "// MARK: - Encrypted drafts")
        XCTAssertFalse(flush.contains("EncryptedDraft"))
        XCTAssertFalse(flush.contains("encryptedDraft"))
        let lib = try ForkIdentityTests.repoFile("Sources/DreaMail/PGP/PGPLocalDrafts.swift")
        for gmail in ["GmailClient", "createDraft", "LocalDraft", "localDraft"] {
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
        XCTAssertTrue(encrypted.contains("if let server, saved.serverDraftGmailId == nil, liveDraft?.id == server.id {"))
        let store = try ForkIdentityTests.repoFile("Sources/DreaMail/App/MailStore+Compose.swift")
        let save = try section(store, from: "func persistEncryptedDraft(", to: "func editEncryptedDraft(")
        let written = try XCTUnwrap(save.range(of: "saved = try await PGPLocalDrafts.save("))
        let outbox = try XCTUnwrap(save.range(of: "if let outboxCopy { deleteLocalDraft(outboxCopy, silent: true) }"))
        XCTAssertLessThan(written.lowerBound, outbox.lowerBound)
        let failed = try XCTUnwrap(save.range(of: "return nil\n        }"))
        XCTAssertLessThan(failed.lowerBound, outbox.lowerBound, "a failed save returns before anything is deleted")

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
