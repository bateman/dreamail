import GRDB
import Security
import XCTest

/// Google Chat, PR 1 and 3 (`docs/chat-analysis.md` §21): the build switch,
/// the separate per-account consent, the client, and the integration's
/// connect, poll and disconnect. A fake transport stands in for Google and
/// an in-memory database for the cache; no network, browser or Keychain.
/// The cache and polling rules are in `ChatSyncTests`.
final class ChatConnectTests: XCTestCase {
    static let account = "ada@gmail.com"
    /// 1 December 2026, 12:00 UTC: the harness's clock, so purges by age
    /// do not depend on the day the tests run.
    static let clock = Date(timeIntervalSince1970: 1_796_126_400)
    static let connectScopes = ChatScope.connect.joined(separator: " ")

    // MARK: - Switch

    func testOnlyAnExplicitYesTurnsChatOn() {
        XCTAssertFalse(ChatFeatures.configured(in: nil))
        XCTAssertFalse(ChatFeatures.configured(in: [ChatFeatures.infoKey: ""]))
        XCTAssertFalse(ChatFeatures.configured(in: [ChatFeatures.infoKey: "$(DREAMAIL_CHAT)"]))
        XCTAssertTrue(ChatFeatures.configured(in: [ChatFeatures.infoKey: "YES"]))
        XCTAssertFalse(ChatFeatures.isEnabled, "the test bundle is built from the tracked config")
    }

    func testTrackedConfigurationLeavesChatOffAndShippingBuildsTurnItOn() throws {
        let plistData = try Data(contentsOf: ForkIdentityTests.repoRoot
            .appendingPathComponent("Sources/DreaMail/Info.plist"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: plistData, format: nil) as? [String: Any])
        XCTAssertEqual(plist[ChatFeatures.infoKey] as? String, "$(DREAMAIL_CHAT)")

        let lines = try ForkIdentityTests.repoFile("Config/Signing.xcconfig")
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertEqual(lines.filter { !$0.hasPrefix("//") && $0.hasPrefix("DREAMAIL_CHAT") },
                       ["DREAMAIL_CHAT ="])
        let assignment = try XCTUnwrap(lines.firstIndex(of: "DREAMAIL_CHAT ="))
        let include = try XCTUnwrap(lines.firstIndex(of: "#include? \"Local.xcconfig\""))
        XCTAssertLessThan(assignment, include, "Local.xcconfig must be able to override it")
        XCTAssertFalse(try ForkIdentityTests.repoFile("project.yml").contains("DREAMAIL_CHAT"))

        let makefile = try ForkIdentityTests.repoFile("Makefile")
        XCTAssertTrue(makefile.contains("\nSHIP_CHAT = YES\n"))
        XCTAssertTrue(makefile.contains("SHIP_CHAT_FLAGS = DREAMAIL_CHAT=$(SHIP_CHAT)\n"))
        XCTAssertEqual(makefile.components(separatedBy: "$(SHIP_CALENDAR_FLAGS) $(SHIP_CHAT_FLAGS)").count - 1, 3,
                       "install and both release builds turn Chat on")
        XCTAssertTrue(makefile.contains("$(call check_chat_switch,$(RELEASE_APP))"))
        XCTAssertTrue(makefile.contains("$(call check_chat_switch,$(SHIP_APP))"))
    }

    func testDefaultSignInAsksForNoChatScope() {
        XCTAssertFalse(OAuthConfig.scopes.contains { $0.contains("/auth/chat") }, "\(OAuthConfig.scopes)")
    }

    func testGatedTransportSendsNothingWhenOff() async {
        let net = ChatStubTransport()
        let off = ChatTransport.gated(enabled: false, net.transport)
        await assertError(.switchedOff) {
            _ = try await off.data(URLRequest(url: URL(string: "https://chat.googleapis.com/v1/spaces")!))
        }
        XCTAssertEqual(net.requests.count, 0)
        let source = try? ForkIdentityTests.repoFile("Sources/DreaMail/Chat/ChatClient.swift")
        XCTAssertTrue(source?.contains("    private static let session = ChatTransport") == true)
        XCTAssertTrue(source?.contains("    static let live = gated(enabled: ChatFeatures.isEnabled, session)") == true)
    }

    func testSwitchedOffClientSendsNothingAndReadsNoToken() async {
        let net = ChatStubTransport()
        let keychain = ChatStubKeychain()
        let tokens = ChatTokenSource(accountId: Self.account, enabled: false,
                                     readRefreshToken: keychain.reader,
                                     refresh: { _ in XCTFail("no refresh"); return Self.tokenResponse() })
        let client = ChatClient(grant: ChatGrant(grantedScopeField: ChatScope.read.joined(separator: " ")),
                                tokens: tokens, transport: .gated(enabled: false, net.transport))
        await assertError(.switchedOff) { _ = try await client.spaces() }
        await assertError(.switchedOff) { _ = try await client.readState(space: "spaces/AAA") }
        await assertError(.switchedOff) { _ = try await client.messages(space: "spaces/AAA", pageSize: 50) }
        await assertError(.switchedOff) { _ = try await tokens.currentGrant() }
        XCTAssertEqual(net.requests.count, 0)
        XCTAssertEqual(keychain.reads, [])
    }

    func testSwitchedOffAuthorizationOpensNoBrowserAndStoresNothing() async {
        let steps = ChatStubSteps()
        await assertError(.switchedOff) {
            _ = try await ChatAuthorization.request(accountId: Self.account, enabled: false, steps: steps.steps)
        }
        XCTAssertEqual(steps.calls, [])
    }

    @MainActor
    func testSwitchedOffIntegrationDoesNothing() async throws {
        let h = try Harness(enabled: false)
        XCTAssertEqual(h.chat.status(for: Self.account), .off)
        h.chat.load(accountId: Self.account)
        await h.chat.refresh(accountId: Self.account)
        await h.chat.reload()
        do {
            try await h.chat.connect(accountId: Self.account)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? ChatError, .switchedOff)
        }
        XCTAssertEqual(h.steps.calls, [])
        XCTAssertEqual(h.keychain.reads, [])
        XCTAssertEqual(h.net.requests.count, 0)
    }

    // MARK: - Personal accounts only

    func testOfferedOnlyOnPersonalGmailAddresses() {
        XCTAssertTrue(ChatFeatures.isOffered(accountId: "ada@gmail.com"))
        XCTAssertTrue(ChatFeatures.isOffered(accountId: "ada@GoogleMail.com"))
        XCTAssertTrue(ChatFeatures.isOffered(accountId: "Ada@GMAIL.COM"))
        for id in ["ada@example.com", "ada@gmail.com.example.com", "ada@mail.gmail.com",
                   "gmail.com", "@gmail.com", "a@b@gmail.com", ""] {
            XCTAssertFalse(ChatFeatures.isOffered(accountId: id), id)
        }
    }

    func testNonGmailAccountIsRefusedBeforeTheBrowser() async {
        let steps = ChatStubSteps()
        steps.email = "ada@example.com"
        await assertError(.notOffered) {
            _ = try await ChatAuthorization.request(accountId: "ada@example.com", enabled: true,
                                                    steps: steps.steps)
        }
        XCTAssertEqual(steps.calls, [])
    }

    @MainActor
    func testNonGmailAccountIsNotOfferedAndNothingIsRead() async throws {
        let h = try Harness()
        let work = "ada@example.com"
        XCTAssertEqual(h.chat.status(for: work), .notOffered)
        h.chat.load(accountId: work)
        await h.chat.refresh(accountId: work)
        do {
            try await h.chat.connect(accountId: work)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? ChatError, .notOffered)
        }
        XCTAssertEqual(h.steps.calls, [])
        XCTAssertEqual(h.keychain.reads, [])
        XCTAssertEqual(h.net.requests.count, 0)
    }

    // MARK: - Consent and grant

    /// The read scopes, then sending and reactions (DEC-141), then
    /// `chat.messages` for editing and deleting the user's own (DEC-154).
    func testConsentAsksForReadSendReactionsAndIdentityOnly() async throws {
        let steps = ChatStubSteps()
        let connection = try await ChatAuthorization.request(accountId: Self.account, enabled: true,
                                                             steps: steps.steps)
        XCTAssertEqual(steps.askedScopes, [
            "https://www.googleapis.com/auth/chat.spaces.readonly",
            "https://www.googleapis.com/auth/chat.messages.readonly",
            "https://www.googleapis.com/auth/chat.memberships.readonly",
            "https://www.googleapis.com/auth/chat.users.readstate",
            "https://www.googleapis.com/auth/chat.messages.create",
            "https://www.googleapis.com/auth/chat.messages.reactions",
            "https://www.googleapis.com/auth/chat.messages",
            "https://www.googleapis.com/auth/userinfo.email",
        ])
        XCTAssertEqual(steps.calls, ["authorize:\(Self.account)", "userinfo", "save:\(Self.account)"])
        let grant = connection.grant
        XCTAssertTrue(grant.canListSpaces && grant.canReadMessages && grant.canReadMembers)
        XCTAssertTrue(grant.canReadReadState && grant.canMarkRead)
        XCTAssertTrue(grant.canSend)
        XCTAssertFalse(grant.lacksWriteScopes)
        XCTAssertEqual(connection.userName, "users/123")
    }

    /// A grant from before sending reads on, and says a new consent would
    /// add sending and reactions; unticking either does the same.
    func testWriteScopeCheck() {
        let before = ChatGrant(grantedScopeField: ChatScope.read.joined(separator: " "))
        XCTAssertTrue(before.canReadMessages)
        XCTAssertFalse(before.canSend)
        XCTAssertTrue(before.lacksWriteScopes)
        let noReactions = ChatGrant(scopes: Set(ChatScope.read + [ChatScope.messagesCreate]))
        XCTAssertTrue(noReactions.canSend)
        XCTAssertTrue(noReactions.lacksWriteScopes)
        let all = ChatGrant(scopes: Set(ChatScope.consent))
        XCTAssertTrue(all.canSend)
        XCTAssertFalse(all.lacksWriteScopes)
        // Since DEC-154 the consent also asks for `chat.messages` (edit and
        // delete your own); a grant without it asks to reconnect.
        XCTAssertTrue(ChatScope.consent.contains(ChatScope.prefix + "chat.messages"))
        let noEdit = ChatGrant(scopes: Set(ChatScope.read + [ChatScope.messagesCreate, ChatScope.messagesReactions]))
        XCTAssertTrue(noEdit.lacksWriteScopes)
    }

    func testOnlyADigitIdBecomesAChatUserName() {
        XCTAssertEqual(ChatSignedInUser(email: "a@gmail.com", id: "123").chatUserName, "users/123")
        for bad in [nil, "", "12a", "../1", "١٢٣", String(repeating: "1", count: 65)] as [String?] {
            XCTAssertNil(ChatSignedInUser(email: "a@gmail.com", id: bad).chatUserName, String(describing: bad))
        }
    }

    /// An account connected with PR 1's consent can list but not read:
    /// it must connect again (§6.2, incremental consent is not available).
    func testPR1GrantCannotReadMessages() {
        let old = ChatGrant(grantedScopeField: ChatScope.connect.joined(separator: " "))
        XCTAssertTrue(old.canListSpaces)
        XCTAssertFalse(old.canReadMessages)
        XCTAssertFalse(old.canMarkRead)
    }

    func testGrantKeepsOnlyChatScopes() {
        let grant = ChatGrant(grantedScopeField:
            "https://www.googleapis.com/auth/userinfo.email  https://www.googleapis.com/auth/gmail.modify\n"
            + "https://www.googleapis.com/auth/chat.spaces.readonly https://example.com/auth/chat.x")
        XCTAssertEqual(grant.scopes, [ChatScope.spacesReadOnly])
        XCTAssertTrue(ChatGrant(grantedScopeField: nil).scopes.isEmpty)
        XCTAssertTrue(ChatGrant(grantedScopeField: ChatScope.readState).canReadReadState)
        XCTAssertFalse(ChatGrant(grantedScopeField: ChatScope.readState).canListSpaces)
    }

    func testPartialGrantWithoutSpacesIsRefusedAndNotSaved() async {
        let steps = ChatStubSteps()
        steps.grantedScopes = ChatScope.readStateReadOnly + " " + ChatScope.identity
        await assertError(.notGranted) {
            _ = try await ChatAuthorization.request(accountId: Self.account, enabled: true, steps: steps.steps)
        }
        XCTAssertEqual(steps.savedFor, [])
    }

    func testPartialGrantWithoutMessagesIsRefusedAndNotSaved() async {
        let steps = ChatStubSteps()
        steps.grantedScopes = ChatScope.connect.joined(separator: " ")
        await assertError(.notGranted) {
            _ = try await ChatAuthorization.request(accountId: Self.account, enabled: true, steps: steps.steps)
        }
        XCTAssertEqual(steps.savedFor, [])
    }

    func testPartialGrantWithoutReadStateOrMembersIsKept() async throws {
        let steps = ChatStubSteps()
        steps.grantedScopes = ChatScope.spacesReadOnly + " " + ChatScope.messagesReadOnly
        let grant = try await ChatAuthorization.request(accountId: Self.account, enabled: true,
                                                        steps: steps.steps).grant
        XCTAssertTrue(grant.canListSpaces)
        XCTAssertFalse(grant.canReadReadState)
        XCTAssertFalse(grant.canReadMembers)
        XCTAssertFalse(grant.canMarkRead)
        XCTAssertEqual(steps.savedFor, [Self.account])
    }

    func testConsentForAnotherAccountIsRefusedAndNotSaved() async {
        let steps = ChatStubSteps()
        steps.email = "bo@gmail.com"
        await assertError(.wrongAccount) {
            _ = try await ChatAuthorization.request(accountId: Self.account, enabled: true, steps: steps.steps)
        }
        XCTAssertEqual(steps.savedFor, [])
    }

    func testSameAccountInAnotherCaseIsAccepted() async throws {
        let steps = ChatStubSteps()
        steps.email = "ADA@gmail.com"
        _ = try await ChatAuthorization.request(accountId: Self.account, enabled: true, steps: steps.steps)
        XCTAssertEqual(steps.savedFor, [Self.account])
    }

    func testUserInfoIsReadOnlyFromA200() throws {
        func response(_ status: Int) -> URLResponse {
            HTTPURLResponse(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!,
                            statusCode: status, httpVersion: nil, headerFields: nil)!
        }
        XCTAssertEqual(try ChatAuthorization.user(fromUserInfo: Data(#"{"email":"ada@gmail.com","id":"42"}"#.utf8),
                                                  response: response(200)),
                       ChatSignedInUser(email: "ada@gmail.com", id: "42"))
        XCTAssertThrowsError(try ChatAuthorization.user(fromUserInfo: Data("{}".utf8), response: response(200))) {
            XCTAssertEqual($0 as? ChatError, .badResponse)
        }
        XCTAssertThrowsError(try ChatAuthorization.user(fromUserInfo: Data(), response: response(401))) {
            XCTAssertEqual($0 as? ChatError, .notGranted)
        }
    }

    func testRefreshResponseNamesTheGrant() async throws {
        let tokens = ChatTokenSource(accountId: Self.account, enabled: true,
                                     readRefreshToken: ChatStubKeychain().reader,
                                     refresh: { _ in Self.tokenResponse(scope: ChatScope.spacesReadOnly) })
        let grant = try await tokens.currentGrant()
        XCTAssertEqual(grant.scopes, [ChatScope.spacesReadOnly])

        let none = ChatTokenSource(accountId: Self.account, enabled: true,
                                   readRefreshToken: ChatStubKeychain().reader,
                                   refresh: { _ in Self.tokenResponse(scope: ChatScope.readStateReadOnly) })
        await assertError(.notGranted) { _ = try await none.currentGrant() }
    }

    func testInvalidGrantOnRefreshMeansNotGranted() async {
        let tokens = ChatTokenSource(accountId: Self.account, enabled: true,
                                     readRefreshToken: ChatStubKeychain().reader,
                                     refresh: { _ in throw OAuthError.invalidGrant })
        await assertError(.notGranted) { _ = try await tokens.token() }
    }

    func testTokenIsReadFromTheChatKeychainItem() async throws {
        let keychain = ChatStubKeychain()
        let tokens = ChatTokenSource(accountId: Self.account, enabled: true, readRefreshToken: keychain.reader,
                                     refresh: { _ in Self.tokenResponse() })
        _ = try await tokens.token()
        XCTAssertEqual(keychain.reads, ["chatRefreshToken.ada@gmail.com"])
        XCTAssertEqual(ChatAuthorization.keychainKey(accountId: "a@gmail.com"), "chatRefreshToken.a@gmail.com")
    }

    // MARK: - Client

    func testSpacesFollowsNextPageTokenAndAsksOnlyForTheListedFields() async throws {
        let net = ChatStubTransport()
        net.respond = { request, index in
            XCTAssertEqual(request.url?.path, "/v1/spaces")
            XCTAssertEqual(ChatStubTransport.query(request, "fields"), ChatClient.spaceFields)
            XCTAssertEqual(ChatStubTransport.query(request, "pageSize"), "1000")
            if index == 0 {
                XCTAssertNil(ChatStubTransport.query(request, "pageToken"))
                return (200, #"{"spaces":[{"name":"spaces/A1"}],"nextPageToken":"n+2"}"#, [:])
            }
            XCTAssertEqual(ChatStubTransport.query(request, "pageToken"), "n+2")
            XCTAssertTrue(request.url!.absoluteString.contains("pageToken=n%2B2"))
            return (200, #"{"spaces":[{"name":"spaces/B2"}]}"#, [:])
        }
        let spaces = try await client(net).spaces()
        XCTAssertEqual(spaces.map(\.name), ["spaces/A1", "spaces/B2"])
        XCTAssertEqual(net.requests.count, 2)
        XCTAssertEqual(net.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer access-not-real")
    }

    func testReadStateURLAndBadSpaceNamesSendNothing() async throws {
        let net = ChatStubTransport()
        net.respond = { _, _ in (200, #"{"lastReadTime":"2026-12-01T10:00:00.123456Z"}"#, [:]) }
        let read = try await client(net).readState(space: "spaces/AAAA_b-1")
        XCTAssertEqual(read, "2026-12-01T10:00:00.123456Z")
        XCTAssertEqual(net.requests.first?.url?.path, "/v1/users/me/spaces/AAAA_b-1/spaceReadState")
        for bad in ["spaces/../users", "spaces/a/b", "spaces/", "users/me", "spaces/a?b", "spaces/é"] {
            await assertError(.badResponse) { _ = try await self.client(net).readState(space: bad) }
        }
        XCTAssertEqual(net.requests.count, 1)
    }

    func testCallsWithoutTheScopeSendNothing() async {
        let net = ChatStubTransport()
        let noReadState = client(net, grant: ChatScope.spacesReadOnly)
        await assertError(.notGranted) { _ = try await noReadState.readState(space: "spaces/A") }
        let noSpaces = client(net, grant: ChatScope.readStateReadOnly)
        await assertError(.notGranted) { _ = try await noSpaces.spaces() }
        // PR 1's grant: no messages, members or marking read.
        let old = client(net)
        await assertError(.notGranted) { _ = try await old.messages(space: "spaces/A", pageSize: 50) }
        await assertError(.notGranted) { _ = try await old.members(space: "spaces/A") }
        await assertError(.notGranted) { _ = try await old.markRead(space: "spaces/A", at: "2026-12-01T10:00:00Z") }
        XCTAssertEqual(net.requests.count, 0)
    }

    func testMessagesMembersAndMarkReadRequests() async throws {
        let net = ChatStubTransport()
        net.respond = { request, _ in
            switch request.url!.path {
            case "/v1/spaces/AB/messages": return (200, #"{"messages":[{"name":"spaces/AB/messages/m1"}]}"#, [:])
            case "/v1/spaces/AB/members":
                return (200, #"{"memberships":[{"member":{"name":"users/2","displayName":"Ada","type":"HUMAN"}}]}"#, [:])
            default: return (200, #"{"lastReadTime":"2026-12-01T10:00:00Z"}"#, [:])
            }
        }
        let full = client(net, grant: ChatScope.read.joined(separator: " "))
        let messages = try await full.messages(space: "spaces/AB", pageSize: 200)
        XCTAssertEqual(messages.map(\.name), ["spaces/AB/messages/m1"])
        let list = try XCTUnwrap(net.requests.last)
        XCTAssertEqual(list.httpMethod, "GET")
        XCTAssertEqual(ChatStubTransport.query(list, "pageSize"), "200")
        XCTAssertEqual(ChatStubTransport.query(list, "orderBy"), "createTime desc")
        XCTAssertEqual(ChatStubTransport.query(list, "showDeleted"), "true")

        let members = try await full.members(space: "spaces/AB")
        XCTAssertEqual(members, [GChatUser(name: "users/2", displayName: "Ada", type: "HUMAN")])

        try await full.markRead(space: "spaces/AB", at: "2026-12-01T10:00:00.001Z")
        let mark = try XCTUnwrap(net.requests.last)
        XCTAssertEqual(mark.httpMethod, "PATCH")
        XCTAssertEqual(mark.url?.path, "/v1/users/me/spaces/AB/spaceReadState")
        XCTAssertEqual(ChatStubTransport.query(mark, "updateMask"), "lastReadTime")
        let body = try XCTUnwrap(mark.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: String] })
        XCTAssertEqual(body, ["lastReadTime": "2026-12-01T10:00:00.001Z"])

        for bad in ["spaces/a/b", "users/me", "spaces/"] {
            await assertError(.badResponse) { _ = try await full.messages(space: bad, pageSize: 50) }
            await assertError(.badResponse) { _ = try await full.members(space: bad) }
            await assertError(.badResponse) { try await full.markRead(space: bad, at: "x") }
        }
        XCTAssertEqual(net.requests.count, 3)
    }

    // MARK: - Sending

    func testCreateRequestParts() throws {
        let dm = try ChatClient.createParts(space: "spaces/AB", text: "Hi *there*\nline 2", thread: nil,
                                            messageId: "client-0a1-b2")
        XCTAssertEqual(dm.path, "/spaces/AB/messages")
        XCTAssertEqual(dm.query, ["messageId": "client-0a1-b2", "requestId": "client-0a1-b2"],
                       "no reply option without a thread")
        XCTAssertEqual(try JSONSerialization.jsonObject(with: dm.body) as? [String: String],
                       ["text": "Hi *there*\nline 2"])

        let reply = try ChatClient.createParts(space: "spaces/AB", text: "ok", thread: "spaces/AB/threads/T_1-x",
                                               messageId: "client-1")
        XCTAssertEqual(reply.query, ["messageId": "client-1", "requestId": "client-1",
                                     "messageReplyOption": "REPLY_MESSAGE_FALLBACK_TO_NEW_THREAD"])
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: reply.body) as? [String: Any])
        XCTAssertEqual(body["text"] as? String, "ok")
        XCTAssertEqual(body["thread"] as? [String: String], ["name": "spaces/AB/threads/T_1-x"])

        for (space, thread, id) in [("spaces/a/../b", nil, "client-1"), ("users/me", nil, "client-1"),
                                    ("spaces/AB", "spaces/CD/threads/T", "client-1"),
                                    ("spaces/AB", "spaces/AB/threads/../x", "client-1"),
                                    ("spaces/AB", "spaces/AB/threads/", "client-1"),
                                    ("spaces/AB", nil, "custom-1"), ("spaces/AB", nil, "client-ABC"),
                                    ("spaces/AB", nil, "client-" + String(repeating: "a", count: 57))]
            as [(String, String?, String)] {
            XCTAssertThrowsError(try ChatClient.createParts(space: space, text: "x", thread: thread, messageId: id),
                                 "\(space) \(thread ?? "-") \(id)")
        }
        XCTAssertNoThrow(try ChatClient.createParts(space: "spaces/AB", text: "x", thread: nil,
                                                    messageId: "client-" + String(repeating: "a", count: 56)))
    }

    func testCreateIsAPostWithTheTokenAndNeedsTheScope() async throws {
        let net = ChatStubTransport()
        net.respond = { _, _ in
            (200, #"{"name":"spaces/AB/messages/client-1","createTime":"2026-12-01T10:00:00Z","text":"hi"}"#, [:])
        }
        let sent = try await client(net, grant: ChatScope.consent.joined(separator: " "))
            .create(space: "spaces/AB", text: "hi", thread: nil, messageId: "client-1")
        XCTAssertEqual(sent.name, "spaces/AB/messages/client-1")
        let request = try XCTUnwrap(net.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.host, "chat.googleapis.com")
        XCTAssertEqual(request.url?.path, "/v1/spaces/AB/messages")
        XCTAssertEqual(ChatStubTransport.query(request, "messageId"), "client-1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access-not-real")

        let readOnly = client(net, grant: ChatScope.read.joined(separator: " "))
        await assertError(.notGranted) {
            _ = try await readOnly.create(space: "spaces/AB", text: "hi", thread: nil, messageId: "client-2")
        }
        XCTAssertEqual(net.requests.count, 1, "nothing sent without chat.messages.create")
    }

    /// Connected before sending: reading goes on, Send is off, and the
    /// panel and Settings ask to reconnect.
    @MainActor
    func testGrantWithoutSendingKeepsReadingAndAsksToReconnect() async throws {
        let h = try Harness()
        h.grantedScope = ChatScope.read.joined(separator: " ")
        try h.connectedAccount()
        XCTAssertFalse(h.chat.needsSendScope(Self.account), "no grant known before the first refresh")
        XCTAssertFalse(h.chat.canSend(Self.account))
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(h.chat.status(for: Self.account), .connected)
        XCTAssertTrue(h.chat.needsWriteScopes(Self.account))
        XCTAssertTrue(h.chat.needsSendScope(Self.account))
        XCTAssertFalse(h.chat.canSend(Self.account))
        XCTAssertEqual(h.net.requests.first?.url?.path, "/v1/spaces", "still reads")
        await assertError(.notGranted) {
            _ = try await h.chat.send(.init(accountId: Self.account, space: "spaces/OLD"), text: "hi",
                                      thread: nil, messageId: "client-1")
        }
        XCTAssertFalse(h.net.requests.contains { $0.httpMethod == "POST" })
        XCTAssertEqual(h.chat.status(for: Self.account), .connected, "a grant without sending is not a lost one")

        let full = try Harness()
        full.grantedScope = ChatScope.consent.joined(separator: " ")
        try full.connectedAccount()
        await full.chat.refresh(accountId: Self.account)
        XCTAssertFalse(full.chat.needsWriteScopes(Self.account))
        XCTAssertTrue(full.chat.canSend(Self.account))

        // Reactions unticked: Settings offers to reconnect, the panel does not.
        let noReactions = try Harness()
        noReactions.grantedScope = (ChatScope.read + [ChatScope.messagesCreate]).joined(separator: " ")
        try noReactions.connectedAccount()
        await noReactions.chat.refresh(accountId: Self.account)
        XCTAssertTrue(noReactions.chat.needsWriteScopes(Self.account))
        XCTAssertFalse(noReactions.chat.needsSendScope(Self.account))
        XCTAssertTrue(noReactions.chat.canSend(Self.account))
    }

    /// Sent: Google's copy goes into the cache at once. A 429: the send
    /// fails, the account backs off, and nothing is sent while it does.
    @MainActor
    func testSendSavesGoogleCopyAndA429BacksOff() async throws {
        let h = try Harness()
        h.grantedScope = ChatScope.consent.joined(separator: " ")
        try h.connectedAccount()
        try h.seedSpace()
        let key = ChatSpaceItem.Key(accountId: Self.account, space: "spaces/OLD")
        h.net.respond = { _, _ in
            (200, #"{"name":"spaces/OLD/messages/client-1","sender":{"name":"users/1"},"createTime":"2026-12-01T12:00:00Z","text":"hi","thread":{"name":"spaces/OLD/threads/t1"}}"#, [:])
        }
        let name = try await h.chat.send(key, text: "hi", thread: nil, messageId: "client-1")
        XCTAssertEqual(name, "spaces/OLD/messages/client-1")
        let saved = try await h.db.read { try ChatMessageRecord.fetchOne($0, key: ["accountId": Self.account, "name": name]) }
        XCTAssertEqual(saved?.text, "hi")
        XCTAssertEqual(saved?.threadName, "spaces/OLD/threads/t1")

        h.net.respond = { _, _ in (429, "{}", ["Retry-After": "30"]) }
        await assertError(.rateLimited(retryAfter: 30)) {
            _ = try await h.chat.send(key, text: "again", thread: nil, messageId: "client-2")
        }
        XCTAssertTrue(h.chat.isPaused(Self.account))
        let count = h.net.requests.count
        await assertError(.rateLimited(retryAfter: nil)) {
            _ = try await h.chat.send(key, text: "again", thread: nil, messageId: "client-2")
        }
        XCTAssertEqual(h.net.requests.count, count, "nothing sent while backing off")
    }

    // MARK: - Reactions

    func testReactionRequests() async throws {
        let net = ChatStubTransport()
        net.respond = { request, _ in
            switch request.httpMethod {
            case "POST": return (200, #"{"name":"spaces/AB/messages/m.1/reactions/r1","emoji":{"unicode":"👍"}}"#, [:])
            case "DELETE": return (200, "{}", [:])
            default: return (200, #"{"reactions":[{"name":"spaces/AB/messages/m.1/reactions/r1","user":{"name":"users/1"},"emoji":{"unicode":"👍"}}],"nextPageToken":"n"}"#, [:])
            }
        }
        let chat = client(net, grant: ChatScope.consent.joined(separator: " "))
        let added = try await chat.addReaction(message: "spaces/AB/messages/m.1", emoji: "👍")
        XCTAssertEqual(added.name, "spaces/AB/messages/m.1/reactions/r1")
        let filter = try ChatClient.reactionFilter(emoji: "👍", user: "users/1")
        XCTAssertEqual(filter, #"emoji.unicode = "👍" AND user.name = "users/1""#)
        let page = try await chat.reactions(message: "spaces/AB/messages/m.1", filter: filter)
        XCTAssertEqual(page.reactions.count, 1)
        XCTAssertTrue(page.more)
        try await chat.deleteReaction("spaces/AB/messages/m.1/reactions/r1")

        let create = net.requests[0], list = net.requests[1], delete = net.requests[2]
        XCTAssertEqual(create.httpMethod, "POST")
        XCTAssertEqual(create.url?.path, "/v1/spaces/AB/messages/m.1/reactions")
        XCTAssertEqual(try JSONSerialization.jsonObject(with: try XCTUnwrap(create.httpBody)) as? [String: [String: String]],
                       ["emoji": ["unicode": "👍"]])
        XCTAssertEqual(list.httpMethod, "GET")
        XCTAssertEqual(list.url?.path, "/v1/spaces/AB/messages/m.1/reactions")
        XCTAssertEqual(ChatStubTransport.query(list, "filter"), filter)
        XCTAssertEqual(ChatStubTransport.query(list, "pageSize"), "200")
        XCTAssertEqual(delete.httpMethod, "DELETE")
        XCTAssertEqual(delete.url?.path, "/v1/spaces/AB/messages/m.1/reactions/r1")
        XCTAssertEqual(delete.value(forHTTPHeaderField: "Authorization"), "Bearer access-not-real")

        // Names that are not Google's never reach a path; nor a quote a filter.
        for bad in ["spaces/AB/messages/..", "spaces/AB/messages/a/b", "spaces/../messages/x", "users/1"] {
            XCTAssertThrowsError(try ChatClient.reactionsPath(message: bad), bad)
        }
        for bad in ["spaces/AB/messages/m/reactions/..", "spaces/AB/messages/m/reactions"] {
            await assertError(.badResponse) { try await chat.deleteReaction(bad) }
        }
        for bad in ["\"", "a", "👍\" OR user.name = \"users/2", "👍👍", "", "\\"] {
            XCTAssertThrowsError(try ChatClient.reactionFilter(emoji: bad, user: "users/1"), bad)
            XCTAssertThrowsError(try ChatClient.reactionBody(emoji: bad), bad)
        }
        XCTAssertThrowsError(try ChatClient.reactionFilter(emoji: "👍", user: "users/1\" OR x"))
        XCTAssertEqual(net.requests.count, 3)

        // Writing needs chat.messages.reactions; listing, either scope.
        let readOnly = client(net, grant: ChatScope.read.joined(separator: " "))
        await assertError(.notGranted) { _ = try await readOnly.addReaction(message: "spaces/AB/messages/m", emoji: "👍") }
        await assertError(.notGranted) { try await readOnly.deleteReaction("spaces/AB/messages/m/reactions/r") }
        _ = try await readOnly.reactions(message: "spaces/AB/messages/m")
        XCTAssertEqual(net.requests.count, 4)
    }

    func testReactionSummariesAreDecodedAndCached() throws {
        let json = #"{"name":"spaces/OLD/messages/2","createTime":"2026-12-01T10:00:00Z","text":"hi","emojiReactionSummaries":[{"emoji":{"unicode":"👍"},"reactionCount":3},{"emoji":{"customEmoji":{"uid":"x"}},"reactionCount":1},{"emoji":{"unicode":"🎉"},"reactionCount":0}]}"#
        let message = try JSONDecoder().decode(GChatMessage.self, from: Data(json.utf8))
        XCTAssertEqual(ChatReactions.summaries(message), [ChatReaction(emoji: "👍", count: 3)],
                       "custom emoji and empty counts left out")
        let record = try XCTUnwrap(ChatStore.record(message, accountId: Self.account, space: "spaces/OLD", userName: nil))
        XCTAssertEqual(record.reactions, [ChatReaction(emoji: "👍", count: 3)])

        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue)
        try queue.write { db in
            try Account(id: Self.account, displayName: "Ada", historyId: nil, lastSyncAt: nil, senderName: "Ada").insert(db)
            try ChatStore.connect(db, accountId: Self.account, userName: "users/1")
            try ChatStore.saveSpaces(db, accountId: Self.account, spaces: [
                GChatSpace(name: "spaces/OLD", spaceType: "SPACE", singleUserBotDm: nil,
                           lastActiveTime: "2026-12-01T09:00:00Z", displayName: "Old"),
            ])
            try record.insert(db)
        }
        let items = try queue.read { try ChatStore.messages($0, accountId: Self.account, space: "spaces/OLD") }
        XCTAssertEqual(items.first?.reactions, [ChatReaction(emoji: "👍", count: 3, mine: false)])
    }

    /// Removing: the user's reaction found by the filter, then deleted. A
    /// grant without the reactions scope sends nothing and is no lost grant.
    @MainActor
    func testReactRemovesTheUsersOwnAndNeedsTheScope() async throws {
        let h = try Harness()
        h.grantedScope = ChatScope.consent.joined(separator: " ")
        try h.connectedAccount(userName: "users/1")
        try h.seedSpace()
        let key = ChatSpaceItem.Key(accountId: Self.account, space: "spaces/OLD")
        h.net.respond = { request, _ in
            request.httpMethod == "GET"
                ? (200, #"{"reactions":[{"name":"spaces/OLD/messages/1/reactions/r9","user":{"name":"users/1"},"emoji":{"unicode":"👍"}},{"name":"spaces/OLD/messages/1/reactions/r2","user":{"name":"users/2"},"emoji":{"unicode":"👍"}},{"name":"spaces/OLD/messages/1/reactions/r3","user":{"name":"users/1"},"emoji":{"unicode":"🎉"}},{"name":"spaces/OLD/messages/9/reactions/r4","user":{"name":"users/1"},"emoji":{"unicode":"👍"}}]}"#, [:])
                : (200, "{}", [:])
        }
        try await h.chat.react(key, message: "spaces/OLD/messages/1", emoji: "👍", add: false)
        XCTAssertEqual(h.net.requests.map { $0.httpMethod ?? "" }, ["GET", "DELETE"],
                       "another user's, another emoji's and another message's reaction stay, whatever the list says")
        XCTAssertEqual(ChatStubTransport.query(h.net.requests[0], "filter"),
                       #"emoji.unicode = "👍" AND user.name = "users/1""#)
        XCTAssertEqual(h.net.requests[1].url?.path, "/v1/spaces/OLD/messages/1/reactions/r9")

        await assertError(.badResponse) {
            try await h.chat.react(key, message: "spaces/OTHER/messages/1", emoji: "👍", add: true)
        }

        let old = try Harness()
        old.grantedScope = (ChatScope.read + [ChatScope.messagesCreate]).joined(separator: " ")
        try old.connectedAccount()
        await assertError(.notGranted) {
            try await old.chat.react(key, message: "spaces/OLD/messages/1", emoji: "👍", add: true)
        }
        XCTAssertFalse(old.net.requests.contains { $0.url?.path.contains("/reactions") == true })
        XCTAssertEqual(old.chat.status(for: Self.account), .connected, "reading goes on")
    }

    /// Who reacted: named from the cache, the user's own marked.
    @MainActor
    func testReactionsListNamesWhoReacted() async throws {
        let h = try Harness()
        h.grantedScope = ChatScope.read.joined(separator: " ")
        try h.connectedAccount(userName: "users/1")
        try h.seedSpace()
        h.net.respond = { _, _ in
            (200, #"{"reactions":[{"user":{"name":"users/2"},"emoji":{"unicode":"👍"}},{"user":{"name":"users/1"},"emoji":{"unicode":"👍"}},{"user":{"name":"users/7"},"emoji":{"unicode":"🎉"}}]}"#, [:])
        }
        let found = try await h.chat.reactions(.init(accountId: Self.account, space: "spaces/OLD"),
                                               message: "spaces/OLD/messages/1",
                                               summary: [ChatReaction(emoji: "👍", count: 2)])
        XCTAssertEqual(found.reactions, [ChatReaction(emoji: "👍", count: 2, mine: true),
                                         ChatReaction(emoji: "🎉", count: 1)])
        XCTAssertEqual(found.names["👍"], ["You", "Bo"], "Bo from the cached message")
        XCTAssertEqual(found.names["🎉"], [], "unknown: counted, not named")
    }

    /// A read of who reacted that started before the user's click and ends
    /// after it never undoes the click on screen.
    @MainActor
    func testAReadOfWhoReactedNeverUndoesAChangeMadeMeanwhile() async throws {
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: ChatShell.usageKey) }
        let h = try Harness()
        h.grantedScope = ChatScope.consent.joined(separator: " ")
        try h.connectedAccount(userName: "users/1")
        try h.seedSpace()
        h.chat.noteGrant(ChatGrant(scopes: Set(ChatScope.consent)), accountId: Self.account)
        await h.chat.reload()
        let id = Self.account + "|spaces/OLD"
        let message = ChatMessageItem(id: "spaces/OLD/messages/1", senderName: "Bo", isOwn: false,
                                      created: Self.clock, text: "cached",
                                      reactions: [ChatReaction(emoji: "👍", count: 1)])
        h.chat.messages[id] = [message]
        h.net.onRequest = { request in
            if request.httpMethod == "GET" { try? await Task.sleep(nanoseconds: 400_000_000) }
        }
        h.net.respond = { request, _ in
            request.httpMethod == "GET"
                ? (200, #"{"reactions":[{"user":{"name":"users/2"},"emoji":{"unicode":"👍"}}]}"#, [:])
                : (200, #"{"name":"spaces/OLD/messages/1/reactions/r1","emoji":{"unicode":"👍"}}"#, [:])
        }
        let shell = ChatShell(demo: false, integration: h.chat)
        let loading = Task { await shell.loadReactions(of: message, in: id) }
        try await Task.sleep(nanoseconds: 100_000_000)
        await shell.toggleReaction("👍", on: message, in: id)
        await loading.value
        XCTAssertTrue(h.net.requests.contains { $0.httpMethod == "GET" }, "the read ran")
        XCTAssertTrue(h.net.requests.contains { $0.httpMethod == "POST" }, "the click was sent")
        XCTAssertEqual(shell.reactions(of: message), [ChatReaction(emoji: "👍", count: 2, mine: true)])
    }

    /// Disconnecting or removing an account clears what the panel keeps of
    /// it in memory: drafts, unsent messages, reply threads, notices, and
    /// who reacted.
    @MainActor
    func testForgettingAnAccountClearsThePanelsMemoryOfIt() async throws {
        let h = try Harness()
        try h.connectedAccount()
        let shell = ChatShell(demo: false, integration: h.chat)
        let id = Self.account + "|spaces/OLD", other = "other@example.com|spaces/X"
        shell.drafts = [id: "a", other: "b"]
        shell.outbox[id] = [ChatMessageItem(id: "client-1", senderName: "You", isOwn: true, created: Self.clock,
                                            text: "x", state: .failed)]
        shell.replyThread[id] = "spaces/OLD/threads/t"
        shell.reactionNotice[id] = "Couldn't add the reaction. Try again."
        shell.reactionDetails["spaces/OLD/messages/1"] = .init(base: [], reactions: [], names: ["👍": ["Bo"]],
                                                              at: Self.clock)
        await h.chat.forget(accountId: Self.account)
        XCTAssertEqual(shell.drafts, [other: "b"], "another account's stays")
        XCTAssertTrue(shell.outbox.isEmpty)
        XCTAssertTrue(shell.replyThread.isEmpty)
        XCTAssertTrue(shell.reactionNotice.isEmpty)
        XCTAssertTrue(shell.reactionDetails.isEmpty, "no reactor names left in memory")
    }

    func test401RefreshesOnceThenMeansNotGranted() async {
        let net = ChatStubTransport()
        net.respond = { _, _ in (401, "{}", [:]) }
        let refreshes = Counter()
        let tokens = ChatTokenSource(accountId: Self.account, enabled: true,
                                     readRefreshToken: ChatStubKeychain().reader,
                                     refresh: { _ in refreshes.bump(); return Self.tokenResponse() })
        let client = ChatClient(grant: ChatGrant(grantedScopeField: Self.connectScopes), tokens: tokens,
                                transport: net.transport)
        await assertError(.notGranted) { _ = try await client.spaces() }
        XCTAssertEqual(net.requests.count, 2)
        XCTAssertEqual(refreshes.value, 2)
    }

    func test401ThenSuccessRetriesWithAFreshToken() async throws {
        let net = ChatStubTransport()
        net.respond = { _, index in index == 0 ? (401, "{}", [:]) : (200, #"{"spaces":[]}"#, [:]) }
        let spaces = try await client(net).spaces()
        XCTAssertEqual(spaces, [])
        XCTAssertEqual(net.requests.count, 2)
    }

    func testErrorClassification() {
        func body(_ reason: String, status: String = "PERMISSION_DENIED") -> Data {
            Data(#"{"error":{"code":403,"status":"\#(status)","details":[{"reason":"\#(reason)"}]}}"#.utf8)
        }
        XCTAssertEqual(ChatError.classify(status: 429, body: Data(), retryAfterHeader: "12"),
                       .rateLimited(retryAfter: 12))
        XCTAssertEqual(ChatError.classify(status: 429, body: Data(), retryAfterHeader: nil),
                       .rateLimited(retryAfter: nil))
        XCTAssertEqual(ChatError.classify(status: 403, body: body("rateLimitExceeded"), retryAfterHeader: "5"),
                       .rateLimited(retryAfter: 5))
        XCTAssertEqual(ChatError.classify(status: 403, body: body("ACCESS_TOKEN_SCOPE_INSUFFICIENT"),
                                          retryAfterHeader: nil), .notGranted)
        let disabled = ChatError.classify(status: 403, body: body("SERVICE_DISABLED"), retryAfterHeader: nil)
        XCTAssertEqual(disabled, .http(403, reason: "SERVICE_DISABLED"))
        XCTAssertEqual(disabled.errorDescription, "Google Chat API is not enabled for this app's Google Cloud project.")
        XCTAssertFalse(disabled.isRefusal, "the owner can turn the API on and count again")
        let refused = ChatError.classify(status: 403, body: Data(#"{"error":{"status":"PERMISSION_DENIED","message":"ada@gmail.com"}}"#.utf8),
                                         retryAfterHeader: nil)
        XCTAssertEqual(refused, .http(403, reason: "PERMISSION_DENIED"))
        XCTAssertTrue(refused.isRefusal)
        XCTAssertFalse(refused.errorDescription!.contains("@"), "no body text in the message")
        XCTAssertEqual(ChatError.classify(status: 500, body: Data("oops".utf8), retryAfterHeader: nil),
                       .http(500, reason: nil))
    }

    func test429And403ReachTheCaller() async {
        let net = ChatStubTransport()
        net.respond = { _, _ in (429, #"{"error":{"status":"RESOURCE_EXHAUSTED"}}"#, ["Retry-After": "30"]) }
        await assertError(.rateLimited(retryAfter: 30)) { _ = try await self.client(net).spaces() }
        net.respond = { _, _ in (403, #"{"error":{"status":"PERMISSION_DENIED"}}"#, [:]) }
        await assertError(.http(403, reason: "PERMISSION_DENIED")) { _ = try await self.client(net).spaces() }
    }

    // MARK: - Times

    func testParseTime() {
        XCTAssertEqual(ChatClient.parseTime("1970-01-01T00:00:00Z")?.timeIntervalSince1970, 0)
        XCTAssertEqual(ChatClient.parseTime("2026-12-01T10:00:00.5Z")?.timeIntervalSince1970 ?? 0,
                       ChatClient.parseTime("2026-12-01T10:00:00Z")!.timeIntervalSince1970 + 0.5, accuracy: 0.001)
        XCTAssertNotNil(ChatClient.parseTime("2026-12-01T10:00:00.123456789+01:00"))
        XCTAssertNil(ChatClient.parseTime("yesterday"))
    }

    // MARK: - Integration

    /// Disconnect or removal during a poll: no more requests, nothing
    /// written back, the account stays forgotten.
    @MainActor
    func testForgetDuringAPollStopsItsRequestsAndWritesNothing() async throws {
        let h = try Harness()
        let spaces = (0..<20).map {
            #"{"name":"spaces/S\#($0)","spaceType":"SPACE","lastActiveTime":"2026-12-01T10:00:00Z"}"#
        }
        h.net.respond = { request, _ in
            request.url!.path == "/v1/spaces"
                ? (200, #"{"spaces":[\#(spaces.joined(separator: ","))]}"#, [:])
                : (200, "{}", [:])
        }
        h.net.onRequest = { [h] request in
            if request.url!.path.hasSuffix("/spaceReadState") { await h.chat.forget(accountId: Self.account) }
        }
        try h.connectedAccount()
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(h.net.requests.count, 2, "the listing and one read state")
        XCTAssertEqual(h.chat.status(for: Self.account), .notConnected)
        XCTAssertEqual(try h.count("googleChatAccount"), 0)
        XCTAssertEqual(try h.count("googleChatSpace"), 0)
        XCTAssertTrue(h.chat.spaces.isEmpty)
    }

    @MainActor
    func testRetryAfterIsCapped() async throws {
        let clock = Date(timeIntervalSince1970: 1_000_000)
        let h = try Harness(now: { clock })
        h.net.respond = { _, _ in (429, "{}", ["Retry-After": "100000"]) }
        try h.connectedAccount()
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(h.chat.pausedUntil[Self.account], clock.addingTimeInterval(ChatPolling.maxRetryAfter))
    }

    @MainActor
    func testConnectPollsAndShowsTheSummary() async throws {
        let h = try Harness()
        h.net.respond = { request, _ in
            switch request.url!.path {
            case "/v1/spaces":
                return (200, #"{"spaces":[{"name":"spaces/A","spaceType":"SPACE","displayName":"Garden","lastActiveTime":"2026-12-01T10:00:00Z"}]}"#, [:])
            case "/v1/spaces/A/messages":
                return (200, #"{"messages":[{"name":"spaces/A/messages/1","sender":{"name":"users/2"},"createTime":"2026-12-01T10:00:00Z","text":"hello"}]}"#, [:])
            default:
                return (200, "{}", [:])
            }
        }
        XCTAssertEqual(h.chat.status(for: Self.account), .notConnected)
        let done = try await h.chat.connect(accountId: Self.account)
        XCTAssertTrue(done)
        XCTAssertEqual(h.chat.status(for: Self.account), .connected)
        XCTAssertEqual(h.chat.summary(accountId: Self.account), "1 conversation, 1 unread")
        XCTAssertEqual(h.steps.savedFor, [Self.account])
        let row = try await h.db.read { try ChatStore.account($0, accountId: Self.account) }
        XCTAssertEqual(row?.userName, "users/123")
        XCTAssertNotNil(row?.polledAt)
    }

    /// DEC-019: an account removed while its consent is open in the browser
    /// keeps no Chat token and is not read.
    @MainActor
    func testAccountRemovedDuringConsentKeepsNoToken() async throws {
        let h = try Harness()
        h.steps.onAuthorize = { [h] in await h.chat.forget(accountId: Self.account) }
        let done = try await h.chat.connect(accountId: Self.account)
        XCTAssertFalse(done)
        XCTAssertEqual(h.deleted.accounts, [Self.account], "the token just saved is deleted")
        XCTAssertEqual(h.chat.status(for: Self.account), .notConnected)
        XCTAssertEqual(h.net.requests.count, 0)
        XCTAssertEqual(try h.count("googleChatAccount"), 0)
    }

    @MainActor
    func testLoadReadsTheKeychainItem() throws {
        let h = try Harness()
        h.keychain.value = .notFound
        h.chat.load(accountId: Self.account)
        XCTAssertEqual(h.chat.status(for: Self.account), .notConnected)
        h.keychain.value = .value("refresh-not-real")
        h.chat.load(accountId: Self.account)
        XCTAssertEqual(h.chat.status(for: Self.account), .connected)
        XCTAssertEqual(h.keychain.reads, ["chatRefreshToken.ada@gmail.com", "chatRefreshToken.ada@gmail.com"])
    }

    /// Revoked or expired (7-day Testing): reconnect; the cache stays,
    /// read-only, and its 7 days start (DEC-119).
    @MainActor
    func testRefusedGrantNeedsConsentAndKeepsTheCache() async throws {
        let h = try Harness()
        try h.connectedAccount()
        try h.seedSpace()
        h.refreshError = OAuthError.invalidGrant
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(h.chat.status(for: Self.account), .needsConsent)
        XCTAssertEqual(try h.count("googleChatSpace"), 1)
        let row = try await h.db.read { try ChatStore.account($0, accountId: Self.account) }
        XCTAssertEqual(row?.lostAt, h.chat.now())
    }

    /// Connected with PR 1's consent (or before the cache existed): the
    /// account asks for a new consent and nothing is read.
    @MainActor
    func testPR1ConnectionNeedsUpgrade() async throws {
        let h = try Harness()
        h.grantedScope = ChatScope.connect.joined(separator: " ")
        try h.connectedAccount()
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(h.chat.status(for: Self.account), .needsUpgrade)
        XCTAssertEqual(h.net.requests.count, 0)

        let noRow = try Harness()
        noRow.chat.load(accountId: Self.account)
        await noRow.chat.refresh(accountId: Self.account)
        XCTAssertEqual(noRow.chat.status(for: Self.account), .needsUpgrade, "a token from before the cache")
        XCTAssertEqual(noRow.net.requests.count, 0)
    }

    /// Google refused the account or the app: the cache goes at once and
    /// nothing is retried (DEC-119).
    @MainActor
    func test403MarksTheAccountUnavailableWipesTheCacheAndStops() async throws {
        let h = try Harness()
        try h.connectedAccount()
        try h.seedSpace()
        h.net.respond = { _, _ in (403, #"{"error":{"status":"PERMISSION_DENIED"}}"#, [:]) }
        var forgot: [String] = [], dropped: [String] = []
        h.chat.onForget = { forgot.append($0) }
        h.chat.onRefusal = { dropped.append($0) }
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(h.chat.status(for: Self.account), .unavailable("PERMISSION_DENIED"))
        XCTAssertEqual(try h.count("googleChatSpace"), 0)
        XCTAssertEqual(dropped, [Self.account], "the panel drops the account's files")
        XCTAssertEqual(forgot, [], "but keeps its drafts and unsent messages")
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(h.net.requests.count, 1, "no retry after Google refused the account")
    }

    @MainActor
    func test429PausesTheAccount() async throws {
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let h = try Harness(now: { clock })
        h.net.respond = { _, _ in (429, "{}", ["Retry-After": "30"]) }
        try h.connectedAccount()
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(h.chat.pausedUntil[Self.account], clock.addingTimeInterval(30))
        XCTAssertEqual(h.chat.failures[Self.account], ChatIntegration.busyMessage)
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(h.net.requests.count, 1, "paused")
        clock = clock.addingTimeInterval(31)
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(h.net.requests.count, 2)
    }

    @MainActor
    func testDisconnectDeletesTheTokenTheCacheAndForgets() async throws {
        let h = try Harness()
        try h.connectedAccount()
        try h.seedSpace()
        await h.chat.reload()
        XCTAssertEqual(h.chat.spaces.count, 1)
        try await h.chat.disconnect(accountId: Self.account)
        XCTAssertEqual(h.deleted.accounts, [Self.account])
        h.keychain.value = .notFound
        XCTAssertEqual(h.chat.status(for: Self.account), .notConnected)
        XCTAssertTrue(h.chat.spaces.isEmpty)
        for table in ["googleChatAccount", "googleChatSpace", "googleChatMember", "googleChatMessage"] {
            XCTAssertEqual(try h.count(table), 0, table)
        }
    }

    @MainActor
    func testDisconnectFailsWhenTheKeychainDoes() async throws {
        let h = try Harness()
        h.deleted.status = errSecInteractionNotAllowed
        h.chat.load(accountId: Self.account)
        do {
            try await h.chat.disconnect(accountId: Self.account)
            XCTFail("expected a Keychain error")
        } catch {
            XCTAssertEqual(error as? ChatError, .keychainUnavailable(errSecInteractionNotAllowed))
        }
        XCTAssertEqual(h.chat.status(for: Self.account), .connected)
    }

    func testAccountRemovalDeletesTheChatToken() throws {
        let source = try ForkIdentityTests.repoFile("Sources/DreaMail/App/MailStore+Accounts.swift")
        let body = try XCTUnwrap(source.range(of: "private static func removeOutsideDatabase(accountId id: String)"))
        let rest = source[body.upperBound...]
        let end = try XCTUnwrap(rest.range(of: "\n    }\n"))
        XCTAssertTrue(rest[..<end.lowerBound].contains("Keychain.delete(ChatAuthorization.keychainKey(accountId: id))"))
    }

    /// DEC-121: Chat code logs nothing, and only Settings, the account
    /// removal, the panel's own views and hooks (rail, menu, window) and its
    /// own folder refer to it (not AI, MCP or search).
    func testChatCodeLogsNothingAndStaysOutOfAIMCPAndSearch() throws {
        let sources = ForkIdentityTests.repoRoot.appendingPathComponent("Sources/DreaMail")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        let allowed: Set<String> = ["App/MailStore+ChatAccess.swift", "App/MailStore+Accounts.swift",
                                    "App/MailStore.swift", "Store/Database.swift",
                                    "Support/AccountLifecycle.swift",
                                    "UI/ChatAccountSettings.swift", "UI/SettingsView.swift",
                                    "UI/ChatPanelView.swift", "UI/AccountRail.swift",
                                    "UI/ContentView.swift", "App/DreaMailApp.swift",
                                    "Support/AppShortcuts.swift"]
        let names = ["ChatIntegration", "ChatClient", "ChatAuthorization", "ChatTokenSource",
                     "ChatTransport", "ChatFeatures", "chat.googleapis.com", "ChatStore", "googleChat",
                     "ChatMessageRecord", "ChatSpaceRecord"]
        for url in files {
            let rel = String(url.path.dropFirst(sources.path.count + 1))
            let text = try String(contentsOf: url, encoding: .utf8)
            if rel.hasPrefix("Chat/") || rel == "UI/ChatAccountSettings.swift" || rel == "UI/ChatPanelView.swift"
                || rel == "App/MailStore+ChatAccess.swift" {
                for forbidden in ["NSLog", "os_log", "Logger(", "print(", "DiagnosticLog", "PerfMetrics", "debugPrint"] {
                    XCTAssertFalse(text.contains(forbidden), "\(forbidden) in \(rel)")
                }
                continue
            }
            for name in names where text.contains(name) {
                XCTAssertTrue(allowed.contains(rel), "\(rel) uses \(name)")
            }
        }
    }

    // MARK: - Helpers

    static func tokenResponse(scope: String? = ChatScope.read.joined(separator: " ")) -> TokenResponse {
        TokenResponse(access_token: "access-not-real", expires_in: 3600, refresh_token: nil, scope: scope)
    }

    private func client(_ net: ChatStubTransport, grant: String = connectScopes) -> ChatClient {
        let tokens = ChatTokenSource(accountId: Self.account, enabled: true,
                                     readRefreshToken: ChatStubKeychain().reader,
                                     refresh: { _ in Self.tokenResponse() })
        return ChatClient(grant: ChatGrant(grantedScopeField: grant), tokens: tokens, transport: net.transport)
    }

    private func assertError(_ expected: ChatError, file: StaticString = #filePath, line: UInt = #line,
                             _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? ChatError, expected, file: file, line: line)
        }
    }

    /// The integration over a fake transport, Keychain and sign-in, and an
    /// in-memory database with the schema and `account`'s row.
    @MainActor
    final class Harness {
        let net = ChatStubTransport()
        let keychain = ChatStubKeychain()
        let steps = ChatStubSteps()
        let deleted = DeletedChatTokens()
        let db: DatabaseQueue
        nonisolated(unsafe) var refreshError: Error?
        /// What each token refresh says the grant is.
        nonisolated(unsafe) var grantedScope = ChatScope.read.joined(separator: " ")
        var chat: ChatIntegration!

        init(enabled: Bool = true, now: @escaping @MainActor () -> Date = { ChatConnectTests.clock }) throws {
            let queue = try DatabaseQueue()
            try AppDatabase.migrator.migrate(queue)
            try queue.write { db in
                try Account(id: ChatConnectTests.account, displayName: "Ada", historyId: nil, lastSyncAt: nil,
                            senderName: "Ada").insert(db)
            }
            db = queue
            let deps = ChatIntegration.Dependencies(
                enabled: enabled,
                database: { queue },
                steps: steps.steps,
                transport: .gated(enabled: enabled, net.transport),
                readRefreshToken: keychain.reader,
                refresh: { [unowned self] _ in
                    if let error = self.refreshError { throw error }
                    return ChatConnectTests.tokenResponse(scope: self.grantedScope)
                },
                deleteRefreshToken: { [deleted] in deleted.add($0) })
            chat = ChatIntegration(dependencies: deps, now: now)
        }

        /// Connected as after a PR 3 consent: the cache's row and the token.
        func connectedAccount(userName: String? = "users/1") throws {
            try db.write { try ChatStore.connect($0, accountId: ChatConnectTests.account, userName: userName) }
            chat.load(accountId: ChatConnectTests.account)
        }

        /// One cached space with one message.
        func seedSpace() throws {
            try db.write { db in
                try ChatStore.saveSpaces(db, accountId: ChatConnectTests.account, spaces: [
                    GChatSpace(name: "spaces/OLD", spaceType: "SPACE", singleUserBotDm: nil,
                               lastActiveTime: "2026-12-01T09:00:00Z", displayName: "Old"),
                ])
                try ChatMessageRecord(accountId: ChatConnectTests.account, spaceName: "spaces/OLD",
                                      name: "spaces/OLD/messages/1", senderName: "users/2",
                                      senderDisplayName: "Bo", created: ChatConnectTests.clock, updated: nil, text: "cached",
                                      placeholder: nil, threadReply: false, mentionsMe: false).insert(db)
            }
        }

        func count(_ table: String) throws -> Int {
            try db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)") ?? -1 }
        }
    }
}

// MARK: - Test doubles

/// Stands in for the network under `ChatClient` and records every request.
final class ChatStubTransport: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private var responder: @Sendable (URLRequest, Int) -> (Int, String, [String: String]) = { _, _ in
        (200, #"{"spaces":[]}"#, [:])
    }

    var respond: @Sendable (URLRequest, Int) -> (Int, String, [String: String]) {
        get { lock.lock(); defer { lock.unlock() }; return responder }
        set { lock.lock(); responder = newValue; lock.unlock() }
    }

    var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    /// Runs before each request is answered (set before the first one).
    var onRequest: (@Sendable (URLRequest) async -> Void)?

    private func record(_ request: URLRequest) -> Int {
        lock.lock(); defer { lock.unlock() }
        recorded.append(request)
        return recorded.count - 1
    }

    var transport: ChatTransport {
        ChatTransport { [self] request in
            await onRequest?(request)
            let index = record(request)
            let (status, body, headers) = respond(request, index)
            let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                           httpVersion: nil, headerFields: headers)!
            return (Data(body.utf8), response)
        }
    }

    static func query(_ request: URLRequest, _ name: String) -> String? {
        URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == name }?.value
    }
}

/// A Keychain stand-in that records which keys were read.
final class ChatStubKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var readKeys: [String] = []
    private var stored: KeychainReadResult = .value("refresh-not-real")

    var value: KeychainReadResult {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }

    var reads: [String] {
        lock.lock(); defer { lock.unlock() }
        return readKeys
    }

    var reader: ChatTokenSource.ReadRefreshToken {
        { [self] key in
            lock.lock(); defer { lock.unlock() }
            readKeys.append(key)
            return stored
        }
    }
}

/// The Chat sign-in steps, recorded.
final class ChatStubSteps: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    var email = ChatConnectTests.account
    var grantedScopes: String? = ChatScope.consent.joined(separator: " ") + " " + ChatScope.identity
    /// Runs while the browser consent is "open".
    var onAuthorize: (@Sendable () async -> Void)?
    private(set) var askedScopes: [String] = []
    private(set) var savedFor: [String] = []

    var calls: [String] {
        lock.lock(); defer { lock.unlock() }
        return log
    }

    private func note(_ s: String, asked: [String]? = nil, saved: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        log.append(s)
        if let asked { askedScopes = asked }
        if let saved { savedFor.append(saved) }
    }

    var steps: ChatAuthorization.Steps {
        ChatAuthorization.Steps(
            authorize: { [self] scopes, hint in
                note("authorize:\(hint)", asked: scopes)
                await onAuthorize?()
                return .init(refreshToken: "refresh-not-real", accessToken: "access-not-real",
                             grantedScopes: grantedScopes)
            },
            signedInUser: { [self] _ in
                note("userinfo")
                return ChatSignedInUser(email: email, id: "123")
            },
            saveRefreshToken: { [self] _, account in
                note("save:\(account)", saved: account)
            })
    }
}

final class DeletedChatTokens: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [String] = []
    var status: OSStatus = errSecSuccess
    var accounts: [String] {
        lock.lock(); defer { lock.unlock() }
        return ids
    }
    func add(_ id: String) -> OSStatus {
        lock.lock(); defer { lock.unlock() }
        ids.append(id)
        return status
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func bump() { lock.lock(); count += 1; lock.unlock() }
}
