import XCTest

/// The outgoing RFC 3156 envelopes (plan step 5): the content entity built
/// on its own, wrapped in `multipart/signed` or `multipart/encrypted`, and
/// read back by the code that reads received mail. The plain message keeps
/// its historical bytes.
final class PGPMIMEBuilderTests: XCTestCase {

    /// "B1", "B2", … in call order.
    private func fixedBoundaries() -> () -> String {
        var n = 0
        return { n += 1; return "B\(n)" }
    }

    private let alice = MIMEBuilder.Envelope(from: "Alice Example <alice@example.org>",
                                             to: "Bob Example <bob@example.net>",
                                             subject: "Hello", messageId: "<id@example.org>")

    /// 60 bytes: base64 longer than one 76-character line.
    private let pdf = Data((0..<60).map { UInt8($0) })
    private let pdfBase64 = ["AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUmJygpKissLS4vMDEyMzQ1Njc4",
                             "OTo7"]

    private var rich: MIMEBuilder.Content {
        MIMEBuilder.Content(bodyText: "plain", bodyHTML: "<p>rich</p>",
                            attachments: [.init(filename: "résumé.pdf", mimeType: "application/pdf",
                                                data: pdf)])
    }

    // MARK: - The plain message is unchanged

    func testPlainTextMessageBytes() {
        let raw = MIMEBuilder.build(from: "Ron <ron@example.com>", to: "jane@example.com",
                                    subject: "Hello", bodyText: "The body.\nLine two.")
        XCTAssertEqual(raw, Data([
            "From: Ron <ron@example.com>",
            "To: jane@example.com",
            "Subject: Hello",
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: base64",
            "",
            "VGhlIGJvZHkuCkxpbmUgdHdvLg==",
        ].joined(separator: "\r\n").utf8))
    }

    /// Historical form, kept on purpose: base64 wrapped with LF, the
    /// attachment name in UTF-8 as given.
    func testPlainMultipartMessageBytes() {
        let raw = MIMEBuilder.build(MIMEBuilder.Envelope(from: "a@example.com", to: "c@example.com",
                                                         subject: "s"),
                                    rich, boundary: fixedBoundaries())
        XCTAssertEqual(raw, Data([
            "From: a@example.com",
            "To: c@example.com",
            "Subject: s",
            "MIME-Version: 1.0",
            "Content-Type: multipart/mixed; boundary=\"pm-B1\"",
            "",
            "--pm-B1",
            "Content-Type: multipart/alternative; boundary=\"pm-alt-B2\"",
            "",
            "--pm-alt-B2",
            "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: base64",
            "",
            "cGxhaW4=",
            "--pm-alt-B2",
            "Content-Type: text/html; charset=UTF-8",
            "Content-Transfer-Encoding: base64",
            "",
            "PHA+cmljaDwvcD4=",
            "--pm-alt-B2--",
            "--pm-B1",
            "Content-Type: application/pdf; name=\"résumé.pdf\"",
            "Content-Disposition: attachment; filename=\"résumé.pdf\"",
            "Content-Transfer-Encoding: base64",
            "",
            pdfBase64.joined(separator: "\n"),
            "--pm-B1--",
        ].joined(separator: "\r\n").utf8))
    }

    /// Every envelope header, in today's order and form.
    func testPlainMessageWithEveryHeaderBytes() {
        let raw = MIMEBuilder.build(from: "Ron <ron@example.com>", to: "jane@example.com",
                                    cc: "cc@example.com", bcc: "secret@example.com, two@example.com",
                                    subject: "Re: s", bodyText: "b",
                                    inReplyTo: "<msg1@example.com>",
                                    references: "<msg0@example.com> <msg00@example.com>",
                                    messageId: "<fixed@dreamail.local>")
        XCTAssertEqual(raw, Data([
            "From: Ron <ron@example.com>",
            "To: jane@example.com",
            "Cc: cc@example.com",
            "Bcc: secret@example.com, two@example.com",
            "Subject: Re: s",
            "Message-ID: <fixed@dreamail.local>",
            "In-Reply-To: <msg1@example.com>",
            "References: <msg0@example.com> <msg00@example.com> <msg1@example.com>",
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: base64",
            "",
            "Yg==",
        ].joined(separator: "\r\n").utf8))
    }

    /// The plain message encodes the text as typed; the entity encodes it
    /// with CRLF line breaks (a bare CR is left alone).
    func testTextLineBreaks() throws {
        let text = "one\ntwo\r\nthree\rfour"
        func decodedText(_ data: Data) -> String {
            let root = RawMIME.parse(data)
            return String(decoding: RawMIME.decodedBody(root, in: data), as: UTF8.self)
        }
        let plain = MIMEBuilder.build(from: "a@example.com", to: "c@example.com", subject: "s",
                                      bodyText: text)
        XCTAssertEqual(decodedText(plain), text)
        let entity = try PGPMIMEBuilder.entity(MIMEBuilder.Content(bodyText: text))
        XCTAssertEqual(decodedText(entity.bytes), "one\r\ntwo\r\nthree\rfour")
    }

    // MARK: - The entity

    func testEntityIsCanonicalAndSevenBit() throws {
        let entity = try PGPMIMEBuilder.entity(rich, boundary: fixedBoundaries())
        XCTAssertEqual(entity.bytes, Data([
            "Content-Type: multipart/mixed; boundary=\"pm-B1\"",
            "",
            "--pm-B1",
            "Content-Type: multipart/alternative; boundary=\"pm-alt-B2\"",
            "",
            "--pm-alt-B2",
            "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: base64",
            "",
            "cGxhaW4=",
            "--pm-alt-B2",
            "Content-Type: text/html; charset=UTF-8",
            "Content-Transfer-Encoding: base64",
            "",
            "PHA+cmljaDwvcD4=",
            "--pm-alt-B2--",
            "--pm-B1",
            "Content-Type: application/pdf; name=\"=?UTF-8?B?csOpc3Vtw6kucGRm?=\"",
            "Content-Disposition: attachment; filename=\"=?UTF-8?B?csOpc3Vtw6kucGRm?=\"",
            "Content-Transfer-Encoding: base64",
            "",
            pdfBase64.joined(separator: "\r\n"),
            "--pm-B1--",
        ].joined(separator: "\r\n").utf8))
    }

    /// Non-ASCII everywhere a user can type: still 7-bit, CRLF only, every
    /// part base64 (RFC 3156 §3 forbids 8bit and binary in signed data).
    func testEntityNeverCarriesEightBit() throws {
        let content = MIMEBuilder.Content(
            bodyText: String(repeating: "Ümlaute — 中文 ✓\n", count: 20),
            bodyHTML: "<p>Grüße</p>",
            attachments: [.init(filename: "Prüfbericht №1.pdf", mimeType: "application/pdf",
                                data: Data((0..<255).map { UInt8($0) }))])
        let bytes = try PGPMIMEBuilder.entity(content).bytes
        XCTAssertTrue(bytes.allSatisfy { $0 < 0x80 })
        XCTAssertTrue(PGPMIMEBuilder.isTransportSafe(bytes))
        let encodings = String(decoding: bytes, as: UTF8.self).components(separatedBy: "\r\n")
            .filter { $0.lowercased().hasPrefix("content-transfer-encoding:") }
        XCTAssertEqual(encodings, Array(repeating: "Content-Transfer-Encoding: base64", count: 3))

        let signed = try PGPMIMEBuilder.signed(alice, entity: PGPMIMEBuilder.entity(content),
                                               signature: PGPCorpus.lf(PGPCorpus.fakeSignature), micalg: .sha256)
        XCTAssertTrue(PGPMIMEBuilder.isTransportSafe(signed), "the whole message, ASCII envelope")
    }

    func testTransportSafety() {
        func safe(_ s: String) -> Bool { PGPMIMEBuilder.isTransportSafe(Data(s.utf8)) }
        XCTAssertTrue(safe(""))
        XCTAssertTrue(safe("a\r\nb\r\n\r\n"))
        XCTAssertTrue(safe(String(repeating: "x", count: 998) + "\r\n"))
        XCTAssertFalse(safe(String(repeating: "x", count: 999)))
        XCTAssertFalse(safe("a\nb"), "bare LF")
        XCTAssertFalse(safe("a\rb"), "bare CR")
        XCTAssertFalse(safe("a\r"), "CR at the end")
        XCTAssertFalse(safe("é"), "8bit")
        XCTAssertFalse(safe("a\u{0}b"), "NUL")
        XCTAssertTrue(safe("a\tb"), "tab inside a line")
        for control in Array(0x01...0x08) + [0x0B, 0x0C] + Array(0x0E...0x1F) + [0x7F] {
            XCTAssertFalse(PGPMIMEBuilder.isTransportSafe(Data([0x61, UInt8(control), 0x62])),
                           "control \(control)")
        }
        XCTAssertFalse(safe("a \r\nb"), "trailing space")
        XCTAssertFalse(safe("a\t\r\nb"), "trailing tab")
        XCTAssertFalse(safe("a "), "trailing space at the end")
    }

    func testEntityThatCannotTravelUnchangedIsRefused() {
        let content = MIMEBuilder.Content(bodyText: "b", attachments: [
            .init(filename: "a.bin", mimeType: "application/é", data: Data("x".utf8)),
        ])
        XCTAssertThrowsError(try PGPMIMEBuilder.entity(content)) {
            XCTAssertEqual($0 as? PGPMIMEBuilder.BuildError, .entityNotTransportSafe)
        }
    }

    // MARK: - multipart/signed

    func testSignedMessageBytes() throws {
        let next = fixedBoundaries()
        let entity = try PGPMIMEBuilder.entity(MIMEBuilder.Content(bodyText: "Hi Bob"), boundary: next)
        XCTAssertEqual(entity.bytes, Data([
            "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: base64",
            "",
            "SGkgQm9i",
        ].joined(separator: "\r\n").utf8))

        let raw = try PGPMIMEBuilder.signed(alice, entity: entity,
                                            signature: PGPCorpus.lf(PGPCorpus.fakeSignature),
                                            micalg: .sha256, boundary: next)
        XCTAssertEqual(raw, Data([
            "From: Alice Example <alice@example.org>",
            "To: Bob Example <bob@example.net>",
            "Subject: Hello",
            "Message-ID: <id@example.org>",
            "MIME-Version: 1.0",
            "Content-Type: multipart/signed; boundary=\"pm-signed-B1\"; micalg=pgp-sha256; "
                + "protocol=\"application/pgp-signature\"",
            "",
            "--pm-signed-B1",
            "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: base64",
            "",
            "SGkgQm9i",
            "--pm-signed-B1",
            "Content-Type: application/pgp-signature; name=\"signature.asc\"",
            "Content-Description: OpenPGP digital signature",
            "Content-Disposition: attachment; filename=\"signature.asc\"",
            "",
            "-----BEGIN PGP SIGNATURE-----",
            "",
            PGPCorpus.fakePayload,
            "=TEST",
            "-----END PGP SIGNATURE-----",
            "--pm-signed-B1--",
        ].joined(separator: "\r\n").utf8))
    }

    /// The first part is the entity byte for byte, as RFC 3156 reads it:
    /// after the delimiter line, up to the CRLF before the next one.
    func testSignedPartIsExactlyTheEntity() throws {
        let entity = try PGPMIMEBuilder.entity(rich)
        let raw = try PGPMIMEBuilder.signed(alice, entity: entity,
                                            signature: PGPCorpus.crlf(PGPCorpus.fakeSignature),
                                            micalg: .sha512)
        let root = RawMIME.parse(raw)
        XCTAssertEqual(root.contentType.mimeType, "multipart/signed")
        XCTAssertEqual(root.contentType.parameters["micalg"], "pgp-sha512")
        XCTAssertEqual(root.children.count, 2)
        XCTAssertEqual(RawMIME.bytes(raw, root.children[0].range), entity.bytes)
        XCTAssertEqual(RawMIME.decodedBody(root.children[1], in: raw),
                       PGPCorpus.crlf(PGPCorpus.fakeSignature))
    }

    /// LF or CRLF from the engine, with or without a final line break: the
    /// same message.
    func testArmorLineBreaksAreNormalised() throws {
        let entity = try PGPMIMEBuilder.entity(MIMEBuilder.Content(bodyText: "b"))
        let variants = [PGPCorpus.lf(PGPCorpus.fakeSignature), PGPCorpus.crlf(PGPCorpus.fakeSignature),
                        PGPCorpus.lf(PGPCorpus.fakeSignature + "\n"),
                        PGPCorpus.crlf(PGPCorpus.fakeSignature + "\n\n")]
        let messages = try variants.map {
            try PGPMIMEBuilder.signed(alice, entity: entity, signature: $0, micalg: .sha256,
                                      boundary: { "X" })
        }
        XCTAssertEqual(Set(messages).count, 1)
    }

    func testEngineOutputThatIsNotOneSignatureBlockIsRefused() throws {
        let entity = try PGPMIMEBuilder.entity(MIMEBuilder.Content(bodyText: "b"))
        let bad: [Data] = [
            Data(), Data([0x89, 0x01, 0x33]),
            PGPCorpus.lf(PGPCorpus.fakeMessage),
            PGPCorpus.lf(PGPCorpus.fakeSignature + "\n" + PGPCorpus.fakeSignature),
            PGPCorpus.lf("Preface\n" + PGPCorpus.fakeSignature),
            PGPCorpus.lf(PGPCorpus.fakeSignature.replacingOccurrences(of: "=TEST", with: "=TÉST")),
            PGPCorpus.lf(PGPCorpus.fakeSignature.replacingOccurrences(of: "=TEST", with: "=TE\rST")),
        ]
        for signature in bad {
            XCTAssertThrowsError(try PGPMIMEBuilder.signed(alice, entity: entity, signature: signature,
                                                           micalg: .sha256)) {
                XCTAssertEqual($0 as? PGPMIMEBuilder.BuildError, .notArmored)
            }
        }
    }

    func testAContentLineLikeTheDelimiterIsRefused() throws {
        let entity = try PGPMIMEBuilder.entity(MIMEBuilder.Content(bodyText: "b"))
        let signature = PGPCorpus.lf(PGPCorpus.fakeSignature.replacingOccurrences(
            of: "=TEST", with: "--pm-signed-X\n=TEST"))
        XCTAssertThrowsError(try PGPMIMEBuilder.signed(alice, entity: entity, signature: signature,
                                                       micalg: .sha256, boundary: { "X" })) {
            XCTAssertEqual($0 as? PGPMIMEBuilder.BuildError, .boundaryInContent)
        }
        let ciphertext = PGPCorpus.lf(PGPCorpus.fakeMessage.replacingOccurrences(
            of: "=TEST", with: "--pm-encrypted-X--\n=TEST"))
        XCTAssertThrowsError(try PGPMIMEBuilder.encrypted(alice, ciphertext: ciphertext,
                                                          boundary: { "X" })) {
            XCTAssertEqual($0 as? PGPMIMEBuilder.BuildError, .boundaryInContent)
        }
    }

    // MARK: - multipart/encrypted

    func testEncryptedMessageBytes() throws {
        let raw = try PGPMIMEBuilder.encrypted(alice, ciphertext: PGPCorpus.lf(PGPCorpus.fakeMessage),
                                               boundary: fixedBoundaries())
        XCTAssertEqual(raw, Data([
            "From: Alice Example <alice@example.org>",
            "To: Bob Example <bob@example.net>",
            "Subject: Hello",
            "Message-ID: <id@example.org>",
            "MIME-Version: 1.0",
            "Content-Type: multipart/encrypted; boundary=\"pm-encrypted-B1\"; "
                + "protocol=\"application/pgp-encrypted\"",
            "",
            "--pm-encrypted-B1",
            "Content-Type: application/pgp-encrypted",
            "Content-Description: PGP/MIME version identification",
            "",
            "Version: 1",
            "",
            "--pm-encrypted-B1",
            "Content-Type: application/octet-stream; name=\"encrypted.asc\"",
            "Content-Description: OpenPGP encrypted message",
            "Content-Disposition: inline; filename=\"encrypted.asc\"",
            "",
            "-----BEGIN PGP MESSAGE-----",
            "",
            PGPCorpus.fakePayload,
            "=TEST",
            "-----END PGP MESSAGE-----",
            "--pm-encrypted-B1--",
        ].joined(separator: "\r\n").utf8))

        let root = RawMIME.parse(raw)
        XCTAssertEqual(RawMIME.decodedBody(root.children[0], in: raw), Data("Version: 1\r\n".utf8))
    }

    func testEngineOutputThatIsNotOneMessageBlockIsRefused() {
        for ciphertext in [Data(), PGPCorpus.lf(PGPCorpus.fakeSignature), Data([0xC1, 0x0E])] {
            XCTAssertThrowsError(try PGPMIMEBuilder.encrypted(alice, ciphertext: ciphertext)) {
                XCTAssertEqual($0 as? PGPMIMEBuilder.BuildError, .notArmored)
            }
        }
    }

    // MARK: - Boundaries and headers

    /// Every boundary in a signed message is distinct, and none is the
    /// start of another (a delimiter matches by prefix).
    func testBoundariesAreUnique() throws {
        let raw = try PGPMIMEBuilder.signed(alice, entity: PGPMIMEBuilder.entity(rich),
                                            signature: PGPCorpus.lf(PGPCorpus.fakeSignature), micalg: .sha256)
        var boundaries: [String] = []
        func collect(_ part: RawMIMEPart) {
            if let boundary = part.contentType.parameters["boundary"] { boundaries.append(boundary) }
            part.children.forEach(collect)
        }
        collect(RawMIME.parse(raw))
        XCTAssertEqual(boundaries.count, 3)
        for (i, a) in boundaries.enumerated() {
            for (j, b) in boundaries.enumerated() where i != j {
                XCTAssertFalse(b.hasPrefix(a), "\(a) / \(b)")
            }
        }
    }

    /// Envelope headers outside only; the content's own headers inside only.
    func testHeadersOutsideAndInside() throws {
        let envelope = MIMEBuilder.Envelope(
            from: "Alice Example <alice@example.org>", to: "bob@example.net", cc: "carol@example.net",
            bcc: "dave@example.net", subject: "Ré: hello", inReplyTo: "<1@example.net>",
            references: "<0@example.net>", messageId: "<2@example.org>")
        let outside = ["from", "to", "cc", "bcc", "subject", "message-id", "in-reply-to", "references",
                       "mime-version", "content-type"]
        let entity = try PGPMIMEBuilder.entity(MIMEBuilder.Content(bodyText: "b"))

        let signed = try PGPMIMEBuilder.signed(envelope, entity: entity,
                                               signature: PGPCorpus.lf(PGPCorpus.fakeSignature), micalg: .sha256)
        let root = RawMIME.parse(signed)
        XCTAssertEqual(root.headers.map(\.name), outside)
        XCTAssertEqual(root.header("subject"), "=?UTF-8?B?UsOpOiBoZWxsbw==?=")
        XCTAssertEqual(root.children[0].headers.map(\.name), ["content-type", "content-transfer-encoding"])
        XCTAssertEqual(root.children[1].headers.map(\.name),
                       ["content-type", "content-description", "content-disposition"])

        XCTAssertThrowsError(try PGPMIMEBuilder.encrypted(
            envelope, ciphertext: PGPCorpus.lf(PGPCorpus.fakeMessage))) {
            XCTAssertEqual($0 as? PGPMIMEBuilder.BuildError, .bccNotAllowed)
        }
        var noBcc = envelope
        noBcc.bcc = ""
        let encrypted = RawMIME.parse(try PGPMIMEBuilder.encrypted(
            noBcc, ciphertext: PGPCorpus.lf(PGPCorpus.fakeMessage)))
        XCTAssertEqual(encrypted.headers.map(\.name), outside.filter { $0 != "bcc" })
        XCTAssertEqual(encrypted.children.map { $0.headers.map(\.name) }, [
            ["content-type", "content-description"],
            ["content-type", "content-description", "content-disposition"],
        ])
        // What gets encrypted names nobody and has no subject.
        XCTAssertEqual(RawMIME.parse(entity.bytes).headers.map(\.name),
                       ["content-type", "content-transfer-encoding"])
    }

    // MARK: - Read back by the receiving code

    func testOwnSignedMessageVerifiesWithPGPInspection() async throws {
        for content in [MIMEBuilder.Content(bodyText: "Hi Bob"), rich] {
            let entity = try PGPMIMEBuilder.entity(content)
            let raw = try PGPMIMEBuilder.signed(alice, entity: entity,
                                                signature: PGPCorpus.lf(PGPCorpus.fakeSignature), micalg: .sha256)
            XCTAssertEqual(PGPInspection.findings(inRaw: raw, enabled: true),
                           [PGPLocatedFinding(.mimeSigned, path: [])])

            let engine = FakeOpenPGPEngine()
            engine.detachedResults[entity.bytes] = [.good(signer: FakeOpenPGPEngine.alice)]
            let checked = await PGPInspection.security(ofRaw: raw, engine: engine, enabled: true)
            let result = try XCTUnwrap(checked)
            XCTAssertEqual(PGPSecurityRules.indicator(for: result).reason,
                           .signed(address: "alice@example.org"))
            XCTAssertTrue(PGPSecurityRules.indicator(for: result).showsSignedMark)
            XCTAssertEqual(result.signedContent, entity.bytes)
            XCTAssertEqual(engine.calls, [.verifyDetached(signedData: entity.bytes,
                                                          signature: PGPCorpus.crlf(PGPCorpus.fakeSignature))])
        }
    }

    func testOwnEncryptedMessageDecryptsWithPGPInspection() async throws {
        let raw = try PGPMIMEBuilder.encrypted(alice, ciphertext: PGPCorpus.lf(PGPCorpus.fakeMessage))
        XCTAssertEqual(PGPInspection.findings(inRaw: raw, enabled: true),
                       [PGPLocatedFinding(.mimeEncrypted, path: [])])

        let engine = FakeOpenPGPEngine()
        engine.decryption = .success(PGPDecryptionResult(plaintext: Data("hi".utf8), signatures: []))
        let checked = await PGPInspection.security(ofRaw: raw, engine: engine, enabled: true)
        let result = try XCTUnwrap(checked)
        XCTAssertEqual(PGPSecurityRules.indicator(for: result).reason, .encrypted)
        XCTAssertEqual(engine.calls, [.decrypt(PGPCorpus.crlf(PGPCorpus.fakeMessage))])
    }
}
