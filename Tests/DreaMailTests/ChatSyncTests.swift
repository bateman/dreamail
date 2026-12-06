import GRDB
import Observation
import XCTest

/// Google Chat, PR 3 (`docs/chat-analysis.md` §9, §12, §14, §21): the cache
/// and its retention, the polling's merges and cadence, read state, and
/// Chat text kept out of everything else (DEC-119, DEC-121). A fake
/// transport stands in for Google, an in-memory database for the cache.
@MainActor
final class ChatSyncTests: XCTestCase {
    typealias Harness = ChatConnectTests.Harness
    nonisolated static let account = ChatConnectTests.account
    nonisolated static let clock = ChatConnectTests.clock

    // MARK: - Fake Google

    /// One account's Chat as the fake transport serves it.
    final class FakeChat: @unchecked Sendable {
        private let lock = NSLock()
        private var _spaces: [String] = []
        private var _messages: [String: [String]] = [:]
        private var _members: [String: String] = [:]
        private var _readStates: [String: String] = [:]
        private var _status: [String: Int] = [:]

        var spaces: [String] {
            get { lock.lock(); defer { lock.unlock() }; return _spaces }
            set { lock.lock(); _spaces = newValue; lock.unlock() }
        }
        var messages: [String: [String]] {
            get { lock.lock(); defer { lock.unlock() }; return _messages }
            set { lock.lock(); _messages = newValue; lock.unlock() }
        }
        var members: [String: String] {
            get { lock.lock(); defer { lock.unlock() }; return _members }
            set { lock.lock(); _members = newValue; lock.unlock() }
        }
        var readStates: [String: String] {
            get { lock.lock(); defer { lock.unlock() }; return _readStates }
            set { lock.lock(); _readStates = newValue; lock.unlock() }
        }
        /// A status for a path, instead of its answer.
        var status: [String: Int] {
            get { lock.lock(); defer { lock.unlock() }; return _status }
            set { lock.lock(); _status = newValue; lock.unlock() }
        }

        func answer(_ request: URLRequest) -> (Int, String, [String: String]) {
            let path = request.url!.path
            if let code = status[path] { return (code, #"{"error":{"status":"X"}}"#, [:]) }
            if path == "/v1/spaces" { return (200, #"{"spaces":[\#(spaces.joined(separator: ","))]}"#, [:]) }
            if path.hasSuffix("/spaceReadState") {
                if request.httpMethod == "PATCH" { return (200, String(data: request.httpBody ?? Data(), encoding: .utf8)!, [:]) }
                let space = path.replacingOccurrences(of: "/v1/users/me/", with: "")
                    .replacingOccurrences(of: "/spaceReadState", with: "")
                return (200, readStates[space].map { #"{"lastReadTime":"\#($0)"}"# } ?? "{}", [:])
            }
            if path.hasSuffix("/messages") {
                let space = String(path.dropFirst("/v1/".count).dropLast("/messages".count))
                return (200, #"{"messages":[\#((messages[space] ?? []).joined(separator: ","))]}"#, [:])
            }
            if path.hasSuffix("/members") {
                let space = String(path.dropFirst("/v1/".count).dropLast("/members".count))
                return (200, #"{"memberships":[\#(members[space] ?? "")]}"#, [:])
            }
            return (404, "{}", [:])
        }
    }

    nonisolated static func space(_ id: String, type: String = "SPACE", name: String = "", active: String = "2026-12-01T10:00:00Z",
                      extra: String = "") -> String {
        #"{"name":"spaces/\#(id)","spaceType":"\#(type)","displayName":"\#(name)","lastActiveTime":"\#(active)"\#(extra)}"#
    }

    nonisolated static func message(_ space: String, _ id: String, from sender: String, at time: String, text: String,
                        extra: String = "") -> String {
        #"{"name":"spaces/\#(space)/messages/\#(id)","sender":{"name":"\#(sender)","type":"HUMAN"},"createTime":"\#(time)","text":"\#(text)"\#(extra)}"#
    }

    private func harness(_ fake: FakeChat, userName: String? = "users/1",
                         now: @escaping @MainActor () -> Date = { ChatSyncTests.clock }) throws -> Harness {
        let h = try Harness(now: now)
        h.net.respond = { request, _ in fake.answer(request) }
        try h.connectedAccount(userName: userName)
        return h
    }

    private func paths(_ h: Harness) -> [String] { h.net.requests.map { $0.url!.path } }

    // MARK: - Merges

    /// A DM is named by its other member, a group chat by the others' first
    /// names; own messages never make a conversation unread; app DMs are
    /// kept but neither read nor listed; never-used DMs are not read.
    func testPollNamesConversationsAndComputesUnread() async throws {
        let fake = FakeChat()
        fake.spaces = [
            Self.space("DM", type: "DIRECT_MESSAGE"),
            Self.space("GRP", type: "GROUP_CHAT"),
            Self.space("GARDEN", name: "Garden club"),
            Self.space("BOT", type: "DIRECT_MESSAGE", extra: #","singleUserBotDm":true"#),
            Self.space("NEVER", type: "DIRECT_MESSAGE", active: "1970-01-01T00:00:00Z"),
        ]
        fake.members = [
            "spaces/DM": #"{"member":{"name":"users/1","displayName":"Me Myself","type":"HUMAN"}},{"member":{"name":"users/2","displayName":"Ada Example","type":"HUMAN"}}"#,
            "spaces/GRP": #"{"member":{"name":"users/1","displayName":"Me","type":"HUMAN"}},{"member":{"name":"users/2","displayName":"Ada Example","type":"HUMAN"}},{"member":{"name":"users/3","displayName":"Bo Example","type":"HUMAN"}},{"member":{"name":"users/9","displayName":"Helper","type":"BOT"}}"#,
        ]
        fake.messages = [
            "spaces/DM": [Self.message("DM", "2", from: "users/2", at: "2026-12-01T10:00:00Z", text: "hello *there*"),
                          Self.message("DM", "1", from: "users/1", at: "2026-12-01T09:00:00Z", text: "hi")],
            "spaces/GRP": [Self.message("GRP", "1", from: "users/1", at: "2026-12-01T10:00:00Z", text: "mine")],
            "spaces/GARDEN": [Self.message("GARDEN", "1", from: "users/4", at: "2026-12-01T10:00:00Z",
                                           text: "@Me seeds?",
                                           extra: #","annotations":[{"type":"USER_MENTION","userMention":{"user":{"name":"users/1"}}}]"#)],
        ]
        fake.readStates = ["spaces/DM": "2026-12-01T09:30:00Z"]
        let h = try harness(fake)
        await h.chat.refresh(accountId: Self.account)

        let byName = Dictionary(uniqueKeysWithValues: h.chat.spaces.map { ($0.name, $0) })
        XCTAssertEqual(byName["spaces/DM"]?.displayName, "Ada Example")
        XCTAssertEqual(byName["spaces/DM"]?.preview, "Ada: hello there")
        XCTAssertEqual(byName["spaces/DM"]?.unread, true)
        XCTAssertEqual(byName["spaces/GRP"]?.displayName, "Ada, Bo")
        XCTAssertEqual(byName["spaces/GRP"]?.unread, false, "own messages never count")
        XCTAssertEqual(byName["spaces/GRP"]?.preview, "You: mine")
        XCTAssertEqual(byName["spaces/GARDEN"]?.displayName, "Garden club")
        XCTAssertEqual(byName["spaces/GARDEN"]?.mentioned, true)
        XCTAssertEqual(byName["spaces/BOT"]?.isBotDm, true)
        let listed = ChatSpaceOrder.listed(h.chat.spaces).map(\.name)
        XCTAssertEqual(listed.last, "spaces/NEVER")
        XCTAssertFalse(listed.contains("spaces/BOT"))
        XCTAssertEqual(ChatBadge.value(h.chat.spaces), .count(2), "the DM and the mention")
        XCTAssertFalse(paths(h).contains { $0.contains("BOT") || $0.contains("NEVER") })
        XCTAssertFalse(paths(h).contains("/v1/spaces/GARDEN/members"), "a named space needs no members")
        XCTAssertEqual(h.chat.summary(accountId: Self.account), "4 conversations, 2 unread")
    }

    /// A listing cut by an error deletes nothing; a complete one without a
    /// space deletes it and its messages; a 404 deletes that space.
    func testOnlyACompleteListingOrA404DeletesASpace() async throws {
        let fake = FakeChat()
        fake.spaces = [Self.space("A"), Self.space("B")]
        fake.messages = ["spaces/A": [Self.message("A", "1", from: "users/2", at: "2026-12-01T10:00:00Z", text: "a")],
                         "spaces/B": [Self.message("B", "1", from: "users/2", at: "2026-12-01T10:00:00Z", text: "b")]]
        let h = try harness(fake)
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(try h.count("googleChatSpace"), 2)
        XCTAssertEqual(try h.count("googleChatMessage"), 2)

        fake.status = ["/v1/spaces": 500]
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(try h.count("googleChatSpace"), 2, "a failed listing deletes nothing")

        fake.status = [:]
        fake.spaces = [Self.space("A", active: "2026-12-01T11:00:00Z")]
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(h.chat.spaces.map(\.name), ["spaces/A"])
        XCTAssertEqual(try h.count("googleChatMessage"), 1)

        fake.spaces = [Self.space("A", active: "2026-12-01T11:30:00Z")]
        fake.status = ["/v1/users/me/spaces/A/spaceReadState": 404]
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(try h.count("googleChatSpace"), 0, "left or deleted on Google")
    }

    /// "Deleted means gone" (DEC-019): a message deleted on Google leaves
    /// the cache, and so does one Google no longer lists in the span read.
    func testDeletedMessagesLeaveTheCache() async throws {
        let fake = FakeChat()
        fake.spaces = [Self.space("A")]
        fake.messages = ["spaces/A": [Self.message("A", "2", from: "users/2", at: "2026-12-01T10:00:00Z", text: "two"),
                                      Self.message("A", "1", from: "users/2", at: "2026-12-01T09:00:00Z", text: "one")]]
        let h = try harness(fake)
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(try h.count("googleChatMessage"), 2)

        fake.spaces = [Self.space("A", active: "2026-12-01T11:00:00Z")]
        fake.messages = ["spaces/A": [
            Self.message("A", "3", from: "users/2", at: "2026-12-01T11:00:00Z", text: "three",
                         extra: #","lastUpdateTime":"2026-12-01T11:05:00Z""#),
            #"{"name":"spaces/A/messages/2","createTime":"2026-12-01T10:00:00Z","deletionMetadata":{"deletionType":"CREATOR"}}"#,
        ]]
        await h.chat.refresh(accountId: Self.account)
        let names = try await h.db.read { try String.fetchAll($0, sql: "SELECT name FROM googleChatMessage ORDER BY name") }
        XCTAssertEqual(names, ["spaces/A/messages/3"])
        h.chat.openKey = (Self.account, "spaces/A")
        await h.chat.reload()
        XCTAssertEqual(h.chat.messages[Self.account + "|spaces/A"]?.first?.edited, true)
    }

    /// Opening a conversation reads the whole cached window (200) and
    /// counts as the day's reconciliation (§9.3).
    func testOpeningReadsTheWholeWindow() async throws {
        let fake = FakeChat()
        fake.spaces = [Self.space("A")]
        fake.messages = ["spaces/A": [Self.message("A", "1", from: "users/2", at: "2026-12-01T10:00:00Z", text: "a")]]
        let h = try harness(fake)
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(h.net.requests.last.flatMap { ChatStubTransport.query($0, "pageSize") }, "50")
        await h.chat.open(ChatSpaceItem.Key(accountId: Self.account, space: "spaces/A"))
        let read = h.net.requests.last { $0.url!.path == "/v1/spaces/A/messages" }
        XCTAssertEqual(read.flatMap { ChatStubTransport.query($0, "pageSize") }, "200")
        XCTAssertEqual(h.chat.messages[Self.account + "|spaces/A"]?.map(\.text), ["a"])
        let row = try await h.db.read { try ChatSpaceRecord.fetchOne($0, key: ["accountId": Self.account, "name": "spaces/A"]) }
        XCTAssertNotNil(row?.reconciledAt)
    }

    /// The open conversation's members are read for @mentions, named
    /// spaces too, once a day (DEC-150); the poll alone never reads them.
    func testOpeningANamedSpaceReadsItsMembersForMentions() async throws {
        let fake = FakeChat()
        fake.spaces = [Self.space("GARDEN", name: "Garden club")]
        fake.messages = ["spaces/GARDEN": [Self.message("GARDEN", "1", from: "users/2", at: "2026-12-01T10:00:00Z",
                                                        text: "a")]]
        fake.members = ["spaces/GARDEN": #"{"member":{"name":"users/1","displayName":"Me","type":"HUMAN"}},{"member":{"name":"users/2","displayName":"Ada Example","type":"HUMAN"}}"#]
        let h = try harness(fake)
        await h.chat.refresh(accountId: Self.account)
        XCTAssertFalse(paths(h).contains("/v1/spaces/GARDEN/members"))
        let key = ChatSpaceItem.Key(accountId: Self.account, space: "spaces/GARDEN")
        await h.chat.open(key)
        XCTAssertEqual(paths(h).filter { $0 == "/v1/spaces/GARDEN/members" }.count, 1)
        XCTAssertEqual(h.chat.members[Self.account + "|spaces/GARDEN"],
                       [ChatMember(user: "users/2", name: "Ada Example")], "the user left out")
        await h.chat.open(key)
        XCTAssertEqual(paths(h).filter { $0 == "/v1/spaces/GARDEN/members" }.count, 1, "once a day")
        h.chat.close()
        XCTAssertTrue(h.chat.members.isEmpty)
    }

    /// A poll that ends after a disconnect writes nothing: the store checks
    /// the account's row in the same transaction.
    func testTheStoreRefusesWritesForADisconnectedAccount() throws {
        let h = try Harness()
        try h.db.write { db in
            XCTAssertEqual(try ChatStore.saveSpaces(db, accountId: Self.account,
                                                    spaces: [GChatSpace(name: "spaces/A", spaceType: "SPACE",
                                                                        singleUserBotDm: nil, lastActiveTime: nil)]),
                           [])
        }
        XCTAssertEqual(try h.count("googleChatSpace"), 0)
    }

    // MARK: - Read state

    func testMarkReadSendsTheNewestTimeAndClearsTheDot() async throws {
        let fake = FakeChat()
        fake.spaces = [Self.space("A")]
        fake.messages = ["spaces/A": [Self.message("A", "1", from: "users/2", at: "2026-12-01T10:00:00.123456Z", text: "a")]]
        let h = try harness(fake)
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(h.chat.spaces.first?.unread, true)
        await h.chat.markRead(ChatSpaceItem.Key(accountId: Self.account, space: "spaces/A"))
        XCTAssertEqual(h.chat.spaces.first?.unread, false)
        let mark = try XCTUnwrap(h.net.requests.last)
        XCTAssertEqual(mark.httpMethod, "PATCH")
        let body = try XCTUnwrap(mark.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: String] })
        XCTAssertEqual(body["lastReadTime"], "2026-12-01T10:00:00.124Z", "past the newest message, cut to ms")
    }

    /// Google refusing the mark-read (no configured Chat app, §1 item 2):
    /// the conversation is unread again and the panel says why.
    func testMarkReadRefusedKeepsTheConversationUnread() async throws {
        let fake = FakeChat()
        fake.spaces = [Self.space("A")]
        fake.messages = ["spaces/A": [Self.message("A", "1", from: "users/2", at: "2026-12-01T10:00:00Z", text: "a")]]
        let h = try harness(fake)
        await h.chat.refresh(accountId: Self.account)
        h.net.respond = { request, _ in
            request.httpMethod == "PATCH" ? (403, #"{"error":{"status":"PERMISSION_DENIED"}}"#, [:]) : fake.answer(request)
        }
        await h.chat.markRead(ChatSpaceItem.Key(accountId: Self.account, space: "spaces/A"))
        XCTAssertEqual(h.chat.spaces.first?.unread, true)
        XCTAssertNotNil(h.chat.failures[Self.account])
        XCTAssertEqual(h.chat.status(for: Self.account), .connected, "a refused mark-read is not a refused account")
        XCTAssertEqual(try h.count("googleChatMessage"), 1, "nothing is wiped")
    }

    /// Without `chat.users.readstate` it is marked read here only (§7).
    func testMarkReadWithoutTheScopeIsLocal() async throws {
        let fake = FakeChat()
        fake.spaces = [Self.space("A")]
        fake.messages = ["spaces/A": [Self.message("A", "1", from: "users/2", at: "2026-12-01T10:00:00Z", text: "a")]]
        let h = try harness(fake)
        h.grantedScope = [ChatScope.spacesReadOnly, ChatScope.messagesReadOnly].joined(separator: " ")
        await h.chat.refresh(accountId: Self.account)
        let before = h.net.requests.count
        await h.chat.markRead(ChatSpaceItem.Key(accountId: Self.account, space: "spaces/A"))
        XCTAssertEqual(h.chat.spaces.first?.unread, false)
        XCTAssertEqual(h.net.requests.count, before)
    }

    /// Reading on the web clears the dot at the next poll, though the
    /// space's last activity did not move (§12).
    func testUnreadSpacesHaveTheirReadStateReadAgain() async throws {
        let fake = FakeChat()
        fake.spaces = [Self.space("A")]
        fake.messages = ["spaces/A": [Self.message("A", "1", from: "users/2", at: "2026-12-01T10:00:00Z", text: "a")]]
        let h = try harness(fake)
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(h.chat.spaces.first?.unread, true)
        fake.readStates = ["spaces/A": "2026-12-01T10:00:00Z"]
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(h.chat.spaces.first?.unread, false)
        let reads = paths(h).filter { $0.hasSuffix("/spaceReadState") }.count
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(paths(h).filter { $0.hasSuffix("/spaceReadState") }.count, reads,
                       "a read space that did not move is not asked again")
    }

    // MARK: - Retention

    func testPurgeRules() throws {
        let h = try Harness()
        try h.connectedAccount()
        let now = Self.clock
        try h.db.write { db in
            try ChatStore.saveSpaces(db, accountId: Self.account, spaces: [
                GChatSpace(name: "spaces/ON", spaceType: "SPACE", singleUserBotDm: nil, lastActiveTime: nil),
                GChatSpace(name: "spaces/OFF", spaceType: "SPACE", singleUserBotDm: nil, lastActiveTime: nil,
                           spaceHistoryState: "HISTORY_OFF"),
            ])
            func add(_ space: String, _ id: Int, ago: TimeInterval) throws {
                try ChatMessageRecord(accountId: Self.account, spaceName: space, name: "\(space)/messages/\(id)",
                                      senderName: "users/2", senderDisplayName: nil,
                                      created: now.addingTimeInterval(-ago), updated: nil, text: "t",
                                      placeholder: nil, threadReply: false, mentionsMe: false).insert(db)
            }
            for i in 0..<210 { try add("spaces/ON", i, ago: TimeInterval(i * 60)) }
            try add("spaces/ON", 1000, ago: ChatStore.maxAge + 60)
            try add("spaces/OFF", 1, ago: 3600)
            try add("spaces/OFF", 2, ago: ChatStore.historyOffAge + 60)
            try ChatStore.purge(db, now: now)
        }
        try h.db.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM googleChatMessage WHERE spaceName = 'spaces/ON'"),
                           ChatStore.maxMessages)
            XCTAssertEqual(try String.fetchOne(db, sql: """
                SELECT name FROM googleChatMessage WHERE spaceName = 'spaces/ON' ORDER BY created LIMIT 1
                """), "spaces/ON/messages/199", "the newest 200 stay")
            XCTAssertEqual(try String.fetchAll(db, sql: "SELECT name FROM googleChatMessage WHERE spaceName = 'spaces/OFF'"),
                           ["spaces/OFF/messages/1"])
        }

        // A lost grant keeps the cache 7 days, then it goes.
        try h.db.write { try ChatStore.markLost($0, accountId: Self.account, at: now) }
        try h.db.write { try ChatStore.purge($0, now: now.addingTimeInterval(ChatStore.lostGrantLifetime - 60)) }
        XCTAssertEqual(try h.count("googleChatSpace"), 2)
        try h.db.write { try ChatStore.purge($0, now: now.addingTimeInterval(ChatStore.lostGrantLifetime + 60)) }
        XCTAssertEqual(try h.count("googleChatSpace"), 0)
        XCTAssertEqual(try h.count("googleChatAccount"), 1, "still connected: it can reconnect")
    }

    /// A build with the switch off can neither purge nor disconnect: at
    /// launch the whole cache goes. With it on, the rules run.
    func testLaunchPurgeEmptiesTheCacheWithTheSwitchOff() throws {
        let h = try Harness()
        try h.connectedAccount()
        try h.seedSpace()
        try h.db.write { try ChatStore.purgeAtLaunch($0, enabled: true, now: Self.clock) }
        XCTAssertEqual(try h.count("googleChatMessage"), 1)
        try h.db.write { try ChatStore.purgeAtLaunch($0, enabled: false, now: Self.clock) }
        for table in ["googleChatAccount", "googleChatSpace", "googleChatMessage"] {
            XCTAssertEqual(try h.count(table), 0, table)
        }
    }

    /// DEC-019: removing the account leaves no Chat row.
    func testAccountRemovalLeavesNoChatRow() throws {
        let h = try Harness()
        try h.connectedAccount()
        try h.seedSpace()
        try h.db.write { db in
            try ChatStore.saveMembers(db, accountId: Self.account, space: "spaces/OLD",
                                      members: [GChatUser(name: "users/2", displayName: "Bo", type: "HUMAN")],
                                      at: Self.clock)
            _ = try Account.deleteOne(db, key: Self.account)
        }
        for table in ["googleChatAccount", "googleChatSpace", "googleChatMember", "googleChatMessage"] {
            XCTAssertEqual(try h.count(table), 0, table)
        }
    }

    // MARK: - Cadence

    func testCadence() {
        XCTAssertEqual(ChatPolling.listInterval(panelShown: true, appActive: true, lowPower: false), 30)
        XCTAssertEqual(ChatPolling.listInterval(panelShown: false, appActive: true, lowPower: false), 60)
        XCTAssertEqual(ChatPolling.listInterval(panelShown: true, appActive: false, lowPower: false), 180)
        XCTAssertEqual(ChatPolling.listInterval(panelShown: true, appActive: true, lowPower: true), 300)
        XCTAssertEqual(ChatPolling.openConversation, 3)
        XCTAssertEqual(ChatPolling.jittered(60, fraction: -1), 45)
        XCTAssertEqual(ChatPolling.jittered(60, fraction: 1), 75)
        XCTAssertEqual(ChatPolling.jittered(60, fraction: 7), 75)
    }

    /// DEC-152: 3 s with the panel on screen and the app frontmost, 10 s in
    /// Low Power, never hidden or in the background (the list alone polls).
    func testOpenConversationCadence() {
        XCTAssertEqual(ChatPolling.openInterval(panelShown: true, appActive: true, lowPower: false), 3)
        XCTAssertEqual(ChatPolling.openInterval(panelShown: true, appActive: true, lowPower: true), 10)
        XCTAssertNil(ChatPolling.openInterval(panelShown: false, appActive: true, lowPower: false))
        XCTAssertNil(ChatPolling.openInterval(panelShown: true, appActive: false, lowPower: false))
        XCTAssertNil(ChatPolling.openInterval(panelShown: false, appActive: false, lowPower: true))
    }

    /// The open conversation's tick: one messages.list of the newest 50 (no
    /// read state), merged into the cache by name: a message read again is
    /// one row, a new one is added, an edit and a reaction change the row.
    func testOpenPollIsOneMessagesReadAndMergesByName() async throws {
        let fake = FakeChat()
        fake.spaces = [Self.space("A")]
        fake.messages = ["spaces/A": [Self.message("A", "1", from: "users/2", at: "2026-12-01T10:00:00Z", text: "a")]]
        let h = try harness(fake)
        let key = ChatSpaceItem.Key(accountId: Self.account, space: "spaces/A")
        await h.chat.refresh(accountId: Self.account)
        await h.chat.open(key)
        let before = h.net.requests.count
        fake.messages = ["spaces/A": [
            Self.message("A", "2", from: "users/2", at: "2026-12-01T10:01:00Z", text: "b"),
            Self.message("A", "1", from: "users/2", at: "2026-12-01T10:00:00Z", text: "a, edited",
                         extra: #","lastUpdateTime":"2026-12-01T10:02:00Z","emojiReactionSummaries":[{"emoji":{"unicode":"👍"},"reactionCount":2}]"#),
        ]]
        await h.chat.refreshOpen(key)
        let tick = h.net.requests.dropFirst(before)
        XCTAssertEqual(tick.map { $0.url!.path }, ["/v1/spaces/A/messages"], "one call a tick")
        XCTAssertEqual(tick.first.flatMap { ChatStubTransport.query($0, "pageSize") }, "50")
        await h.chat.refreshOpen(key)
        XCTAssertEqual(try h.count("googleChatMessage"), 2, "read again, not added again")
        let shown = try XCTUnwrap(h.chat.messages[Self.account + "|spaces/A"])
        XCTAssertEqual(shown.map(\.text), ["a, edited", "b"])
        XCTAssertEqual(shown.first?.edited, true)
        XCTAssertEqual(shown.first?.reactions.first?.count, 2)
    }

    /// A 429 on the open conversation's tick pauses the account with the
    /// shared backoff: the next ticks send nothing until it ends.
    func testOpenPollBacksOffOnARateLimit() async throws {
        let fake = FakeChat()
        fake.spaces = [Self.space("A")]
        let h = try harness(fake)
        let key = ChatSpaceItem.Key(accountId: Self.account, space: "spaces/A")
        await h.chat.refresh(accountId: Self.account)
        fake.status = ["/v1/spaces/A/messages": 429]
        await h.chat.refreshOpen(key)
        XCTAssertTrue(h.chat.isPaused(Self.account))
        let before = h.net.requests.count
        await h.chat.refreshOpen(key)
        XCTAssertEqual(h.net.requests.count, before, "paused: no request")
    }

    /// A request Google keeps refusing with a 4xx is named and backed off
    /// (two in a row), not sent again every 3 s.
    func testOpenPollBacksOffOnAPersistent4xx() async throws {
        let fake = FakeChat()
        fake.spaces = [Self.space("A")]
        let h = try harness(fake)
        let key = ChatSpaceItem.Key(accountId: Self.account, space: "spaces/A")
        await h.chat.refresh(accountId: Self.account)
        fake.status = ["/v1/spaces/A/messages": 400]
        await h.chat.refreshOpen(key)
        XCTAssertFalse(h.chat.isPaused(Self.account), "one skips a round")
        XCTAssertNotNil(h.chat.failures[Self.account])
        await h.chat.refreshOpen(key)
        XCTAssertTrue(h.chat.isPaused(Self.account))
        let before = h.net.requests.count
        await h.chat.refreshOpen(key)
        XCTAssertEqual(h.net.requests.count, before, "paused: no request")
    }

    /// A read that brings back what is cached writes nothing (no row,
    /// no `reconciledAt`); a changed message is written.
    func testAnUnchangedReadWritesNothing() async throws {
        let fake = FakeChat()
        fake.spaces = [Self.space("A")]
        fake.messages = ["spaces/A": [Self.message("A", "1", from: "users/2", at: "2026-12-01T10:00:00.123456Z", text: "a",
                                                   extra: #","lastUpdateTime":"2026-12-01T10:05:00.5Z","emojiReactionSummaries":[{"emoji":{"unicode":"👍"},"reactionCount":1}]"#)]]
        let h = try harness(fake)
        let key = ChatSpaceItem.Key(accountId: Self.account, space: "spaces/A")
        await h.chat.refresh(accountId: Self.account)
        await h.chat.open(key)
        let before = try await h.db.write { $0.totalChangesCount }
        await h.chat.refreshOpen(key)
        let after = try await h.db.write { $0.totalChangesCount }
        XCTAssertEqual(after, before, "nothing written")
        fake.messages = ["spaces/A": [Self.message("A", "1", from: "users/2", at: "2026-12-01T10:00:00.123456Z", text: "a!")]]
        await h.chat.refreshOpen(key)
        let changed = try await h.db.write { $0.totalChangesCount }
        XCTAssertGreaterThan(changed, after)
        XCTAssertEqual(h.chat.messages[Self.account + "|spaces/A"]?.map(\.text), ["a!"])
    }

    /// An unchanged read does not set the panel's state again (no redraw
    /// every 3 s).
    func testAnUnchangedReadLeavesTheStateAlone() async throws {
        let fake = FakeChat()
        fake.spaces = [Self.space("A")]
        fake.messages = ["spaces/A": [Self.message("A", "1", from: "users/2", at: "2026-12-01T10:00:00Z", text: "a")]]
        let h = try harness(fake)
        let key = ChatSpaceItem.Key(accountId: Self.account, space: "spaces/A")
        await h.chat.refresh(accountId: Self.account)
        await h.chat.open(key)
        final class Flag: @unchecked Sendable { var set = false }
        let changed = Flag()
        withObservationTracking({ _ = (h.chat.messages, h.chat.spaces) }, onChange: { changed.set = true })
        await h.chat.refreshOpen(key)
        XCTAssertFalse(changed.set)
        fake.messages["spaces/A"]?.insert(Self.message("A", "2", from: "users/2", at: "2026-12-01T10:01:00Z",
                                                       text: "b"), at: 0)
        await h.chat.refreshOpen(key)
        XCTAssertTrue(changed.set)
    }

    func testBackoff() {
        XCTAssertEqual(ChatPolling.backoff(attempt: 1, retryAfter: nil, jitter: 0), 2)
        XCTAssertEqual(ChatPolling.backoff(attempt: 3, retryAfter: nil, jitter: 0.5), 8.5)
        XCTAssertEqual(ChatPolling.backoff(attempt: 9, retryAfter: nil, jitter: 0), 64)
        XCTAssertEqual(ChatPolling.backoff(attempt: 1, retryAfter: 30, jitter: 0), 30)
        XCTAssertEqual(ChatPolling.backoff(attempt: 6, retryAfter: 1, jitter: 0), 64, "a shorter Retry-After waits the backoff")
        XCTAssertEqual(ChatPolling.backoff(attempt: 1, retryAfter: 100_000, jitter: 0), 900)
    }

    /// Two server failures in a row start the backoff; one only skips a
    /// round.
    func testServerFailuresBackOffAfterTwo() async throws {
        let fake = FakeChat()
        fake.status = ["/v1/spaces": 503]
        let h = try harness(fake)
        await h.chat.refresh(accountId: Self.account)
        XCTAssertNil(h.chat.pausedUntil[Self.account])
        await h.chat.refresh(accountId: Self.account)
        XCTAssertNotNil(h.chat.pausedUntil[Self.account])
        XCTAssertNil(h.chat.failures[Self.account], "no message for a passing failure")
    }

    func testStaleness() {
        let now = Self.clock
        let time: (Date) -> String = { "\(Int($0.timeIntervalSince1970))" }
        XCTAssertNil(ChatPolling.staleness(polled: [now.addingTimeInterval(-60)], offline: false, period: 30,
                                           now: now, time: time))
        XCTAssertEqual(ChatPolling.staleness(polled: [now.addingTimeInterval(-80)], offline: false, period: 30,
                                             now: now, time: time),
                       "Updated \(Int(now.timeIntervalSince1970) - 80)")
        XCTAssertEqual(ChatPolling.staleness(polled: [now], offline: true, period: 30, now: now, time: time),
                       "Offline · as of \(Int(now.timeIntervalSince1970))")
        XCTAssertEqual(ChatPolling.staleness(polled: [nil], offline: true, period: 30, now: now, time: time), "Offline")
        XCTAssertNil(ChatPolling.staleness(polled: [], offline: false, period: 30, now: now, time: time))
    }

    // MARK: - Privacy (DEC-121)

    /// Chat text stays in the Chat tables: no trigger, index or other table
    /// holds it, and mail search does not find it. The AI context, Ask AI
    /// and MCP read only mail tables, and no file outside the Chat folder
    /// names the cache (below).
    func testChatTextReachesNoOtherTable() async throws {
        let marker = "zebrapineapple"
        let fake = FakeChat()
        fake.spaces = [Self.space("A", name: "Space \(marker)")]
        fake.messages = ["spaces/A": [Self.message("A", "1", from: "users/2", at: "2026-12-01T10:00:00Z",
                                                   text: "secret \(marker)")]]
        let h = try harness(fake)
        await h.chat.refresh(accountId: Self.account)
        XCTAssertEqual(try h.count("googleChatMessage"), 1)
        try await h.db.read { db in
            let tables = try String.fetchAll(db, sql: """
                SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'googleChat%'
                  AND name NOT LIKE 'sqlite_%'
                """)
            XCTAssertFalse(tables.isEmpty)
            for table in tables {
                for row in try Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\"") {
                    for value in row.databaseValues {
                        if let text = String.fromDatabaseValue(value) {
                            XCTAssertFalse(text.contains(marker), "chat text in \(table)")
                        }
                    }
                }
            }
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM message_fts WHERE message_fts MATCH ?",
                                            arguments: [marker]), 0)
        }
    }

    /// Only the Chat folder, the migration and the account purge name the
    /// cache: not the
    /// search index, Ask AI, MCP, notifications or Spotlight.
    func testOnlyTheChatFolderReadsTheCache() throws {
        let root = ForkIdentityTests.repoRoot
        let sources = root.appendingPathComponent("Sources/DreaMail")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let relative = String(file.path.dropFirst(sources.path.count + 1))
            guard !relative.hasPrefix("Chat/"), relative != "Store/Database.swift",
                  relative != "Support/AccountLifecycle.swift" else { continue }
            let source = try String(contentsOf: file, encoding: .utf8)
            for name in ["googleChat", "ChatStore", "ChatMessageRecord", "ChatSpaceRecord", "ChatMemberRecord"]
            where source.contains(name) {
                XCTFail("\(name) in \(relative)")
            }
        }
    }
}
