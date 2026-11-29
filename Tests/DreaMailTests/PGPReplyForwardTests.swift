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
                               makeEngine: { _ in engine })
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

    // MARK: - The compose window

    /// A reply to or forward of an encrypted message opens with Encrypt on
    /// (and Sign once the key is known), set before anything can be saved
    /// or asked of the AI, and quoted from the decrypted text.
    func testAReplyOrForwardOfAnEncryptedMessageOpensWithEncryptOn() throws {
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        let appear = try section(compose, from: ".onAppear {", to: "installSlashKeyMonitor()")
        let known = try XCTUnwrap(appear.range(of:
            "encryptedOriginal = quoteSources.contains { store.openPGP.isEncryptedOriginal($0) }"))
        let prefill = try XCTUnwrap(appear.range(of: "prefill()"))
        XCTAssertLessThan(known.lowerBound, prefill.lowerBound)

        let body = try section(compose, from: "private func prefill() {", to: "private var quoteSources: [Message] {")
        let on = try XCTUnwrap(body.range(of: "if encryptedOriginal {\n            encryptOn = true\n            signFollowsInheritedEncrypt = true\n        }"))
        // Both the forward and the reply quotes are built after Encrypt is on.
        let forward = try XCTUnwrap(body.range(of: "prefillQuote(from: attachmentSources)"))
        let reply = try XCTUnwrap(body.range(of: "prefillQuote(from: [original])"))
        XCTAssertLessThan(on.lowerBound, forward.lowerBound)
        XCTAssertLessThan(on.lowerBound, reply.lowerBound)
        // No quote is built from the original any other way.
        XCTAssertFalse(body.contains("ReplyComposer.plainQuote("))
        XCTAssertFalse(body.contains("ForwardComposer.forwardBlock("))
        XCTAssertTrue(compose.contains("if signKey != nil && encryptOn { signOn = true }"))

        // Send waits for a quote still being decrypted.
        let cannot = try section(compose, from: "private var cannotSend: Bool {", to: "private var fixedMailboxAccountId: String? {")
        XCTAssertTrue(cannot.contains("|| decryptingQuote"))
        // The quote decrypted late goes in only while Encrypt is still on.
        let quote = try section(compose, from: "private func prefillQuote(from sources: [Message]) {",
                                to: "private func quote(of sources: [Message], texts: [String: String]) -> String {")
        let late = try XCTUnwrap(quote.range(of: "guard encryptsOutgoing, !didFinish else { return }"))
        let inserted = try XCTUnwrap(quote.range(of: "setPrefilledQuote(quote(of: sources, texts: found))"))
        XCTAssertLessThan(late.lowerBound, inserted.lowerBound)
        let built = try section(compose, from: "private func quote(of sources: [Message], texts: [String: String]) -> String {",
                                to: "private func setPrefilledQuote(_ quote: String) {")
        XCTAssertTrue(built.contains("guard store.openPGP.isEncryptedOriginal(message) else { return message }"))
        XCTAssertTrue(built.contains("PGPReplyQuote.quotable(message, text: $0)"))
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
        let prefill = try section(compose, from: "private func prefillAttachments(of messages: [Message]) {",
                                  to: "private func prefillAttachments(of message: Message) {")
        XCTAssertTrue(prefill.contains("let kept = encryptsOutgoing ? collected : collected.filter { $0.fromEncryptedOriginal != true }"))
        XCTAssertTrue(prefill.contains("restoredAttachments.append(contentsOf: kept)"))
        XCTAssertFalse(prefill.contains("restoredAttachments.append(contentsOf: collected)"))

        // The HTML part of an outgoing message never rebuilds Gmail's copy
        // of an encrypted original (analysis 5.1).
        let store = try ForkIdentityTests.repoFile("Sources/DreaMail/App/MailStore+Compose.swift")
        let html = try section(store, from: "private func htmlAlternative(body: String, forwardOf original: Message?,",
                               to: "func saveDraft(from accountId: String")
        let guardAt = try XCTUnwrap(html.range(of: "if quoted.contains(where: { openPGP.isEncryptedOriginal($0) }) {\n            return OutgoingHTML.build(body: body, forwardOf: nil, replyTo: nil, draft: draft, threadMessages: [],"))
        let upgrade = try XCTUnwrap(html.range(of: "return OutgoingHTML.build(body: body, forwardOf: original, replyTo: replyParent,"))
        XCTAssertLessThan(guardAt.lowerBound, upgrade.lowerBound)
        let built = OutgoingHTML.base(body: "Thanks\n\n" + ReplyComposer.plainQuote(of: PGPReplyQuote.quotable(message(), text: "secret")),
                                      forwardOf: nil, replyTo: nil, draft: nil, threadMessages: [])
        XCTAssertFalse(built?.contains("BEGIN PGP") ?? false)
    }

    /// Turning Encrypt off is asked first; the confirmation removes the
    /// decrypted quote and files, then turns it off, before any save to
    /// Gmail can start. Cancel changes nothing.
    func testTurningEncryptOffRequiresTheExplicitStep() throws {
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        // Button, shortcut and popover all ask through one place.
        let request = try section(compose, from: "private func requestEncryptToggle() {",
                                  to: "private func turnOffEncryptionConfirmed() {")
        XCTAssertTrue(request.contains("if encryptOn && encryptedOriginal {\n            confirmingEncryptOff = true\n        } else {\n            toggleEncrypt()\n        }"))
        let button = try section(compose, from: "private var encryptButton: some View {", to: "private func requestEncryptToggle() {")
        XCTAssertTrue(button.contains("Button {\n            requestEncryptToggle()\n        } label: {"))
        XCTAssertTrue(button.contains(".keyboardShortcut(\"e\", modifiers: [.command, .option])"))
        XCTAssertTrue(button.contains("Button(PGPReplyQuote.encryptOffConfirm, role: .destructive) { turnOffEncryptionConfirmed() }"))
        XCTAssertTrue(button.contains("Button(\"Cancel\", role: .cancel) { }"))
        XCTAssertTrue(compose.contains("if encryptOn && encryptedOriginal {\n                        encryptOffAfterPopover = true\n                        showingEncryptionPopover = false"))
        // toggleEncrypt is reached only from these places: the asking path,
        // the confirmation, and the popover when nothing is to be asked.
        XCTAssertEqual(compose.components(separatedBy: "toggleEncrypt()").count - 1, 4,
                       "the definition, requestEncryptToggle, turnOffEncryptionConfirmed, the popover")

        let confirmed = try section(compose, from: "private func turnOffEncryptionConfirmed() {",
                                    to: "private func removeDecryptedContent() {")
        let cancel = try XCTUnwrap(confirmed.range(of: "autosaveTask?.cancel()"))
        let remove = try XCTUnwrap(confirmed.range(of: "removeDecryptedContent()"))
        let off = try XCTUnwrap(confirmed.range(of: "toggleEncrypt()"))
        XCTAssertLessThan(cancel.lowerBound, remove.lowerBound)
        XCTAssertLessThan(remove.lowerBound, off.lowerBound)
        XCTAssertFalse(confirmed.contains("await "), "nothing can run between the removal and Encrypt off")

        let removal = try section(compose, from: "private func removeDecryptedContent() {",
                                  to: "private var quoteRemovalTakesUserText: Bool {")
        XCTAssertTrue(removal.contains("quotedTail = \"\""))
        XCTAssertTrue(removal.contains("if let start = quoteStartInBody {"))
        XCTAssertTrue(removal.contains("restoredAttachments.removeAll { $0.fromEncryptedOriginal == true }"))
        XCTAssertFalse(removal.contains("await "))

        // The question says what goes, and when the user's own text goes too.
        XCTAssertEqual(PGPReplyQuote.encryptOffTitle(forward: false), "Send your reply unencrypted?")
        XCTAssertEqual(PGPReplyQuote.encryptOffTitle(forward: true), "Forward this message unencrypted?")
        let plain = PGPReplyQuote.encryptOffMessage(removesWhatYouWrote: false)
        let edited = PGPReplyQuote.encryptOffMessage(removesWhatYouWrote: true)
        for text in [plain, edited] {
            XCTAssertTrue(text.contains("decrypted quoted text and attachments will be removed"), text)
        }
        XCTAssertFalse(plain.contains("what you wrote"))
        XCTAssertTrue(edited.contains("including what you wrote inside or below the quoted text"))
        XCTAssertTrue(compose.contains("Text(PGPReplyQuote.encryptOffMessage(removesWhatYouWrote: quoteRemovalTakesUserText))"))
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
