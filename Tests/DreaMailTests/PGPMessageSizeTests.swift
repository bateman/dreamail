import XCTest

/// Size limit of a signed or encrypted message (DEC-097, analysis 5.3):
/// the check is made on the message as it goes out (armor included),
/// against Gmail's 35 MB for a raw message; no file is ever left out.
final class PGPMessageSizeTests: XCTestCase {

    private static let mib = 1024 * 1024

    // MARK: - Armor growth

    func testArmoredLengthIsBase64WithACRLFEverySixtyFourCharacters() {
        XCTAssertEqual(PGPMessageSize.armoredBytes(binaryBytes: 0), 0)
        XCTAssertEqual(PGPMessageSize.armoredBytes(binaryBytes: 1), 4 + 2)
        XCTAssertEqual(PGPMessageSize.armoredBytes(binaryBytes: 48), 64 + 2)
        XCTAssertEqual(PGPMessageSize.armoredBytes(binaryBytes: 49), 68 + 4)
        // The ~35 % of the analysis: 4/3 and 66/64.
        let growth = Double(PGPMessageSize.armoredBytes(binaryBytes: 3 * Self.mib)) / Double(3 * Self.mib)
        XCTAssertEqual(growth, 4.0 / 3.0 * 66.0 / 64.0, accuracy: 0.0001)
    }

    /// The same base64 Foundation makes, with CRLF every 64 characters: the
    /// estimate is never more than an armor of that many bytes.
    func testArmoredLengthMatchesFoundationsBase64() {
        for count in [1, 2, 3, 47, 48, 49, 1000, 65_536] {
            let base64 = Data(count: count).base64EncodedString(
                options: [.lineLength64Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
            XCTAssertEqual(PGPMessageSize.armoredBytes(binaryBytes: count), base64.utf8.count + 2, "\(count)")
        }
    }

    func testTheLimitIsGmails35MBForARawMessage() {
        XCTAssertEqual(PGPMessageSize.gmailLimitBytes, 35_000_000)
        XCTAssertGreaterThan(PGPMessageSize.gmailLimitBytes, 25 * Self.mib, "not the 25 MB of attachments")
        XCTAssertEqual(PGPMessageSize.limitText, "35 MB")
    }

    func testTheEntityCheckCountsArmorOnlyWhenEncrypting() throws {
        // 27 MB of entity: fits signed, not encrypted (37 MB armored).
        let entity = 27_000_000
        XCTAssertNoThrow(try PGPMessageSize.checkEntity(bytes: entity, encrypting: false))
        XCTAssertThrowsError(try PGPMessageSize.checkEntity(bytes: entity, encrypting: true)) { error in
            XCTAssertEqual(error as? PGPMessageSizeError,
                           .tooLarge(bytes: PGPMessageSize.armoredBytes(binaryBytes: entity), encrypted: true))
        }
        XCTAssertNoThrow(try PGPMessageSize.checkEntity(bytes: PGPMessageSize.gmailLimitBytes, encrypting: false))
        XCTAssertThrowsError(try PGPMessageSize.checkEntity(bytes: PGPMessageSize.gmailLimitBytes + 1,
                                                           encrypting: false))
    }

    func testTheFinalCheckIsOnTheBytesThatGoOut() {
        XCTAssertNoThrow(try PGPMessageSize.checkFinal(Data(count: PGPMessageSize.gmailLimitBytes), encrypted: true))
        XCTAssertThrowsError(try PGPMessageSize.checkFinal(Data(count: PGPMessageSize.gmailLimitBytes + 1),
                                                          encrypted: true)) { error in
            XCTAssertEqual(error as? PGPMessageSizeError,
                           .tooLarge(bytes: PGPMessageSize.gmailLimitBytes + 1, encrypted: true))
        }
    }

    func testTheTextSaysTheSizeTheLimitAndThatNothingWasSent() {
        XCTAssertEqual(PGPMessageSize.megabytes(35_000_000), "35.0")
        XCTAssertEqual(PGPMessageSize.megabytes(35_000_001), "35.1", "never less than it is")
        let encrypted = PGPMessageSize.message(for: .tooLarge(bytes: 40_000_000, encrypted: true))
        XCTAssertEqual(encrypted, "Too large to send: with encryption the message is about 40.0 MB, "
                       + "over Gmail’s 35 MB message size limit. Remove some attachments. The message was not sent.")
        let signed = PGPMessageSize.message(for: .tooLarge(bytes: 36_000_000, encrypted: false))
        XCTAssertEqual(signed, "Too large to send: the signed message is about 36.0 MB, "
                       + "over Gmail’s 35 MB message size limit. Remove some attachments. The message was not sent.")
        for text in [encrypted, signed] {
            XCTAssertFalse(text.contains("Drive"), text)
        }
        XCTAssertEqual(PGPComposeEncryption.message(for: PGPMessageSizeError.tooLarge(bytes: 40_000_000,
                                                                                     encrypted: true),
                                                    signing: true), encrypted)
        XCTAssertEqual(PGPComposeSigning.message(for: PGPMessageSizeError.tooLarge(bytes: 36_000_000,
                                                                                  encrypted: false)), signed)
    }

    // MARK: - Wiring

    private func section(_ text: String, from start: String, to end: String) throws -> String {
        let from = try XCTUnwrap(text.range(of: start), start)
        let to = try XCTUnwrap(text.range(of: end, range: from.upperBound..<text.endIndex), end)
        return String(text[from.upperBound..<to.lowerBound])
    }

    /// Signing and encrypting check the entity first and the message last;
    /// the encrypted message is checked after it is built, before it is
    /// returned to be queued or scheduled.
    func testSigningAndEncryptingCheckTheSize() throws {
        let center = try ForkIdentityTests.repoFile("Sources/DreaMail/PGP/PGPCenter.swift")
        let signing = try section(center, from: "func signedMessage(", to: "private func withSigningPassphrase<T>(")
        let signEntity = try XCTUnwrap(signing.range(of: "try PGPMessageSize.checkEntity(bytes: entity.bytes.count, encrypting: false)"))
        let unlock = try XCTUnwrap(signing.range(of: "try await withSigningPassphrase("))
        XCTAssertLessThan(signEntity.lowerBound, unlock.lowerBound, "no key unlocked for a message that can't go")
        XCTAssertTrue(signing.contains("try PGPMessageSize.checkFinal(signed, encrypted: false)\n        return signed"))

        let encrypting = try section(center, from: "func encryptedMessage(", to: "private func forgetSigningPassphrases(")
        let entity = try XCTUnwrap(encrypting.range(of: "try PGPMessageSize.checkEntity(bytes: entity.bytes.count, encrypting: true)"))
        let encrypt = try XCTUnwrap(encrypting.range(of: "encrypted = try await withSigningPassphrase("))
        XCTAssertLessThan(entity.lowerBound, encrypt.lowerBound)
        XCTAssertTrue(encrypting.contains("try PGPMessageSize.checkFinal(raw, encrypted: true)\n        return raw"))
    }
}
