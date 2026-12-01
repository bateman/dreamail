import XCTest
import GRDB

/// Signing in compose (DEC-097, plan item 6): the message is signed with
/// the From address's key before it is queued, reads back as signed by the
/// receiving code, keeps the signed bytes in the send queue (v74), never
/// goes out unsigned after an error, and the passphrase stays in memory for
/// five minutes from last use only.
@MainActor
final class PGPComposeSigningTests: XCTestCase {

    private let account = "alice@example.org"
    private let alice = FakeOpenPGPEngine.alice.key
    private let pw = Data("correct horse".utf8)

    /// Seconds since an arbitrary start, moved by hand.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds: TimeInterval = 1_800_000_000
        var now: Date { lock.withLock { Date(timeIntervalSince1970: seconds) } }
        func advance(_ by: TimeInterval) { lock.withLock { seconds += by } }
    }

    /// The stores the center handed to the engine, to look into after.
    private final class Stores: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [any PGPKeyStore] = []
        var handed: [any PGPKeyStore] { lock.withLock { all } }
        func add(_ store: any PGPKeyStore) { lock.withLock { all.append(store) } }
    }

    private struct Fixture {
        let center: PGPCenter
        let engine: FakeOpenPGPEngine
        let clock: Clock
        let stores: Stores
        let db: DatabaseQueue
    }

    private func makeFixture(enabled: Bool = true, withKey: Bool = true) async throws -> Fixture {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        try await q.write { db in
            try Account(id: self.account, displayName: "Alice", historyId: nil, lastSyncAt: nil,
                        senderName: "").insert(db)
        }
        let secrets = MemorySecretKeys()
        if withKey {
            let key = PGPGeneratedKey(summary: FakeOpenPGPEngine.alice, profile: .modern,
                                      publicKey: Data("CERT\n".utf8), secretKey: Data("SECRET\n".utf8),
                                      revocation: Data("REVOCATION\n".utf8))
            try await DatabasePGPKeyStore(accountId: account, database: q, secrets: secrets,
                                          passphrases: PGPPassphrases())
                .addGeneratedKey(key, address: account)
        }
        let engine = FakeOpenPGPEngine()
        engine.signature = .success(PGPDetachedSignature(armored: PGPCorpus.lf(PGPCorpus.fakeSignature),
                                                         hash: .sha256))
        let clock = Clock()
        let stores = Stores()
        let center = PGPCenter(database: q, enabled: enabled, secrets: secrets,
                               signingPassphrases: PGPSigningPassphrases(now: { clock.now }),
                               makeEngine: { store in stores.add(store); return engine },
                  forgetSendPermission: { _ in })
        return Fixture(center: center, engine: engine, clock: clock, stores: stores, db: q)
    }

    private var envelope: MIMEBuilder.Envelope {
        MIMEBuilder.Envelope(from: "Alice Example <alice@example.org>", to: "bob@example.net",
                             subject: "Hello", messageId: "<1@example.org>")
    }

    private var content: MIMEBuilder.Content {
        MIMEBuilder.Content(bodyText: "Hi Bob\n", bodyHTML: "<p>Hi Bob</p>",
                            attachments: [.init(filename: "notes.txt", mimeType: "text/plain",
                                                data: Data("n".utf8))])
    }

    private func sign(_ f: Fixture, passphrase: Data?,
                      content: MIMEBuilder.Content? = nil) async throws -> Data {
        try await f.center.signedMessage(envelope, content ?? self.content, accountId: account,
                                         address: account, passphrase: passphrase)
    }

    private func signedBytes(_ engine: FakeOpenPGPEngine) -> [Data] {
        engine.calls.compactMap {
            if case .signDetached(let data, _) = $0 { return data }
            return nil
        }
    }

    private func assertFails(_ expected: PGPOutboundError, _ body: () async throws -> Data,
                             file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? PGPOutboundError, expected, file: file, line: line)
        }
    }

    // MARK: - Sign → verify

    func testTheSignedMessageVerifiesWithTheReceivingCode() async throws {
        let f = try await makeFixture()
        let raw = try await sign(f, passphrase: pw)

        let signed = try XCTUnwrap(signedBytes(f.engine).first)
        XCTAssertEqual(f.engine.calls, [.signDetached(signed, signer: alice)])
        XCTAssertTrue(PGPMIMEBuilder.isTransportSafe(signed))
        let root = RawMIME.parse(raw)
        XCTAssertTrue(root.header("content-type")?.contains("micalg=pgp-sha256") ?? false)
        XCTAssertEqual(root.header("message-id"), "<1@example.org>")
        XCTAssertEqual(PGPInspection.findings(inRaw: raw, enabled: true),
                       [PGPLocatedFinding(.mimeSigned, path: [])])

        let reader = FakeOpenPGPEngine()
        reader.detachedResults[signed] = [.good(signer: FakeOpenPGPEngine.alice)]
        let checked = await PGPInspection.security(ofRaw: raw, engine: reader, enabled: true)
        let result = try XCTUnwrap(checked)
        XCTAssertEqual(PGPSecurityRules.indicator(for: result).reason, .signed(address: "alice@example.org"))
        XCTAssertTrue(PGPSecurityRules.indicator(for: result).showsSignedMark)
        XCTAssertEqual(result.signedContent, signed, "the bytes sent are the bytes signed")
    }

    // MARK: - No key, switch off, errors: nothing comes out

    func testSwitchedOffNothingIsSignedOrLookedUp() async throws {
        let f = try await makeFixture(enabled: false)
        let key = await f.center.signingKey(accountId: account, address: account)
        XCTAssertNil(key)
        XCTAssertFalse(f.center.hasSigningPassphrase(accountId: account, key: alice))
        await assertFails(.unavailable) { try await self.sign(f, passphrase: self.pw) }
        XCTAssertEqual(f.engine.calls, [])
    }

    func testAnAddressWithoutAKeyIsRefusedBeforeTheEngine() async throws {
        let f = try await makeFixture(withKey: false)
        let key = await f.center.signingKey(accountId: account, address: account)
        XCTAssertNil(key)
        await assertFails(.noSecretKey) { try await self.sign(f, passphrase: self.pw) }
        XCTAssertEqual(f.engine.calls, [])
        XCTAssertEqual(PGPComposeSigning.message(for: PGPOutboundError.noSecretKey),
                       "There’s no OpenPGP key to sign with for this address. The message was not sent.")
    }

    func testTheIdentitysKeyIsFoundByNormalizedAddress() async throws {
        let f = try await makeFixture()
        let key = await f.center.signingKey(accountId: account, address: " Alice@Example.org ")
        XCTAssertEqual(key, alice)
        let other = await f.center.signingKey(accountId: account, address: "alias@example.org")
        XCTAssertNil(other)
    }

    func testEngineErrorsThrowWithNoMessage() async throws {
        for error in [PGPOutboundError.keyExpired, .keyRevoked, .policyViolation, .noSigningKey,
                      .internalFailure, .tooLarge, .keysUnavailable] {
            let f = try await makeFixture()
            f.engine.signature = .failure(error)
            await assertFails(error) { try await self.sign(f, passphrase: self.pw) }
            XCTAssertFalse(PGPComposeSigning.asksForPassphrase(error))
            XCTAssertTrue(PGPComposeSigning.message(for: error).hasSuffix("The message was not sent."), "\(error)")
            XCTAssertFalse(f.center.hasSigningPassphrase(accountId: account, key: alice),
                           "a passphrase that signed nothing is not remembered")
        }
    }

    func testAnEntityThatCannotTravelUnchangedIsNotSigned() async throws {
        let f = try await makeFixture()
        let odd = MIMEBuilder.Content(bodyText: "Hi", attachments: [
            .init(filename: "a.bin", mimeType: "application/x-é", data: Data("x".utf8))])
        do {
            _ = try await sign(f, passphrase: pw, content: odd)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? PGPMIMEBuilder.BuildError, .entityNotTransportSafe)
            XCTAssertTrue(PGPComposeSigning.message(for: error).contains("can’t be carried unchanged"))
        }
        XCTAssertEqual(f.engine.calls, [])
    }

    func testNothingIsWrittenWhileSigning() async throws {
        let f = try await makeFixture()
        f.engine.signature = .failure(.internalFailure)
        _ = try? await sign(f, passphrase: pw)
        f.engine.signature = .success(PGPDetachedSignature(armored: PGPCorpus.lf(PGPCorpus.fakeSignature),
                                                           hash: .sha256))
        _ = try await sign(f, passphrase: pw)
        // Undo before the window ends leaves nothing behind: signing stores
        // nothing, the queue row is the caller's (and only on schedule).
        let queued = try await f.db.read { try ScheduledSend.fetchCount($0) }
        XCTAssertEqual(queued, 0)
    }

    // MARK: - Passphrase: five minutes, memory only

    func testThePassphraseIsRememberedFiveMinutesFromLastUse() async throws {
        let f = try await makeFixture()
        await assertFails(.passphraseRequired) { try await self.sign(f, passphrase: nil) }
        XCTAssertEqual(f.engine.calls, [], "no passphrase, no engine call")

        _ = try await sign(f, passphrase: pw)
        XCTAssertTrue(f.center.hasSigningPassphrase(accountId: account, key: alice))
        f.clock.advance(4 * 60)
        _ = try await sign(f, passphrase: nil)
        f.clock.advance(4 * 60)
        _ = try await sign(f, passphrase: nil)
        XCTAssertEqual(signedBytes(f.engine).count, 3, "each use starts the five minutes again")

        f.clock.advance(5 * 60)
        XCTAssertFalse(f.center.hasSigningPassphrase(accountId: account, key: alice))
        await assertFails(.passphraseRequired) { try await self.sign(f, passphrase: nil) }
        XCTAssertEqual(signedBytes(f.engine).count, 3)
    }

    func testAWrongPassphraseIsForgottenAndAskedAgain() async throws {
        let f = try await makeFixture()
        _ = try await sign(f, passphrase: pw)
        f.engine.signature = .failure(.badPassphrase)
        await assertFails(.badPassphrase) { try await self.sign(f, passphrase: nil) }
        XCTAssertFalse(f.center.hasSigningPassphrase(accountId: account, key: alice))
        XCTAssertTrue(PGPComposeSigning.asksForPassphrase(PGPOutboundError.badPassphrase))
        XCTAssertEqual(PGPComposeSigning.message(for: PGPOutboundError.badPassphrase),
                       "That passphrase didn’t unlock your key.")
    }

    func testThePassphraseGoesOnLockKeyChangeAndAccountRemoval() async throws {
        let f = try await makeFixture()
        _ = try await sign(f, passphrase: pw)
        f.center.lockedOrAsleep()
        XCTAssertFalse(f.center.hasSigningPassphrase(accountId: account, key: alice))

        _ = try await sign(f, passphrase: pw)
        f.center.forget(accountId: account)
        XCTAssertFalse(f.center.hasSigningPassphrase(accountId: account, key: alice))

        _ = try await sign(f, passphrase: pw)
        try await f.center.delete(alice, accountId: account)
        XCTAssertFalse(f.center.hasSigningPassphrase(accountId: account, key: alice))
    }

    func testThePassphraseIsNotLeftInTheReadingStoreOrTheEngineStore() async throws {
        let f = try await makeFixture()
        _ = try await sign(f, passphrase: pw)
        XCTAssertNil(f.center.passphrases.passphrase(accountId: account),
                     "signing does not unlock reading")
        let handed = try XCTUnwrap(f.stores.handed.last)
        let left = try await handed.passphrase()
        XCTAssertEqual(left, Data(), "the engine's store is emptied after the call")
    }

    func testTheCacheWipesExpiredEntriesAndKeepsAccountsApart() {
        let clock = Clock()
        let cache = PGPSigningPassphrases(now: { clock.now })
        let a = PGPSecretKeyOwner(accountId: "a@example.com", key: alice)
        let b = PGPSecretKeyOwner(accountId: "b@example.com", key: alice)
        cache.set(pw, for: a)
        cache.set(Data("other".utf8), for: b)
        XCTAssertEqual(cache.take(a), pw)
        cache.forget(accountId: "a@example.com")
        XCTAssertNil(cache.take(a))
        XCTAssertEqual(cache.take(b), Data("other".utf8))
        clock.advance(PGPSigningPassphrases.lifetime)
        cache.purgeExpired()
        XCTAssertFalse(cache.has(b))
    }

    /// Wipes waiting to run, by delay.
    private final class Later: @unchecked Sendable {
        private let lock = NSLock()
        private var queued: [(TimeInterval, @Sendable () -> Void)] = []
        var delays: [TimeInterval] { lock.withLock { queued.map(\.0) } }
        func add(_ delay: TimeInterval, _ work: @escaping @Sendable () -> Void) {
            lock.withLock { queued.append((delay, work)) }
        }
        func runAll() {
            let all = lock.withLock { () -> [(TimeInterval, @Sendable () -> Void)] in
                defer { queued = [] }
                return queued
            }
            for (_, work) in all { work() }
        }
    }

    /// A passphrase taken for a signing that then fails (too large, key
    /// expired, entity refused) still leaves memory five minutes on,
    /// without another signing.
    func testATakenPassphraseIsWipedOnTimeEvenWhenSigningFails() async throws {
        let f = try await makeFixture()
        let later = Later()
        let clock = f.clock
        let cache = PGPSigningPassphrases(now: { clock.now }, after: { later.add($0, $1) })
        let center = PGPCenter(database: f.db, enabled: true, secrets: MemorySecretKeys(),
                               signingPassphrases: cache, makeEngine: { _ in f.engine },
                  forgetSendPermission: { _ in })
        let owner = PGPSecretKeyOwner(accountId: account, key: alice)
        cache.set(pw, for: owner)
        later.runAll()
        f.clock.advance(4 * 60)
        f.engine.signature = .failure(.tooLarge)
        do {
            _ = try await center.signedMessage(envelope, content, accountId: account, address: account,
                                               passphrase: nil)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? PGPOutboundError, .tooLarge)
        }
        XCTAssertEqual(later.delays, [PGPSigningPassphrases.lifetime + 1], "the take started a wipe")
        XCTAssertEqual(cache.storedCount, 1)
        f.clock.advance(PGPSigningPassphrases.lifetime + 1)
        later.runAll()
        XCTAssertEqual(cache.storedCount, 0, "wiped by the timer, not by a later read")
    }

    // MARK: - Sign on never sends in cleartext

    func testASignedMessageGoesOutAsSignedAndIsNeverRebuilt() {
        let signed = Data("signed".utf8)
        var built = 0
        let out = PGPComposeSigning.outgoingRaw(signed: signed) { built += 1; return Data("plain".utf8) }
        XCTAssertEqual(out, signed)
        XCTAssertEqual(built, 0)
        XCTAssertEqual(PGPComposeSigning.outgoingRaw(signed: nil) { Data("plain".utf8) }, Data("plain".utf8))
    }

    /// With Sign on, both ways out of the compose window (send and
    /// schedule) go through signing, and only the signed message is queued.
    func testComposeSendsAndSchedulesOnlyTheSignedMessage() throws {
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        XCTAssertTrue(compose.contains("private var protectsOutgoing: Bool { signsOutgoing || encryptsOutgoing }"))
        for kind in [".send", ".schedule(date)"] {
            XCTAssertTrue(compose.contains("if protectsOutgoing { return requestProtection(\(kind)) }"), kind)
        }
        let start = try XCTUnwrap(compose.range(of: "private func finishProtected("))
        let end = try XCTUnwrap(compose.range(of: "private func signPassphraseSheet(", range: start.upperBound..<compose.endIndex))
        let body = String(compose[start.upperBound..<end.lowerBound])
        let signing = try XCTUnwrap(body.range(of: "pending.rawMessage = try await store.signedRawMessage("))
        XCTAssertNotNil(body.range(of: "pending.rawMessage = try await store.encryptedRawMessage("))
        for queued in ["store.queueSend(pending)", "store.scheduleSend(pending,"] {
            let at = try XCTUnwrap(body.range(of: queued), queued)
            XCTAssertLessThan(signing.lowerBound, at.lowerBound, queued)
            XCTAssertEqual(body.components(separatedBy: queued).count, 2, "once, after signing: \(queued)")
        }
        // The catch returns before anything is queued.
        let failure = try XCTUnwrap(body.range(of: "} catch {"))
        let back = try XCTUnwrap(body.range(of: "return\n", range: failure.upperBound..<body.endIndex))
        XCTAssertLessThan(back.lowerBound, try XCTUnwrap(body.range(of: "store.queueSend(pending)")).lowerBound)
    }

    // MARK: - The send queue keeps the signed bytes (v74)

    func testV74AddsTheRawMessageColumn() throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q, upTo: "v73")
        try q.read { XCTAssertFalse(try $0.columns(in: "scheduledSend").map(\.name).contains("rawMessage")) }
        try AppDatabase.migrator.migrate(q)
        try q.read { db in
            XCTAssertTrue(try db.columns(in: "scheduledSend").map(\.name).contains("rawMessage"))
            XCTAssertTrue(try AppDatabase.migrator.hasCompletedMigrations(db))
        }
    }

    func testAScheduledSignedMessageKeepsTheExactSignedBytes() async throws {
        let f = try await makeFixture()
        let raw = try await sign(f, passphrase: pw)
        // `MailStore` is app-only: the row as `PendingSend.scheduled` makes it.
        func row(raw: Data?) -> ScheduledSend {
            ScheduledSend(id: nil, accountId: account, fromEmail: account, toHeader: "bob@example.net",
                          ccHeader: "", bccHeader: "", subject: "Hello", body: "Hi Bob\n",
                          sendAt: Date(timeIntervalSince1970: 1_900_000_000), replyToMessageId: nil,
                          forward: false, replacingDraftId: nil,
                          attachmentsJSON: ScheduledSend.encodeAttachments([]), createdAt: Date(),
                          messageId: "<1@example.org>", signatureStyle: nil, rawMessage: raw)
        }
        let signedRow = row(raw: raw)
        try await f.db.write { db in try signedRow.insert(db) }
        // Later, with the passphrase long forgotten: the row alone carries
        // what goes out.
        f.center.lockedOrAsleep()
        let stored = try await f.db.read { try ScheduledSend.fetchOne($0) }
        XCTAssertEqual(stored?.rawMessage, raw)
        XCTAssertEqual(stored?.messageId, "<1@example.org>")

        // What the send hands to Gmail is the stored signed message as it is.
        XCTAssertEqual(PGPComposeSigning.outgoingRaw(signed: stored?.rawMessage) { Data() }, raw)
        // A row without one (unsigned, or from before v74) reads back nil.
        let plainRow = row(raw: nil)
        try await f.db.write { db in try plainRow.insert(db) }
        let plain = try await f.db.read { try ScheduledSend.filter(Column("rawMessage") == nil).fetchOne($0) }
        XCTAssertNotNil(plain)
    }

    /// With Sign off the message is built exactly as before.
    func testThePlainMessageIsUnchanged() {
        let e = envelope
        // No boundary to draw: the two builds are comparable byte for byte.
        let c = MIMEBuilder.Content(bodyText: "Hi Bob\n")
        XCTAssertEqual(MIMEBuilder.build(e, c),
                       MIMEBuilder.build(from: e.from, to: e.to, subject: e.subject,
                                         bodyText: c.bodyText, messageId: e.messageId))
    }

    // MARK: - Size (analysis 5.3)

    private func content(attachmentBytes: Int) -> MIMEBuilder.Content {
        MIMEBuilder.Content(bodyText: "Hi Bob\n", bodyHTML: nil, attachments: [
            .init(filename: "notes.bin", mimeType: "application/octet-stream",
                  data: Data(repeating: 0x41, count: attachmentBytes))])
    }

    /// 26 MiB of files are 37 MB as base64: over Gmail's 35 MB, refused
    /// before the key is unlocked or the passphrase asked for.
    func testASignedMessageOverGmailsLimitIsRefusedBeforeSigning() async throws {
        let f = try await makeFixture()
        for passphrase in [pw, nil] {
            do {
                _ = try await sign(f, passphrase: passphrase, content: content(attachmentBytes: 26 * 1024 * 1024))
                XCTFail("expected a refusal")
            } catch {
                guard case .tooLarge(let bytes, false)? = error as? PGPMessageSizeError else {
                    return XCTFail("\(error)")
                }
                XCTAssertGreaterThan(bytes, PGPMessageSize.gmailLimitBytes)
                let text = PGPComposeSigning.message(for: error)
                XCTAssertTrue(text.contains("the signed message is about 37.4 MB, over Gmail’s 35 MB message size limit"), text)
                XCTAssertTrue(text.hasSuffix("The message was not sent."), text)
            }
        }
        XCTAssertEqual(f.engine.calls, [], "no key unlocked, nothing signed")
    }

    /// 19 MiB of files fit signed (no armor around the entity), though
    /// they would not fit encrypted.
    func testFilesThatFitSignedAreSigned() async throws {
        let f = try await makeFixture()
        let raw = try await sign(f, passphrase: pw, content: content(attachmentBytes: 19 * 1024 * 1024))
        XCTAssertLessThanOrEqual(raw.count, PGPMessageSize.gmailLimitBytes)
        XCTAssertEqual(signedBytes(f.engine).count, 1)
    }
}
