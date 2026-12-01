import XCTest
import GRDB

/// Secret keys in memory, standing in for the Keychain.
final class MemorySecretKeys: PGPSecretKeyStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [PGPSecretKeyOwner: Data] = [:]
    var refusesDeletes = false
    var refusesWrites = false
    /// Called before each write, outside the lock.
    var beforeWrite: ((PGPSecretKeyOwner) -> Void)?

    var stored: [PGPSecretKeyOwner: Data] {
        lock.lock(); defer { lock.unlock() }
        return items
    }

    func secretKey(of owner: PGPSecretKeyOwner) throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        return items[owner]
    }

    func setSecretKey(_ armored: Data, of owner: PGPSecretKeyOwner) throws {
        beforeWrite?(owner)
        lock.lock(); defer { lock.unlock() }
        if refusesWrites { throw KeychainError.status(-25299) }
        items[owner] = armored
    }

    func deleteSecretKey(of owner: PGPSecretKeyOwner) throws {
        lock.lock(); defer { lock.unlock() }
        if refusesDeletes { throw KeychainError.status(-25308) }
        items[owner] = nil
    }

    func owners() throws -> [PGPSecretKeyOwner] {
        lock.lock(); defer { lock.unlock() }
        return Array(items.keys)
    }
}

/// The OpenPGP key store (v62): certificates per account in the encrypted
/// database, secret keys only in the Keychain, passphrases only in memory,
/// and nothing left behind when a key or an account goes (DEC-019).
final class PGPKeyStoreTests: XCTestCase {

    private let a = "a@x.com", b = "b@x.com"
    private let k1 = PGPKeyReference(fingerprint: "AAAA1111"), k2 = PGPKeyReference(fingerprint: "BBBB2222")

    /// Markers, not key material.
    private func cert(_ marker: String) -> Data { Data("CERT \(marker)\n".utf8) }
    private func secret(_ marker: String) -> Data { Data("SECRET \(marker)\n".utf8) }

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

    private func store(_ account: String, _ q: DatabaseQueue, _ secrets: MemorySecretKeys,
                       _ passphrases: PGPPassphrases = PGPPassphrases()) -> DatabasePGPKeyStore {
        DatabasePGPKeyStore(accountId: account, database: q, secrets: secrets, passphrases: passphrases)
    }

    func testMigrationCreatesATableWithNoPlaceForSecretKeys() throws {
        let q = try makeDB()
        try q.read { db in
            XCTAssertTrue(try AppDatabase.migrator.appliedIdentifiers(db).contains("v62"))
            XCTAssertEqual(try db.columns(in: "pgpKey").map(\.name),
                           ["accountId", "fingerprint", "certificate", "hasSecretKey", "addedAt"])
        }
    }

    func testKeysArePerAccountAndSecretKeysStayOutOfTheDatabase() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        let storeA = store(a, q, secrets), storeB = store(b, q, secrets)
        try await storeA.addCertificates([PGPArmoredKey(key: k2, armored: cert("2")),
                                          PGPArmoredKey(key: k1, armored: cert("1"))])
        try await storeB.addCertificates([PGPArmoredKey(key: k2, armored: cert("b2"))])
        try await storeA.addSecretKeys([PGPArmoredKey(key: k1, armored: secret("1"))])

        let certsA = try await storeA.certificates()
        let certsB = try await storeB.certificates()
        let secretsA = try await storeA.secretKeys()
        let secretsB = try await storeB.secretKeys()
        XCTAssertEqual(certsA, cert("1") + cert("2"))
        XCTAssertEqual(certsB, cert("b2"))
        XCTAssertEqual(secretsA, secret("1"))
        XCTAssertEqual(secretsB, Data())
        XCTAssertEqual(secrets.stored, [PGPSecretKeyOwner(accountId: a, key: k1): secret("1")])

        try await q.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM pgpKey")
            for row in rows {
                for column in row.columnNames {
                    let value: DatabaseValue = row[column]
                    var text = ""
                    switch value.storage {
                    case .blob(let data): text = String(decoding: data, as: UTF8.self)
                    case .string(let string): text = string
                    default: break
                    }
                    XCTAssertFalse(text.contains("SECRET"), "secret material in pgpKey.\(column)")
                }
            }
            XCTAssertEqual(try Bool.fetchOne(db, sql: """
                SELECT hasSecretKey FROM pgpKey WHERE accountId = ? AND fingerprint = ?
                """, arguments: [self.a, self.k1.fingerprint]), true)
        }
    }

    func testReimportingACertificateKeepsItsSecretHalf() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        let storeA = store(a, q, secrets)
        try await storeA.addCertificates([PGPArmoredKey(key: k1, armored: cert("1"))])
        try await storeA.addSecretKeys([PGPArmoredKey(key: k1, armored: secret("1"))])
        try await storeA.addCertificates([PGPArmoredKey(key: k1, armored: cert("1 updated"))])
        let certs = try await storeA.certificates()
        let keys = try await storeA.secretKeys()
        XCTAssertEqual(certs, cert("1 updated"))
        XCTAssertEqual(keys, secret("1"))
    }

    /// One key's secret half (for signing) only where its row says it is
    /// stored: a Keychain item the database does not list is not used.
    func testOneSecretKeyOnlyWhenItsRowListsIt() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        let storeA = store(a, q, secrets)
        try await storeA.addCertificates([PGPArmoredKey(key: k1, armored: cert("1")),
                                          PGPArmoredKey(key: k2, armored: cert("2"))])
        try secrets.setSecretKey(secret("stray"), of: PGPSecretKeyOwner(accountId: a, key: k2))
        let stray = try await storeA.secretKey(k2)
        XCTAssertNil(stray, "row has hasSecretKey == 0")
        let missing = try await storeA.secretKey(PGPKeyReference(fingerprint: "CCCC3333"))
        XCTAssertNil(missing)

        try await storeA.addSecretKeys([PGPArmoredKey(key: k1, armored: secret("1"))])
        let listed = try await storeA.secretKey(k1)
        XCTAssertEqual(listed, secret("1"))
        let otherAccount = try await store(b, q, secrets).secretKey(k1)
        XCTAssertNil(otherAccount, "per account")
    }

    func testASecretKeyWithoutItsCertificateIsNotKept() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        do {
            try await store(a, q, secrets).addSecretKeys([PGPArmoredKey(key: k1, armored: secret("1"))])
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? PGPEngineError, .malformed)
        }
        XCTAssertEqual(secrets.stored, [:])
    }

    /// S3: a failed batch puts back exactly what was there before.
    func testAFailedSecretImportRestoresWhatWasThere() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        let storeA = store(a, q, secrets)
        try await storeA.addCertificates([PGPArmoredKey(key: k1, armored: cert("1"))])
        try await storeA.addSecretKeys([PGPArmoredKey(key: k1, armored: secret("old"))])
        do {
            // k2 has no certificate row: the whole batch fails.
            try await storeA.addSecretKeys([PGPArmoredKey(key: k1, armored: secret("new")),
                                            PGPArmoredKey(key: k2, armored: secret("2"))])
            XCTFail("expected a failure")
        } catch {}
        XCTAssertEqual(secrets.stored, [PGPSecretKeyOwner(accountId: a, key: k1): secret("old")])
        let flags = try await q.read { try PGPKeyTable.rows($0, accountId: self.a).map(\.hasSecretKey) }
        XCTAssertEqual(flags, [true])
    }

    /// A row that says the secret half is stored, with no Keychain item
    /// (the owner's report: a sweep took it): the flag stays, so Settings
    /// can tell the key is missing here, and storing the secret key again
    /// restores it.
    func testASecretHalfMissingFromTheKeychainKeepsItsFlagAndIsRestored() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        let storeA = store(a, q, secrets)
        try await storeA.addCertificates([PGPArmoredKey(key: k1, armored: cert("1")),
                                          PGPArmoredKey(key: k2, armored: cert("2"))])
        try await storeA.addSecretKeys([PGPArmoredKey(key: k1, armored: secret("1"))])
        try secrets.deleteSecretKey(of: PGPSecretKeyOwner(accountId: a, key: k1))
        let flagged = try await q.read { try PGPKeyTable.secretKeyReferences($0, accountId: self.a) }
        XCTAssertEqual(flagged, [k1])
        let otherAccount = try await q.read { try PGPKeyTable.secretKeyReferences($0, accountId: self.b) }
        XCTAssertEqual(otherAccount, [])
        let none = try await storeA.secretKeys()
        XCTAssertEqual(none, Data(), "a missing item is skipped, not an error")

        try await storeA.addSecretKeys([PGPArmoredKey(key: k1, armored: secret("1"))])
        let key = try await storeA.secretKey(k1)
        XCTAssertEqual(key, secret("1"))
    }

    /// An imported secret key becomes the key of a free sending address in
    /// the same transaction as its flag; an address that has a key keeps it.
    func testAnImportedSecretKeyBindsOnlyFreeAddresses() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        var storeA = store(a, q, secrets)
        try await storeA.addCertificates([PGPArmoredKey(key: k1, armored: cert("1")),
                                          PGPArmoredKey(key: k2, armored: cert("2"))])
        try await storeA.addSecretKeys([PGPArmoredKey(key: k2, armored: secret("2"))])
        try await q.write { try PGPIdentityTable.set($0, accountId: self.a, address: "alias@x.com", key: self.k2) }
        storeA.identityBindings = [k1: [a, "Alias@X.com"]]
        try await storeA.addSecretKeys([PGPArmoredKey(key: k1, armored: secret("1"))])
        let identities = try await q.read { try PGPIdentityTable.identities($0, accountId: self.a) }
        XCTAssertEqual(identities, [a: k1, "alias@x.com": k2])
    }

    func testAFailedSecretImportBindsNothing() async throws {
        let q = try makeDB()
        var storeA = store(a, q, MemorySecretKeys())
        try await storeA.addCertificates([PGPArmoredKey(key: k1, armored: cert("1"))])
        storeA.identityBindings = [k1: [a]]
        do {
            try await storeA.addSecretKeys([PGPArmoredKey(key: k1, armored: secret("1")),
                                            PGPArmoredKey(key: k2, armored: secret("2"))])
            XCTFail("expected a failure")
        } catch {}
        let identities = try await q.read { try PGPIdentityTable.identities($0, accountId: self.a) }
        XCTAssertEqual(identities, [:])
    }

    /// Only a key whose secret half is listed is bound.
    func testAPublicKeyIsNeverBound() async throws {
        let q = try makeDB()
        try await store(a, q, MemorySecretKeys()).addCertificates([PGPArmoredKey(key: k1, armored: cert("1"))])
        try await q.write { try PGPIdentityTable.bindIfFree($0, accountId: self.a, address: self.a, key: self.k1) }
        let identities = try await q.read { try PGPIdentityTable.identities($0, accountId: self.a) }
        XCTAssertEqual(identities, [:])
    }

    func testBindableAddressesAreTheSendingAddressesAValidKeyNames() {
        func key(_ userIDs: [String], _ validity: PGPKeyValidity = .valid) -> PGPKeySummary {
            var summary = PGPKeySummary(key: k1, userIDs: userIDs, hasSecretKey: true, created: nil,
                                        expires: nil, validity: validity)
            summary.canSignOutbound = true
            return summary
        }
        let sending = ["me@x.com", "alias@x.com"]
        XCTAssertEqual(PGPIdentityTable.bindableAddresses(key(["Me <ME@x.com>", "<other@y.com>"]), sending: sending),
                       ["me@x.com"], "an address that is not a sending address is not bound")
        XCTAssertEqual(PGPIdentityTable.bindableAddresses(key(["<me@x.com>"], .expired), sending: sending), [])
        XCTAssertEqual(PGPIdentityTable.bindableAddresses(key(["<me@x.com>"], .revoked), sending: sending), [])
        XCTAssertEqual(PGPIdentityTable.sendingAddresses([], accountId: "Me@X.com"), ["me@x.com"])
        let identities = [SendIdentity(email: "Alias@x.com", displayName: "", accountId: "me@x.com",
                                       isPrimary: false, isDefault: false),
                          SendIdentity(email: "b@x.com", displayName: "", accountId: "b@x.com",
                                       isPrimary: true, isDefault: true)]
        XCTAssertEqual(PGPIdentityTable.sendingAddresses(identities, accountId: "me@x.com"), ["alias@x.com"])
    }

    func testForgettingAllPassphrases() {
        let passphrases = PGPPassphrases()
        passphrases.set(Data("one".utf8), accountId: a)
        passphrases.set(Data("two".utf8), accountId: b)
        passphrases.forgetAll()
        XCTAssertNil(passphrases.passphrase(accountId: a))
        XCTAssertNil(passphrases.passphrase(accountId: b))
    }

    func testDeletingAKeyRemovesBothHalvesAndThePassphrase() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        let passphrases = PGPPassphrases()
        let storeA = store(a, q, secrets, passphrases)
        try await storeA.addCertificates([PGPArmoredKey(key: k1, armored: cert("1")),
                                          PGPArmoredKey(key: k2, armored: cert("2"))])
        try await storeA.addSecretKeys([PGPArmoredKey(key: k1, armored: secret("1"))])
        passphrases.set(Data("pw".utf8), accountId: a)
        let typed = try await storeA.passphrase()
        XCTAssertEqual(typed, Data("pw".utf8))

        try await storeA.remove(k1)
        XCTAssertEqual(secrets.stored, [:])
        XCTAssertNil(passphrases.passphrase(accountId: a))
        let left = try await q.read { try PGPKeyTable.rows($0, accountId: self.a).map(\.fingerprint) }
        XCTAssertEqual(left, [k2.fingerprint])
    }

    /// A Keychain that refuses the delete fails the call and the key stays
    /// listed, so nothing is left that the list does not show.
    func testAKeychainThatRefusesTheDeleteKeepsTheKeyListed() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        let storeA = store(a, q, secrets)
        try await storeA.addCertificates([PGPArmoredKey(key: k1, armored: cert("1"))])
        try await storeA.addSecretKeys([PGPArmoredKey(key: k1, armored: secret("1"))])
        secrets.refusesDeletes = true
        do {
            try await storeA.remove(k1)
            XCTFail("expected a failure")
        } catch {}
        let left = try await q.read { try PGPKeyTable.rows($0, accountId: self.a).count }
        XCTAssertEqual(left, 1)
    }

    /// DEC-019: the account purge takes its rows; the Keychain sweep takes
    /// the secret keys the database no longer lists.
    func testAccountRemovalLeavesNoKeyBehind() async throws {
        let q = try makeDB()
        let secrets = MemorySecretKeys()
        for account in [a, b] {
            let s = store(account, q, secrets)
            try await s.addCertificates([PGPArmoredKey(key: k1, armored: cert(account))])
            try await s.addSecretKeys([PGPArmoredKey(key: k1, armored: secret(account))])
        }
        try await q.write { try AccountLifecycle.purgeAccount($0, id: self.a) }
        let rows = try await q.read { try PGPKeyRecord.fetchAll($0).map(\.accountId) }
        XCTAssertEqual(rows, [b])

        let keep = try await q.read { try PGPKeyTable.secretKeyOwners($0) }
        try secrets.deleteAll(except: keep)
        XCTAssertEqual(Array(secrets.stored.keys), [PGPSecretKeyOwner(accountId: b, key: k1)])

        try secrets.deleteAll(accountId: b)
        XCTAssertEqual(secrets.stored, [:])
    }

    func testOrphanRowsArePurged() async throws {
        let q = try makeDB()
        try await store(a, q, MemorySecretKeys()).addCertificates([PGPArmoredKey(key: k1, armored: cert("1"))])
        // Outside a transaction, or the pragma does nothing.
        try await q.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA foreign_keys = OFF")
            try db.execute(sql: "DELETE FROM account WHERE id = ?", arguments: [self.a])
            XCTAssertEqual(try PGPKeyRecord.fetchCount(db), 1)
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try PGPKeyTable.purgeOrphans(db)
            XCTAssertEqual(try PGPKeyRecord.fetchCount(db), 0)
        }
    }

    func testKeychainItemNamesRoundTrip() {
        for owner in [PGPSecretKeyOwner(accountId: "a@x.com", key: k1),
                      PGPSecretKeyOwner(accountId: "odd:name@x.com", key: k2)] {
            XCTAssertEqual(KeychainPGPSecretKeys.owner(fromItemName: KeychainPGPSecretKeys.itemName(owner)), owner)
        }
        for junk in ["", "refreshToken.a@x.com", "secretKey:", "secretKey:AAAA", "secretKey::a@x.com",
                     "secretKey:NOTHEX:a@x.com"] {
            XCTAssertNil(KeychainPGPSecretKeys.owner(fromItemName: junk), junk)
        }
    }

    /// P6: not behind `#if`: the app's engine is rPGP, so the linked suite
    /// cannot vanish silently if the package stops linking.
    func testTheBuildsEngineIsTheLinkedLibrary() throws {
        let store = DatabasePGPKeyStore(accountId: a, database: try DatabaseQueue(),
                                        secrets: MemorySecretKeys(), passphrases: PGPPassphrases())
        XCTAssertTrue(PGPEngines.engine(store: store) is RPGPEngine)
    }

    func testPassphrasesArePerAccountAndForgotten() {
        let passphrases = PGPPassphrases()
        passphrases.set(Data("one".utf8), accountId: a)
        XCTAssertNil(passphrases.passphrase(accountId: b))
        passphrases.forget(accountId: a)
        XCTAssertNil(passphrases.passphrase(accountId: a))
    }
}

/// v62 (this branch) registers before v63, v64 and v65, which merged first. A
/// database that already ran them from `main` must still get v62.
final class PGPKeyMigrationOrderTests: XCTestCase {
    func testV62RunsOnADatabaseThatAlreadyHasLaterMigrations() throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        try q.write { db in
            try db.drop(table: "pgpKey")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v62'")
        }
        try q.read { db in
            let applied = try AppDatabase.migrator.appliedIdentifiers(db)
            XCTAssertTrue(applied.contains("v63"))
            XCTAssertTrue(applied.contains("v64"))
            XCTAssertTrue(applied.contains("v65"))
            XCTAssertFalse(applied.contains("v62"))
        }
        try AppDatabase.migrator.migrate(q)
        try q.read { db in
            XCTAssertTrue(try AppDatabase.migrator.appliedIdentifiers(db).contains("v62"))
            XCTAssertTrue(try db.tableExists("pgpKey"))
            XCTAssertTrue(try AppDatabase.migrator.hasCompletedMigrations(db))
        }
    }
}
