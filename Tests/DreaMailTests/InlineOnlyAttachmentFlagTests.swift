import XCTest
import GRDB

/// Messages synced before signature images stopped counting as attachments
/// lose their paperclip, and their thread's, without a re-fetch.
final class InlineOnlyAttachmentFlagTests: XCTestCase {
    private let account = "a@x.com"

    func testStoredSignatureOnlyMessageLosesItsFlagAndItsThreads() async throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        let html = Data(#"<img src="cid:logo@sig">"#.utf8).base64URLEncoded()
        let json = """
        {"id": "m1", "threadId": "t1", "internalDate": "1751500000000",
         "payload": {"mimeType": "multipart/related", "headers": [], "parts": [
          {"mimeType": "text/html", "body": {"data": "\(html)"}},
          {"mimeType": "image/png", "filename": "logo.png",
           "headers": [{"name": "Content-ID", "value": "<logo@sig>"}],
           "body": {"attachmentId": "att", "size": 10}}]}}
        """
        var (m, rows) = MessageParser.parse(
            try JSONDecoder().decode(GMessage.self, from: Data(json.utf8)), accountId: account)
        m.hasAttachment = true   // as stored before the fix
        try await q.write { db in
            try Account(id: self.account, displayName: "P", historyId: nil,
                        lastSyncAt: nil, senderName: "").save(db)
            try SyncEngine.upsertDerivingThreads(
                db, items: [.init(message: m, attachments: rows)], accountId: self.account)
        }
        let before = try await q.read { try MailThread.fetchOne($0, key: "\(self.account):t1") }
        XCTAssertEqual(before?.hasAttachment, true)
        let engine = SyncEngine(accountId: account,
                                client: GmailClient(accountEmail: account,
                                                    testSession: URLSession(configuration: .ephemeral),
                                                    testAccessToken: "t"),
                                db: q)
        try await engine.clearInlineOnlyAttachmentFlags()
        let after = try await q.read { try MailThread.fetchOne($0, key: "\(self.account):t1") }
        XCTAssertEqual(after?.hasAttachment, false)
        let kept = try await q.read { try AttachmentRow.fetchCount($0) }
        XCTAssertEqual(kept, 1, "the row stays: the body needs its bytes")
    }
}
