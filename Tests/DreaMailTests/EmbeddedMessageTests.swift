import XCTest

/// Attached messages (`message/rfc822`), as in an Italian certified-mail
/// (PEC) delivery: S/MIME `multipart/signed` around a `multipart/mixed` with
/// the envelope text, `daticert.xml` and the original message
/// `postacert.eml`, itself a forward with an attached message. The fixture
/// is built here, with made-up names and reserved domains only.
final class EmbeddedMessageTests: XCTestCase {

    // MARK: - Fixture (Gmail `format=full` tree)

    private func b64(_ s: String) -> String { Data(s.utf8).base64URLEncoded() }

    private func part(_ mime: String, filename: String = "",
                      headers: [(String, String)] = [], data: String? = nil,
                      attachmentId: String? = nil, size: Int = 0,
                      parts: [[String: Any]]? = nil) -> [String: Any] {
        var body: [String: Any] = ["size": size]
        if let data { body["data"] = b64(data) }
        if let attachmentId { body["attachmentId"] = attachmentId }
        var p: [String: Any] = [
            "mimeType": mime, "filename": filename, "body": body,
            "headers": headers.map { ["name": $0.0, "value": $0.1] },
        ]
        if let parts { p["parts"] = parts }
        return p
    }

    static let envelopeText = """
        Messaggio di posta certificata

        Il giorno 01/12/2026 alle ore 10:00:00 (+0100) il messaggio
        "Fwd: Preventivo" è stato inviato da "mittente@pec.example"
        indirizzato a:
        destinatario@pec.example
        Il messaggio originale è incluso in allegato.
        Identificativo messaggio: opec0001.20261201@pec.example

        Certified email message
        On 01/12/2026 at 10:00:00 (+0100) the message "Fwd: Preventivo"
        was sent by "mittente@pec.example" and addressed to:
        destinatario@pec.example
        The original message is attached.
        Message identifier: opec0001.20261201@pec.example
        """

    static let envelopeHTML = """
        <html><body><p>Messaggio di posta certificata</p>\
        <p>Il messaggio originale è incluso in allegato.</p>\
        <p>Identificativo messaggio: opec0001.20261201@pec.example</p>\
        <p>The original message is attached.</p>\
        <p>Message identifier: opec0001.20261201@pec.example</p></body></html>
        """

    /// `postacertAttachmentId` nil: Gmail gave the attached message no
    /// attachment id (download goes through the raw message).
    private func pecMessage(postacertAttachmentId: String? = nil) throws -> GMessage {
        let original = part("text/plain", headers: [
            ("From", "Anna Bianchi <anna.bianchi@example.net>"),
            ("To", "Mario Rossi <mario.rossi@example.org>"),
            ("Date", "Mon, 30 Nov 2026 09:00:00 +0100"),
            ("Subject", "Preventivo"),
            ("Content-Type", "text/plain; charset=utf-8"),
        ], data: "Testo originale del preventivo.")
        let forward = part("multipart/mixed", headers: [
            ("From", "Mario Rossi <mario.rossi@example.org>"),
            ("To", "Ufficio <ufficio@example.com>"),
            ("Cc", "Archivio <archivio@example.com>"),
            ("Date", "Tue, 1 Dec 2026 09:59:00 +0100"),
            ("Subject", "Fwd: Preventivo"),
            ("Content-Type", "multipart/mixed; boundary=\"inner\""),
        ], parts: [
            part("multipart/alternative", parts: [
                part("text/plain", data: "Ti inoltro il preventivo."),
                part("text/html", data: "<div>Ti inoltro il <b>preventivo</b>.</div>"
                     + "<img src=\"https://tracker.example.net/p.gif\">"),
            ]),
            part("application/pdf", filename: "preventivo.pdf",
                 attachmentId: "att-pdf", size: 2048),
            part("message/rfc822", headers: [("Content-Type", "message/rfc822")],
                 parts: [original]),
        ])
        let payload = part("multipart/signed", headers: [
            ("From", "\"Per conto di: mittente@pec.example\" <posta-certificata@pec.example>"),
            ("To", "destinatario@pec.example"),
            ("Subject", "POSTA CERTIFICATA: Fwd: Preventivo"),
            ("Content-Type", "multipart/signed; protocol=\"application/pkcs7-signature\"; "
                + "micalg=sha-256; boundary=\"signed\""),
        ], parts: [
            part("multipart/mixed", parts: [
                part("multipart/alternative", parts: [
                    part("text/plain", data: Self.envelopeText),
                    part("text/html", data: Self.envelopeHTML),
                ]),
                part("application/xml", filename: "daticert.xml",
                     attachmentId: "att-daticert", size: 900),
                part("message/rfc822", filename: "postacert.eml", headers: [
                    ("Content-Type", "message/rfc822; name=\"postacert.eml\""),
                    ("Content-Disposition", "inline; filename=\"postacert.eml\""),
                ], attachmentId: postacertAttachmentId, size: 4096, parts: [forward]),
            ]),
            part("application/pkcs7-signature", filename: "smime.p7s",
                 attachmentId: "att-p7s", size: 6000),
        ])
        let json: [String: Any] = [
            "id": "pec1", "threadId": "t1", "labelIds": ["INBOX"],
            "snippet": "Messaggio di posta certificata", "internalDate": "1796112000000",
            "payload": payload,
        ]
        return try JSONDecoder().decode(
            GMessage.self, from: JSONSerialization.data(withJSONObject: json))
    }

    // MARK: - Parse tree

    func testEnvelopeTextAndHTMLStayWholeAndUnmixed() throws {
        let (m, _) = MessageParser.parse(try pecMessage(), accountId: "a", pgp: true)
        XCTAssertTrue(m.bodyText.hasPrefix(Self.envelopeText))
        XCTAssertTrue(m.bodyText.contains("Identificativo messaggio:"))
        XCTAssertTrue(m.bodyText.contains("Message identifier:"))
        let html = try XCTUnwrap(m.bodyHTML)
        XCTAssertTrue(html.hasPrefix(Self.envelopeHTML), "the envelope's own HTML, not an inner one")
        XCTAssertTrue(html.contains("Message identifier:"))
    }

    func testAttachedMessageIsInlineAfterTheBodyWithHeadersRecursively() throws {
        let (m, _) = MessageParser.parse(try pecMessage(), accountId: "a", pgp: true)
        let html = try XCTUnwrap(m.bodyHTML)
        let envelopeEnd = try XCTUnwrap(html.range(of: "Message identifier:")).upperBound
        let block = try XCTUnwrap(html.range(of: "dreamail-embedded-message"))
        XCTAssertLessThan(envelopeEnd, block.lowerBound)
        for line in ["<b>From:</b> Mario Rossi &lt;mario.rossi@example.org&gt;",
                     "<b>To:</b> Ufficio &lt;ufficio@example.com&gt;",
                     "<b>Cc:</b> Archivio &lt;archivio@example.com&gt;",
                     "<b>Date:</b> Tue, 1 Dec 2026 09:59:00 +0100",
                     "<b>Subject:</b> Fwd: Preventivo",
                     "<div>Ti inoltro il <b>preventivo</b>.</div>",
                     // The nested attached message, plain text made HTML.
                     "<b>From:</b> Anna Bianchi &lt;anna.bianchi@example.net&gt;",
                     "Testo originale del preventivo."] {
            XCTAssertTrue(html.contains(line), line)
        }
        XCTAssertEqual(html.components(separatedBy: "class=\"dreamail-embedded-message\"").count, 3)
        // The text gets the same, in order.
        let text = m.bodyText
        let forward = try XCTUnwrap(text.range(of: "From: Mario Rossi"))
        let nested = try XCTUnwrap(text.range(of: "Testo originale del preventivo."))
        XCTAssertLessThan(forward.lowerBound, nested.lowerBound)
        XCTAssertTrue(text.contains("Ti inoltro il preventivo."))
        // Gmail's own snippet is kept.
        XCTAssertEqual(m.snippet, "Messaggio di posta certificata")
    }

    func testAttachmentsListTheEmlFilesAndKeepDaticertAndSignature() throws {
        let (m, atts) = MessageParser.parse(try pecMessage(), accountId: "a", pgp: true)
        XCTAssertEqual(atts.map(\.filename),
                       ["daticert.xml", "postacert.eml", "preventivo.pdf",
                        "Preventivo.eml", "smime.p7s"])
        XCTAssertEqual(atts[1].gmailAttachmentId, "embedded:0.2")
        XCTAssertEqual(atts[1].mimeType, "message/rfc822")
        XCTAssertEqual(atts[3].gmailAttachmentId, "embedded:0.2.0.2")
        XCTAssertTrue(m.hasAttachment)
    }

    func testAttachedMessageWithGmailAttachmentIdKeepsIt() throws {
        let (_, atts) = MessageParser.parse(
            try pecMessage(postacertAttachmentId: "att-eml"), accountId: "a", pgp: true)
        XCTAssertEqual(atts.first { $0.filename == "postacert.eml" }?.gmailAttachmentId, "att-eml")
    }

    // MARK: - Forward: each file once

    /// The bug: the listed files (what a forward used to take) hold
    /// preventivo.pdf and the nested Preventivo.eml twice, once on their
    /// own and once inside postacert.eml. With or without Gmail attachment
    /// ids on the attached messages.
    func testListedFilesRepeatTheAttachedMessageFiles() throws {
        for id in [nil, "att-eml"] {
            let (_, listed) = MessageParser.parse(
                try pecMessage(postacertAttachmentId: id), accountId: "a", pgp: true)
            let names = listed.map(\.filename)
            XCTAssertTrue(names.contains("postacert.eml"))
            XCTAssertTrue(names.contains("preventivo.pdf"), "inside postacert.eml as well")
            XCTAssertTrue(names.contains("Preventivo.eml"), "inside postacert.eml as well")
        }
    }

    func testForwardTakesEachFileOnce() throws {
        for id in [nil, "att-eml"] {
            let forward = MessageParser.forwardAttachments(
                try pecMessage(postacertAttachmentId: id), accountId: "a", pgp: true)
            XCTAssertEqual(forward.map(\.filename),
                           ["daticert.xml", "postacert.eml", "smime.p7s"])
            XCTAssertEqual(forward[1].gmailAttachmentId, id ?? "embedded:0.2")
        }
        // The .eml a forward carries holds the inner files itself.
        let eml = try XCTUnwrap(EmbeddedMessage.rawPart(in: Data(Self.pecRaw.utf8), path: [0, 2]))
        XCTAssertTrue(String(decoding: eml, as: UTF8.self).contains("preventivo.pdf"))
    }

    /// A message without attached messages forwards all its files once, the
    /// same rows it lists.
    func testPlainMessageForwardsItsListedFilesOnce() throws {
        let json: [String: Any] = [
            "id": "m1", "threadId": "t1", "internalDate": "0",
            "payload": part("multipart/mixed", parts: [
                part("text/plain", data: "Ciao"),
                part("application/pdf", filename: "a.pdf", attachmentId: "att-a", size: 10),
                part("image/png", filename: "b.png", attachmentId: "att-b", size: 20),
            ]),
        ]
        let g = try JSONDecoder().decode(
            GMessage.self, from: JSONSerialization.data(withJSONObject: json))
        let (_, listed) = MessageParser.parse(g, accountId: "a", pgp: true)
        let forward = MessageParser.forwardAttachments(g, accountId: "a", pgp: true)
        XCTAssertEqual(listed.map(\.filename), ["a.pdf", "b.png"])
        XCTAssertEqual(forward.map(\.gmailAttachmentId), listed.map(\.gmailAttachmentId))
    }

    func testSMIMEWrapperIsNotOpenPGP() throws {
        let (m, atts) = MessageParser.parse(try pecMessage(), accountId: "a", pgp: true)
        XCTAssertEqual(m.isPGPMIME, false)
        XCTAssertNotEqual(m.isEncrypted, true)
        XCTAssertTrue(atts.contains { $0.filename == "smime.p7s" })
        let outline = MIMEOutline(gmail: try XCTUnwrap(try pecMessage().payload))
        XCTAssertEqual(PGPStructure.findings(in: outline, enabled: true), [])
    }

    func testHeaderValuesAreEscaped() {
        let e = EmbeddedMessage(
            headers: [.init(name: "From", value: "<script>x</script> <a@example.org>"),
                      .init(name: "Subject", value: "a & b")],
            text: "body", html: nil)
        XCTAssertTrue(e.htmlBlock.contains("<b>From:</b> &lt;script&gt;x&lt;/script&gt;"))
        XCTAssertTrue(e.htmlBlock.contains("<b>Subject:</b> a &amp; b"))
        XCTAssertFalse(e.htmlBlock.contains("<script>"))
        XCTAssertFalse(e.htmlBlock.contains("<b>To:</b>"), "empty headers are left out")
    }

    /// The attached message's markup goes through the same trusted wrapper
    /// as any body: the CSP comes before every byte of it.
    func testCombinedBodyIsLoadedBehindTheMessageCSP() throws {
        let (m, _) = MessageParser.parse(try pecMessage(), accountId: "a", pgp: true)
        let meta = HTMLBodyCSP.metaTag(allowRemoteImages: false)
        let doc = HTMLBodyDocument.assemble(html: try XCTUnwrap(m.bodyHTML),
                                            cspMeta: meta, styleCSS: "")
        XCTAssertTrue(doc.hasPrefix("<html><head>\(meta)"))
        XCTAssertFalse(meta.contains("https:"), "remote images stay blocked")
    }

    /// A third party's style sheet would apply to the whole document (the
    /// envelope and the header block included): it is dropped, and the
    /// block contains what its inline styles draw.
    func testAttachedMessageStyleSheetsAreDropped() {
        let e = EmbeddedMessage(headers: [], text: "", html: """
            <html><head><style>.dreamail-embedded-headers{display:none}</style>\
            <link rel="stylesheet" href="https://example.net/a.css"></head>\
            <body><p style="color:red">hi</p><STYLE>body{display:none}</style >\
            <style>p{}
            """)
        XCTAssertFalse(e.html.lowercased().contains("<style"))
        XCTAssertFalse(e.html.lowercased().contains("<link"))
        XCTAssertFalse(e.html.contains("display:none"))
        XCTAssertTrue(e.html.contains("<p style=\"color:red\">hi</p>"))
        XCTAssertTrue(e.htmlBlock.contains("contain:paint"))
    }

    /// A VIP vouches for their own mail, not for the third-party message
    /// they attached: its images need a click.
    func testVIPDoesNotAutoLoadAnAttachedMessage() throws {
        var (m, _) = MessageParser.parse(try pecMessage(), accountId: "a", pgp: true)
        m.senderAuth = true
        let vips: Set<String> = ["posta-certificata@pec.example"]
        XCTAssertFalse(RemoteImagePolicy.autoLoads(
            message: m, threadInSpam: false, policy: .vip, vipEmails: vips))
        XCTAssertTrue(RemoteImagePolicy.autoLoads(
            message: m, threadInSpam: false, policy: .vip, vipEmails: vips, messageOptIn: true))
        XCTAssertTrue(RemoteImagePolicy.autoLoads(
            message: m, threadInSpam: false, policy: .always, vipEmails: []))
        m.bodyHTML = Self.envelopeHTML
        XCTAssertTrue(RemoteImagePolicy.autoLoads(
            message: m, threadInSpam: false, policy: .vip, vipEmails: vips))
    }

    /// A reply's own quoted trail collapses behind "…"; the attached
    /// message after it stays shown, as in Gmail.
    func testQuotedTrailCollapseKeepsTheAttachedMessage() {
        let attached = EmbeddedMessage(
            headers: [.init(name: "Subject", value: "Allegato")],
            text: "Testo allegato", html: "<p>Testo allegato</p>")
        let joined = EmbeddedMessage.joined(
            text: "Ecco.\n\nOn Mon, 30 Nov 2026, Anna <anna@example.net> wrote:\n> prima\n",
            html: "<div>Ecco.</div><div class=\"gmail_quote\">prima</div>",
            embedded: [attached])
        let head = QuotedReply.authoredHTMLHead(joined.html ?? "")
        XCTAssertEqual(head, "<div>Ecco.</div>" + attached.htmlBlock)
        let text = QuotedReply.splitText(joined.text)
        XCTAssertEqual(text?.head, "Ecco." + attached.textBlock)
        XCTAssertFalse(text?.head.contains("> prima") ?? true)
        // A quote inside the attached message alone does not collapse it.
        let quoted = EmbeddedMessage(headers: [], text: "",
                                     html: "<div>x</div><div class=\"gmail_quote\">y</div>")
        let only = EmbeddedMessage.joined(text: "Ecco.", html: "<div>Ecco.</div>",
                                          embedded: [quoted])
        XCTAssertNil(QuotedReply.authoredHTMLHead(only.html ?? ""))
    }

    func testDepthLimitStopsInlineButKeepsTheFile() throws {
        var inner = part("text/plain", headers: [("Subject", "deepest")], data: "deepest body")
        for level in 0..<(EmbeddedMessage.maxDepth + 2) {
            inner = part("multipart/mixed", headers: [("Subject", "level \(level)")], parts: [
                part("text/plain", data: "level \(level)"),
                part("message/rfc822", filename: "l\(level).eml", parts: [inner]),
            ])
        }
        let json: [String: Any] = ["id": "d", "threadId": "t", "payload": inner]
        let g = try JSONDecoder().decode(GMessage.self,
                                         from: JSONSerialization.data(withJSONObject: json))
        let (m, atts) = MessageParser.parse(g, accountId: "a", pgp: false)
        XCTAssertFalse(m.bodyText.contains("deepest body"))
        XCTAssertEqual(atts.count, EmbeddedMessage.maxDepth + 1)
    }

    // MARK: - Names and ids

    func testAttachmentFilenameIsAlwaysEml() {
        func row(_ filename: String, subject: String = "") throws -> AttachmentRow {
            let json: [String: Any] = part("message/rfc822", filename: filename, parts: [
                part("text/plain", headers: [("Subject", subject)], data: "x"),
            ])
            let p = try JSONDecoder().decode(GMessage.Part.self,
                                             from: JSONSerialization.data(withJSONObject: json))
            return EmbeddedMessage.attachmentRow(p, messageId: "m", path: [1])
        }
        XCTAssertEqual(try row("postacert.eml").filename, "postacert.eml")
        XCTAssertEqual(try row("forwarded").filename, "forwarded.eml")
        XCTAssertEqual(try row("", subject: "Re: a/b").filename, "Re- a-b.eml")
        XCTAssertEqual(try row("").filename, "message.eml")
    }

    func testPathFromAttachmentId() {
        XCTAssertEqual(EmbeddedMessage.path(fromAttachmentId: "embedded:0.2"), [0, 2])
        XCTAssertEqual(EmbeddedMessage.path(fromAttachmentId: "embedded:3"), [3])
        XCTAssertNil(EmbeddedMessage.path(fromAttachmentId: "att-1"))
        XCTAssertNil(EmbeddedMessage.path(fromAttachmentId: "embedded:0..2"))
        XCTAssertNil(EmbeddedMessage.path(fromAttachmentId: "embedded:-1"))
        XCTAssertNil(EmbeddedMessage.path(fromAttachmentId: "embedded:a"))
    }

    // MARK: - Download from the raw message

    static let nestedRaw = [
        "From: Anna Bianchi <anna.bianchi@example.net>",
        "Subject: Preventivo",
        "Content-Type: text/plain; charset=utf-8",
        "",
        "Testo originale del preventivo.",
    ].joined(separator: "\r\n")

    static let forwardRaw = [
        "From: Mario Rossi <mario.rossi@example.org>",
        "Subject: Fwd: Preventivo",
        "Content-Type: multipart/mixed; boundary=\"inner\"",
        "",
        "--inner",
        "Content-Type: text/plain",
        "",
        "Ti inoltro il preventivo.",
        "--inner",
        "Content-Type: application/pdf; name=\"preventivo.pdf\"",
        "Content-Transfer-Encoding: base64",
        "",
        "JVBERi0=",
        "--inner",
        "Content-Type: message/rfc822",
        "",
        nestedRaw,
        "--inner--",
    ].joined(separator: "\r\n")

    static let pecRaw = [
        "From: posta-certificata@pec.example",
        "Subject: POSTA CERTIFICATA: Fwd: Preventivo",
        "MIME-Version: 1.0",
        "Content-Type: multipart/signed; protocol=\"application/pkcs7-signature\"; "
            + "micalg=sha-256; boundary=\"signed\"",
        "",
        "--signed",
        "Content-Type: multipart/mixed; boundary=\"mixed\"",
        "",
        "--mixed",
        "Content-Type: multipart/alternative; boundary=\"alt\"",
        "",
        "--alt",
        "Content-Type: text/plain",
        "",
        "Messaggio di posta certificata",
        "--alt",
        "Content-Type: text/html",
        "",
        "<p>Messaggio di posta certificata</p>",
        "--alt--",
        "--mixed",
        "Content-Type: application/xml; name=\"daticert.xml\"",
        "",
        "<postacert/>",
        "--mixed",
        "Content-Type: message/rfc822; name=\"postacert.eml\"",
        "Content-Disposition: inline; filename=\"postacert.eml\"",
        "",
        forwardRaw,
        "--mixed--",
        "--signed",
        "Content-Type: application/pkcs7-signature; name=\"smime.p7s\"",
        "Content-Transfer-Encoding: base64",
        "",
        "MIAGCSqGSIb3DQEHAqCAMIACAQE=",
        "--signed--",
        "",
    ].joined(separator: "\r\n")

    func testRawPartFollowsGmailPaths() {
        let raw = Data(Self.pecRaw.utf8)
        XCTAssertEqual(EmbeddedMessage.rawPart(in: raw, path: [0, 2]), Data(Self.forwardRaw.utf8))
        XCTAssertEqual(EmbeddedMessage.rawPart(in: raw, path: [0, 2, 0, 2]),
                       Data(Self.nestedRaw.utf8))
        // Not an attached message, or no such part.
        XCTAssertNil(EmbeddedMessage.rawPart(in: raw, path: [0, 1]))
        XCTAssertNil(EmbeddedMessage.rawPart(in: raw, path: [0, 2, 1]))
        XCTAssertNil(EmbeddedMessage.rawPart(in: raw, path: [0, 7]))
        XCTAssertNil(EmbeddedMessage.rawPart(in: raw, path: []))
    }
}
