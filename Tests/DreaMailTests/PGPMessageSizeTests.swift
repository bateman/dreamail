import XCTest

/// Size limits of a signed or encrypted message (DEC-097, analysis 5.3):
/// the check is made on the message as it goes out (armor included), the
/// decrypted files a forward carries in and those a draft on this Mac keeps
/// stop at Gmail's 25 MB attachment limit with a notice, and files that are
/// not from an encrypted message are never left out.
final class PGPMessageSizeTests: XCTestCase {

    private static let mib = 1024 * 1024

    private func file(_ name: String, _ bytes: Int, decrypted: Bool? = nil) -> MIMEBuilder.Attachment {
        MIMEBuilder.Attachment(filename: name, mimeType: "application/octet-stream",
                               data: Data(count: bytes), fromEncryptedOriginal: decrypted)
    }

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

    func testTheLimitIsGmails25MB() {
        XCTAssertEqual(PGPMessageSize.gmailLimitBytes, 25 * Self.mib)
        XCTAssertEqual(PGPMessageSize.attachmentLimitBytes, PGPMessageSize.gmailLimitBytes)
        XCTAssertLessThan(PGPMessageSize.gmailLimitBytes, RPGPEngine.maxEncryptPayloadBytes)
        XCTAssertEqual(PGPMessageSize.limitText, "25 MB")
    }

    func testTheEntityCheckCountsArmorOnlyWhenEncrypting() throws {
        // 19 MiB of entity: fits signed, not encrypted (26.1 MiB armored).
        let entity = 19 * Self.mib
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
        XCTAssertEqual(PGPMessageSize.megabytes(25 * Self.mib), "25.0")
        XCTAssertEqual(PGPMessageSize.megabytes(25 * Self.mib + 1), "25.1", "never less than it is")
        let encrypted = PGPMessageSize.message(for: .tooLarge(bytes: 30 * Self.mib, encrypted: true))
        XCTAssertEqual(encrypted, "Too large to send: with encryption the message is about 30.0 MB, "
                       + "over Gmail’s 25 MB limit. Remove some attachments. The message was not sent.")
        let signed = PGPMessageSize.message(for: .tooLarge(bytes: 26 * Self.mib, encrypted: false))
        XCTAssertTrue(signed.hasPrefix("Too large to send: the signed message is about 26.0 MB"), signed)
        for text in [encrypted, signed] {
            XCTAssertFalse(text.contains("Drive"), text)
        }
        XCTAssertEqual(PGPComposeEncryption.message(for: PGPMessageSizeError.tooLarge(bytes: 30 * Self.mib,
                                                                                     encrypted: true),
                                                    signing: true), encrypted)
        XCTAssertEqual(PGPComposeSigning.message(for: PGPMessageSizeError.tooLarge(bytes: 26 * Self.mib,
                                                                                  encrypted: false)), signed)
    }

    // MARK: - Decrypted files in a forward

    func testDecryptedFilesStopAtTheAttachmentLimit() {
        let incoming = [file("a", 10 * Self.mib, decrypted: true), file("b", 10 * Self.mib, decrypted: true),
                        file("c", 10 * Self.mib, decrypted: true), file("d", 4 * Self.mib, decrypted: true)]
        let result = PGPMessageSize.fitting(incoming, besides: [])
        XCTAssertEqual(result.kept.map(\.filename), ["a", "b", "d"], "in order, a smaller one still fits")
        XCTAssertEqual(result.omitted, 1)
        XCTAssertEqual(PGPMessageSize.forwardOmitted(1),
                       "1 attachment from the encrypted message wasn’t added: it’d exceed the 25 MB attachment limit.")
        XCTAssertEqual(PGPMessageSize.forwardOmitted(2),
                       "2 attachments from the encrypted message weren’t added: they’d exceed the 25 MB attachment limit.")
    }

    /// What is attached already, and the plain files, count toward the
    /// limit; the plain files themselves are never left out.
    func testFilesAlreadyThereCountAndPlainFilesAreNeverLeftOut() {
        let existing = [file("mine", 20 * Self.mib)]
        let incoming = [file("plain", 10 * Self.mib), file("secret", 1 * Self.mib, decrypted: true)]
        let result = PGPMessageSize.fitting(incoming, besides: existing)
        XCTAssertEqual(result.kept.map(\.filename), ["plain"])
        XCTAssertEqual(result.omitted, 1)
    }

    /// Switch off (no file from an encrypted message): nothing changes,
    /// whatever the size.
    func testWithoutDecryptedFilesNothingChanges() {
        let incoming = [file("a", 20 * Self.mib), file("b", 20 * Self.mib, decrypted: false)]
        let result = PGPMessageSize.fitting(incoming, besides: [file("c", 20 * Self.mib)])
        XCTAssertEqual(result.kept.map(\.filename), ["a", "b"])
        XCTAssertEqual(result.omitted, 0)
    }

    // MARK: - The draft on this Mac

    func testTheDraftOnThisMacKeepsFilesUpToTheLimit() {
        let files = [file("a", 20 * Self.mib), file("b", 6 * Self.mib, decrypted: true), file("c", 5 * Self.mib)]
        let result = PGPMessageSize.forDraft(files)
        XCTAssertEqual(result.kept.map(\.filename), ["a", "c"])
        XCTAssertEqual(result.omitted, 1)
        XCTAssertEqual(PGPMessageSize.draftOmitted(1),
                       "Saved on this Mac without 1 attachment: it’d exceed the 25 MB attachment limit.")
        let small = PGPMessageSize.forDraft([file("a", 1), file("b", 2)])
        XCTAssertEqual(small.kept.count, 2)
        XCTAssertEqual(small.omitted, 0)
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

    /// The forward of an encrypted message, a reopened draft encrypted by
    /// another client, and the draft on this Mac all go through the cap and
    /// say what was left out.
    func testTheComposeWindowCapsDecryptedFilesAndTheLocalDraft() throws {
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        let forward = try section(compose, from: "private func prefillForward(from sources: [Message]) {",
                                  to: "private func setPrefilledQuote(from sources: [Message], texts: [String: String]) {")
        XCTAssertTrue(forward.contains("let (kept, oversized) = PGPMessageSize.fitting("))
        XCTAssertTrue(forward.contains("error = PGPMessageSize.forwardOmitted(oversized)"))
        let draftFiles = try section(compose, from: "private func prefillAttachments(of messages: [Message]) {",
                                     to: "private func prefillAttachments(of message: Message) {")
        XCTAssertTrue(draftFiles.contains("let (kept, oversized) = PGPMessageSize.fitting("))
        XCTAssertTrue(draftFiles.contains("self.error = PGPMessageSize.forwardOmitted(oversized)"))
        let persist = try section(compose, from: "private func performEncryptedPersist(silent: Bool) async {",
                                  to: "private func retireEncryptedDraft() {")
        XCTAssertTrue(persist.contains("let (kept, oversized) = PGPMessageSize.forDraft(\n"
                                       + "            await withLoadedAttachments(attachments, loading: pendingSources))\n"
                                       + "        row.attachmentsJSON = ScheduledSend.encodeAttachments(kept)"))
        XCTAssertTrue(persist.contains("if oversized > 0 { error = PGPMessageSize.draftOmitted(oversized) }"))
        XCTAssertEqual(persist.components(separatedBy: "row.attachmentsJSON =").count - 1, 1)
    }
}
