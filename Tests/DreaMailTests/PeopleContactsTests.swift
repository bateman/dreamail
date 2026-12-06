import GRDB
import Security
import XCTest

/// Google Contacts (DEC-145): the scopes and the separate consent, the
/// People API requests, paging and sync tokens, the cache, the purge and
/// completion's merge. A stub stands in for Google and an in-memory
/// database for the cache; no network, browser or Keychain.
@MainActor
final class PeopleContactsTests: XCTestCase {
    nonisolated static let account = "ada@example.com"

    // MARK: - Scopes and consent

    func testConsentAsksForExactlyContactsAndOtherContacts() async throws {
        XCTAssertEqual(ContactsScope.consent, ["https://www.googleapis.com/auth/contacts",
                                               "https://www.googleapis.com/auth/contacts.other.readonly"])
        XCTAssertFalse(OAuthConfig.scopes.contains { $0.contains("/auth/contacts") || $0.contains("directory") },
                       "the Gmail sign-in asks for no Contacts scope")
        let asked = Box<[String]>([])
        let steps = Self.steps(scopes: ContactsScope.consent.joined(separator: " "), asked: asked)
        let grant = try await ContactsAuthorization.request(accountId: Self.account, steps: steps)
        XCTAssertEqual(asked.value, ContactsScope.consent + [ContactsScope.identity])
        XCTAssertFalse(asked.value.contains { $0.contains("directory") })
        XCTAssertEqual(grant.sources, [.saved, .other])
    }

    func testGrantIsWhatGoogleSaysAndOnlyContactsScopes() {
        let p = "https://www.googleapis.com/auth/"
        XCTAssertEqual(ContactsGrant(grantedScopeField: "\(p)contacts \(p)userinfo.email").sources, [.saved])
        XCTAssertEqual(ContactsGrant(grantedScopeField: "\(p)contacts.readonly").sources, [.saved])
        XCTAssertEqual(ContactsGrant(grantedScopeField: "\(p)contacts.other.readonly").sources, [.other])
        XCTAssertFalse(ContactsGrant(grantedScopeField: "\(p)userinfo.email \(p)gmail.modify").isUsable)
        XCTAssertFalse(ContactsGrant(grantedScopeField: nil).isUsable)
        XCTAssertEqual(ContactsGrant(grantedScopeField: "\(p)contacts \(p)gmail.modify").scopes, ["\(p)contacts"])
    }

    func testConsentForAnotherAccountOrWithNothingUsableKeepsNoToken() async {
        let saved = Box<[String]>([])
        var steps = Self.steps(scopes: ContactsScope.consent.joined(separator: " "), saved: saved)
        steps.signedInEmail = { _ in "someone.else@example.com" }
        await assertThrows(.wrongAccount) { _ = try await ContactsAuthorization.request(accountId: Self.account, steps: steps) }
        let unticked = Self.steps(scopes: ContactsScope.identity, saved: saved)
        await assertThrows(.notGranted) { _ = try await ContactsAuthorization.request(accountId: Self.account, steps: unticked) }
        XCTAssertEqual(saved.value, [])
        let url = URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!
        let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        XCTAssertEqual(try ContactsAuthorization.email(fromUserInfo: Data(#"{"email":"ada@example.com"}"#.utf8),
                                                       response: ok), "ada@example.com")
        XCTAssertThrowsError(try ContactsAuthorization.email(fromUserInfo: Data("{}".utf8), response: ok))
        let refused = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!
        XCTAssertThrowsError(try ContactsAuthorization.email(fromUserInfo: Data(), response: refused)) {
            XCTAssertEqual($0 as? ContactsError, .notGranted)
        }
        XCTAssertEqual(ContactsAuthorization.keychainKey(accountId: Self.account), "contactsRefreshToken.\(Self.account)")
    }

    // MARK: - Requests

    func testRequestsCarryTheSourceFieldsTokensAndBearer() throws {
        let saved = PeopleClient.request(.saved, syncToken: nil, pageToken: nil, accessToken: "AT")
        XCTAssertEqual(saved.url?.path, "/v1/people/me/connections")
        XCTAssertEqual(saved.url?.host, "people.googleapis.com")
        XCTAssertEqual(saved.value(forHTTPHeaderField: "Authorization"), "Bearer AT")
        let q = Self.query(saved)
        XCTAssertEqual(q["personFields"], "names,emailAddresses,photos,memberships,metadata")
        XCTAssertEqual(q["pageSize"], "1000")
        XCTAssertEqual(q["requestSyncToken"], "true")
        XCTAssertNil(q["syncToken"])
        XCTAssertNil(q["pageToken"])

        let other = PeopleClient.request(.other, syncToken: "S+1", pageToken: "P/2", accessToken: "AT")
        XCTAssertEqual(other.url?.path, "/v1/otherContacts")
        let o = Self.query(other)
        XCTAssertEqual(o["readMask"], "names,emailAddresses,photos,metadata")
        XCTAssertNil(o["personFields"])
        XCTAssertEqual(o["syncToken"], "S+1")
        XCTAssertEqual(o["pageToken"], "P/2")
    }

    // MARK: - Paging and sync tokens

    func testFullSyncFollowsPagesAndKeepsTheLastPagesSyncToken() async throws {
        let stub = PeopleStub { request, _ in
            Self.query(request)["pageToken"] == nil
                ? (200, Self.page(.saved, [Self.person("people/c1", "a@example.com")], next: "p2"))
                : (200, Self.page(.saved, [Self.person("people/c2", "b@example.com")], sync: "S1"))
        }
        let outcome = try await PeopleClient.sync(.saved, syncToken: nil, accessToken: { "AT" }, send: stub.send)
        XCTAssertTrue(outcome.full)
        XCTAssertEqual(outcome.upserts.map(\.resourceName), ["people/c1", "people/c2"])
        XCTAssertEqual(outcome.nextSyncToken, "S1")
        let requests = await stub.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(Self.query(requests[1])["pageToken"], "p2")
    }

    func testPagingIsBounded() async {
        let stub = PeopleStub { _, n in (200, Self.page(.other, [], next: "p\(n)")) }
        await assertThrows(.badResponse) {
            _ = try await PeopleClient.sync(.other, syncToken: nil, accessToken: { "AT" }, send: stub.send)
        }
        let count = await stub.requests.count
        XCTAssertEqual(count, PeopleClient.maxPages)
    }

    func testIncrementalSyncSendsTheTokenAndExpiryFallsBackToFull() async throws {
        for expired in [(410, Data("{}".utf8)),
                        (400, Data(#"{"error":{"code":400,"status":"FAILED_PRECONDITION","details":[{"reason":"EXPIRED_SYNC_TOKEN"}]}}"#.utf8))] {
            let stub = PeopleStub { request, _ in
                Self.query(request)["syncToken"] != nil
                    ? (expired.0, expired.1)
                    : (200, Self.page(.saved, [Self.person("people/c1", "a@example.com")], sync: "S2"))
            }
            let outcome = try await PeopleClient.sync(.saved, syncToken: "OLD", accessToken: { "AT" }, send: stub.send)
            XCTAssertTrue(outcome.full)
            XCTAssertEqual(outcome.nextSyncToken, "S2")
            let requests = await stub.requests
            XCTAssertEqual(requests.map { Self.query($0)["syncToken"] }, ["OLD", nil])
        }
        let incremental = PeopleStub { _, _ in (200, Self.page(.saved, [], sync: "S3")) }
        let outcome = try await PeopleClient.sync(.saved, syncToken: "OLD", accessToken: { "AT" },
                                                  send: incremental.send)
        XCTAssertFalse(outcome.full)
        XCTAssertEqual(outcome.nextSyncToken, "S3")
    }

    func testAnyBadRequestOnAnIncrementalSyncFallsBackToOneFullSync() async throws {
        let stub = PeopleStub { request, _ in
            Self.query(request)["syncToken"] != nil
                ? (400, Data(#"{"error":{"code":400,"status":"INVALID_ARGUMENT"}}"#.utf8))
                : (200, Self.page(.other, [], sync: "S4"))
        }
        let outcome = try await PeopleClient.sync(.other, syncToken: "BAD", accessToken: { "AT" }, send: stub.send)
        XCTAssertTrue(outcome.full)
        XCTAssertEqual(outcome.nextSyncToken, "S4")
        let count = await stub.requests.count
        XCTAssertEqual(count, 2)
        let full = PeopleStub { _, _ in (400, Data()) }
        await assertThrows(.http(400, reason: nil)) {
            _ = try await PeopleClient.sync(.other, syncToken: nil, accessToken: { "AT" }, send: full.send)
        }
        let fullCount = await full.requests.count
        XCTAssertEqual(fullCount, 1, "a full sync's 400 is not retried")
    }

    func testErrorsAreClassifiedWithoutTheBody() {
        XCTAssertEqual(ContactsError.classify(status: 429, body: Data(), retryAfterHeader: "30"),
                       .rateLimited(retryAfter: 30))
        let scope = Data(#"{"error":{"errors":[{"reason":"insufficientPermissions"}]}}"#.utf8)
        XCTAssertEqual(ContactsError.classify(status: 403, body: scope, retryAfterHeader: nil), .notGranted)
        XCTAssertEqual(ContactsError.classify(status: 401, body: Data(), retryAfterHeader: nil), .unauthorized)
        XCTAssertEqual(ContactsError.classify(status: 400, body: Data("ada@example.com".utf8), retryAfterHeader: nil),
                       .http(400, reason: nil))
    }

    // MARK: - Parsing

    func testDeletionsStarsPhotosAndBadEntries() {
        func parse(_ json: String, _ source: ContactSource = .saved) -> PeopleClient.Parsed {
            PeopleClient.entry(try! JSONDecoder().decode(GPerson.self, from: Data(json.utf8)), source: source)
        }
        XCTAssertEqual(parse(#"{"resourceName":"people/c1","metadata":{"deleted":true}}"#), .remove("people/c1"))
        XCTAssertEqual(parse(#"{"resourceName":"people/c1","names":[{"displayName":"No Mail"}]}"#),
                       .remove("people/c1"))
        XCTAssertEqual(parse(#"{"resourceName":"otherContacts/c1","emailAddresses":[{"value":"a@example.com"}]}"#),
                       .skip, "another source's resource is never stored")
        XCTAssertEqual(parse(#"{"emailAddresses":[{"value":"a@example.com"}]}"#), .skip)
        let full = parse(#"""
            {"resourceName":"people/c9","names":[{"displayName":"Ada Example"}],
             "emailAddresses":[{"value":" Ada@Example.com "},{"value":"ada@example.com"},{"value":"not an address"},
                               {"value":"ada@work.example.com"}],
             "photos":[{"url":"https://example.com/default.png","default":true},{"url":"https://example.com/ada.png"}],
             "memberships":[{"contactGroupMembership":{"contactGroupResourceName":"contactGroups/starred"}}]}
            """#)
        XCTAssertEqual(full, .keep(PeopleEntry(resourceName: "people/c9", name: "Ada Example",
                                               addresses: ["ada@example.com", "ada@work.example.com"],
                                               photoURL: "https://example.com/ada.png", starred: true)))
        guard case .keep(let other) = parse(#"""
            {"resourceName":"otherContacts/c2","names":[{"displayName":"b@example.com"}],
             "emailAddresses":[{"value":"b@example.com"}],"photos":[{"url":"http://example.com/b.png"}]}
            """#, .other) else { return XCTFail("kept") }
        XCTAssertEqual(other.name, "", "an address is not a name")
        XCTAssertNil(other.photoURL, "only https photos")
    }

    // MARK: - Cache, integration and purge

    func testConnectSyncsInFullThenIncrementallyWithDeletions() async throws {
        let db = try Self.database()
        let stub = PeopleStub { request, _ in
            let incremental = Self.query(request)["syncToken"] != nil
            if request.url!.path.hasSuffix("/otherContacts") {
                return (200, Self.page(.other, incremental ? [] : [Self.person("otherContacts/o1", "olive@example.com")],
                                       sync: "O1"))
            }
            return incremental
                ? (200, Self.page(.saved, [#"{"resourceName":"people/c1","metadata":{"deleted":true}}"#,
                                           Self.person("people/c3", "new@example.com")], sync: "S2"))
                : (200, Self.page(.saved, [Self.person("people/c1", "sam@example.com", starred: true),
                                           Self.person("people/c2", "robin@example.com")], sync: "S1"))
        }
        let contacts = Self.integration(db, stub: stub)
        let connected = try await contacts.connect(accountId: Self.account)
        XCTAssertTrue(connected)
        XCTAssertEqual(contacts.status(for: Self.account), .connected)
        XCTAssertEqual(contacts.saved.map(\.email).sorted(), ["robin@example.com", "sam@example.com"])
        XCTAssertEqual(contacts.other.map(\.email), ["olive@example.com"])

        await contacts.sync(accountId: Self.account)
        XCTAssertEqual(contacts.saved.map(\.email).sorted(), ["new@example.com", "robin@example.com"])
        XCTAssertEqual(contacts.other.map(\.email), ["olive@example.com"], "no change, no loss")
        let tokens = try await db.read { try ContactAccountRecord.fetchOne($0, key: Self.account) }
        XCTAssertEqual(tokens?.savedSyncToken, "S2")
        XCTAssertEqual(tokens?.otherSyncToken, "O1")
        let syncTokens = await stub.requests.map { Self.query($0)["syncToken"] }
        XCTAssertEqual(syncTokens, [nil, nil, "S1", "O1"])
    }

    func testSyncIfDueWaitsTheMinimumInterval() async throws {
        let db = try Self.database()
        let stub = PeopleStub { request, _ in
            (200, Self.page(request.url!.path.hasSuffix("/otherContacts") ? .other : .saved, [], sync: "T"))
        }
        let clock = Box(Date(timeIntervalSince1970: 1_000_000))
        let contacts = Self.integration(db, stub: stub, now: { clock.value })
        _ = try await contacts.connect(accountId: Self.account)
        await contacts.syncIfDue(accountIds: [Self.account, "not.connected@example.com"])
        var count = await stub.requests.count
        XCTAssertEqual(count, 2, "the connect's sync only")
        clock.value += ContactsIntegration.minimumInterval
        await contacts.syncIfDue(accountIds: [Self.account])
        count = await stub.requests.count
        XCTAssertEqual(count, 4)
    }

    func testRateLimitPausesTheAccountAndRevocationAsksForConsent() async throws {
        let db = try Self.database()
        let answer = Box<(Int, Data)>((429, Data()))
        let stub = PeopleStub { _, _ in answer.value }
        let clock = Box(Date(timeIntervalSince1970: 1_000_000))
        let contacts = Self.integration(db, stub: stub, now: { clock.value })
        _ = try await contacts.connect(accountId: Self.account)
        XCTAssertEqual(contacts.pausedUntil[Self.account], clock.value.addingTimeInterval(60))
        await contacts.sync(accountId: Self.account)
        var count = await stub.requests.count
        XCTAssertEqual(count, 1, "paused: nothing sent")
        clock.value += 61
        answer.value = (403, Data(#"{"error":{"status":"PERMISSION_DENIED"}}"#.utf8))
        await contacts.sync(accountId: Self.account)
        XCTAssertEqual(contacts.status(for: Self.account), .needsConsent)
        await contacts.sync(accountId: Self.account)
        count = await stub.requests.count
        XCTAssertEqual(count, 2, "no request without consent")
    }

    func testDisconnectDuringASyncWritesNothingBack() async throws {
        let db = try Self.database()
        let stub = Self.twoContactStub()
        let contacts = Self.integration(db, stub: stub)
        _ = try await contacts.connect(accountId: Self.account)
        await stub.gate.close()
        let running = Task { await contacts.sync(accountId: Self.account) }
        await Self.waitForRequests(stub, count: 3)
        try await contacts.disconnect(accountId: Self.account)
        await stub.gate.open()
        await running.value
        let rowCount = try await Self.rows(db)
        XCTAssertEqual(rowCount, 0)
        XCTAssertEqual(contacts.saved, [])
        XCTAssertEqual(contacts.other, [])
        XCTAssertEqual(contacts.status(for: Self.account), .notConnected)
    }

    func testReconnectDuringASyncRunsItsFirstSyncAfterwards() async throws {
        let db = try Self.database()
        let stub = Self.twoContactStub()
        let contacts = Self.integration(db, stub: stub)
        _ = try await contacts.connect(accountId: Self.account)
        await stub.gate.close()
        let running = Task { await contacts.sync(accountId: Self.account) }
        await Self.waitForRequests(stub, count: 3)
        let reconnected = try await contacts.connect(accountId: Self.account)
        XCTAssertTrue(reconnected)
        var rowCount = try await Self.rows(db)
        XCTAssertEqual(rowCount, 0, "the reconnect cleared the rows; its sync waits for the running one")
        await stub.gate.open()
        await running.value
        let syncTokens = await stub.requests.map { Self.query($0)["syncToken"] }
        XCTAssertEqual(syncTokens, [nil, nil, "S", nil, nil],
                       "the old sync's answer is dropped, then the reconnect's full sync runs")
        rowCount = try await Self.rows(db)
        XCTAssertEqual(rowCount, 2)
        XCTAssertEqual(contacts.saved.map(\.email), ["sam@example.com"])
    }

    func testBackoffDoublesToAnHourAndHonoursRetryAfter() {
        XCTAssertEqual(ContactsIntegration.backoff(retryAfter: nil, failuresInARow: 1), 60)
        XCTAssertEqual(ContactsIntegration.backoff(retryAfter: nil, failuresInARow: 3), 240)
        XCTAssertEqual(ContactsIntegration.backoff(retryAfter: nil, failuresInARow: 40), 3600)
        XCTAssertEqual(ContactsIntegration.backoff(retryAfter: 900, failuresInARow: 1), 900)
    }

    func testDisconnectDeletesTokenAndRowsAndRemovalPurges() async throws {
        let db = try Self.database()
        let stub = PeopleStub { request, _ in
            request.url!.path.hasSuffix("/otherContacts")
                ? (200, Self.page(.other, [Self.person("otherContacts/o1", "olive@example.com")], sync: "O"))
                : (200, Self.page(.saved, [Self.person("people/c1", "sam@example.com")], sync: "S"))
        }
        let deleted = Box<[String]>([])
        var deps = Self.dependencies(db, stub: stub)
        deps.deleteRefreshToken = { deleted.value.append($0); return errSecSuccess }
        let contacts = ContactsIntegration(dependencies: deps)
        _ = try await contacts.connect(accountId: Self.account)
        try await contacts.disconnect(accountId: Self.account)
        XCTAssertEqual(deleted.value, [Self.account])
        XCTAssertEqual(contacts.status(for: Self.account), .notConnected)
        XCTAssertEqual(contacts.saved, [])
        var rowCount = try await Self.rows(db)
        XCTAssertEqual(rowCount, 0)

        _ = try await contacts.connect(accountId: Self.account)
        rowCount = try await Self.rows(db)
        XCTAssertEqual(rowCount, 2)
        try await db.write { try AccountLifecycle.purgeAccount($0, id: Self.account) }
        rowCount = try await Self.rows(db)
        XCTAssertEqual(rowCount, 0)
        let accounts = try await db.read { try ContactAccountRecord.fetchCount($0) }
        XCTAssertEqual(accounts, 0)
        // A sync that finished after the purge writes nothing back.
        try await db.write {
            try ContactsStore.apply($0, accountId: Self.account, source: .saved,
                                    outcome: PeopleSyncOutcome(full: true, upserts: [
                                        PeopleEntry(resourceName: "people/c1", name: "", addresses: ["a@example.com"],
                                                    photoURL: nil, starred: false)],
                                                               removed: [], nextSyncToken: "S"))
        }
        rowCount = try await Self.rows(db)
        XCTAssertEqual(rowCount, 0)
        let source = try ForkIdentityTests.repoFile("Sources/DreaMail/App/MailStore+Accounts.swift")
        XCTAssertTrue(source.contains("Keychain.delete(ContactsAuthorization.keychainKey(accountId: id))"))
    }

    func testDemoServesSavedAndOtherContacts() async throws {
        let demo = ContactsDemo.makeIntegration()
        await demo.reload()
        await demo.syncIfDue(accountIds: [DemoSeed.account])
        XCTAssertEqual(Set(demo.saved.map(\.email)), Set(ContactsDemo.saved.map { $0.email }))
        XCTAssertEqual(Set(demo.other.map(\.email)), Set(ContactsDemo.other.map { $0.email }))
        XCTAssertTrue((demo.saved + demo.other).allSatisfy { $0.email.hasSuffix("@example.com") })
    }

    // MARK: - Completion

    func testSavedFirstThenMinedThenOther() {
        let mined = [ContactMiner.Contact(name: "Pat Mined", email: "pat@example.com", weight: 9),
                     ContactMiner.Contact(name: "", email: "sam@example.com", weight: 7),
                     ContactMiner.Contact(name: "", email: "robin@example.com", weight: 2),
                     ContactMiner.Contact(name: "Quinn Mined", email: "quinn@example.com", weight: 1)]
        let saved = [PeopleContact(name: "Robin Saved", email: "robin@example.com", source: .saved, starred: false),
                     PeopleContact(name: "Sam Saved", email: "sam@example.com", source: .saved, starred: false),
                     PeopleContact(name: "Ann Starred", email: "ann@example.com", source: .saved, starred: true),
                     PeopleContact(name: "Me", email: "me@example.com", source: .saved, starred: true),
                     PeopleContact(name: "", email: "quinn@example.com", source: .saved, starred: false)]
        let other = [PeopleContact(name: "", email: "pat@example.com", source: .other, starred: false),
                     PeopleContact(name: "Olive", email: "olive@example.com", source: .other, starred: false)]
        let all = ContactSuggestions.suggestions(saved: saved, mined: mined, other: other, matching: "example",
                                                 excluding: ["me@example.com"])
        XCTAssertEqual(all.map(\.email), ["ann@example.com", "sam@example.com", "robin@example.com",
                                          "quinn@example.com", "pat@example.com", "olive@example.com"])
        XCTAssertEqual(all[1].name, "Sam Saved", "the saved name wins")
        XCTAssertEqual(all[3].name, "Quinn Mined", "a saved contact without a name takes the mined one")
        let ties = [PeopleContact(name: "", email: "a@tie.example", source: .saved, starred: false),
                    PeopleContact(name: "bob", email: "b@tie.example", source: .saved, starred: false),
                    PeopleContact(name: "Alice", email: "c@tie.example", source: .saved, starred: false),
                    PeopleContact(name: "Ann 10", email: "d@tie.example", source: .saved, starred: false),
                    PeopleContact(name: "Ann 9", email: "e@tie.example", source: .saved, starred: false)]
        XCTAssertEqual(ContactSuggestions.suggestions(saved: ties, mined: [], other: [], matching: "tie",
                                                      limit: 10).map(\.email),
                       ["c@tie.example", "e@tie.example", "d@tie.example", "b@tie.example", "a@tie.example"],
                       "by name as Finder sorts, empty names last")
        XCTAssertEqual(ContactSuggestions.suggestions(saved: saved, mined: mined, other: other,
                                                      matching: "OLI").map(\.email), ["olive@example.com"])
        XCTAssertEqual(ContactSuggestions.suggestions(saved: saved, mined: mined, other: other,
                                                      matching: "example", limit: 2).count, 2)
        XCTAssertEqual(ContactSuggestions.suggestions(saved: saved, mined: mined, other: other, matching: " "), [])
    }

    func testWithoutConsentCompletionIsTheMinedList() {
        let mined = (0..<20).map { ContactMiner.Contact(name: "N\($0)", email: "p\($0)@example.com", weight: 20 - $0) }
        for query in ["p1", "n", "example", "zz"] {
            XCTAssertEqual(ContactSuggestions.suggestions(saved: [], mined: mined, other: [], matching: query),
                           ContactMiner.suggestions(from: mined, matching: query))
        }
    }

    func testContactsStayOutOfAIAndMCP() throws {
        for folder in ["MCP"] {
            let dir = ForkIdentityTests.repoRoot.appendingPathComponent("Sources/DreaMail/\(folder)")
            for file in try FileManager.default.contentsOfDirectory(atPath: dir.path) where file.hasSuffix(".swift") {
                let text = try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
                XCTAssertFalse(text.contains("ContactsStore") || text.contains("peopleContacts")
                               || text.contains("ContactsIntegration"), file)
            }
        }
        for file in ["Sources/DreaMail/App/MailStore+AI.swift", "Sources/DreaMail/Support/AskAIController.swift"] {
            let text = try ForkIdentityTests.repoFile(file)
            XCTAssertFalse(text.contains("ContactsStore") || text.contains("peopleContacts"), file)
        }
    }

    // MARK: - Harness

    final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    /// Holds requests while closed.
    actor Gate {
        private var closed = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func close() { closed = true }
        func open() {
            closed = false
            waiters.forEach { $0.resume() }
            waiters = []
        }
        func pass() async {
            guard closed else { return }
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    actor PeopleStub {
        private(set) var requests: [URLRequest] = []
        let answer: @Sendable (URLRequest, Int) -> (Int, Data)
        let gate = Gate()
        init(_ answer: @escaping @Sendable (URLRequest, Int) -> (Int, Data)) { self.answer = answer }

        func handle(_ request: URLRequest) async -> (Data, URLResponse) {
            requests.append(request)
            let n = requests.count
            await gate.pass()
            let (status, body) = answer(request, n)
            return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }

        nonisolated var send: PeopleClient.Send { { await self.handle($0) } }
    }

    nonisolated static func twoContactStub() -> PeopleStub {
        PeopleStub { request, _ in
            request.url!.path.hasSuffix("/otherContacts")
                ? (200, page(.other, [person("otherContacts/o1", "olive@example.com")], sync: "O"))
                : (200, page(.saved, [person("people/c1", "sam@example.com")], sync: "S"))
        }
    }

    static func waitForRequests(_ stub: PeopleStub, count: Int) async {
        while await stub.requests.count < count { await Task.yield() }
    }

    nonisolated static func query(_ request: URLRequest) -> [String: String] {
        Dictionary((URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    nonisolated static func person(_ resource: String, _ email: String, starred: Bool = false) -> String {
        let star = starred
            ? #","memberships":[{"contactGroupMembership":{"contactGroupResourceName":"contactGroups/starred"}}]"#
            : ""
        return #"{"resourceName":"\#(resource)","emailAddresses":[{"value":"\#(email)"}]\#(star)}"#
    }

    nonisolated static func page(_ source: ContactSource, _ people: [String], next: String? = nil, sync: String? = nil) -> Data {
        var json = #"{"\#(source == .saved ? "connections" : "otherContacts")":[\#(people.joined(separator: ","))]"#
        if let next { json += #","nextPageToken":"\#(next)""# }
        if let sync { json += #","nextSyncToken":"\#(sync)""# }
        return Data((json + "}").utf8)
    }

    nonisolated static func steps(scopes: String, asked: Box<[String]> = Box([]),
                      saved: Box<[String]> = Box([])) -> ContactsAuthorization.Steps {
        ContactsAuthorization.Steps(
            authorize: { requested, _ in
                asked.value = requested
                return .init(refreshToken: "RT", accessToken: "AT", grantedScopes: scopes)
            },
            signedInEmail: { _ in account },
            saveRefreshToken: { _, id in saved.value.append(id) })
    }

    static func database() throws -> DatabaseQueue {
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue)
        try queue.write {
            try Account(id: account, displayName: account, historyId: nil, lastSyncAt: nil, senderName: "").insert($0)
        }
        return queue
    }

    static func dependencies(_ db: DatabaseQueue, stub: PeopleStub) -> ContactsIntegration.Dependencies {
        ContactsIntegration.Dependencies(
            database: { db },
            steps: steps(scopes: ContactsScope.consent.joined(separator: " ")),
            send: stub.send,
            readRefreshToken: { _ in .value("RT") },
            refresh: { _ in ("AT", 3600) },
            deleteRefreshToken: { _ in errSecSuccess })
    }

    static func integration(_ db: DatabaseQueue, stub: PeopleStub,
                            now: @escaping @MainActor () -> Date = { Date() }) -> ContactsIntegration {
        ContactsIntegration(dependencies: dependencies(db, stub: stub), now: now)
    }

    static func rows(_ db: DatabaseQueue) async throws -> Int {
        try await db.read { try ContactRecord.fetchCount($0) }
    }

    func assertThrows(_ expected: ContactsError, file: StaticString = #filePath, line: UInt = #line,
                      _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? ContactsError, expected, file: file, line: line)
        }
    }

    func testSuggestionsStayInTheAccountInView() {
        let saved = [PeopleContact(name: "Pia", email: "pia@example.com", source: .saved, starred: false, accountId: "p"),
                     PeopleContact(name: "Walt", email: "walt@example.com", source: .saved, starred: false, accountId: "w")]
        let other = [PeopleContact(name: "Olga", email: "olga@example.com", source: .other, starred: false, accountId: "w")]
        let personalMined = [ContactMiner.Contact(name: "Mia", email: "mia@example.com", weight: 1)]
        func emails(_ account: String?, mined: [ContactMiner.Contact]) -> Set<String> {
            Set(ContactSuggestions.suggestions(saved: saved, mined: mined, other: other, matching: "example",
                                               accountId: account).map(\.email))
        }
        XCTAssertEqual(emails("p", mined: personalMined), ["pia@example.com", "mia@example.com"])
        XCTAssertEqual(Set(ContactSuggestions.suggestions(saved: saved, mined: [], other: other, matching: "walt",
                                                          accountId: "p").map(\.email)), [],
                       "a name match must not skip the account filter")
        XCTAssertEqual(Set(ContactSuggestions.suggestions(saved: saved, mined: [], other: other, matching: "olga",
                                                          accountId: "p").map(\.email)), [])
        XCTAssertEqual(emails(nil, mined: personalMined),
                       ["pia@example.com", "walt@example.com", "olga@example.com", "mia@example.com"])
    }
}
