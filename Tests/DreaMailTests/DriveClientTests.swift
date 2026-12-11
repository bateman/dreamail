import XCTest

/// "Add to Drive" and Organize (DEC-209): query escaping, request building,
/// the upload choice, the grant check and the fake Drive of the demo.
final class DriveClientTests: XCTestCase {
    private func query(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }) { a, _ in a }
    }

    // MARK: Query escaping

    func testQuotedEscapesBackslashesAndSingleQuotes() {
        XCTAssertEqual(DriveClient.quoted("Bo's"), #"'Bo\'s'"#)
        XCTAssertEqual(DriveClient.quoted(#"a\b"#), #"'a\\b'"#)
        // A backslash before a quote cannot close the literal early.
        XCTAssertEqual(DriveClient.quoted(#"x\' or trashed=true or name='"#),
                       #"'x\\\' or trashed=true or name=\''"#)
    }

    func testFolderQueries() {
        let folders = "mimeType='application/vnd.google-apps.folder' and trashed=false"
        XCTAssertEqual(DriveClient.q(.suggested), folders)
        XCTAssertEqual(DriveClient.q(.starred), folders + " and starred=true")
        XCTAssertEqual(DriveClient.q(.children(of: "abc")), folders + " and 'abc' in parents")
        XCTAssertEqual(DriveClient.q(.named("Q'1")), folders + #" and name contains 'Q\'1'"#)
    }

    // MARK: Requests

    func testListRequestSendsTheQueryWithPlusEncoded() {
        let request = DriveClient.listFoldersRequest(.named("a+b"))
        XCTAssertTrue(request.url!.absoluteString.hasPrefix("https://www.googleapis.com/drive/v3/files?"))
        XCTAssertTrue(request.url!.absoluteString.contains("a%2Bb"))
        let items = query(request)
        XCTAssertEqual(items["q"], DriveClient.q(.named("a+b")))
        XCTAssertEqual(items["orderBy"], "folder,name")
        XCTAssertEqual(query(DriveClient.listFoldersRequest(.suggested))["orderBy"], "recency desc")
        XCTAssertTrue(items["fields"]!.contains("folderColorRgb"))
    }

    func testIdsCannotEscapeTheirPathSegment() {
        let request = DriveClient.getRequest(id: "../x?y=1#z")
        XCTAssertTrue(request.url!.absoluteString.contains("/drive/v3/files/%2E%2E%2Fx%3Fy%3D1%23z?fields="))
        XCTAssertNil(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "y" })
        XCTAssertNil(request.url!.fragment)
    }

    func testMoveRequestAddsOneParentAndRemovesTheOld() {
        let request = DriveClient.moveRequest(fileId: "f1", to: "dest", from: ["p1", "p2"])
        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.url!.path, "/drive/v3/files/f1")
        XCTAssertEqual(query(request)["addParents"], "dest")
        XCTAssertEqual(query(request)["removeParents"], "p1,p2")
    }

    func testMultipartRequestCarriesMetadataAndBytes() throws {
        let request = DriveClient.multipartRequest(name: "Report \"Q1\".pdf", mimeType: "application/pdf",
                                                   data: Data("PDF".utf8), parent: nil, boundary: "B")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(query(request)["uploadType"], "multipart")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "multipart/related; boundary=B")
        let body = String(decoding: request.httpBody!, as: UTF8.self)
        XCTAssertTrue(body.hasPrefix("--B\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n"))
        XCTAssertTrue(body.contains("\r\n--B\r\nContent-Type: application/pdf\r\n\r\nPDF\r\n--B--\r\n"))
        let meta = try JSONSerialization.jsonObject(with: DriveDemo.metadata(inMultipart: request.httpBody!))
        XCTAssertEqual((meta as? [String: Any])?["name"] as? String, "Report \"Q1\".pdf")
    }

    func testSenderChosenContentTypeCannotInjectAHeaderOrAConversion() {
        XCTAssertEqual(DriveClient.safeContentType("image/png"), "image/png")
        XCTAssertEqual(DriveClient.safeContentType("text/plain\r\nX-Evil: 1"), "application/octet-stream")
        XCTAssertEqual(DriveClient.safeContentType("text/plain; charset=utf-8"), "application/octet-stream")
        XCTAssertEqual(DriveClient.safeContentType("application/vnd.google-apps.document"),
                       "application/octet-stream")
        XCTAssertEqual(DriveClient.safeContentType(""), "application/octet-stream")
    }

    func testResumableStartAndSessionHost() {
        let request = DriveClient.resumableStartRequest(name: "big.zip", mimeType: "application/zip",
                                                        size: 9_000_000, parent: "p")
        XCTAssertEqual(query(request)["uploadType"], "resumable")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Upload-Content-Length"), "9000000")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Upload-Content-Type"), "application/zip")
        XCTAssertNotNil(DriveClient.sessionURL(
            "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&upload_id=x"))
        XCTAssertNil(DriveClient.sessionURL("https://evil.example.com/upload/drive/v3/files"))
        XCTAssertNil(DriveClient.sessionURL("http://www.googleapis.com/upload/drive/v3/files"))
        XCTAssertNil(DriveClient.sessionURL("https://www.googleapis.com/gmail/v1/users/me"))
        XCTAssertNil(DriveClient.sessionURL(nil))
    }

    // MARK: Upload choice and calls

    private final class Recorder: @unchecked Sendable {
        var requests: [URLRequest] = []
    }

    private func client(_ recorder: Recorder, demo: DriveDemo = DriveDemo()) -> DriveClient {
        var client = demo.client(accountId: "a@example.com")
        let answer = client.transport
        client.transport = { request in recorder.requests.append(request); return try await answer(request) }
        return client
    }

    func testSmallFilesGoMultipartAndLargeOnesResumable() async throws {
        let recorder = Recorder()
        let client = client(recorder)
        let small = try await client.upload(name: "a.txt", mimeType: "text/plain",
                                            data: Data(count: DriveClient.multipartLimit))
        XCTAssertEqual(small.name, "a.txt")
        XCTAssertEqual(recorder.requests.map { query($0)["uploadType"] }, ["multipart"])
        recorder.requests = []
        let big = try await client.upload(name: "b.bin", mimeType: "application/octet-stream",
                                          data: Data(count: DriveClient.multipartLimit + 1))
        XCTAssertEqual(big.name, "b.bin")
        XCTAssertEqual(recorder.requests.map(\.httpMethod), ["POST", "PUT"])
        XCTAssertEqual(query(recorder.requests[0])["uploadType"], "resumable")
        XCTAssertTrue(recorder.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer demo" })
    }

    func testFakeDriveListsMovesAndWalksThePath() async throws {
        let client = client(Recorder())
        let starred = try await client.listFolders(.starred).map(\.name)
        XCTAssertEqual(starred, ["Projects", "Travel"])
        let inProjects = try await client.listFolders(.children(of: "demoProjects")).map(\.name)
        XCTAssertEqual(inProjects, ["2026"])
        let top = try await client.listFolders(.children(of: "root")).map(\.name)
        XCTAssertEqual(Set(top), ["Projects", "Receipts", "Travel", "Shared notes"])
        let found = try await client.listFolders(.named("rec")).map(\.name)
        XCTAssertEqual(found, ["Receipts"])
        // A quote in the search is escaped, not a syntax error.
        let none = try await client.listFolders(.named("it's")).map(\.name)
        XCTAssertEqual(none, [])

        let file = try await client.upload(name: "x.pdf", mimeType: "application/pdf", data: Data())
        XCTAssertEqual(file.parents, [DriveDemo.rootId])
        let target = try await client.file(id: "demoProjects2026")
        let moved = try await client.move(file, to: target.id)
        XCTAssertEqual(moved.parents, ["demoProjects2026"])
        let path = try await client.path(of: target)
        XCTAssertEqual(path, ["My Drive", "Projects", "2026"])
        // The folder used last comes first in Suggested.
        let suggested = try await client.listFolders(.suggested)
        XCTAssertEqual(suggested.first?.name, "2026")
    }

    // MARK: Errors and the grant

    func testErrorsAskForThePermissionWhenTheScopeIsMissing() {
        func body(_ reason: String) -> Data {
            Data(#"{"error":{"errors":[{"reason":"\#(reason)"}]}}"#.utf8)
        }
        XCTAssertEqual(DriveError.classify(status: 403, body: body("insufficientPermissions")), .notGranted)
        XCTAssertEqual(DriveError.classify(status: 403, body: Data(
            #"{"error":{"details":[{"reason":"ACCESS_TOKEN_SCOPE_INSUFFICIENT"}]}}"#.utf8)), .notGranted)
        XCTAssertEqual(DriveError.classify(status: 401, body: Data()), .notGranted)
        XCTAssertEqual(DriveError.classify(status: 403, body: body("accessNotConfigured")), .apiNotEnabled)
        XCTAssertEqual(DriveError.classify(status: 403, body: body("storageQuotaExceeded")), .storageFull)
        XCTAssertEqual(DriveError.classify(status: 404, body: Data()), .noFileAccess)
        XCTAssertEqual(DriveError.classify(status: 500, body: Data()), .http(500, reason: nil))
    }

    func testGrantDetectionNeedsTheFullDriveScope() {
        XCTAssertTrue(DriveAuthorization.grantsDrive(
            "https://www.googleapis.com/auth/userinfo.email https://www.googleapis.com/auth/drive"))
        XCTAssertFalse(DriveAuthorization.grantsDrive("https://www.googleapis.com/auth/drive.file"))
        XCTAssertFalse(DriveAuthorization.grantsDrive("https://www.googleapis.com/auth/drive.readonly"))
        XCTAssertFalse(DriveAuthorization.grantsDrive(nil))
        XCTAssertFalse(DriveAuthorization.isGranted(accountId: "a@example.com", read: { _ in .notFound }))
        XCTAssertTrue(DriveAuthorization.isGranted(accountId: "a@example.com", read: { _ in .value("r") }))
    }

    private func steps(email: String = "a@example.com", scopes: String?,
                       saved: @escaping @Sendable (String) -> Void = { _ in }) -> DriveAuthorization.Steps {
        DriveAuthorization.Steps(
            authorize: { requested, _ in
                XCTAssertEqual(requested.first, DriveAuthorization.scope)
                return .init(refreshToken: "r", accessToken: "a", grantedScopes: scopes)
            },
            signedInEmail: { _ in email },
            saveRefreshToken: { _, account in saved(account) })
    }

    func testGrantIsKeptOnlyForTheAccountAndWithTheScope() async throws {
        try await DriveAuthorization.request(accountId: "a@example.com",
                                             steps: steps(scopes: DriveAuthorization.scope))
        do {
            try await DriveAuthorization.request(accountId: "a@example.com",
                                                 steps: steps(email: "b@example.com", scopes: DriveAuthorization.scope,
                                                              saved: { _ in XCTFail("saved for another account") }))
            XCTFail("another account")
        } catch {
            XCTAssertEqual(error as? DriveError, .wrongAccount)
        }
        do {
            try await DriveAuthorization.request(
                accountId: "a@example.com",
                steps: steps(scopes: "https://www.googleapis.com/auth/drive.file",
                             saved: { _ in XCTFail("saved without the scope") }))
            XCTFail("scope unticked")
        } catch {
            XCTAssertEqual(error as? DriveError, .notGranted)
        }
    }

    func testRevokedRefreshTokenIsForgottenAndAsksAgain() async {
        let forgotten = Recorder()
        let tokens = DriveTokenSource(accountId: "a@example.com", read: { _ in .value("r") },
                                      refresh: { _ in throw OAuthError.invalidGrant },
                                      forget: { key in forgotten.requests.append(URLRequest(url: URL(string: "x:" + key)!)) })
        do {
            _ = try await tokens.token()
            XCTFail("revoked")
        } catch {
            XCTAssertEqual(error as? DriveError, .notGranted)
        }
        XCTAssertEqual(forgotten.requests.first?.url?.absoluteString, "x:driveRefreshToken.a@example.com")
    }

    func testASecond401AsksForThePermission() async {
        let recorder = Recorder()
        var client = DriveDemo().client(accountId: "a@example.com")
        client.transport = { request in
            recorder.requests.append(request)
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
        }
        do {
            _ = try await client.listFolders(.starred)
            XCTFail("401")
        } catch {
            XCTAssertEqual(error as? DriveError, .notGranted)
        }
        XCTAssertEqual(recorder.requests.count, 2, "one retry with a fresh token")
    }

    func testMovingIntoTheCurrentFolderChangesNothing() async throws {
        let recorder = Recorder()
        let client = client(recorder)
        let file = try await client.upload(name: "x.pdf", mimeType: "application/pdf", data: Data())
        recorder.requests = []
        let same = try await client.move(file, to: DriveDemo.rootId)
        XCTAssertEqual(same.parents, [DriveDemo.rootId])
        XCTAssertTrue(recorder.requests.isEmpty)
    }

    func testWebFolderLinkCarriesTheAccount() {
        XCTAssertEqual(DriveClient.webFolderURL(id: "abc", accountId: "a+b@example.com")?.absoluteString,
                       "https://drive.google.com/drive/folders/abc?authuser=a%2Bb@example.com")
    }
}
