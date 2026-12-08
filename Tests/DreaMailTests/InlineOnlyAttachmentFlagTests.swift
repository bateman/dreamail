import XCTest
import GRDB

/// Messages synced before signature images stopped counting as attachments
/// lose their paperclip, and their thread's, without a re-fetch.
final class InlineOnlyAttachmentFlagTests: XCTestCase {
    private let account = "a@x.com"
    private let imgHTML = #"<p>Hi</p><img src="cid:logo@sig">"#

    private func part(_ name: String, mime: String = "image/png", cid: String? = "logo@sig",
                      id: String = "att") -> String {
        let header = cid.map { #"[{"name": "Content-ID", "value": "<\#($0)>"}]"# } ?? "[]"
        return """
        {"mimeType": "\(mime)", "filename": "\(name)", "headers": \(header),
         "body": {"attachmentId": "\(id)", "size": 10}}
        """
    }

    /// Runs the pass over one stored message; returns its flag and thread's.
    private func run(html: String, parts: [String], labels: String = "INBOX",
                     dropBody: Bool = false) async throws -> (message: Bool, thread: Bool?) {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        let body = Data(html.utf8).base64URLEncoded()
        let json = """
        {"id": "m1", "threadId": "t1", "internalDate": "1751500000000",
         "payload": {"mimeType": "multipart/related", "headers": [], "parts": [
          {"mimeType": "text/html", "body": {"data": "\(body)"}}, \(parts.joined(separator: ","))]}}
        """
        var (parsed, parsedRows) = MessageParser.parse(
            try JSONDecoder().decode(GMessage.self, from: Data(json.utf8)), accountId: account)
        parsed.hasAttachment = true   // as stored before the fix
        parsed.labelIds = labels
        let (m, rows) = (parsed, parsedRows)
        try await q.write { db in
            try Account(id: self.account, displayName: "P", historyId: nil,
                        lastSyncAt: nil, senderName: "").save(db)
            try SyncEngine.upsertDerivingThreads(
                db, items: [.init(message: m, attachments: rows)], accountId: self.account)
            if dropBody { try db.execute(sql: "DELETE FROM message_body") }
        }
        let engine = SyncEngine(accountId: account,
                                client: GmailClient(accountEmail: account,
                                                    testSession: URLSession(configuration: .ephemeral),
                                                    testAccessToken: "t"),
                                db: q)
        try await engine.clearInlineOnlyAttachmentFlags()
        return try await q.read { db in
            (try Bool.fetchOne(db, sql: "SELECT hasAttachment FROM message WHERE id = ?",
                               arguments: [m.id]) ?? false,
             try MailThread.fetchOne(db, key: "\(self.account):t1")?.hasAttachment)
        }
    }

    func testSignatureOnlyMessageLosesItsFlagAndItsThreads() async throws {
        let r = try await run(html: imgHTML, parts: [part("logo.png")])
        XCTAssertFalse(r.message)
        XCTAssertEqual(r.thread, false)
    }

    func testSyntheticInlineNameIsHidden() async throws {
        let r = try await run(html: imgHTML, parts: [part("inline-logo.jpg", mime: "image/jpeg")])
        XCTAssertFalse(r.message)
    }

    func testRealFileKeepsTheFlag() async throws {
        let r = try await run(html: imgHTML, parts: [
            part("logo.png"), part("c.pdf", mime: "application/pdf", cid: nil, id: "pdf")])
        XCTAssertTrue(r.message)
        XCTAssertEqual(r.thread, true)
    }

    func testNoStoredBodyKeepsTheFlag() async throws {
        let r = try await run(html: imgHTML, parts: [part("logo.png")], dropBody: true)
        XCTAssertTrue(r.message)
    }

    func testDraftKeepsTheFlag() async throws {
        let r = try await run(html: imgHTML, parts: [part("logo.png")], labels: "DRAFT")
        XCTAssertTrue(r.message)
    }

    func testSVGAndNonRasterExtensionStayListed() async throws {
        let svg = try await run(html: imgHTML, parts: [part("logo.svg", mime: "image/svg+xml")])
        XCTAssertTrue(svg.message)
        let odd = try await run(html: imgHTML, parts: [part("logo.exe")])
        XCTAssertTrue(odd.message)
    }

    func testReferenceOutsideAnImgTagStaysListed() async throws {
        let comment = try await run(html: #"<!-- <img src="cid:logo@sig"> --><p>x</p>"#,
                                    parts: [part("logo.png")])
        XCTAssertTrue(comment.message)
        let iframe = try await run(html: #"<iframe src="cid:logo@sig"></iframe>"#,
                                   parts: [part("logo.png")])
        XCTAssertTrue(iframe.message)
    }

    func testRowStaysStoredAfterTheFlagIsCleared() async throws {
        let rows = [AttachmentRow(id: nil, messageId: "m", gmailAttachmentId: "a", filename: "logo.png",
                                  mimeType: "image/png", size: 1, contentId: "logo@sig")]
        XCTAssertTrue(CIDImageInliner.listed(rows, html: imgHTML).isEmpty)
        XCTAssertEqual(CIDImageInliner.listed(rows, html: "<p>none</p>").count, 1)
    }

    /// The payload names the hidden rows from the stored body, so the thread
    /// menu agrees for a message whose body is not loaded.
    func testPayloadListsHiddenRowsFromTheStoredBody() async throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        let body = Data(imgHTML.utf8).base64URLEncoded()
        let json = """
        {"id": "m1", "threadId": "t1", "internalDate": "1751500000000",
         "payload": {"mimeType": "multipart/related", "headers": [], "parts": [
          {"mimeType": "text/html", "body": {"data": "\(body)"}}, \(part("logo.png")),
          \(part("c.pdf", mime: "application/pdf", cid: nil, id: "pdf"))]}}
        """
        let (m, rows) = MessageParser.parse(
            try JSONDecoder().decode(GMessage.self, from: Data(json.utf8)), accountId: account)
        try await q.write { db in
            try Account(id: self.account, displayName: "P", historyId: nil,
                        lastSyncAt: nil, senderName: "").save(db)
            try SyncEngine.upsertDerivingThreads(
                db, items: [.init(message: m, attachments: rows)], accountId: self.account)
        }
        let payload = try await q.read {
            try ThreadDetailRepository.fetchPayload(threadId: "\(self.account):t1", db: $0)
        }
        XCTAssertEqual(payload.attachmentsByMessageId[m.id]?.count, 2)
        XCTAssertEqual(payload.inlineShownByMessageId[m.id]?.count, 1)
        XCTAssertEqual(ThreadRefresh.threadAttachments(in: payload).map(\.attachment.filename),
                       ["c.pdf"])
    }
}
