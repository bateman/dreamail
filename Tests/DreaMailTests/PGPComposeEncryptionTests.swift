import XCTest
import GRDB

/// Encryption in compose (DEC-097, plan item 7): each To and Cc recipient
/// needs a usable stored key or nothing is encrypted (and nothing sent), Bcc
/// is refused, the sender always gets a copy, Sign on means sign+encrypt,
/// the encrypted bytes are what every later path sends, and with Encrypt
/// off nothing changes.
@MainActor
final class PGPComposeEncryptionTests: XCTestCase {

    private let account = "alice@example.org"
    private let alice = FakeOpenPGPEngine.alice.key
    private let pw = Data("correct horse".utf8)

    private static let bob = FakeOpenPGPEngine.key("B0B0 0000 TEST ONLY 0000 B0B0", ["Bob <bob@example.net>"])
    private static let carol = FakeOpenPGPEngine.key("CA20 0000 TEST ONLY 0000 CA20", ["Carol <Carol@Example.net>"])

    private struct Fixture {
        let center: PGPCenter
        let engine: FakeOpenPGPEngine
        let db: DatabaseQueue
        let stores: Stores
    }

    private final class Stores: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [any PGPKeyStore] = []
        var handed: [any PGPKeyStore] { lock.withLock { all } }
        func add(_ store: any PGPKeyStore) { lock.withLock { all.append(store) } }
    }

    /// Alice's own key (the From identity), Bob's and Carol's certificates.
    /// The fake engine plans for any stored key in `usable` and encrypts to
    /// exactly what it is asked.
    private func makeFixture(enabled: Bool = true, withKey: Bool = true,
                             stored: [PGPKeySummary]? = nil) async throws -> Fixture {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        try await q.write { db in
            try Account(id: self.account, displayName: "Alice", historyId: nil, lastSyncAt: nil,
                        senderName: "").insert(db)
        }
        let secrets = MemorySecretKeys()
        let store = DatabasePGPKeyStore(accountId: account, database: q, secrets: secrets,
                                        passphrases: PGPPassphrases())
        if withKey {
            let key = PGPGeneratedKey(summary: FakeOpenPGPEngine.alice, profile: .modern,
                                      publicKey: Data("CERT\n".utf8), secretKey: Data("SECRET\n".utf8),
                                      revocation: Data("REVOCATION\n".utf8))
            try await store.addGeneratedKey(key, address: account)
        }
        try await store.addCertificates([Self.bob, Self.carol].map {
            PGPArmoredKey(key: $0.key, armored: Data("CERT \($0.key.fingerprint)\n".utf8))
        })
        let engine = FakeOpenPGPEngine()
        engine.importable = stored ?? [FakeOpenPGPEngine.alice, Self.bob, Self.carol]
        let usable: Set<PGPKeyReference> = [alice, Self.bob.key, Self.carol.key]
        engine.planFor = { request in
            guard ([request.sender] + request.recipients).allSatisfy(usable.contains) else {
                return .failure(.recipientKeyNotAccepted)
            }
            return .success(Self.plan(request))
        }
        engine.encryptedFor = { request in
            .success(PGPEncryptedMessage(armored: PGPCorpus.lf(PGPCorpus.fakeMessage), plan: Self.plan(request)))
        }
        engine.signature = .success(PGPDetachedSignature(armored: PGPCorpus.lf(PGPCorpus.fakeSignature),
                                                         hash: .sha256))
        let stores = Stores()
        let center = PGPCenter(database: q, enabled: enabled, secrets: secrets,
                               makeEngine: { store in stores.add(store); return engine },
                  forgetSendPermission: { _ in })
        return Fixture(center: center, engine: engine, db: q, stores: stores)
    }

    /// What the library plans: the sender and each recipient, once.
    private static func plan(_ request: PGPEncryptionRequest) -> PGPEncryptionPlan {
        var seen: Set<PGPKeyReference> = []
        let keys = ([request.sender] + request.recipients).filter { seen.insert($0).inserted }
        return PGPEncryptionPlan(cipher: .aes256, recipients: keys.map {
            .init(key: $0, encryptionKey: $0)
        })
    }

    private func envelope(to: String = "Bob <bob@example.net>", cc: String = "carol@example.net",
                          bcc: String = "") -> MIMEBuilder.Envelope {
        MIMEBuilder.Envelope(from: "Alice Example <alice@example.org>", to: to, cc: cc, bcc: bcc,
                             subject: "Quarterly plan", messageId: "<1@example.org>")
    }

    private var content: MIMEBuilder.Content {
        MIMEBuilder.Content(bodyText: "The secret plan\n", bodyHTML: "<p>The secret plan</p>",
                            attachments: [.init(filename: "plan.txt", mimeType: "text/plain",
                                                data: Data("p".utf8))])
    }

    private func encrypt(_ f: Fixture, _ envelope: MIMEBuilder.Envelope? = nil, sign: Bool = true,
                         passphrase: Data? = nil) async throws -> Data {
        try await f.center.encryptedMessage(envelope ?? self.envelope(), content, accountId: account,
                                            address: account, sign: sign,
                                            passphrase: passphrase ?? (sign ? pw : nil))
    }

    private func encryptionCalls(_ engine: FakeOpenPGPEngine) -> [FakeOpenPGPEngine.Call] {
        engine.calls.filter {
            switch $0 {
            case .encrypt, .signEncrypt: return true
            default: return false
            }
        }
    }

    private func assertFails<E: Error & Equatable>(_ expected: E, _ body: () async throws -> Data,
                                                   file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? E, expected, "\(error)", file: file, line: line)
        }
    }

    // MARK: - Every recipient and the sender

    func testSignAndEncryptGoesToEveryRecipientAndTheSender() async throws {
        let f = try await makeFixture()
        let raw = try await encrypt(f)

        let calls = encryptionCalls(f.engine)
        XCTAssertEqual(calls.count, 1)
        guard case .signEncrypt(let entity, let request)? = calls.first else {
            return XCTFail("Sign on: sign and encrypt in one call, \(calls)")
        }
        XCTAssertEqual(request, PGPEncryptionRequest(sender: alice, recipients: [Self.bob.key, Self.carol.key]))
        XCTAssertTrue(PGPMIMEBuilder.isTransportSafe(entity))
        XCTAssertTrue(String(decoding: entity, as: UTF8.self).contains("Content-Type: multipart/mixed"))

        // The message: multipart/encrypted, nothing of the content outside.
        XCTAssertTrue(PGPComposeEncryption.isEncrypted(raw: raw))
        XCTAssertEqual(PGPInspection.findings(inRaw: raw, enabled: true),
                       [PGPLocatedFinding(.mimeEncrypted, path: [])])
        let text = String(decoding: raw, as: UTF8.self)
        for secret in ["secret plan", "plan.txt", "VGhlIHNlY3JldCBwbGFu"] {
            XCTAssertFalse(text.contains(secret), secret)
        }
        let root = RawMIME.parse(raw)
        XCTAssertEqual(root.header("subject"), "Quarterly plan", "the subject stays in cleartext")
        XCTAssertEqual(root.header("to"), "Bob <bob@example.net>")
        XCTAssertEqual(root.header("cc"), "carol@example.net")
        XCTAssertNil(root.header("bcc"))
        XCTAssertEqual(root.header("message-id"), "<1@example.org>")

        // The receiving code reads it as encrypted.
        let reader = FakeOpenPGPEngine()
        reader.decryption = .success(PGPDecryptionResult(plaintext: entity, signatures: [.good(signer: FakeOpenPGPEngine.alice)]))
        let checked = await PGPInspection.security(ofRaw: raw, engine: reader, enabled: true)
        let result = try XCTUnwrap(checked)
        XCTAssertEqual(result.encryption, .decrypted(PGPDecryptionResult(
            plaintext: entity, signatures: [.good(signer: FakeOpenPGPEngine.alice)]), coversWholeMessage: true))
    }

    func testEncryptWithoutSignNeedsNoPassphraseAndReadsNoSecret() async throws {
        let f = try await makeFixture()
        let raw = try await encrypt(f, sign: false)
        XCTAssertTrue(PGPComposeEncryption.isEncrypted(raw: raw))
        guard case .encrypt(_, let request)? = encryptionCalls(f.engine).first else {
            return XCTFail("\(f.engine.calls)")
        }
        XCTAssertEqual(request.sender, alice, "always to the sender too")
        XCTAssertFalse(f.engine.calls.contains { if case .signDetached = $0 { return true }; return false })
        for store in f.stores.handed {
            let left = try await store.passphrase()
            XCTAssertEqual(left, Data(), "no passphrase reaches an encrypt-only engine")
        }
        XCTAssertFalse(f.center.hasSigningPassphrase(accountId: account, key: alice))
    }

    func testTheSenderAsARecipientIsEncryptedToOnce() async throws {
        let f = try await makeFixture()
        _ = try await encrypt(f, envelope(to: "bob@example.net, alice@example.org", cc: "BOB@example.net"))
        guard case .signEncrypt(_, let request)? = encryptionCalls(f.engine).first else {
            return XCTFail("\(f.engine.calls)")
        }
        XCTAssertEqual(request.recipients, [Self.bob.key])
    }

    func testSignAndEncryptAsksForThePassphraseFirst() async throws {
        let f = try await makeFixture()
        await assertFails(PGPOutboundError.passphraseRequired) {
            try await f.center.encryptedMessage(self.envelope(), self.content, accountId: self.account,
                                                address: self.account, sign: true, passphrase: nil)
        }
        XCTAssertEqual(encryptionCalls(f.engine), [], "nothing encrypted without the passphrase")
        _ = try await encrypt(f, passphrase: pw)
        XCTAssertTrue(f.center.hasSigningPassphrase(accountId: account, key: alice),
                      "a passphrase that worked is remembered, as for signing")
        _ = try await f.center.encryptedMessage(envelope(), content, accountId: account, address: account,
                                                sign: true, passphrase: nil)
        XCTAssertEqual(encryptionCalls(f.engine).count, 2)
    }

    // MARK: - Recipient without a key: blocked, never sent in cleartext

    func testARecipientWithoutAKeyBlocksAndNothingIsEncrypted() async throws {
        let f = try await makeFixture()
        let readiness = await f.center.encryptionReadiness(
            accountId: account, address: account,
            recipients: ["bob@example.net", "dave@example.com"])
        let r = try XCTUnwrap(readiness)
        XCTAssertEqual(r.sender, .ready(alice))
        XCTAssertEqual(r.recipients, [
            PGPRecipientReadiness(address: "bob@example.net", state: .ready(Self.bob.key)),
            PGPRecipientReadiness(address: "dave@example.com", state: .noKey),
        ])
        XCTAssertFalse(r.isReady)
        XCTAssertEqual(r.notReady, ["dave@example.com"])

        await assertFails(PGPComposeEncryptionError.recipientsNotReady(["dave@example.com"])) {
            try await self.encrypt(f, self.envelope(to: "bob@example.net", cc: "Dave <dave@example.com>"))
        }
        XCTAssertEqual(encryptionCalls(f.engine), [])
        XCTAssertEqual(PGPComposeEncryption.message(
            for: PGPComposeEncryptionError.recipientsNotReady(["dave@example.com"]), signing: true),
            "Can’t encrypt to dave@example.com: no usable key. The message was not sent.")
        XCTAssertEqual(PGPComposeEncryption.statusLine(r, hasBcc: false),
                       "Can’t encrypt: no usable key for dave@example.com")
    }

    func testKeyStatesComeFromTheStoreAndTheLibrary() async throws {
        let expired = PGPKeySummary(key: PGPKeyReference(fingerprint: "E0E0"), userIDs: ["<erin@example.net>"],
                                    hasSecretKey: false, created: nil, expires: nil, validity: .expired)
        let revoked = PGPKeySummary(key: PGPKeyReference(fingerprint: "F0F0"), userIDs: ["<frank@example.net>"],
                                    hasSecretKey: false, created: nil, expires: nil, validity: .revoked)
        let twin = FakeOpenPGPEngine.key("B1B1", ["Bob at home <bob@example.net>"])
        let f = try await makeFixture(stored: [FakeOpenPGPEngine.alice, Self.bob, twin, Self.carol,
                                               expired, revoked])
        f.engine.planFor = { request in
            request.recipients == [Self.carol.key] ? .failure(.noCommonAlgorithm) : .success(Self.plan(request))
        }
        let readiness = await f.center.encryptionReadiness(
            accountId: account, address: account,
            recipients: ["bob@example.net", "carol@example.net", "erin@example.net", "frank@example.net"])
        XCTAssertEqual(readiness?.recipients.map(\.state), [.severalKeys, .unsupported, .expired, .revoked])

        // The library's verdicts, one by one.
        XCTAssertEqual(PGPRecipientState.from(planError: PGPOutboundError.keyExpired), .expired)
        XCTAssertEqual(PGPRecipientState.from(planError: PGPOutboundError.keyRevoked), .revoked)
        XCTAssertEqual(PGPRecipientState.from(planError: PGPOutboundError.policyViolation), .unsupported)
        XCTAssertEqual(PGPRecipientState.from(planError: PGPOutboundError.recipientKeyNotAccepted), .noKey)
        XCTAssertEqual(PGPRecipientState.from(planError: PGPOutboundError.keysUnavailable), .unchecked)
        XCTAssertNil(PGPRecipientState.from(planError: CancellationError()))
        XCTAssertFalse(PGPRecipientState.unchecked.isReady, "unknown is never ready")
    }

    func testWithoutAStoredKeyNobodyIsReady() async throws {
        let f = try await makeFixture()
        // The sender's own plan works; no stored key names Bob.
        f.engine.importable = [FakeOpenPGPEngine.alice]
        let readiness = await f.center.encryptionReadiness(accountId: account, address: account,
                                                           recipients: ["bob@example.net"])
        XCTAssertEqual(readiness?.recipients.map(\.state), [.noKey])
        XCTAssertEqual(readiness?.isReady, false)
    }

    func testNoKeyForTheFromAddressBlocks() async throws {
        let f = try await makeFixture(withKey: false)
        let readiness = await f.center.encryptionReadiness(accountId: account, address: account,
                                                           recipients: ["bob@example.net"])
        XCTAssertEqual(readiness?.sender, .noKey)
        XCTAssertEqual(readiness?.isReady, false)
        await assertFails(PGPComposeEncryptionError.senderNotReady(.noKey)) { try await self.encrypt(f) }
        XCTAssertEqual(f.engine.calls, [])
    }

    func testAnExpiredOwnKeyBlocks() async throws {
        let f = try await makeFixture()
        f.engine.planFor = { _ in .failure(.keyExpired) }
        await assertFails(PGPComposeEncryptionError.senderNotReady(.expired)) { try await self.encrypt(f) }
        XCTAssertEqual(encryptionCalls(f.engine), [])
    }

    func testNoToOrCcIsRefused() async throws {
        let f = try await makeFixture()
        await assertFails(PGPComposeEncryptionError.noRecipients) {
            try await self.encrypt(f, self.envelope(to: "", cc: ""))
        }
        XCTAssertEqual(f.engine.calls, [])
    }

    /// A plan that leaves out the sender or a recipient is not sent.
    func testAPlanThatLeavesSomeoneOutIsRefused() async throws {
        let f = try await makeFixture()
        f.engine.encryptedFor = { request in
            .success(PGPEncryptedMessage(armored: PGPCorpus.lf(PGPCorpus.fakeMessage),
                                         plan: PGPEncryptionPlan(cipher: .aes256, recipients: request.recipients.map {
                                             .init(key: $0, encryptionKey: $0)
                                         })))
        }
        await assertFails(PGPComposeEncryptionError.planMismatch) { try await self.encrypt(f) }
    }

    func testEngineErrorsThrowWithNoMessage() async throws {
        for error in [PGPOutboundError.tooLarge, .internalFailure, .randomnessUnavailable, .badPassphrase,
                      .keysUnavailable, .noCommonAlgorithm] {
            let f = try await makeFixture()
            f.engine.encryptedFor = { _ in .failure(error) }
            await assertFails(error) { try await self.encrypt(f) }
            let text = PGPComposeEncryption.message(for: error, signing: true)
            XCTAssertTrue(error == .badPassphrase || text.hasSuffix("The message was not sent."), "\(error)")
        }
    }

    // MARK: - Bcc refused (DEC-097)

    func testBccIsRefusedBeforeAnythingIsAsked() async throws {
        let f = try await makeFixture()
        await assertFails(PGPMIMEBuilder.BuildError.bccNotAllowed) {
            try await self.encrypt(f, self.envelope(bcc: "carol@example.net"))
        }
        XCTAssertEqual(f.engine.calls, [], "refused before the keys are even looked at")
        XCTAssertEqual(PGPComposeEncryption.message(for: PGPMIMEBuilder.BuildError.bccNotAllowed, signing: true),
                       PGPComposeEncryption.bccRefused)
        XCTAssertEqual(PGPComposeEncryption.statusLine(nil, hasBcc: true), "Can’t encrypt with Bcc recipients")
    }

    // MARK: - Switched off

    func testSwitchedOffNothingIsPlannedOrEncrypted() async throws {
        let f = try await makeFixture(enabled: false)
        let readiness = await f.center.encryptionReadiness(accountId: account, address: account,
                                                           recipients: ["bob@example.net"])
        XCTAssertNil(readiness)
        await assertFails(PGPOutboundError.unavailable) { try await self.encrypt(f) }
        XCTAssertEqual(f.engine.calls, [])
    }

    // MARK: - Texts

    func testRecipientsAreTheToAndCcHeadersNormalizedOnce() {
        XCTAssertEqual(PGPComposeEncryption.recipientAddresses(
            to: "Bob <Bob@Example.net>, \"Doe, Carol\" <carol@example.net>",
            cc: "bob@example.net, not-an-address, dave@bücher.example"),
            ["bob@example.net", "carol@example.net", "dave@xn--bcher-kva.example"])
        XCTAssertEqual(PGPComposeEncryption.addresses(of: Self.carol), ["carol@example.net"])
        // `\"` inside a quoted name does not end it: one recipient, the one shown.
        XCTAssertEqual(PGPComposeEncryption.recipientAddresses(
            to: #""<a@example.com>\", hidden@example.net, \"y" <good@example.com>"#, cc: ""),
            ["good@example.com"])
    }

    func testTheStatusLines() {
        let ready = PGPEncryptionReadiness(sender: .ready(alice), recipients: [
            PGPRecipientReadiness(address: "bob@example.net", state: .ready(Self.bob.key)),
            PGPRecipientReadiness(address: "carol@example.net", state: .ready(Self.carol.key)),
        ])
        XCTAssertTrue(ready.isReady)
        XCTAssertEqual(PGPComposeEncryption.statusLine(ready, hasBcc: false), "Encrypted to 2 recipients and you")
        XCTAssertEqual(PGPComposeEncryption.statusLine(nil, hasBcc: false), "Checking recipients’ keys…")
        let three = PGPEncryptionReadiness(sender: .ready(alice), recipients: ["a", "b", "c"].map {
            PGPRecipientReadiness(address: "\($0)@example.com", state: .noKey)
        })
        XCTAssertEqual(PGPComposeEncryption.statusLine(three, hasBcc: false),
                       "Can’t encrypt: no usable key for a@example.com, b@example.com and 1 more")
        XCTAssertEqual(PGPComposeEncryption.subjectWarning, "The subject is not encrypted.")
    }

    // MARK: - No path sends cleartext when Encrypt is on

    func testAnEncryptedMessageGoesOutAsEncryptedAndIsNeverRebuilt() async throws {
        let f = try await makeFixture()
        let raw = try await encrypt(f)
        var built = 0
        XCTAssertEqual(PGPComposeSigning.outgoingRaw(signed: raw) { built += 1; return Data("plain".utf8) }, raw)
        XCTAssertEqual(built, 0, "the cleartext build is never reached")
        XCTAssertFalse(PGPComposeEncryption.isEncrypted(raw: MIMEBuilder.build(
            from: "a@example.org", to: "b@example.net", subject: "s", bodyText: "t")))
    }

    func testAScheduledEncryptedMessageKeepsTheExactEncryptedBytes() async throws {
        let f = try await makeFixture()
        let raw = try await encrypt(f)
        let row = ScheduledSend(id: nil, accountId: account, fromEmail: account,
                                toHeader: "Bob <bob@example.net>", ccHeader: "carol@example.net", bccHeader: "",
                                subject: "Quarterly plan", body: "The secret plan\n",
                                sendAt: Date(timeIntervalSince1970: 1_900_000_000), replyToMessageId: nil,
                                forward: false, replacingDraftId: nil,
                                attachmentsJSON: ScheduledSend.encodeAttachments([]), createdAt: Date(),
                                messageId: "<1@example.org>", signatureStyle: nil, rawMessage: raw)
        try await f.db.write { db in try row.insert(db) }
        // Later, with the passphrase long forgotten: the row alone carries
        // what goes out, still encrypted.
        f.center.lockedOrAsleep()
        let stored = try await f.db.read { try ScheduledSend.fetchOne($0) }
        let out = PGPComposeSigning.outgoingRaw(signed: stored?.rawMessage) { Data("plain".utf8) }
        XCTAssertEqual(out, raw)
        XCTAssertTrue(PGPComposeEncryption.isEncrypted(raw: out))
    }

    /// With Encrypt on, both ways out of the compose window (send and
    /// schedule) go through encryption, Send is blocked while someone can't
    /// read it, and only the encrypted message is queued.
    func testComposeSendsAndSchedulesOnlyTheEncryptedMessage() throws {
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        XCTAssertTrue(compose.contains("private var protectsOutgoing: Bool { signsOutgoing || encryptsOutgoing }"))
        for kind in [".send", ".schedule(date)"] {
            XCTAssertTrue(compose.contains("if protectsOutgoing { return requestProtection(\(kind)) }"), kind)
        }
        // Send is disabled while encryption is blocked.
        let cannot = try XCTUnwrap(compose.range(of: "private var cannotSend: Bool {"))
        let cannotEnd = try XCTUnwrap(compose.range(of: "\n    }\n", range: cannot.upperBound..<compose.endIndex))
        XCTAssertTrue(compose[cannot.upperBound..<cannotEnd.lowerBound].contains("|| encryptionBlocksSend"))
        let blocks = try XCTUnwrap(compose.range(of: "private var encryptionBlocksSend: Bool {"))
        let blocksBody = compose[blocks.upperBound...].prefix(300)
        XCTAssertTrue(blocksBody.contains("hasBccRecipients || signKey == nil || !(currentEncryptReadiness?.isReady ?? false)"))

        let start = try XCTUnwrap(compose.range(of: "private func finishProtected("))
        let end = try XCTUnwrap(compose.range(of: "private func signPassphraseSheet(",
                                              range: start.upperBound..<compose.endIndex))
        let body = String(compose[start.upperBound..<end.lowerBound])
        let encrypting = try XCTUnwrap(body.range(of: "if encrypting {\n                    pending.rawMessage = try await store.encryptedRawMessage("))
        let check = try XCTUnwrap(body.range(of: "!encrypting || PGPComposeEncryption.isEncrypted(raw: raw) else {"))
        XCTAssertLessThan(encrypting.lowerBound, check.lowerBound)
        for queued in ["store.queueSend(pending)", "store.scheduleSend(pending,"] {
            let at = try XCTUnwrap(body.range(of: queued), queued)
            XCTAssertLessThan(check.lowerBound, at.lowerBound, queued)
            XCTAssertEqual(body.components(separatedBy: queued).count, 2, "once, after encrypting: \(queued)")
        }
        // The plain send in `send()` and `scheduleSend` is reached only
        // after the protected branch returned.
        for entry in ["private func send() {", "private func scheduleSend(at date: Date) {"] {
            let at = try XCTUnwrap(compose.range(of: entry), entry)
            let rest = compose[at.upperBound...]
            let guardAt = try XCTUnwrap(rest.range(of: "if protectsOutgoing { return requestProtection("), entry)
            let plain = try XCTUnwrap(rest.range(of: "guard beginFinish("), entry)
            XCTAssertLessThan(guardAt.lowerBound, plain.lowerBound, entry)
        }
        // The subject warning is shown with Encrypt on.
        XCTAssertTrue(compose.contains("Text(PGPComposeEncryption.subjectWarning)"))
    }

    /// With Encrypt on no draft is written to Gmail or the Outbox (DEC-097,
    /// analysis 6.5): every save in the compose window goes through
    /// `performPersist`, which hands it to the local path first, and the
    /// Gmail path checks again after its last await, right before the
    /// write. The local path itself is covered by `PGPLocalDraftsTests`.
    /// Turning Encrypt on saves on this Mac now; off again, autosave to
    /// Gmail resumes; closing keeps the draft on this Mac, with no
    /// "close without saving" question.
    func testWithEncryptOnNoDraftIsWrittenToGmailOrTheOutbox() throws {
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        // The only writers: Gmail drafts (create/update, offline Outbox
        // fallback inside `persistDraft`) and the demo's saveDraft.
        for writer in ["store.persistDraft(", "store.saveDraft("] {
            XCTAssertEqual(compose.components(separatedBy: writer).count - 1, 1, writer)
        }
        let start = try XCTUnwrap(compose.range(of: "private func performPersist(silent: Bool, syncAfter: Bool) async {"))
        let end = try XCTUnwrap(compose.range(of: "private var attachmentSourcesStillLoading: [Message] {", range: start.upperBound..<compose.endIndex))
        let body = String(compose[start.upperBound..<end.lowerBound])
        let first = try XCTUnwrap(body.range(of: "if encryptsOutgoing { return await performEncryptedPersist(silent: silent) }"))
        let late = try XCTUnwrap(body.range(of: "// writes it on this Mac).\n        guard !encryptsOutgoing && !holdsPlaintextForPGPDefault else {"))
        XCTAssertLessThan(first.lowerBound, late.lowerBound)
        // Each write as its statement starts (the write's own await is
        // after these).
        for writer in ["_ = try? await store.saveDraft(", "let outcome = await store.persistDraft("] {
            let at = try XCTUnwrap(body.range(of: writer), writer)
            XCTAssertLessThan(first.lowerBound, at.lowerBound, writer)
            XCTAssertLessThan(late.lowerBound, at.lowerBound, writer)
            // No await between the late check and the write, but the demo's
            // own write (it returns), which sits before the real one.
            let between = String(body[late.upperBound..<at.lowerBound])
                .replacingOccurrences(of: "_ = try? await store.saveDraft(", with: "")
            XCTAssertFalse(between.contains("await "), writer)
        }
        let toggle = try XCTUnwrap(compose.range(of: "private func toggleEncrypt() {"))
        let toggleBody = compose[toggle.upperBound...].prefix(1400)
        XCTAssertTrue(toggleBody.contains("autosaveTask?.cancel()"))
        XCTAssertTrue(toggleBody.contains("if hasContent {\n                Task { @MainActor in await enqueuePersist(silent: true, syncAfter: false) }"))
        XCTAssertTrue(toggleBody.contains("} else if hasContent {\n            // Drafts are saved to Gmail again as usual.\n            scheduleAutosave()"))
        // No more "Not saved" and no close confirmation: the draft is kept.
        XCTAssertFalse(compose.contains("draftNotSaved"))
        XCTAssertFalse(compose.contains("showingEncryptedCloseConfirmation"))
        XCTAssertTrue(compose.contains("case .savedOnThisMac:\n                Text(EncryptedDraft.savedLabel)"))
        XCTAssertLessThanOrEqual(EncryptedDraft.savedLabel.count, ComposeDraftStatusLayout.widthSizerLabel.count,
                                 "fits the reserved status slot")
    }

    /// AI off with Encrypt on (analysis 6.6), and while a plaintext copy
    /// waits for the OpenPGP default: no entry shown, and every request on
    /// the body refused where it starts and again before it is sent.
    func testWithEncryptOnNoAIRequestIsMade() throws {
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        XCTAssertEqual(compose.components(separatedBy: "if composeToolVisible(.ai) && !encryptsOutgoing && !holdsPlaintextForPGPDefault {").count - 1, 1,
                       "the Help me write bar with Polish, gated")
        XCTAssertEqual(compose.components(separatedBy: "($0 != .ai || (!encryptsOutgoing && !holdsPlaintextForPGPDefault))").count - 1, 1,
                       "the footer button (toolbarItems), gated")
        XCTAssertEqual(compose.components(separatedBy: "composeToolVisible(.ai)").count - 1, 3,
                       "Help me write, Polish and the suggestions, gated; the footer goes through toolbarItems")
        let suggestions = try XCTUnwrap(compose.range(of: "private var suggestionsEligible: Bool {"))
        XCTAssertTrue(compose[suggestions.upperBound...].prefix(300).contains("&& !encryptsOutgoing"))
        for entry in ["private func helpMeWrite(_ edit: LLMPrompts.InlineEdit?) {"] {
            let at = try XCTUnwrap(compose.range(of: entry), entry)
            XCTAssertTrue(compose[at.upperBound...].prefix(200).contains("guard !drafting, !didFinish, !encryptsOutgoing, !holdsPlaintextForPGPDefault else { return }"), entry)
        }
        let start = try XCTUnwrap(compose.range(of: "private func startAIProposal("))
        let starts = compose[start.upperBound...].prefix(2_000)
        XCTAssertTrue(starts.prefix(400).contains("guard !encryptsOutgoing, !holdsPlaintextForPGPDefault else { return }"))
        // Checked again after the earlier messages are read, before the request.
        let resumed = try XCTUnwrap(starts.range(of: "await helpMeWritePastMessages(excluding: ids)"))
        let send = try XCTUnwrap(starts.range(of: "LLMTaskRunner.stream("))
        XCTAssertTrue(starts[resumed.upperBound..<send.lowerBound]
            .contains("!encryptsOutgoing, !holdsPlaintextForPGPDefault else { return }"))
        // Every streamed request on the body goes through startAIProposal;
        // the only other one is the suggestions (thread text, gated above).
        XCTAssertEqual(compose.components(separatedBy: "LLMTaskRunner.stream(").count - 1, 2)
        let toggle = try XCTUnwrap(compose.range(of: "private func toggleEncrypt() {"))
        XCTAssertTrue(compose[toggle.upperBound...].prefix(700).contains("stopAIProposal()"))
        XCTAssertTrue(compose[toggle.upperBound...].prefix(700).contains("helpMeWriteShown = false"))
        // Polish (it sits by the quote pill) shows only through the same gate.
        let polish = try XCTUnwrap(compose.range(of: "private var polishChipShown: Bool {"))
        XCTAssertTrue(compose[polish.upperBound...].prefix(200).contains(
            "composeToolVisible(.ai) && !encryptsOutgoing && !holdsPlaintextForPGPDefault && offersPolish"))
        XCTAssertEqual(compose.components(separatedBy: "PolishChip { helpMeWrite(.polish) }").count - 1, 1)
        XCTAssertTrue(compose.contains("if polishChipShown {"))
        // Writing suggestions (A3): the body editor's only source, gated.
        XCTAssertEqual(compose.components(separatedBy: "inlineSuggestions:").count - 1, 1)
        let inline = try XCTUnwrap(compose.range(of: "private var inlineSuggestionSource: InlineSuggestionSource {"))
        let gateText = compose[inline.upperBound...].prefix(400)
        XCTAssertTrue(gateText.contains("isAvailable: {"), "read when used, not a snapshot")
        // Checked again after the earlier messages are read, before the request.
        let editor = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeBodyEditor.swift")
        let read = try XCTUnwrap(editor.range(of: "let context = await source.context()"))
        XCTAssertTrue(editor[read.upperBound...].prefix(200).contains(
            "guard self.suggestionSource?.isAvailable() == true else { return nil }"))
        XCTAssertTrue(gateText.contains(
            "encrypting: encryptsOutgoing || holdsPlaintextForPGPDefault\n                        || encryptedOriginal || holdsDecryptedContent"))
    }

    /// An encrypted queued message never comes back into compose in a
    /// build without OpenPGP: compose there would save and send it in
    /// cleartext. Edit is refused; send now skips the undo window; a failed
    /// send stays in Scheduled.
    func testWithoutOpenPGPAnEncryptedQueuedMessageNeverReopensInCompose() async throws {
        let f = try await makeFixture()
        let encrypted = try await encrypt(f)
        let signed = Data("Content-Type: multipart/signed\r\n\r\nx".utf8)
        XCTAssertFalse(PGPComposeEncryption.canReopenInCompose(raw: encrypted, pgpEnabled: false))
        XCTAssertTrue(PGPComposeEncryption.canReopenInCompose(raw: encrypted, pgpEnabled: true))
        XCTAssertTrue(PGPComposeEncryption.canReopenInCompose(raw: signed, pgpEnabled: false))
        XCTAssertTrue(PGPComposeEncryption.canReopenInCompose(raw: nil, pgpEnabled: false))

        let store = try ForkIdentityTests.repoFile("Sources/DreaMail/App/MailStore+Compose.swift")
        // Every way back into compose checks first.
        XCTAssertEqual(store.components(separatedBy: "composeRequest = p.restoredCompose").count - 1, 3)
        // Undo never reaches Scheduled (a row there would be sent): with
        // OpenPGP off an encrypted message never has an undo window.
        let undo = try XCTUnwrap(store.range(of: "func cancelPendingSend() {"))
        let undoEnd = try XCTUnwrap(store.range(of: "\n    }\n", range: undo.upperBound..<store.endIndex))
        XCTAssertFalse(store[undo.upperBound..<undoEnd.lowerBound].contains("parkInScheduled"))
        for (entry, check) in [
            ("private func restoreFailedSend(", "guard reopensInCompose(p) else { return parkInScheduled(p) }"),
            ("func editScheduledSend(_ s: ScheduledSend) {", "guard PGPComposeEncryption.canReopenInCompose(row: s, pgpEnabled: PGPFeatures.isEnabled) else {"),
        ] {
            let at = try XCTUnwrap(store.range(of: entry), entry)
            let body = store[at.upperBound...]
            let checkAt = try XCTUnwrap(body.range(of: check), entry)
            let reopen = try XCTUnwrap(body.range(of: "composeRequest = p.restoredCompose"), entry)
            XCTAssertLessThan(checkAt.lowerBound, reopen.lowerBound, entry)
        }
        let now = try XCTUnwrap(store.range(of: "func sendScheduledNow(_ s: ScheduledSend) {"))
        let nowBody = store[now.upperBound...]
        XCTAssertLessThan(try XCTUnwrap(nowBody.range(of: "guard reopensInCompose(p) else {")).lowerBound,
                          try XCTUnwrap(nowBody.range(of: "queueSend(p)")).lowerBound)
        XCTAssertTrue(store.contains("composeIsOpen: composeRequest != nil || !reopensInCompose(p),"),
                      "the scheduled sweep holds it rather than restoring it")
    }

    /// A card whose encrypted text could not be saved on this Mac is not
    /// replaced: a new compose, undo, or a failed send's restore leave it
    /// in place.
    func testACardWithUnsavedEncryptedTextIsNotReplaced() throws {
        let store = try ForkIdentityTests.repoFile("Sources/DreaMail/App/MailStore.swift")
        let open = try XCTUnwrap(store.range(of: "func openCompose(_ request: ComposeRequest,"))
        let openBody = store[open.upperBound...]
        XCTAssertLessThan(try XCTUnwrap(openBody.range(of: "guard composeMayBeReplaced(by: request.id) else { return }")).lowerBound,
                          try XCTUnwrap(openBody.range(of: "composeRequest = req")).lowerBound)
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/App/MailStore+Compose.swift")
        // Undo never sends: with such a card open, the undone message waits
        // and comes back when the card closes.
        let undo = try XCTUnwrap(compose.range(of: "func cancelPendingSend() {"))
        let undoBody = compose[undo.upperBound...]
        let take = try XCTUnwrap(undoBody.range(of: "guard let p = takePendingSend() else { return }"))
        let wait = try XCTUnwrap(undoBody.range(of: "if composeHoldsUnsavedEncryptedText {\n            undoneSendsWaiting.append(p)"))
        let reopen = try XCTUnwrap(undoBody.range(of: "composeRequest = p.restoredCompose"))
        XCTAssertLessThan(take.lowerBound, wait.lowerBound)
        XCTAssertLessThan(wait.lowerBound, reopen.lowerBound)
        // A failed send with such a card open waits the same way.
        let failed = try XCTUnwrap(compose.range(of: "private func restoreFailedSend("))
        XCTAssertTrue(compose[failed.upperBound...].prefix(900).contains("if composeHoldsUnsavedEncryptedText {\n            undoneSendsWaiting.append(p)"))
        // A mailto waits too.
        let mailto = try XCTUnwrap(store.range(of: "private func presentMailtoCompose("))
        XCTAssertTrue(store[mailto.upperBound...].prefix(400).contains("guard composeMayBeReplaced() else {\n            pendingMailto = mail"))
        let clear = try XCTUnwrap(store.range(of: "func clearComposeRequest() {"))
        XCTAssertTrue(store[clear.upperBound...].prefix(500).contains("composeRequest = undoneSendsWaiting.removeFirst().restoredCompose"))
        let view = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        // Only a card whose encrypted text could not be saved on this Mac.
        XCTAssertTrue(view.contains("encryptsOutgoing && hasContent && !didFinish && (store.demoMode || draftStatus == .failed)"))
        XCTAssertTrue(view.contains(".onChange(of: holdsUnsavedEncryptedText, initial: true)"))
    }

    func testTheSendersOwnAddressUsesTheIdentityKey() async throws {
        let ownSecond = FakeOpenPGPEngine.key("A2A2 0000 TEST ONLY 0000 A2A2", ["Alice <alice@example.org>"])
        let f = try await makeFixture(stored: [FakeOpenPGPEngine.alice, ownSecond, Self.bob])
        let readiness = await f.center.encryptionReadiness(accountId: account, address: account,
                                                           recipients: ["bob@example.net", "alice@example.org"])
        XCTAssertEqual(readiness?.recipients.map(\.state), [.ready(Self.bob.key), .ready(alice)],
                       "two own keys name the address; the identity's is used")
        XCTAssertEqual(readiness?.isReady, true)
    }

    /// With Encrypt and Sign off the message is built exactly as before.
    func testSwitchedOffThePlainMessageIsUnchanged() {
        let e = envelope(cc: "")
        let c = MIMEBuilder.Content(bodyText: "Hi Bob\n")
        let plain = MIMEBuilder.build(e, c)
        XCTAssertEqual(plain, MIMEBuilder.build(from: e.from, to: e.to, subject: e.subject,
                                                bodyText: c.bodyText, messageId: e.messageId))
        XCTAssertEqual(PGPComposeSigning.outgoingRaw(signed: nil) { plain }, plain)
        XCTAssertFalse(PGPComposeEncryption.isEncrypted(raw: plain))
    }

    // MARK: - Size (analysis 5.3)

    /// One attachment of `bytes` bytes.
    private func content(attachmentBytes: Int) -> MIMEBuilder.Content {
        MIMEBuilder.Content(bodyText: "The plan\n", bodyHTML: nil, attachments: [
            .init(filename: "plan.bin", mimeType: "application/octet-stream",
                  data: Data(repeating: 0x41, count: attachmentBytes))])
    }

    /// 19 MiB of files: 27 MB as base64 inside the entity, over 35 MB
    /// once armored (it would fit signed only). Refused before anything is encrypted, and the text
    /// says the limit; it never offers Drive or a send in cleartext.
    func testArmorGrowthOverGmailsLimitIsRefusedBeforeEncrypting() async throws {
        let f = try await makeFixture()
        let big = content(attachmentBytes: 19 * 1024 * 1024)
        do {
            _ = try await f.center.encryptedMessage(envelope(), big, accountId: account, address: account,
                                                    sign: true, passphrase: pw)
            XCTFail("expected a refusal")
        } catch {
            guard case .tooLarge(let bytes, let encrypted)? = error as? PGPMessageSizeError else {
                return XCTFail("\(error)")
            }
            XCTAssertTrue(encrypted)
            XCTAssertGreaterThan(bytes, PGPMessageSize.gmailLimitBytes)
            let text = PGPComposeEncryption.message(for: error, signing: true)
            XCTAssertTrue(text.contains("with encryption the message is about 37.5 MB, over Gmail’s 35 MB message size limit"), text)
            XCTAssertTrue(text.hasSuffix("The message was not sent."), text)
            XCTAssertFalse(text.contains("Drive"), text)
        }
        XCTAssertEqual(encryptionCalls(f.engine), [], "nothing is encrypted")
    }

    /// The message as it goes out is checked too: a ciphertext whose
    /// armor puts the message over the limit is not handed back.
    func testAnEncryptedMessageOverTheLimitIsNotReturned() async throws {
        let f = try await makeFixture()
        let line = String(repeating: "A", count: 64)
        let lines = Array(repeating: line, count: PGPMessageSize.gmailLimitBytes / 65 + 1)
        let armored = Data(("-----BEGIN PGP MESSAGE-----\n\n" + lines.joined(separator: "\n")
                            + "\n-----END PGP MESSAGE-----\n").utf8)
        f.engine.encryptedFor = { request in
            .success(PGPEncryptedMessage(armored: armored, plan: Self.plan(request)))
        }
        do {
            _ = try await encrypt(f)
            XCTFail("expected a refusal")
        } catch {
            guard case .tooLarge(let bytes, true)? = error as? PGPMessageSizeError else {
                return XCTFail("\(error)")
            }
            XCTAssertGreaterThan(bytes, PGPMessageSize.gmailLimitBytes)
        }
        XCTAssertEqual(encryptionCalls(f.engine).count, 1)
    }

    /// Within the limit nothing changes: 1 MiB of files is encrypted.
    func testAMessageWithinTheLimitIsEncrypted() async throws {
        let f = try await makeFixture()
        let raw = try await f.center.encryptedMessage(envelope(), content(attachmentBytes: 1024 * 1024),
                                                      accountId: account, address: account,
                                                      sign: false, passphrase: nil)
        XCTAssertTrue(PGPComposeEncryption.isEncrypted(raw: raw))
        XCTAssertLessThanOrEqual(raw.count, PGPMessageSize.gmailLimitBytes)
    }
}
