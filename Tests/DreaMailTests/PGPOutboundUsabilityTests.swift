import XCTest
import GRDB

/// Notices for keys DreaMail cannot sign with or encrypt to (DEC-097). The
/// keys are built packet by packet: the reader looks at algorithm numbers,
/// the S2K and the features subpacket, never at the mathematics, so the
/// key material is filler. Nothing here is a real key.
@MainActor
final class PGPOutboundUsabilityTests: XCTestCase {

    // MARK: - Packet builders

    private func packet(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] {
        precondition(body.count < 192)
        return [0xC0 | tag, UInt8(body.count)] + body
    }

    private func mpi(_ bits: UInt16 = 16) -> [UInt8] {
        [UInt8(bits >> 8), UInt8(bits & 0xFF), 0xAB, 0xCD]
    }

    private let p256: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]
    private let curve25519: [UInt8] = [0x2B, 0x06, 0x01, 0x04, 0x01, 0x97, 0x55, 0x01, 0x05, 0x01]
    private let ed25519Legacy: [UInt8] = [0x2B, 0x06, 0x01, 0x04, 0x01, 0xDA, 0x47, 0x0F, 0x01]

    /// A version 4 public key body.
    private func v4(_ algorithm: UInt8, _ material: [UInt8]) -> [UInt8] {
        [4, 0, 0, 0, 1, algorithm] + material
    }

    /// A version 6 public key body.
    private func v6(_ algorithm: UInt8, _ material: [UInt8]) -> [UInt8] {
        [6, 0, 0, 0, 1, algorithm, 0, 0, 0, UInt8(material.count)] + material
    }

    private let filler32 = [UInt8](repeating: 7, count: 32)

    /// A self-signature whose hashed area lists the features, SEIPD v2 or not.
    private func selfSignature(seipd2: Bool, version: UInt8 = 4) -> [UInt8] {
        let area: [UInt8] = [2, 30, seipd2 ? 0x09 : 0x01]
        let length: [UInt8] = version == 6 ? [0, 0, 0, UInt8(area.count)] : [0, UInt8(area.count)]
        return packet(2, [version, 0x13, 22, 8] + length + area + [0, 0])
    }

    private func read(_ bytes: [UInt8]) -> [PGPOutboundUsability] {
        Array(PGPOutboundUsabilityReader.read(Data(bytes)).values)
    }

    // MARK: - Certificates

    private var modernCertificate: [UInt8] {
        packet(6, v6(27, filler32))
            + packet(14, v6(27, filler32))
            + packet(14, v6(25, filler32))
    }

    private var rsaCertificate: [UInt8] {
        packet(6, v4(1, mpi() + mpi())) + packet(14, v4(1, mpi() + mpi())) + selfSignature(seipd2: false)
    }

    private var legacyEdDSACertificate: [UInt8] {
        packet(6, v4(22, [UInt8(ed25519Legacy.count)] + ed25519Legacy + mpi()))
            + selfSignature(seipd2: true)
            + packet(14, v4(18, [UInt8(curve25519.count)] + curve25519 + mpi() + [3, 1, 8, 7]))
    }

    func testRSAKeyCanNeitherSignNorEncrypt() {
        XCTAssertEqual(read(rsaCertificate),
                       [PGPOutboundUsability(canSign: false, canEncrypt: false, hasSecret: false)])
    }

    func testLegacyEdDSAKeyCanNeitherSignNorEncryptEvenWithSEIPD2() {
        XCTAssertEqual(read(legacyEdDSACertificate),
                       [PGPOutboundUsability(canSign: false, canEncrypt: false, hasSecret: false)])
    }

    func testModernKeyHasNoProblem() {
        XCTAssertEqual(read(modernCertificate),
                       [PGPOutboundUsability(canSign: true, canEncrypt: true, hasSecret: false)])
    }

    func testP256SubkeysCount() {
        let cert = packet(6, v6(19, [UInt8(p256.count)] + p256 + [0x00, 0x08, 0x04]))
            + packet(14, v6(19, [UInt8(p256.count)] + p256 + [0x00, 0x08, 0x04]))
            + packet(14, v6(18, [UInt8(p256.count)] + p256 + [0x00, 0x08, 0x04]))
        XCTAssertEqual(read(cert), [PGPOutboundUsability(canSign: true, canEncrypt: true, hasSecret: false)])
    }

    func testPrimaryAloneNeverSigns() {
        XCTAssertEqual(read(packet(6, v6(27, filler32))),
                       [PGPOutboundUsability(canSign: false, canEncrypt: false, hasSecret: false)])
    }

    func testVersion4KeyNeedsTheFeaturesSubpacketToEncrypt() {
        let keys = packet(6, v4(27, filler32)) + packet(14, v4(27, filler32)) + packet(14, v4(25, filler32))
        XCTAssertEqual(read(keys + selfSignature(seipd2: false)).first?.canEncrypt, false)
        XCTAssertEqual(read(keys + selfSignature(seipd2: true)).first?.canEncrypt, true)
        XCTAssertEqual(read(keys + selfSignature(seipd2: true)).first?.canSign, true)
    }

    func testSecretSubkeyMustUseArgon2AEAD() {
        func secret(usage: [UInt8]) -> [UInt8] {
            packet(5, v6(27, filler32) + usage + [UInt8](repeating: 1, count: 20))
                + packet(7, v6(27, filler32) + usage + [UInt8](repeating: 1, count: 20))
                + packet(14, v6(25, filler32))
        }
        // 253 (AEAD), AES-256, GCM, S2K length, Argon2 (type 4).
        let argon2 = secret(usage: [253, 9, 2, 20, 4])
        // 254 (CFB), AES-256, S2K length, iterated and salted (type 3).
        let iterated = secret(usage: [254, 9, 20, 3])
        XCTAssertEqual(read(argon2), [PGPOutboundUsability(canSign: true, canEncrypt: true, hasSecret: true)])
        XCTAssertEqual(read(iterated), [PGPOutboundUsability(canSign: false, canEncrypt: true, hasSecret: true)])
    }

    func testArmoredAndBinaryGiveTheSameAnswer() {
        let bytes = modernCertificate
        let armored = "-----BEGIN PGP PUBLIC KEY BLOCK-----\n\n"
            + Data(bytes).base64EncodedString() + "\n=AAAA\n-----END PGP PUBLIC KEY BLOCK-----\n"
        XCTAssertEqual(PGPOutboundUsabilityReader.read(Data(armored.utf8)),
                       PGPOutboundUsabilityReader.read(Data(bytes)))
        XCTAssertEqual(PGPOutboundUsabilityReader.read(Data(bytes)).count, 1)
    }

    func testTwoKeysInOneFileAreTold() {
        XCTAssertEqual(PGPOutboundUsabilityReader.read(Data(modernCertificate + rsaCertificate)).count, 2)
    }

    func testGarbageGivesNoVerdict() {
        XCTAssertTrue(PGPOutboundUsabilityReader.read(Data()).isEmpty)
        XCTAssertTrue(PGPOutboundUsabilityReader.read(Data([1, 2, 3])).isEmpty)
        XCTAssertTrue(PGPOutboundUsabilityReader.read(Data((modernCertificate.prefix(12)))).isEmpty)
    }

    // MARK: - Wording

    private func summary(_ reference: PGPKeyReference, secret: Bool,
                         validity: PGPKeyValidity = .valid) -> PGPKeySummary {
        PGPKeySummary(key: reference, userIDs: ["Alice <alice@example.com>"], hasSecretKey: secret,
                      created: nil, expires: nil, validity: validity)
    }

    func testNoticeWording() {
        let reference = PGPKeyReference(fingerprint: "AB")
        let neither = PGPOutboundUsability(canSign: false, canEncrypt: false, hasSecret: true)
        let noSign = PGPOutboundUsability(canSign: false, canEncrypt: true, hasSecret: true)
        let noEncrypt = PGPOutboundUsability(canSign: true, canEncrypt: false, hasSecret: true)
        let fine = PGPOutboundUsability(canSign: true, canEncrypt: true, hasSecret: true)
        let own = summary(reference, secret: true)
        let theirs = summary(reference, secret: false)

        XCTAssertTrue(PGPOutboundUsabilityReader.notice(neither, key: own)?.contains("can’t sign or encrypt") == true)
        XCTAssertTrue(PGPOutboundUsabilityReader.notice(noSign, key: own)?.contains("can’t sign") == true)
        XCTAssertTrue(PGPOutboundUsabilityReader.notice(noEncrypt, key: own)?.contains("can’t encrypt") == true)
        XCTAssertNil(PGPOutboundUsabilityReader.notice(fine, key: own))
        // A correspondent's public key: signing is not asked of it.
        XCTAssertTrue(PGPOutboundUsabilityReader.notice(neither, key: theirs)?.contains("can’t send encrypted mail") == true)
        XCTAssertNil(PGPOutboundUsabilityReader.notice(noSign, key: theirs))
        // Expired or revoked keys show their own state, not this.
        XCTAssertNil(PGPOutboundUsabilityReader.notice(neither, key: summary(reference, secret: true, validity: .expired)))
    }

    // MARK: - The center

    private let capabilities = PGPCapabilities(
        policyVersion: 1, profiles: [.modern, .nistCurves], operations: ["sign_detached"],
        maxRecipients: 32, maxPayloadBytes: 1, maxSignedPayloadBytes: 1, defaultExpirySeconds: 1,
        defaults: .init(sign: false, encrypt: false, signWhenEncrypting: true, encryptToSelf: true,
                        passphraseCacheSeconds: 300))

    private func makeCenter(enabled: Bool, offersOutbound: Bool = true) throws -> PGPCenter {
        let engine = FakeOpenPGPEngine()
        if offersOutbound { engine.capabilitiesResult = .success(capabilities) }
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue)
        return PGPCenter(database: queue, enabled: enabled, secrets: MemorySecretKeys(),
                         makeEngine: { _ in engine })
    }

    private func keys(for bytes: [UInt8]) -> [PGPKeySummary] {
        PGPOutboundUsabilityReader.read(Data(bytes)).keys.map { summary($0, secret: false) }
    }

    func testImportShowsNoticesForOldKeysOnly() async throws {
        let center = try makeCenter(enabled: true)
        let old = keys(for: rsaCertificate)
        let modern = keys(for: modernCertificate)
        let oldNotices = await center.outboundNotices(for: Data(rsaCertificate), keys: old, accountId: "a@x.com")
        let modernNotices = await center.outboundNotices(for: Data(modernCertificate), keys: modern, accountId: "a@x.com")
        XCTAssertEqual(oldNotices.count, 1)
        XCTAssertTrue(modernNotices.isEmpty)
    }

    func testSwitchedOffShowsNothing() async throws {
        let center = try makeCenter(enabled: false)
        let old = keys(for: rsaCertificate)
        let notices = await center.outboundNotices(for: Data(rsaCertificate), keys: old, accountId: "a@x.com")
        let stored = await center.outboundNotices(stored: old, accountId: "a@x.com")
        XCTAssertTrue(notices.isEmpty)
        XCTAssertTrue(stored.isEmpty)
    }

    func testNoNoticeWhenTheLibraryOffersNothingOutbound() async throws {
        let center = try makeCenter(enabled: true, offersOutbound: false)
        let old = keys(for: rsaCertificate)
        let notices = await center.outboundNotices(for: Data(rsaCertificate), keys: old, accountId: "a@x.com")
        XCTAssertTrue(notices.isEmpty)
    }
}
