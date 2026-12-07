import XCTest

/// `+` in a query value reaches Google as `%2B` (a bare `+` decodes to a
/// space), and ids go into Gmail paths as one encoded segment. Checked on
/// the encoded URL: decoded `queryItems` would turn `%2B` back into `+`.
final class GoogleQueryEncodingTests: XCTestCase {
    func testGmailSearchAndPageTokenKeepPlus() throws {
        let url = GmailClient.url(path: "/messages",
                                  query: [.init(name: "q", value: "from:a+b@example.com +word"),
                                         .init(name: "pageToken", value: "P+1")])
        let query = url.absoluteString
        XCTAssertTrue(query.contains("q=from:a%2Bb@example.com%20%2Bword"), query)
        XCTAssertTrue(query.contains("pageToken=P%2B1"), query)
        XCTAssertFalse(query.contains("+"), query)
    }

    func testPeopleSyncAndPageTokenKeepPlus() throws {
        let request = PeopleClient.request(.saved, syncToken: "S+1", pageToken: "P+2", accessToken: "AT")
        let query = try XCTUnwrap(request.url?.absoluteString)
        XCTAssertTrue(query.contains("syncToken=S%2B1"), query)
        XCTAssertTrue(query.contains("pageToken=P%2B2"), query)
    }

    func testGmailMessageIdIsOnePathSegment() async throws {
        OlderMailStubProtocol.state.set(.reply(#"{"id":"x","threadId":"t"}"#))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OlderMailStubProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = GmailClient(accountEmail: "me@example.com", testSession: session,
                                 testAccessToken: "test-token")
        _ = try await client.getMessage(id: "a/b?c#d", format: "metadata")
        let url = try XCTUnwrap(OlderMailStubProtocol.state.lastURL)
        XCTAssertTrue(url.absoluteString.hasSuffix("/users/me/messages/a%2Fb%3Fc%23d?format=metadata"),
                      url.absoluteString)
    }

    func testBatchPartEncodesId() {
        let body = GmailBatch.buildRequestBody(ids: ["a/b?c"], format: "full", boundary: "b1")
        let s = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(s.contains("GET /gmail/v1/users/me/messages/a%2Fb%3Fc?format=full"), s)
    }
}
