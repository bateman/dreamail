import XCTest
import Security

/// Google Chat, PR 1 (`docs/chat-analysis.md` §21): the build switch, the
/// separate per-account consent, the client's spaces and read state, and
/// the counts Settings shows. A fake transport stands in for Google; no
/// network, browser or Keychain.
final class ChatConnectTests: XCTestCase {
    static let account = "ada@gmail.com"
    static let connectScopes = ChatScope.connect.joined(separator: " ")

    // MARK: - Switch

    func testOnlyAnExplicitYesTurnsChatOn() {
        XCTAssertFalse(ChatFeatures.configured(in: nil))
        XCTAssertFalse(ChatFeatures.configured(in: [ChatFeatures.infoKey: ""]))
        XCTAssertFalse(ChatFeatures.configured(in: [ChatFeatures.infoKey: "$(DREAMAIL_CHAT)"]))
        XCTAssertTrue(ChatFeatures.configured(in: [ChatFeatures.infoKey: "YES"]))
        XCTAssertFalse(ChatFeatures.isEnabled, "the test bundle is built from the tracked config")
    }

    func testTrackedConfigurationShipsWithChatOff() throws {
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
        XCTAssertTrue(makefile.contains("SHIP_CHAT_FLAGS = DREAMAIL_CHAT=$(TRACKED_CHAT)\n"))
        XCTAssertEqual(makefile.components(separatedBy: "$(SHIP_CALENDAR_FLAGS) $(SHIP_CHAT_FLAGS)").count - 1, 3,
                       "install and both release builds take the tracked Chat value")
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
        let client = ChatClient(grant: ChatGrant(grantedScopeField: Self.connectScopes), tokens: tokens,
                                transport: .gated(enabled: false, net.transport))
        await assertError(.switchedOff) { _ = try await client.spaces() }
        await assertError(.switchedOff) { _ = try await client.readState(space: "spaces/AAA") }
        await assertError(.switchedOff) { _ = try await client.counts() }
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
    func testSwitchedOffIntegrationDoesNothing() async {
        let h = Harness(enabled: false)
        XCTAssertEqual(h.chat.status(for: Self.account), .off)
        h.chat.load(accountId: Self.account)
        await h.chat.count(accountId: Self.account)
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
    func testNonGmailAccountIsNotOfferedAndNothingIsRead() async {
        let h = Harness()
        let work = "ada@example.com"
        XCTAssertEqual(h.chat.status(for: work), .notOffered)
        h.chat.load(accountId: work)
        await h.chat.count(accountId: work)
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

    func testConsentAsksForTheConnectScopesAndIdentityOnly() async throws {
        let steps = ChatStubSteps()
        let grant = try await ChatAuthorization.request(accountId: Self.account, enabled: true, steps: steps.steps)
        XCTAssertEqual(steps.askedScopes, [
            "https://www.googleapis.com/auth/chat.spaces.readonly",
            "https://www.googleapis.com/auth/chat.users.readstate.readonly",
            "https://www.googleapis.com/auth/userinfo.email",
        ])
        XCTAssertEqual(steps.calls, ["authorize:\(Self.account)", "userinfo", "save:\(Self.account)"])
        XCTAssertTrue(grant.canListSpaces)
        XCTAssertTrue(grant.canReadReadState)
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

    func testPartialGrantWithoutReadStateIsKept() async throws {
        let steps = ChatStubSteps()
        steps.grantedScopes = ChatScope.spacesReadOnly
        let grant = try await ChatAuthorization.request(accountId: Self.account, enabled: true, steps: steps.steps)
        XCTAssertTrue(grant.canListSpaces)
        XCTAssertFalse(grant.canReadReadState)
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
        XCTAssertEqual(try ChatAuthorization.email(fromUserInfo: Data(#"{"email":"ada@gmail.com"}"#.utf8),
                                                   response: response(200)), "ada@gmail.com")
        XCTAssertThrowsError(try ChatAuthorization.email(fromUserInfo: Data("{}".utf8), response: response(200))) {
            XCTAssertEqual($0 as? ChatError, .badResponse)
        }
        XCTAssertThrowsError(try ChatAuthorization.email(fromUserInfo: Data(), response: response(401))) {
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

    func testSpacesFollowsNextPageTokenAndAsksForNoNames() async throws {
        let net = ChatStubTransport()
        net.respond = { request, index in
            XCTAssertEqual(request.url?.path, "/v1/spaces")
            XCTAssertEqual(ChatStubTransport.query(request, "fields"), ChatClient.spaceFields)
            XCTAssertFalse(ChatClient.spaceFields.contains("displayName"))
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
        XCTAssertEqual(net.requests.count, 0)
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

    // MARK: - Counts

    func testUnreadRule() {
        XCTAssertTrue(ChatCounts.isUnread(lastActive: "2026-12-01T10:00:01Z", lastRead: "2026-12-01T10:00:00Z"))
        XCTAssertFalse(ChatCounts.isUnread(lastActive: "2026-12-01T10:00:00Z", lastRead: "2026-12-01T10:00:00Z"))
        XCTAssertFalse(ChatCounts.isUnread(lastActive: "2026-12-01T10:00:00Z", lastRead: "2026-12-01T11:00:00Z"))
        XCTAssertTrue(ChatCounts.isUnread(lastActive: "2026-12-01T10:00:00Z", lastRead: nil))
        XCTAssertFalse(ChatCounts.isUnread(lastActive: "1970-01-01T00:00:00Z", lastRead: nil), "never used")
        XCTAssertFalse(ChatCounts.isUnread(lastActive: nil, lastRead: nil))
        XCTAssertTrue(ChatCounts.isUnread(lastActive: "2026-12-01T10:00:00.000200001Z",
                                          lastRead: "2026-12-01T10:00:00.000100Z") == false,
                      "below a millisecond is the same time")
        XCTAssertTrue(ChatCounts.isUnread(lastActive: "2026-12-01T10:00:00.002Z",
                                          lastRead: "2026-12-01T10:00:00.001999999Z"))
    }

    func testParseTime() {
        XCTAssertEqual(ChatClient.parseTime("1970-01-01T00:00:00Z")?.timeIntervalSince1970, 0)
        XCTAssertEqual(ChatClient.parseTime("2026-12-01T10:00:00.5Z")?.timeIntervalSince1970 ?? 0,
                       ChatClient.parseTime("2026-12-01T10:00:00Z")!.timeIntervalSince1970 + 0.5, accuracy: 0.001)
        XCTAssertNotNil(ChatClient.parseTime("2026-12-01T10:00:00.123456789+01:00"))
        XCTAssertNil(ChatClient.parseTime("yesterday"))
    }

    func testCountsSkipAppDMsAndReadOnlyActiveSpaces() async throws {
        let net = ChatStubTransport()
        net.respond = { request, _ in
            if request.url!.path == "/v1/spaces" {
                return (200, """
                    {"spaces":[
                      {"name":"spaces/DM1","spaceType":"DIRECT_MESSAGE","lastActiveTime":"2026-12-01T10:00:00Z"},
                      {"name":"spaces/DM2","spaceType":"DIRECT_MESSAGE","lastActiveTime":"1970-01-01T00:00:00Z"},
                      {"name":"spaces/BOT","spaceType":"DIRECT_MESSAGE","singleUserBotDm":true,"lastActiveTime":"2026-12-01T10:00:00Z"},
                      {"name":"spaces/S1","spaceType":"SPACE","lastActiveTime":"2026-12-01T10:00:00Z"},
                      {"name":"spaces/G1","spaceType":"GROUP_CHAT","lastActiveTime":"2026-12-01T10:00:00Z"},
                      {"name":"spaces/GONE","spaceType":"SPACE","lastActiveTime":"2026-12-01T10:00:00Z"}
                    ]}
                    """, [:])
            }
            switch request.url!.path {
            case "/v1/users/me/spaces/DM1/spaceReadState": return (200, #"{"lastReadTime":"2026-12-01T09:00:00Z"}"#, [:])
            case "/v1/users/me/spaces/S1/spaceReadState": return (200, #"{"lastReadTime":"2026-12-01T11:00:00Z"}"#, [:])
            case "/v1/users/me/spaces/G1/spaceReadState": return (200, "{}", [:])
            default: return (404, #"{"error":{"status":"NOT_FOUND"}}"#, [:])
            }
        }
        let counts = try await client(net).counts()
        XCTAssertEqual(counts, ChatCounts(conversations: 5, unread: 2))
        let asked = Set(net.requests.map { $0.url!.path })
        XCTAssertFalse(asked.contains("/v1/users/me/spaces/BOT/spaceReadState"))
        XCTAssertFalse(asked.contains("/v1/users/me/spaces/DM2/spaceReadState"))
        XCTAssertEqual(net.requests.count, 5)
    }

    func testCountsWithoutReadStateScopeCountOnlyConversations() async throws {
        let net = ChatStubTransport()
        net.respond = { _, _ in
            (200, #"{"spaces":[{"name":"spaces/A","lastActiveTime":"2026-12-01T10:00:00Z"}]}"#, [:])
        }
        let counts = try await client(net, grant: ChatScope.spacesReadOnly).counts()
        XCTAssertEqual(counts, ChatCounts(conversations: 1, unread: nil))
        XCTAssertEqual(net.requests.count, 1)
    }

    /// The stub waits without blocking a thread, so the bound in `counts`
    /// is what keeps the peak at 4, not the size of the thread pool.
    func testReadStateRequestsAreBounded() async throws {
        let spaces = (0..<20).map { #"{"name":"spaces/S\#($0)","lastActiveTime":"2026-12-01T10:00:00Z"}"# }
        let gate = InFlight()
        let transport = ChatTransport { request in
            var body = "{}"
            if request.url!.path == "/v1/spaces" {
                body = #"{"spaces":[\#(spaces.joined(separator: ","))]}"#
            } else {
                gate.enter()
                try await Task.sleep(nanoseconds: 10_000_000)
                gate.leave()
            }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200,
                                                     httpVersion: nil, headerFields: nil)!)
        }
        let tokens = ChatTokenSource(accountId: Self.account, enabled: true,
                                     readRefreshToken: ChatStubKeychain().reader,
                                     refresh: { _ in Self.tokenResponse() })
        let client = ChatClient(grant: ChatGrant(grantedScopeField: Self.connectScopes), tokens: tokens,
                                transport: transport)
        let counts = try await client.counts()
        XCTAssertEqual(counts, ChatCounts(conversations: 20, unread: 20))
        XCTAssertEqual(gate.peak, ChatClient.maxReadStateInFlight)
    }

    func testCountsReadOnlyTheMostRecentSpaces() async throws {
        let net = ChatStubTransport()
        // 250 active spaces; S0 is the oldest, S249 the newest.
        let spaces = (0..<250).map { i in
            #"{"name":"spaces/S\#(i)","lastActiveTime":"\#(String(format: "2026-11-%02dT%02d:%02d:00Z", 1 + i / 24, i % 24, 0))"}"#
        }
        net.respond = { request, _ in
            request.url!.path == "/v1/spaces"
                ? (200, #"{"spaces":[\#(spaces.joined(separator: ","))]}"#, [:])
                : (200, "{}", [:])
        }
        let counts = try await client(net).counts()
        XCTAssertEqual(counts, ChatCounts(conversations: 250, unread: 200, unreadIsPartial: true))
        let asked = Set(net.requests.map(\.url!.path))
        XCTAssertEqual(net.requests.count, 1 + ChatClient.maxReadStates)
        XCTAssertTrue(asked.contains("/v1/users/me/spaces/S249/spaceReadState"))
        XCTAssertFalse(asked.contains("/v1/users/me/spaces/S0/spaceReadState"))
    }

    // MARK: - Integration

    /// Disconnect or removal during a count: no more read-state requests,
    /// nothing written back, the account stays forgotten.
    @MainActor
    func testForgetDuringACountStopsItsRequests() async {
        let h = Harness()
        let spaces = (0..<20).map { #"{"name":"spaces/S\#($0)","lastActiveTime":"2026-12-01T10:00:00Z"}"# }
        h.net.respond = { request, _ in
            request.url!.path == "/v1/spaces"
                ? (200, #"{"spaces":[\#(spaces.joined(separator: ","))]}"#, [:])
                : (200, "{}", [:])
        }
        h.net.onRequest = { [h] request in
            if request.url!.path.hasSuffix("/spaceReadState") { await h.chat.forget(accountId: Self.account) }
        }
        h.chat.load(accountId: Self.account)
        await h.chat.count(accountId: Self.account)
        XCTAssertLessThanOrEqual(h.net.requests.count, 1 + ChatClient.maxReadStateInFlight)
        XCTAssertEqual(h.chat.status(for: Self.account), .notConnected)
        XCTAssertNil(h.chat.counts[Self.account])
    }

    @MainActor
    func testRetryAfterIsCapped() async {
        let clock = Date(timeIntervalSince1970: 1_000_000)
        let h = Harness(now: { clock })
        h.net.respond = { _, _ in (429, "{}", ["Retry-After": "100000"]) }
        h.chat.load(accountId: Self.account)
        await h.chat.count(accountId: Self.account)
        XCTAssertEqual(h.chat.pausedUntil[Self.account], clock.addingTimeInterval(ChatIntegration.maxPause))
    }

    @MainActor
    func testConnectCountsAndShowsOnlyNumbers() async throws {
        let h = Harness()
        h.net.respond = { request, _ in
            request.url!.path == "/v1/spaces"
                ? (200, #"{"spaces":[{"name":"spaces/A","lastActiveTime":"2026-12-01T10:00:00Z"}]}"#, [:])
                : (200, "{}", [:])
        }
        XCTAssertEqual(h.chat.status(for: Self.account), .notConnected)
        let done = try await h.chat.connect(accountId: Self.account)
        XCTAssertTrue(done)
        XCTAssertEqual(h.chat.status(for: Self.account), .connected)
        XCTAssertEqual(h.chat.counts[Self.account], .counted(ChatCounts(conversations: 1, unread: 1)))
        XCTAssertEqual(h.steps.savedFor, [Self.account])
    }

    /// DEC-019: an account removed while its consent is open in the browser
    /// keeps no Chat token and is not counted.
    @MainActor
    func testAccountRemovedDuringConsentKeepsNoToken() async throws {
        let h = Harness()
        h.steps.onAuthorize = { [h] in await h.chat.forget(accountId: Self.account) }
        let done = try await h.chat.connect(accountId: Self.account)
        XCTAssertFalse(done)
        XCTAssertEqual(h.deleted.accounts, [Self.account], "the token just saved is deleted")
        XCTAssertEqual(h.chat.status(for: Self.account), .notConnected)
        XCTAssertEqual(h.net.requests.count, 0)
    }

    @MainActor
    func testLoadReadsTheKeychainItem() {
        let h = Harness()
        h.keychain.value = .notFound
        h.chat.load(accountId: Self.account)
        XCTAssertEqual(h.chat.status(for: Self.account), .notConnected)
        h.keychain.value = .value("refresh-not-real")
        h.chat.load(accountId: Self.account)
        XCTAssertEqual(h.chat.status(for: Self.account), .connected)
        XCTAssertEqual(h.keychain.reads, ["chatRefreshToken.ada@gmail.com", "chatRefreshToken.ada@gmail.com"])
    }

    @MainActor
    func testRefusedGrantNeedsConsent() async {
        let h = Harness()
        h.refreshError = OAuthError.invalidGrant
        h.chat.load(accountId: Self.account)
        await h.chat.count(accountId: Self.account)
        XCTAssertEqual(h.chat.status(for: Self.account), .needsConsent)
        XCTAssertNil(h.chat.counts[Self.account])
    }

    @MainActor
    func test403MarksTheAccountUnavailableWithoutRetry() async {
        let h = Harness()
        h.net.respond = { _, _ in (403, #"{"error":{"status":"PERMISSION_DENIED"}}"#, [:]) }
        h.chat.load(accountId: Self.account)
        await h.chat.count(accountId: Self.account)
        XCTAssertEqual(h.chat.status(for: Self.account), .unavailable("PERMISSION_DENIED"))
        await h.chat.count(accountId: Self.account)
        XCTAssertEqual(h.net.requests.count, 1, "no retry after Google refused the account")
    }

    @MainActor
    func test429PausesTheAccount() async {
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let h = Harness(now: { clock })
        h.net.respond = { _, _ in (429, "{}", ["Retry-After": "30"]) }
        h.chat.load(accountId: Self.account)
        await h.chat.count(accountId: Self.account)
        XCTAssertEqual(h.chat.pausedUntil[Self.account], clock.addingTimeInterval(30))
        guard case .failed? = h.chat.counts[Self.account] else { return XCTFail("\(String(describing: h.chat.counts))") }
        await h.chat.count(accountId: Self.account)
        XCTAssertEqual(h.net.requests.count, 1, "paused")
        clock = clock.addingTimeInterval(31)
        await h.chat.count(accountId: Self.account)
        XCTAssertEqual(h.net.requests.count, 2)
    }

    @MainActor
    func testDisconnectDeletesTheTokenAndForgets() async throws {
        let h = Harness()
        h.chat.load(accountId: Self.account)
        await h.chat.count(accountId: Self.account)
        try await h.chat.disconnect(accountId: Self.account)
        XCTAssertEqual(h.deleted.accounts, [Self.account])
        h.keychain.value = .notFound
        XCTAssertEqual(h.chat.status(for: Self.account), .notConnected)
        XCTAssertNil(h.chat.counts[Self.account])
    }

    @MainActor
    func testDisconnectFailsWhenTheKeychainDoes() async {
        let h = Harness()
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
                                    "UI/ChatAccountSettings.swift", "UI/SettingsView.swift",
                                    "UI/ChatPanelView.swift", "UI/AccountRail.swift",
                                    "UI/ContentView.swift", "App/DreaMailApp.swift"]
        let names = ["ChatIntegration", "ChatClient", "ChatAuthorization", "ChatTokenSource",
                     "ChatTransport", "ChatFeatures", "chat.googleapis.com"]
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

    static func tokenResponse(scope: String? = ChatScope.connect.joined(separator: " ")) -> TokenResponse {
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

    @MainActor
    final class Harness {
        let net = ChatStubTransport()
        let keychain = ChatStubKeychain()
        let steps = ChatStubSteps()
        let deleted = DeletedChatTokens()
        nonisolated(unsafe) var refreshError: Error?
        var chat: ChatIntegration!

        init(enabled: Bool = true, now: @escaping @MainActor () -> Date = { Date() }) {
            let deps = ChatIntegration.Dependencies(
                enabled: enabled,
                steps: steps.steps,
                transport: .gated(enabled: enabled, net.transport),
                readRefreshToken: keychain.reader,
                refresh: { [unowned self] _ in
                    if let error = self.refreshError { throw error }
                    return ChatConnectTests.tokenResponse()
                },
                deleteRefreshToken: { [deleted] in deleted.add($0) })
            chat = ChatIntegration(dependencies: deps, now: now)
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
    var grantedScopes: String? = ChatScope.connect.joined(separator: " ") + " " + ChatScope.identity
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
            signedInEmail: { [self] _ in
                note("userinfo")
                return email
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

/// Measures how many stub requests run at once.
private final class InFlight: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private(set) var peak = 0
    func enter() {
        lock.lock(); defer { lock.unlock() }
        current += 1
        peak = max(peak, current)
    }
    func leave() {
        lock.lock(); current -= 1; lock.unlock()
    }
}
