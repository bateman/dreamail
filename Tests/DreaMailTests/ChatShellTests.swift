import XCTest

/// Google Chat, PR 2 (`docs/chat-analysis.md` §21): markup parser, link
/// rule, text cleaning, key routing with the Chat panel, list order, badge,
/// panel geometry, and Send through the demo's fake transport. No network.
@MainActor
final class ChatShellTests: XCTestCase {

    // MARK: - Markup parser

    private func inlines(_ text: String, _ syntax: ChatMarkup.Syntax = .chat) -> [ChatMarkup.Inline] {
        guard case .paragraph(let inlines)? = ChatMarkup.parse(text, syntax: syntax).first else {
            XCTFail("no paragraph for \(text)")
            return []
        }
        return inlines
    }

    func testChatSyntaxStyles() {
        XCTAssertEqual(inlines("a *bold* b"), [.text("a ", []), .text("bold", .bold), .text(" b", [])])
        XCTAssertEqual(inlines("_it_"), [.text("it", .italic)])
        XCTAssertEqual(inlines("~gone~"), [.text("gone", .strike)])
        XCTAssertEqual(inlines("`*x*`"), [.text("*x*", .code)], "code is literal inside")
        XCTAssertEqual(inlines("*_both_*"), [.text("both", [.bold, .italic])])
    }

    func testUnmatchedOrSpacedDelimitersStayLiteral() {
        XCTAssertEqual(inlines("2 * 3 = 6"), [.text("2 * 3 = 6", [])])
        XCTAssertEqual(inlines("*open"), [.text("*open", [])])
        XCTAssertEqual(inlines("a * not bold *x"), [.text("a * not bold *x", [])])
    }

    func testMarkdownSyntax() {
        XCTAssertEqual(inlines("**b** *i* ~~s~~", .markdown),
                       [.text("b", .bold), .text(" ", []), .text("i", .italic), .text(" ", []),
                        .text("s", .strike)])
        guard case .link(let link)? = inlines("[report](https://docs.example.com/r)", .markdown).first else {
            return XCTFail("no link")
        }
        XCTAssertEqual(link.text, "report")
        XCTAssertEqual(link.host, "docs.example.com")
    }

    func testBlocks() {
        let blocks = ChatMarkup.parse("intro\n* one\n- two\n```\nlet x = 1\n```\nend")
        XCTAssertEqual(blocks, [
            .paragraph([.text("intro", [])]),
            .bullet([.text("one", [])]),
            .bullet([.text("two", [])]),
            .code("let x = 1"),
            .paragraph([.text("end", [])]),
        ])
        XCTAssertEqual(ChatMarkup.parse("```inline```"), [.code("inline")])
        XCTAssertEqual(ChatMarkup.parse("```\nnever closed"),
                       [.paragraph([.text("```\nnever closed", [])])])
    }

    func testMentionNeverShowsTheRawId() {
        XCTAssertEqual(inlines("hi <users/123>"), [.text("hi ", []), .mention("@someone")])
        let named = ChatMarkup.parse("<users/123>", name: { $0 == "123" ? "Ada" : nil })
        XCTAssertEqual(named, [.paragraph([.mention("@Ada")])])
    }

    func testAdversarialInputIsBoundedAndLinear() {
        // Each input within the 32,000-scalar body bound, so all of it is parsed.
        let inputs: [(String, ChatMarkup.Syntax)] = [
            (String(repeating: "*_~", count: 5_000) + "x" + String(repeating: "~_*", count: 5_000), .chat),
            (String(repeating: "*a ", count: 10_000), .chat),
            (String(repeating: "<", count: 16_000) + ">", .chat),
            (String(repeating: "<a", count: 15_000) + ">", .chat),
            (String(repeating: "[", count: 16_000) + "](x)", .markdown),
            (String(repeating: "[a](", count: 7_000) + ")", .markdown),
            (String(repeating: "[a](b ", count: 5_000) + ")", .markdown),
        ]
        for (text, syntax) in inputs {
            XCTAssertLessThanOrEqual(text.unicodeScalars.count, ChatText.messageLimit)
            let start = Date()
            _ = ChatMarkup.parse(text, syntax: syntax)
            XCTAssertLessThan(Date().timeIntervalSince(start), 2,
                              "the parser must stay linear (\(text.prefix(8))…)")
        }
    }

    func testNestedStylesStack() {
        XCTAssertEqual(inlines("*_~`x`~_*"), [.text("x", [.bold, .italic, .strike, .code])])
    }

    func testLinkSpanIsBounded() {
        let long = "<https://example.com/" + String(repeating: "a", count: ChatMarkup.maxLinkSpan) + ">"
        XCTAssertEqual(inlines(long).count, 1)
        guard case .text? = inlines(long).first else { return XCTFail("an over-long link stays text") }
    }

    func testLinkCountIsBounded() {
        let text = String(repeating: "<https://a.example.com|a> ", count: ChatMarkup.maxLinks + 5)
        let links = inlines(text).filter { if case .link = $0 { return true } else { return false } }
        XCTAssertEqual(links.count, ChatMarkup.maxLinks)
    }

    // MARK: - Link rule

    func testLinkShowsTextAndRealHost() throws {
        let link = try XCTUnwrap(ChatLinkRule.display(url: "https://docs.example.com/report", text: "report"))
        XCTAssertEqual(link.text, "report")
        XCTAssertEqual(link.host, "docs.example.com")
        XCTAssertEqual(link.url.absoluteString, "https://docs.example.com/report")
        // In a message: "<url|text>" becomes the same link.
        XCTAssertEqual(inlines("<https://docs.example.com/report|report>"), [.link(link)])
    }

    func testHostComesFromTheURLWithoutUserinfo() throws {
        let link = try XCTUnwrap(ChatLinkRule.display(url: "https://a.example.com@b.example.com/x",
                                                      text: "click"))
        XCTAssertEqual(link.host, "b.example.com")
    }

    func testTextThatLooksLikeAnAddressShowsTheDestination() throws {
        for text in ["paypal.com", "https://bank.example.com", "www.example.org/login", "a@b.example", ""] {
            let link = try XCTUnwrap(ChatLinkRule.display(url: "https://evil.example.net/", text: text))
            XCTAssertEqual(link.text, "https://evil.example.net/", text)
            XCTAssertNil(link.host, text)
        }
    }

    func testABareLinkShowsItsParsedDestinationNeverTheRawURL() throws {
        // The user-info part ("paypal.com@") is never shown.
        let userinfo = try XCTUnwrap(ChatLinkRule.display(url: "https://paypal.com@evil.example.net/login",
                                                          text: nil))
        XCTAssertEqual(userinfo.text, "https://evil.example.net/login")
        XCTAssertEqual(inlines("<https://paypal.com@evil.example.net/login>"), [.link(userinfo)])
        // A long user-info part cannot push the host out of a truncated text.
        let padded = "https://accounts.example.com:" + String(repeating: "A", count: 1_900) + "@evil.example.net/"
        XCTAssertEqual(ChatLinkRule.display(url: padded, text: "accounts.example.com")?.text,
                       "https://evil.example.net/")
        // A look-alike Unicode host is shown in punycode, or is no link at all.
        if let idn = ChatLinkRule.display(url: "https://p\u{0430}ypal.com/", text: nil) {
            XCTAssertTrue(idn.text.hasPrefix("https://xn--"), idn.text)
        }
        XCTAssertEqual(ChatLinkRule.display(url: "https://example.com:8443/a", text: nil)?.text,
                       "https://example.com:8443/a")
    }

    func testMessageTooltipListsTheFullURLs() {
        let blocks = ChatMarkup.parse("see <https://docs.example.com/r?x=1|report>")
        XCTAssertEqual(ChatMarkup.linkURLs(blocks), ["https://docs.example.com/r?x=1"])
    }

    func testOnlyWebAndMailSchemesAreLinks() {
        for url in ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,x", "ftp://example.com",
                    "https:///nohost"] {
            XCTAssertNil(ChatLinkRule.display(url: url, text: "x"), url)
        }
        XCTAssertEqual(inlines("<javascript:alert(1)|x>"), [.text("<javascript:alert(1)|x>", [])])
        XCTAssertNotNil(ChatLinkRule.display(url: "mailto:ada@example.com", text: "Ada"))
    }

    func testIDNHostsShowInPunycode() throws {
        XCTAssertEqual(Punycode.encode("bücher"), "bcher-kva")
        XCTAssertEqual(ChatLinkRule.asciiHost("bücher.example"), "xn--bcher-kva.example")
        // Cyrillic "а" in a look-alike of example.com.
        let host = try XCTUnwrap(ChatLinkRule.asciiHost("ex\u{0430}mple.com"))
        XCTAssertTrue(host.hasPrefix("xn--"), host)
    }

    // MARK: - Text cleaning

    func testBidiAndInvisibleCharactersAreStripped() {
        let dirty = "Ada\u{202E}moc.elpmaxe\u{202C}\u{200B}\u{200E}\u{2066}x\u{2069}\u{061C}\u{FEFF}\u{0007}"
        XCTAssertEqual(ChatText.line(dirty), "Adamoc.elpmaxex")
        XCTAssertEqual(ChatText.body("one\r\ntwo\u{200F}"), "one\ntwo")
        XCTAssertEqual(ChatText.line("a\nb\tc"), "a b c")
        // Characters that can hide or fake a name, on single lines too.
        XCTAssertEqual(ChatText.line("A\u{2060}d\u{2064}a\u{E0041}\u{3164}\u{115F}"), "Ada")
        // The zero-width joiner stays: emoji sequences need it.
        XCTAssertEqual(ChatText.line("👩\u{200D}💻"), "👩\u{200D}💻")
        XCTAssertEqual(inlines("*bo\u{202E}ld*"), [.text("bold", .bold)])
    }

    // MARK: - Keys

    func testKeysGoToMailUnlessTheFocusIsInThePanel() {
        for code: UInt16 in [14, 38, 40, 36, 53, 125] {   // e, j, k, Return, Esc, ↓
            XCTAssertEqual(ChatPanelKeys.route(keyCode: code, shift: false, panelShown: false,
                                               panelHasFocus: false, editingText: false), .mail)
            XCTAssertEqual(ChatPanelKeys.route(keyCode: code, shift: false, panelShown: true,
                                               panelHasFocus: false, editingText: false), .mail)
        }
    }

    func testNoMailShortcutFiresInThePanel() {
        // e (archive), # (delete), r (reply), j, k, Return: the panel's.
        for code: UInt16 in [14, 20, 15, 38, 40, 36] {
            XCTAssertEqual(ChatPanelKeys.route(keyCode: code, shift: false, panelShown: true,
                                               panelHasFocus: true, editingText: false), .panel)
        }
    }

    func testEscapeAndReturnInThePanel() {
        XCTAssertEqual(ChatPanelKeys.route(keyCode: 53, shift: false, panelShown: true,
                                           panelHasFocus: true, editingText: false), .closePanel)
        XCTAssertEqual(ChatPanelKeys.route(keyCode: 53, shift: false, panelShown: true,
                                           panelHasFocus: true, editingText: true), .leaveCompose)
        XCTAssertEqual(ChatPanelKeys.route(keyCode: 36, shift: true, panelShown: true,
                                           panelHasFocus: true, editingText: true), .newLine)
        XCTAssertEqual(ChatPanelKeys.route(keyCode: 36, shift: false, panelShown: true,
                                           panelHasFocus: true, editingText: true), .panel)
    }

    // MARK: - List, badge, rail

    func testListOrderLeavesOutAppDMsAndPutsNeverUsedLast() {
        let listed = ChatSpaceOrder.listed(ChatDemo.spaces(now: Date()).filter {
            $0.accountId == ChatDemo.account
        })
        XCTAssertFalse(listed.contains { $0.isBotDm })
        XCTAssertEqual(listed.map(\.name), ["spaces/demoAda", "spaces/demoGarden", "spaces/demoBo", "spaces/demoCy",
                                            "spaces/demoTrip", "spaces/demoBooks", "spaces/demoFay"])
    }

    func testBadge() {
        func space(_ kind: ChatSpaceKind, unread: Bool, mentioned: Bool = false,
                   bot: Bool = false) -> ChatSpaceItem {
            ChatSpaceItem(accountId: "a", name: "spaces/\(UUID().uuidString)", kind: kind,
                          displayName: "x", lastActive: Date(), unread: unread,
                          mentioned: mentioned, isBotDm: bot)
        }
        XCTAssertEqual(ChatBadge.value([]), .none)
        XCTAssertEqual(ChatBadge.value([space(.space, unread: true)]), .dot)
        XCTAssertEqual(ChatBadge.value([space(.directMessage, unread: true, bot: true)]), .none)
        XCTAssertEqual(ChatBadge.value([space(.directMessage, unread: true), space(.groupChat, unread: true),
                                        space(.space, unread: true, mentioned: true),
                                        space(.space, unread: true), space(.directMessage, unread: false)]),
                       .count(3))
        let shell = ChatShell(demo: true)
        let both = [ChatDemo.account, ChatDemo.secondAccount]
        XCTAssertEqual(shell.badge(scope: ChatDemo.account, accounts: both), .count(2),
                       "Ada's DM and the mention")
        XCTAssertEqual(shell.badge(scope: nil, accounts: both), .count(3))
        XCTAssertEqual(shell.badge(scope: nil, accounts: [ChatDemo.account]), .count(2),
                       "an account the app does not have counts nothing")
        XCTAssertFalse(shell.listed(scope: nil, accounts: [ChatDemo.account])
            .contains { $0.accountId == ChatDemo.secondAccount })
        shell.open(ChatDemo.account + "|spaces/demoAda")
        XCTAssertEqual(shell.badge(scope: ChatDemo.account, accounts: both), .count(1))
    }

    func testRailButtonNeedsTheSwitchAndAPersonalAccountOrTheDemo() {
        XCTAssertFalse(ChatShell.railShown(enabled: false, demo: true, accountIds: ["a@gmail.com"]))
        XCTAssertFalse(ChatShell.railShown(enabled: true, demo: false, accountIds: ["a@example.com"]))
        XCTAssertTrue(ChatShell.railShown(enabled: true, demo: false, accountIds: ["a@example.com", "b@gmail.com"]))
        XCTAssertTrue(ChatShell.railShown(enabled: true, demo: true, accountIds: []))
    }

    func testDemoUsesExampleDomainsOnly() {
        for space in ChatDemo.spaces(now: Date()) {
            XCTAssertTrue(space.accountId.hasSuffix("@example.com"), space.accountId)
        }
        XCTAssertNil(ChatShell(demo: false).transport, "no transport outside the demo in PR 2")
        XCTAssertTrue(ChatShell(demo: false).spaces.isEmpty)
    }

    func testOpenInGoogleChatURLIsBuiltFromTheId() {
        XCTAssertEqual(ChatShell.webURL(spaceName: "spaces/AAAA_b-1", kind: .space)?.absoluteString,
                       "https://chat.google.com/room/AAAA_b-1")
        XCTAssertEqual(ChatShell.webURL(spaceName: "spaces/AB", kind: .directMessage)?.absoluteString,
                       "https://chat.google.com/dm/AB")
        for bad in ["spaces/", "spaces/a/../b", "spaces/a@evil.example", "rooms/a", "spaces/a?x=1"] {
            XCTAssertNil(ChatShell.webURL(spaceName: bad, kind: .space), bad)
        }
    }

    // MARK: - Sending

    /// A demo transport that fails while `failing`, and records requests.
    final class FlakyTransport: @unchecked Sendable {
        private let lock = NSLock()
        private var _failing = false
        private var _requests: [URLRequest] = []
        var failing: Bool {
            get { lock.lock(); defer { lock.unlock() }; return _failing }
            set { lock.lock(); _failing = newValue; lock.unlock() }
        }
        var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return _requests }
        var transport: ChatTransport {
            ChatTransport { [self] request in
                let fail = lock.withLock { _requests.append(request); return _failing }
                if fail { throw URLError(.notConnectedToInternet) }
                return try await ChatDemo.transport.data(request)
            }
        }
    }

    private let ada = ChatDemo.account + "|spaces/demoAda"
    private let books = ChatDemo.account + "|spaces/demoBooks"

    func testSendShowsAtOnceAndFailureKeepsItWithRetry() async throws {
        let net = FlakyTransport()
        let shell = ChatShell(demo: true, demoTransport: net.transport)
        let before = shell.messages[ada]?.count ?? 0
        net.failing = true
        shell.drafts[ada] = "  Hello  "
        await shell.send(ada)
        XCTAssertNil(shell.drafts[ada], "the box empties at once")
        let failed = try XCTUnwrap(shell.messages[ada]?.last)
        XCTAssertEqual(shell.messages[ada]?.count, before + 1)
        XCTAssertEqual(failed.text, "Hello")
        XCTAssertEqual(failed.state, .failed, "kept, marked as not sent")
        XCTAssertTrue(failed.isOwn)

        net.failing = false
        await shell.retry(ada, messageId: failed.id)
        let sent = try XCTUnwrap(shell.messages[ada]?.last)
        XCTAssertEqual(sent.state, .sent)
        XCTAssertEqual(sent.id, "spaces/demoAda/messages/" + failed.id, "Google's name replaces the client id")
        XCTAssertEqual(shell.messages[ada]?.count, before + 1, "retried, not duplicated")
        let ids = net.requests.compactMap { ChatStubTransport.query($0, "messageId") }
        XCTAssertEqual(ids, [failed.id, failed.id], "a retry reuses the message id")
        let requestIds = net.requests.compactMap { ChatStubTransport.query($0, "requestId") }
        XCTAssertEqual(requestIds, [failed.id, failed.id],
                       "and the request id: Google returns a message it already has")
        XCTAssertEqual(shell.space(ada)?.preview, "You: Hello")
    }

    func testEmptyOrTooLongIsNotSent() async {
        let net = FlakyTransport()
        let shell = ChatShell(demo: true, demoTransport: net.transport)
        shell.drafts[ada] = " \n "
        await shell.send(ada)
        shell.drafts[ada] = String(repeating: "a", count: ChatShell.maxBytes + 1)
        await shell.send(ada)
        XCTAssertTrue(net.requests.isEmpty)
    }

    /// Reply quotes the message; in a named space the reply goes in its
    /// thread, in a DM it is a new message.
    func testReplyQuotesAndAnswersInTheThreadOfANamedSpace() async throws {
        let net = FlakyTransport()
        let shell = ChatShell(demo: true, demoTransport: net.transport)
        let vote = try XCTUnwrap(shell.messages[books]?.first { $0.id == "k1" })
        shell.drafts[books] = "agreed"
        shell.reply(to: vote, in: books)
        XCTAssertEqual(shell.drafts[books], "> Vote for the next title\nagreed")
        XCTAssertEqual(shell.replyThread[books], "spaces/demoBooks/threads/k1")
        await shell.send(books)
        let request = try XCTUnwrap(net.requests.last)
        XCTAssertEqual(ChatStubTransport.query(request, "messageReplyOption"), "REPLY_MESSAGE_FALLBACK_TO_NEW_THREAD")
        let body = try XCTUnwrap(request.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(body["thread"] as? [String: String], ["name": "spaces/demoBooks/threads/k1"])
        XCTAssertNil(shell.replyThread[books], "the next message is a new one")

        let draft = try XCTUnwrap(shell.messages[ada]?.first { $0.id == "a1" })
        shell.reply(to: draft, in: ada)
        XCTAssertEqual(shell.drafts[ada], "> Could you send the report when it is ready?\n")
        XCTAssertNil(shell.replyThread[ada], "no thread outside named spaces")
        await shell.send(ada)
        XCTAssertNil(ChatStubTransport.query(try XCTUnwrap(net.requests.last), "messageReplyOption"))
    }

    /// Reply and Copy text keep each line: paragraphs, bullets and code
    /// each on their own quoted line.
    func testQuoteKeepsLineBreaks() {
        let shell = ChatShell(demo: true)
        let message = ChatMessageItem(id: "m", senderName: "Ada", isOwn: false, created: Date(),
                                      text: "First *line*\nsecond line\n* a bullet\n```\nx = 1\n```\nLast")
        shell.reply(to: message, in: ada)
        XCTAssertEqual(shell.drafts[ada],
                       "> First line\n> second line\n> a bullet\n> x = 1\n> Last\n")
        XCTAssertEqual(ChatMarkup.plain(ChatMarkup.parse("a\n* b\nc"), lines: true), "a\nb\nc")
        XCTAssertEqual(ChatMarkup.plain(ChatMarkup.parse("a\n* b")), "a b", "the one-line reading stays")
    }

    // MARK: - Reactions

    func testQuickReactionsAreTheMostUsedThenTheDefaults() {
        XCTAssertEqual(ChatReactions.quick(usage: [:]), ChatReactions.defaults)
        XCTAssertEqual(ChatReactions.quick(usage: ["🎉": 2]), ["🎉", "👍", "❤️"])
        XCTAssertEqual(ChatReactions.quick(usage: ["🎉": 2, "🙏": 5, "👍": 1, "😮": 2]), ["🙏", "🎉", "😮"],
                       "by count, ties in a fixed order")
        XCTAssertEqual(ChatReactions.quick(usage: ["❤️": 1, "x": 9, "🎉": 0]), ["❤️", "👍", "😂"],
                       "no default twice; not emoji and unused left out")
    }

    func testToggledAddsAndTakesOffTheUsersOwn() {
        let start = [ChatReaction(emoji: "👍", count: 2), ChatReaction(emoji: "🎉", count: 1, mine: true)]
        XCTAssertEqual(ChatReactions.toggled(start, "👍"),
                       [ChatReaction(emoji: "👍", count: 3, mine: true), ChatReaction(emoji: "🎉", count: 1, mine: true)])
        XCTAssertEqual(ChatReactions.toggled(start, "🎉"), [ChatReaction(emoji: "👍", count: 2)], "the last one goes")
        XCTAssertEqual(ChatReactions.toggled(start, "😂").last, ChatReaction(emoji: "😂", count: 1, mine: true))
        XCTAssertEqual(ChatReactions.toggled(ChatReactions.toggled(start, "👍"), "👍"), start)
    }

    func testFromListKeepsTheSummaryCountsWhenPagesFollow() {
        let list = [GChatReaction(name: nil, user: GChatUser(name: "users/1", displayName: nil, type: nil),
                                  emoji: GChatEmoji(unicode: "👍"))]
        let more = ChatReactions.fromList(list, more: true, summary: [ChatReaction(emoji: "👍", count: 250)],
                                          me: "users/1", names: [:])
        XCTAssertEqual(more.reactions, [ChatReaction(emoji: "👍", count: 250, mine: true)])
        XCTAssertEqual(ChatReactions.tooltip(names: more.names["👍"] ?? [], count: 250), "You and 249 others")
        let gone = ChatReactions.fromList([], more: false, summary: [ChatReaction(emoji: "👍", count: 1)],
                                          me: "users/1", names: [:])
        XCTAssertTrue(gone.reactions.isEmpty, "taken off since the last poll")
        XCTAssertEqual(ChatReactions.tooltip(names: ["Ada", "Bo"], count: 2), "Ada, Bo")
        XCTAssertEqual(ChatReactions.tooltip(names: [], count: 1), "1 person")
    }

    /// A reaction shows at once and goes through the fake transport;
    /// clicking the user's own takes it off.
    func testReactionToggleIsOptimisticAndCountsUsage() async throws {
        let net = FlakyTransport()
        let shell = ChatShell(demo: true, demoTransport: net.transport)
        let k1 = try XCTUnwrap(shell.messages[books]?.first { $0.id == "k1" })
        XCTAssertEqual(shell.reactions(of: k1), [ChatReaction(emoji: "👍", count: 3, mine: true),
                                                 ChatReaction(emoji: "🎉", count: 1)])
        XCTAssertEqual(shell.reactionTooltip(shell.reactions(of: k1)[0], of: k1), "You, Eli, Fay")

        await shell.toggleReaction("🎉", on: k1, in: books)
        XCTAssertEqual(shell.reactions(of: k1).last, ChatReaction(emoji: "🎉", count: 2, mine: true))
        XCTAssertEqual(shell.reactionTooltip(shell.reactions(of: k1).last!, of: k1), "You, Eli")
        XCTAssertEqual(shell.reactionUsage, ["🎉": 1])
        XCTAssertEqual(shell.quickReactions.first, "🎉")
        let create = try XCTUnwrap(net.requests.last)
        XCTAssertEqual(create.httpMethod, "POST")
        XCTAssertEqual(create.url?.path, "/v1/spaces/demoBooks/messages/k1/reactions")

        await shell.toggleReaction("👍", on: k1, in: books)
        XCTAssertEqual(shell.reactions(of: k1).first, ChatReaction(emoji: "👍", count: 2))
        XCTAssertEqual(net.requests.last?.httpMethod, "DELETE")
        XCTAssertNil(shell.reactionNotice[books])
    }

    /// Google refusing: the change goes back, with a notice.
    func testReactionFailureRollsBackWithANotice() async throws {
        let net = FlakyTransport()
        let shell = ChatShell(demo: true, demoTransport: net.transport)
        let b1 = try XCTUnwrap(shell.messages[ChatDemo.account + "|spaces/demoBo"]?.first { $0.id == "b1" })
        let bo = ChatDemo.account + "|spaces/demoBo"
        net.failing = true
        await shell.toggleReaction("👍", on: b1, in: bo)
        XCTAssertEqual(shell.reactions(of: b1), [], "rolled back")
        XCTAssertEqual(shell.reactionNotice[bo], "Couldn't add the reaction. Try again.")
        XCTAssertEqual(shell.reactionUsage, [:], "a failed reaction is not counted")

        let k1 = try XCTUnwrap(shell.messages[books]?.first { $0.id == "k1" })
        await shell.toggleReaction("👍", on: k1, in: books)
        XCTAssertEqual(shell.reactions(of: k1).first, ChatReaction(emoji: "👍", count: 3, mine: true))
        XCTAssertEqual(shell.reactionNotice[books], "Couldn't remove the reaction. Try again.")

        net.failing = false
        await shell.toggleReaction("👍", on: b1, in: bo)
        XCTAssertEqual(shell.reactions(of: b1), [ChatReaction(emoji: "👍", count: 1, mine: true)])
        XCTAssertNil(shell.reactionNotice[bo], "a reaction that worked clears the notice")
    }

    /// No transport, no reactions: shown, not changed.
    func testReactionsAreReadOnlyWithoutAWay() async {
        let shell = ChatShell(demo: false)
        XCTAssertFalse(shell.canReact("any"))
        let message = ChatMessageItem(id: "spaces/A/messages/1", senderName: "Ada", isOwn: false, created: Date(),
                                      text: "x", reactions: [ChatReaction(emoji: "👍", count: 1)])
        await shell.toggleReaction("👍", on: message, in: "any")
        XCTAssertEqual(shell.reactions(of: message), message.reactions)
    }

    func testSendRefusesAMalformedSpaceName() async {
        let sent = await ChatShell.post(text: "hi", space: "spaces/a/../../x", messageId: "client-1",
                                        transport: ChatDemo.transport)
        XCTAssertNil(sent)
    }

    // MARK: - Panel geometry

    func testCardSitsLeftOfTheComposeCardOrCollapsesToItsBar() {
        let pad = ComposePlacement.floatingTrailingPadding
        let alone = ChatPanelLayout.frame(host: CGSize(width: 1200, height: 800), fullScreen: false,
                                          composeSpan: nil)
        XCTAssertEqual(alone.width, ChatPanelLayout.cardWidth)
        XCTAssertEqual(alone.trailing, pad)
        XCTAssertEqual(alone.height, ChatPanelLayout.cardHeight)
        XCTAssertFalse(alone.collapsed)
        // The compose card takes the rightmost place; Chat slides left of it.
        let beside = ChatPanelLayout.frame(host: CGSize(width: 1200, height: 800), fullScreen: false,
                                           composeSpan: pad + 620)
        XCTAssertEqual(beside.trailing, pad + 620 + ChatPanelLayout.gap)
        XCTAssertFalse(beside.collapsed)
        // No room: only the title bar, still left of the compose card, never over it.
        let narrow = ChatPanelLayout.frame(host: CGSize(width: 900, height: 800), fullScreen: false,
                                           composeSpan: pad + 620)
        XCTAssertTrue(narrow.collapsed)
        XCTAssertEqual(narrow.trailing, pad + 620 + ChatPanelLayout.gap)
        XCTAssertEqual(narrow.width, ChatPanelLayout.barWidth)
        XCTAssertEqual(narrow.height, ChatPanelLayout.barHeight)
        XCTAssertLessThanOrEqual(narrow.trailing + narrow.width + pad, 900)
        // With the compose card minimized (the bar's click), the card fits again.
        let reopened = ChatPanelLayout.frame(host: CGSize(width: 900, height: 800), fullScreen: false,
                                             composeSpan: pad + ComposePlacement.preferredMinimizedWidth)
        XCTAssertFalse(reopened.collapsed)
        XCTAssertEqual(reopened.width, ChatPanelLayout.cardWidth)
    }

    func testFullScreenFillsTheHostAndShowsTwoColumnsWhenTheyFit() {
        let wide = ChatPanelLayout.frame(host: CGSize(width: 1000, height: 700), fullScreen: true,
                                         composeSpan: nil)
        XCTAssertEqual(wide.width, 1000 - ComposePlacement.floatingTrailingPadding * 2)
        XCTAssertEqual(wide.height, ComposePlacement.fullScreenCardHeight(hostHeight: 700))
        XCTAssertTrue(wide.sideBySide)
        let narrow = ChatPanelLayout.frame(host: CGSize(width: 700, height: 700), fullScreen: true,
                                           composeSpan: nil)
        XCTAssertFalse(narrow.sideBySide)
    }

    func testFullScreenStaysLeftOfAComposeCard() {
        let pad = ComposePlacement.floatingTrailingPadding
        let full = ChatPanelLayout.frame(host: CGSize(width: 1400, height: 700), fullScreen: true,
                                         composeSpan: pad + 620)
        XCTAssertEqual(full.trailing, pad + 620 + ChatPanelLayout.gap)
        XCTAssertEqual(full.trailing + full.width + pad, 1400, "fills the rest, never under compose")
    }

    func testMinimizedIsTheBarWhereTheCardWas() {
        let host = CGSize(width: 1200, height: 800)
        let pad = ComposePlacement.floatingTrailingPadding
        for span: CGFloat? in [nil, pad + 620] {
            for full in [false, true] {
                let card = ChatPanelLayout.frame(host: host, fullScreen: full, composeSpan: span)
                let bar = ChatPanelLayout.frame(host: host, fullScreen: full, composeSpan: span, minimized: true)
                XCTAssertTrue(bar.collapsed)
                XCTAssertEqual(bar.height, ChatPanelLayout.barHeight)
                XCTAssertEqual(bar.width, ChatPanelLayout.barWidth)
                XCTAssertEqual(bar.trailing, card.trailing)
                XCTAssertEqual(ChatPanelLayout.frame(host: host, fullScreen: full, composeSpan: span,
                                                     minimized: false), card)
            }
        }
    }

    func testMinimizeKeepsTheConversationAndCloseForgetsIt() {
        let shell = ChatShell(demo: true)
        shell.panelShown = true
        shell.openedId = "spaces/demoAda"
        shell.drafts["spaces/demoAda"] = "half typed"
        shell.minimized = true
        XCTAssertFalse(shell.panelVisible, "nothing is marked read while minimized")
        XCTAssertFalse(shell.ownsFocus(nil))
        shell.toggle()
        XCTAssertTrue(shell.panelShown, "the rail button opens a minimized card, not closes it")
        XCTAssertFalse(shell.minimized)
        XCTAssertEqual(shell.openedId, "spaces/demoAda")
        XCTAssertEqual(shell.drafts["spaces/demoAda"], "half typed")
        shell.minimized = true
        shell.panelShown = false
        XCTAssertFalse(shell.minimized, "Close leaves nothing minimized for the next open")
    }

    /// Owner's report on 0.8.0: Chat opened from the rail onto the
    /// conversation left open showed the new reply, and the badge stayed.
    /// Seen is read (Gmail): showing or restoring the card on it marks it.
    func testAConversationIsMarkedReadWhenTheCardShowsIt() {
        let shell = ChatShell(demo: true)
        func unread(_ name: String) -> Bool { shell.spaces.first { $0.name == name }?.unread ?? false }
        func id(_ name: String) -> String { shell.spaces.first { $0.name == name }!.id }
        // Left open on Ada when the panel closed; a reply came meanwhile.
        shell.openedId = id("spaces/demoAda")
        XCTAssertTrue(unread("spaces/demoAda"))
        shell.markSeen()
        XCTAssertTrue(unread("spaces/demoAda"), "closed: not seen")
        shell.panelShown = true
        XCTAssertFalse(unread("spaces/demoAda"), "the card opened on it: read")
        // Minimized: not seen; restored: read.
        shell.minimized = true
        shell.openedId = id("spaces/demoGarden")
        shell.markSeen()
        XCTAssertTrue(unread("spaces/demoGarden"), "minimized: not seen")
        shell.minimized = false
        XCTAssertFalse(unread("spaces/demoGarden"), "restored on it: read")
    }

    func testTheBarNeverVanishes() {
        // 400 − (316 + 12) − 16 = 56 pt of room: the bar keeps its minimum.
        let tiny = ChatPanelLayout.frame(host: CGSize(width: 400, height: 700), fullScreen: false,
                                         composeSpan: 316)
        XCTAssertTrue(tiny.collapsed)
        XCTAssertEqual(tiny.width, ChatPanelLayout.barMinWidth)
    }

    func testHostsAreBoundedBeforePunycode() {
        XCTAssertNil(ChatLinkRule.asciiHost(String(repeating: "é", count: 64) + ".example"))
        XCTAssertNil(ChatLinkRule.asciiHost("paypal%2Ecom"))
        XCTAssertNil(ChatLinkRule.asciiHost("a/b.example"))
        XCTAssertEqual(ChatLinkRule.asciiHost("Docs.Example.com"), "docs.example.com")
    }

    func testClosingLeavesFullScreen() {
        let shell = ChatShell(demo: true)
        shell.panelShown = true
        shell.fullScreen = true
        shell.toggle()
        XCTAssertFalse(shell.panelShown)
        XCTAssertFalse(shell.fullScreen)
    }

    // MARK: - Send (fake transport only)

    func testSendGoesThroughTheFakeTransport() async {
        let shell = ChatShell(demo: true)
        let id = ChatDemo.account + "|spaces/demoBo"
        let before = shell.messages[id]?.count ?? 0
        shell.drafts[id] = "  Hello *there*  "
        await shell.send(id)
        let last = shell.messages[id]?.last
        XCTAssertEqual(shell.messages[id]?.count, before + 1)
        XCTAssertEqual(last?.text, "Hello *there*")
        XCTAssertEqual(last?.state, .sent)
        XCTAssertTrue(last?.id.hasPrefix("spaces/demoBo/messages/client-") ?? false,
                      "Google's name, from the client- message id")
        XCTAssertNil(shell.drafts[id], "the box empties")
    }

    func testFakeTransportRefusesAnythingButCreate() async {
        var request = URLRequest(url: URL(string: ChatClient.base + "/spaces")!)
        request.httpMethod = "GET"
        do {
            _ = try await ChatDemo.transport.data(request)
            XCTFail("the fake answered a request that is not a send")
        } catch {}
    }

    func testSendDoesNothingWithoutATransport() async {
        let shell = ChatShell(demo: false)
        shell.drafts["x"] = "hi"
        await shell.send("x")
        XCTAssertTrue(shell.messages.isEmpty)
    }

    // MARK: - Rich links and bare links

    private func message(_ json: String) throws -> GChatMessage {
        try JSONDecoder().decode(GChatMessage.self, from: Data(json.utf8))
    }

    func testRichLinkAnnotationsDecode() throws {
        let m = try message("""
            {"name":"spaces/s/messages/m","text":"x","annotations":[
              {"type":"RICH_LINK","startIndex":0,"length":0,"richLinkMetadata":
                {"uri":"https://docs.google.com/document/d/1","richLinkType":"DRIVE_FILE","driveLinkData":{"mimeType":"x"}}},
              {"type":"RICH_LINK","richLinkMetadata":{"uri":"https://meet.google.com/abc-defg-hij","richLinkType":"MEET_SPACE"}},
              {"type":"RICH_LINK","richLinkMetadata":{"uri":"https://calendar.google.com/e","richLinkType":"CALENDAR_EVENT"}},
              {"type":"RICH_LINK","richLinkMetadata":{"uri":"https://chat.google.com/room/A","richLinkType":"CHAT_SPACE"}},
              {"type":"RICH_LINK","richLinkMetadata":{"uri":"https://mail.google.com/m","richLinkType":"GMAIL_MESSAGE"}},
              {"type":"RICH_LINK","richLinkMetadata":{"uri":"https://x.example.com","richLinkType":"RICH_LINK_TYPE_UNSPECIFIED"}}]}
            """)
        let rich = ChatRichLinks.extract(m)
        XCTAssertEqual(rich.links.map(\.kind), [.drive, .meet, .calendar, .chatSpace, .gmail])
        XCTAssertEqual(rich.text, "x", "length 0: the text is untouched")
    }

    func testRichLinkSlicesUTF16UnitsAfterAnEmoji() throws {
        // The emoji is two UTF-16 units (and one Character): the link starts at 7.
        let uri = "https://drive.google.com/file/d/9"
        let m = try message("""
            {"name":"spaces/s/messages/m","text":"😀 see \(uri) ok","annotations":[
              {"type":"RICH_LINK","startIndex":7,"length":\(uri.utf16.count),"richLinkMetadata":
                {"uri":"\(uri)","richLinkType":"DRIVE_FILE"}}]}
            """)
        let rich = ChatRichLinks.extract(m)
        XCTAssertEqual(rich.links, [ChatRichLink(kind: .drive, uri: uri)])
        XCTAssertEqual(rich.text, "😀 see  ok")
        // A range that does not hold the address, or runs past the text, cuts nothing.
        let wrong = try message("""
            {"name":"spaces/s/messages/m","text":"😀 see \(uri)","annotations":[
              {"type":"RICH_LINK","startIndex":5,"length":\(uri.utf16.count),"richLinkMetadata":
                {"uri":"\(uri)","richLinkType":"DRIVE_FILE"}},
              {"type":"RICH_LINK","startIndex":900,"length":5,"richLinkMetadata":
                {"uri":"https://a.example.com","richLinkType":"DRIVE_FILE"}}]}
            """)
        XCTAssertEqual(ChatRichLinks.extract(wrong).text, "😀 see \(uri)")
    }

    func testRichLinkOnlyMessageLeavesTheChip() throws {
        let uri = "https://docs.google.com/spreadsheets/d/1"
        let m = try message("""
            {"name":"spaces/s/messages/m","text":"\(uri)","annotations":[
              {"type":"RICH_LINK","startIndex":0,"length":0,"richLinkMetadata":{"uri":"\(uri)","richLinkType":"DRIVE_FILE"}}]}
            """)
        let rich = ChatRichLinks.extract(m)
        XCTAssertEqual(rich.links.count, 1)
        XCTAssertEqual(rich.text, "")
    }

    func testRichLinkSchemesAreFiltered() throws {
        let m = try message("""
            {"name":"spaces/s/messages/m","text":"x","annotations":[
              {"type":"RICH_LINK","richLinkMetadata":{"uri":"javascript:alert(1)","richLinkType":"DRIVE_FILE"}},
              {"type":"RICH_LINK","richLinkMetadata":{"uri":"file:///etc/passwd","richLinkType":"DRIVE_FILE"}},
              {"type":"RICH_LINK","richLinkMetadata":{"uri":"mailto:a@example.com","richLinkType":"GMAIL_MESSAGE"}},
              {"type":"RICH_LINK","richLinkMetadata":{"uri":"https:///nohost","richLinkType":"DRIVE_FILE"}}]}
            """)
        XCTAssertTrue(ChatRichLinks.extract(m).links.isEmpty)
    }

    func testRichLinksSurviveTheCache() throws {
        let m = try message("""
            {"name":"spaces/s/messages/m","createTime":"2026-12-01T10:00:00Z","text":"see","annotations":[
              {"type":"RICH_LINK","richLinkMetadata":{"uri":"https://meet.google.com/abc","richLinkType":"MEET_SPACE"}}]}
            """)
        let record = try XCTUnwrap(ChatStore.record(m, accountId: "a", space: "spaces/s", userName: nil))
        XCTAssertEqual(record.richLinks, [ChatRichLink(kind: .meet, uri: "https://meet.google.com/abc")])
        let data = try JSONEncoder().encode(record.richLinks)
        XCTAssertEqual(try JSONDecoder().decode([ChatRichLink].self, from: data), record.richLinks)
    }

    func testBareURLsBecomeLinksShowingTheirHost() throws {
        let shown = try XCTUnwrap(ChatLinkRule.display(url: "https://travel.example.com/trip_2027/tickets", text: nil))
        XCTAssertEqual(inlines("see https://travel.example.com/trip_2027/tickets."),
                       [.text("see ", []), .link(shown), .text(".", [])],
                       "trailing punctuation stays out, `_` does not italicise the path")
        XCTAssertEqual(shown.text, "https://travel.example.com/trip_2027/tickets")
        guard case .link(let www)? = inlines("www.example.org/a").first else { return XCTFail("no link") }
        XCTAssertEqual(www.url.absoluteString, "http://www.example.org/a")
        XCTAssertEqual(inlines("run `https://x.example.com`"), [.text("run ", []), .text("https://x.example.com", .code)],
                       "code stays literal")
        XCTAssertEqual(inlines("xhttps://a.example.com"), [.text("xhttps://a.example.com", [])])
        XCTAssertEqual(ChatMarkup.linkURLs(ChatMarkup.parse("a https://a.example.com b")), ["https://a.example.com"])
    }

    func testBareLinksOfOtherSchemesStayText() {
        XCTAssertEqual(inlines("ftp://a.example.com"), [.text("ftp://a.example.com", [])])
        XCTAssertEqual(inlines("javascript:alert(1)"), [.text("javascript:alert(1)", [])])
    }

    func testOverlappingRichLinkRangesDoNotCrash() throws {
        let a = "https://a.example.com", b = "https://a.example.com/x"
        let same = try message("""
            {"name":"spaces/s/messages/m","text":"\(a)","annotations":[
              {"type":"RICH_LINK","startIndex":0,"length":\(a.utf16.count),"richLinkMetadata":{"uri":"\(a)","richLinkType":"DRIVE_FILE"}},
              {"type":"RICH_LINK","startIndex":0,"length":\(a.utf16.count),"richLinkMetadata":{"uri":"\(a)","richLinkType":"DRIVE_FILE"}}]}
            """)
        XCTAssertEqual(ChatRichLinks.extract(same).links.count, 1)
        let nested = try message("""
            {"name":"spaces/s/messages/m","text":"x \(b)","annotations":[
              {"type":"RICH_LINK","startIndex":2,"length":\(a.utf16.count),"richLinkMetadata":{"uri":"\(a)","richLinkType":"DRIVE_FILE"}},
              {"type":"RICH_LINK","startIndex":2,"length":\(b.utf16.count),"richLinkMetadata":{"uri":"\(b)","richLinkType":"DRIVE_FILE"}}]}
            """)
        XCTAssertEqual(ChatRichLinks.extract(nested).links.count, 2)
    }

    func testPlainTextKeepsTheQueryOfABareURL() {
        let url = "https://video.example.com/watch?v=abc&t=5"
        XCTAssertEqual(ChatMarkup.plain(ChatMarkup.parse("see \(url)")), "see \(url)")
        XCTAssertEqual(ChatMarkup.plain(ChatMarkup.parse("<https://a.example.com/x|doc>")),
                       "doc (a.example.com)")
    }

    func testCopyTextAndReplyKeepTheChipsLinks() {
        var item = ChatMessageItem(id: "m", senderName: "Ada", isOwn: false, created: Date(), text: "see  ok",
                                   richLinks: [ChatRichLink(kind: .drive, uri: "https://docs.google.com/d/1")])
        XCTAssertEqual(item.copyText, "see  ok\nhttps://docs.google.com/d/1")
        item.text = ""
        XCTAssertEqual(item.copyText, "https://docs.google.com/d/1", "a link-only message")
    }

    func testBareURLAfterBracketOrQuoteIsALink() {
        for text in ["(https://a.example.com/x)", "\"https://a.example.com/x\"", "see:https://a.example.com/x"] {
            XCTAssertTrue(inlines(text).contains { if case .link = $0 { return true } else { return false } }, text)
        }
        XCTAssertEqual(inlines("xhttps://a.example.com"), [.text("xhttps://a.example.com", [])])
    }

    func testTheChatCardKeepsItsHeightAndFullScreenIsTallerInTheDefaultWindow() {
        // The default 640 pt window less the toolbar: compose's 580 card is
        // clamped here, the Chat card's 500 is not, so Full screen still grows.
        let host = CGSize(width: 1024, height: 588)
        let card = ChatPanelLayout.frame(host: host, fullScreen: false, composeSpan: nil)
        let full = ChatPanelLayout.frame(host: host, fullScreen: true, composeSpan: nil)
        XCTAssertEqual(card.height, ChatPanelLayout.cardHeight)
        XCTAssertGreaterThan(full.height, card.height)
    }
}
