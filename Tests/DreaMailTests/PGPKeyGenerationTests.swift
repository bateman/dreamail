import XCTest
import GRDB

/// Key generation (DEC-097, plan item 3): a key is made without being
/// stored, kept only once its backup is saved, stored in the Keychain before
/// its row (with the Keychain put back when the row fails), mapped to one
/// sending address (v73), and gone with its account (DEC-019).
@MainActor
final class PGPKeyGenerationTests: XCTestCase {

    private let a = "a@example.com", b = "b@example.com"

    /// Markers, not key material.
    private func generated(_ fingerprint: String = "ABCD0001", address: String = "a@example.com",
                           secret: String? = nil) -> PGPGeneratedKey {
        PGPGeneratedKey(summary: PGPKeySummary(key: PGPKeyReference(fingerprint: fingerprint),
                                               userIDs: ["A <\(address)>"], hasSecretKey: true,
                                               created: nil, expires: nil, validity: .valid),
                        profile: .modern,
                        publicKey: Data("CERT \(fingerprint)\n".utf8),
                        secretKey: Data((secret ?? "SECRET \(fingerprint)").utf8),
                        revocation: Data("""
                            -----BEGIN PGP PUBLIC KEY BLOCK-----

                            REVOCATION \(fingerprint)
                            -----END PGP PUBLIC KEY BLOCK-----

                            """.utf8))
    }

    private func makeDB() throws -> DatabaseQueue {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        try q.write { db in
            for id in [a, b] {
                try Account(id: id, displayName: id, historyId: nil, lastSyncAt: nil, senderName: "").insert(db)
            }
        }
        return q
    }

    private func store(_ account: String, _ q: DatabaseQueue, _ secrets: MemorySecretKeys) -> DatabasePGPKeyStore {
        DatabasePGPKeyStore(accountId: account, database: q, secrets: secrets, passphrases: PGPPassphrases())
    }

    private func center(_ q: DatabaseQueue, _ secrets: MemorySecretKeys, engine: FakeOpenPGPEngine,
                        enabled: Bool = true) -> PGPCenter {
        PGPCenter(database: q, enabled: enabled, secrets: secrets, makeEngine: { _ in engine },
                  forgetSendPermission: { _ in })
    }

    private func counts(_ q: DatabaseQueue) throws -> (keys: Int, identities: Int) {
        try q.read { (try PGPKeyRecord.fetchCount($0), try PGPIdentityRecord.fetchCount($0)) }
    }

    /// A backup with both parts written to a temporary folder.
    private func completeBackup(of key: PGPGeneratedKey) throws -> PGPKeyBackup {
        let dir = try temporaryDirectory()
        var backup = PGPKeyBackup()
        try backup.save(.secretKey, of: key, to: dir.appendingPathComponent("secret.asc"))
        try backup.save(.revocation, of: key, to: dir.appendingPathComponent("revocation.asc"))
        return backup
    }

    private func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    // MARK: - Store: Keychain, then row

    func testTheKeychainIsWrittenBeforeTheRow() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        final class Seen: @unchecked Sendable { var rows: [Int] = [] }
        let seen = Seen()
        secrets.beforeWrite = { _ in
            seen.rows.append((try? q.read { try PGPKeyRecord.fetchCount($0) }) ?? -1)
        }
        let key = generated()
        try await store(a, q, secrets).addGeneratedKey(key, address: "A@Example.com ")
        XCTAssertEqual(seen.rows, [0], "no row when the Keychain is written")
        XCTAssertEqual(secrets.stored, [PGPSecretKeyOwner(accountId: a, key: key.summary.key): key.secretKey])
        let row = try await q.read { try PGPKeyTable.rows($0, accountId: self.a) }
        XCTAssertEqual(row.map(\.hasSecretKey), [true])
        XCTAssertEqual(row.map(\.certificate), [key.publicKey], "the certificate only, never the secret key")
        let identities = try await q.read { try PGPIdentityTable.identities($0, accountId: self.a) }
        XCTAssertEqual(identities, ["a@example.com": key.summary.key])
    }

    func testAFailedRowWriteTakesTheKeyOutOfTheKeychain() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        // No such account: the row's foreign key fails.
        do {
            try await store("gone@example.com", q, secrets).addGeneratedKey(generated(), address: "gone@example.com")
            XCTFail("expected a failure")
        } catch {}
        XCTAssertEqual(secrets.stored, [:])
        let (keys, identities) = try counts(q)
        XCTAssertEqual(keys, 0)
        XCTAssertEqual(identities, 0)
    }

    /// A row already there for the fingerprint fails the write, and the
    /// Keychain gets back what it held, not nothing.
    func testAFailedRowWritePutsBackWhatTheKeychainHeld() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        let first = generated(secret: "first")
        try await store(a, q, secrets).addGeneratedKey(first, address: a)
        do {
            try await store(a, q, secrets).addGeneratedKey(generated(secret: "second"), address: a)
            XCTFail("expected a failure")
        } catch {}
        XCTAssertEqual(secrets.stored, [PGPSecretKeyOwner(accountId: a, key: first.summary.key): Data("first".utf8)])
        XCTAssertEqual(try counts(q).keys, 1)
    }

    func testAKeychainThatRefusesTheWriteLeavesNoRow() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        secrets.refusesWrites = true
        do {
            try await store(a, q, secrets).addGeneratedKey(generated(), address: a)
            XCTFail("expected a failure")
        } catch {}
        XCTAssertEqual(secrets.stored, [:])
        let (keys, identities) = try counts(q)
        XCTAssertEqual(keys, 0)
        XCTAssertEqual(identities, 0)
    }

    // MARK: - Center: generate, backup, keep

    func testGeneratingStoresNothingAndACancelledBackupKeepsNothing() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        let engine = FakeOpenPGPEngine()
        let key = generated()
        engine.generated = .success(key)
        engine.importable = [key.summary]
        let center = self.center(q, secrets, engine: engine)

        let made = try await center.generateKey(accountId: a, name: "A\n<x>", address: a,
                                                passphrase: Data("long enough".utf8))
        XCTAssertEqual(made, key)
        XCTAssertEqual(engine.calls, [.generateKey(PGPKeyGenerationRequest(userID: "Ax <a@example.com>")),
                                      .readSecretKeys(key.secretKey)])

        // Cancelled before any part, or after one part only: not kept.
        for backup in [PGPKeyBackup(), try partialBackup(of: key)] {
            do {
                try await center.keep(key, backup: backup, accountId: a, address: a)
                XCTFail("expected a refusal")
            } catch {
                XCTAssertEqual(error as? PGPKeyGenerationError, .backupMissing)
            }
        }
        XCTAssertEqual(secrets.stored, [:])
        let (keys, identities) = try counts(q)
        XCTAssertEqual(keys, 0)
        XCTAssertEqual(identities, 0)
    }

    private func partialBackup(of key: PGPGeneratedKey) throws -> PGPKeyBackup {
        var backup = PGPKeyBackup()
        try backup.save(.secretKey, of: key, to: try temporaryDirectory().appendingPathComponent("s.asc"))
        return backup
    }

    func testACompleteBackupKeepsTheKeyForItsAddress() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        let center = self.center(q, secrets, engine: FakeOpenPGPEngine())
        let key = generated()
        let revision = center.keysRevision
        try await center.keep(key, backup: try completeBackup(of: key), accountId: a, address: a)
        XCTAssertEqual(secrets.stored.count, 1)
        XCTAssertEqual(center.keysRevision, revision &+ 1)
        let identities = try await center.identities(accountId: a)
        XCTAssertEqual(identities, [a: key.summary.key])
        let others = try await center.identities(accountId: b)
        XCTAssertEqual(others, [:])

        // A second key for the same address takes it over; the first stays.
        let second = generated("ABCD0002")
        try await center.keep(second, backup: try completeBackup(of: second), accountId: a, address: a)
        let now = try await center.identities(accountId: a)
        XCTAssertEqual(now, [a: second.summary.key])
        XCTAssertEqual(try counts(q).keys, 2)
    }

    func testAFailedGenerationIsRetriedAndOtherErrorsAreNot() async throws {
        let q = try makeDB()
        let engine = FakeOpenPGPEngine()
        let key = generated()
        engine.importable = [key.summary]
        engine.generatedQueue = [.failure(.internalFailure), .failure(.malformed), .success(key)]
        let center = self.center(q, MemorySecretKeys(), engine: engine)
        let made = try await center.generateKey(accountId: a, name: "A", address: a, passphrase: Data("pw".utf8))
        XCTAssertEqual(made, key)
        XCTAssertEqual(engine.calls.filter { if case .generateKey = $0 { return true }; return false }.count, 3)

        let refused = FakeOpenPGPEngine()
        refused.generated = .failure(.passphraseRequired)
        do {
            _ = try await self.center(q, MemorySecretKeys(), engine: refused)
                .generateKey(accountId: a, name: "A", address: a, passphrase: Data())
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? PGPOutboundError, .passphraseRequired)
        }
        XCTAssertEqual(refused.calls.count, 1)
    }

    /// The key type chosen in "Generate key…" is the one asked of the
    /// library; the choices are only those the library lists.
    func testTheChosenProfileReachesTheEngine() async throws {
        let q = try makeDB()
        let engine = FakeOpenPGPEngine()
        let key = generated()
        engine.generated = .success(key)
        engine.importable = [key.summary]
        let center = self.center(q, MemorySecretKeys(), engine: engine)
        _ = try await center.generateKey(accountId: a, name: "A", address: a, profile: .nistCurves,
                                         passphrase: Data("long enough".utf8))
        XCTAssertEqual(engine.calls.first,
                       FakeOpenPGPEngine.Call.generateKey(
                           PGPKeyGenerationRequest(userID: "A <a@example.com>", profile: .nistCurves)))

        let none = await center.keyProfiles(accountId: a)
        XCTAssertEqual(none, [], "no answer from the library, nothing offered")
        engine.capabilitiesResult = .success(PGPCapabilities(
            policyVersion: 1, profiles: [.nistCurves], operations: ["generate_key"], maxRecipients: 32,
            maxPayloadBytes: 1, maxSignedPayloadBytes: 1, defaultExpirySeconds: 1,
            defaults: .init(sign: false, encrypt: false, signWhenEncrypting: true, encryptToSelf: true,
                            passphraseCacheSeconds: 300)))
        let offered = await center.keyProfiles(accountId: a)
        XCTAssertEqual(offered, [.nistCurves])
        let off = await self.center(q, MemorySecretKeys(), engine: engine, enabled: false).keyProfiles(accountId: a)
        XCTAssertEqual(off, [])
    }

    /// rPGP's 0x00 seed defect: a key that does not read back is never
    /// handed to the backup; after three tries the generation fails.
    func testAKeyThatDoesNotReadBackIsNeverReturned() async throws {
        let q = try makeDB()
        let engine = FakeOpenPGPEngine()
        engine.generated = .success(generated())
        engine.importable = []
        do {
            _ = try await center(q, MemorySecretKeys(), engine: engine)
                .generateKey(accountId: a, name: "A", address: a, passphrase: Data("pw".utf8))
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? PGPOutboundError, .malformed)
        }
        XCTAssertEqual(engine.calls.count, 2 * PGPCenter.generationAttempts)
    }

    func testSwitchedOffNothingIsGeneratedOrKept() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        let engine = FakeOpenPGPEngine()
        engine.generated = .success(generated())
        let center = self.center(q, secrets, engine: engine, enabled: false)
        do {
            _ = try await center.generateKey(accountId: a, name: "A", address: a, passphrase: Data("pw".utf8))
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? PGPOutboundError, .unavailable)
        }
        do {
            let key = generated()
            try await center.keep(key, backup: try completeBackup(of: key), accountId: a, address: a)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? PGPOutboundError, .unavailable)
        }
        let identities = try await center.identities(accountId: a)
        XCTAssertEqual(identities, [:])
        XCTAssertEqual(engine.calls, [])
        XCTAssertEqual(secrets.stored, [:])
    }

    // MARK: - Removal (DEC-019)

    func testDeletingAKeyRemovesItsIdentity() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        let key = generated()
        try await store(a, q, secrets).addGeneratedKey(key, address: a)
        try await store(a, q, secrets).remove(key.summary.key)
        XCTAssertEqual(secrets.stored, [:])
        let (keys, identities) = try counts(q)
        XCTAssertEqual(keys, 0)
        XCTAssertEqual(identities, 0)
    }

    func testAccountRemovalRemovesKeysAndIdentities() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        for account in [a, b] {
            try await store(account, q, secrets).addGeneratedKey(generated(), address: account)
        }
        try await q.write { try AccountLifecycle.purgeAccount($0, id: self.a) }
        let keyOwners = try await q.read { try PGPKeyRecord.fetchAll($0).map(\.accountId) }
        let identityOwners = try await q.read { try PGPIdentityRecord.fetchAll($0).map(\.accountId) }
        XCTAssertEqual(keyOwners, [b])
        XCTAssertEqual(identityOwners, [b])

        // The Keychain half goes with the sweep of what no row lists.
        let keep = try await q.read { try PGPKeyTable.secretKeyOwners($0) }
        try secrets.deleteAll(except: keep)
        XCTAssertEqual(Array(secrets.stored.keys), [PGPSecretKeyOwner(accountId: b, key: generated().summary.key)])
    }

    func testIdentitiesCascadeAndOrphansArePurged() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        try await store(a, q, secrets).addGeneratedKey(generated(), address: a)
        try await store(b, q, secrets).addGeneratedKey(generated(), address: b)
        // The foreign keys alone take an account's identities.
        try await q.write { try $0.execute(sql: "DELETE FROM account WHERE id = ?", arguments: [self.a]) }
        XCTAssertEqual(try counts(q).identities, 1)
        // Without them, the orphan purge does.
        try await q.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA foreign_keys = OFF")
            try db.execute(sql: "DELETE FROM pgpKey WHERE accountId = ?", arguments: [self.b])
            XCTAssertEqual(try PGPIdentityRecord.fetchCount(db), 1)
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try AccountLifecycle.purgeOrphanRows(db)
            XCTAssertEqual(try PGPIdentityRecord.fetchCount(db), 0)
        }
    }

    // MARK: - Migration (v73)

    func testV73CreatesTheIdentityTable() throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q, upTo: "v71")
        try q.read { XCTAssertFalse(try $0.tableExists("pgpIdentity")) }
        try AppDatabase.migrator.migrate(q)
        try q.read { db in
            XCTAssertTrue(try AppDatabase.migrator.appliedIdentifiers(db).contains("v73"))
            XCTAssertEqual(try db.columns(in: "pgpIdentity").map(\.name), ["accountId", "address", "fingerprint"])
            XCTAssertEqual(try db.primaryKey("pgpIdentity").columns, ["accountId", "address"])
            let parents = Set(try db.foreignKeys(on: "pgpIdentity").map(\.destinationTable))
            XCTAssertEqual(parents, ["account", "pgpKey"])
            XCTAssertTrue(try AppDatabase.migrator.hasCompletedMigrations(db))
        }
    }

    // MARK: - Rules and backup files

    func testPassphraseRules() {
        XCTAssertEqual(PGPKeyGeneration.problem(passphrase: "", confirmation: ""), .tooShort)
        XCTAssertEqual(PGPKeyGeneration.problem(passphrase: "1234567", confirmation: "1234567"), .tooShort)
        XCTAssertEqual(PGPKeyGeneration.problem(passphrase: "12345678", confirmation: "12345679"), .mismatch)
        XCTAssertNil(PGPKeyGeneration.problem(passphrase: "12345678", confirmation: "12345678"))
    }

    func testUserIDs() {
        XCTAssertEqual(PGPKeyGeneration.userID(name: " Alice Example ", address: "Alice@Example.com"),
                       "Alice Example <alice@example.com>")
        XCTAssertEqual(PGPKeyGeneration.userID(name: "", address: "a@example.com"), "<a@example.com>")
        XCTAssertEqual(PGPKeyGeneration.userID(name: "Eve\r\n<eve@example.net>", address: "a@example.com"),
                       "Eveeve@example.net <a@example.com>")
    }

    func testBackupFilesHoldTheKeyAndAreTheUsersOnly() throws {
        let key = generated()
        let dir = try temporaryDirectory()
        var backup = PGPKeyBackup()
        let secretURL = dir.appendingPathComponent("secret.asc")
        let revocationURL = dir.appendingPathComponent("revocation.asc")
        try backup.save(.secretKey, of: key, to: secretURL)
        XCTAssertTrue(backup.secretKeySaved)
        XCTAssertFalse(backup.isComplete)
        // One file for both would lose the secret key.
        XCTAssertThrowsError(try backup.save(.revocation, of: key, to: secretURL))
        XCTAssertFalse(backup.revocationSaved)
        try backup.save(.revocation, of: key, to: revocationURL)
        XCTAssertTrue(backup.isComplete)

        XCTAssertEqual(try Data(contentsOf: secretURL), key.secretKey)
        // Neutralized as GnuPG does it: no armor an importer would see, and
        // the certificate back, byte for byte, once the colon is removed.
        let revocation = String(decoding: try Data(contentsOf: revocationURL), as: UTF8.self)
        XCTAssertTrue(revocation.hasPrefix("This is the revocation certificate"))
        XCTAssertTrue(revocation.contains("Remove this colon"))
        XCTAssertFalse(revocation.split(separator: "\n").contains { $0.hasPrefix("-----BEGIN") })
        XCTAssertEqual(PGPArmorBlocks.split(Data(revocation.utf8)), [])
        XCTAssertTrue(revocation.contains("\n:-----BEGIN PGP PUBLIC KEY BLOCK-----\n"))
        let restored = revocation.replacingOccurrences(of: ":-----BEGIN ", with: "-----BEGIN ")
        XCTAssertTrue(restored.hasSuffix(String(decoding: key.revocation, as: UTF8.self)))
        for url in [secretURL, revocationURL] {
            let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
            XCTAssertEqual(mode, 0o600)
        }
    }

    func testABackupIsNeverWrittenThroughASymbolicLink() throws {
        let dir = try temporaryDirectory()
        let elsewhere = dir.appendingPathComponent("elsewhere.asc")
        try Data("x".utf8).write(to: elsewhere)
        let link = dir.appendingPathComponent("link.asc")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        var backup = PGPKeyBackup()
        XCTAssertThrowsError(try backup.save(.secretKey, of: generated(), to: link))
        XCTAssertFalse(backup.secretKeySaved)
        XCTAssertEqual(try Data(contentsOf: elsewhere), Data("x".utf8))
    }

    /// Two names for one file (a hard link; a case-insensitive volume) are
    /// one file: the second part would overwrite the first.
    func testTheOtherPartsFileIsRefusedUnderAnyName() throws {
        let key = generated()
        let dir = try temporaryDirectory()
        var backup = PGPKeyBackup()
        let secretURL = dir.appendingPathComponent("key.asc")
        try backup.save(.secretKey, of: key, to: secretURL)
        let hardLink = dir.appendingPathComponent("other.asc")
        try FileManager.default.linkItem(at: secretURL, to: hardLink)
        XCTAssertThrowsError(try backup.save(.revocation, of: key, to: hardLink))
        let upper = dir.appendingPathComponent("KEY.asc")
        if FileManager.default.fileExists(atPath: upper.path) {
            XCTAssertThrowsError(try backup.save(.revocation, of: key, to: upper))
        }
        XCTAssertFalse(backup.revocationSaved)
        XCTAssertEqual(try Data(contentsOf: secretURL), key.secretKey)
    }

    /// A file changed, replaced or deleted after it was saved no longer
    /// counts, and the key is not kept.
    func testABackupFileChangedBeforeDoneMustBeSavedAgain() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        let center = self.center(q, secrets, engine: FakeOpenPGPEngine())
        let key = generated()
        let dir = try temporaryDirectory()
        var backup = PGPKeyBackup()
        let secretURL = dir.appendingPathComponent("secret.asc")
        let revocationURL = dir.appendingPathComponent("revocation.asc")
        try backup.save(.secretKey, of: key, to: secretURL)
        try backup.save(.revocation, of: key, to: revocationURL)
        try Data("changed".utf8).write(to: secretURL)
        try FileManager.default.removeItem(at: revocationURL)

        var checked = backup
        checked.recheck(of: key)
        XCTAssertFalse(checked.secretKeySaved)
        XCTAssertFalse(checked.revocationSaved)
        do {
            try await center.keep(key, backup: backup, accountId: a, address: a)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? PGPKeyGenerationError, .backupMissing)
        }
        XCTAssertEqual(secrets.stored, [:])
        XCTAssertEqual(try counts(q).keys, 0)
    }

    func testAddressesHaveOneSpelling() {
        XCTAssertEqual(PGPIdentityTable.normalized(" Alice@Example.COM "), "alice@example.com")
        XCTAssertEqual(PGPIdentityTable.normalized("a@Bücher.example"), "a@xn--bcher-kva.example")
        XCTAssertEqual(PGPIdentityTable.normalized("not an address"), "not an address")
    }

    func testBackupFileNames() {
        XCTAssertEqual(PGPKeyGeneration.backupFileName(address: "A/b@Example.com", .secretKey),
                       "a_b@example.com OpenPGP secret key.asc")
        XCTAssertEqual(PGPKeyGeneration.backupFileName(address: "a@example.com", .revocation),
                       "a@example.com OpenPGP revocation certificate.asc")
    }
}
