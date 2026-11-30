#if canImport(DreaMailRPGP)
import XCTest
import GRDB

/// The linked dreamail-openpgp library end to end, through `RPGPEngine`,
/// the database key store and `PGPInspection`: the bindings free what the
/// library returns, the JSON contract holds, and real signatures, cleartext
/// signatures and encrypted messages come out right.
///
/// The keys, signatures and messages are made at run time by GnuPG in a
/// throwaway home directory: no key material is in the repository. GnuPG is
/// part of the macOS runner image; a Mac without it fails here, saying so.
final class RPGPLinkedTests: XCTestCase {

    // MARK: - GnuPG, for making test data only

    private final class GnuPG {
        let gpg: String
        let home: URL

        init() throws {
            let candidates = ["/opt/homebrew/bin/gpg", "/usr/local/bin/gpg", "/usr/bin/gpg"]
            guard let gpg = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                throw NSError(domain: "RPGPLinkedTests", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "GnuPG (gpg) is needed to make test keys; none at \(candidates)"])
            }
            self.gpg = gpg
            // Short: gpg-agent's socket path must fit in sockaddr_un.
            home = URL(fileURLWithPath: "/tmp/mmpgp-\(UUID().uuidString.prefix(8))")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }

        func close() {
            let gpgconf = URL(fileURLWithPath: gpg).deletingLastPathComponent().appendingPathComponent("gpgconf")
            _ = try? run(["--homedir", home.path, "--kill", "all"], tool: gpgconf.path)
            try? FileManager.default.removeItem(at: home)
        }

        @discardableResult
        func run(_ args: [String], tool: String? = nil, input: Data? = nil) throws -> Data {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool ?? gpg)
            process.arguments = tool == nil ? ["--homedir", home.path, "--batch", "--no-tty", "--quiet"] + args : args
            let out = Pipe(), err = Pipe(), inPipe = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = inPipe
            try process.run()
            if let input { inPipe.fileHandleForWriting.write(input) }
            try inPipe.fileHandleForWriting.close()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            _ = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw NSError(domain: "RPGPLinkedTests", code: Int(process.terminationStatus),
                              userInfo: [NSLocalizedDescriptionKey: "gpg \(args.first ?? "") failed"])
            }
            return data
        }

        private func unlock(_ passphrase: String) -> [String] {
            ["--pinentry-mode", "loopback", "--passphrase", passphrase]
        }

        /// A new key (Ed25519 signing primary, Curve25519 encryption subkey);
        /// returns its fingerprint. GnuPG 2.4 marks its keys as taking its
        /// own OCB packet (type 20, not in RFC 9580) and then encrypts to
        /// them with it; unless `gnupgAEAD`, the preferences are reset so it
        /// writes standard SEIPD v1, as other clients do.
        func makeKey(_ userID: String, passphrase: String = "", gnupgAEAD: Bool = false) throws -> String {
            try run(unlock(passphrase) + ["--quick-gen-key", userID, "ed25519", "sign,cert", "never"])
            let listing = String(decoding: try run(["--with-colons", "--list-keys", userID]), as: UTF8.self)
            let fingerprint = try XCTUnwrap(listing.split(separator: "\n")
                .first { $0.hasPrefix("fpr:") }?.split(separator: ":", omittingEmptySubsequences: false)[9])
            try run(unlock(passphrase) + ["--quick-add-key", String(fingerprint), "cv25519", "encr", "never"])
            if !gnupgAEAD {
                try run(unlock(passphrase) + ["--command-fd", "0", "--edit-key", String(fingerprint)],
                        input: Data("setpref AES256 AES128 SHA256 ZLIB\ny\nsave\n".utf8))
            }
            return String(fingerprint)
        }

        func publicKey(_ fpr: String) throws -> Data { try run(["--armor", "--export", fpr]) }
        func secretKey(_ fpr: String, passphrase: String = "") throws -> Data {
            try run(unlock(passphrase) + ["--armor", "--export-secret-keys", fpr])
        }
        func detachedSignature(_ data: Data, by fpr: String) throws -> Data {
            try run(unlock("") + ["--armor", "--local-user", fpr, "--detach-sign"], input: data)
        }
        func clearsign(_ text: String, by fpr: String) throws -> Data {
            try run(unlock("") + ["--local-user", fpr, "--clearsign"], input: Data(text.utf8))
        }
        func encrypt(_ data: Data, to fpr: String, signedBy signer: String?) throws -> Data {
            try run(unlock("") + ["--armor", "--trust-model", "always", "--recipient", fpr, "--encrypt"]
                        + (signer.map { ["--sign", "--local-user", $0] } ?? []), input: data)
        }
        func dearmor(_ data: Data) throws -> Data { try run(["--dearmor"], input: data) }
        func listPackets(_ data: Data) throws -> String {
            String(decoding: try run(unlock("") + ["--list-packets"], input: data), as: UTF8.self)
        }
    }

    private var gnupg: GnuPG!

    override func setUpWithError() throws {
        gnupg = try GnuPG()
    }

    override func tearDown() {
        gnupg?.close()
        gnupg = nil
    }

    private let account = "a@x.com"

    private func makeEngine() throws -> (RPGPEngine, MemorySecretKeys, PGPPassphrases, DatabaseQueue) {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        try q.write { db in
            try Account(id: self.account, displayName: self.account, historyId: nil, lastSyncAt: nil,
                        senderName: "").insert(db)
        }
        let secrets = MemorySecretKeys(), passphrases = PGPPassphrases()
        let store = DatabasePGPKeyStore(accountId: account, database: q, secrets: secrets,
                                        passphrases: passphrases)
        return (RPGPEngine(bindings: LinkedRPGPBindings(), store: store), secrets, passphrases, q)
    }

    private func assertThrows(_ expected: PGPEngineError, file: StaticString = #filePath,
                              line: UInt = #line, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? PGPEngineError, expected, file: file, line: line)
        }
    }

    // MARK: - Tests

    func testSignaturesVerifyThroughTheLinkedLibrary() async throws {
        let alice = try gnupg.makeKey("Alice Example <alice@example.org>")
        let (engine, _, _, q) = try makeEngine()
        let signedPart = Data("Content-Type: text/plain; charset=utf-8\r\n\r\nHello Bob\r\n".utf8)
        let signature = try gnupg.detachedSignature(signedPart, by: alice)

        // No key yet: "cannot verify", never valid and never an error.
        let before = try await engine.verifyDetached(signedData: signedPart, signature: signature)
        guard case .unknownKey = before.first, before.count == 1 else { return XCTFail("\(before)") }

        let imported = try await engine.importKeys(try gnupg.publicKey(alice))
        XCTAssertEqual(imported.map(\.key.fingerprint), [alice])
        XCTAssertEqual(imported.first?.userIDs, ["Alice Example <alice@example.org>"])
        XCTAssertEqual(imported.first?.hasSecretKey, false)

        let good = try await engine.verifyDetached(signedData: signedPart, signature: signature)
        guard case .good(let signer) = good.first else { return XCTFail("\(good)") }
        XCTAssertEqual(signer.key.fingerprint, alice)
        let tampered = Data("Content-Type: text/plain; charset=utf-8\r\n\r\nHello Bab\r\n".utf8)
        let bad = try await engine.verifyDetached(signedData: tampered, signature: signature)
        XCTAssertEqual(bad, [.bad])

        // The whole path from a raw PGP/MIME message.
        let raw = Data(("""
            From: Alice Example <alice@example.org>\r
            To: Bob <bob@example.org>\r
            Subject: Signed\r
            MIME-Version: 1.0\r
            Content-Type: multipart/signed; micalg=pgp-sha256; protocol="application/pgp-signature"; boundary="sig"\r
            \r
            --sig\r

            """ + String(decoding: signedPart, as: UTF8.self) + """
            \r
            --sig\r
            Content-Type: application/pgp-signature; name="signature.asc"\r
            \r

            """ + String(decoding: signature, as: UTF8.self) + "\r\n--sig--\r\n").utf8)
        let checked = await PGPInspection.security(ofRaw: raw, engine: engine, enabled: true)
        let security = try XCTUnwrap(checked)
        let indicator = PGPSecurityRules.indicator(for: security)
        XCTAssertEqual(indicator.reason, .signed(address: "alice@example.org"))
        XCTAssertEqual(PGPDisplay.body(for: security, indicator: indicator), .text("Hello Bob\r\n"))

        // The certificate is in the database as the library re-serialized it.
        let rows = try await q.read { try PGPKeyTable.rows($0, accountId: self.account) }
        XCTAssertEqual(rows.map(\.fingerprint), [alice])
        XCTAssertTrue(String(decoding: rows[0].certificate, as: UTF8.self)
            .hasPrefix("-----BEGIN PGP PUBLIC KEY BLOCK-----"))
    }

    func testCleartextSignatureThroughTheLinkedLibrary() async throws {
        let alice = try gnupg.makeKey("Alice Example <alice@example.org>")
        let (engine, _, _, _) = try makeEngine()
        _ = try await engine.importKeys(try gnupg.publicKey(alice))
        let signed = try gnupg.clearsign("Meet at noon.\n- dashes\n", by: alice)
        let result = try await engine.verifyCleartext(signed)
        guard case .good = result.signatures.first else { return XCTFail("\(result.signatures)") }
        XCTAssertTrue(String(decoding: result.signedText, as: UTF8.self).contains("Meet at noon."))

        let forged = Data(String(decoding: signed, as: UTF8.self)
            .replacingOccurrences(of: "noon", with: "dawn").utf8)
        let forgedResult = try await engine.verifyCleartext(forged)
        XCTAssertEqual(forgedResult.signatures, [.bad])
    }

    func testDecryptionWithAnImportedSecretKey() async throws {
        let alice = try gnupg.makeKey("Alice Example <alice@example.org>")
        let bob = try gnupg.makeKey("Bob <bob@example.org>")
        let (engine, secrets, _, q) = try makeEngine()
        _ = try await engine.importKeys(try gnupg.publicKey(alice))
        let message = try gnupg.encrypt(Data("Content-Type: text/plain\r\n\r\nThe plan\r\n".utf8),
                                        to: bob, signedBy: alice)

        await assertThrows(.noSecretKey) { _ = try await engine.decrypt(message) }

        let imported = try await engine.importSecretKeys(try gnupg.secretKey(bob))
        XCTAssertEqual(imported.map(\.key.fingerprint), [bob])
        XCTAssertEqual(Array(secrets.stored.keys), [PGPSecretKeyOwner(accountId: account,
                                                                      key: PGPKeyReference(fingerprint: bob))])
        // Only the flag is in the database; the certificate row holds a
        // public block.
        let row = try await q.read { try PGPKeyTable.rows($0, accountId: self.account) }
            .first { $0.fingerprint == bob }
        XCTAssertEqual(row?.hasSecretKey, true)
        XCTAssertTrue(String(decoding: row?.certificate ?? Data(), as: UTF8.self)
            .hasPrefix("-----BEGIN PGP PUBLIC KEY BLOCK-----"))

        let decrypted = try await engine.decrypt(message)
        XCTAssertEqual(decrypted.plaintext, Data("Content-Type: text/plain\r\n\r\nThe plan\r\n".utf8))
        guard case .good(let signer) = decrypted.signatures.first else {
            return XCTFail("\(decrypted.signatures)")
        }
        XCTAssertEqual(signer.key.fingerprint, alice)

        let listed = try await engine.keys()
        XCTAssertEqual(Set(listed.map(\.key.fingerprint)), [alice, bob])
        XCTAssertEqual(listed.first { $0.key.fingerprint == bob }?.hasSecretKey, true)

        // Deleted means gone: both halves.
        try await engine.deleteKey(PGPKeyReference(fingerprint: bob))
        XCTAssertEqual(secrets.stored, [:])
        let left = try await engine.keys()
        XCTAssertEqual(left.map(\.key.fingerprint), [alice])
        await assertThrows(.noSecretKey) { _ = try await engine.decrypt(message) }
    }

    func testALockedKeyNeedsItsPassphrase() async throws {
        let bob = try gnupg.makeKey("Bob <bob@example.org>", passphrase: "correct horse")
        let (engine, _, passphrases, _) = try makeEngine()
        _ = try await engine.importSecretKeys(try gnupg.secretKey(bob, passphrase: "correct horse"))
        let message = try gnupg.encrypt(Data("secret".utf8), to: bob, signedBy: nil)

        await assertThrows(.passphraseRequired) { _ = try await engine.decrypt(message) }
        passphrases.set(Data("wrong".utf8), accountId: account)
        await assertThrows(.passphraseRequired) { _ = try await engine.decrypt(message) }
        passphrases.set(Data("correct horse".utf8), accountId: account)
        let decrypted = try await engine.decrypt(message)
        XCTAssertEqual(decrypted.plaintext, Data("secret".utf8))
    }

    /// GnuPG wrote its own OCB packet (type 20), not SEIPD (type 18). By
    /// tag: GnuPG versions name the packet differently ("aead" in 2.4.4,
    /// "ocb" later).
    private func assertGnuPGOCB(_ message: Data, file: StaticString = #filePath, line: UInt = #line) throws {
        let packets = try gnupg.listPackets(message)
        XCTAssertTrue(packets.contains(" tag=20 "), packets, file: file, line: line)
        XCTAssertFalse(packets.contains(" tag=18 "), packets, file: file, line: line)
    }

    /// GnuPG's own OCB packet (type 20, not in RFC 9580), which GnuPG 2.4
    /// sends by default to keys it generated, decrypts since library v0.1.1.
    /// Edited or truncated, it is an error, never plaintext, and reads like
    /// any other failed decryption.
    func testAGnuPGOCBMessage() async throws {
        let bob = try gnupg.makeKey("Bob <bob@example.org>", gnupgAEAD: true)
        let (engine, _, _, _) = try makeEngine()
        _ = try await engine.importSecretKeys(try gnupg.secretKey(bob))
        let message = try gnupg.encrypt(Data("secret".utf8), to: bob, signedBy: nil)
        try assertGnuPGOCB(message)
        let decrypted = try await engine.decrypt(message)
        XCTAssertEqual(decrypted.plaintext, Data("secret".utf8))

        // The packet ends with the last chunk's tag, then the final tag
        // (16 bytes each); the last ciphertext byte is just before them.
        let binary = try gnupg.dearmor(message)
        var ciphertext = binary
        ciphertext[ciphertext.count - 33] ^= 0x01
        var finalTag = binary
        finalTag[finalTag.count - 1] ^= 0x01
        let edited: [(String, Data, PGPEngineError?)] = [
            ("ciphertext", ciphertext, .notIntegrityProtected),
            ("final tag", finalTag, .notIntegrityProtected),
            ("truncated", Data(binary.dropLast(16)), nil),
        ]
        for (name, bytes, expected) in edited {
            do {
                let out = try await engine.decrypt(bytes)
                XCTFail("\(name): decrypted \(out.plaintext.count) bytes of an edited message")
            } catch {
                let failure = try XCTUnwrap(error as? PGPEngineError, "\(name): \(error)")
                if let expected { XCTAssertEqual(failure, expected, name) }
                let security = PGPMessageSecurity(encryption: .failed(failure), signature: .unsigned,
                                                  fromHeader: "Alice <alice@example.org>")
                let body = PGPDisplay.body(for: security, indicator: PGPSecurityRules.indicator(for: security))
                guard case .notice(let notice) = body else { return XCTFail("\(name): \(body)") }
                XCTAssertEqual(notice.text, "This message could not be decrypted.", name)
            }
        }
    }

    /// The library's own verdict on what DreaMail can do outbound: GnuPG's
    /// RSA and legacy EdDSA keys do not qualify; a key the library makes does.
    func testOutboundVerdictsOfGnuPGAndGeneratedKeys() async throws {
        let (engine, _, _, _) = try makeEngine()
        let legacy = try gnupg.makeKey("Alice Example <alice@example.org>")
        try gnupg.run(["--pinentry-mode", "loopback", "--passphrase", "",
                       "--quick-gen-key", "Rita RSA <rita@example.org>", "rsa2048", "sign,cert", "never"])
        let listing = String(decoding: try gnupg.run(["--with-colons", "--list-keys", "rita@example.org"]),
                             as: UTF8.self)
        let rsa = try XCTUnwrap(listing.split(separator: "\n").first { $0.hasPrefix("fpr:") }?
            .split(separator: ":", omittingEmptySubsequences: false)[9])

        for fingerprint in [legacy, String(rsa)] {
            let keys = try await engine.inspectKeys(try gnupg.publicKey(fingerprint))
            XCTAssertEqual(keys.map(\.canSignOutbound), [false], fingerprint)
            XCTAssertEqual(keys.map(\.canEncryptOutbound), [false], fingerprint)
        }

        let made = try await engine.generateKey(PGPKeyGenerationRequest(userID: "Bob <bob@example.org>"),
                                                passphrase: bobPassphrase)
        let modern = try await engine.inspectKeys(made.publicKey)
        XCTAssertEqual(modern.map(\.canSignOutbound), [true])
        XCTAssertEqual(modern.map(\.canEncryptOutbound), [true])
    }

    /// The round trip above with both keys at GnuPG 2.4's default
    /// preferences, so GnuPG writes its OCB packet, signed inside.
    func testRoundTripWithGnuPGDefaultPreferences() async throws {
        let alice = try gnupg.makeKey("Alice Example <alice@example.org>", gnupgAEAD: true)
        let bob = try gnupg.makeKey("Bob <bob@example.org>", gnupgAEAD: true)
        let (engine, _, _, _) = try makeEngine()
        _ = try await engine.importKeys(try gnupg.publicKey(alice))
        _ = try await engine.importSecretKeys(try gnupg.secretKey(bob))
        let body = Data("Content-Type: text/plain\r\n\r\nThe plan\r\n".utf8)
        let message = try gnupg.encrypt(body, to: bob, signedBy: alice)
        try assertGnuPGOCB(message)

        let decrypted = try await engine.decrypt(message)
        XCTAssertEqual(decrypted.plaintext, body)
        guard decrypted.signatures.count == 1, case .good(let signer) = decrypted.signatures.first else {
            return XCTFail("\(decrypted.signatures)")
        }
        XCTAssertEqual(signer.key.fingerprint, alice)
    }

    // MARK: - Outbound (scope C), with keys the library makes at run time

    private let alicePassphrase = Data("alice's passphrase".utf8)
    private let bobPassphrase = Data("bob's passphrase".utf8)

    private func assertOutbound(_ expected: PGPOutboundError, file: StaticString = #filePath,
                                line: UInt = #line, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? PGPOutboundError, expected, "\(error)", file: file, line: line)
        }
    }

    /// A key made by the library and imported into `engine`'s store, as a
    /// secret key from a file is. rPGP 0.21.1 refuses about one Ed25519
    /// key in 256 when it reads one back (a seed starting with 0x00, which
    /// the import reports as `.malformed`): only then is a new key made,
    /// twice at most, so the defect does not make these tests fail. Every
    /// other failure, of the generation or of the import, fails at once.
    private func generatedKey(_ userID: String, passphrase: Data,
                              into engine: RPGPEngine) async throws -> PGPGeneratedKey {
        for attempt in 1...3 {
            let key = try await engine.generateKey(PGPKeyGenerationRequest(userID: userID), passphrase: passphrase)
            do {
                let imported = try await engine.importSecretKeys(key.secretKey)
                XCTAssertEqual(imported.map(\.key), [key.summary.key])
                return key
            } catch PGPEngineError.malformed where attempt < 3 {
                // Nothing of the refused key stays behind.
                try? await engine.deleteKey(key.summary.key)
            }
        }
        preconditionFailure("the last attempt returns or throws")
    }

    /// The backup's revocation file is neutralized as GnuPG does it:
    /// imported as it is, it revokes nothing; with the colon removed, it
    /// does (so it is a real revocation).
    func testTheRevocationFileImportedAsItIsRevokesNothing() async throws {
        let (engine, _, _, _) = try makeEngine()
        let alice = try await generatedKey("Alice Example <alice@example.org>", passphrase: alicePassphrase,
                                           into: engine)
        // The stored certificate, not `keys()`: that lists the secret key
        // first, which carries no revocation.
        func storedValidity() async throws -> PGPKeyValidity? {
            let stored = try await engine.store.certificate(alice.summary.key)
            let cert = try XCTUnwrap(stored)
            return try await engine.inspectKeys(cert).first { $0.key == alice.summary.key }?.validity
        }
        // The check of a key just made reads it as the import did.
        let readBack = try await engine.readSecretKeys(alice.secretKey)
        XCTAssertEqual(readBack.map(\.key), [alice.summary.key])
        let file = PGPKeyBackup.contents(.revocation, of: alice)
        // The library finds armor after the colon: DreaMail refuses the file.
        do {
            _ = try await engine.importKeys(file)
            XCTFail("a neutralized revocation must not be imported")
        } catch {
            XCTAssertEqual(error as? PGPEngineError, .malformed)
        }
        do {
            _ = try await engine.importSecretKeys(file)
            XCTFail("nor imported as a secret key")
        } catch {
            XCTAssertEqual(error as? PGPEngineError, .malformed)
        }
        do {
            _ = try await engine.inspectKeys(file)
            XCTFail("nor shown for import")
        } catch {
            XCTAssertEqual(error as? PGPEngineError, .malformed)
        }
        let afterNeutralized = try await storedValidity()
        XCTAssertEqual(afterNeutralized, .valid)

        let text = String(decoding: file, as: UTF8.self)
        let restored = Data(text.replacingOccurrences(of: ":-----BEGIN ", with: "-----BEGIN ").utf8)
        _ = try await engine.importKeys(restored)
        let afterRestored = try await storedValidity()
        XCTAssertEqual(afterRestored, .revoked)
    }

    /// Each key type the library offers makes a v6 key whose algorithms
    /// the summary states, at generation and when the certificate is read.
    /// Keys are made at run time; nothing is stored.
    func testEachProfileMakesTheKeyTypeItNames() async throws {
        let (engine, _, _, _) = try makeEngine()
        let expected: [PGPKeyProfile: String] = [.modern: "Ed25519 / X25519 · v6",
                                                  .nistCurves: "ECDSA / ECDH · v6"]
        let offered = try await engine.capabilities().profiles
        XCTAssertEqual(Set(offered), Set(expected.keys))
        for profile in offered {
            let key = try await engine.generateKey(
                PGPKeyGenerationRequest(userID: "Alice Example <alice@example.org>", profile: profile),
                passphrase: alicePassphrase)
            XCTAssertEqual(key.profile, profile)
            XCTAssertEqual(PGPKeyAlgorithms.text(for: key.summary), expected[profile])
            let read = try await engine.inspectKeys(key.publicKey)
            XCTAssertEqual(read.map { PGPKeyAlgorithms.text(for: $0) }, [expected[profile]])
        }
    }

    func testAGeneratedKeySignsAndItsSignatureVerifies() async throws {
        let (engine, secrets, passphrases, q) = try makeEngine()
        let capabilities = try await engine.capabilities()
        XCTAssertEqual(capabilities.policyVersion, 1)
        XCTAssertTrue(capabilities.operations.isSuperset(of: [
            "generate_key", "sign_detached", "plan_encryption", "encrypt", "sign_encrypt"]))
        XCTAssertEqual(capabilities.profiles, [.modern, .nistCurves])
        XCTAssertTrue(capabilities.defaults.encryptToSelf)

        let alice = try await generatedKey("Alice Example <alice@example.org>", passphrase: alicePassphrase,
                                           into: engine)
        XCTAssertEqual(alice.summary.userIDs, ["Alice Example <alice@example.org>"])
        XCTAssertEqual(alice.summary.validity, .valid)
        XCTAssertNotNil(alice.summary.expires, "a generated key expires")
        XCTAssertEqual(alice.profile, .modern)
        XCTAssertTrue(String(decoding: alice.publicKey, as: UTF8.self)
            .hasPrefix("-----BEGIN PGP PUBLIC KEY BLOCK-----"))
        XCTAssertTrue(String(decoding: alice.secretKey, as: UTF8.self)
            .hasPrefix("-----BEGIN PGP " + "PRIVATE KEY BLOCK-----"))
        let revocation = try await engine.inspectKeys(alice.revocation)
        XCTAssertEqual(revocation.map(\.key), [alice.summary.key])
        XCTAssertEqual(revocation.map(\.validity), [.revoked], "the revocation certificate revokes the key")
        // The secret half in the secret store, a public block in the database.
        XCTAssertEqual(Array(secrets.stored.keys), [PGPSecretKeyOwner(accountId: account, key: alice.summary.key)])
        let rows = try await q.read { try PGPKeyTable.rows($0, accountId: self.account) }
        XCTAssertEqual(rows.map(\.hasSecretKey), [true])
        XCTAssertTrue(String(decoding: rows[0].certificate, as: UTF8.self)
            .hasPrefix("-----BEGIN PGP PUBLIC KEY BLOCK-----"))

        let entity = Data("Content-Type: text/plain; charset=utf-8\r\n\r\nHello Bob\r\n".utf8)
        await assertOutbound(.passphraseRequired) { _ = try await engine.signDetached(entity, signer: alice.summary.key) }
        passphrases.set(Data("wrong".utf8), accountId: account)
        await assertOutbound(.badPassphrase) { _ = try await engine.signDetached(entity, signer: alice.summary.key) }
        passphrases.set(alicePassphrase, accountId: account)
        let signed = try await engine.signDetached(entity, signer: alice.summary.key)
        XCTAssertEqual(signed.hash, .sha256)
        let signature = signed.armored
        XCTAssertTrue(String(decoding: signature, as: UTF8.self).hasPrefix("-----BEGIN PGP SIGNATURE-----"))

        let verified = try await engine.verifyDetached(signedData: entity, signature: signature)
        guard verified.count == 1, case .good(let signer) = verified.first else { return XCTFail("\(verified)") }
        XCTAssertEqual(signer.key, alice.summary.key)
        let tampered = Data("Content-Type: text/plain; charset=utf-8\r\n\r\nHello Bab\r\n".utf8)
        let bad = try await engine.verifyDetached(signedData: tampered, signature: signature)
        XCTAssertEqual(bad, [.bad])
    }

    func testEncryptionReachesTheRecipientAndTheSender() async throws {
        let (aliceEngine, _, alicePassphrases, _) = try makeEngine()
        let (bobEngine, _, bobPassphrases, _) = try makeEngine()
        let alice = try await generatedKey("Alice Example <alice@example.org>", passphrase: alicePassphrase,
                                           into: aliceEngine)
        let bob = try await generatedKey("Bob <bob@example.org>", passphrase: bobPassphrase, into: bobEngine)
        _ = try await aliceEngine.importKeys(bob.publicKey)
        _ = try await bobEngine.importKeys(alice.publicKey)
        alicePassphrases.set(alicePassphrase, accountId: account)
        bobPassphrases.set(bobPassphrase, accountId: account)

        let request = PGPEncryptionRequest(sender: alice.summary.key, recipients: [bob.summary.key])
        let plan = try await aliceEngine.planEncryption(request)
        XCTAssertEqual(plan.cipher, .aes256)
        XCTAssertEqual(Set(plan.recipients.map(\.key)), [alice.summary.key, bob.summary.key],
                       "always to the sender too")

        let body = Data("Content-Type: text/plain\r\n\r\nThe plan\r\n".utf8)
        let message = try await aliceEngine.encrypt(body, request)
        let signed = try await aliceEngine.signEncrypt(body, request)
        XCTAssertEqual(message.plan, plan)
        XCTAssertEqual(signed.plan, plan)
        XCTAssertFalse(String(decoding: message.armored, as: UTF8.self).contains("The plan"))
        XCTAssertFalse(String(decoding: signed.armored, as: UTF8.self).contains("The plan"))

        // Every planned recipient, the sender included (encrypted to self),
        // reads both messages with its own key; the signed one verifies.
        let holders = [alice.summary.key: aliceEngine, bob.summary.key: bobEngine]
        for recipient in plan.recipients {
            let engine = try XCTUnwrap(holders[recipient.key], "\(recipient.key)")
            let plain = try await engine.decrypt(message.armored)
            XCTAssertEqual(plain.plaintext, body)
            XCTAssertEqual(plain.signatures, [])
            let opened = try await engine.decrypt(signed.armored)
            XCTAssertEqual(opened.plaintext, body)
            guard opened.signatures.count == 1, case .good(let signer) = opened.signatures.first else {
                XCTFail("\(recipient.key): \(opened.signatures)")
                continue
            }
            XCTAssertEqual(signer.key, alice.summary.key)
        }
    }

    /// Compose encryption end to end (plan item 7): `PGPCenter` picks each
    /// To and Cc recipient's stored key, encrypts (and with Sign, signs
    /// inside) through the linked library, and the message each recipient
    /// and the sender receive reads back through `PGPInspection` with their
    /// own key. A recipient without a key gets nothing encrypted.
    @MainActor
    func testComposeEncryptionReadsBackForEveryRecipientAndTheSender() async throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        try await q.write { db in
            try Account(id: self.account, displayName: self.account, historyId: nil, lastSyncAt: nil,
                        senderName: "").insert(db)
        }
        let secrets = MemorySecretKeys()
        let center = PGPCenter(database: q, enabled: true, secrets: secrets,
                               makeEngine: { RPGPEngine(bindings: LinkedRPGPBindings(), store: $0) },
                  forgetSendPermission: { _ in })
        let from = "alice@example.org"
        let alice = try await center.generateKey(accountId: account, name: "Alice Example", address: from,
                                                 passphrase: alicePassphrase)
        try await DatabasePGPKeyStore(accountId: account, database: q, secrets: secrets,
                                      passphrases: PGPPassphrases())
            .addGeneratedKey(alice, address: from)

        let carolPassphrase = Data("carol's passphrase".utf8)
        let (bobEngine, _, bobPassphrases, _) = try makeEngine()
        let (carolEngine, _, carolPassphrases, _) = try makeEngine()
        let bob = try await generatedKey("Bob <bob@example.org>", passphrase: bobPassphrase, into: bobEngine)
        let carol = try await generatedKey("Carol <carol@example.org>", passphrase: carolPassphrase,
                                           into: carolEngine)
        _ = try await center.importKeys(bob.publicKey, accountId: account, secret: false)
        _ = try await center.importKeys(carol.publicKey, accountId: account, secret: false)
        for engine in [bobEngine, carolEngine] { _ = try await engine.importKeys(alice.publicKey) }
        bobPassphrases.set(bobPassphrase, accountId: account)
        carolPassphrases.set(carolPassphrase, accountId: account)
        let alicePassphrases = PGPPassphrases()
        alicePassphrases.set(alicePassphrase, accountId: account)
        let aliceReader = RPGPEngine(bindings: LinkedRPGPBindings(),
                                     store: DatabasePGPKeyStore(accountId: account, database: q, secrets: secrets,
                                                                passphrases: alicePassphrases))

        let readiness = await center.encryptionReadiness(
            accountId: account, address: from,
            recipients: ["bob@example.org", "carol@example.org", "dave@example.org"])
        XCTAssertEqual(readiness?.sender, .ready(alice.summary.key))
        XCTAssertEqual(readiness?.recipients.map(\.state),
                       [.ready(bob.summary.key), .ready(carol.summary.key), .noKey])

        let envelope = MIMEBuilder.Envelope(from: "Alice Example <alice@example.org>", to: "Bob <bob@example.org>",
                                            cc: "carol@example.org", subject: "Plan", messageId: "<1@example.org>")
        let content = MIMEBuilder.Content(bodyText: "The plan\n")
        for sign in [false, true] {
            let raw = try await center.encryptedMessage(envelope, content, accountId: account, address: from,
                                                        sign: sign, passphrase: sign ? alicePassphrase : nil)
            XCTAssertTrue(PGPComposeEncryption.isEncrypted(raw: raw))
            XCTAssertFalse(String(decoding: raw, as: UTF8.self).contains("VGhlIHBsYW4"), "no cleartext body")
            XCTAssertEqual(RawMIME.parse(raw).header("subject"), "Plan")
            for (name, engine) in [("alice", aliceReader), ("bob", bobEngine), ("carol", carolEngine)] {
                let checked = await PGPInspection.security(ofRaw: raw, engine: engine, enabled: true)
                guard case .decrypted(let result, coversWholeMessage: true)? = checked?.encryption else {
                    XCTFail("\(name), sign \(sign): \(String(describing: checked))")
                    continue
                }
                let part = RawMIME.parse(result.plaintext)
                XCTAssertEqual(part.header("content-type"), "text/plain; charset=UTF-8", name)
                XCTAssertEqual(String(decoding: RawMIME.decodedBody(part, in: result.plaintext), as: UTF8.self),
                               "The plan\r\n", name)
                if sign {
                    guard result.signatures.count == 1, case .good(let signer) = result.signatures.first else {
                        XCTFail("\(name): \(result.signatures)")
                        continue
                    }
                    XCTAssertEqual(signer.key, alice.summary.key, name)
                } else {
                    XCTAssertEqual(result.signatures, [], name)
                }
            }
        }

        // Dave has no key: refused before anything is encrypted.
        var toDave = envelope
        toDave.cc = "dave@example.org"
        do {
            _ = try await center.encryptedMessage(toDave, content, accountId: account, address: from,
                                                  sign: true, passphrase: alicePassphrase)
            XCTFail("a recipient without a key must block the message")
        } catch {
            XCTAssertEqual(error as? PGPComposeEncryptionError, .recipientsNotReady(["dave@example.org"]))
        }
    }

    /// The library's refusals reach the caller as their own cases, and none
    /// of them comes with output.
    func testOutboundErrorsFromTheLinkedLibrary() async throws {
        let (engine, _, passphrases, _) = try makeEngine()
        await assertOutbound(.passphraseRequired) {
            _ = try await engine.generateKey(PGPKeyGenerationRequest(userID: "Alice <alice@example.org>"),
                                             passphrase: Data())
        }
        await assertOutbound(.invalidOptions) {
            _ = try await engine.generateKey(PGPKeyGenerationRequest(userID: "Alice\n<alice@example.org>"),
                                             passphrase: self.alicePassphrase)
        }
        await assertOutbound(.invalidOptions) {
            _ = try await engine.generateKey(PGPKeyGenerationRequest(userID: "Alice <alice@example.org>",
                                                                     expiresInSeconds: 0),
                                             passphrase: self.alicePassphrase)
        }

        let alice = try await generatedKey("Alice Example <alice@example.org>", passphrase: alicePassphrase,
                                           into: engine)
        passphrases.set(alicePassphrase, accountId: account)
        let body = Data("secret".utf8)
        let stranger = PGPKeyReference(fingerprint: String(repeating: "AB", count: 32))
        let toStranger = PGPEncryptionRequest(sender: alice.summary.key, recipients: [stranger])
        await assertOutbound(.recipientKeyNotAccepted) { _ = try await engine.planEncryption(toStranger) }
        await assertOutbound(.recipientKeyNotAccepted) { _ = try await engine.encrypt(body, toStranger) }
        await assertOutbound(.noSecretKey) { _ = try await engine.signDetached(body, signer: stranger) }

        // A GnuPG 2.4 key (v4, legacy EdDSA and Curve25519) is outside the
        // outbound policy. Its public half only: no GnuPG secret key is read.
        let carol = try gnupg.makeKey("Carol <carol@example.org>")
        _ = try await engine.importKeys(try gnupg.publicKey(carol))
        let toCarol = PGPEncryptionRequest(sender: alice.summary.key, recipients: [PGPKeyReference(fingerprint: carol)])
        await assertOutbound(.policyViolation) { _ = try await engine.planEncryption(toCarol) }
        await assertOutbound(.policyViolation) { _ = try await engine.encrypt(body, toCarol) }

        // The revocation certificate, imported later, stops the key for
        // signing and for encryption to self.
        let toSelf = PGPEncryptionRequest(sender: alice.summary.key, recipients: [alice.summary.key])
        _ = try await engine.encrypt(body, toSelf)
        let revoked = try await engine.importKeys(alice.revocation)
        XCTAssertEqual(revoked.map(\.validity), [.revoked])
        await assertOutbound(.keyRevoked) { _ = try await engine.signDetached(body, signer: alice.summary.key) }
        await assertOutbound(.keyRevoked) { _ = try await engine.encrypt(body, toSelf) }
        await assertOutbound(.keyRevoked) { _ = try await engine.signEncrypt(body, toSelf) }
    }

    func testTheLibraryRefusesJunk() async throws {
        let (engine, _, _, q) = try makeEngine()
        await assertThrows(.malformed) { _ = try await engine.importKeys(Data("not a key".utf8)) }
        await assertThrows(.malformed) { _ = try await engine.importSecretKeys(Data("not a key".utf8)) }
        let none = try await q.read { try PGPKeyRecord.fetchCount($0) }
        XCTAssertEqual(none, 0)
        let bindings = LinkedRPGPBindings()
        let reply = bindings.inspectKeys(Data(), 1_800_000_000)
        XCTAssertEqual(try? RPGPReply.decode(reply.json), nil, "an empty input is not a key")
        // A refused clock is an error, never read as 1970.
        XCTAssertThrowsError(try RPGPReply.decode(bindings.importPublic(Data("x".utf8), 0).json))
    }
}
#endif
