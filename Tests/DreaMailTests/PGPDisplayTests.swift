import XCTest

/// What the message view shows for an OpenPGP message (step 4B): the body
/// that replaces the original, the header summary, the signature details,
/// and which stored messages are worth a raw fetch. Inline cleartext
/// signatures go through the engine like PGP/MIME ones.
final class PGPDisplayTests: XCTestCase {

    private func indicator(_ security: PGPMessageSecurity) -> PGPIndicator {
        PGPSecurityRules.indicator(for: security)
    }

    private func display(_ security: PGPMessageSecurity) -> PGPBodyDisplay {
        PGPDisplay.body(for: security, indicator: indicator(security))
    }

    private let from = "Alice Example <alice@example.org>"

    // MARK: - Inline cleartext

    /// Next to a badge, a name cannot end in something that looks like one.
    func testBadgeLookalikesLeaveTheEndOfAName() {
        for name in ["Acme ✅", "Acme ✔︎", "Acme✓", "Acme 🔏", "Acme 🔒 ", "Acme ☑️", "Acme ✅🔒"] {
            XCTAssertEqual(PGPDisplay.withoutBadgeLookalikes(name), "Acme", name)
        }
        XCTAssertEqual(PGPDisplay.withoutBadgeLookalikes("Acme ✅ Support"), "Acme ✅ Support", "only at the end")
        XCTAssertEqual(PGPDisplay.withoutBadgeLookalikes("Zoë Ångström"), "Zoë Ångström")
        XCTAssertEqual(PGPDisplay.withoutBadgeLookalikes("✅"), "✅", "never an empty name")
    }

    /// The address shown next to the badge is the From mailbox, not an
    /// address the display name spells out.
    func testTheAddressNextToTheBadgeIsTheMailbox() {
        let from = "\"security@bank.example\" <mallory@evil.example>"
        XCTAssertEqual(MessageParser.emailAddress(from), "mallory@evil.example")
        XCTAssertEqual(PGPSecurityRules.senderAddress(from), "mallory@evil.example")
    }

    func testInlineCleartextGoesToTheEngineAndShowsOnlyItsText() async throws {
        let engine = FakeOpenPGPEngine()
        engine.cleartext = .success(PGPCleartextResult(
            signedText: Data("Hello, this is a cleartext-signed message.\n-- dash-escaped line\n".utf8),
            signatures: [.good(signer: FakeOpenPGPEngine.alice)]))
        let checked = await PGPInspection.security(
            ofRaw: PGPCorpus.crlf(PGPCorpus.inlineSigned), engine: engine, enabled: true)
        let security = try XCTUnwrap(checked)
        XCTAssertEqual(indicator(security).reason, .signed(address: "alice@example.org"))
        XCTAssertEqual(display(security),
                       .text("Hello, this is a cleartext-signed message.\n-- dash-escaped line\n"),
                       "the engine's text, never the stored body")
        guard case .verifyCleartext(let sent) = engine.calls.first else {
            return XCTFail("the engine was not asked")
        }
        XCTAssertTrue(String(decoding: sent, as: UTF8.self).hasPrefix("-----BEGIN PGP SIGNED MESSAGE-----"))
    }

    func testInlineCleartextFailuresAreNeverValid() async throws {
        for result: Result<PGPCleartextResult, PGPEngineError> in [
            .success(PGPCleartextResult(signedText: Data("x".utf8), signatures: [.bad])),
            .success(PGPCleartextResult(signedText: Data("x".utf8), signatures: [.unknownKey(keyID: "1234")])),
            .failure(.malformed),
        ] {
            let engine = FakeOpenPGPEngine()
            engine.cleartext = result
            let checked = await PGPInspection.security(
                ofRaw: PGPCorpus.crlf(PGPCorpus.inlineSigned), engine: engine, enabled: true)
            let security = try XCTUnwrap(checked)
            XCTAssertFalse(indicator(security).showsSignedMark)
            XCTAssertEqual(display(security), .original)
        }
    }

    func testInlineCleartextWithTextAroundItIsOnlyPartlySigned() async throws {
        let wrapped = PGPCorpus.inlineSigned + "\n\n-- \nList footer anyone could add\n"
        let engine = FakeOpenPGPEngine()
        engine.cleartext = .success(PGPCleartextResult(signedText: Data("x".utf8),
                                                       signatures: [.good(signer: FakeOpenPGPEngine.alice)]))
        let checked = await PGPInspection.security(
            ofRaw: PGPCorpus.crlf(wrapped), engine: engine, enabled: true)
        let security = try XCTUnwrap(checked)
        XCTAssertEqual(indicator(security).reason, .partlySigned)
        XCTAssertEqual(display(security), .original)
    }

    func testSwitchedOffInlineCleartextIsNotRead() async {
        let engine = FakeOpenPGPEngine()
        let none = await PGPInspection.security(ofRaw: PGPCorpus.crlf(PGPCorpus.inlineSigned),
                                                engine: engine, enabled: false)
        XCTAssertNil(none)
        XCTAssertEqual(engine.calls, [])
    }

    // MARK: - Body

    func testAGoodPGPMIMESignatureShowsTheSignedPartsText() {
        let signed = Data("Content-Type: text/plain; charset=utf-8\r\n\r\nHello Bob, caf\u{e9}.\r\n".utf8)
        let security = PGPMessageSecurity(
            encryption: .notEncrypted,
            signature: .checked([.good(signer: FakeOpenPGPEngine.alice)], coversWholeMessage: true),
            fromHeader: from, signedContent: signed)
        XCTAssertEqual(display(security), .text("Hello Bob, caf\u{e9}.\r\n"))
    }

    /// A decrypted message renders like any other (Gmail): its HTML part,
    /// from the decrypted entity only, with its text alternative for "Show
    /// plain text"; remote content stays blocked for the whole message.
    func testDecryptedHTMLIsShownFromTheEntityWithRemoteContentBlocked() {
        let plaintext = Data("""
            Content-Type: multipart/alternative; boundary="b"\r
            \r
            --b\r
            Content-Type: text/plain; charset=utf-8\r
            \r
            Secret plan\r
            --b\r
            Content-Type: text/html; charset=utf-8\r
            \r
            <p>Secret <img src="https://evil.example/x?">plan</p>\r
            --b--\r

            """.utf8)
        let security = PGPMessageSecurity(
            encryption: .decrypted(PGPDecryptionResult(plaintext: plaintext, signatures: []),
                                   coversWholeMessage: true),
            signature: .unsigned, fromHeader: from)
        let indicator = indicator(security)
        XCTAssertTrue(indicator.render.blocksRemoteContent, "EFAIL: never any remote content")
        guard case .html(let html, let text) = display(security) else { return XCTFail("not HTML") }
        XCTAssertEqual(html, "<p>Secret <img src=\"https://evil.example/x?\">plan</p>")
        XCTAssertEqual(text, "Secret plan")
        XCTAssertEqual(display(security).shownText, "Secret plan", "a reply quotes text, never HTML")
    }

    /// An HTML-only entity: its HTML is shown, its text is the HTML as text.
    func testDecryptedHTMLOnlyHasItsTextForPlainView() {
        let plaintext = Data("Content-Type: text/html\r\n\r\n<p>Hi <b>Bob</b></p>".utf8)
        let security = PGPMessageSecurity(
            encryption: .decrypted(PGPDecryptionResult(plaintext: plaintext, signatures: []),
                                   coversWholeMessage: true),
            signature: .unsigned, fromHeader: from)
        guard case .html(let html, let text) = display(security) else { return XCTFail("not HTML") }
        XCTAssertEqual(html, "<p>Hi <b>Bob</b></p>")
        XCTAssertFalse(text.contains("<"))
        XCTAssertTrue(text.contains("Bob"))
    }

    /// A good PGP/MIME signature over `multipart/alternative` (what DreaMail
    /// sends): the HTML alternative of the signed part, never Gmail's tree.
    func testAGoodSignatureOverAlternativeShowsTheSignedHTML() {
        let signed = Data("""
            Content-Type: multipart/alternative; boundary="a"\r
            \r
            --a\r
            Content-Type: text/plain; charset=utf-8\r
            \r
            Ciao\r
            -- \r
            Fabio <https://example.org>\r
            --a\r
            Content-Type: text/html; charset=utf-8\r
            \r
            <div>Ciao</div><div><a href="https://example.org">Fabio</a></div>\r
            --a--\r

            """.utf8)
        let security = PGPMessageSecurity(
            encryption: .notEncrypted,
            signature: .checked([.good(signer: FakeOpenPGPEngine.alice)], coversWholeMessage: true),
            fromHeader: from, signedContent: signed)
        XCTAssertTrue(indicator(security).render.blocksRemoteContent,
                      "a remote image is not signed: none under the signed mark")
        XCTAssertEqual(display(security),
                       .html("<div>Ciao</div><div><a href=\"https://example.org\">Fabio</a></div>",
                             text: "Ciao\r\n-- \r\nFabio <https://example.org>"))
    }

    /// An HTML attachment inside the signed part is not the body.
    func testAnHTMLAttachmentIsNotTakenForTheBody() {
        let signed = Data("""
            Content-Type: multipart/mixed; boundary="m"\r
            \r
            --m\r
            Content-Type: text/plain\r
            \r
            the message\r
            --m\r
            Content-Type: text/html\r
            Content-Disposition: attachment; filename="page.html"\r
            \r
            <p>attached</p>\r
            --m--\r

            """.utf8)
        let security = PGPMessageSecurity(
            encryption: .notEncrypted,
            signature: .checked([.good(signer: FakeOpenPGPEngine.alice)], coversWholeMessage: true),
            fromHeader: from, signedContent: signed)
        XCTAssertEqual(display(security), .text("the message"))
    }

    /// An HTML file marked `inline` with a name (Apple Mail) next to the
    /// text is a file, not the body's HTML alternative.
    func testAnInlineNamedHTMLFileIsNotTakenForTheBody() {
        let signed = Data("""
            Content-Type: multipart/mixed; boundary="m"\r
            \r
            --m\r
            Content-Type: text/plain\r
            \r
            the message\r
            --m\r
            Content-Type: text/html; name="report.html"\r
            Content-Disposition: inline; filename="report.html"\r
            \r
            <p>report</p>\r
            --m--\r

            """.utf8)
        let security = PGPMessageSecurity(
            encryption: .notEncrypted,
            signature: .checked([.good(signer: FakeOpenPGPEngine.alice)], coversWholeMessage: true),
            fromHeader: from, signedContent: signed)
        XCTAssertEqual(display(security), .text("the message"))
    }

    /// `cid:` images of the HTML come from the same entity, inlined.
    func testInlineImagesOfTheEntityAreInlined() {
        let png = Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString()
        let plaintext = Data("""
            Content-Type: multipart/related; boundary="r"\r
            \r
            --r\r
            Content-Type: text/html\r
            \r
            <p>Logo <img src="cid:logo@x"></p>\r
            --r\r
            Content-Type: image/png\r
            Content-ID: <logo@x>\r
            Content-Transfer-Encoding: base64\r
            \r
            \(png)\r
            --r--\r

            """.utf8)
        let security = PGPMessageSecurity(
            encryption: .decrypted(PGPDecryptionResult(plaintext: plaintext, signatures: []),
                                   coversWholeMessage: true),
            signature: .unsigned, fromHeader: from)
        guard case .html(let html, _) = display(security) else { return XCTFail("not HTML") }
        XCTAssertFalse(html.contains("cid:"))
        XCTAssertTrue(html.contains("data:image/png;base64,"))
    }

    /// One image referenced many times would build a copy per reference:
    /// over what is shown, the text alternative instead, never the build.
    func testManyReferencesToOneImageFallBackToText() {
        let png = Data(repeating: 0x41, count: 200 * 1024).base64EncodedString()
        let refs = String(repeating: "<img src=\"cid:logo@x\">", count: 50)
        let plaintext = Data("""
            Content-Type: multipart/alternative; boundary="a"\r
            \r
            --a\r
            Content-Type: text/plain\r
            \r
            the text\r
            --a\r
            Content-Type: multipart/related; boundary="r"\r
            \r
            --r\r
            Content-Type: text/html\r
            \r
            <p>\(refs)</p>\r
            --r\r
            Content-Type: image/png\r
            Content-ID: <logo@x>\r
            Content-Transfer-Encoding: base64\r
            \r
            \(png)\r
            --r--\r
            --a--\r

            """.utf8)
        let security = PGPMessageSecurity(
            encryption: .decrypted(PGPDecryptionResult(plaintext: plaintext, signatures: []),
                                   coversWholeMessage: true),
            signature: .unsigned, fromHeader: from)
        XCTAssertEqual(display(security), .text("the text"))
    }

    /// A part decrypted on request, apart from the rest, stays text only.
    func testAPartDecryptedOnRequestStaysText() {
        let security = PGPMessageSecurity(
            encryption: .decrypted(PGPDecryptionResult(
                plaintext: Data("Content-Type: text/html\r\n\r\n<p>part</p>".utf8), signatures: []),
                                   coversWholeMessage: false),
            signature: .unsigned, fromHeader: from)
        XCTAssertEqual(display(security), .original)
        let part = PGPDisplay.separatePart(for: security) ?? ""
        XCTAssertTrue(part.contains("part"))
        XCTAssertFalse(part.contains("<"), "no HTML")
    }

    func testFailuresShowANoticeNeverArmor() {
        let cases: [(PGPEngineError, PGPBodyNotice)] = [
            (.unavailable, .unavailable), (.noSecretKey, .noSecretKey),
            (.passphraseRequired, .passphraseRequired),
            (.notIntegrityProtected, .notIntegrityProtected),
            (.malformed, .unsupportedFormat), (.unsupported, .unsupportedFormat), (.tooLarge, .tooLarge),
        ]
        for (error, notice) in cases {
            let security = PGPMessageSecurity(encryption: .failed(error), signature: .unsigned,
                                              fromHeader: from)
            XCTAssertEqual(display(security), .notice(notice))
            XCTAssertFalse(notice.text.contains("BEGIN PGP"))
        }
        // An attacker on the path can cause any of these: none reads as
        // more harmless than a failed integrity check.
        let unauthenticated: [PGPBodyNotice] = [.notIntegrityProtected, .unsupportedFormat, .tooLarge]
        XCTAssertEqual(Set(unauthenticated.map(\.text)), ["This message could not be decrypted."])
        for notice in unauthenticated {
            let detail = notice.detail?.lowercased() ?? ""
            for hint in ["update", "unencrypted", "resend", "harmless", "version"] {
                XCTAssertFalse(detail.contains(hint), "\(notice): \(hint)")
            }
        }
        let tones = [PGPEngineError.notIntegrityProtected, .malformed, .unsupported, .tooLarge].map {
            PGPSecurityRules.indicator(for: PGPMessageSecurity(encryption: .failed($0), signature: .unsigned,
                                                               fromHeader: from)).tone
        }
        XCTAssertEqual(Set(tones), [.error], "one colour for every failure")
    }

    func testDecryptedWithoutTextSaysSo() {
        let security = PGPMessageSecurity(
            encryption: .decrypted(PGPDecryptionResult(
                plaintext: Data("Content-Type: image/png\r\n\r\nxx".utf8), signatures: []),
                                   coversWholeMessage: true),
            signature: .unsigned, fromHeader: from)
        XCTAssertEqual(display(security), .notice(.noReadableText))
    }

    func testAPartDecryptedOnRequestIsShownApart() {
        let security = PGPMessageSecurity(
            encryption: .decrypted(PGPDecryptionResult(plaintext: Data("Content-Type: text/plain\r\n\r\npart".utf8),
                                                       signatures: []), coversWholeMessage: false),
            signature: .unsigned, fromHeader: from)
        XCTAssertEqual(display(security), .original)
        XCTAssertEqual(PGPDisplay.separatePart(for: security), "part")
        XCTAssertEqual(indicator(security).render.decryptedContent, .separateView)
    }

    func testAnAttachmentIsNotTakenForTheText() {
        let entity = Data("""
            Content-Type: multipart/mixed; boundary="m"\r
            \r
            --m\r
            Content-Type: text/plain\r
            Content-Disposition: attachment; filename="notes.txt"\r
            \r
            attached\r
            --m\r
            Content-Type: text/plain\r
            \r
            the message\r
            --m--\r

            """.utf8)
        XCTAssertEqual(PGPDisplay.readableText(ofEntity: entity), "the message")
    }

    // MARK: - Header and details

    /// An unknown key is "cannot verify", not an error; a bad signature is
    /// never shown as valid.
    func testSummaryWording() {
        let unknown = PGPMessageSecurity(encryption: .notEncrypted,
                                         signature: .checked([.unknownKey(keyID: "ABCD")], coversWholeMessage: true),
                                         fromHeader: from)
        XCTAssertEqual(indicator(unknown).tone, .neutral)
        XCTAssertEqual(PGPDisplay.summary(indicator(unknown))?.title, "Can’t verify the signature: unknown key")

        let bad = PGPMessageSecurity(encryption: .notEncrypted,
                                     signature: .checked([.good(signer: FakeOpenPGPEngine.alice), .bad],
                                                         coversWholeMessage: true),
                                     fromHeader: from)
        XCTAssertEqual(indicator(bad).tone, .error)
        XCTAssertEqual(PGPDisplay.summary(indicator(bad))?.title, "Invalid signature")
        XCTAssertEqual(display(bad), .original)

        let plain = PGPMessageSecurity(encryption: .notEncrypted, signature: .unsigned, fromHeader: from)
        XCTAssertNil(PGPDisplay.summary(indicator(plain)))
    }

    func testSignatureLines() {
        var expired = FakeOpenPGPEngine.alice
        expired = PGPKeySummary(key: expired.key, userIDs: expired.userIDs, hasSecretKey: false,
                                created: nil, expires: nil, validity: .expired)
        let security = PGPMessageSecurity(
            encryption: .notEncrypted,
            signature: .checked([.good(signer: FakeOpenPGPEngine.alice), .keyNotValid(signer: expired),
                                 .unknownKey(keyID: "1234ABCD"), .bad, .unsupported],
                                coversWholeMessage: true),
            fromHeader: from)
        XCTAssertEqual(PGPDisplay.signatureLines(security).map(\.status),
                       [.valid, .expired, .unknownKey, .invalid, .unsupported])
        XCTAssertEqual(PGPDisplay.signatureLines(security)[2].keyIdentifier, "1234ABCD")
        XCTAssertEqual(PGPDisplay.grouped("AAAABBBBCCCCDD"), "AAAA BBBB CCCC DD")
    }

    // MARK: - Candidates

    func testCandidates() {
        func row(_ name: String, _ type: String) -> AttachmentRow {
            AttachmentRow(id: nil, messageId: "a:m", gmailAttachmentId: "x", filename: name,
                          mimeType: type, size: 1)
        }
        XCTAssertTrue(PGPDisplay.isCandidate(bodyText: "", attachments: [row("signature.asc", "application/pgp-signature")],
                                             enabled: true))
        XCTAssertTrue(PGPDisplay.isCandidate(bodyText: "", attachments: [row("encrypted.asc", "application/octet-stream")],
                                             enabled: true))
        XCTAssertTrue(PGPDisplay.isCandidate(bodyText: "x\n-----BEGIN PGP SIGNED MESSAGE-----\n", attachments: [],
                                             enabled: true))
        XCTAssertFalse(PGPDisplay.isCandidate(bodyText: "hello", attachments: [row("a.pdf", "application/pdf")],
                                              enabled: true))
        XCTAssertFalse(PGPDisplay.isCandidate(bodyText: "-----BEGIN PGP SIGNED MESSAGE-----",
                                              attachments: [row("signature.asc", "application/pgp-signature")],
                                              enabled: false), "off: nothing is looked at")
    }

    // MARK: - Review round 1

    /// R3: the signed mark only when the From the card shows names the
    /// address the signature vouches for.
    func testTheSignedMarkNeedsTheDisplayedSender() {
        let signed = PGPIndicator(tone: .positive, reason: .signed(address: "alice@example.org"),
                                  showsSignedMark: true, showsLock: false, render: .plain)
        for shown in ["Alice <alice@example.org>", "ALICE@Example.ORG", "\"Alice, Inc.\" <alice@example.org>"] {
            XCTAssertEqual(PGPDisplay.bound(signed, displayedFrom: shown), signed, shown)
        }
        for shown in ["Boss <boss@corp.com>", "\"alice@example.org\" <mallory@evil.example>",
                      "=?utf-8?q?alice@example.org?= <mallory@evil.example>",
                      "Alice <alice@example.org>, Boss <boss@corp.com>", ""] {
            let bound = PGPDisplay.bound(signed, displayedFrom: shown)
            XCTAssertEqual(bound.reason, .signerIsNotSender, shown)
            XCTAssertFalse(bound.showsSignedMark, shown)
        }
        let encrypted = PGPIndicator(tone: .positive, reason: .encryptedAndSigned(address: "alice@example.org"),
                                     showsSignedMark: true, showsLock: true,
                                     render: PGPRenderPolicy(decryptedContent: .inline, blocksRemoteContent: true))
        let bound = PGPDisplay.bound(encrypted, displayedFrom: "Boss <boss@corp.com>")
        XCTAssertTrue(bound.showsLock, "still encrypted")
        XCTAssertEqual(bound.render, encrypted.render)
        XCTAssertFalse(bound.showsSignedMark)
    }

    /// R4: plaintext above the cap is never handed to a `Text`.
    func testLongDecryptedTextIsNotShown() {
        let long = String(repeating: "a", count: PGPDisplay.maxShownBytes + 1)
        for body in [long, "<p>" + String(repeating: "a", count: 4 * PGPDisplay.maxShownBytes) + "</p>"] {
            let type = body.hasPrefix("<p>") ? "text/html" : "text/plain"
            let security = PGPMessageSecurity(
                encryption: .decrypted(PGPDecryptionResult(
                    plaintext: Data("Content-Type: \(type)\r\n\r\n\(body)".utf8), signatures: []),
                                       coversWholeMessage: true),
                signature: .unsigned, fromHeader: from)
            XCTAssertEqual(display(security), .notice(.tooLongToShow))
        }
        let cleartext = PGPMessageSecurity(
            encryption: .notEncrypted,
            signature: .checked([.good(signer: FakeOpenPGPEngine.alice)], coversWholeMessage: true),
            fromHeader: from, signedText: Data(long.utf8))
        XCTAssertEqual(display(cleartext), .notice(.tooLongToShow))
    }

    /// R1: an address another stored key already claims is flagged.
    func testAddressesClaimedByAnotherStoredKey() {
        let boss = FakeOpenPGPEngine.key("CCCC", ["Boss <boss@corp.com>"])
        let mallory = FakeOpenPGPEngine.key("DDDD", ["Mallory <mallory@evil.example>", "<BOSS@corp.com>"])
        XCTAssertEqual(PGPDisplay.addressesClaimedElsewhere([mallory], stored: [boss]),
                       [mallory.key: ["boss@corp.com"]])
        XCTAssertEqual(PGPDisplay.addressesClaimedElsewhere([boss], stored: [boss]), [:], "the same key is no clash")
        XCTAssertEqual(PGPDisplay.addressesClaimedElsewhere([mallory], stored: []), [:])
        // Two keys of the same file claiming one address flag each other.
        XCTAssertEqual(PGPDisplay.addressesClaimedElsewhere([mallory, boss], stored: []),
                       [mallory.key: ["boss@corp.com"], boss.key: ["boss@corp.com"]])
    }

    /// A user ID cannot fake a second line or reorder what is shown.
    func testUserIDsAreShownSafely() {
        XCTAssertEqual(PGPDisplay.safeUserID("Alice <alice@example.org>"), "Alice <alice@example.org>")
        XCTAssertEqual(PGPDisplay.safeUserID("Mallory\n<boss@corp.com>"), "Mallory\u{27E8}U+000A\u{27E9}<boss@corp.com>")
        XCTAssertEqual(PGPDisplay.safeUserID("x\u{202E}moc.proc@ssob"), "x\u{27E8}U+202E\u{27E9}moc.proc@ssob")
        XCTAssertEqual(PGPDisplay.safeUserID("Zoë <zoe@example.org>"), "Zoë <zoe@example.org>", "letters stay")
        // Invisible format characters are shown too.
        XCTAssertEqual(PGPDisplay.safeUserID("bo\u{200B}ss\u{2060}\u{FEFF}x\u{00AD}y"),
                       "bo\u{27E8}U+200B\u{27E9}ss\u{27E8}U+2060\u{27E9}\u{27E8}U+FEFF\u{27E9}x\u{27E8}U+00AD\u{27E9}y")
    }
}
