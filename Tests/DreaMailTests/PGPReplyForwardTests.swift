import XCTest
import GRDB

/// Reply to and forward of an encrypted message (plan item 9, DEC-097,
/// analysis 5.1 and 6.6): the compose window starts with Encrypt on, the
/// quote and the forwarded files are the decrypted ones and never Gmail's
/// ciphertext, they never reach a Gmail draft or the Outbox, and turning
/// Encrypt off is a separate, confirmed step that removes them first.
@MainActor
final class PGPReplyForwardTests: XCTestCase {

    private static let report = Data("%PDF-1.4 the plan\n".utf8)

    /// The decrypted message: a text body and a PDF.
    private static var decrypted: Data {
        PGPCorpus.crlf("""
            Content-Type: multipart/mixed; boundary="outer"

            --outer
            Content-Type: text/plain; charset=utf-8

            The plan is attached.
            Second line.
            --outer
            Content-Type: application/pdf; name="plan.pdf"
            Content-Disposition: attachment; filename="plan.pdf"
            Content-Transfer-Encoding: base64

            \(report.base64EncodedString())
            --outer--
            """)
    }

    private let encryptedRows = [AttachmentRow(
        id: nil, messageId: "a@x.com:m1", gmailAttachmentId: "x", filename: "encrypted.asc",
        mimeType: "application/octet-stream", size: 1)]

    /// Gmail's copy: the body it holds is the ciphertext.
    private func message(encrypted: Bool? = true) -> Message {
        var message = Message(
            id: "a@x.com:m1", accountId: "a@x.com", gmailId: "m1", threadId: "a@x.com:t1",
            fromHeader: "Alice Example <alice@example.org>", toHeader: "a@x.com", ccHeader: "",
            subject: "Plan", date: Date(timeIntervalSince1970: 1_800_000_000),
            snippet: Message.encryptedSnippet, bodyText: "-----BEGIN PGP MESSAGE-----\nwcFMA\n",
            bodyHTML: "<pre>-----BEGIN PGP MESSAGE-----</pre>",
            messageIdHeader: "<m1@example.com>", referencesHeader: "", labelIds: "INBOX",
            isUnread: false, hasAttachment: true)
        message.isEncrypted = encrypted
        return message
    }

    private final class RawSource: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = 0
        let raw: Data
        init(_ raw: Data) { self.raw = raw }
        var requests: Int { lock.withLock { asked } }
        func fetch(_ id: String) async throws -> Data {
            lock.withLock { asked += 1 }
            return raw
        }
    }

    private struct Setup {
        let center: PGPCenter
        let engine: FakeOpenPGPEngine
        let database: DatabaseQueue
        let source: RawSource
    }

    private func makeSetup(enabled: Bool = true) throws -> Setup {
        let database = try DatabaseQueue()
        try AppDatabase.migrator.migrate(database)
        let engine = FakeOpenPGPEngine()
        engine.decryption = .success(PGPDecryptionResult(plaintext: Self.decrypted, signatures: []))
        let center = PGPCenter(database: database, enabled: enabled, secrets: MemorySecretKeys(),
                               defaults: UserDefaults(suiteName: "PGPReplyForwardTests-\(UUID().uuidString)")!,
                               makeEngine: { _ in engine },
                  forgetSendPermission: { _ in })
        return Setup(center: center, engine: engine, database: database,
                     source: RawSource(PGPCorpus.crlf(PGPCorpus.encrypted)))
    }

    private func decryptions(_ engine: FakeOpenPGPEngine) -> Int {
        engine.calls.filter { if case .decrypt = $0 { return true }; return false }.count
    }

    /// `text` with the editor's line ends.
    private func lines(_ text: String?) -> String? {
        text?.replacingOccurrences(of: "\r\n", with: "\n")
    }

    private func section(_ text: String, from start: String, to end: String) throws -> String {
        let from = try XCTUnwrap(text.range(of: start), start)
        let to = try XCTUnwrap(text.range(of: end, range: from.upperBound..<text.endIndex), end)
        return String(text[from.upperBound..<to.lowerBound])
    }

    // MARK: - The decrypted original

    /// The quote and the forwarded files come from the message decrypted
    /// now; the files are marked as taken from it, and nothing is stored.
    func testAnEncryptedOriginalGivesItsDecryptedTextAndFiles() async throws {
        let s = try makeSetup()
        let rowsBefore = try rowCounts(s.database)
        XCTAssertTrue(s.center.isEncryptedOriginal(message()))
        let quoted = await s.center.decryptedOriginal(message(), withAttachments: true, fetchRaw: s.source.fetch)
        let original = try XCTUnwrap(quoted)
        XCTAssertEqual(lines(original.text), "The plan is attached.\nSecond line.")
        XCTAssertEqual(original.attachments.map(\.filename), ["plan.pdf"])
        XCTAssertEqual(original.attachments.map(\.mimeType), ["application/pdf"])
        XCTAssertEqual(original.attachments.map(\.data), [Self.report])
        XCTAssertEqual(original.attachments.map(\.fromEncryptedOriginal), [true])
        XCTAssertEqual(original.omittedAttachments, 0)
        XCTAssertEqual(decryptions(s.engine), 1)
        XCTAssertEqual(try rowCounts(s.database), rowsBefore, "nothing written to the database or the index")
        XCTAssertEqual(s.center.readings, [:], "nothing kept in the center either")

        let textOnly = await s.center.decryptedOriginal(message(), withAttachments: false, fetchRaw: s.source.fetch)
        XCTAssertEqual(textOnly?.attachments.count, 0)
    }

    /// The text the reading pane holds is quoted at once; a message not
    /// shown, or gone with the lock, is decrypted again instead.
    func testTheQuoteTextTheReadingPaneHoldsIsUsedAtOnce() async throws {
        let s = try makeSetup()
        XCTAssertNil(s.center.cachedQuoteText(for: message()))
        await s.center.check(message(), attachments: encryptedRows, fetchRaw: s.source.fetch)
        XCTAssertEqual(lines(s.center.cachedQuoteText(for: message())), "The plan is attached.\nSecond line.")
        s.center.lockedOrAsleep()
        XCTAssertNil(s.center.cachedQuoteText(for: message()))
    }

    /// A message that does not decrypt now gives nothing: no ciphertext as
    /// a quote, no encrypted parts forwarded (`MailStore.loadAttachments`
    /// throws instead).
    func testAnOriginalThatDoesNotDecryptGivesNothing() async throws {
        let s = try makeSetup()
        s.engine.decryption = .failure(.passphraseRequired)
        let quoted = await s.center.decryptedOriginal(message(), withAttachments: true, fetchRaw: s.source.fetch)
        XCTAssertNil(quoted)
        await s.center.check(message(), attachments: encryptedRows, fetchRaw: s.source.fetch)
        XCTAssertNil(s.center.cachedQuoteText(for: message()), "a notice is not a quote")
        XCTAssertEqual(PGPReplyQuoteError.notDecrypted.errorDescription,
                       "the encrypted message couldn’t be decrypted")
    }

    /// Only a message encrypted whole, by structure: anything else is
    /// quoted and forwarded as before.
    func testOnlyAnEncryptedMessageIsTreatedSo() async throws {
        let s = try makeSetup()
        for flag in [false, nil] as [Bool?] {
            XCTAssertFalse(s.center.isEncryptedOriginal(message(encrypted: flag)))
            let quoted = await s.center.decryptedOriginal(message(encrypted: flag), withAttachments: true,
                                                          fetchRaw: s.source.fetch)
            XCTAssertNil(quoted)
        }
        XCTAssertEqual(s.source.requests, 0)
        XCTAssertEqual(s.engine.calls, [])
    }

    /// The quotes are built from the decrypted text, never from Gmail's copy
    /// (text or HTML), in the shape the compose window always used.
    func testTheQuoteIsBuiltFromTheDecryptedTextOnly() {
        // As decrypted: MIME text keeps CRLF; the quote has the editor's line ends.
        let copy = PGPReplyQuote.quotable(message(), text: "The plan is attached.\r\nSecond line.")
        XCTAssertEqual(copy.bodyText, "The plan is attached.\nSecond line.")
        XCTAssertNil(copy.bodyHTML)
        XCTAssertEqual(copy.id, message().id)
        let reply = ReplyComposer.plainQuote(of: copy)
        XCTAssertTrue(reply.hasSuffix("wrote:\n> The plan is attached.\n> Second line."), reply)
        let forward = ForwardComposer.forwardBlock(parts: [ForwardComposer.Part(message: copy)])
        XCTAssertTrue(forward.hasPrefix(ForwardComposer.marker))
        XCTAssertTrue(forward.hasSuffix("\n\nThe plan is attached.\nSecond line."), forward)
        for quote in [reply, forward] {
            XCTAssertFalse(quote.contains("BEGIN PGP"), quote)
            XCTAssertFalse(quote.contains("<pre>"), quote)
        }
    }

    // MARK: - Switched off

    /// With the switch off nothing changes: no message counts as an
    /// encrypted original, nothing is fetched or decrypted, and a file is
    /// encoded exactly as before.
    func testSwitchedOffNothingChanges() async throws {
        let s = try makeSetup(enabled: false)
        XCTAssertFalse(s.center.isEncryptedOriginal(message()))
        let quoted = await s.center.decryptedOriginal(message(), withAttachments: true, fetchRaw: s.source.fetch)
        XCTAssertNil(quoted)
        XCTAssertNil(s.center.cachedQuoteText(for: message()))
        XCTAssertEqual(s.source.requests, 0)
        XCTAssertEqual(s.engine.calls, [])

        let plain = MIMEBuilder.Attachment(filename: "a.pdf", mimeType: "application/pdf", data: Data("x".utf8))
        let json = try XCTUnwrap(String(data: try JSONEncoder().encode(plain), encoding: .utf8))
        XCTAssertFalse(json.contains("fromEncryptedOriginal"), json)
        // A row saved before the mark existed reads as an ordinary file.
        let old = Data(#"{"filename":"a.pdf","mimeType":"application/pdf","data":"eA=="}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(MIMEBuilder.Attachment.self, from: old).fromEncryptedOriginal)
        // The mark survives a draft saved on this Mac and an undone send.
        let marked = MIMEBuilder.Attachment(filename: "a.pdf", mimeType: "application/pdf",
                                            data: Data("x".utf8), fromEncryptedOriginal: true)
        let back = try JSONDecoder().decode([MIMEBuilder.Attachment].self,
                                            from: ScheduledSend.encodeAttachments([marked]))
        XCTAssertEqual(back.map(\.fromEncryptedOriginal), [true])
    }

    func testTheAppReachesItOnlyThroughTheCenter() throws {
        let store = try ForkIdentityTests.repoFile("Sources/DreaMail/App/MailStore.swift")
        let load = try section(store, from: "func loadAttachments(for message: Message) async throws -> [MIMEBuilder.Attachment] {",
                               to: "var out: [MIMEBuilder.Attachment] = []")
        XCTAssertTrue(load.contains("if openPGP.isEncryptedOriginal(message) {"))
        XCTAssertTrue(load.contains("throw PGPReplyQuoteError.notDecrypted"))
        XCTAssertTrue(load.contains("return decrypted.attachments"))
    }

    /// A message synced before its structure was recorded (v72), or with
    /// the switch off, counts as encrypted once the reading pane checked it.
    func testAnOlderMessageTheReadingPaneDecryptedCountsAsEncrypted() async throws {
        let s = try makeSetup()
        XCTAssertFalse(s.center.isEncryptedOriginal(message(encrypted: nil)))
        await s.center.check(message(encrypted: nil), attachments: encryptedRows, fetchRaw: s.source.fetch)
        XCTAssertTrue(s.center.isEncryptedOriginal(message(encrypted: nil)))
        XCTAssertNotNil(s.center.cachedQuoteText(for: message(encrypted: nil)))
        // Encrypted but not decrypted: still encrypted, never a cleartext reply.
        let t = try makeSetup()
        t.engine.decryption = .failure(.noSecretKey)
        await t.center.check(message(encrypted: nil), attachments: encryptedRows, fetchRaw: t.source.fetch)
        XCTAssertTrue(t.center.isEncryptedOriginal(message(encrypted: nil)))
    }

    // MARK: - Building and removing the quote

    private func other(_ id: String, from: String = "Bob Example <bob@example.net>", body: String) -> Message {
        var plain = message(encrypted: false)
        plain.id = "a@x.com:\(id)"
        plain.gmailId = id
        plain.fromHeader = from
        plain.bodyText = body
        plain.bodyHTML = nil
        return plain
    }

    private let isEncrypted: (Message) -> Bool = { $0.isEncrypted == true }

    func testAReplyQuotesTheDecryptedTextOrNothing() {
        let quote = PGPReplyQuote.quote(of: [message()], texts: [message().id: "Secret plan"],
                                        forward: false, isEncrypted: isEncrypted)
        XCTAssertTrue(quote.hasSuffix("wrote:\n> Secret plan"), quote)
        XCTAssertEqual(PGPReplyQuote.quote(of: [message()], texts: [:], forward: false, isEncrypted: isEncrypted), "",
                       "not decrypted: no quote, never the ciphertext")
        // A plain message is quoted exactly as before.
        let plain = other("m2", body: "Hello")
        XCTAssertEqual(PGPReplyQuote.quote(of: [plain], texts: [:], forward: false, isEncrypted: isEncrypted),
                       ReplyComposer.plainQuote(of: plain))
    }

    /// Forward all of a conversation with a plain turn and an encrypted one
    /// that didn't decrypt: the plain turn as before, the encrypted one with
    /// its header block only.
    func testForwardAllOfAMixedConversation() {
        let plain = other("m0", body: "Plain turn")
        let quote = PGPReplyQuote.quote(of: [plain, message()], texts: [:], forward: true, isEncrypted: isEncrypted)
        XCTAssertEqual(quote, ForwardComposer.forwardBlock(parts: [
            ForwardComposer.Part(message: plain),
            ForwardComposer.Part(message: PGPReplyQuote.quotable(message(), text: "")),
        ]))
        XCTAssertTrue(quote.contains("Plain turn"))
        XCTAssertFalse(quote.contains("BEGIN PGP"))
        let decrypted = PGPReplyQuote.quote(of: [plain, message()], texts: [message().id: "Secret plan"],
                                            forward: true, isEncrypted: isEncrypted)
        XCTAssertTrue(decrypted.hasSuffix("\n\nSecret plan"), decrypted)
    }

    func testTheCollapsedQuoteIsRemovedAndTheTextKept() {
        let quote = PGPReplyQuote.quote(of: [message()], texts: [message().id: "Secret plan"],
                                        forward: false, isEncrypted: isEncrypted)
        XCTAssertEqual(PGPReplyQuote.removing(quote, body: "Thanks, see below", quotedTail: quote),
                       .kept(body: "Thanks, see below", quotedTail: ""))
        // Nothing decrypted: the text stays as it is.
        XCTAssertEqual(PGPReplyQuote.removing(nil, body: "Hi", quotedTail: "\nOn x wrote:\n> y"),
                       .kept(body: "Hi", quotedTail: "\nOn x wrote:\n> y"))
    }

    /// Expanded and untouched, the exact quote goes; what the user wrote
    /// above and below it stays.
    func testTheExpandedQuoteIsRemovedOnlyAsItWasPutIn() {
        let quote = PGPReplyQuote.quote(of: [message()], texts: [message().id: Self.secret],
                                        forward: false, isEncrypted: isEncrypted)
        let expanded = "Thanks" + "\n\n" + quote
        XCTAssertEqual(PGPReplyQuote.removing(quote, body: expanded, quotedTail: ""),
                       .kept(body: "Thanks", quotedTail: ""))
        XCTAssertEqual(PGPReplyQuote.removing(quote, body: expanded + "\n\nAnd a note below", quotedTail: ""),
                       .kept(body: "Thanks\n\nAnd a note below", quotedTail: ""))
        // Text added after its last line: the decrypted text still goes
        // whole, what was added stays.
        XCTAssertEqual(PGPReplyQuote.removing(quote, body: expanded + ", and my comment", quotedTail: ""),
                       .kept(body: "Thanks\n\n, and my comment", quotedTail: ""))
        // Edited inside: refused, nothing removed, Encrypt stays on.
        let edited = expanded.replacingOccurrences(of: "> The secret plan", with: "> The secret plan (my note)")
        XCTAssertEqual(PGPReplyQuote.removing(quote, body: edited, quotedTail: ""), .refused)
        // The attribution line changed: refused too, no guess at a boundary.
        let noAttribution = expanded.replacingOccurrences(of: " wrote:", with: " said:")
        XCTAssertEqual(PGPReplyQuote.removing(quote, body: noAttribution, quotedTail: ""), .refused)
        // Collapsed again after an edit: refused the same way.
        XCTAssertEqual(PGPReplyQuote.removing(quote, body: "Thanks",
                                              quotedTail: String(edited.dropFirst("Thanks\n\n".count))), .refused)
        // Deleted by the user: nothing decrypted is left, so it may go off.
        XCTAssertEqual(PGPReplyQuote.removing(quote, body: "Thanks", quotedTail: ""),
                       .kept(body: "Thanks", quotedTail: ""))
    }

    private static let secret = "The secret plan is attached\nMeet at the north gate"

    /// Decrypted text that is no longer the exact quote still counts: the
    /// lines reflowed, every line changed a little, a sentence copied out of
    /// the quote (the exact quote itself then goes, the copy keeps it on).
    func testDecryptedTextLeftInAnyFormRefusesTheRemoval() {
        let quote = PGPReplyQuote.quote(of: [message()], texts: [message().id: Self.secret],
                                        forward: false, isEncrypted: isEncrypted)
        let reflowed = "Thanks\n\n> The secret plan is attached Meet at\n> the north gate"
        XCTAssertEqual(PGPReplyQuote.removing(quote, body: reflowed, quotedTail: ""), .refused)
        let everyLine = "Thanks\n\n> The secret plan is attachex\n> Meet at the north gatx"
        XCTAssertEqual(PGPReplyQuote.removing(quote, body: everyLine, quotedTail: ""), .refused)
        let copied = "Thanks, so meet at the NORTH gate then"
        XCTAssertEqual(PGPReplyQuote.removing(quote, body: copied, quotedTail: quote), .refused)
        XCTAssertEqual(PGPReplyQuote.removing(quote, body: copied + "\n\n" + quote, quotedTail: ""), .refused)
        // The attribution alone is not decrypted text.
        XCTAssertFalse(PGPReplyQuote.keepsDecryptedText(of: quote, in: ReplyComposer.attribution(for: message())))
        XCTAssertTrue(PGPReplyQuote.keepsDecryptedText(of: quote, in: "the secret plan"))
        XCTAssertFalse(PGPReplyQuote.keepsDecryptedText(of: quote, in: "the secret"))
    }

    /// A sender name with a line separator (which `ComposeQuote.quoteStart`
    /// would miss) changes nothing: the exact text is found.
    func testASenderNameWithALineSeparatorIsRemovedToo() {
        var original = message()
        original.fromHeader = "Alice\u{2028}Example <alice@example.org>"
        let quote = PGPReplyQuote.quote(of: [original], texts: [original.id: "Secret plan"],
                                        forward: false, isEncrypted: isEncrypted)
        XCTAssertNil(ComposeQuote.quoteStart(in: "Thanks\n\n" + quote))
        XCTAssertEqual(PGPReplyQuote.removing(quote, body: "Thanks\n\n" + quote, quotedTail: ""),
                       .kept(body: "Thanks", quotedTail: ""))
        XCTAssertEqual(PGPReplyQuote.removing(quote, body: "Thanks", quotedTail: quote),
                       .kept(body: "Thanks", quotedTail: ""))
    }

    /// The decrypted quote is kept with a draft saved on this Mac (v76), so
    /// a draft whose original is gone still knows what to remove.
    func testAnEncryptedDraftKeepsItsDecryptedQuote() async throws {
        let database = try DatabaseQueue()
        try AppDatabase.migrator.migrate(database)
        try await database.write { db in
            try Account(id: "a@x.com", displayName: "A", historyId: nil, lastSyncAt: nil, senderName: "").insert(db)
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let draft = EncryptedDraft(
            id: nil, accountId: "a@x.com", fromEmail: "", toHeader: "bob@example.net", ccHeader: "",
            bccHeader: "", subject: "Re: Plan", body: "Thanks", replyToMessageId: nil, forward: false,
            forwardAll: false, attachmentsJSON: ScheduledSend.encodeAttachments([]), signatureStyle: nil,
            signed: true, createdAt: now, updatedAt: now, decryptedQuote: "\nOn x wrote:\n> Secret plan")
        let saved = try await PGPLocalDrafts.save(draft, retiring: nil, in: database)
        let id = try XCTUnwrap(saved.draft.id)
        let back = try await database.read { db in try EncryptedDraft.fetchOne(db, key: id) }
        XCTAssertEqual(back?.decryptedQuote, "\nOn x wrote:\n> Secret plan")
        let columns = try await database.read { db in try db.columns(in: EncryptedDraft.databaseTableName).map(\.name) }
        XCTAssertTrue(columns.contains("decryptedQuote"))
    }

    /// A draft saved before v76 reads back with no decrypted quote.
    func testADraftSavedBeforeV76ReadsBack() async throws {
        let database = try DatabaseQueue()
        try AppDatabase.migrator.migrate(database, upTo: "v75")
        try await database.write { db in
            try Account(id: "a@x.com", displayName: "A", historyId: nil, lastSyncAt: nil, senderName: "").insertIntoEarlierSchema(db)
            try db.execute(sql: """
                INSERT INTO encryptedDraft (accountId, fromEmail, toHeader, ccHeader, bccHeader, subject, body,
                    replyToMessageId, forward, forwardAll, attachmentsJSON, signatureStyle, signed, createdAt, updatedAt)
                VALUES ('a@x.com', '', 'bob@example.net', '', '', 'Re: Plan', 'Thanks', NULL, 0, 0, ?, NULL, 1,
                    '2027-01-01 00:00:00.000', '2027-01-01 00:00:00.000')
                """, arguments: [ScheduledSend.encodeAttachments([])])
        }
        try AppDatabase.migrator.migrate(database)
        let drafts = try await database.read { db in try EncryptedDraft.fetchAll(db) }
        XCTAssertEqual(drafts.map(\.body), ["Thanks"])
        XCTAssertEqual(drafts.map(\.decryptedQuote), [nil])
    }

    // MARK: - The compose window

    /// A reply to or forward of an encrypted message opens with Encrypt on
    /// (and Sign once the key is known), set before anything can be saved
    /// or asked of the AI, and quoted from the decrypted text.
    func testAReplyOrForwardOfAnEncryptedMessageOpensWithEncryptOn() throws {
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        let appear = try section(compose, from: ".onAppear {", to: "installSlashKeyMonitor()")
        let known = try XCTUnwrap(appear.range(of:
            "encryptedOriginal = quoteSources.contains { store.openPGP.isEncryptedOriginal($0) }"))
        let restored = try XCTUnwrap(appear.range(of:
            "decryptedQuote = request.encryptedDraft?.decryptedQuote ?? request.restore?.decryptedQuote"))
        let prefill = try XCTUnwrap(appear.range(of: "prefill()"))
        XCTAssertLessThan(known.lowerBound, prefill.lowerBound)
        XCTAssertLessThan(restored.lowerBound, prefill.lowerBound)

        let body = try section(compose, from: "private func prefill() {", to: "private var quoteSources: [Message] {")
        let on = try XCTUnwrap(body.range(of: "if encryptedOriginal {\n            encryptOn = true\n            signFollowsInheritedEncrypt = true\n        }"))
        let forward = try XCTUnwrap(body.range(of: "prefillForward(from: quoteSources)"))
        let reply = try XCTUnwrap(body.range(of: "prefillQuote(from: [original])"))
        XCTAssertLessThan(on.lowerBound, forward.lowerBound)
        XCTAssertLessThan(on.lowerBound, reply.lowerBound)
        // No quote is built from the original any other way.
        XCTAssertFalse(body.contains("ReplyComposer.plainQuote("))
        XCTAssertFalse(body.contains("ForwardComposer.forwardBlock("))
        XCTAssertTrue(compose.contains("if signKey != nil && encryptOn { signOn = true }"))
        let setter = try section(compose, from: "private func setPrefilledQuote(from sources: [Message], texts: [String: String]) {",
                                 to: "// MARK: - Signature")
        XCTAssertTrue(setter.contains("let quote = PGPReplyQuote.quote(of: sources, texts: texts, forward: request.forward,"))
        XCTAssertTrue(setter.contains("if sources.contains(where: { center.isEncryptedOriginal($0) }) { decryptedQuote = quote }"))

        // Send waits for a quote still being decrypted.
        let cannot = try section(compose, from: "private var cannotSend: Bool {", to: "private var fixedMailboxAccountId: String? {")
        XCTAssertTrue(cannot.contains("|| decryptingQuote"))
        // A quote decrypted late goes in only while Encrypt is still on.
        for (start, end) in [("private func prefillQuote(from sources: [Message]) {", "private func prefillForward(from sources: [Message]) {"),
                             ("private func prefillForward(from sources: [Message]) {", "private func setPrefilledQuote(from sources: [Message], texts: [String: String]) {")] {
            let quote = try section(compose, from: start, to: end)
            let late = try XCTUnwrap(quote.range(of: "guard encryptsOutgoing, !didFinish else { return }")
                                     ?? quote.range(of: "let keepsDecrypted = encryptsOutgoing && !didFinish"), start)
            let inserted = try XCTUnwrap(quote.range(of: "setPrefilledQuote(from: sources, texts: found)"), start)
            XCTAssertLessThan(late.lowerBound, inserted.lowerBound, start)
        }
        // One decryption per encrypted message for a forward: text and files.
        let forwardBody = try section(compose, from: "private func prefillForward(from sources: [Message]) {",
                                      to: "private func setPrefilledQuote(from sources: [Message], texts: [String: String]) {")
        XCTAssertEqual(forwardBody.components(separatedBy: "center.decryptedOriginal(").count - 1, 1)
        XCTAssertTrue(forwardBody.contains("message, withAttachments: true, fetchRaw:"))
        XCTAssertTrue(forwardBody.contains("error = PGPReplyQuote.attachmentsOmitted(omitted)"))
        XCTAssertTrue(forwardBody.contains("error = PGPReplyQuote.forwardLeftOut"))
    }

    /// The decrypted quote and files never reach a Gmail draft or the
    /// Outbox: Encrypt is on while they are in the window (the local path,
    /// `PGPLocalDraftsTests`), and files still loading or arriving after
    /// Encrypt went off are left out of every save to Gmail.
    func testDecryptedContentNeverReachesAGmailDraftOrTheOutbox() throws {
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        let loading = try section(compose, from: "private var attachmentSourcesStillLoading: [Message] {",
                                  to: "private func withLoadedAttachments(")
        XCTAssertTrue(loading.contains("return quoteSources.filter { encryptsOutgoing || !store.openPGP.isEncryptedOriginal($0) }"))
        let forward = try section(compose, from: "private func prefillForward(from sources: [Message]) {",
                                  to: "private func setPrefilledQuote(from sources: [Message], texts: [String: String]) {")
        XCTAssertTrue(forward.contains("let kept = keepsDecrypted ? collected : collected.filter { $0.fromEncryptedOriginal != true }"))
        XCTAssertTrue(forward.contains("restoredAttachments.append(contentsOf: kept)"))
        XCTAssertFalse(forward.contains("restoredAttachments.append(contentsOf: collected)"))
        // A reopened Gmail draft encrypted by another client: its decrypted
        // files come in only while Encrypt is on.
        let draftFiles = try section(compose, from: "private func prefillAttachments(of messages: [Message]) {",
                                     to: "private func prefillAttachments(of message: Message) {")
        XCTAssertTrue(draftFiles.contains("let kept = encryptsOutgoing ? collected : collected.filter { $0.fromEncryptedOriginal != true }"))
        XCTAssertTrue(draftFiles.contains("restoredAttachments.append(contentsOf: kept)"))
        XCTAssertFalse(draftFiles.contains("restoredAttachments.append(contentsOf: collected)"))
        // Kept with the draft on this Mac and with an undone send.
        let persist = try section(compose, from: "private func performEncryptedPersist(silent: Bool) async {",
                                  to: "private func retireEncryptedDraft() {")
        XCTAssertTrue(persist.contains("row.decryptedQuote = decryptedQuote"))
        XCTAssertTrue(compose.contains("signatureStyle: outgoingSignatureStyle,\n                decryptedQuote: decryptedQuote)"))

        // The HTML part of an outgoing message never rebuilds Gmail's copy
        // of an encrypted message (analysis 5.1).
        let store = try ForkIdentityTests.repoFile("Sources/DreaMail/App/MailStore+Compose.swift")
        let html = try section(store, from: "private func htmlAlternative(body: String, forwardOf original: Message?,",
                               to: "func saveDraft(from accountId: String")
        XCTAssertTrue(html.contains(".filter { !openPGP.isEncryptedOriginal($0) }"))
        let guardAt = try XCTUnwrap(html.range(of: "if quoted.contains(where: { openPGP.isEncryptedOriginal($0) }) {\n            return OutgoingHTML.build(body: body, forwardOf: nil, replyTo: nil, draft: draft, threadMessages: [],"))
        let upgrade = try XCTUnwrap(html.range(of: "return OutgoingHTML.build(body: body, forwardOf: original, replyTo: replyParent,"))
        XCTAssertLessThan(guardAt.lowerBound, upgrade.lowerBound)
    }

    /// Turning Encrypt off is asked first, also for a draft or undone send
    /// whose original is gone; the confirmation removes exactly the
    /// decrypted quote and files, then turns it off, before any save to
    /// Gmail can start. A changed quote is refused. Cancel changes nothing.
    func testTurningEncryptOffRequiresTheExplicitStep() throws {
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        let holds = try section(compose, from: "private var holdsDecryptedContent: Bool {", to: "\n    }\n")
        XCTAssertTrue(holds.contains("decryptedQuote != nil || restoredAttachments.contains { $0.fromEncryptedOriginal == true }"))
        let request = try section(compose, from: "private func requestEncryptToggle() {",
                                  to: "private func turnOffEncryptionConfirmed() {")
        XCTAssertTrue(request.contains("guard encryptOn && (encryptedOriginal || holdsDecryptedContent) else {\n            pgpToggledByHand = true\n            return toggleEncrypt()\n        }"))
        XCTAssertTrue(request.contains("if decryptedQuoteRemoval == .refused {\n            error = PGPReplyQuote.cannotRemove\n        } else {\n            confirmingEncryptOff = true\n        }"))
        let button = try section(compose, from: "private var encryptButton: some View {", to: "private var holdsDecryptedContent: Bool {")
        XCTAssertTrue(button.contains("Button {\n            requestEncryptToggle()\n        } label: {"))
        XCTAssertTrue(button.contains(".keyboardShortcut(\"e\", modifiers: [.command, .option])"))
        XCTAssertTrue(button.contains("Button(holdsDecryptedContent ? PGPReplyQuote.encryptOffConfirm : PGPReplyQuote.encryptOffPlainConfirm,\n                   role: .destructive) { turnOffEncryptionConfirmed() }"))
        XCTAssertTrue(button.contains("Text(holdsDecryptedContent ? PGPReplyQuote.encryptOffMessage : PGPReplyQuote.encryptOffNothingToRemove)"))
        XCTAssertTrue(button.contains("Button(\"Cancel\", role: .cancel) { }"))
        XCTAssertTrue(compose.contains("if encryptOn && (encryptedOriginal || holdsDecryptedContent) {\n                        encryptOffAfterPopover = true\n                        showingEncryptionPopover = false"))
        // toggleEncrypt is reached only from these places: the asking path,
        // the confirmation, the popover when nothing is asked, and the
        // OpenPGP default (DEC-106), which only turns Encrypt on.
        XCTAssertEqual(compose.components(separatedBy: "toggleEncrypt()").count - 1, 5,
                       "the definition, requestEncryptToggle, turnOffEncryptionConfirmed, the popover, the default")
        XCTAssertTrue(compose.contains("if start.encrypt && !encryptOn { toggleEncrypt() }"))

        let confirmed = try section(compose, from: "private func turnOffEncryptionConfirmed() {",
                                    to: "private func removeDecryptedContent(body: String, quotedTail tail: String) {")
        let refused = try XCTUnwrap(confirmed.range(of: "guard case .kept(let text, let tail) = decryptedQuoteRemoval else {"))
        let cancel = try XCTUnwrap(confirmed.range(of: "autosaveTask?.cancel()"))
        let remove = try XCTUnwrap(confirmed.range(of: "removeDecryptedContent(body: text, quotedTail: tail)"))
        let off = try XCTUnwrap(confirmed.range(of: "toggleEncrypt()"))
        XCTAssertLessThan(refused.lowerBound, cancel.lowerBound)
        XCTAssertLessThan(cancel.lowerBound, remove.lowerBound)
        XCTAssertLessThan(remove.lowerBound, off.lowerBound)
        XCTAssertFalse(confirmed.contains("await "), "nothing can run between the removal and Encrypt off")

        let removal = try section(compose, from: "private func removeDecryptedContent(body: String, quotedTail tail: String) {",
                                  to: "/// The padlock on the recipients row")
        for line in ["quotedTail = tail", "decryptedQuote = nil", "formatTarget.forgetUndo?()",
                     "restoredAttachments.removeAll { $0.fromEncryptedOriginal == true }"] {
            XCTAssertTrue(removal.contains(line), line)
        }
        XCTAssertFalse(removal.contains("await "))
        XCTAssertFalse(removal.contains("quoteStartInBody"), "no guess at where the quote starts")
        let editor = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeBodyEditor.swift")
        XCTAssertTrue(editor.contains("self?.textView?.undoManager?.removeAllActions()"))

        // The question says what goes.
        XCTAssertEqual(PGPReplyQuote.encryptOffTitle(forward: false), "Send your reply unencrypted?")
        XCTAssertEqual(PGPReplyQuote.encryptOffTitle(forward: true), "Forward this message unencrypted?")
        XCTAssertTrue(PGPReplyQuote.encryptOffMessage.contains("attachments taken from the encrypted message will be removed"))
        XCTAssertTrue(PGPReplyQuote.encryptOffMessage.contains("the whole quoted conversation"))
        XCTAssertFalse(PGPReplyQuote.encryptOffNothingToRemove.contains("removed"))
    }

    private func rowCounts(_ database: DatabaseQueue) throws -> [String: Int] {
        try database.read { db in
            let tables = try String.fetchAll(db, sql: """
                SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
                """)
            var counts: [String: Int] = [:]
            for table in tables {
                counts[table] = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \"\(table)\"") ?? 0
            }
            return counts
        }
    }
}
