import XCTest

/// `RPGPEngine` against canned library answers: the JSON contract of
/// the dreamail-openpgp library and how it maps onto the engine types (step 4B).
/// The library itself is tested by its own Rust tests.
final class RPGPEngineTests: XCTestCase {

    private final class Canned: RPGPBindings, @unchecked Sendable {
        var reply = RPGPRawReply(json: Data(), data: Data())
        /// Per call, when one needs its own answer.
        var replies: [String: RPGPRawReply] = [:]
        private(set) var calls: [String] = []
        private(set) var lastPassphrase: Data?
        private(set) var lastNow: Int64?

        private func answer(_ name: String, _ now: Int64) -> RPGPRawReply {
            calls.append(name)
            lastNow = now
            return replies[name] ?? reply
        }
        func verifyDetached(_ data: Data, _ signature: Data, _ certs: Data, _ now: Int64) -> RPGPRawReply {
            answer("verifyDetached", now)
        }
        func verifyCleartext(_ message: Data, _ certs: Data, _ now: Int64) -> RPGPRawReply {
            answer("verifyCleartext", now)
        }
        func decrypt(_ message: Data, _ secretKeys: Data, _ passphrase: Data, _ certs: Data,
                     _ now: Int64) -> RPGPRawReply {
            lastPassphrase = passphrase
            return answer("decrypt", now)
        }
        func inspectKeys(_ data: Data, _ now: Int64) -> RPGPRawReply {
            answer("inspectKeys", now)
        }
        func importPublic(_ data: Data, _ now: Int64) -> RPGPRawReply {
            answer("importPublic", now)
        }
        func importSecret(_ data: Data, _ now: Int64) -> RPGPRawReply {
            answer("importSecret", now)
        }

        // Outbound: the arguments of the last call, by name.
        var material = RPGPKeyMaterial(json: Data(), publicKey: Data(), secretKey: Data(), revocation: Data())
        private(set) var last: [String: Data] = [:]
        func capabilities() -> RPGPRawReply {
            answer("capabilities", 0)
        }
        func generateKey(_ options: Data, _ passphrase: Data, _ now: Int64) -> RPGPKeyMaterial {
            last = ["options": options, "passphrase": passphrase]
            _ = answer("generateKey", now)
            return material
        }
        func signDetached(_ data: Data, _ certs: Data, _ secretKey: Data, _ passphrase: Data,
                          _ options: Data, _ now: Int64) -> RPGPRawReply {
            last = ["data": data, "certs": certs, "secret": secretKey, "passphrase": passphrase,
                    "options": options]
            return answer("signDetached", now)
        }
        func planEncryption(_ certs: Data, _ options: Data, _ now: Int64) -> RPGPRawReply {
            last = ["certs": certs, "options": options]
            return answer("planEncryption", now)
        }
        func encrypt(_ data: Data, _ certs: Data, _ options: Data, _ now: Int64) -> RPGPRawReply {
            last = ["data": data, "certs": certs, "options": options]
            return answer("encrypt", now)
        }
        func signEncrypt(_ data: Data, _ certs: Data, _ options: Data, _ secretKey: Data,
                         _ passphrase: Data, _ signingOptions: Data, _ now: Int64) -> RPGPRawReply {
            last = ["data": data, "certs": certs, "options": options, "secret": secretKey,
                    "passphrase": passphrase, "signingOptions": signingOptions]
            return answer("signEncrypt", now)
        }
    }

    private final class MemoryStore: PGPKeyStore, @unchecked Sendable {
        var certs = Data("certs".utf8)
        var secrets = Data("sk".utf8)
        var stored: [PGPKeyReference: Data] = [:]
        var secretByKey: [PGPKeyReference: Data] = [:]
        /// Every read throws, as a locked Keychain does.
        var unreadable = false
        private(set) var addedCertificates: [[PGPArmoredKey]] = []
        private(set) var addedSecretKeys: [[PGPArmoredKey]] = []
        private(set) var removed: [PGPKeyReference] = []
        func certificates() async throws -> Data { certs }
        func secretKeys() async throws -> Data { secrets }
        func secretKey(_ key: PGPKeyReference) async throws -> Data? {
            if unreadable { throw CocoaError(.fileReadNoPermission) }
            return secretByKey[key]
        }
        func certificate(_ key: PGPKeyReference) async throws -> Data? {
            if unreadable { throw CocoaError(.fileReadNoPermission) }
            return stored[key]
        }
        func passphrase() async throws -> Data { Data("pw".utf8) }
        func addCertificates(_ keys: [PGPArmoredKey]) async throws { addedCertificates.append(keys) }
        func addSecretKeys(_ keys: [PGPArmoredKey]) async throws { addedSecretKeys.append(keys) }
        func remove(_ key: PGPKeyReference) async throws { removed.append(key) }
    }

    private let aliceJSON = """
        {"fingerprint":"AAAA0000","user_ids":["Alice <alice@example.org>"],"has_secret":false,
         "created":1700000000,"expires":null,"validity":"valid"}
        """

    /// Armor framing around a marker, not key material: the engine only
    /// splits the library's answer at these lines.
    private static func block(_ marker: String) -> String {
        "-----BEGIN PGP PUBLIC KEY BLOCK-----\n\n\(Data(marker.utf8).base64EncodedString())\n"
            + "-----END PGP PUBLIC KEY BLOCK-----\n"
    }
    private let reserialized = Data(block("reserialized").utf8)

    private func engine(_ json: String, data: Data = Data(), secrets: Data = Data("sk".utf8),
                        store: MemoryStore = MemoryStore()) -> (RPGPEngine, Canned) {
        let canned = Canned()
        canned.reply = RPGPRawReply(json: Data(json.utf8), data: data)
        store.secrets = secrets
        return (RPGPEngine(bindings: canned, store: store,
                           now: { Date(timeIntervalSince1970: 1_800_000_000) }), canned)
    }

    func testSignatureStatusesMap() async throws {
        let (engine, canned) = engine("""
            {"ok":true,"signatures":[
              {"status":"good","signer":\(aliceJSON)},
              {"status":"bad"},
              {"status":"unknown_key","key_id":"1234ABCD"},
              {"status":"key_not_valid","signer":\(aliceJSON)},
              {"status":"unsupported"},
              {"status":"something_new"}]}
            """)
        let results = try await engine.verifyDetached(signedData: Data("x".utf8), signature: Data("s".utf8))
        let alice = PGPKeySummary(key: PGPKeyReference(fingerprint: "AAAA0000"),
                                  userIDs: ["Alice <alice@example.org>"], hasSecretKey: false,
                                  created: Date(timeIntervalSince1970: 1_700_000_000), expires: nil,
                                  validity: .valid)
        XCTAssertEqual(results, [.good(signer: alice), .bad, .unknownKey(keyID: "1234ABCD"),
                                 .keyNotValid(signer: alice), .unsupported, .unsupported])
        XCTAssertEqual(canned.calls, ["verifyDetached"])
        XCTAssertEqual(canned.lastNow, 1_800_000_000)
    }

    func testAGoodSignatureWithoutASignerIsMalformed() async {
        let (engine, _) = engine(#"{"ok":true,"signatures":[{"status":"good"}]}"#)
        await assertThrows(.malformed) {
            _ = try await engine.verifyDetached(signedData: Data(), signature: Data())
        }
    }

    func testErrorsMap() async {
        for (code, error) in [("no_secret_key", PGPEngineError.noSecretKey),
                              ("passphrase_required", .passphraseRequired),
                              ("not_integrity_protected", .notIntegrityProtected),
                              ("too_large", .tooLarge),
                              ("unsupported", .unsupported), ("malformed", .malformed),
                              ("internal", .malformed), ("unheard_of", .malformed)] {
            let (engine, _) = engine(#"{"ok":false,"error":"\#(code)"}"#)
            await assertThrows(error) { _ = try await engine.decrypt(Data("m".utf8)) }
        }
        for junk in ["", "not json", "{}", #"{"ok":"yes"}"#] {
            let (engine, _) = engine(junk)
            await assertThrows(.malformed) { _ = try await engine.importKeys(Data()) }
        }
    }

    func testDecryptReturnsPlaintextAndInnerSignatures() async throws {
        let (engine, canned) = engine(#"""
            {"ok":true,"integrity_protected":true,"signatures":[{"status":"bad"}]}
            """#, data: Data("plain".utf8))
        let result = try await engine.decrypt(Data("m".utf8))
        XCTAssertEqual(result, PGPDecryptionResult(plaintext: Data("plain".utf8), signatures: [.bad]))
        XCTAssertEqual(canned.lastPassphrase, Data("pw".utf8))
    }

    /// Engine contract: no plaintext without a verified integrity check.
    /// An answer that does not say so explicitly is discarded.
    func testPlaintextWithoutIntegrityProtectionNeverLeaves() async {
        for json in [#"{"ok":true,"signatures":[]}"#,
                     #"{"ok":true,"integrity_protected":false,"signatures":[]}"#] {
            let (engine, _) = engine(json, data: Data("tampered plaintext".utf8))
            await assertThrows(.notIntegrityProtected) { _ = try await engine.decrypt(Data("m".utf8)) }
        }
    }

    func testDecryptWithoutSecretKeysDoesNotCallTheLibrary() async {
        let (engine, canned) = engine(#"{"ok":true}"#, secrets: Data())
        await assertThrows(.noSecretKey) { _ = try await engine.decrypt(Data("m".utf8)) }
        XCTAssertEqual(canned.calls, [])
    }

    func testOutboundVerdictsPerSubkeyAreRead() async throws {
        let (engine, _) = self.engine(#"""
            {"ok":true,"keys":[
              {"fingerprint":"AAAA","user_ids":[],"has_secret":true,"created":0,"expires":null,"validity":"valid",
               "subkeys":[{"fingerprint":"A1","can_sign_outbound":true,"can_encrypt_outbound":false},
                          {"fingerprint":"A2","can_sign_outbound":false,"can_encrypt_outbound":true}]},
              {"fingerprint":"BBBB","user_ids":[],"has_secret":false,"created":0,"expires":null,"validity":"valid",
               "subkeys":[{"fingerprint":"B1","can_sign_outbound":false,"can_encrypt_outbound":false}]},
              {"fingerprint":"CCCC","user_ids":[],"has_secret":false,"created":0,"expires":null,"validity":"valid"},
              {"fingerprint":"DDDD","user_ids":[],"has_secret":false,"created":0,"expires":null,"validity":"valid",
               "subkeys":[]}]}
            """#, data: Data())
        let keys = try await engine.inspectKeys(Data("k".utf8))
        XCTAssertEqual(keys.map(\.canSignOutbound), [true, false, false, false])
        XCTAssertEqual(keys.map(\.canEncryptOutbound), [true, false, false, false])
    }

    /// Algorithms and version as the library states them: the primary
    /// key's first, then those of the subkeys the outbound policy would
    /// use; nothing where it says nothing. A
    /// key read from the secret store keeps them, and the outbound
    /// verdicts, when it is marked secret.
    func testAlgorithmsAndVersionAreRead() async throws {
        let (engine, _) = self.engine(#"""
            {"ok":true,"keys":[
              {"fingerprint":"AAAA","user_ids":[],"has_secret":false,"created":0,"expires":null,"validity":"valid",
               "algorithm":"Ed25519","version":6,
               "subkeys":[{"fingerprint":"A1","algorithm":"X25519","version":6,
                           "can_sign_outbound":true,"can_encrypt_outbound":true}]},
              {"fingerprint":"BBBB","user_ids":[],"has_secret":false,"created":0,"expires":null,"validity":"valid"},
              {"fingerprint":"CCCC","user_ids":[],"has_secret":false,"created":0,"expires":null,"validity":"valid",
               "algorithm":"RSA","version":4,
               "subkeys":[{"fingerprint":"C1","algorithm":"RSA","version":4,
                           "can_sign_outbound":false,"can_encrypt_outbound":false},
                          {"fingerprint":"C2","algorithm":"X25519","version":4,
                           "can_sign_outbound":false,"can_encrypt_outbound":false}]}]}
            """#, data: Data())
        let keys = try await engine.inspectKeys(Data("k".utf8))
        XCTAssertEqual(keys.map(\.algorithms), [["Ed25519", "X25519"], [], ["RSA"]],
                       "a subkey the policy would not use (unbound, revoked, expired, legacy) is not named")
        XCTAssertEqual(keys.map(\.version), [6, nil, 4])
        XCTAssertEqual(keys.last.flatMap { PGPKeyAlgorithms.text(for: $0) }, "RSA · v4")

        let listed = try await engine.keys()
        XCTAssertEqual(listed.first?.hasSecretKey, true, "listed from the secret store")
        XCTAssertEqual(listed.first?.algorithms, ["Ed25519", "X25519"])
        XCTAssertEqual(listed.first?.version, 6)
        XCTAssertEqual(listed.first?.canSignOutbound, true, "the library's verdicts are kept too")
        XCTAssertEqual(listed.first?.canEncryptOutbound, true)
    }

    func testCleartextAndKeys() async throws {
        let (engine, _) = engine(#"{"ok":true,"signatures":[{"status":"bad"}]}"#,
                                 data: Data("signed\r\n".utf8))
        let cleartext = try await engine.verifyCleartext(Data("m".utf8))
        XCTAssertEqual(cleartext, PGPCleartextResult(signedText: Data("signed\r\n".utf8),
                                                     signatures: [.bad]))

        let (keys, _) = self.engine(#"""
            {"ok":true,"keys":[{"fingerprint":"bbbb 1111","user_ids":[],"has_secret":true,
              "created":0,"expires":1900000000,"validity":"revoked"},
              {"fingerprint":"cccc","user_ids":[],"has_secret":false,"created":0,"expires":null,
               "validity":"something_new"}]}
            """#, data: Data((Self.block("one") + Self.block("two")).utf8))
        let imported = try await keys.importKeys(Data("k".utf8))
        XCTAssertEqual(imported.map(\.key.fingerprint), ["BBBB1111", "CCCC"])
        XCTAssertEqual(imported.first?.hasSecretKey, true)
        XCTAssertEqual(imported.map(\.validity), [.revoked, .unsupported], "an unknown state is not trusted")
        XCTAssertEqual(imported.first?.expires, Date(timeIntervalSince1970: 1_900_000_000))
    }

    func testImportListAndDelete() async throws {
        let store = MemoryStore()
        let (engine, canned) = engine(#"""
            {"ok":true,"keys":[\#(aliceJSON)]}
            """#, data: reserialized, store: store)
        let imported = try await engine.importKeys(Data("what the user pasted".utf8))
        XCTAssertEqual(imported.map(\.key.fingerprint), ["AAAA0000"])
        XCTAssertEqual(store.addedCertificates,
                       [[PGPArmoredKey(key: PGPKeyReference(fingerprint: "AAAA0000"), armored: reserialized)]],
                       "only what the library checked and re-serialized is stored")
        XCTAssertEqual(store.addedSecretKeys, [], "public import never stores secret keys")

        // The same key in both stores is listed once, with its secret half.
        let listed = try await engine.keys()
        XCTAssertEqual(listed.map(\.key.fingerprint), ["AAAA0000"])
        XCTAssertEqual(listed.first?.hasSecretKey, true)
        XCTAssertEqual(canned.calls, ["importPublic", "inspectKeys", "inspectKeys"])
        try await engine.deleteKey(PGPKeyReference(fingerprint: "aaaa 0000"))
        XCTAssertEqual(store.removed, [PGPKeyReference(fingerprint: "AAAA0000")])

        store.certs = Data()
        store.secrets = Data()
        let none = try await engine.keys()
        XCTAssertEqual(none, [])
        XCTAssertEqual(canned.calls.count, 3, "an empty store is not sent to the library")
    }

    func testAKeyThatDoesNotParseIsNotStored() async {
        let store = MemoryStore()
        let (engine, _) = engine(#"{"ok":false,"error":"malformed"}"#, store: store)
        await assertThrows(.malformed) { _ = try await engine.importKeys(Data("junk".utf8)) }
        XCTAssertEqual(store.addedCertificates, [])
    }

    func testSecretImportIsSeparateAndStoresBothHalves() async throws {
        let store = MemoryStore()
        let (engine, canned) = engine(#"""
            {"ok":true,"keys":[\#(aliceJSON)]}
            """#, data: reserialized, store: store)
        _ = try await engine.importSecretKeys(Data("secret".utf8))
        XCTAssertEqual(canned.calls, ["importSecret", "importPublic"])
        let alice = [PGPArmoredKey(key: PGPKeyReference(fingerprint: "AAAA0000"), armored: reserialized)]
        XCTAssertEqual(store.addedSecretKeys, [alice])
        XCTAssertEqual(store.addedCertificates, [alice])

        let (none, _) = self.engine(#"{"ok":false,"error":"no_secret_key"}"#, store: store)
        await assertThrows(.noSecretKey) { _ = try await none.importSecretKeys(Data("public only".utf8)) }
    }

    /// The library writes one block per key; any other count cannot say
    /// which block is which key, so nothing is stored.
    func testABlockCountThatDoesNotMatchTheKeysStoresNothing() async {
        let store = MemoryStore()
        for data in [Data(), Data("no armor".utf8), Data((Self.block("a") + Self.block("b")).utf8)] {
            let (engine, _) = engine(#"{"ok":true,"keys":[\#(aliceJSON)]}"#, data: data, store: store)
            await assertThrows(.malformed) { _ = try await engine.importKeys(Data("k".utf8)) }
            await assertThrows(.malformed) { _ = try await engine.importSecretKeys(Data("k".utf8)) }
        }
        XCTAssertEqual(store.addedCertificates, [])
        XCTAssertEqual(store.addedSecretKeys, [])
    }

    /// Input above the library's limit is refused before it is copied
    /// across or a store is read.
    func testInputAboveTheLimitNeverReachesTheLibrary() async {
        let (engine, canned) = engine(#"{"ok":true,"signatures":[]}"#)
        let big = Data(count: RPGPEngine.maxInputBytes + 1)
        await assertThrows(.tooLarge) { _ = try await engine.decrypt(big) }
        await assertThrows(.tooLarge) { _ = try await engine.verifyCleartext(big) }
        await assertThrows(.tooLarge) { _ = try await engine.verifyDetached(signedData: big, signature: Data()) }
        await assertThrows(.tooLarge) { _ = try await engine.importKeys(big) }
        XCTAssertEqual(canned.calls, [])
    }

    func testArmorBlocksSplitAtTheirFramingLines() {
        let text = "junk\r\n" + Self.block("a").replacingOccurrences(of: "\n", with: "\r\n")
            + "between\n" + Self.block("b") + "-----BEGIN PGP PUBLIC KEY BLOCK-----\nunterminated\n"
        XCTAssertEqual(PGPArmorBlocks.split(Data(text.utf8)),
                       [Data(Self.block("a").utf8), Data(Self.block("b").utf8)])
    }

    /// A cancelled task does not call the library.
    func testACancelledCallDoesNotReachTheLibrary() async {
        let (engine, canned) = engine(#"{"ok":true,"signatures":[]}"#)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await engine.verifyCleartext(Data("m".utf8))
        }
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(canned.calls, [])
    }

    /// R2: an older copy without the revocation signature must not make a
    /// stored revoked key valid again.
    func testAStoredRevocationIsNotUndoneByReimport() async throws {
        let store = MemoryStore()
        let alice = PGPKeyReference(fingerprint: "AAAA0000")
        store.stored[alice] = Data("stored revoked cert".utf8)
        let (engine, canned) = engine(#"{"ok":true,"keys":[\#(aliceJSON)]}"#, data: reserialized, store: store)
        canned.replies["inspectKeys"] = RPGPRawReply(json: Data(#"""
            {"ok":true,"keys":[{"fingerprint":"AAAA0000","user_ids":["Alice <alice@example.org>"],
              "has_secret":false,"created":1700000000,"expires":null,"validity":"revoked"}]}
            """#.utf8), data: Data())
        let imported = try await engine.importKeys(Data("older copy".utf8))
        XCTAssertEqual(imported.map(\.validity), [.revoked], "the import reports the stored, revoked key")
        XCTAssertEqual(store.addedCertificates, [[]], "the stored certificate is not replaced")

        // A stored valid key is replaced as usual.
        canned.replies["inspectKeys"] = nil
        let replaced = try await engine.importKeys(Data("newer copy".utf8))
        XCTAssertEqual(replaced.map(\.validity), [.valid])
        XCTAssertEqual(store.addedCertificates.last?.map(\.key), [alice])
    }

    /// Round 2: an older copy cannot bring an expired key back either.
    func testAStoredExpiredKeyIsNotReplacedByAValidCopy() async throws {
        let store = MemoryStore()
        let alice = PGPKeyReference(fingerprint: "AAAA0000")
        store.stored[alice] = Data("stored expired cert".utf8)
        let (engine, canned) = engine(#"{"ok":true,"keys":[\#(aliceJSON)]}"#, data: reserialized, store: store)
        canned.replies["inspectKeys"] = RPGPRawReply(json: Data(#"""
            {"ok":true,"keys":[{"fingerprint":"AAAA0000","user_ids":["Alice <alice@example.org>"],
              "has_secret":false,"created":1700000000,"expires":1750000000,"validity":"expired"}]}
            """#.utf8), data: Data())
        let imported = try await engine.importKeys(Data("older copy".utf8))
        XCTAssertEqual(imported.map(\.validity), [.expired])
        XCTAssertEqual(store.addedCertificates, [[]])
    }

    func testInspectStoresNothing() async throws {
        let store = MemoryStore()
        let (engine, canned) = engine(#"{"ok":true,"keys":[\#(aliceJSON)]}"#, store: store)
        let keys = try await engine.inspectKeys(Data("k".utf8))
        XCTAssertEqual(keys.map(\.key.fingerprint), ["AAAA0000"])
        XCTAssertEqual(canned.calls, ["inspectKeys"])
        XCTAssertEqual(store.addedCertificates, [])
    }

    /// The whole pipeline: a raw message, the engine over canned bindings,
    /// and the display rules.
    func testPipelineWithTheRPGPEngine() async throws {
        let (engine, _) = engine(#"{"ok":true,"signatures":[{"status":"good","signer":\#(aliceJSON)}]}"#)
        let security = await PGPInspection.security(
            ofRaw: PGPCorpus.crlf(PGPCorpus.signedSimple()), engine: engine, enabled: true)
        XCTAssertEqual(PGPSecurityRules.indicator(for: try XCTUnwrap(security)).reason,
                       .signed(address: "alice@example.org"))
    }

    // MARK: - Outbound (scope C)

    private let alice = PGPKeyReference(fingerprint: "AAAA0000")
    private let bob = PGPKeyReference(fingerprint: "BBBB1111")
    private let signatureArmor = Data("-----BEGIN PGP SIGNATURE-----\n\nc2ln\n-----END PGP SIGNATURE-----\n".utf8)
    private let messageArmor = Data("-----BEGIN PGP MESSAGE-----\n\nbXNn\n-----END PGP MESSAGE-----\n".utf8)

    private func outboundStore() -> MemoryStore {
        let store = MemoryStore()
        store.stored = [alice: Data("alice cert\n".utf8), bob: Data("bob cert\n".utf8)]
        store.secretByKey = [alice: Data("alice secret".utf8)]
        return store
    }

    private func planJSON(_ fingerprints: [String], cipher: String = "aes256", seipd: Int = 2) -> String {
        let recipients = fingerprints.map { #"{"fingerprint":"\#($0)","encryption_key_fingerprint":"\#($0)EE"}"# }
        return #"{"policy_version":1,"cipher":"\#(cipher)","aead":"gcm","seipd_version":\#(seipd),"recipients":[\#(recipients.joined(separator: ","))]}"#
    }

    private func json(_ data: Data?) -> NSDictionary? {
        data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
    }

    func testCapabilitiesDecode() async throws {
        let (engine, canned) = engine(#"""
            {"ok":true,"capabilities":{"schema_version":1,"policy_version":1,
             "profiles":["modern","nist_curves","future"],"default_profile":"modern","key_version":6,
             "hash":"sha256","ciphers":["aes256","aes128"],"aead":"gcm","seipd_version":2,"compression":false,
             "default_expiry_secs":63072000,"max_recipients":32,"max_key_input":1048576,
             "max_payload":33554432,"max_signed_payload":50331648,
             "client_defaults":{"sign":false,"encrypt":false,"sign_when_encrypting":true,
               "encrypt_to_self":true,"attach_public_key":false,"publish_public_key":false,
               "format":"pgp_mime","passphrase_cache_secs":300},
             "operations":["generate_key","sign_detached","plan_encryption","encrypt","sign_encrypt"]}}
            """#)
        let capabilities = try await engine.capabilities()
        XCTAssertEqual(capabilities, PGPCapabilities(
            policyVersion: 1, profiles: [.modern, .nistCurves],
            operations: ["generate_key", "sign_detached", "plan_encryption", "encrypt", "sign_encrypt"],
            maxRecipients: 32, maxPayloadBytes: 32 * 1024 * 1024, maxSignedPayloadBytes: 48 * 1024 * 1024,
            defaultExpirySeconds: 63_072_000,
            defaults: .init(sign: false, encrypt: false, signWhenEncrypting: true, encryptToSelf: true,
                            passphraseCacheSeconds: 300)))
        XCTAssertEqual(canned.calls, ["capabilities"])

        let (missing, _) = self.engine(#"{"ok":true}"#)
        await assertOutbound(.malformed) { _ = try await missing.capabilities() }
    }

    /// The options carry the request and nothing secret; the passphrase
    /// goes in its own argument.
    func testGenerateKeyReturnsTheMaterialAndStoresNothing() async throws {
        let store = MemoryStore()
        let (engine, canned) = engine("", store: store)
        canned.material = RPGPKeyMaterial(
            json: Data(#"{"ok":true,"key":\#(aliceJSON),"profile":"modern","policy_version":1}"#.utf8),
            publicKey: Data("pub".utf8), secretKey: Data("sec".utf8), revocation: Data("rev".utf8))
        let passphrase = Data("correct horse".utf8)
        let key = try await engine.generateKey(PGPKeyGenerationRequest(userID: "Alice <alice@example.org>"),
                                               passphrase: passphrase)
        XCTAssertEqual(key.summary.key, alice)
        XCTAssertEqual(key.profile, .modern)
        XCTAssertEqual([key.publicKey, key.secretKey, key.revocation],
                       [Data("pub".utf8), Data("sec".utf8), Data("rev".utf8)])
        XCTAssertEqual(canned.last["passphrase"], passphrase)
        XCTAssertEqual(json(canned.last["options"]),
                       ["schema_version": 1, "user_id": "Alice <alice@example.org>", "profile": "modern"])
        XCTAssertEqual(store.addedCertificates, [])
        XCTAssertEqual(store.addedSecretKeys, [])

        _ = try? await engine.generateKey(PGPKeyGenerationRequest(userID: "A <a@example.org>", profile: .nistCurves,
                                                                  expiresInSeconds: 86_400), passphrase: passphrase)
        XCTAssertEqual(json(canned.last["options"]), ["schema_version": 1, "user_id": "A <a@example.org>",
                                                      "profile": "nist_curves", "expires_in_secs": 86_400])

        // Missing material, or another profile than asked: nothing usable.
        let good = canned.material
        for broken in [RPGPKeyMaterial(json: good.json, publicKey: good.publicKey, secretKey: good.secretKey,
                                       revocation: Data()),
                       RPGPKeyMaterial(json: good.json, publicKey: good.publicKey, secretKey: Data(),
                                       revocation: good.revocation),
                       RPGPKeyMaterial(json: Data(#"{"ok":true,"key":\#(aliceJSON),"profile":"nist_curves"}"#.utf8),
                                       publicKey: good.publicKey, secretKey: good.secretKey,
                                       revocation: good.revocation)] {
            canned.material = broken
            await assertOutbound(.malformed) {
                _ = try await engine.generateKey(PGPKeyGenerationRequest(userID: "A <a@example.org>"),
                                                 passphrase: passphrase)
            }
        }
        canned.material = RPGPKeyMaterial(json: Data(#"{"ok":false,"error":"passphrase_required"}"#.utf8),
                                          publicKey: Data(), secretKey: Data(), revocation: Data())
        await assertOutbound(.passphraseRequired) {
            _ = try await engine.generateKey(PGPKeyGenerationRequest(userID: "A <a@example.org>"), passphrase: Data())
        }
    }

    /// Only the signer's own secret key and certificate reach the library.
    func testSignDetachedSendsOnlyTheSignersKey() async throws {
        let (engine, canned) = engine(#"{"ok":true,"hash":"sha256","policy_version":1}"#,
                                      data: signatureArmor, store: outboundStore())
        let signature = try await engine.signDetached(Data("entity".utf8), signer: alice)
        XCTAssertEqual(signature, PGPDetachedSignature(armored: signatureArmor, hash: .sha256))
        XCTAssertEqual(signature.hash.micalg, "pgp-sha256")

        // A hash this build does not know, or none: no signature to send.
        for json in [#"{"ok":true,"hash":"sha1"}"#, #"{"ok":true}"#] {
            canned.reply = RPGPRawReply(json: Data(json.utf8), data: signatureArmor)
            await assertOutbound(.malformed) { _ = try await engine.signDetached(Data("entity".utf8), signer: self.alice) }
        }
        canned.reply = RPGPRawReply(json: Data(#"{"ok":true,"hash":"sha256","policy_version":1}"#.utf8),
                                    data: signatureArmor)
        _ = try await engine.signDetached(Data("entity".utf8), signer: alice)
        XCTAssertEqual(canned.calls, Array(repeating: "signDetached", count: 4))
        XCTAssertEqual(canned.last, ["data": Data("entity".utf8), "certs": Data("alice cert\n".utf8),
                                     "secret": Data("alice secret".utf8), "passphrase": Data("pw".utf8),
                                     "options": Data("{}".utf8)])
        XCTAssertEqual(canned.lastNow, 1_800_000_000)
    }

    func testSigningWithoutASecretKeyDoesNotCallTheLibrary() async {
        let (engine, canned) = engine(#"{"ok":true,"hash":"sha256"}"#, data: signatureArmor, store: outboundStore())
        await assertOutbound(.noSecretKey) { _ = try await engine.signDetached(Data("x".utf8), signer: self.bob) }
        let request = PGPEncryptionRequest(sender: bob, recipients: [alice])
        await assertOutbound(.noSecretKey) { _ = try await engine.signEncrypt(Data("x".utf8), request) }
        XCTAssertEqual(canned.calls, [])
    }

    /// A store that cannot be read is not a verdict on a key.
    func testAnUnreadableStoreIsKeysUnavailable() async {
        let store = outboundStore()
        store.unreadable = true
        let (engine, canned) = engine(#"{"ok":true}"#, store: store)
        let request = PGPEncryptionRequest(sender: alice, recipients: [bob])
        await assertOutbound(.keysUnavailable) { _ = try await engine.signDetached(Data("x".utf8), signer: self.alice) }
        await assertOutbound(.keysUnavailable) { _ = try await engine.planEncryption(request) }
        await assertOutbound(.keysUnavailable) { _ = try await engine.encrypt(Data("x".utf8), request) }
        XCTAssertEqual(canned.calls, [])
    }

    func testOutboundErrorsMap() async {
        let codes: [(String, PGPOutboundError)] = [
            ("invalid_options", .invalidOptions), ("policy_violation", .policyViolation),
            ("key_expired", .keyExpired), ("key_revoked", .keyRevoked),
            ("no_signing_key", .noSigningKey), ("no_encryption_key", .noEncryptionKey),
            ("bad_passphrase", .badPassphrase), ("passphrase_required", .passphraseRequired),
            ("recipient_key_not_accepted", .recipientKeyNotAccepted),
            ("no_common_algorithm", .noCommonAlgorithm), ("randomness_unavailable", .randomnessUnavailable),
            ("too_large", .tooLarge), ("malformed", .malformed), ("no_secret_key", .noSecretKey),
            ("internal", .internalFailure), ("not_integrity_protected", .internalFailure),
            ("unheard_of", .internalFailure),
        ]
        let request = PGPEncryptionRequest(sender: alice, recipients: [bob])
        for (code, error) in codes {
            // Output beside an error is never handed on.
            let (engine, _) = engine(#"{"ok":false,"error":"\#(code)"}"#, data: messageArmor, store: outboundStore())
            await assertOutbound(error) { _ = try await engine.signDetached(Data("x".utf8), signer: self.alice) }
            await assertOutbound(error) { _ = try await engine.planEncryption(request) }
            await assertOutbound(error) { _ = try await engine.encrypt(Data("x".utf8), request) }
            await assertOutbound(error) { _ = try await engine.signEncrypt(Data("x".utf8), request) }
        }
        for junk in ["", "not json", "{}", #"{"ok":"yes"}"#] {
            let (engine, _) = engine(junk, data: messageArmor, store: outboundStore())
            await assertOutbound(.malformed) { _ = try await engine.encrypt(Data("x".utf8), request) }
        }
    }

    /// Each key once, the sender first; the options name exactly the keys
    /// asked for.
    func testEncryptionSendsTheChosenCertificatesOnce() async throws {
        let store = outboundStore()
        store.stored[PGPKeyReference(fingerprint: "CCCC2222")] = Data("not chosen\n".utf8)
        let (engine, canned) = engine(#"{"ok":true,"plan":\#(planJSON(["AAAA0000", "BBBB1111"]))}"#,
                                      data: messageArmor, store: store)
        let request = PGPEncryptionRequest(sender: alice, recipients: [bob, alice, bob])
        let plan = try await engine.planEncryption(request)
        XCTAssertEqual(plan, PGPEncryptionPlan(cipher: .aes256, recipients: [
            .init(key: alice, encryptionKey: PGPKeyReference(fingerprint: "AAAA0000EE")),
            .init(key: bob, encryptionKey: PGPKeyReference(fingerprint: "BBBB1111EE"))]))
        XCTAssertEqual(canned.last["certs"], Data("alice cert\nbob cert\n".utf8))
        XCTAssertEqual(json(canned.last["options"]), ["schema_version": 1, "sender_fingerprint": "AAAA0000",
                                                      "recipient_fingerprints": ["BBBB1111"]],
                       "each recipient once, the sender only as sender")

        let message = try await engine.encrypt(Data("entity".utf8), request)
        XCTAssertEqual(message, PGPEncryptedMessage(armored: messageArmor, plan: plan))
        XCTAssertEqual(canned.last["data"], Data("entity".utf8))
        XCTAssertNil(canned.last["passphrase"], "encrypting alone needs no secret")

        canned.reply = RPGPRawReply(json: Data(#"{"ok":true,"hash":"sha256","plan":\#(planJSON(["AAAA0000", "BBBB1111"]))}"#.utf8),
                                    data: messageArmor)
        let signed = try await engine.signEncrypt(Data("entity".utf8), request)
        XCTAssertEqual(signed.armored, messageArmor)
        XCTAssertEqual(canned.last["secret"], Data("alice secret".utf8))
        XCTAssertEqual(canned.last["passphrase"], Data("pw".utf8))
        XCTAssertEqual(canned.last["signingOptions"], Data("{}".utf8))
        XCTAssertEqual(canned.calls, ["planEncryption", "encrypt", "signEncrypt"])

        // Only to the sender: the library needs one recipient, the sender.
        canned.reply = RPGPRawReply(json: Data(#"{"ok":true,"plan":\#(planJSON(["AAAA0000"]))}"#.utf8), data: Data())
        _ = try await engine.planEncryption(PGPEncryptionRequest(sender: alice, recipients: [alice]))
        XCTAssertEqual(json(canned.last["options"]), ["schema_version": 1, "sender_fingerprint": "AAAA0000",
                                                      "recipient_fingerprints": ["AAAA0000"]])
    }

    /// A plan that is not exactly what was asked, or an output that is not
    /// an armored message, is refused: nothing is handed on to be sent.
    func testAnAnswerOtherThanTheRequestIsRefused() async {
        let request = PGPEncryptionRequest(sender: alice, recipients: [bob])
        let plans = [planJSON(["BBBB1111"]), planJSON(["AAAA0000", "BBBB1111", "CCCC2222"]),
                     planJSON(["AAAA0000", "BBBB1111", "BBBB1111"]), planJSON(["AAAA0000"]),
                     planJSON(["AAAA0000", "BBBB1111"], cipher: "aes192"),
                     planJSON(["AAAA0000", "BBBB1111"], seipd: 1),
                     planJSON(["AAAA0000", "BBBB1111"]).replacingOccurrences(of: "gcm", with: "ocb")]
        for plan in plans {
            let (engine, _) = engine(#"{"ok":true,"hash":"sha256","plan":\#(plan)}"#, data: messageArmor,
                                     store: outboundStore())
            await assertOutbound(.malformed) { _ = try await engine.planEncryption(request) }
            await assertOutbound(.malformed) { _ = try await engine.encrypt(Data("x".utf8), request) }
        }
        let good = #"{"ok":true,"plan":\#(planJSON(["AAAA0000", "BBBB1111"]))}"#
        for data in [Data(), Data("the plaintext itself".utf8), signatureArmor] {
            let (engine, _) = engine(good, data: data, store: outboundStore())
            await assertOutbound(.malformed) { _ = try await engine.encrypt(Data("x".utf8), request) }
        }
        // Signed and encrypted, but without the library's word on the hash.
        let (unsigned, _) = engine(good, data: messageArmor, store: outboundStore())
        await assertOutbound(.malformed) { _ = try await unsigned.signEncrypt(Data("x".utf8), request) }
        let (notSignature, _) = engine(#"{"ok":true,"hash":"sha256"}"#, data: messageArmor, store: outboundStore())
        await assertOutbound(.malformed) { _ = try await notSignature.signDetached(Data("x".utf8), signer: self.alice) }
    }

    func testOutboundInputAboveTheLimitNeverReachesTheLibrary() async {
        let (engine, canned) = engine(#"{"ok":true}"#, store: outboundStore())
        let request = PGPEncryptionRequest(sender: alice, recipients: [bob])
        let big = Data(count: RPGPEngine.maxEncryptPayloadBytes + 1)
        await assertOutbound(.tooLarge) { _ = try await engine.encrypt(big, request) }
        await assertOutbound(.tooLarge) { _ = try await engine.signEncrypt(big, request) }
        await assertOutbound(.tooLarge) {
            _ = try await engine.signDetached(Data(count: RPGPEngine.maxInputBytes + 1), signer: self.alice)
        }
        XCTAssertEqual(canned.calls, [])
    }

    func testABuildWithoutTheLibraryRefusesOutbound() async {
        let engine = UnavailableOpenPGPEngine()
        let request = PGPEncryptionRequest(sender: alice, recipients: [bob])
        await assertOutbound(.unavailable) { _ = try await engine.capabilities() }
        await assertOutbound(.unavailable) {
            _ = try await engine.generateKey(PGPKeyGenerationRequest(userID: "A <a@example.org>"), passphrase: Data("p".utf8))
        }
        await assertOutbound(.unavailable) { _ = try await engine.signDetached(Data(), signer: self.alice) }
        await assertOutbound(.unavailable) { _ = try await engine.planEncryption(request) }
        await assertOutbound(.unavailable) { _ = try await engine.encrypt(Data(), request) }
        await assertOutbound(.unavailable) { _ = try await engine.signEncrypt(Data(), request) }
    }

    private func assertOutbound(_ expected: PGPOutboundError, file: StaticString = #filePath,
                                line: UInt = #line, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? PGPOutboundError, expected, file: file, line: line)
        }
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
}
