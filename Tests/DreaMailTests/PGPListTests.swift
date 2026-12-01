import GRDB
import XCTest

/// The message list's padlock and snippet (OpenPGP, plan item 10): decided
/// from the MIME structure alone; and the seal of a signed message, only
/// from a verified reading (`PGPCenter.listSeals`), never the structure.
final class PGPListTests: XCTestCase {
    private func gmail(snippet: String, payload: String) throws -> GMessage {
        try JSONDecoder().decode(GMessage.self, from: Data("""
            {"id": "m1", "threadId": "t1", "snippet": \(Self.json(snippet)), "payload": \(payload)}
            """.utf8))
    }

    private static func json(_ text: String) -> String {
        String(decoding: (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8), as: UTF8.self)
    }

    private func ct(_ type: String, _ proto: String) -> String {
        "multipart/\(type); protocol=\\\"\(proto)\\\"; boundary=\\\"b\\\""
    }

    private var encrypted: String {
        """
        {"mimeType": "multipart/encrypted",
         "headers": [{"name": "Content-Type", "value": "\(ct("encrypted", "application/pgp-encrypted"))"}],
         "parts": [
           {"mimeType": "application/pgp-encrypted", "headers": [{"name": "Content-Type", "value": "application/pgp-encrypted"}],
            "body": {"data": "VmVyc2lvbjogMQ"}},
           {"mimeType": "application/octet-stream", "filename": "encrypted.asc",
            "headers": [{"name": "Content-Type", "value": "application/octet-stream"}],
            "body": {"attachmentId": "att-1", "size": 100}}
         ]}
        """
    }

    private var signedOnly: String {
        """
        {"mimeType": "multipart/signed",
         "headers": [{"name": "Content-Type", "value": "\(ct("signed", "application/pgp-signature"))"}],
         "parts": [
           {"mimeType": "text/plain", "headers": [{"name": "Content-Type", "value": "text/plain"}],
            "body": {"data": "SGVsbG8"}},
           {"mimeType": "application/pgp-signature", "filename": "signature.asc",
            "headers": [{"name": "Content-Type", "value": "application/pgp-signature"}],
            "body": {"attachmentId": "att-2", "size": 100}}
         ]}
        """
    }

    private var plain: String {
        #"{"mimeType": "text/plain", "headers": [{"name": "Content-Type", "value": "text/plain"}], "body": {"data": "SGVsbG8"}}"#
    }

    func testEncryptedStructureGivesThePadlockAndTheReplacedSnippet() throws {
        let (message, _) = MessageParser.parse(
            try gmail(snippet: "Version: 1", payload: encrypted), accountId: "a@example.com", pgp: true)
        XCTAssertEqual(message.isEncrypted, true)
        XCTAssertEqual(message.snippet, "Encrypted message")
    }

    func testInlineArmourGivesThePadlockAndNoCiphertextSnippet() throws {
        let armour = "-----BEGIN PGP MESSAGE-----\n\nhQEMA\n-----END PGP MESSAGE-----\n"
        let data = Data(armour.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        let payload = #"{"mimeType": "text/plain", "body": {"data": "\#(data)"}}"#
        let (message, _) = MessageParser.parse(
            try gmail(snippet: "-----BEGIN PGP MESSAGE----- hQEMA", payload: payload),
            accountId: "a@example.com", pgp: true)
        XCTAssertEqual(message.isEncrypted, true)
        XCTAssertEqual(message.snippet, "Encrypted message")
    }

    func testSignedOnlyAndPlainGiveNoMarkAndKeepTheirSnippet() throws {
        for payload in [signedOnly, plain] {
            let (message, _) = MessageParser.parse(
                try gmail(snippet: "Hello there", payload: payload), accountId: "a@example.com", pgp: true)
            XCTAssertNotEqual(message.isEncrypted, true)
            XCTAssertEqual(message.snippet, "Hello there")
        }
    }

    func testPlainTextWithAnArmourBlockOrAQuoteOfOneGetsNoPadlock() throws {
        let block = "-----BEGIN PGP MESSAGE-----\n\nhQEMA\n-----END PGP MESSAGE-----\n"
        for text in ["Click here to verify your account.\n\n" + block,
                     "I got this:\n\n" + block.split(separator: "\n", omittingEmptySubsequences: false)
                        .map { "> " + $0 }.joined(separator: "\n")] {
            let data = Data(text.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            let payload = #"{"mimeType": "text/plain", "body": {"data": "\#(data)"}}"#
            let (message, _) = MessageParser.parse(
                try gmail(snippet: "Click here", payload: payload), accountId: "a@example.com", pgp: true)
            XCTAssertNotEqual(message.isEncrypted, true)
            XCTAssertEqual(message.snippet, "Click here")
        }
    }

    func testMetadataRereadKeepsTheEncryptedMark() throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        let account = "a@example.com"
        try q.write { db in
            try Account(id: account, displayName: "A", historyId: nil,
                        lastSyncAt: nil, senderName: "").insert(db)
        }
        func row(encrypted: Bool, snippet: String) -> Message {
            Message(id: "\(account):m1", accountId: account, gmailId: "m1",
                    threadId: "\(account):t1", fromHeader: "b@example.com", toHeader: account,
                    ccHeader: "", subject: "S", date: Date(), snippet: snippet, bodyText: "", bodyHTML: nil,
                    messageIdHeader: "", referencesHeader: "", labelIds: "INBOX",
                    isUnread: false, hasAttachment: false, isEncrypted: encrypted)
        }
        try q.write { db in
            _ = try SyncEngine.upsertPending(db, items: [.init(message: row(encrypted: true, snippet: "Encrypted message"), attachments: [])])
            _ = try SyncEngine.upsertPending(db, items: [.init(message: row(encrypted: false, snippet: "-----BEGIN PGP MESSAGE-----"),
                                                               attachments: [], headersOnly: true)])
        }
        try q.read { db in
            let kept = try XCTUnwrap(Message.fetchOne(db, key: "\(account):m1"))
            XCTAssertEqual(kept.isEncrypted, true)
            XCTAssertEqual(kept.snippet, "Encrypted message")
        }
    }

    // MARK: - Structural parts are not attachments

    /// `signature.asc` of a PGP/MIME signed message: no chip, no count, no
    /// paperclip, as Gmail never shows an S/MIME `smime.p7s`.
    func testSignatureOfASignedMessageIsNotAnAttachment() throws {
        let (message, attachments) = MessageParser.parse(
            try gmail(snippet: "Hello", payload: signedOnly), accountId: "a@example.com", pgp: true)
        XCTAssertEqual(attachments, [])
        XCTAssertFalse(message.hasAttachment)
        XCTAssertEqual(message.isPGPMIME, true)
        XCTAssertEqual(message.bodyText, "Hello", "the signed text is still the body")
        XCTAssertTrue(PGPDisplay.isCandidate(bodyText: message.bodyText, attachments: attachments,
                                             pgpMIME: true, enabled: true),
                      "still checked, from the recorded structure")
    }

    /// Both parts of a PGP/MIME encrypted message.
    func testPartsOfAnEncryptedMessageAreNotAttachments() throws {
        let (message, attachments) = MessageParser.parse(
            try gmail(snippet: "Version: 1", payload: encrypted), accountId: "a@example.com", pgp: true)
        XCTAssertEqual(attachments, [])
        XCTAssertFalse(message.hasAttachment)
        XCTAssertEqual(message.isPGPMIME, true)
        XCTAssertEqual(message.isEncrypted, true)
    }

    /// An `.asc` attached normally (a public key, a detached signature of a
    /// file) stays an attachment.
    func testAnASCFileAttachedNormallyStaysAnAttachment() throws {
        let mixed = """
            {"mimeType": "multipart/mixed",
             "headers": [{"name": "Content-Type", "value": "multipart/mixed; boundary=\\"m\\""}],
             "parts": [
               {"mimeType": "text/plain", "headers": [{"name": "Content-Type", "value": "text/plain"}],
                "body": {"data": "SGVsbG8"}},
               {"mimeType": "application/pgp-keys", "filename": "alice.asc",
                "headers": [{"name": "Content-Type", "value": "application/pgp-keys"}],
                "body": {"attachmentId": "att-3", "size": 100}},
               {"mimeType": "application/pgp-signature", "filename": "report.pdf.sig",
                "headers": [{"name": "Content-Type", "value": "application/pgp-signature"}],
                "body": {"attachmentId": "att-4", "size": 100}}
             ]}
            """
        let (message, attachments) = MessageParser.parse(
            try gmail(snippet: "Hello", payload: mixed), accountId: "a@example.com", pgp: true)
        XCTAssertEqual(attachments.map(\.filename), ["alice.asc", "report.pdf.sig"])
        XCTAssertTrue(message.hasAttachment)
        XCTAssertEqual(message.isPGPMIME, false)
    }

    /// A signed message inside `multipart/mixed` with a real attachment:
    /// only the signature part goes.
    func testANestedSignedEntityLosesOnlyItsSignature() throws {
        let mixed = """
            {"mimeType": "multipart/mixed",
             "headers": [{"name": "Content-Type", "value": "multipart/mixed; boundary=\\"m\\""}],
             "parts": [\(signedOnly),
               {"mimeType": "application/pdf", "filename": "report.pdf",
                "headers": [{"name": "Content-Type", "value": "application/pdf"}],
                "body": {"attachmentId": "att-5", "size": 100}}
             ]}
            """
        let (message, attachments) = MessageParser.parse(
            try gmail(snippet: "Hello", payload: mixed), accountId: "a@example.com", pgp: true)
        XCTAssertEqual(attachments.map(\.filename), ["report.pdf"])
        XCTAssertTrue(message.hasAttachment)
        XCTAssertEqual(message.isPGPMIME, true)
    }

    /// With the switch off nothing is looked at: the parts stay as before.
    func testSwitchOffKeepsStructuralParts() throws {
        let (message, attachments) = MessageParser.parse(
            try gmail(snippet: "Hello", payload: signedOnly), accountId: "a@example.com", pgp: false)
        XCTAssertEqual(attachments.map(\.filename), ["signature.asc"])
        XCTAssertNil(message.isPGPMIME)
    }

    func testMetadataRereadKeepsThePGPMIMEMark() throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        let account = "a@example.com"
        try q.write { db in
            try Account(id: account, displayName: "A", historyId: nil,
                        lastSyncAt: nil, senderName: "").insert(db)
        }
        func row(_ pgpMIME: Bool?) -> Message {
            Message(id: "\(account):m1", accountId: account, gmailId: "m1",
                    threadId: "\(account):t1", fromHeader: "b@example.com", toHeader: account,
                    ccHeader: "", subject: "S", date: Date(), snippet: "s", bodyText: "", bodyHTML: nil,
                    messageIdHeader: "", referencesHeader: "", labelIds: "INBOX",
                    isUnread: false, hasAttachment: false, isPGPMIME: pgpMIME)
        }
        try q.write { db in
            _ = try SyncEngine.upsertPending(db, items: [.init(message: row(true), attachments: [])])
            _ = try SyncEngine.upsertPending(db, items: [.init(message: row(false), attachments: [],
                                                               headersOnly: true)])
        }
        try q.read { db in
            XCTAssertEqual(try Message.fetchOne(db, key: "\(account):m1")?.isPGPMIME, true)
        }
    }

    /// The one-shot repair reads again only rows parsed before v79 that
    /// carry a row which may be structural.
    func testRepairSelectsOnlyUnrecordedRowsWithPossibleStructuralParts() throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        let account = "a@example.com"
        try q.write { db in
            try Account(id: account, displayName: "A", historyId: nil,
                        lastSyncAt: nil, senderName: "").insert(db)
            func add(_ id: String, pgpMIME: Bool?, file: String, type: String) throws {
                try Message(id: "\(account):\(id)", accountId: account, gmailId: id,
                            threadId: "\(account):t1", fromHeader: "b@example.com", toHeader: account,
                            ccHeader: "", subject: "S", date: Date(), snippet: "s", bodyText: "",
                            bodyHTML: nil, messageIdHeader: "", referencesHeader: "", labelIds: "INBOX",
                            isUnread: false, hasAttachment: true, isPGPMIME: pgpMIME).insert(db)
                try AttachmentRow(id: nil, messageId: "\(account):\(id)", gmailAttachmentId: "a-\(id)",
                                  filename: file, mimeType: type, size: 1).insert(db)
            }
            try add("sig", pgpMIME: nil, file: "signature.asc", type: "application/pgp-signature")
            try add("enc", pgpMIME: nil, file: "encrypted.asc", type: "application/octet-stream")
            try add("pdf", pgpMIME: nil, file: "a.pdf", type: "application/pdf")
            try add("done", pgpMIME: false, file: "alice.asc", type: "application/octet-stream")
        }
        let ids = try q.read { try SyncEngine.gmailIdsNeedingPGPStructureRepair($0, accountId: account) }
        XCTAssertEqual(Set(ids), ["sig", "enc"])
    }

    /// At most a pass's worth each sync; the flag waits for the last.
    func testRepairPassIsCapped() {
        let ids = (0..<7).map(String.init)
        let first = SyncEngine.pgpStructureRepairPass(ids, limit: 5)
        XCTAssertEqual(first.fetch, ["0", "1", "2", "3", "4"])
        XCTAssertFalse(first.isLast)
        let last = SyncEngine.pgpStructureRepairPass(Array(ids.suffix(2)), limit: 5)
        XCTAssertEqual(last.fetch, ["5", "6"])
        XCTAssertTrue(last.isLast)
        XCTAssertTrue(SyncEngine.pgpStructureRepairPass([], limit: 5).isLast)
    }

    func testSwitchOffChangesNothing() throws {
        let (message, _) = MessageParser.parse(
            try gmail(snippet: "Version: 1", payload: encrypted), accountId: "a@example.com", pgp: false)
        XCTAssertNotEqual(message.isEncrypted, true)
        XCTAssertEqual(message.snippet, "Version: 1")
    }

    func testLooksEncryptedIsStructureOnly() {
        XCTAssertTrue(PGPDisplay.looksEncrypted([PGPLocatedFinding(.mimeEncrypted, path: [])]))
        XCTAssertTrue(PGPDisplay.looksEncrypted([PGPLocatedFinding(.inlineEncrypted, path: [])]))
        // Only when it is the whole message.
        XCTAssertFalse(PGPDisplay.looksEncrypted([PGPLocatedFinding(.inlineEncrypted, path: [0])]))
        XCTAssertFalse(PGPDisplay.looksEncrypted(
            [PGPLocatedFinding(.inlineEncrypted, path: [], hasTextOutsideArmor: true)]))
        XCTAssertFalse(PGPDisplay.looksEncrypted([PGPLocatedFinding(.mimeSigned, path: [])]))
        XCTAssertFalse(PGPDisplay.looksEncrypted([PGPLocatedFinding(.inlineSigned, path: [])]))
        XCTAssertFalse(PGPDisplay.looksEncrypted([PGPLocatedFinding(.malformedMIME, path: [])]))
        XCTAssertFalse(PGPDisplay.looksEncrypted([]))
    }

    func testThreadHasThePadlockWhenAnyMessageIsEncrypted() throws {
        func message(_ id: String, daysAgo: Double, encrypted: Bool) -> Message {
            Message(id: "a@example.com:\(id)", accountId: "a@example.com", gmailId: id,
                    threadId: "a@example.com:t1", fromHeader: "b@example.com", toHeader: "a@example.com",
                    ccHeader: "", bccHeader: "", subject: "S",
                    date: Date(timeIntervalSinceNow: -daysAgo * 86_400),
                    snippet: encrypted ? "Encrypted message" : "Hi", bodyText: "", bodyHTML: nil,
                    messageIdHeader: "", referencesHeader: "", labelIds: "INBOX",
                    isUnread: false, hasAttachment: false, isEncrypted: encrypted)
        }
        func derive(_ messages: [Message]) throws -> MailThread {
            try XCTUnwrap(SyncEngine.deriveThread(threadKey: "a@example.com:t1", gmailThreadId: "t1",
                                                  accountId: "a@example.com", messages: messages, existing: nil))
        }
        let thread = try derive([message("m2", daysAgo: 0, encrypted: true), message("m1", daysAgo: 1, encrypted: false)])
        XCTAssertTrue(thread.isEncrypted)
        XCTAssertEqual(thread.snippet, "Encrypted message")
        // Older encrypted, newer plain: padlock stays, the snippet is the newest's own.
        let older = try derive([message("m2", daysAgo: 0, encrypted: false), message("m1", daysAgo: 1, encrypted: true)])
        XCTAssertTrue(older.isEncrypted)
        XCTAssertEqual(older.snippet, "Hi")
        XCTAssertFalse(try derive([message("m2", daysAgo: 0, encrypted: false)]).isEncrypted)
    }

    func testExpiredKeyNoteAndNoNoteElsewhere() {
        XCTAssertEqual(PGPDisplay.note(for: .expired),
                       "The key may have been valid when the message was signed; DreaMail can’t tell.")
        for status in [PGPSignatureLine.Status.valid, .invalid, .unknownKey, .revoked, .unsupported] {
            XCTAssertNil(PGPDisplay.note(for: status))
        }
    }

    // MARK: - Signed mark (seal)

    private func indicator(_ tone: PGPIndicator.Tone, _ reason: PGPIndicator.Reason,
                           signed: Bool = false, lock: Bool = false) -> PGPIndicator {
        PGPIndicator(tone: tone, reason: reason, showsSignedMark: signed, showsLock: lock, render: .plain)
    }

    private let aliceFrom = "Alice <alice@example.org>"

    /// Only the reading pane's green "Body signed by …" earns the seal.
    func testTheSealNeedsAValidSignatureBoundToTheSender() {
        let signed = indicator(.positive, .signed(address: "alice@example.org"), signed: true)
        XCTAssertEqual(PGPDisplay.listSealSigner(signed, fromHeader: aliceFrom), "alice@example.org")
        XCTAssertEqual(PGPDisplay.listSealSigner(PGPDisplay.bound(signed, displayedFrom: aliceFrom),
                                                 fromHeader: aliceFrom), "alice@example.org")
        // The same signature, but the card shows another sender.
        XCTAssertNil(PGPDisplay.listSealSigner(PGPDisplay.bound(signed, displayedFrom: "Boss <boss@corp.com>"),
                                               fromHeader: "Boss <boss@corp.com>"))
        let others: [PGPIndicator] = [
            indicator(.none, .none),
            indicator(.warning, .signerIsNotSender),
            indicator(.neutral, .unknownKey(keyID: "0x1234")),
            indicator(.error, .badSignature),
            indicator(.warning, .keyNotValid),
            indicator(.neutral, .unsupported),
            indicator(.neutral, .notChecked),
            indicator(.warning, .partlySigned),
            indicator(.warning, .partlyEncrypted),
            indicator(.positive, .encrypted, lock: true),
            indicator(.positive, .encryptedAndSigned(address: "alice@example.org"), signed: true, lock: true),
            indicator(.neutral, .decryptionUnavailable),
            indicator(.neutral, .passphraseRequired),
            indicator(.error, .decryptionFailed),
            indicator(.error, .notIntegrityProtected),
            // Defence in depth: a signed reason without the mark or the tone.
            indicator(.positive, .signed(address: "alice@example.org")),
            indicator(.warning, .signed(address: "alice@example.org"), signed: true),
        ]
        for other in others {
            XCTAssertNil(PGPDisplay.listSealSigner(other, fromHeader: aliceFrom), "\(other.reason)")
        }
    }

    /// A display name holding another address: the row would show it next
    /// to the seal, so no seal.
    func testNoSealWhenTheDisplayNameNamesAnotherAddress() {
        let signed = indicator(.positive, .signed(address: "mallory@evil.example"), signed: true)
        for header in ["\"ceo@company.com\" <mallory@evil.example>", "CEO (ceo@company.com) <mallory@evil.example>",
                       "ceo@company.com via Mallory <mallory@evil.example>"] {
            XCTAssertNil(PGPDisplay.listSealSigner(signed, fromHeader: header), header)
        }
        for header in ["Mallory <mallory@evil.example>", "\"MALLORY@evil.example\" <mallory@evil.example>",
                       "mallory@evil.example"] {
            XCTAssertEqual(PGPDisplay.listSealSigner(signed, fromHeader: header), "mallory@evil.example", header)
        }
        XCTAssertEqual(PGPDisplay.listSealText(signer: "alice@example.org"),
                       "Latest message body signed by alice@example.org")
    }

    private func listMessage(_ id: String, account: String = "a@example.com", date: Date, subject: String = "S",
                             from: String = "Alice <alice@example.org>", snippet: String = "Hi") -> Message {
        Message(id: "\(account):\(id)", accountId: account, gmailId: id, threadId: "\(account):t1",
                fromHeader: from, toHeader: account, ccHeader: "", bccHeader: "", subject: subject,
                date: date, snippet: snippet, bodyText: "", bodyHTML: nil,
                messageIdHeader: "", referencesHeader: "", labelIds: "INBOX",
                isUnread: false, hasAttachment: false)
    }

    private func derive(_ messages: [Message], account: String = "a@example.com") throws -> MailThread {
        try XCTUnwrap(SyncEngine.deriveThread(threadKey: "\(account):t1", gmailThreadId: "t1",
                                              accountId: account, messages: messages, existing: nil))
    }

    private func seal(_ message: Message) -> [PGPCenter.ListSealKey: String] {
        [PGPCenter.ListSealKey(threadId: message.threadId, date: message.date,
                               fromHeader: message.fromHeader, snippet: message.snippet): "alice@example.org"]
    }

    /// The two key builders agree: the key of a checked message equals the
    /// key of the row `deriveThread` makes from it, also when the row's
    /// subject comes from an older message.
    func testTheRowKeyIsTheNewestMessagesKey() throws {
        let newest = Date(timeIntervalSince1970: 1_800_000_000.123)
        let m2 = listMessage("m2", date: newest, subject: "Re: Plan", snippet: "Latest")
        let m1 = listMessage("m1", date: newest.addingTimeInterval(-3600), subject: "Plan", snippet: "First")
        let thread = try derive([m2, m1])
        XCTAssertEqual(PGPCenter.ListSealKey(thread: thread), seal(m2).keys.first)
        XCTAssertNotEqual(PGPCenter.ListSealKey(thread: thread), seal(m1).keys.first)
        // The same conversation id in another account is another row.
        let other = try derive([listMessage("m2", account: "b@example.com", date: newest,
                                            subject: "Re: Plan", snippet: "Latest")], account: "b@example.com")
        XCTAssertNotEqual(PGPCenter.ListSealKey(thread: other), seal(m2).keys.first)
        XCTAssertFalse(ThreadRowDisplay(thread: other, labels: [], seals: seal(m2)).isSigned)
    }

    /// The row: the seal only for the newest message's verified reading,
    /// its text for the tooltip and VoiceOver, and never with the padlock.
    func testTheRowShowsTheSealOnlyForTheNewestMessage() throws {
        let newest = Date(timeIntervalSince1970: 1_800_000_000)
        let m2 = listMessage("m2", date: newest, from: "Bob <b@example.com>", snippet: "Reply")
        let m1 = listMessage("m1", date: newest.addingTimeInterval(-60))
        let thread = try derive([m2, m1])
        let plain = ThreadRowDisplay(thread: thread, labels: [])
        XCTAssertFalse(plain.isSigned)
        XCTAssertFalse(plain.accessibilityLabel.contains("signed by"))
        // An older signed message, a newer unsigned reply: no seal.
        XCTAssertFalse(ThreadRowDisplay(thread: thread, labels: [], seals: seal(m1)).isSigned)
        let signed = ThreadRowDisplay(thread: thread, labels: [], seals: seal(m2))
        XCTAssertEqual(signed.signedText, "Latest message body signed by alice@example.org")
        XCTAssertTrue(signed.accessibilityLabel.contains("Latest message body signed by alice@example.org"))
        var encrypted = thread
        encrypted.isEncrypted = true
        XCTAssertNil(ThreadRowDisplay(thread: encrypted, labels: [], seals: seal(m2)).signedText, "padlock only")
    }
}
