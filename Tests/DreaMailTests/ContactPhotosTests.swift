import GRDB
import Security
import XCTest

/// Contacts' photos (DEC-161): the profile id parsed for Chat, the match
/// by address (case, Gmail spellings, a contact's other addresses) and by
/// Chat user, the lazy fetch through the account photo's fetcher, the 24 h
/// refresh, the cap, and the cleanup on disconnect and removal. No network.
@MainActor
final class ContactPhotosTests: XCTestCase {
    typealias P = PeopleContactsTests
    nonisolated static let account = PeopleContactsTests.account
    nonisolated static let photo = "https://lh3.googleusercontent.com/a-/sam=s100"

    nonisolated static func person(_ resource: String, _ emails: [String], photo: String? = photo,
                                   profile: String? = nil) -> String {
        var json = #"{"resourceName":"\#(resource)","emailAddresses":["#
            + emails.map { #"{"value":"\#($0)"}"# }.joined(separator: ",") + "]"
        if let photo { json += #","photos":[{"url":"\#(photo)"}]"# }
        if let profile { json += #","metadata":{"sources":[{"type":"CONTACT","id":"c1"},{"type":"PROFILE","id":"\#(profile)"}]}"# }
        return json + "}"
    }

    /// Sam (saved, two addresses, Chat id 42, a photo) and Olive (other,
    /// sharing Sam's work address, another photo).
    nonisolated static func stub() -> PeopleContactsTests.PeopleStub {
        PeopleContactsTests.PeopleStub { request, _ in
            request.url!.path.hasSuffix("/otherContacts")
                ? (200, P.page(.other, [person("otherContacts/o1", ["olive@example.com", "sam@work.example.com"],
                                               photo: "https://lh3.googleusercontent.com/a-/olive")], sync: "O"))
                : (200, P.page(.saved, [person("people/c1", ["Sam.Taylor@gmail.com", "sam@work.example.com"],
                                               profile: "42"),
                                        person("people/c2", ["robin@example.com"], photo: nil)], sync: "S"))
        }
    }

    private func connected(_ db: DatabaseQueue, photos: MockPhotoTransport, clock: PhotoTestClock,
                           deleted: P.Box<[String]> = P.Box([])) async throws -> ContactsIntegration {
        var deps = P.dependencies(db, stub: Self.stub())
        deps.photoTransport = photos.transport
        deps.deleteRefreshToken = { deleted.value.append($0); return errSecSuccess }
        let contacts = ContactsIntegration(dependencies: deps, now: { clock.now })
        _ = try await contacts.connect(accountId: Self.account)
        return contacts
    }

    private func waitForImage(_ contacts: ContactsIntegration, _ count: Int) async {
        for _ in 0..<500 where contacts.photos.images.count < count || !contacts.photos.inFlight.isEmpty {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    private func photoRows(_ db: DatabaseQueue) async throws -> [ContactPhotoRecord] {
        try await db.read { try ContactPhotoRecord.order(Column("resourceName")).fetchAll($0) }
    }

    // MARK: - Matching

    func testProfileIdIsParsedOnlyFromAProfileSource() {
        func parse(_ json: String) -> PeopleEntry? {
            guard case .keep(let entry) = PeopleClient.entry(
                try! JSONDecoder().decode(GPerson.self, from: Data(json.utf8)), source: .saved) else { return nil }
            return entry
        }
        XCTAssertEqual(parse(Self.person("people/c1", ["a@example.com"], profile: "1234"))?.profileId, "1234")
        XCTAssertNil(parse(Self.person("people/c1", ["a@example.com"]))?.profileId)
        XCTAssertNil(parse(Self.person("people/c1", ["a@example.com"], profile: "12/../34"))?.profileId,
                     "only letters and digits")
    }

    func testAddressesAreNormalized() {
        XCTAssertEqual(ContactPhotos.normalized("  Ada@Example.COM "), "ada@example.com")
        XCTAssertEqual(ContactPhotos.normalized("Sam.Taylor+news@GoogleMail.com"), "samtaylor@gmail.com")
        XCTAssertEqual(ContactPhotos.normalized("s.a.m@gmail.com"), "sam@gmail.com")
        XCTAssertEqual(ContactPhotos.normalized("first.last+x@example.com"), "first.last+x@example.com",
                       "dots and tags count outside Gmail")
    }

    func testLookupByAnyAddressSpellingAndByChatUser() async throws {
        let db = try P.database()
        let transport = MockPhotoTransport(body: AccountPhotoTests.image(width: 120, height: 120))
        let clock = PhotoTestClock()
        let contacts = try await connected(db, photos: transport, clock: clock)
        let photos = contacts.photos
        XCTAssertNil(photos.photo(email: "SAMTAYLOR+x@googlemail.com"), "not fetched yet: initials")
        await waitForImage(contacts, 1)
        XCTAssertNotNil(photos.photo(email: "samtaylor@gmail.com"))
        XCTAssertNotNil(photos.photo(email: "Sam@Work.Example.com"), "another address of the same contact")
        XCTAssertTrue(photos.photo(email: "sam@work.example.com") === photos.photo(email: "sam.taylor@gmail.com"),
                      "a shared address is the saved contact's")
        XCTAssertTrue(photos.photo(chatUser: "users/42") === photos.photo(email: "sam.taylor@gmail.com"))
        XCTAssertNil(photos.photo(chatUser: "users/43"))
        XCTAssertNil(photos.photo(chatUser: "42"), "only Chat's users/{id}")
        XCTAssertNil(photos.photo(email: "robin@example.com"), "no photo: initials, nothing fetched")
        XCTAssertNil(photos.photo(email: "nobody@example.com"))
        XCTAssertEqual(transport.requests.map(\.url?.absoluteString), [Self.photo], "fetched once, when asked")
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), "no token")
        XCTAssertFalse(request.httpShouldHandleCookies)
    }

    // MARK: - Cache and refresh

    func testStoredRefreshedAfter24HoursAndKeptOnFailure() async throws {
        let db = try P.database()
        let transport = MockPhotoTransport(body: AccountPhotoTests.image(width: 120, height: 120))
        let clock = PhotoTestClock()
        let contacts = try await connected(db, photos: transport, clock: clock)
        _ = contacts.photos.photo(email: "sam@work.example.com")
        await waitForImage(contacts, 1)
        var rows = try await photoRows(db)
        XCTAssertEqual(rows.map(\.resourceName), ["people/c1"])
        XCTAssertNotNil(rows.first?.imageData)

        // A relaunch reads it from the database: no request.
        let again = ContactsIntegration(dependencies: contacts.deps, now: { clock.now })
        await again.reload()
        XCTAssertNotNil(again.photos.photo(email: "sam@work.example.com"))
        clock.advance(by: 23 * 3600)
        _ = again.photos.photo(email: "sam@work.example.com")
        await Task.yield()
        XCTAssertEqual(transport.requests.count, 1, "not due before 24 h")

        // Past 24 h a failed refresh keeps the photo.
        let failing = MockPhotoTransport(error: URLError(.notConnectedToInternet))
        var deps = contacts.deps
        deps.photoTransport = failing.transport
        let later = ContactsIntegration(dependencies: deps, now: { clock.now })
        await later.reload()
        clock.advance(by: 2 * 3600)
        XCTAssertNotNil(later.photos.photo(email: "sam@work.example.com"))
        for _ in 0..<500 where failing.requests.isEmpty || !later.photos.inFlight.isEmpty {
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertEqual(failing.requests.count, 1)
        rows = try await photoRows(db)
        XCTAssertEqual(rows.first?.lastAttemptFailed, true)
        XCTAssertNotNil(rows.first?.imageData, "the stored photo stays")
        XCTAssertNotNil(later.photos.photo(email: "sam@work.example.com"))
    }

    func testSaveNeedsTheContactsCurrentURLAndKeepsTheNewestUpToTheCap() async throws {
        let db = try P.database()
        let contacts = try await connected(db, photos: MockPhotoTransport(), clock: PhotoTestClock())
        _ = contacts
        let png = AccountPhotoTests.image(width: 8, height: 8)
        try await db.write { db in
            XCTAssertNil(try ContactPhotoStore.save(db, accountId: Self.account, resourceName: "people/c1",
                                                    url: "https://lh3.googleusercontent.com/old", image: png,
                                                    at: Date()), "a URL the contact no longer has")
            XCTAssertNil(try ContactPhotoStore.save(db, accountId: Self.account, resourceName: "people/gone",
                                                    url: Self.photo, image: png, at: Date()))
            try ContactPhotoStore.save(db, accountId: Self.account, resourceName: "people/c1", url: Self.photo,
                                       image: png, at: Date(timeIntervalSince1970: 1))
            try ContactPhotoStore.save(db, accountId: Self.account, resourceName: "otherContacts/o1",
                                       url: "https://lh3.googleusercontent.com/a-/olive", image: png,
                                       at: Date(timeIntervalSince1970: 2), maxStored: 1)
        }
        let rows = try await photoRows(db)
        XCTAssertEqual(rows.map(\.resourceName), ["otherContacts/o1"], "the oldest went past the cap")
    }

    func testFetchesAreBoundedAndQueued() async throws {
        let db = try P.database()
        let gate = P.Gate()
        await gate.close()
        let counter = PhotoCounter()
        let png = AccountPhotoTests.image(width: 8, height: 8)
        var deps = P.dependencies(db, stub: P.PeopleStub { request, _ in
            let people = (0..<10).map {
                Self.person("people/c\($0)", ["p\($0)@example.com"], photo: "https://lh3.googleusercontent.com/p\($0)")
            }
            return request.url!.path.hasSuffix("/otherContacts")
                ? (200, P.page(.other, [], sync: "O")) : (200, P.page(.saved, people, sync: "S"))
        })
        deps.photoTransport = AccountPhotoTransport { request, _ in
            counter.bump()
            await gate.pass()
            return (png, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                         headerFields: ["Content-Type": "image/png"])!)
        }
        let contacts = ContactsIntegration(dependencies: deps)
        _ = try await contacts.connect(accountId: Self.account)
        for n in 0..<10 { _ = contacts.photos.photo(email: "p\(n)@example.com") }
        for _ in 0..<500 where counter.value < ContactPhotos.maxConcurrent {
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertEqual(contacts.photos.inFlight.count, ContactPhotos.maxConcurrent)
        XCTAssertEqual(counter.value, ContactPhotos.maxConcurrent)
        XCTAssertEqual(contacts.photos.queue.count, 10 - ContactPhotos.maxConcurrent)
        await gate.open()
        await waitForImage(contacts, 10)
        XCTAssertEqual(counter.value, 10)
        XCTAssertEqual(contacts.photos.images.count, 10)
    }

    // MARK: - Cleanup

    func testDisconnectAndRemovalDeleteThePhotos() async throws {
        let db = try P.database()
        let transport = MockPhotoTransport(body: AccountPhotoTests.image(width: 120, height: 120))
        let contacts = try await connected(db, photos: transport, clock: PhotoTestClock())
        _ = contacts.photos.photo(email: "sam@work.example.com")
        await waitForImage(contacts, 1)
        var count = try await photoRows(db).count
        XCTAssertEqual(count, 1)
        try await contacts.disconnect(accountId: Self.account)
        count = try await photoRows(db).count
        XCTAssertEqual(count, 0)
        XCTAssertTrue(contacts.photos.images.isEmpty)
        XCTAssertNil(contacts.photos.photo(email: "sam@work.example.com"))

        _ = try await contacts.connect(accountId: Self.account)
        _ = contacts.photos.photo(email: "sam@work.example.com")
        await waitForImage(contacts, 1)
        try await db.write { try AccountLifecycle.purgeAccount($0, id: Self.account) }
        count = try await photoRows(db).count
        XCTAssertEqual(count, 0)
    }

    func testPhotosStayOutOfLogsAIAndMCP() throws {
        let text = try ForkIdentityTests.repoFile("Sources/DreaMail/Contacts/ContactPhotos.swift")
        for word in ["Logger", "os_log", "print(", "NSLog"] { XCTAssertFalse(text.contains(word), word) }
        let mcp = ForkIdentityTests.repoRoot.appendingPathComponent("Sources/DreaMail/MCP")
        for file in try FileManager.default.contentsOfDirectory(atPath: mcp.path) where file.hasSuffix(".swift") {
            let source = try String(contentsOf: mcp.appendingPathComponent(file), encoding: .utf8)
            XCTAssertFalse(source.contains("ContactPhoto") || source.contains(".photos.photo"), file)
        }
    }
}
