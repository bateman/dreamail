import XCTest

/// "Insert files using Drive" in compose (DEC-210): the picker's queries,
/// pasted addresses, thumbnails, links in the body, the access check and
/// sharing at Send.
final class DriveInsertTests: XCTestCase {
    private func query(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }) { a, _ in a }
    }

    func testPickerQueriesEscapeUserText() {
        XCTAssertEqual(DriveClient.q(.recent),
                       "trashed=false and mimeType!='application/vnd.google-apps.folder'")
        XCTAssertEqual(DriveClient.q(.sharedWithMe), "trashed=false and sharedWithMe=true")
        XCTAssertEqual(DriveClient.q(.folder("root"), type: .pdfs),
                       "trashed=false and 'root' in parents and mimeType='application/pdf'")
        XCTAssertEqual(DriveClient.q(.search(#"Bo's \ plan"#)),
                       #"trashed=false and fullText contains 'Bo\'s \\ plan'"#)
        XCTAssertEqual(query(DriveClient.listFilesRequest(.recent))["orderBy"], "recency desc")
        XCTAssertNil(query(DriveClient.listFilesRequest(.search("x")))["orderBy"])
        XCTAssertTrue(query(DriveClient.listFilesRequest(.recent))["fields"]!.contains("thumbnailLink"))
    }

    func testShareRequestNamesOnePersonWithoutGoogleEmail() throws {
        let request = DriveClient.shareRequest(fileId: "f1", email: "ada@example.com", role: .commenter)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url!.path, "/drive/v3/files/f1/permissions")
        XCTAssertEqual(query(request)["sendNotificationEmail"], "false")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: String]
        XCTAssertEqual(body, ["type": "user", "role": "commenter", "emailAddress": "ada@example.com"])
    }

    func testPastedDriveAddressesGiveTheFileId() {
        XCTAssertEqual(DriveClient.fileId(fromURL: "https://docs.google.com/document/d/abc_D-1/edit?usp=sharing"),
                       "abc_D-1")
        XCTAssertEqual(DriveClient.fileId(fromURL: "https://drive.google.com/file/d/xyz/view"), "xyz")
        XCTAssertEqual(DriveClient.fileId(fromURL: "https://drive.google.com/open?id=q1"), "q1")
        XCTAssertEqual(DriveClient.fileId(fromURL: " https://drive.google.com/drive/folders/f9 "), "f9")
        XCTAssertNil(DriveClient.fileId(fromURL: "https://evil.example.com/file/d/xyz/view"))
        XCTAssertNil(DriveClient.fileId(fromURL: "http://drive.google.com/file/d/xyz/view"))
        XCTAssertNil(DriveClient.fileId(fromURL: "https://drive.google.com/file/d/a%27b/view"))
        XCTAssertNil(DriveClient.fileId(fromURL: "Budget 2026"))
    }

    func testThumbnailTokenGoesOnlyToGoogle() {
        XCTAssertNotNil(DriveClient.thumbnailURL("https://lh3.googleusercontent.com/abc=s220"))
        XCTAssertNotNil(DriveClient.thumbnailURL("https://drive.google.com/thumbnail?id=x"))
        XCTAssertNil(DriveClient.thumbnailURL("https://googleusercontent.com.evil.example/x"))
        XCTAssertNil(DriveClient.thumbnailURL("https://evilgoogle.com/x"))
        XCTAssertNil(DriveClient.thumbnailURL("http://lh3.googleusercontent.com/x"))
        XCTAssertNil(DriveClient.thumbnailURL(nil))
        XCTAssertNil(DriveClient.thumbnailURL("https://storage.googleapis.com/bucket/x"))
        XCTAssertNil(DriveClient.thumbnailURL("https://mail.google.com/x"))
    }

    func testRedirectsKeepTheTokenOnTheSameHost() {
        let api = URL(string: "https://www.googleapis.com/drive/v3/files")
        XCTAssertTrue(DriveRedirectGuard.allows(URL(string: "https://www.googleapis.com/other"), from: api))
        XCTAssertFalse(DriveRedirectGuard.allows(URL(string: "https://evil.example.com/x"), from: api))
        XCTAssertFalse(DriveRedirectGuard.allows(URL(string: "http://www.googleapis.com/x"), from: api))
        XCTAssertFalse(DriveRedirectGuard.allows(URL(string: "https://u@www.googleapis.com/x"), from: api))
    }

    func testRecipientsWithoutAccess() {
        let recipients = ["ada@example.com", "Bo@Team.example", "cy@example.org"]
        XCTAssertEqual(DriveClient.recipientsWithoutAccess(recipients, permissions: [
            DrivePermission(type: "user", role: "owner", emailAddress: "you@example.com"),
            DrivePermission(type: "user", role: "reader", emailAddress: "ADA@example.com"),
            DrivePermission(type: "domain", role: "reader", domain: "team.example"),
        ]), ["cy@example.org"])
        XCTAssertEqual(DriveClient.recipientsWithoutAccess(recipients, permissions: [
            DrivePermission(type: "anyone", role: "reader"),
        ]), [])
    }

    func testBodyLinksAreFoundOnceEach() {
        let body = """
            See [Budget](https://docs.google.com/spreadsheets/d/s1/edit) and
            https://drive.google.com/file/d/f2/view, again https://docs.google.com/spreadsheets/d/s1/edit.
            Not https://example.com/file/d/zz/view
            """
        XCTAssertEqual(DriveClient.fileIds(inBody: body), ["s1", "f2"])
    }

    func testLinksAreInsertedAtTheCaretOnTheirOwnLines() {
        let files = [DriveFile(id: "a", name: "Plan [v2]", webViewLink: "https://drive.google.com/file/d/a/view"),
                     DriveFile(id: "b", name: "Notes", webViewLink: "https://drive.google.com/file/d/b/view")]
        let result = DriveClient.insertingLinks(files, into: "Hi there", atUTF16: 2)
        XCTAssertEqual(result.body, "Hi\n[Plan v2](https://drive.google.com/file/d/a/view)\n"
                       + "[Notes](https://drive.google.com/file/d/b/view)\n there")
        XCTAssertEqual(result.caret, ("Hi\n[Plan v2](https://drive.google.com/file/d/a/view)\n"
                                      + "[Notes](https://drive.google.com/file/d/b/view)\n" as NSString).length)
        XCTAssertEqual(DriveClient.insertingLinks([files[1]], into: "", atUTF16: 0).body,
                       "[Notes](https://drive.google.com/file/d/b/view)\n")
    }

    func testRecentGroups() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = DriveRecency.date("2026-12-11T15:00:00Z")!
        func group(_ text: String) -> String { DriveRecency.group(DriveRecency.date(text), now: now, calendar: calendar) }
        XCTAssertEqual(group("2026-12-11T01:00:00.123Z"), "Today")
        XCTAssertEqual(group("2026-12-10T23:00:00Z"), "Yesterday")
        XCTAssertEqual(group("2026-12-02T10:00:00Z"), "Earlier this month")
        XCTAssertEqual(group("2026-03-02T10:00:00Z"), "Earlier this year")
        XCTAssertEqual(group("2025-03-02T10:00:00Z"), "Older")
        XCTAssertEqual(DriveRecency.group(nil, now: now), "Older")
        let files = [DriveFile(id: "1", name: "a", modifiedTime: "2026-12-11T10:00:00Z"),
                     DriveFile(id: "2", name: "b", modifiedTime: "2026-12-11T09:00:00Z"),
                     DriveFile(id: "3", name: "c", modifiedTime: "2026-12-10T09:00:00Z")]
        XCTAssertEqual(DriveRecency.sections(files, now: now, calendar: calendar).map(\.title), ["Today", "Yesterday"])
    }

    func testGoogleTypesGoAsLinksOnly() {
        XCTAssertTrue(DriveFile(id: "d", name: "Doc", mimeType: "application/vnd.google-apps.document").isGoogleType)
        XCTAssertFalse(DriveFile(id: "p", name: "a.pdf", mimeType: "application/pdf").isGoogleType)
    }

    // MARK: The demo's Drive

    func testFakeDriveListsSharesAndDownloads() async throws {
        let client = DriveDemo().client(accountId: "you@example.com")
        let recent = try await client.listFiles(.recent).map(\.name)
        XCTAssertTrue(recent.contains("Budget 2026") && !recent.contains("Projects"))
        let shared = try await client.listFiles(.sharedWithMe).map(\.name)
        XCTAssertEqual(shared, ["Reading list"])
        let top = try await client.listFiles(.folder("root"))
        XCTAssertTrue(top.first?.isFolder == true, "folders first")
        let pdfs = try await client.listFiles(.recent, type: .pdfs).map(\.name)
        XCTAssertEqual(pdfs, ["Floor plan.pdf"])
        let found = try await client.listFiles(.search("trip")).map(\.name)
        XCTAssertEqual(found, ["Trip plan"])

        let before = try await client.permissions(fileId: "demoBudget")
        XCTAssertEqual(DriveClient.recipientsWithoutAccess(["ada@example.com"], permissions: before),
                       ["ada@example.com"])
        try await client.share(fileId: "demoBudget", email: "ada@example.com", role: .reader)
        let after = try await client.permissions(fileId: "demoBudget")
        XCTAssertEqual(DriveClient.recipientsWithoutAccess(["ada@example.com"], permissions: after), [])
        let trip = try await client.permissions(fileId: "demoTripPlan")
        XCTAssertEqual(DriveClient.recipientsWithoutAccess(["ada@example.com"], permissions: trip), [])

        let bytes = try await client.download(id: "demoFloorPlan")
        XCTAssertFalse(bytes.isEmpty)
        let file = try await client.pickerFile(id: "demoFloorPlan")
        XCTAssertEqual(file.byteCount, 48_213)
    }
}
