import XCTest

/// Gmail's "Forward as attachment": each original travels as a
/// `message/rfc822` part, byte for byte, named after its subject.
final class ForwardAsAttachmentTests: XCTestCase {
    private let original = Data([
        "From: Ann Example <ann@example.com>",
        "To: you@example.com",
        "Subject: Invoice 42",
        "Received: from mx.example.com by mx.example.org",
        "MIME-Version: 1.0",
        "Content-Type: text/plain; charset=UTF-8",
        "",
        "Please pay.",
        "",
    ].joined(separator: "\r\n").utf8)

    private func message(_ subject: String, id: String = "m1") -> Message {
        Message(id: "you@example.com:\(id)", accountId: "you@example.com", gmailId: id,
                threadId: "you@example.com:t1", fromHeader: "ann@example.com",
                toHeader: "you@example.com", ccHeader: "", bccHeader: "", subject: subject,
                date: Date(), snippet: "", bodyText: "", bodyHTML: nil, messageIdHeader: "",
                referencesHeader: "", labelIds: "INBOX", isUnread: false, hasAttachment: false)
    }

    private func build(_ attachments: [MIMEBuilder.Attachment]) -> Data {
        MIMEBuilder.build(from: "you@example.com", to: "it@example.com", subject: "Fwd: Invoice 42",
                          bodyText: "See attached.", attachments: attachments)
    }

    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    // MARK: - Subject and file name

    func testSubjectIsFwdForOneAndEmptyForSeveral() {
        XCTAssertEqual(ForwardAsAttachment.subject(for: [message("Invoice 42")]), "Fwd: Invoice 42")
        XCTAssertEqual(ForwardAsAttachment.subject(for: [message("FWD: Invoice 42")]), "FWD: Invoice 42",
                       "no second Fwd:")
        XCTAssertEqual(ForwardAsAttachment.subject(for: [message("a", id: "m1"), message("b", id: "m2")]), "")
        XCTAssertEqual(ForwardAsAttachment.subject(for: []), "")
    }

    func testAttachmentIsTheRawOriginalNamedAfterTheSubject() {
        let att = ForwardAsAttachment.attachment(raw: original, subject: "Invoice 42")
        XCTAssertEqual(att.filename, "Invoice 42.eml")
        XCTAssertEqual(att.mimeType, "message/rfc822")
        XCTAssertEqual(att.data, original, "the bytes as Gmail holds them, untouched")
        XCTAssertNil(att.fromEncryptedOriginal, "kept whether or not Encrypt is on")
    }

    func testFilenameIsSanitised() {
        let name = { ForwardAsAttachment.attachment(raw: self.original, subject: $0).filename }
        XCTAssertEqual(name("../../etc/passwd"), "-..-etc-passwd.eml", "no path, no leading dot")
        XCTAssertEqual(name("a/b:c"), "a-b-c.eml")
        XCTAssertEqual(name("evil\u{202E}fdp.exe"), "evilfdp.exe.eml", "bidi override dropped")
        XCTAssertEqual(name("line\r\nbreak"), "linebreak.eml")
        XCTAssertEqual(name(""), "message.eml")
        XCTAssertEqual(name(". . ."), "message.eml")
        XCTAssertLessThanOrEqual(name(String(repeating: "é", count: 300)).utf8.count, 255)
    }

    // MARK: - MIME structure

    func testSevenBitOriginalIsEmbeddedAsIs() {
        let raw = build([ForwardAsAttachment.attachment(raw: original, subject: "Invoice 42")])
        let s = text(raw)
        XCTAssertTrue(s.contains("Content-Type: multipart/mixed; boundary="))
        XCTAssertTrue(s.contains("\r\nContent-Type: message/rfc822; name=\"Invoice 42.eml\"\r\n"
            + "Content-Disposition: attachment; filename=\"Invoice 42.eml\"\r\n"
            + "Content-Transfer-Encoding: 7bit\r\n\r\n"
            + "From: Ann Example <ann@example.com>\r\n"), s)
        XCTAssertTrue(s.contains("Received: from mx.example.com by mx.example.org\r\n"),
                      "every header kept")
        // Read back as a reader would: the attached part is the original, byte for byte.
        XCTAssertEqual(EmbeddedMessage.rawPart(in: raw, path: [1]), original)
    }

    func testEightBitOriginalStaysEightBitInAPlainMessage() {
        let utf8 = Data("Subject: Caffè\r\n\r\nGrazie, è pronto.\r\n".utf8)
        let att = MIMEBuilder.Attachment(filename: "Caffè.eml", mimeType: "message/rfc822", data: utf8)
        let s = text(build([att]))
        XCTAssertTrue(s.contains("Content-Transfer-Encoding: 8bit\r\n\r\nSubject: Caffè\r\n"), s)
        XCTAssertEqual(EmbeddedMessage.rawPart(in: build([att]), path: [1]), utf8)
        // A signed or encrypted entity must be 7-bit: base64 there.
        let entity = text(MIMEBuilder.entity(.init(bodyText: "b", attachments: [att])))
        XCTAssertFalse(entity.contains("Content-Transfer-Encoding: 8bit"))
        XCTAssertTrue(entity.contains("Content-Type: message/rfc822; name="))
        XCTAssertTrue(entity.contains(utf8.base64EncodedString().prefix(40)))
    }

    func testCanonicalEntityKeepsASevenBitOriginal() {
        let att = ForwardAsAttachment.attachment(raw: original, subject: "Invoice 42")
        let entity = text(MIMEBuilder.entity(.init(bodyText: "b", attachments: [att])))
        XCTAssertTrue(entity.contains("Content-Transfer-Encoding: 7bit\r\n\r\nFrom: Ann Example"))
    }

    func testBareLineFeedsBecomeCRLF() {
        let lf = Data("Subject: s\n\nbody\n".utf8)
        let att = MIMEBuilder.Attachment(filename: "s.eml", mimeType: "message/rfc822", data: lf)
        XCTAssertEqual(MIMEBuilder.embeddedMessageBody(att, canonical: true)?.text, "Subject: s\r\n\r\nbody\r\n")
    }

    /// What cannot travel as lines goes as base64.
    func testUnsafeOriginalsFallBackToBase64() {
        let cases: [(String, Data)] = [
            ("a NUL byte", Data("Subject: s\r\n\r\na\u{0}b\r\n".utf8)),
            ("a bare CR", Data("Subject: s\r\n\r\na\rb\r\n".utf8)),
            ("a line over 998 bytes", Data(("Subject: s\r\n\r\n" + String(repeating: "x", count: 999)).utf8)),
            ("bytes that are not UTF-8", Data([0x53, 0x3A, 0x20, 0xE8, 0x0D, 0x0A])),
        ]
        for (what, data) in cases {
            let att = MIMEBuilder.Attachment(filename: "s.eml", mimeType: "message/rfc822", data: data)
            XCTAssertNil(MIMEBuilder.embeddedMessageBody(att, canonical: false), what)
            let raw = build([att])
            XCTAssertTrue(text(raw).contains("Content-Type: message/rfc822; name=\"s.eml\"\r\n"
                + "Content-Disposition: attachment; filename=\"s.eml\"\r\n"
                + "Content-Transfer-Encoding: base64\r\n"), what)
            XCTAssertEqual(EmbeddedMessage.rawPart(in: raw, path: [1]), data, what)
        }
    }

    func testOtherFilesStayBase64() {
        let att = MIMEBuilder.Attachment(filename: "a.txt", mimeType: "text/plain", data: Data("hi\r\n".utf8))
        XCTAssertNil(MIMEBuilder.embeddedMessageBody(att, canonical: false))
        XCTAssertTrue(text(build([att])).contains("Content-Transfer-Encoding: base64"))
    }

    func testSeveralMessagesEachTheirOwnPart() {
        let second = Data("Subject: Receipt\r\n\r\nThanks.\r\n".utf8)
        let raw = build([ForwardAsAttachment.attachment(raw: original, subject: "Invoice 42"),
                         ForwardAsAttachment.attachment(raw: second, subject: "Receipt")])
        let s = text(raw)
        XCTAssertEqual(s.components(separatedBy: "Content-Type: message/rfc822;").count - 1, 2)
        XCTAssertTrue(s.contains("filename=\"Invoice 42.eml\""))
        XCTAssertTrue(s.contains("filename=\"Receipt.eml\""))
        XCTAssertEqual(EmbeddedMessage.rawPart(in: raw, path: [1]), original)
        XCTAssertEqual(EmbeddedMessage.rawPart(in: raw, path: [2]), second)
    }

    // MARK: - Size

    func testOverGmailsLimitSaysSo() {
        let small = ForwardAsAttachment.attachment(raw: original, subject: "a")
        XCTAssertNil(ForwardAsAttachment.sizeNotice([small]))
        let half = MIMEBuilder.Attachment(filename: "b.eml", mimeType: "message/rfc822",
                                          data: Data(count: 12_500_000))
        XCTAssertNil(ForwardAsAttachment.sizeNotice([half, half]), "25 MB exactly is within")
        XCTAssertNotNil(ForwardAsAttachment.sizeNotice([half, half, small]))
    }
}
