import GRDB
import XCTest

/// Google Contacts sync with Google's real response shapes, and its
/// failures: what Settings and the Contacts panel say when a sync stores
/// nothing. A stub stands in for Google; no network.
@MainActor
final class ContactsSyncErrorsTests: XCTestCase {
    typealias P = PeopleContactsTests
    let account = PeopleContactsTests.account

    /// A `people.connections.list` page as Google sends it (every field of
    /// `personFields=names,emailAddresses,photos,memberships,metadata`).
    nonisolated static let connectionsPage = Data(#"""
    {
      "connections": [
        {
          "resourceName": "people/c4170234729831",
          "etag": "%EgcBAj0JPjcuGgQBAgUHIgxNdGFpZ0d0bW9Kdz0=",
          "metadata": {
            "sources": [
              {"type": "CONTACT", "id": "39e0b4b40f8c2a1", "etag": "#K3eT5xKk1Lw=",
               "updateTime": "2026-11-30T09:12:44.512001Z"},
              {"type": "PROFILE", "id": "104857300112233445566", "etag": "#Zt0=",
               "profileMetadata": {"objectType": "PERSON", "userTypes": ["GOOGLE_USER"]}}
            ],
            "objectType": "PERSON"
          },
          "names": [
            {"metadata": {"primary": true, "source": {"type": "CONTACT", "id": "39e0b4b40f8c2a1"}},
             "displayName": "Sam Rivers", "familyName": "Rivers", "givenName": "Sam",
             "displayNameLastFirst": "Rivers, Sam", "unstructuredName": "Sam Rivers"}
          ],
          "photos": [
            {"metadata": {"primary": true, "source": {"type": "PROFILE", "id": "104857300112233445566"}},
             "url": "https://lh3.googleusercontent.com/a-/ALV-UjXexample=s100"},
            {"metadata": {"source": {"type": "CONTACT", "id": "39e0b4b40f8c2a1"}},
             "url": "https://lh3.googleusercontent.com/cm/default=s100", "default": true}
          ],
          "emailAddresses": [
            {"metadata": {"primary": true, "verified": true,
                          "source": {"type": "CONTACT", "id": "39e0b4b40f8c2a1"}, "sourcePrimary": true},
             "value": "Sam@Example.com", "type": "home", "formattedType": "Home"}
          ],
          "memberships": [
            {"metadata": {"source": {"type": "CONTACT", "id": "39e0b4b40f8c2a1"}},
             "contactGroupMembership": {"contactGroupId": "myContacts",
                                        "contactGroupResourceName": "contactGroups/myContacts"}},
            {"metadata": {"source": {"type": "CONTACT", "id": "39e0b4b40f8c2a1"}},
             "contactGroupMembership": {"contactGroupId": "starred",
                                        "contactGroupResourceName": "contactGroups/starred"}},
            {"metadata": {"source": {"type": "DOMAIN_PROFILE", "id": "1"}},
             "domainMembership": {"inViewerDomain": true}}
          ]
        }
      ],
      "nextSyncToken": "EOm3kZ7tMhoECAEQAg",
      "totalPeople": 1,
      "totalItems": 1
    }
    """#.utf8)

    /// An `otherContacts.list` page as Google sends it.
    nonisolated static let otherContactsPage = Data(#"""
    {
      "otherContacts": [
        {
          "resourceName": "otherContacts/c8835014451210",
          "etag": "%EgcBAj0JPjcuGgQBAgUHIgxKcVZGRHN1Y2lEWT0=",
          "metadata": {"sources": [{"type": "OTHER_CONTACT", "id": "7a9c2b1d0e3f4a5",
                                    "etag": "#P8hE=", "updateTime": "2026-12-01T18:02:11.0Z"}],
                       "objectType": "PERSON"},
          "names": [{"metadata": {"primary": true, "source": {"type": "OTHER_CONTACT", "id": "7a9c2b1d0e3f4a5"}},
                     "displayName": "Olive Tran", "givenName": "Olive", "familyName": "Tran",
                     "displayNameLastFirst": "Tran, Olive", "unstructuredName": "Olive Tran"}],
          "emailAddresses": [{"metadata": {"primary": true,
                                           "source": {"type": "OTHER_CONTACT", "id": "7a9c2b1d0e3f4a5"}},
                              "value": "olive@example.com"}],
          "photos": [{"metadata": {"primary": true, "source": {"type": "OTHER_CONTACT", "id": "7a9c2b1d0e3f4a5"}},
                      "url": "https://lh3.googleusercontent.com/cm/other=s100", "default": true}]
        }
      ],
      "nextSyncToken": "CMjr5Y7tMhoECAEQAg",
      "totalSize": 1
    }
    """#.utf8)

    nonisolated static func realisticStub() -> PeopleContactsTests.PeopleStub {
        PeopleContactsTests.PeopleStub { request, _ in
            (200, request.url!.path.hasSuffix("/otherContacts") ? otherContactsPage : connectionsPage)
        }
    }

    func testAFreshDatabaseStoresGooglesRealPages() async throws {
        let db = try P.database()
        let contacts = P.integration(db, stub: Self.realisticStub())
        _ = try await contacts.connect(accountId: account)
        XCTAssertEqual(contacts.saved.map(\.email), ["sam@example.com"])
        XCTAssertEqual(contacts.saved.first?.name, "Sam Rivers")
        XCTAssertEqual(contacts.saved.first?.starred, true)
        XCTAssertEqual(contacts.other.map(\.email), ["olive@example.com"])
        XCTAssertNil(contacts.syncErrors[account])
        XCTAssertTrue(contacts.syncing.isEmpty)
        let sections = ContactsPanelModel.sections(saved: contacts.saved, other: contacts.other,
                                                   accounts: [account], matching: "")
        XCTAssertEqual(sections.saved.count + sections.other.count, 2)
    }

    // MARK: - Failures are said, not swallowed

    /// Google's answer when the client's project has the People API off.
    nonisolated static let serviceDisabled = Data(#"""
    {"error":{"code":403,"message":"People API has not been used in project 123456 before or it is disabled.",
      "status":"PERMISSION_DENIED","details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo",
      "reason":"SERVICE_DISABLED","domain":"googleapis.com","metadata":{"service":"people.googleapis.com"}}]}}
    """#.utf8)

    /// Google's answer to a token without the scope a call needs.
    nonisolated static let scopeInsufficient = Data(#"""
    {"error":{"code":403,"message":"Request had insufficient authentication scopes.","status":"PERMISSION_DENIED",
      "details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"ACCESS_TOKEN_SCOPE_INSUFFICIENT",
      "domain":"googleapis.com"}]}}
    """#.utf8)

    func notice(_ contacts: ContactsIntegration) -> String? {
        ContactsPanelModel.emptyNotice(accounts: [account], status: { contacts.status(for: $0) },
                                       syncing: contacts.syncing, errors: contacts.syncErrors)
    }

    func testAPINotEnabledStaysConnectedButSaysSo() async throws {
        let db = try P.database()
        let stub = PeopleContactsTests.PeopleStub { _, _ in (403, Self.serviceDisabled) }
        let contacts = P.integration(db, stub: stub)
        _ = try await contacts.connect(accountId: account)
        XCTAssertEqual(contacts.status(for: account), .connected)
        let error = try XCTUnwrap(contacts.syncErrors[account])
        XCTAssertTrue(error.contains("People API is not enabled"), error)
        XCTAssertFalse(error.contains("123456"), "never the server's message")
        XCTAssertEqual(notice(contacts), error)
        let paths = await stub.requests.map { $0.url!.path }
        XCTAssertEqual(paths, ["/v1/people/me/connections", "/v1/otherContacts"], "each source tried")
    }

    func testOneSourceFailingStillStoresTheOther() async throws {
        let db = try P.database()
        let stub = PeopleContactsTests.PeopleStub { request, _ in
            request.url!.path.hasSuffix("/otherContacts") ? (200, Self.otherContactsPage) : (500, Data())
        }
        let contacts = P.integration(db, stub: stub)
        _ = try await contacts.connect(accountId: account)
        XCTAssertEqual(contacts.other.map(\.email), ["olive@example.com"])
        XCTAssertEqual(contacts.syncErrors[account], "Google Contacts error 500")
    }

    func testMissingScopeAsksToReconnectAndAllowContacts() async throws {
        let db = try P.database()
        let stub = PeopleContactsTests.PeopleStub { _, _ in (403, Self.scopeInsufficient) }
        let contacts = P.integration(db, stub: stub)
        _ = try await contacts.connect(accountId: account)
        XCTAssertEqual(contacts.status(for: account), .needsConsent)
        XCTAssertNil(contacts.syncErrors[account], "the status says it")
        XCTAssertEqual(notice(contacts), ContactsPanelModel.needsConsentNotice)
        XCTAssertTrue(ContactsPanelModel.needsConsentNotice.contains("Reconnect and allow Contacts"))
    }

    func testAnUnreadablePageIsSaidAndTheNextGoodSyncClearsIt() async throws {
        let db = try P.database()
        let broken = P.Box(true)
        let clock = P.Box(Date(timeIntervalSince1970: 1_000_000))
        let stub = PeopleContactsTests.PeopleStub { request, _ in
            if broken.value { return (200, Data(#"{"connections":{"oops":1}}"#.utf8)) }
            return (200, request.url!.path.hasSuffix("/otherContacts") ? Self.otherContactsPage : Self.connectionsPage)
        }
        let contacts = P.integration(db, stub: stub, now: { clock.value })
        _ = try await contacts.connect(accountId: account)
        XCTAssertEqual(contacts.syncErrors[account], ContactsError.badResponse.errorDescription)
        broken.value = false
        clock.value += 3600
        await contacts.sync(accountId: account)
        XCTAssertNil(contacts.syncErrors[account])
        XCTAssertNil(notice(contacts))
        XCTAssertEqual(contacts.saved.count, 1)
    }

    func testTheFirstSyncSaysSyncing() async throws {
        let db = try P.database()
        let stub = Self.realisticStub()
        await stub.gate.close()
        let contacts = P.integration(db, stub: stub)
        let connecting = Task { try await contacts.connect(accountId: account) }
        await PeopleContactsTests.waitForRequests(stub, count: 1)
        XCTAssertEqual(contacts.syncing, [account])
        XCTAssertEqual(notice(contacts), "Syncing contacts…")
        await stub.gate.open()
        _ = try await connecting.value
        XCTAssertTrue(contacts.syncing.isEmpty)
        XCTAssertNil(notice(contacts))
    }

    func testSeveralAccountsNameTheOneThatFailed() {
        let text = ContactsPanelModel.emptyNotice(
            accounts: ["a@example.com", "b@example.com"], status: { _ in .connected },
            syncing: [], errors: ["b@example.com": "Google Contacts error 500"])
        XCTAssertEqual(text, "b@example.com: Google Contacts error 500")
    }

    func testMessagesAndLogLinesCarryNoServerText() {
        XCTAssertEqual(ContactsIntegration.message(for: OAuthError.tokenExchangeFailed(#"{"secret":"x@y.z"}"#)),
                       "Google did not complete the Contacts sign-in. Try again.")
        let db = DatabaseError(resultCode: .SQLITE_CONSTRAINT, message: "x@y.z", sql: "INSERT 'x@y.z'")
        XCTAssertFalse(ContactsIntegration.message(for: db).contains("x@y.z"))
        XCTAssertEqual(DiagnosticLog.describe(ContactsError.classify(status: 403, body: Self.serviceDisabled,
                                                                      retryAfterHeader: nil)),
                       "http=403 reason=SERVICE_DISABLED")
        XCTAssertEqual(DiagnosticLog.describe(ContactsError.badResponse), "error=badResponse")
        XCTAssertFalse(DiagnosticLog.describe(db).contains("x@y.z"))
    }

    func testAGrantRowAllowingNoSourceAsksForConsent() async throws {
        let db = try P.database()
        let id = account
        try await db.write { try ContactAccountRecord(accountId: id, scopes: "").insert($0) }
        let stub = Self.realisticStub()
        let contacts = P.integration(db, stub: stub)
        await contacts.reload()
        await contacts.sync(accountId: account)
        XCTAssertEqual(contacts.status(for: account), .needsConsent)
        let count = await stub.requests.count
        XCTAssertEqual(count, 0)
    }

    func testAnAccountErrorAfterASourceErrorIsTheOneNoted() async throws {
        let db = try P.database()
        let clock = P.Box(Date(timeIntervalSince1970: 1_000_000))
        let stub = PeopleContactsTests.PeopleStub { request, _ in
            request.url!.path.hasSuffix("/otherContacts") ? (429, Data()) : (500, Data())
        }
        let contacts = P.integration(db, stub: stub, now: { clock.value })
        _ = try await contacts.connect(accountId: account)
        XCTAssertEqual(contacts.syncErrors[account], ContactsError.rateLimited(retryAfter: nil).errorDescription)
    }
}
