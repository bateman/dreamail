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
        /// writes standard SEIPD v1, as other clients do. A key the library
        /// cannot read back is deleted and made again (`RPGPAcceptedKeys`);
        /// it is checked unprotected, then given its passphrase.
        func makeKey(_ userID: String, passphrase: String = "", gnupgAEAD: Bool = false) async throws -> String {
            let fingerprint = try await RPGPAcceptedKeys.make("GnuPG key \(userID)", {
                () throws -> (key: String, secretKey: Data) in
                let fingerprint = try newKey(userID, gnupgAEAD: gnupgAEAD)
                return (fingerprint, try secretKey(fingerprint))
            }, discard: { (fingerprint: String) in
                _ = try run(["--yes", "--delete-secret-and-public-key", fingerprint])
            })
            if !passphrase.isEmpty { try run(unlock(passphrase) + ["--passwd", fingerprint]) }
            return fingerprint
        }

        private func newKey(_ userID: String, gnupgAEAD: Bool) throws -> String {
            try run(unlock("") + ["--quick-gen-key", userID, "ed25519", "sign,cert", "never"])
            let listing = String(decoding: try run(["--with-colons", "--list-keys", userID]), as: UTF8.self)
            let fingerprint = try XCTUnwrap(listing.split(separator: "\n")
                .first { $0.hasPrefix("fpr:") }?.split(separator: ":", omittingEmptySubsequences: false)[9])
            try run(unlock("") + ["--quick-add-key", String(fingerprint), "cv25519", "encr", "never"])
            if !gnupgAEAD {
                try run(unlock("") + ["--command-fd", "0", "--edit-key", String(fingerprint)],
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
        let alice = try await gnupg.makeKey("Alice Example <alice@example.org>")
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
        let alice = try await gnupg.makeKey("Alice Example <alice@example.org>")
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
        let alice = try await gnupg.makeKey("Alice Example <alice@example.org>")
        let bob = try await gnupg.makeKey("Bob <bob@example.org>")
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
        let bob = try await gnupg.makeKey("Bob <bob@example.org>", passphrase: "correct horse")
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
        let bob = try await gnupg.makeKey("Bob <bob@example.org>", gnupgAEAD: true)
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
        let legacy = try await gnupg.makeKey("Alice Example <alice@example.org>")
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

        let made = try await libraryKey(PGPKeyGenerationRequest(userID: "Bob <bob@example.org>"),
                                        passphrase: bobPassphrase, by: engine)
        let modern = try await engine.inspectKeys(made.publicKey)
        XCTAssertEqual(modern.map(\.canSignOutbound), [true])
        XCTAssertEqual(modern.map(\.canEncryptOutbound), [true])
    }

    /// The round trip above with both keys at GnuPG 2.4's default
    /// preferences, so GnuPG writes its OCB packet, signed inside.
    func testRoundTripWithGnuPGDefaultPreferences() async throws {
        let alice = try await gnupg.makeKey("Alice Example <alice@example.org>", gnupgAEAD: true)
        let bob = try await gnupg.makeKey("Bob <bob@example.org>", gnupgAEAD: true)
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
    /// secret key from a file is.
    private func generatedKey(_ userID: String, passphrase: Data,
                              into engine: RPGPEngine) async throws -> PGPGeneratedKey {
        let key = try await libraryKey(PGPKeyGenerationRequest(userID: userID), passphrase: passphrase, by: engine)
        let imported = try await engine.importSecretKeys(key.secretKey)
        XCTAssertEqual(imported.map(\.key), [key.summary.key])
        return key
    }

    /// A key made by the library that it reads back (`RPGPAcceptedKeys`).
    private func libraryKey(_ request: PGPKeyGenerationRequest, passphrase: Data,
                            by engine: RPGPEngine) async throws -> PGPGeneratedKey {
        try await RPGPAcceptedKeys.make("library key \(request.userID)") {
            let key = try await engine.generateKey(request, passphrase: passphrase)
            return (key, key.secretKey)
        }
    }

    /// A key made by `PGPCenter.generateKey`, which reads it back itself
    /// (three tries); through `RPGPAcceptedKeys` like every other test key.
    private func centerKey(_ center: PGPCenter, accountId: String, name: String, address: String,
                           passphrase: Data) async throws -> PGPGeneratedKey {
        try await RPGPAcceptedKeys.make("app key \(address)") {
            let key = try await center.generateKey(accountId: accountId, name: name, address: address,
                                                   passphrase: passphrase)
            return (key, key.secretKey)
        }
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
            let key = try await libraryKey(
                PGPKeyGenerationRequest(userID: "Alice Example <alice@example.org>", profile: profile),
                passphrase: alicePassphrase, by: engine)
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
        let alice = try await centerKey(center, accountId: account, name: "Alice Example", address: from,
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

    /// A message signed in the app (A's key, made at run time) as each
    /// account sees it, through `PGPCenter.check` as the message view runs
    /// it: A's Sent copy is signed; B's Inbox copy, as Gmail delivers it,
    /// says "can't verify: unknown key" while B lacks A's key (with Import
    /// key), and is signed once B imports it. B has a key of its own, as in
    /// the owner's test. It takes the well-formed `protocol` path, which the
    /// code before this branch handles the same way: a regression guard, not
    /// a reproduction of the missing indicator seen on a real Inbox copy.
    @MainActor
    func testASignedMessageAsTheSenderAndTheRecipientSeeIt() async throws {
        let aliceAccount = "alice@example.org", bobAccount = "bob@example.org"
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        try await q.write { db in
            for id in [aliceAccount, bobAccount] {
                try Account(id: id, displayName: id, historyId: nil, lastSyncAt: nil, senderName: "").insert(db)
            }
        }
        let secrets = MemorySecretKeys()
        let center = PGPCenter(database: q, enabled: true, secrets: secrets,
                               makeEngine: { RPGPEngine(bindings: LinkedRPGPBindings(), store: $0) },
                  forgetSendPermission: { _ in })
        var publicKeys: [String: Data] = [:]
        for (account, name, passphrase) in [(aliceAccount, "Alice Example", alicePassphrase),
                                            (bobAccount, "Bob", bobPassphrase)] {
            let key = try await centerKey(center, accountId: account, name: name, address: account,
                                          passphrase: passphrase)
            try await DatabasePGPKeyStore(accountId: account, database: q, secrets: secrets,
                                          passphrases: PGPPassphrases())
                .addGeneratedKey(key, address: account)
            publicKeys[account] = key.publicKey
        }

        let envelope = MIMEBuilder.Envelope(from: "Alice Example <alice@example.org>", to: "Bob <bob@example.org>",
                                            subject: "Signed", messageId: "<s1@example.org>")
        let content = MIMEBuilder.Content(bodyText: "Hello Bob\n", bodyHTML: "<p>Hello Bob</p>")
        let sent = try await center.signedMessage(envelope, content, accountId: aliceAccount,
                                                  address: aliceAccount, passphrase: alicePassphrase)
        let delivered = Self.asDelivered(sent)

        func message(_ account: String, label: String) -> Message {
            Message(id: "\(account):m1", accountId: account, gmailId: "m1", threadId: "\(account):t1",
                    fromHeader: "Alice Example <alice@example.org>", toHeader: "Bob <bob@example.org>",
                    ccHeader: "", subject: "Signed", date: Date(timeIntervalSince1970: 1_800_000_000),
                    snippet: "Hello Bob", bodyText: "Hello Bob\n", bodyHTML: "<p>Hello Bob</p>",
                    messageIdHeader: "<s1@example.org>", referencesHeader: "", labelIds: label,
                    isUnread: label == "INBOX", hasAttachment: true)
        }
        // The attachment row Gmail's `format=full` gives for the signature part.
        func signatureRow(_ account: String) -> [AttachmentRow] {
            [AttachmentRow(id: nil, messageId: "\(account):m1", gmailAttachmentId: "att",
                           filename: "signature.asc", mimeType: "application/pgp-signature", size: 400)]
        }

        let sentCopy = message(aliceAccount, label: "SENT")
        let inboxCopy = message(bobAccount, label: "INBOX")
        XCTAssertTrue(center.isCandidate(inboxCopy, attachments: signatureRow(bobAccount)))
        await center.check(sentCopy, attachments: signatureRow(aliceAccount), fetchRaw: { _ in sent })
        await center.check(inboxCopy, attachments: signatureRow(bobAccount), fetchRaw: { _ in delivered })

        let sender = try XCTUnwrap(center.readings[sentCopy.id], "the Sent copy is checked")
        XCTAssertEqual(sender.indicator.tone, .positive)
        XCTAssertEqual(sender.indicator.reason, .signed(address: aliceAccount))

        let recipient = try XCTUnwrap(center.readings[inboxCopy.id], "the Inbox copy is checked")
        XCTAssertFalse(center.plain.contains(inboxCopy.id))
        XCTAssertEqual(recipient.indicator.tone, .neutral)
        guard case .unknownKey = recipient.indicator.reason else {
            return XCTFail("\(recipient.indicator.reason)")
        }
        XCTAssertEqual(PGPDisplay.summary(recipient.indicator)?.title, "Can’t verify the signature: unknown key")
        XCTAssertEqual(recipient.signatures.map(\.status), [.unknownKey], "the details offer Import key")
        XCTAssertEqual(recipient.body, .original, "nothing replaces the body")

        // B imports A's public key: the Inbox copy is checked again, signed.
        _ = try await center.importKeys(try XCTUnwrap(publicKeys[aliceAccount]), accountId: bobAccount, secret: false)
        XCTAssertNil(center.readings[inboxCopy.id], "a key change drops B's verdicts")
        XCTAssertNotNil(center.readings[sentCopy.id], "and keeps A's")
        await center.check(inboxCopy, attachments: signatureRow(bobAccount), fetchRaw: { _ in delivered })
        let verified = try XCTUnwrap(center.readings[inboxCopy.id])
        XCTAssertEqual(verified.indicator.tone, .positive)
        XCTAssertEqual(verified.indicator.reason, .signed(address: aliceAccount))
        // DreaMail signs multipart/alternative: the HTML of the signed part
        // is shown, as Gmail does, with its text for plain view and replies.
        guard case .html(let html, let shown) = verified.body else { return XCTFail("\(verified.body)") }
        XCTAssertTrue(html.contains("Hello Bob"), html)
        XCTAssertTrue(shown.hasPrefix("Hello Bob"), shown)
    }

    /// `sent` as a Gmail mailbox hands out a delivered copy (`format=raw`):
    /// trace and authentication headers on top, and the long
    /// `Content-Type` folded the way an MTA folds it.
    private static func asDelivered(_ sent: Data) -> Data {
        var text = String(decoding: sent, as: UTF8.self)
        if let range = text.range(of: "Content-Type: multipart/signed; ") {
            let line = text[range.lowerBound...].prefix { $0 != "\r" }
            let folded = line.replacingOccurrences(of: "; micalg=", with: ";\r\n\tmicalg=")
                .replacingOccurrences(of: "; protocol=", with: ";\r\n\tprotocol=")
            text.replaceSubrange(range.lowerBound..<line.endIndex, with: folded)
        }
        let trace = [
            "Delivered-To: bob@example.org",
            "Received: by 2002:a05:0000:0000 with SMTP id x1csp1;",
            "        Mon, 30 Nov 2026 10:00:00 -0800 (PST)",
            "ARC-Seal: i=1; a=rsa-sha256; t=1800000000; cv=none;",
            "        d=example.org; s=arc; b=AAAA",
            "Authentication-Results: mx.example.org; dkim=pass header.i=@example.org;",
            "       dmarc=pass (p=NONE) header.from=example.org",
            "Date: Mon, 30 Nov 2026 10:00:00 -0800",
            "",
        ].joined(separator: "\r\n")
        return Data((trace + text).utf8)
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
        let carol = try await gnupg.makeKey("Carol <carol@example.org>")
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

    /// The owner's report end to end: a key made and kept as the
    /// generation flow does, its backup file as `PGPKeyBackup` writes it,
    /// everything deleted, then the backup imported through the path of
    /// "Import your secret key…": the key is listed as the user's own and
    /// its secret half is in the secret store. The same file through
    /// "Import public key…" is refused (it kept only the public half). A
    /// row whose Keychain item went is reported, and the import restores it.
    @MainActor
    func testTheGenerationBackupImportsAsYourKey() async throws {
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
        let alice = try await centerKey(center, accountId: account, name: "Alice Example", address: from,
                                        passphrase: alicePassphrase)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var backup = PGPKeyBackup()
        let secretFile = dir.appendingPathComponent(PGPKeyGeneration.backupFileName(address: from, .secretKey))
        try backup.save(.secretKey, of: alice, to: secretFile)
        try backup.save(.revocation, of: alice,
                        to: dir.appendingPathComponent(PGPKeyGeneration.backupFileName(address: from, .revocation)))
        try await center.keep(alice, backup: backup, accountId: account, address: from)
        let file = try Data(contentsOf: secretFile)
        XCTAssertEqual(file, PGPKeyBackup.contents(.secretKey, of: alice))
        let owner = PGPSecretKeyOwner(accountId: account, key: alice.summary.key)

        func assertYourKey(line: UInt = #line) async throws {
            let listed = try await center.keys(accountId: account)
            XCTAssertEqual(listed.map(\.key), [alice.summary.key], line: line)
            XCTAssertEqual(listed.map(\.hasSecretKey), [true], line: line)
            XCTAssertNotNil(secrets.stored[owner], line: line)
            let missing = try await center.missingSecretKeys(accountId: account, listed: listed)
            XCTAssertEqual(missing, [], line: line)
        }
        try await assertYourKey()

        // Deleted: nothing left, in the list or the secret store.
        try await center.delete(alice.summary.key, accountId: account)
        let emptied = try await center.keys(accountId: account)
        XCTAssertEqual(emptied, [])
        XCTAssertEqual(secrets.stored, [:])

        // The backup through "Import public key…" is refused.
        do {
            _ = try await center.importKeys(file, accountId: account, secret: false)
            XCTFail("a secret-key file must not be imported as a public key")
        } catch {
            XCTAssertEqual(error as? PGPKeyImportError, .secretKeyInPublicImport)
        }
        let stillEmpty = try await center.keys(accountId: account)
        XCTAssertEqual(stillEmpty, [])

        // Through "Import your secret key…": your key again.
        let inspected = try await center.inspect(file, accountId: account)
        XCTAssertEqual(inspected.map(\.key), [alice.summary.key])
        let imported = try await center.importKeys(file, accountId: account, secret: true)
        XCTAssertEqual(imported.map(\.key), [alice.summary.key])
        try await assertYourKey()

        // The Keychain item goes (the sweep of #168): the row is reported,
        // and importing the backup again restores it.
        try secrets.deleteSecretKey(of: owner)
        let withoutSecret = try await center.keys(accountId: account)
        XCTAssertEqual(withoutSecret.map(\.hasSecretKey), [false])
        let missing = try await center.missingSecretKeys(accountId: account, listed: withoutSecret)
        XCTAssertEqual(missing, [alice.summary.key])
        _ = try await center.importKeys(file, accountId: account, secret: true)
        try await assertYourKey()
    }

    /// A secret key imported (not generated here) signs from the account's
    /// own address: the import binds it to that address, so compose offers
    /// Sign and Encrypt. An address that has a key keeps it, an address that
    /// is not a sending address is not bound, and a key imported before
    /// imports bound (an earlier build) is bound by the backfill.
    @MainActor
    func testAnImportedSecretKeySignsFromItsAddress() async throws {
        let me = "alice@example.org", other = "carol@example.org", fresh = "dave@example.org"
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        try await q.write { db in
            for id in [me, other, fresh] {
                try Account(id: id, displayName: id, historyId: nil, lastSyncAt: nil, senderName: "").insert(db)
            }
        }
        let secrets = MemorySecretKeys()
        let center = PGPCenter(database: q, enabled: true, secrets: secrets,
                               makeEngine: { RPGPEngine(bindings: LinkedRPGPBindings(), store: $0) },
                               forgetSendPermission: { _ in })
        func backup(_ address: String) async throws -> PGPGeneratedKey {
            try await centerKey(center, accountId: me, name: "Alice", address: address,
                                passphrase: alicePassphrase)
        }

        // Imported: bound to the account's address, and it signs.
        let imported = try await backup(me)
        _ = try await center.importKeys(PGPKeyBackup.contents(.secretKey, of: imported), accountId: me,
                                        secret: true, sendingAddresses: [me])
        let signer = await center.signingKey(accountId: me, address: me)
        XCTAssertEqual(signer, imported.summary.key)
        let envelope = MIMEBuilder.Envelope(from: "Alice <\(me)>", to: "Bob <bob@example.org>",
                                            subject: "Signed", messageId: "<i1@example.org>")
        let sent = try await center.signedMessage(envelope, MIMEBuilder.Content(bodyText: "Hi\n", bodyHTML: nil),
                                                  accountId: me, address: me, passphrase: alicePassphrase)
        XCTAssertTrue(String(decoding: sent, as: UTF8.self).contains("multipart/signed"))

        // A second key for the same address: the first stays its key.
        let second = try await backup(me)
        _ = try await center.importKeys(PGPKeyBackup.contents(.secretKey, of: second), accountId: me,
                                        secret: true, sendingAddresses: [me])
        let kept = await center.signingKey(accountId: me, address: me)
        XCTAssertEqual(kept, imported.summary.key)

        // A key for an address that is not a sending address of the account.
        let foreign = try await backup("someone@example.net")
        _ = try await center.importKeys(PGPKeyBackup.contents(.secretKey, of: foreign), accountId: other,
                                        secret: true, sendingAddresses: [other])
        let none = try await center.identities(accountId: other)
        XCTAssertEqual(none, [:])

        // Imported as an earlier build did (no binding), then backfilled;
        // never over a fictional mailbox, and idempotent.
        let earlier = try await backup(fresh)
        _ = try await center.importKeys(PGPKeyBackup.contents(.secretKey, of: earlier), accountId: fresh,
                                        secret: true)
        let unbound = await center.signingKey(accountId: fresh, address: fresh)
        XCTAssertNil(unbound)
        await center.bindImportedKeys(accountId: fresh, sendingAddresses: [fresh],
                                      environment: ["DREAMAIL_UI_TEST": "1"])
        let stillUnbound = await center.signingKey(accountId: fresh, address: fresh)
        XCTAssertNil(stillUnbound)
        let revision = center.keysRevision
        await center.bindImportedKeys(accountId: fresh, sendingAddresses: [fresh], environment: [:])
        let backfilled = await center.signingKey(accountId: fresh, address: fresh)
        XCTAssertEqual(backfilled, earlier.summary.key)
        XCTAssertEqual(center.keysRevision, revision + 1)
        await center.bindImportedKeys(accountId: fresh, sendingAddresses: [fresh], environment: [:])
        XCTAssertEqual(center.keysRevision, revision + 1, "nothing left to bind")
    }

    /// "Export public key…" of "Your key": the file is the certificate as
    /// stored at generation (user IDs and self-signatures included), one
    /// armored public block with no secret key packet. "Import public
    /// key…" takes it into another account as a correspondent's key; that
    /// account encrypts to it and the first account reads the message.
    @MainActor
    func testTheExportedPublicKeyImportsIntoAnotherAccountAndTakesMail() async throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        let other = "b@x.com"
        try await q.write { db in
            for id in [self.account, other] {
                try Account(id: id, displayName: id, historyId: nil, lastSyncAt: nil, senderName: "").insert(db)
            }
        }
        let secrets = MemorySecretKeys()
        let center = PGPCenter(database: q, enabled: true, secrets: secrets,
                               makeEngine: { RPGPEngine(bindings: LinkedRPGPBindings(), store: $0) },
                               forgetSendPermission: { _ in })
        func kept(_ name: String, _ address: String, in accountId: String,
                  passphrase: Data) async throws -> PGPGeneratedKey {
            let key = try await centerKey(center, accountId: accountId, name: name, address: address,
                                          passphrase: passphrase)
            try await DatabasePGPKeyStore(accountId: accountId, database: q, secrets: secrets,
                                          passphrases: PGPPassphrases())
                .addGeneratedKey(key, address: address)
            return key
        }
        let alice = try await kept("Alice Example", "alice@example.org", in: account, passphrase: alicePassphrase)
        let bob = try await kept("Bob", "bob@example.org", in: other, passphrase: bobPassphrase)

        let exported = try await center.exportPublicKey(alice.summary.key, accountId: account)
        XCTAssertEqual(exported, alice.publicKey, "the certificate as stored")
        XCTAssertTrue(String(decoding: exported, as: UTF8.self).hasPrefix("-----BEGIN PGP PUBLIC KEY BLOCK-----"))
        let tags = try Self.packetTags(gnupg.dearmor(exported))
        XCTAssertFalse(tags.contains(5) || tags.contains(7), "no secret key or secret subkey packet: \(tags)")
        XCTAssertEqual(tags.first, 6, "a public key")
        XCTAssertTrue(tags.contains(13) && tags.contains(2), "user ID and its self-signature: \(tags)")
        let read = try await center.inspect(exported, accountId: other)
        XCTAssertEqual(read.map(\.key), [alice.summary.key])
        XCTAssertEqual(read.map(\.userIDs), [alice.summary.userIDs])
        XCTAssertEqual(read.map(\.hasSecretKey), [false])

        // Into the other account: a correspondent's key, not "Your key".
        let imported = try await center.importKeys(exported, accountId: other, secret: false)
        XCTAssertEqual(imported.map(\.key), [alice.summary.key])
        let listed = try await center.keys(accountId: other)
        let row = try XCTUnwrap(listed.first { $0.key == alice.summary.key })
        XCTAssertFalse(row.hasSecretKey)
        XCTAssertEqual(row.userIDs, alice.summary.userIDs)
        XCTAssertEqual(row.validity, .valid)

        // That account encrypts to it; the key's own account reads it.
        let request = PGPEncryptionRequest(sender: bob.summary.key, recipients: [alice.summary.key])
        let body = Data("Content-Type: text/plain\r\n\r\nExported\r\n".utf8)
        let message = try await center.engine(accountId: other).encrypt(body, request)
        XCTAssertTrue(message.plan.recipients.map(\.key).contains(alice.summary.key))
        center.unlock(accountId: account, passphrase: String(decoding: alicePassphrase, as: UTF8.self))
        let opened = try await center.engine(accountId: account).decrypt(message.armored)
        XCTAssertEqual(opened.plaintext, body)
    }

    /// The tag of each OpenPGP packet in `binary` (RFC 9580 §4.2, both
    /// header formats); throws on anything it cannot walk to the end.
    private static func packetTags(_ binary: Data) throws -> [UInt8] {
        let bytes = [UInt8](binary)
        struct Malformed: Error {}
        func byte(_ i: Int) throws -> Int {
            guard i < bytes.count else { throw Malformed() }
            return Int(bytes[i])
        }
        func number(_ i: Int, _ count: Int) throws -> Int {
            try (0..<count).reduce(0) { try $0 << 8 | byte(i + $1) }
        }
        var tags: [UInt8] = [], i = 0
        while i < bytes.count {
            let header = try byte(i)
            guard header & 0x80 != 0 else { throw Malformed() }
            let length: Int
            if header & 0x40 != 0 {
                tags.append(UInt8(header & 0x3F))
                let first = try byte(i + 1)
                switch first {
                case ..<192: length = first; i += 2
                case ..<224:
                    let second = try byte(i + 2)
                    length = (first - 192) << 8 + second + 192; i += 3
                case 255: length = try number(i + 2, 4); i += 6
                default: throw Malformed() // partial lengths: not in a key
                }
            } else {
                tags.append(UInt8((header >> 2) & 0x0F))
                switch header & 0x03 {
                case 0: length = try byte(i + 1); i += 2
                case 1: length = try number(i + 1, 2); i += 3
                case 2: length = try number(i + 1, 4); i += 5
                default: throw Malformed()
                }
            }
            i += length
        }
        guard i == bytes.count else { throw Malformed() }
        return tags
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
