import GRDB
import XCTest

/// Editing and deleting the user's own Chat messages (DEC-154).
final class ChatEditDeleteTests: XCTestCase {
    private static let account = ChatConnectTests.account
    private let space = ChatSpaceItem.Key(accountId: ChatConnectTests.account, space: "spaces/OLD")

    // MARK: - Requests

    func testPatchAsksForTextOnly() throws {
        let parts = try ChatClient.updateTextParts(message: "spaces/AB/messages/m.1", text: "new *text*")
        XCTAssertEqual(parts.path, "/spaces/AB/messages/m.1")
        XCTAssertEqual(parts.query, ["updateMask": "text"])
        XCTAssertEqual(try JSONSerialization.jsonObject(with: parts.body) as? [String: String], ["text": "new *text*"])
        XCTAssertEqual(try ChatClient.deletePath(message: "spaces/AB/messages/m.1"), "/spaces/AB/messages/m.1")
    }

    func testRequestsRefuseNamesThatAreNotAMessageAndBadText() {
        for name in ["", "spaces/AB", "spaces/AB/messages/..", "spaces/AB/messages/m/../x",
                     "spaces/AB/messages/m1/reactions/r1", "spaces/A B/messages/m1", "users/1"] {
            XCTAssertThrowsError(try ChatClient.updateTextParts(message: name, text: "x"), name)
            XCTAssertThrowsError(try ChatClient.deletePath(message: name), name)
        }
        XCTAssertThrowsError(try ChatClient.updateTextParts(message: "spaces/AB/messages/m1", text: ""))
        XCTAssertThrowsError(try ChatClient.updateTextParts(message: "spaces/AB/messages/m1",
                                                            text: String(repeating: "é", count: 16_001)))
    }

    func testClientSendsPatchAndDeleteOnlyWithTheScope() async throws {
        let net = ChatStubTransport()
        net.respond = { request, _ in
            request.httpMethod == "PATCH"
                ? (200, #"{"name":"spaces/AB/messages/m1","text":"new","lastUpdateTime":"2026-12-01T12:00:00Z"}"#, [:])
                : (200, "{}", [:])
        }
        let full = client(net, grant: ChatScope.consent)
        let edited = try await full.updateText(message: "spaces/AB/messages/m1", text: "new")
        XCTAssertEqual(edited.text, "new")
        try await full.deleteMessage("spaces/AB/messages/m1")
        let patch = net.requests[0], delete = net.requests[1]
        XCTAssertEqual(patch.httpMethod, "PATCH")
        XCTAssertEqual(patch.url?.absoluteString, "https://chat.googleapis.com/v1/spaces/AB/messages/m1?updateMask=text")
        XCTAssertEqual(patch.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(delete.httpMethod, "DELETE")
        XCTAssertEqual(delete.url?.absoluteString, "https://chat.googleapis.com/v1/spaces/AB/messages/m1",
                       "never force: that would delete the thread's replies too")

        let older = client(net, grant: ChatScope.read + [ChatScope.messagesCreate, ChatScope.messagesReactions])
        do {
            _ = try await older.updateText(message: "spaces/AB/messages/m1", text: "x")
            XCTFail("needs chat.messages")
        } catch { XCTAssertEqual(error as? ChatError, .notGranted) }
        do {
            try await older.deleteMessage("spaces/AB/messages/m1")
            XCTFail("needs chat.messages")
        } catch { XCTAssertEqual(error as? ChatError, .notGranted) }
        XCTAssertEqual(net.requests.count, 2, "nothing sent without chat.messages")
    }

    // MARK: - Grant

    func testConsentAsksForChatMessagesAndOlderGrantsAskToReconnect() {
        XCTAssertEqual(ChatScope.messages, "https://www.googleapis.com/auth/chat.messages")
        XCTAssertTrue(ChatScope.consent.contains(ChatScope.messages))
        let all = ChatGrant(scopes: Set(ChatScope.consent))
        XCTAssertTrue(all.canEditOwn)
        XCTAssertFalse(all.lacksWriteScopes)
        let before = ChatGrant(scopes: Set(ChatScope.read + [ChatScope.messagesCreate, ChatScope.messagesReactions]))
        XCTAssertFalse(before.canEditOwn)
        XCTAssertTrue(before.canSend && before.canReact, "sending and reactions go on")
        XCTAssertTrue(before.lacksWriteScopes, "Settings offers to reconnect")
    }

    @MainActor
    func testWithoutTheScopeNothingIsSentAndReadingGoesOn() async throws {
        let h = try ChatConnectTests.Harness()
        h.grantedScope = (ChatScope.read + [ChatScope.messagesCreate, ChatScope.messagesReactions])
            .joined(separator: " ")
        try h.connectedAccount(userName: "users/1")
        // The grant as a poll learns it (its empty listing first, then the cache).
        await h.chat.refresh(accountId: Self.account)
        try h.seedSpace()
        try insertOwn(h)
        XCTAssertFalse(h.chat.canEditOwn(Self.account))
        XCTAssertTrue(h.chat.needsWriteScopes(Self.account))
        XCTAssertTrue(h.chat.canSend(Self.account))
        let before = h.net.requests.count
        await assertError(.notGranted) {
            try await h.chat.editMessage(self.space, message: "spaces/OLD/messages/own", text: "x")
        }
        await assertError(.notGranted) {
            try await h.chat.deleteMessage(self.space, message: "spaces/OLD/messages/own")
        }
        XCTAssertFalse(h.net.requests.dropFirst(before).contains { ["PATCH", "DELETE"].contains($0.httpMethod) })
        XCTAssertEqual(h.chat.status(for: Self.account), .connected, "no lost grant")
        XCTAssertEqual(try h.count("googleChatMessage"), 2, "nothing deleted here")
    }

    // MARK: - Own messages only

    @MainActor
    func testOthersMessagesAreNeverEditedOrDeleted() async throws {
        let h = try fullHarness()
        try h.seedSpace() // "spaces/OLD/messages/1" is Bo's.
        await assertError(.badResponse) {
            try await h.chat.editMessage(self.space, message: "spaces/OLD/messages/1", text: "x")
        }
        await assertError(.badResponse) {
            try await h.chat.deleteMessage(self.space, message: "spaces/OLD/messages/1")
        }
        await assertError(.badResponse) {
            try await h.chat.deleteMessage(.init(accountId: Self.account, space: "spaces/OTHER"),
                                           message: "spaces/OLD/messages/1")
        }
        XCTAssertTrue(h.net.requests.isEmpty)
        XCTAssertEqual(try h.count("googleChatMessage"), 1)

        // No known id for the account: nothing counts as the user's own.
        let unknown = try fullHarness(userName: nil)
        try unknown.seedSpace()
        try insertOwn(unknown)
        await assertError(.badResponse) {
            try await unknown.chat.deleteMessage(self.space, message: "spaces/OLD/messages/own")
        }
        XCTAssertTrue(unknown.net.requests.isEmpty)
    }

    // MARK: - Edit

    @MainActor
    func testEditKeepsGoogleTextAndShowsEdited() async throws {
        let h = try fullHarness()
        try h.seedSpace()
        try insertOwn(h)
        h.net.respond = { _, _ in
            (200, #"{"name":"spaces/OLD/messages/own","text":"fixed @Bo","lastUpdateTime":"2026-12-01T12:00:00Z"}"#, [:])
        }
        try await h.chat.editMessage(space, message: "spaces/OLD/messages/own", text: "fixed <users/2>")
        let request = try XCTUnwrap(h.net.requests.last)
        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(ChatStubTransport.query(request, "updateMask"), "text")
        let row = try XCTUnwrap(try ownRow(h))
        XCTAssertEqual(row.text, "fixed @Bo", "Google's copy")
        XCTAssertEqual(row.updated, ChatClient.parseTime("2026-12-01T12:00:00Z"))
        XCTAssertEqual(row.attachments?.map(\.ref), ["media/own-1"], "the files stay")
        let shown = try await h.db.read { try ChatStore.messages($0, accountId: Self.account, space: "spaces/OLD") }
        XCTAssertEqual(shown.first { $0.id == "spaces/OLD/messages/own" }?.edited, true)
    }

    @MainActor
    func testEditFailureChangesNothingAndA429BacksOff() async throws {
        let h = try fullHarness()
        try h.seedSpace()
        try insertOwn(h)
        h.net.respond = { _, _ in (403, #"{"error":{"status":"PERMISSION_DENIED"}}"#, [:]) }
        await assertError(.http(403, reason: "PERMISSION_DENIED")) {
            try await h.chat.editMessage(self.space, message: "spaces/OLD/messages/own", text: "x")
        }
        h.net.respond = { _, _ in (429, #"{"error":{"status":"RESOURCE_EXHAUSTED"}}"#, ["Retry-After": "30"]) }
        await assertError(.rateLimited(retryAfter: 30)) {
            try await h.chat.deleteMessage(self.space, message: "spaces/OLD/messages/own")
        }
        XCTAssertTrue(h.chat.isPaused(Self.account))
        let sent = h.net.requests.count
        await assertError(.rateLimited(retryAfter: nil)) {
            try await h.chat.deleteMessage(self.space, message: "spaces/OLD/messages/own")
        }
        XCTAssertEqual(h.net.requests.count, sent, "nothing sent while backing off")
        let row = try ownRow(h)
        XCTAssertEqual(row?.text, "mine https://example.com/page")
        XCTAssertNil(row?.updated)
    }

    // MARK: - Delete

    @MainActor
    func testDeleteRemovesTheRowImagesPreviewsAndCopies() async throws {
        let h = try fullHarness()
        try h.seedSpace()
        try insertOwn(h)
        let page = try XCTUnwrap(ChatLinkPreviews.normalized("https://example.com/page"))
        try await h.db.write { db in
            try ChatImageRecord(accountId: Self.account, messageName: "spaces/OLD/messages/own", ref: "media/own-1",
                                mimeType: "image/png", byteCount: 3, storedAt: ChatConnectTests.clock,
                                data: Data([1, 2, 3])).insert(db)
            try ChatLinkPreviewRecord(accountId: Self.account, url: page, fetchedAt: ChatConnectTests.clock,
                                      title: "Page", siteName: nil, summary: nil, imageData: nil,
                                      byteCount: 4).insert(db)
        }
        let copy = AttachmentCache.chatDirectory(accountId: Self.account, message: "spaces/OLD/messages/own",
                                                 ref: "media/own-1")
        let kept = AttachmentCache.chatDirectory(accountId: Self.account, message: "spaces/OLD/messages/1",
                                                 ref: "media/own-1")
        addTeardownBlock { AttachmentCache.removeChat(accountId: Self.account) }
        for dir in [copy, kept] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: dir.appendingPathComponent("file.png"))
        }
        h.net.respond = { _, _ in (200, "{}", [:]) }

        try await h.chat.deleteMessage(space, message: "spaces/OLD/messages/own")
        XCTAssertEqual(h.net.requests.last?.httpMethod, "DELETE")
        XCTAssertEqual(h.net.requests.last?.url?.path, "/v1/spaces/OLD/messages/own")
        XCTAssertEqual(try h.count("googleChatMessage"), 1, "Bo's stays")
        XCTAssertEqual(try h.count("googleChatImage"), 0)
        XCTAssertEqual(try h.count("googleChatLinkPreview"), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path), "another message's copy stays")
    }

    /// Already gone on Google: gone here too.
    @MainActor
    func testDeleteOfAMessageGoogleNoLongerHasRemovesIt() async throws {
        let h = try fullHarness()
        try h.seedSpace()
        try insertOwn(h)
        h.net.respond = { _, _ in (404, #"{"error":{"status":"NOT_FOUND"}}"#, [:]) }
        try await h.chat.deleteMessage(space, message: "spaces/OLD/messages/own")
        XCTAssertEqual(try h.count("googleChatMessage"), 1)
    }

    @MainActor
    func testDeleteFailureKeepsTheRow() async throws {
        let h = try fullHarness()
        try h.seedSpace()
        try insertOwn(h)
        h.net.respond = { _, _ in (500, "{}", [:]) }
        await assertError(.http(500, reason: nil)) {
            try await h.chat.deleteMessage(self.space, message: "spaces/OLD/messages/own")
        }
        XCTAssertEqual(try h.count("googleChatMessage"), 2)
    }

    // MARK: - Panel (demo)

    private let ada = ChatDemo.account + "|spaces/demoAda"
    private let bo = ChatDemo.account + "|spaces/demoBo"

    @MainActor
    func testOnlyOwnSentMessagesOfferEditAndDelete() throws {
        let shell = ChatShell(demo: true)
        let messages = try XCTUnwrap(shell.messages[ada])
        let own = try XCTUnwrap(messages.first { $0.id == "a1" })
        XCTAssertTrue(shell.canEdit(own, in: ada) && shell.canDelete(own, in: ada))
        for other in messages where !other.isOwn {
            XCTAssertFalse(shell.canEdit(other, in: ada), other.id)
            XCTAssertFalse(shell.canDelete(other, in: ada), other.id)
        }
        var sending = own
        sending.state = .sending
        XCTAssertFalse(shell.canEdit(sending, in: ada) || shell.canDelete(sending, in: ada))
        var chips = own
        chips.richLinks = [ChatRichLink(kind: .drive, uri: "https://docs.google.com/x")]
        XCTAssertFalse(shell.canEdit(chips, in: ada), "its links are not in the cached text")
        XCTAssertTrue(shell.canDelete(chips, in: ada))
        XCTAssertFalse(ChatShell(demo: false).canChangeOwn(ada), "no account, no way")
    }

    @MainActor
    func testEditSavesShowsEditedAndKeepsFormatting() async throws {
        let net = ChatShellTests.FlakyTransport()
        let shell = ChatShell(demo: true, demoTransport: net.transport)
        let own = try XCTUnwrap(shell.messages[ada]?.first { $0.id == "a1" })
        shell.startEdit(own, in: ada)
        XCTAssertEqual(shell.editing, .init(spaceId: ada, messageId: "a1"))
        XCTAssertEqual(shell.drafts[ChatShell.editKey(ada)], own.text)
        shell.drafts[ChatShell.editKey(ada)] = "Could you send the *final* report?"
        await shell.saveEdit()
        XCTAssertNil(shell.editing)
        let shown = try XCTUnwrap(shell.messages[ada]?.first { $0.id == "a1" })
        XCTAssertEqual(shown.text, "Could you send the *final* report?")
        XCTAssertTrue(shown.edited)
        let patch = try XCTUnwrap(net.requests.last)
        XCTAssertEqual(patch.httpMethod, "PATCH")
        XCTAssertEqual(patch.url?.path, "/v1/spaces/demoAda/messages/a1")
        XCTAssertNil(shell.drafts[ChatShell.editKey(ada)])
        XCTAssertNil(shell.drafts[ada], "the compose box's draft is untouched")
    }

    @MainActor
    func testEditFailureRestoresTheOriginalWithANotice() async throws {
        let net = ChatShellTests.FlakyTransport()
        let shell = ChatShell(demo: true, demoTransport: net.transport)
        shell.openedId = ada
        let own = try XCTUnwrap(shell.messages[ada]?.first { $0.id == "a1" })
        shell.startEdit(own, in: ada)
        shell.drafts[ChatShell.editKey(ada)] = "changed"
        net.failing = true
        await shell.saveEdit()
        let shown = try XCTUnwrap(shell.messages[ada]?.first { $0.id == "a1" })
        XCTAssertEqual(shown.text, own.text, "the original is back")
        XCTAssertFalse(shown.edited)
        XCTAssertEqual(shell.reactionNotice[ada], "Couldn't edit the message. Try again.")
        XCTAssertEqual(shell.editing, .init(spaceId: ada, messageId: "a1"), "what was typed is not lost")
        XCTAssertEqual(shell.drafts[ChatShell.editKey(ada)], "changed")

        shell.cancelEdit()
        XCTAssertNil(shell.editing)
        XCTAssertNil(shell.drafts[ChatShell.editKey(ada)])
    }

    @MainActor
    func testDeleteRemovesTheRowAndFailureBringsItBack() async throws {
        let net = ChatShellTests.FlakyTransport()
        let shell = ChatShell(demo: true, demoTransport: net.transport)
        let own = try XCTUnwrap(shell.messages[bo]?.first { $0.id == "b2" })
        net.failing = true
        await shell.delete(own, in: bo)
        XCTAssertTrue(shell.messages[bo]?.contains { $0.id == "b2" } ?? false, "back after a failure")
        XCTAssertEqual(shell.reactionNotice[bo], "Couldn't delete the message. Try again.")

        net.failing = false
        await shell.delete(own, in: bo)
        XCTAssertFalse(shell.messages[bo]?.contains { $0.id == "b2" } ?? true)
        XCTAssertEqual(net.requests.last?.httpMethod, "DELETE")
        XCTAssertEqual(net.requests.last?.url?.path, "/v1/spaces/demoBo/messages/b2")
        XCTAssertTrue(shell.deletedIds.isEmpty)

        let others = try XCTUnwrap(shell.messages[bo]?.first { $0.id == "b1" })
        let sent = net.requests.count
        await shell.delete(others, in: bo)
        XCTAssertEqual(net.requests.count, sent, "never someone else's")
        XCTAssertTrue(shell.messages[bo]?.contains { $0.id == "b1" } ?? false)
    }

    @MainActor
    func testUpArrowInAnEmptyBoxEditsTheLastOwnMessage() {
        XCTAssertEqual(ChatPanelKeys.route(keyCode: ChatPanelKeys.up, shift: false, panelShown: true,
                                           panelHasFocus: true, editingText: true, composeEmpty: true), .editLast)
        XCTAssertEqual(ChatPanelKeys.route(keyCode: ChatPanelKeys.up, shift: false, panelShown: true,
                                           panelHasFocus: true, editingText: true, composeEmpty: false), .panel)
        XCTAssertEqual(ChatPanelKeys.route(keyCode: ChatPanelKeys.up, shift: false, panelShown: true,
                                           panelHasFocus: true, editingText: true, mentionOpen: true,
                                           composeEmpty: true), .mentionMove(-1))
        let shell = ChatShell(demo: true)
        shell.editLast(bo)
        XCTAssertEqual(shell.editing, .init(spaceId: bo, messageId: "b2"))
        let trip = ChatDemo.account + "|spaces/demoTrip"
        shell.cancelEdit()
        shell.editLast(trip)
        XCTAssertNil(shell.editing, "no own message there")
    }

    /// From the message's own mentions: whom each names, whoever is cached.
    func testEditableTextTakesItsMentionsFromTheMessage() throws {
        let ann1 = ChatMember(user: "users/1", name: "Ann"), ann2 = ChatMember(user: "users/2", name: "Ann")
        let picks: [ChatCompose.Pick] = [.init(token: "@Ann", user: "users/2"), .init(token: "@Zoe", user: "users/9")]
        let shown = try XCTUnwrap(ChatCompose.editable("Hi @Ann and @Zoe, mail@x.com", mentions: picks,
                                                       members: [ann1, ann2]))
        XCTAssertEqual(shown.picks, picks, "two Anns: the one mentioned; Zoe is not cached")
        XCTAssertEqual(ChatCompose.wire(shown.draft, picks: shown.picks), "Hi <users/2> and <users/9>, mail@x.com")

        let plain = try XCTUnwrap(ChatCompose.editable("ask @Ann", mentions: [], members: [ann1]))
        XCTAssertEqual(plain.picks, [], "a plain @Ann never mentioned stays text")
        XCTAssertEqual(ChatCompose.wire(plain.draft, picks: plain.picks), "ask @Ann")
        XCTAssertNil(ChatCompose.editable("@Ann and @Ann", mentions: [.init(token: "@Ann", user: "users/1")],
                                          members: []), "which @Ann is the mention cannot be told")
    }

    /// Rows cached before the mentions were kept: by members' names, only
    /// where each "@" names one cached person.
    func testEditableTextFallsBackToMembersOnlyWhenUnambiguous() throws {
        let ada = ChatMember(user: "users/1", name: "Ada Lovelace"), al = ChatMember(user: "users/2", name: "Ada")
        let shown = try XCTUnwrap(ChatCompose.editable("Hi @Ada Lovelace and @Ada", mentions: nil,
                                                       members: [al, ada]))
        XCTAssertEqual(shown.picks, [.init(token: "@Ada Lovelace", user: "users/1"), .init(token: "@Ada", user: "users/2")])
        XCTAssertEqual(ChatCompose.editable("no mentions", mentions: nil, members: [])?.picks, [])
        let twin = ChatMember(user: "users/3", name: "Ada")
        XCTAssertNil(ChatCompose.editable("Hi @Ada", mentions: nil, members: [al, twin]), "two people named Ada")
        XCTAssertNil(ChatCompose.editable("Hi @Zoe", mentions: nil, members: [al]), "not in the member cache")
    }

    /// Google's USER_MENTION ranges are UTF-16 units into the text.
    func testStoredMentionsComeFromGooglesAnnotations() throws {
        let json = #"""
        {"name":"spaces/OLD/messages/m","text":"👋 @Ann and @Bo","annotations":[
          {"type":"USER_MENTION","startIndex":12,"length":3,"userMention":{"user":{"name":"users/2"}}},
          {"type":"USER_MENTION","startIndex":3,"length":4,"userMention":{"user":{"name":"users/1"}}},
          {"type":"RICH_LINK","startIndex":0,"length":2}]}
        """#
        let message = try JSONDecoder().decode(GChatMessage.self, from: Data(json.utf8))
        XCTAssertEqual(ChatStore.mentions(message, text: message.text ?? ""),
                       [.init(token: "@Ann", user: "users/1"), .init(token: "@Bo", user: "users/2")])
        XCTAssertNil(ChatStore.mentions(message, text: "no at sign"))
    }

    // MARK: - Races and refusals

    /// A list read that started before an edit or a delete never writes
    /// back the old text, nor the deleted row.
    @MainActor
    func testAStaleListNeverUndoesAnEditOrADelete() async throws {
        for deleting in [false, true] {
            let h = try fullHarness()
            try h.seedSpace()
            try insertOwn(h)
            let list = #"""
            {"messages":[
              {"name":"spaces/OLD/messages/1","sender":{"name":"users/2"},"createTime":"2026-12-01T09:00:00Z","text":"cached"},
              {"name":"spaces/OLD/messages/own","sender":{"name":"users/1"},"createTime":"2026-12-01T09:01:00Z","text":"mine https://example.com/page"}]}
            """#
            h.net.respond = { request, _ in
                switch request.httpMethod {
                case "GET": return (200, list, [:])
                case "PATCH": return (200, #"{"name":"spaces/OLD/messages/own","text":"fixed"}"#, [:])
                default: return (200, "{}", [:])
                }
            }
            let space = space
            h.net.onRequest = { [h] request in
                guard request.httpMethod == "GET", request.url!.path == "/v1/spaces/OLD/messages" else { return }
                h.net.onRequest = nil
                if deleting {
                    try? await h.chat.deleteMessage(space, message: "spaces/OLD/messages/own")
                } else {
                    try? await h.chat.editMessage(space, message: "spaces/OLD/messages/own", text: "fixed")
                }
            }
            await h.chat.refreshOpen(space)
            XCTAssertTrue(h.net.requests.contains { $0.httpMethod == (deleting ? "DELETE" : "PATCH") })
            if deleting {
                XCTAssertNil(try ownRow(h), "not brought back")
            } else {
                XCTAssertEqual(try ownRow(h)?.text, "fixed", "not the old text")
            }
        }
    }

    /// A file copy written while its message is deleted is not kept.
    @MainActor
    func testAFileCopyRacingADeleteIsNotKept() async throws {
        let h = try fullHarness()
        try h.seedSpace()
        try insertOwn(h)
        addTeardownBlock { AttachmentCache.removeChat(accountId: Self.account) }
        let file = ChatAttachment(kind: .file, name: "a.txt", contentType: "text/plain", ref: "media/own-2")
        h.net.respond = { request, _ in request.httpMethod == "GET" ? (200, "data", [:]) : (200, "{}", [:]) }
        let space = space
        h.net.onRequest = { [h] request in
            guard request.url!.path.hasPrefix("/v1/media/") else { return }
            h.net.onRequest = nil
            try? await h.chat.deleteMessage(space, message: "spaces/OLD/messages/own")
        }
        do {
            _ = try await h.chat.file(space, message: "spaces/OLD/messages/own", attachment: file)
            XCTFail("the copy is refused")
        } catch {}
        let dir = AttachmentCache.chatDirectory(accountId: Self.account, message: "spaces/OLD/messages/own",
                                                ref: "media/own-2")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }

    /// Google keeps a message that has replies: the row comes back and the
    /// notice says why, with no "Try again".
    @MainActor
    func testDeletingAMessageWithRepliesSaysWhy() async throws {
        let h = try fullHarness()
        try h.seedSpace()
        try insertOwn(h)
        h.chat.noteGrant(ChatGrant(scopes: Set(ChatScope.consent)), accountId: Self.account)
        await h.chat.reload()
        let id = Self.account + "|spaces/OLD"
        let shell = ChatShell(demo: false, integration: h.chat)
        let own = ChatMessageItem(id: "spaces/OLD/messages/own", senderName: "You", isOwn: true,
                                  created: ChatConnectTests.clock, text: "mine")
        h.chat.messages[id] = [own]
        h.net.respond = { _, _ in
            (400, #"{"error":{"code":400,"status":"FAILED_PRECONDITION"}}"#, [:])
        }
        await shell.delete(own, in: id)
        XCTAssertEqual(h.net.requests.last?.httpMethod, "DELETE")
        XCTAssertEqual(shell.reactionNotice[id], "Messages with replies can't be deleted.")
        XCTAssertTrue(shell.messages[id]?.contains { $0.id == own.id } ?? false)
        XCTAssertNotNil(try ownRow(h))
    }

    /// Saving what was there sends nothing, mentions included.
    @MainActor
    func testUnchangedSaveWithAMentionSendsNothing() async throws {
        let h = try fullHarness()
        try h.seedSpace()
        h.chat.noteGrant(ChatGrant(scopes: Set(ChatScope.consent)), accountId: Self.account)
        await h.chat.reload()
        let id = Self.account + "|spaces/OLD"
        let shell = ChatShell(demo: false, integration: h.chat)
        let own = ChatMessageItem(id: "spaces/OLD/messages/own", senderName: "You", isOwn: true,
                                  created: ChatConnectTests.clock, text: "Thanks @Ada",
                                  mentions: [.init(token: "@Ada", user: "users/2")])
        h.chat.messages[id] = [own]
        shell.startEdit(own, in: id)
        XCTAssertEqual(shell.mentionPicks[ChatShell.editKey(id)], own.mentions)
        let sent = h.net.requests.count
        await shell.saveEdit()
        XCTAssertNil(shell.editing)
        XCTAssertEqual(h.net.requests.count, sent, "no PATCH")
        XCTAssertEqual(shell.messages[id]?.first?.edited, false, "no Edited")
    }

    // MARK: - Helpers

    @MainActor
    private func fullHarness(userName: String? = "users/1") throws -> ChatConnectTests.Harness {
        let h = try ChatConnectTests.Harness()
        h.grantedScope = ChatScope.consent.joined(separator: " ")
        try h.connectedAccount(userName: userName)
        return h
    }

    @MainActor
    private func ownRow(_ h: ChatConnectTests.Harness) throws -> ChatMessageRecord? {
        try h.db.read {
            try ChatMessageRecord.fetchOne($0, key: ["accountId": Self.account, "name": "spaces/OLD/messages/own"])
        }
    }

    /// The user's own message, with an image and a link.
    @MainActor
    private func insertOwn(_ h: ChatConnectTests.Harness) throws {
        try h.db.write { db in
            var row = ChatMessageRecord(accountId: Self.account, spaceName: "spaces/OLD",
                                        name: "spaces/OLD/messages/own", senderName: "users/1",
                                        senderDisplayName: nil, created: ChatConnectTests.clock, updated: nil,
                                        text: "mine https://example.com/page", placeholder: nil,
                                        threadReply: false, mentionsMe: false)
            row.attachments = [ChatAttachment(kind: .image, name: "a.png", contentType: "image/png",
                                              ref: "media/own-1")]
            try row.insert(db)
        }
    }

    private func client(_ net: ChatStubTransport, grant: [String]) -> ChatClient {
        let tokens = ChatTokenSource(accountId: Self.account, enabled: true,
                                     readRefreshToken: ChatStubKeychain().reader,
                                     refresh: { _ in ChatConnectTests.tokenResponse() })
        return ChatClient(grant: ChatGrant(scopes: Set(grant)), tokens: tokens, transport: net.transport)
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
}
