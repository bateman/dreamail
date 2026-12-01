import XCTest
import GRDB

/// The app's OpenPGP center (step 4B): off, it reads, fetches and stores
/// nothing; on, it checks a candidate message once, keeps the result in
/// memory, asks for a passphrase, and keeps remote content blocked until a
/// message is known.
@MainActor
final class PGPCenterTests: XCTestCase {

    private func makeCenter(enabled: Bool, engine: FakeOpenPGPEngine = FakeOpenPGPEngine(),
                            defaults: UserDefaults = .standard) throws -> PGPCenter {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        return PGPCenter(database: q, enabled: enabled, secrets: MemorySecretKeys(), defaults: defaults,
                         makeEngine: { _ in engine },
                  forgetSendPermission: { _ in })
    }

    private func message(_ gmailId: String = "m1", body: String = "") -> Message {
        Message(id: "a@x.com:\(gmailId)", accountId: "a@x.com", gmailId: gmailId, threadId: "a@x.com:t1",
                fromHeader: "Alice Example <alice@example.org>", toHeader: "a@x.com", ccHeader: "",
                subject: "Hi", date: Date(timeIntervalSince1970: 1_800_000_000),
                snippet: "", bodyText: body, bodyHTML: nil,
                messageIdHeader: "<m1@y.com>", referencesHeader: "", labelIds: "INBOX",
                isUnread: false, hasAttachment: true)
    }

    private let signatureAttachment = [AttachmentRow(
        id: nil, messageId: "a@x.com:m1", gmailAttachmentId: "x", filename: "signature.asc",
        mimeType: "application/pgp-signature", size: 1)]

    /// Raw messages handed out, with a count of requests.
    private final class RawSource: @unchecked Sendable {
        private let lock = NSLock()
        private let raw: Data
        private var asked: [String] = []
        init(_ raw: Data) { self.raw = raw }
        var requests: [String] {
            lock.lock(); defer { lock.unlock() }
            return asked
        }
        func fetch(_ id: String) async throws -> Data {
            lock.withLock { asked.append(id) }
            return raw
        }
    }

    func testSwitchedOffNothingIsFetchedReadOrStored() async throws {
        let engine = FakeOpenPGPEngine()
        let center = try makeCenter(enabled: false, engine: engine)
        let source = RawSource(PGPCorpus.crlf(PGPCorpus.signedSimple()))
        await center.check(message(), attachments: signatureAttachment, fetchRaw: source.fetch)
        await center.check(message(), attachments: signatureAttachment, fetchRaw: source.fetch,
                           decryptPart: true)
        XCTAssertEqual(source.requests, [])
        XCTAssertEqual(center.readings, [:])
        XCTAssertFalse(center.blocksRemoteContent(message(), candidate: true))
        let keys = try await center.keys(accountId: "a@x.com")
        XCTAssertEqual(keys, [])
        do {
            _ = try await center.importKeys(Data("k".utf8), accountId: "a@x.com", secret: false)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? PGPEngineError, .unavailable)
        }
        center.unlock(accountId: "a@x.com", passphrase: "pw")
        XCTAssertNil(center.passphrases.passphrase(accountId: "a@x.com"))
        do {
            try await center.delete(FakeOpenPGPEngine.alice.key, accountId: "a@x.com")
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? PGPEngineError, .unavailable)
        }
        XCTAssertFalse(center.isCandidate(message(), attachments: signatureAttachment))
        XCTAssertEqual(engine.calls, [])
    }

    func testACandidateIsCheckedOnceAndRemoteContentWaitsForIt() async throws {
        let engine = FakeOpenPGPEngine()
        engine.detachedResults[PGPCorpus.signedPartCanonical] = [.good(signer: FakeOpenPGPEngine.alice)]
        let center = try makeCenter(enabled: true, engine: engine)
        let source = RawSource(PGPCorpus.crlf(PGPCorpus.signedSimple()))

        XCTAssertTrue(center.blocksRemoteContent(message(), candidate: true), "not checked yet")
        XCTAssertFalse(center.blocksRemoteContent(message(), candidate: false))

        await center.check(message(), attachments: signatureAttachment, fetchRaw: source.fetch)
        await center.check(message(), attachments: signatureAttachment, fetchRaw: source.fetch)
        XCTAssertEqual(source.requests, ["m1"], "one raw fetch per message")
        let reading = try XCTUnwrap(center.readings["a@x.com:m1"])
        XCTAssertEqual(reading.indicator.reason, .signed(address: "alice@example.org"))
        XCTAssertTrue(center.blocksRemoteContent(message(), candidate: true),
                      "good signature: nothing unsigned (remote images) under the signed mark")

        // Not a candidate: no request at all.
        await center.check(message("m2", body: "hello"), attachments: [], fetchRaw: source.fetch)
        XCTAssertEqual(source.requests, ["m1"])
    }

    func testAMessageWithoutOpenPGPStructureIsShownAsUsual() async throws {
        let center = try makeCenter(enabled: true)
        let source = RawSource(PGPCorpus.crlf(PGPCorpus.keyAttachment))
        await center.check(message(), attachments: signatureAttachment, fetchRaw: source.fetch)
        XCTAssertNil(center.readings["a@x.com:m1"])
        XCTAssertTrue(center.plain.contains("a@x.com:m1"))
        XCTAssertFalse(center.blocksRemoteContent(message(), candidate: true))
    }

    func testEncryptedMailAsksForThePassphraseAndKeepsItInMemory() async throws {
        let engine = FakeOpenPGPEngine()
        engine.decryption = .failure(.passphraseRequired)
        let center = try makeCenter(enabled: true, engine: engine)
        let source = RawSource(PGPCorpus.crlf(PGPCorpus.encrypted))
        let encrypted = [AttachmentRow(id: nil, messageId: "a@x.com:m1", gmailAttachmentId: "x",
                                       filename: "encrypted.asc", mimeType: "application/octet-stream",
                                       size: 1)]

        await center.check(message(), attachments: encrypted, fetchRaw: source.fetch)
        XCTAssertEqual(center.readings["a@x.com:m1"]?.body, .notice(.passphraseRequired))
        XCTAssertTrue(center.blocksRemoteContent(message(), candidate: true))
        XCTAssertFalse(center.wrongPassphrase.contains("a@x.com"), "nothing was typed yet")

        center.unlock(accountId: "a@x.com", passphrase: "wrong")
        XCTAssertNil(center.readings["a@x.com:m1"], "checked again with the passphrase")
        await center.check(message(), attachments: encrypted, fetchRaw: source.fetch)
        XCTAssertTrue(center.wrongPassphrase.contains("a@x.com"))

        engine.decryption = .success(PGPDecryptionResult(
            plaintext: Data("Content-Type: text/plain\r\n\r\nthe plan".utf8), signatures: []))
        center.unlock(accountId: "a@x.com", passphrase: "right")
        await center.check(message(), attachments: encrypted, fetchRaw: source.fetch)
        XCTAssertEqual(center.readings["a@x.com:m1"]?.body, .text("the plan"))
        XCTAssertFalse(center.wrongPassphrase.contains("a@x.com"))
        XCTAssertEqual(center.passphrases.passphrase(accountId: "a@x.com"), Data("right".utf8))

        center.forget(accountId: "a@x.com")
        XCTAssertNil(center.passphrases.passphrase(accountId: "a@x.com"))
        XCTAssertEqual(center.readings, [:])
    }

    func testChangingKeysDropsTheResultsOfThatAccount() async throws {
        let engine = FakeOpenPGPEngine()
        engine.detachedResults[PGPCorpus.signedPartCanonical] = [.good(signer: FakeOpenPGPEngine.alice)]
        engine.importable = [FakeOpenPGPEngine.alice]
        let center = try makeCenter(enabled: true, engine: engine)
        let source = RawSource(PGPCorpus.crlf(PGPCorpus.signedSimple()))
        await center.check(message(), attachments: signatureAttachment, fetchRaw: source.fetch)
        XCTAssertNotNil(center.readings["a@x.com:m1"])
        let revision = center.keysRevision
        _ = try await center.importKeys(Data("k".utf8), accountId: "a@x.com", secret: false)
        XCTAssertNil(center.readings["a@x.com:m1"])
        XCTAssertNotEqual(center.keysRevision, revision)
    }

    // MARK: - Review round 1

    /// R1 and S2: a file is inspected, not stored, and bounded.
    func testInspectStoresNothingAndKeyFilesAreBounded() async throws {
        let engine = FakeOpenPGPEngine()
        engine.importable = [FakeOpenPGPEngine.alice]
        let center = try makeCenter(enabled: true, engine: engine)
        let keys = try await center.inspect(Data("k".utf8), accountId: "a@x.com")
        XCTAssertEqual(keys, [FakeOpenPGPEngine.alice])
        XCTAssertEqual(engine.calls, [.inspectKeys(Data("k".utf8))], "nothing is imported")

        for (data, count) in [(Data(count: PGPCenter.maxKeyFileBytes + 1), 1),
                              (Data("k".utf8), PGPCenter.maxKeysPerFile + 1)] {
            engine.importable = (0..<count).map { FakeOpenPGPEngine.key(String(format: "%08X", $0), []) }
            for secret in [false, true] {
                do {
                    _ = try await center.importKeys(data, accountId: "a@x.com", secret: secret)
                    XCTFail("expected a refusal")
                } catch {
                    XCTAssertEqual(error as? PGPEngineError, .tooLarge)
                }
            }
        }
        XCTAssertFalse(engine.calls.contains { if case .importKeys = $0 { return true }; return false })
        XCTAssertFalse(engine.calls.contains { if case .importSecretKeys = $0 { return true }; return false })
    }

    /// The owner's report: a secret-key backup that went through the public
    /// import kept only the public half and said "Imported 1 key". A file
    /// holding a secret key is refused as a public import, before anything
    /// is stored.
    func testASecretKeyFileIsRefusedAsAPublicImport() async throws {
        let engine = FakeOpenPGPEngine()
        engine.importable = [FakeOpenPGPEngine.alice]
        let center = try makeCenter(enabled: true, engine: engine)
        // An armor header only, no key material.
        let backup = Data(("-----BEGIN PGP " + "PRIVATE KEY BLOCK-----\n\n=AAAA\n-----END PGP "
                           + "PRIVATE KEY BLOCK-----\n").utf8)
        do {
            _ = try await center.importKeys(backup, accountId: "a@x.com", secret: false)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? PGPKeyImportError, .secretKeyInPublicImport)
        }
        var flagged = FakeOpenPGPEngine.alice
        flagged.hasSecretKey = true
        engine.importable = [flagged]
        do {
            _ = try await center.importKeys(Data("binary".utf8), accountId: "a@x.com", secret: false)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? PGPKeyImportError, .secretKeyInPublicImport)
        }
        XCTAssertFalse(engine.calls.contains { if case .importKeys = $0 { return true }; return false })
    }

    /// A secret import that fails after its certificates were stored (a
    /// Keychain that refuses the secret half) still drops what was read
    /// with the old keys.
    func testAFailedSecretImportStillCountsAsAKeyChange() async throws {
        let engine = FakeOpenPGPEngine()
        engine.importable = [FakeOpenPGPEngine.alice]
        engine.secretImportError = .keysUnavailable
        let center = try makeCenter(enabled: true, engine: engine)
        let revision = center.keysRevision
        do {
            _ = try await center.importKeys(Data("k".utf8), accountId: "a@x.com", secret: true)
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? PGPEngineError, .keysUnavailable)
        }
        XCTAssertNotEqual(center.keysRevision, revision)
    }

    /// The owner's report: "Import your secret key…" imported only the
    /// public half, because the kind was read from the panel's binding,
    /// which SwiftUI clears before the completion runs. The kind and the
    /// account fixed when the panel opened outlive its closing.
    func testTheImportPanelKeepsItsKindAndAccountWhenItCloses() {
        var panel = PGPImportPanel()
        XCTAssertNil(panel.request)
        panel.open(.secretKeys, accountId: "a@x.com")
        XCTAssertTrue(panel.isPresented)
        panel.isPresented = false
        XCTAssertEqual(panel.request, PGPImportPanel.Request(kind: .secretKeys, accountId: "a@x.com"))
        panel.open(.publicKeys, accountId: "b@x.com")
        panel.isPresented = false
        XCTAssertEqual(panel.request, PGPImportPanel.Request(kind: .publicKeys, accountId: "b@x.com"))
    }

    /// R5: the removed account leaves Settings' memory too.
    func testForgettingAnAccountClearsTheSettingsChoice() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "PGPCenterTests-\(UUID().uuidString)"))
        let center = try makeCenter(enabled: false, defaults: defaults)
        defaults.set("b@x.com", forKey: PGPCenter.settingsAccountKey)
        center.forget(accountId: "a@x.com")
        XCTAssertEqual(defaults.string(forKey: PGPCenter.settingsAccountKey), "b@x.com")
        center.forget(accountId: "b@x.com")
        XCTAssertNil(defaults.string(forKey: PGPCenter.settingsAccountKey))
    }

    /// R5: a removed account's secret keys go, and the launch sweep runs,
    /// whatever the switch says (these take no switch at all).
    func testSecretKeysOfARemovedAccountGoWhateverTheSwitch() async throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        let secrets = MemorySecretKeys()
        let a = PGPSecretKeyOwner(accountId: "a@x.com", key: PGPKeyReference(fingerprint: "AAAA"))
        let b = PGPSecretKeyOwner(accountId: "b@x.com", key: PGPKeyReference(fingerprint: "BBBB"))
        try secrets.setSecretKey(Data("x".utf8), of: a)
        try secrets.setSecretKey(Data("y".utf8), of: b)
        PGPCenter.removeSecretKeys(accountId: "a@x.com", secrets: secrets)
        XCTAssertEqual(Array(secrets.stored.keys), [b])
        await PGPCenter.sweepSecretKeys(database: q, secrets: secrets, environment: [:])
        XCTAssertEqual(secrets.stored, [:], "no row lists b's key")
    }

    /// A fictional mailbox (demo, UI test) lists none of the real keys: the
    /// sweep keeps them all (`make demo` runs the Debug app, its Keychain).
    func testTheLaunchSweepKeepsEveryKeyOverAFictionalMailbox() async throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        let secrets = MemorySecretKeys()
        let a = PGPSecretKeyOwner(accountId: "a@x.com", key: PGPKeyReference(fingerprint: "AAAA"))
        try secrets.setSecretKey(Data("x".utf8), of: a)
        for environment in [["DREAMAIL_DEMO": "1"], ["DREAMAIL_UI_TEST": "1"]] {
            await PGPCenter.sweepSecretKeys(database: q, secrets: secrets, environment: environment)
            XCTAssertEqual(Array(secrets.stored.keys), [a], "\(environment)")
        }
    }

    /// S4: a lock or sleep forgets passphrases and decrypted text.
    func testLockOrSleepForgetsPassphrasesAndReadings() async throws {
        let engine = FakeOpenPGPEngine()
        engine.detachedResults[PGPCorpus.signedPartCanonical] = [.good(signer: FakeOpenPGPEngine.alice)]
        let center = try makeCenter(enabled: true, engine: engine)
        await center.check(message(), attachments: signatureAttachment,
                           fetchRaw: RawSource(PGPCorpus.crlf(PGPCorpus.signedSimple())).fetch)
        center.unlock(accountId: "a@x.com", passphrase: "pw")
        await center.check(message(), attachments: signatureAttachment,
                           fetchRaw: RawSource(PGPCorpus.crlf(PGPCorpus.signedSimple())).fetch)
        XCTAssertNotNil(center.readings["a@x.com:m1"])
        center.lockedOrAsleep()
        XCTAssertNil(center.passphrases.passphrase(accountId: "a@x.com"))
        XCTAssertEqual(center.readings, [:])
    }

    /// The list's seal comes from a verified reading only, keyed by the
    /// message's conversation and date, and goes when readings go.
    func testListSealsFollowTheReadings() async throws {
        let engine = FakeOpenPGPEngine()
        engine.detachedResults[PGPCorpus.signedPartCanonical] = [.good(signer: FakeOpenPGPEngine.alice)]
        let center = try makeCenter(enabled: true, engine: engine)
        XCTAssertEqual(center.listSeals, [:], "nothing before a check")
        await center.check(message(), attachments: signatureAttachment,
                           fetchRaw: RawSource(PGPCorpus.crlf(PGPCorpus.signedSimple())).fetch)
        let key = PGPCenter.ListSealKey(threadId: "a@x.com:t1", date: Date(timeIntervalSince1970: 1_800_000_000),
                                        fromHeader: "Alice Example <alice@example.org>", snippet: "")
        XCTAssertEqual(center.listSeals, [key: "alice@example.org"])
        XCTAssertEqual(key.fromEmail, "alice@example.org")
        center.lockedOrAsleep()
        XCTAssertEqual(center.listSeals, [:])

        // Not bound to the sender the card shows: no seal.
        var other = message()
        other.fromHeader = "Boss <boss@corp.com>"
        await center.check(other, attachments: signatureAttachment,
                           fetchRaw: RawSource(PGPCorpus.crlf(PGPCorpus.signedSimple())).fetch)
        XCTAssertNotNil(center.readings["a@x.com:m1"])
        XCTAssertEqual(center.listSeals, [:])
    }

    /// The row matches the newest message's date, sender and snippet: a
    /// message in the same millisecond from someone else, or with other
    /// text, does not show next to the seal.
    func testTheRowKeyMatchesOnlyTheSameMessage() {
        let date = Date(timeIntervalSince1970: 1_800_000_000.123)
        let sealed = PGPCenter.ListSealKey(threadId: "a@x.com:t1", date: date,
                                           fromHeader: "Alice <Alice@Example.org>", snippet: "Hi")
        func thread(from: String, snippet: String, date: Date = date, id: String = "a@x.com:t1") -> MailThread {
            var t = MailThread(id: id, accountId: "a@x.com", gmailThreadId: "t1", subject: "S",
                               snippet: snippet, fromDisplay: "A", lastDate: date, isUnread: false,
                               isStarred: false, inInbox: true, inTrash: false, labelIds: "INBOX",
                               snoozeUntil: nil, participants: "A", messageCount: 2,
                               hasAttachment: false, reminderAt: nil)
            t.fromEmail = from
            return t
        }
        XCTAssertEqual(PGPCenter.ListSealKey(thread: thread(from: "alice@example.org", snippet: "Hi")), sealed)
        for other in [thread(from: "mallory@evil.example", snippet: "Hi"),
                      thread(from: "alice@example.org", snippet: "Pay now"),
                      thread(from: "alice@example.org", snippet: "Hi", date: date.addingTimeInterval(1)),
                      thread(from: "alice@example.org", snippet: "Hi", id: "b@x.com:t1")] {
            XCTAssertNotEqual(PGPCenter.ListSealKey(thread: other), sealed)
        }
    }

    /// Unknown key or a bad signature: a reading, but no seal.
    func testListSealsNeedAGoodSignature() async throws {
        for result in [PGPSignatureResult.unknownKey(keyID: "0x1234"), .bad] {
            let engine = FakeOpenPGPEngine()
            engine.detachedResults[PGPCorpus.signedPartCanonical] = [result]
            let center = try makeCenter(enabled: true, engine: engine)
            await center.check(message(), attachments: signatureAttachment,
                               fetchRaw: RawSource(PGPCorpus.crlf(PGPCorpus.signedSimple())).fetch)
            XCTAssertNotNil(center.readings["a@x.com:m1"], "\(result)")
            XCTAssertEqual(center.listSeals, [:], "\(result)")
        }
    }

    /// Keys change: the seal goes with the readings of that account.
    func testListSealsGoWhenKeysChange() async throws {
        let engine = FakeOpenPGPEngine()
        engine.detachedResults[PGPCorpus.signedPartCanonical] = [.good(signer: FakeOpenPGPEngine.alice)]
        engine.importable = [FakeOpenPGPEngine.alice]
        let center = try makeCenter(enabled: true, engine: engine)
        await center.check(message(), attachments: signatureAttachment,
                           fetchRaw: RawSource(PGPCorpus.crlf(PGPCorpus.signedSimple())).fetch)
        XCTAssertFalse(center.listSeals.isEmpty)
        _ = try await center.importKeys(Data("k".utf8), accountId: "a@x.com", secret: false)
        XCTAssertEqual(center.listSeals, [:])
    }

    /// R3, end to end: the card's From decides the signed mark.
    func testASignatureForAnotherAddressThanTheCardShowsIsNotSigned() async throws {
        let engine = FakeOpenPGPEngine()
        engine.detachedResults[PGPCorpus.signedPartCanonical] = [.good(signer: FakeOpenPGPEngine.alice)]
        let center = try makeCenter(enabled: true, engine: engine)
        var shown = message()
        shown.fromHeader = "Boss <boss@corp.com>"
        await center.check(shown, attachments: signatureAttachment,
                           fetchRaw: RawSource(PGPCorpus.crlf(PGPCorpus.signedSimple())).fetch)
        let reading = try XCTUnwrap(center.readings["a@x.com:m1"])
        XCTAssertEqual(reading.indicator.reason, .signerIsNotSender)
        XCTAssertEqual(reading.body, .original)
    }

    // MARK: - Review round 1 (ponytail)

    /// P2: no raw message (offline, a Gmail error): no verdict, remote
    /// content still blocked, and a new try at the next open.
    func testAFailedFetchIsUncheckableAndRetried() async throws {
        let engine = FakeOpenPGPEngine()
        engine.detachedResults[PGPCorpus.signedPartCanonical] = [.good(signer: FakeOpenPGPEngine.alice)]
        let center = try makeCenter(enabled: true, engine: engine)
        var attempts = 0
        let failing: (String) async throws -> Data = { _ in
            attempts += 1
            throw URLError(.notConnectedToInternet)
        }
        await center.check(message(), attachments: signatureAttachment, fetchRaw: failing)
        XCTAssertNil(center.readings["a@x.com:m1"])
        XCTAssertTrue(center.uncheckable.contains("a@x.com:m1"))
        XCTAssertTrue(center.blocksRemoteContent(message(), candidate: true))
        await center.check(message(), attachments: signatureAttachment, fetchRaw: failing)
        XCTAssertEqual(attempts, 2, "tried again")

        await center.check(message(), attachments: signatureAttachment,
                           fetchRaw: RawSource(PGPCorpus.crlf(PGPCorpus.signedSimple())).fetch)
        XCTAssertFalse(center.uncheckable.contains("a@x.com:m1"))
        XCTAssertNotNil(center.readings["a@x.com:m1"])
    }

    /// An engine whose keys cannot be read (a locked Keychain).
    private struct LockedKeysEngine: OpenPGPEngine {
        let error = KeychainError.status(-25308)
        func verifyDetached(signedData: Data, signature: Data) async throws -> [PGPSignatureResult] { throw error }
        func verifyCleartext(_ message: Data) async throws -> PGPCleartextResult { throw error }
        func decrypt(_ message: Data) async throws -> PGPDecryptionResult { throw error }
        func inspectKeys(_ data: Data) async throws -> [PGPKeySummary] { throw error }
        func importKeys(_ data: Data) async throws -> [PGPKeySummary] { throw error }
        func importSecretKeys(_ data: Data) async throws -> [PGPKeySummary] { throw error }
        func keys() async throws -> [PGPKeySummary] { throw error }
        func deleteKey(_ key: PGPKeyReference) async throws { throw error }
        func capabilities() async throws -> PGPCapabilities { throw error }
        func generateKey(_ request: PGPKeyGenerationRequest, passphrase: Data) async throws -> PGPGeneratedKey {
            throw error
        }
        func signDetached(_ data: Data, signer: PGPKeyReference) async throws -> PGPDetachedSignature { throw error }
        func planEncryption(_ request: PGPEncryptionRequest) async throws -> PGPEncryptionPlan { throw error }
        func encrypt(_ data: Data, _ request: PGPEncryptionRequest) async throws -> PGPEncryptedMessage { throw error }
        func signEncrypt(_ data: Data, _ request: PGPEncryptionRequest) async throws -> PGPEncryptedMessage {
            throw error
        }
    }

    /// P1: unreadable keys are not the engine's verdict: nothing is cached
    /// as damaged, and the next open tries again.
    func testUnreadableKeysAreNotADamagedMessage() async throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        let center = PGPCenter(database: q, enabled: true, secrets: MemorySecretKeys(),
                               makeEngine: { _ in LockedKeysEngine() },
                  forgetSendPermission: { _ in })
        let encrypted = [AttachmentRow(id: nil, messageId: "a@x.com:m1", gmailAttachmentId: "x",
                                       filename: "encrypted.asc", mimeType: "application/octet-stream",
                                       size: 1)]
        for (raw, attachments) in [(PGPCorpus.signedSimple(), signatureAttachment),
                                   (PGPCorpus.encrypted, encrypted)] {
            let source = RawSource(PGPCorpus.crlf(raw))
            await center.check(message(), attachments: attachments, fetchRaw: source.fetch)
            XCTAssertNil(center.readings["a@x.com:m1"])
            XCTAssertTrue(center.uncheckable.contains("a@x.com:m1"))
            await center.check(message(), attachments: attachments, fetchRaw: source.fetch)
            XCTAssertEqual(source.requests.count, 2, "tried again")
        }
    }

    /// P3: the body scan runs once per message, not on every render.
    func testCandidateScanIsMemoised() throws {
        let center = try makeCenter(enabled: true)
        XCTAssertTrue(center.isCandidate(message(), attachments: signatureAttachment))
        XCTAssertFalse(center.isCandidate(message("m2", body: "plain"), attachments: []))
        XCTAssertTrue(center.isCandidate(message("m3", body: "-----BEGIN PGP SIGNED MESSAGE-----"), attachments: []))
    }

    /// P7: dropping readings for a key change bumps the generation the
    /// cards check again on; eviction does not.
    func testGenerationMovesOnlyWhenReadingsAreDroppedOnPurpose() async throws {
        let engine = FakeOpenPGPEngine()
        engine.importable = [FakeOpenPGPEngine.alice]
        let center = try makeCenter(enabled: true, engine: engine)
        let before = center.generation
        await center.check(message(), attachments: signatureAttachment,
                           fetchRaw: RawSource(PGPCorpus.crlf(PGPCorpus.signedSimple())).fetch)
        XCTAssertEqual(center.generation, before)
        _ = try await center.importKeys(Data("k".utf8), accountId: "a@x.com", secret: false)
        XCTAssertNotEqual(center.generation, before)
    }

    // MARK: - Review round 2

    /// Opens once; every `wait` before or after returns then.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var opened = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            await withCheckedContinuation { continuation in
                lock.lock()
                if opened { lock.unlock(); continuation.resume() } else { waiting.append(continuation); lock.unlock() }
            }
        }
        func open() {
            lock.lock(); opened = true; let all = waiting; waiting = []; lock.unlock()
            all.forEach { $0.resume() }
        }
    }

    /// Decrypts the first time only after `release` opens, then answers
    /// that the key is locked.
    private final class SuspendingEngine: OpenPGPEngine, @unchecked Sendable {
        let started = Gate(), release = Gate()
        private let lock = NSLock()
        private var calls = 0
        var decryptCalls: Int { lock.lock(); defer { lock.unlock() }; return calls }
        func decrypt(_ message: Data) async throws -> PGPDecryptionResult {
            let first: Bool = { lock.lock(); defer { lock.unlock() }; calls += 1; return calls == 1 }()
            guard first else { throw PGPEngineError.passphraseRequired }
            started.open()
            await release.wait()
            return PGPDecryptionResult(plaintext: Data("Content-Type: text/plain\r\n\r\nsecret".utf8), signatures: [])
        }
        func verifyDetached(signedData: Data, signature: Data) async throws -> [PGPSignatureResult] { [] }
        func verifyCleartext(_ message: Data) async throws -> PGPCleartextResult { throw PGPEngineError.malformed }
        func inspectKeys(_ data: Data) async throws -> [PGPKeySummary] { [] }
        func importKeys(_ data: Data) async throws -> [PGPKeySummary] { [] }
        func importSecretKeys(_ data: Data) async throws -> [PGPKeySummary] { [] }
        func keys() async throws -> [PGPKeySummary] { [] }
        func deleteKey(_ key: PGPKeyReference) async throws {}
        func capabilities() async throws -> PGPCapabilities { throw PGPOutboundError.unavailable }
        func generateKey(_ request: PGPKeyGenerationRequest, passphrase: Data) async throws -> PGPGeneratedKey {
            throw PGPOutboundError.unavailable
        }
        func signDetached(_ data: Data, signer: PGPKeyReference) async throws -> PGPDetachedSignature {
            throw PGPOutboundError.unavailable
        }
        func planEncryption(_ request: PGPEncryptionRequest) async throws -> PGPEncryptionPlan {
            throw PGPOutboundError.unavailable
        }
        func encrypt(_ data: Data, _ request: PGPEncryptionRequest) async throws -> PGPEncryptedMessage {
            throw PGPOutboundError.unavailable
        }
        func signEncrypt(_ data: Data, _ request: PGPEncryptionRequest) async throws -> PGPEncryptedMessage {
            throw PGPOutboundError.unavailable
        }
    }

    /// A check in flight when the screen locks never stores what it
    /// decrypted before the lock: it runs again with what holds now.
    func testACheckInFlightDoesNotOutliveALock() async throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        let engine = SuspendingEngine()
        let center = PGPCenter(database: q, enabled: true, secrets: MemorySecretKeys(),
                               makeEngine: { _ in engine },
                  forgetSendPermission: { _ in })
        let encrypted = [AttachmentRow(id: nil, messageId: "a@x.com:m1", gmailAttachmentId: "x",
                                       filename: "encrypted.asc", mimeType: "application/octet-stream",
                                       size: 1)]
        let source = RawSource(PGPCorpus.crlf(PGPCorpus.encrypted))
        let check = Task { await center.check(message(), attachments: encrypted, fetchRaw: source.fetch) }
        await engine.started.wait()
        center.lockedOrAsleep()
        engine.release.open()
        await check.value
        XCTAssertEqual(engine.decryptCalls, 2, "checked again after the lock")
        XCTAssertEqual(center.readings["a@x.com:m1"]?.body, .notice(.passphraseRequired),
                       "the text decrypted before the lock is not kept")
    }
}
