import GRDB
import ImageIO
import XCTest

/// Chat people's photos (C4): `avatarUrl` decoded from senders and
/// memberships, only allowlisted URLs kept, fetched through the account
/// photo's fetcher (no token), refreshed every 24 h, and gone with every
/// purge of the Chat cache.
@MainActor
final class ChatAvatarTests: XCTestCase {
    typealias Harness = ChatConnectTests.Harness
    nonisolated static let account = ChatConnectTests.account
    nonisolated static let clock = ChatConnectTests.clock
    nonisolated static let photo = "https://lh3.googleusercontent.com/a-/ALV-photo=k-s64"

    nonisolated private static func message(_ id: Int, sender: String, avatar: String?) throws -> GChatMessage {
        var user: [String: Any] = ["name": sender, "displayName": "Bo", "type": "HUMAN"]
        if let avatar { user["avatarUrl"] = avatar }
        let json: [String: Any] = ["name": "spaces/OLD/messages/\(id)", "createTime": "2026-12-01T09:00:00Z",
                                   "text": "hi", "sender": user]
        return try JSONDecoder().decode(GChatMessage.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func rows(_ h: Harness) throws -> [ChatAvatarRecord] {
        try h.db.read { try ChatAvatarRecord.order(Column("userName")).fetchAll($0) }
    }

    /// An integration on the harness's database whose photo requests go to
    /// `photos`, at the time `clock` says.
    private func integration(_ h: Harness, photos: MockPhotoTransport, clock: PhotoTestClock) -> ChatIntegration {
        var deps = h.chat.deps
        deps.avatarTransport = photos.transport
        let chat = ChatIntegration(dependencies: deps, now: { clock.now })
        chat.load(accountId: Self.account)
        return chat
    }

    // MARK: - Decoding and storage

    func testAvatarUrlIsDecodedFromSendersAndMemberships() throws {
        XCTAssertEqual(try Self.message(1, sender: "users/2", avatar: Self.photo).sender?.avatarUrl, Self.photo)
        let page = try JSONDecoder().decode(GChatMembershipPage.self, from: Data(#"""
            {"memberships":[{"member":{"name":"users/3","type":"HUMAN","avatarUrl":"\#(Self.photo)"}},
                            {"member":{"name":"users/4","type":"HUMAN"}}]}
            """#.utf8))
        XCTAssertEqual(page.memberships?.map(\.member?.avatarUrl), [Self.photo, nil])
    }

    func testOnlyAllowlistedURLsAreKeptFromSendersAndMembers() throws {
        let h = try Harness()
        try h.connectedAccount()
        try h.seedSpace()
        try h.db.write { db in
            try ChatStore.saveMessages(db, accountId: Self.account, space: "spaces/OLD", messages: [
                try Self.message(1, sender: "users/2", avatar: Self.photo),
                try Self.message(2, sender: "users/5", avatar: "https://lh3.googleusercontent.com.example/a"),
                try Self.message(3, sender: "users/6", avatar: "http://lh3.googleusercontent.com/a"),
                try Self.message(4, sender: "users/7", avatar: "https://evil.example.com/a.png"),
                try Self.message(5, sender: "users/8", avatar: nil),
            ], pageSize: 25, userName: "users/1", at: Self.clock)
            try ChatStore.saveMembers(db, accountId: Self.account, space: "spaces/OLD", members: [
                GChatUser(name: "users/3", displayName: "Cy", type: "HUMAN",
                          avatarUrl: "https://lh5.googleusercontent.com/cy"),
                GChatUser(name: "users/9", displayName: "Dee", type: "HUMAN",
                          avatarUrl: "https://lh9.googleusercontent.com/dee"),
            ], at: Self.clock)
        }
        let stored = try rows(h)
        XCTAssertEqual(stored.map(\.userName), ["users/2", "users/3"])
        XCTAssertEqual(stored.map(\.url), [Self.photo, "https://lh5.googleusercontent.com/cy"])
        XCTAssertTrue(stored.allSatisfy { $0.imageData == nil && $0.fetchedAt == nil })

        let items = try h.db.read { try ChatStore.messages($0, accountId: Self.account, space: "spaces/OLD") }
        XCTAssertEqual(items.first { $0.id == "spaces/OLD/messages/1" }?.senderUser, "users/2")
    }

    func testDMRowNamesItsOtherPerson() throws {
        let h = try Harness()
        try h.connectedAccount(userName: "users/1")
        try h.db.write { db in
            _ = try ChatStore.saveSpaces(db, accountId: Self.account, spaces: [
                GChatSpace(name: "spaces/DM", spaceType: "DIRECT_MESSAGE", singleUserBotDm: nil,
                           lastActiveTime: "2026-12-01T09:00:00Z"),
            ])
            try ChatStore.saveMembers(db, accountId: Self.account, space: "spaces/DM", members: [
                GChatUser(name: "users/1", displayName: "Me", type: "HUMAN"),
                GChatUser(name: "users/2", displayName: "Bo", type: "HUMAN"),
            ], at: Self.clock)
        }
        let spaces = try h.db.read { try ChatStore.spaces($0) }
        XCTAssertEqual(spaces.first { $0.name == "spaces/DM" }?.dmUser, "users/2")
    }

    // MARK: - Fetching

    func testRefreshFetchesWithoutTokenDownscalesAndWaitsADay() async throws {
        let h = try Harness()
        try h.connectedAccount()
        try h.seedSpace()
        try await h.db.write { db in
            try ChatStore.saveMessages(db, accountId: Self.account, space: "spaces/OLD",
                                       messages: [try Self.message(1, sender: "users/2", avatar: Self.photo)],
                                       pageSize: 25, userName: "users/1", at: Self.clock)
        }
        let photos = MockPhotoTransport(body: AccountPhotoTests.image(width: 300, height: 300))
        let clock = PhotoTestClock()
        let chat = integration(h, photos: photos, clock: clock)

        await chat.refreshAvatars(accountId: Self.account, started: 0)
        let request = try XCTUnwrap(photos.requests.first)
        XCTAssertEqual(request.url?.absoluteString, Self.photo)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), "no token to the image host")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertTrue(h.net.requests.isEmpty, "nothing through the Chat API transport")
        let row = try XCTUnwrap(try rows(h).first)
        let data = try XCTUnwrap(row.imageData)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, ChatStore.avatarPixels, "64 px for 32 pt")
        XCTAssertNotNil(chat.avatars[Self.account + "|users/2"], "shown at once")

        await chat.refreshAvatars(accountId: Self.account, started: 0)
        clock.advance(by: AccountPhotoPolicy.refreshInterval - 60)
        await chat.refreshAvatars(accountId: Self.account, started: 0)
        XCTAssertEqual(photos.requests.count, 1, "not again within 24 h")
        clock.advance(by: 120)
        await chat.refreshAvatars(accountId: Self.account, started: 0)
        XCTAssertEqual(photos.requests.count, 2, "again after 24 h")
    }

    func testAFailureKeepsThePhotoAndEndsTheRound() async throws {
        let h = try Harness()
        try h.connectedAccount()
        try h.seedSpace()
        try await h.db.write { db in
            try ChatStore.saveMessages(db, accountId: Self.account, space: "spaces/OLD", messages: [
                try Self.message(1, sender: "users/2", avatar: Self.photo),
                try Self.message(2, sender: "users/3", avatar: "https://lh4.googleusercontent.com/b"),
            ], pageSize: 25, userName: "users/1", at: Self.clock)
            // Bo's photo is the oldest: asked first.
            try db.execute(sql: "UPDATE googleChatAvatar SET imageData = x'01', fetchedAt = ? WHERE userName = 'users/2'",
                           arguments: [Date(timeIntervalSince1970: 0)])
            try db.execute(sql: "UPDATE googleChatAvatar SET fetchedAt = ? WHERE userName = 'users/3'",
                           arguments: [Date(timeIntervalSince1970: 10)])
        }
        let photos = MockPhotoTransport(error: URLError(.timedOut))
        let clock = PhotoTestClock()
        let chat = integration(h, photos: photos, clock: clock)
        await chat.refreshAvatars(accountId: Self.account, started: 0)
        XCTAssertEqual(photos.requests.map(\.url?.absoluteString), [Self.photo], "the first failure ends the round")
        let stored = try rows(h)
        XCTAssertEqual(stored[0].imageData, Data([1]), "the stored photo stays")
        XCTAssertEqual(stored[0].fetchedAt, clock.now)
        XCTAssertTrue(stored[0].lastAttemptFailed)
        XCTAssertEqual(stored[1].fetchedAt, Date(timeIntervalSince1970: 10), "not asked this round")
    }

    func testNoWriteAfterADisconnect() async throws {
        let h = try Harness()
        try h.connectedAccount()
        try h.seedSpace()
        try await h.db.write { db in
            try ChatStore.saveMessages(db, accountId: Self.account, space: "spaces/OLD",
                                       messages: [try Self.message(1, sender: "users/2", avatar: Self.photo)],
                                       pageSize: 25, userName: "users/1", at: Self.clock)
        }
        let photos = MockPhotoTransport(body: AccountPhotoTests.image(width: 96, height: 96))
        let chat = integration(h, photos: photos, clock: PhotoTestClock())
        await chat.refreshAvatars(accountId: Self.account, started: -1)
        XCTAssertTrue(photos.requests.isEmpty, "a stale generation asks nothing")
        XCTAssertNil(try rows(h).first?.fetchedAt)
    }

    // MARK: - Purges

    private func seedAvatars(_ h: Harness) throws {
        try h.connectedAccount()
        try h.seedSpace()
        let png = AccountPhotoTests.image(width: 8, height: 8)
        try h.db.write { db in
            for user in ["users/2", "users/9"] {
                try ChatAvatarRecord(accountId: Self.account, userName: user, url: Self.photo,
                                     imageData: png, fetchedAt: Self.clock).insert(db)
            }
        }
    }

    func testPhotosGoWithEveryPurge() throws {
        // People no member row or message names any more: the hourly purge.
        let h = try Harness()
        try seedAvatars(h)
        try h.db.write { try ChatStore.purge($0, now: Self.clock) }
        XCTAssertEqual(try rows(h).map(\.userName), ["users/2"], "Bo still has a cached message")

        for purge: (Database) throws -> Void in [
            { try ChatStore.purgeAtLaunch($0, enabled: false, now: Self.clock) },
            { try ChatStore.forget($0, accountId: Self.account) },
            { try ChatStore.wipe($0, accountId: Self.account) },
            { try AccountLifecycle.purgeAccount($0, id: Self.account) },
            { _ = try Account.deleteOne($0, key: Self.account) },
        ] {
            let again = try Harness()
            try seedAvatars(again)
            try again.db.write { try purge($0) }
            XCTAssertEqual(try again.count("googleChatAvatar"), 0)
        }
    }

    func testDisconnectDropsThePhotosFromMemory() async throws {
        let h = try Harness()
        try seedAvatars(h)
        let chat = h.chat!
        chat.load(accountId: Self.account)
        await chat.loadAvatars()
        XCTAssertEqual(chat.avatars.count, 2)
        await chat.forget(accountId: Self.account)
        XCTAssertTrue(chat.avatars.isEmpty)
    }

    func testTheHourlyPurgeDropsRemovedPeoplesPhotosFromMemory() async throws {
        let h = try Harness()
        try seedAvatars(h)
        let chat = h.chat!
        chat.load(accountId: Self.account)
        await chat.loadAvatars()
        XCTAssertEqual(chat.avatars.count, 2)
        await chat.purge()
        XCTAssertEqual(Set(chat.avatars.keys), [Self.account + "|users/2"], "users/9 is named nowhere")
    }

    func testGroupsAreBySenderIdNotByName() {
        let at = Self.clock
        func item(_ id: String, _ name: String, _ user: String?, own: Bool = false, _ minutes: Double)
            -> ChatMessageItem {
            ChatMessageItem(id: id, senderName: name, isOwn: own, senderUser: user,
                            created: at.addingTimeInterval(minutes * 60), text: id)
        }
        let messages = [
            item("1", "Alex", "users/1", 0),
            item("2", "Alex", "users/2", 1),  // another Alex
            item("3", "Alex", "users/2", 2),
            item("4", "You", "users/9", own: true, 3),
            item("5", "You", nil, own: true, 4),  // just sent: no id yet
            item("6", "Alex", "users/2", 10),  // past 5 minutes
        ]
        XCTAssertEqual(messages.indices.map { ChatMessageItem.startsGroup(messages, at: $0) },
                       [true, true, false, true, false, true])
    }

    func testDueRule() {
        let at = Self.clock
        XCTAssertTrue(AccountPhotoPolicy.isDue(fetchedAt: nil, failed: false, hasImage: false, now: at))
        XCTAssertFalse(AccountPhotoPolicy.isDue(fetchedAt: at, failed: false, hasImage: true,
                                                now: at.addingTimeInterval(23 * 3600)))
        XCTAssertTrue(AccountPhotoPolicy.isDue(fetchedAt: at, failed: false, hasImage: true,
                                               now: at.addingTimeInterval(24 * 3600)))
        XCTAssertTrue(AccountPhotoPolicy.isDue(fetchedAt: at, failed: true, hasImage: false,
                                               now: at.addingTimeInterval(3600)), "an hour after a failure")
        XCTAssertFalse(AccountPhotoPolicy.isDue(fetchedAt: at, failed: true, hasImage: true,
                                                now: at.addingTimeInterval(3600)), "a day when one is shown")
    }
}
