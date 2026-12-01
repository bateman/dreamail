import XCTest
import GRDB

/// "Export public key…" (Settings → OpenPGP keys): the stored certificate
/// leaves only as one armored public key block of that key alone, with no
/// secret part; anything else writes nothing. The linked library's round
/// trip into a second account is in `RPGPLinkedTests`.
@MainActor
final class PGPKeyExportTests: XCTestCase {

    private let account = "a@x.com"

    /// Armor lines only, no key material.
    nonisolated private static func armored(_ kind: String) -> Data {
        Data("-----BEGIN PGP \(kind) BLOCK-----\n\n=AAAA\n-----END PGP \(kind) BLOCK-----\n".utf8)
    }
    nonisolated private static let publicBlock = armored("PUBLIC KEY")

    private func makeCenter(enabled: Bool = true, engine: FakeOpenPGPEngine,
                            stored: Data? = PGPKeyExportTests.publicBlock) throws -> PGPCenter {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        try q.write { db in
            try Account(id: self.account, displayName: self.account, historyId: nil, lastSyncAt: nil,
                        senderName: "").insert(db)
            if let stored {
                try PGPKeyRecord(accountId: self.account, fingerprint: FakeOpenPGPEngine.alice.key.fingerprint,
                                 certificate: stored, hasSecretKey: false, addedAt: Date()).insert(db)
            }
        }
        return PGPCenter(database: q, enabled: enabled, secrets: MemorySecretKeys(),
                         makeEngine: { _ in engine }, forgetSendPermission: { _ in })
    }

    private func assertRefused(_ center: PGPCenter, _ expected: PGPKeyExportError,
                               line: UInt = #line) async {
        do {
            _ = try await center.exportPublicKey(FakeOpenPGPEngine.alice.key, accountId: account)
            XCTFail("expected \(expected)", line: line)
        } catch {
            XCTAssertEqual(error as? PGPKeyExportError, expected, line: line)
        }
    }

    func testTheStoredCertificateIsExportedAsItIsAfterTheLibraryReadIt() async throws {
        let engine = FakeOpenPGPEngine()
        engine.importable = [FakeOpenPGPEngine.alice]
        let center = try makeCenter(engine: engine)
        let exported = try await center.exportPublicKey(FakeOpenPGPEngine.alice.key, accountId: account)
        XCTAssertEqual(exported, Self.publicBlock)
        XCTAssertEqual(engine.calls, [.inspectKeys(Self.publicBlock)], "read, never imported or decrypted")
    }

    func testAnythingButOnePublicKeyOfThatKeyIsRefused() async throws {
        let engine = FakeOpenPGPEngine()
        engine.importable = [FakeOpenPGPEngine.alice]
        // A secret key armor in the row.
        try await assertRefused(makeCenter(engine: engine, stored: Self.armored("PRIVATE KEY")), .notPublic)
        // A public armor the library reads as holding a secret part.
        var flagged = FakeOpenPGPEngine.alice
        flagged.hasSecretKey = true
        engine.importable = [flagged]
        try await assertRefused(makeCenter(engine: engine), .notPublic)
        // Another key, or more than one.
        engine.importable = [FakeOpenPGPEngine.mallory]
        try await assertRefused(makeCenter(engine: engine), .notPublic)
        engine.importable = [FakeOpenPGPEngine.alice, FakeOpenPGPEngine.mallory]
        try await assertRefused(makeCenter(engine: engine), .notPublic)
        // Binary, or a second block after the public one.
        engine.importable = [FakeOpenPGPEngine.alice]
        try await assertRefused(makeCenter(engine: engine, stored: Data([0x99, 0x00, 0x33])), .notPublic)
        // Binary packets after END, which the armor reader would skip (a
        // secret key packet header, tag 5, and its first bytes).
        try await assertRefused(makeCenter(engine: engine, stored: Self.publicBlock + Data([0xC5, 0x02, 0x06, 0x00])),
                                .notPublic)
        try await assertRefused(makeCenter(engine: engine, stored: Self.publicBlock + Self.armored("MESSAGE")),
                            .notPublic)
    }

    func testAKeyNoLongerStoredOrTheSwitchOffExportsNothing() async throws {
        let engine = FakeOpenPGPEngine()
        engine.importable = [FakeOpenPGPEngine.alice]
        try await assertRefused(makeCenter(engine: engine, stored: nil), .notStored)
        let off = try makeCenter(enabled: false, engine: engine)
        do {
            _ = try await off.exportPublicKey(FakeOpenPGPEngine.alice.key, accountId: account)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? PGPEngineError, .unavailable)
        }
        XCTAssertEqual(engine.calls, [])
    }

    func testTheCheckItself() {
        let alice = FakeOpenPGPEngine.alice
        XCTAssertTrue(PGPCenter.isPublicExport(Data("\r\n".utf8) + Self.publicBlock, [alice], of: alice.key))
        XCTAssertFalse(PGPCenter.isPublicExport(Self.publicBlock, [], of: alice.key))
        XCTAssertFalse(PGPCenter.isPublicExport(Self.armored("PRIVATE KEY"), [alice], of: alice.key))
        XCTAssertFalse(PGPCenter.isPublicExport(Data("junk\n".utf8) + Self.publicBlock, [alice], of: alice.key))
        XCTAssertTrue(PGPCenter.isPublicExport(Self.publicBlock + Data("\n\n".utf8), [alice], of: alice.key))
        XCTAssertFalse(PGPCenter.isPublicExport(Self.publicBlock + Data("x".utf8), [alice], of: alice.key))
        XCTAssertFalse(PGPCenter.isPublicExport(Self.publicBlock + Data([0xC5, 0x00]), [alice], of: alice.key))
        let headerOnly = Data("-----BEGIN PGP PUBLIC KEY BLOCK-----\n".utf8)
        XCTAssertFalse(PGPCenter.isPublicExport(headerOnly, [alice], of: alice.key))
        XCTAssertFalse(PGPCenter.isPublicExport(Data(), [alice], of: alice.key))
    }

    func testTheFileNameFollowsTheBackupFiles() {
        let alice = FakeOpenPGPEngine.alice
        XCTAssertEqual(PGPKeyGeneration.publicKeyFileName(alice, identities: [:]),
                       "alice@example.org OpenPGP public key.asc")
        // A sending address that uses the key comes first.
        XCTAssertEqual(PGPKeyGeneration.publicKeyFileName(alice, identities: ["me@example.com": alice.key,
                                                                              "z@example.com": FakeOpenPGPEngine.mallory.key]),
                       "me@example.com OpenPGP public key.asc")
        // A key's own user ID is untrusted: no path, no hidden file, bounded.
        let hostile = FakeOpenPGPEngine.key("CCCC", ["<../../.x/y@evil.example>"])
        XCTAssertEqual(PGPKeyGeneration.publicKeyFileName(hostile, identities: [:]),
                       "_.._.x_y@evil.example OpenPGP public key.asc")
        let long = FakeOpenPGPEngine.key("DDDD", [String(repeating: "a", count: 500) + "@example.org"])
        XCTAssertEqual(PGPKeyGeneration.publicKeyFileName(long, identities: [:]),
                       String(repeating: "a", count: 100) + " OpenPGP public key.asc")
        // Only ASCII is kept: a combining mark is its own character.
        let accent = FakeOpenPGPEngine.key("F1", ["<jose\u{301}@example.org>"])
        XCTAssertEqual(PGPKeyGeneration.publicKeyFileName(accent, identities: [:]),
                       "jose_@example.org OpenPGP public key.asc")
        // Nothing left once cleaned: the next user ID, then the fingerprint.
        let cjk = FakeOpenPGPEngine.key("F2", ["山田太郎", "Yamada <y@example.jp>"])
        XCTAssertEqual(PGPKeyGeneration.publicKeyFileName(cjk, identities: [:]),
                       "y@example.jp OpenPGP public key.asc")
        let onlyCJK = FakeOpenPGPEngine.key("F3", ["山田太郎"])
        XCTAssertEqual(PGPKeyGeneration.publicKeyFileName(onlyCJK, identities: [:]), "f3 OpenPGP public key.asc")
        let empty = FakeOpenPGPEngine.key("F4", ["Name <>", "<...>"])
        XCTAssertEqual(PGPKeyGeneration.publicKeyFileName(empty, identities: [:]), "f4 OpenPGP public key.asc")
        // The backups' names are unchanged for an ordinary address.
        XCTAssertEqual(PGPKeyGeneration.backupFileName(address: "Alice.B-c_1@Example.org", .secretKey),
                       "alice.b-c_1@example.org OpenPGP secret key.asc")
        // No user ID: the fingerprint.
        let bare = FakeOpenPGPEngine.key("EEEE0000", [])
        XCTAssertEqual(PGPKeyGeneration.publicKeyFileName(bare, identities: [:]),
                       "\(bare.key.fingerprint.lowercased()) OpenPGP public key.asc")
    }
}
