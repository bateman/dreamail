import XCTest

/// `messages.list` skips TRASH and SPAM unless `includeSpamTrash=true`. The
/// history-expired reconcile lists both labels with a `newer_than` query; an
/// empty answer there deleted every cached trash and spam row.
final class GmailListMessagesQueryTests: XCTestCase {
    func testPlainListingOmitsIncludeSpamTrash() {
        let q = GmailClient.listMessagesQuery(
            query: "newer_than:90d", labelIds: ["INBOX"], pageToken: "p2",
            maxResults: 100, includeSpamTrash: false)
        XCTAssertEqual(q, [.init(name: "maxResults", value: "100"),
                           .init(name: "q", value: "newer_than:90d"),
                           .init(name: "labelIds", value: "INBOX"),
                           .init(name: "pageToken", value: "p2")])
    }

    /// Gmail rejects `labelIds=INBOX,CATEGORY_SOCIAL` with 400 "Invalid
    /// label": several labels go out as a repeated key.
    func testSeveralLabelsAreRepeatedKeysInTheURL() throws {
        let q = GmailClient.listMessagesQuery(
            query: nil, labelIds: try XCTUnwrap(OlderMail.spec(for: .social)).labelIds, pageToken: nil,
            maxResults: 50, includeSpamTrash: false)
        let url = GmailClient.url(path: "/threads", query: q)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.filter { $0.name == "labelIds" }.map(\.value),
                       ["INBOX", "CATEGORY_SOCIAL"])
        XCTAssertFalse(url.absoluteString.contains(","), url.absoluteString)
    }

    func testExplicitIncludeSpamTrash() {
        let q = GmailClient.listMessagesQuery(
            query: nil, labelIds: [], pageToken: nil, maxResults: 1, includeSpamTrash: true)
        XCTAssertTrue(q.contains(.init(name: "includeSpamTrash", value: "true")))
    }

    func testTrashAndSpamLabelsAlwaysIncludeSpamTrash() {
        for label in ["TRASH", "SPAM"] {
            let q = GmailClient.listMessagesQuery(
                query: "newer_than:90d", labelIds: [label], pageToken: nil,
                maxResults: 100, includeSpamTrash: false)
            XCTAssertTrue(q.contains(.init(name: "includeSpamTrash", value: "true")), label)
            XCTAssertTrue(q.contains(.init(name: "labelIds", value: label)), label)
        }
    }

    /// Capped paging loops take Gmail's max page but never list past `limit`.
    func testListPageSizeUsesMaxButNeverOvershootsLimit() {
        XCTAssertEqual(GmailClient.maxListPageSize, 500)
        XCTAssertEqual(SyncEngine.listPageSize(listed: 0, limit: 3_000), 500)
        XCTAssertEqual(SyncEngine.listPageSize(listed: 2_900, limit: 3_000), 100)
        XCTAssertEqual(SyncEngine.listPageSize(listed: 0, limit: 40), 40)
        XCTAssertEqual(SyncEngine.listPageSize(listed: 0, limit: .max), 500)
        XCTAssertEqual(SyncEngine.listPageSize(listed: 3_000, limit: 3_000), 1)
    }
}
