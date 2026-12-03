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
        let deep = String(repeating: "*_~", count: 5_000) + "x" + String(repeating: "~_*", count: 5_000)
        let runs = String(repeating: "*a ", count: 50_000) + String(repeating: "<", count: 50_000)
        let start = Date()
        _ = ChatMarkup.parse(deep)
        _ = ChatMarkup.parse(runs)
        _ = ChatMarkup.parse(String(repeating: "[a](", count: 30_000), syntax: .markdown)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5, "the parser must stay linear")
        // Nesting stops at maxDepth: the innermost text keeps its delimiters.
        let nested = inlines("*_~`x`~_*")
        XCTAssertFalse(nested.isEmpty)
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
        for text in ["paypal.com", "https://bank.example.com", "www.example.org/login", "a@b.example"] {
            let link = try XCTUnwrap(ChatLinkRule.display(url: "https://evil.example.net/", text: text))
            XCTAssertEqual(link.text, "https://evil.example.net/", text)
            XCTAssertNil(link.host, text)
        }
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
        XCTAssertEqual(listed.map(\.name), ["spaces/demoAda", "spaces/demoGarden", "spaces/demoBo",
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
        XCTAssertEqual(shell.badge(scope: ChatDemo.account), .count(2), "Ada's DM and the mention")
        XCTAssertEqual(shell.badge(scope: nil), .count(3))
        shell.open(ChatDemo.account + "|spaces/demoAda")
        XCTAssertEqual(shell.badge(scope: ChatDemo.account), .count(1))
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

    // MARK: - Panel geometry

    func testCardSitsLeftOfAComposeCardWhenBothFit() {
        let alone = ChatPanelLayout.frame(host: CGSize(width: 1200, height: 800), fullScreen: false,
                                          composeCardWidth: nil)
        XCTAssertEqual(alone.width, ChatPanelLayout.cardWidth)
        XCTAssertEqual(alone.trailing, ComposePlacement.floatingTrailingPadding)
        XCTAssertEqual(alone.height, ComposePlacement.preferredFloatingCardHeight)
        let beside = ChatPanelLayout.frame(host: CGSize(width: 1200, height: 800), fullScreen: false,
                                           composeCardWidth: 620)
        XCTAssertEqual(beside.trailing, ComposePlacement.floatingTrailingPadding + 620 + ChatPanelLayout.gap)
        let narrow = ChatPanelLayout.frame(host: CGSize(width: 900, height: 800), fullScreen: false,
                                           composeCardWidth: 620)
        XCTAssertEqual(narrow.trailing, ComposePlacement.floatingTrailingPadding, "keeps the corner")
    }

    func testFullScreenFillsTheHostAndShowsTwoColumnsWhenTheyFit() {
        let wide = ChatPanelLayout.frame(host: CGSize(width: 1000, height: 700), fullScreen: true,
                                         composeCardWidth: 620)
        XCTAssertEqual(wide.width, 1000 - ComposePlacement.floatingTrailingPadding * 2)
        XCTAssertEqual(wide.height, ComposePlacement.fullScreenCardHeight(hostHeight: 700))
        XCTAssertTrue(wide.sideBySide)
        let narrow = ChatPanelLayout.frame(host: CGSize(width: 700, height: 700), fullScreen: true,
                                           composeCardWidth: nil)
        XCTAssertFalse(narrow.sideBySide)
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
        XCTAssertTrue(last?.id.hasPrefix("client-") ?? false)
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
}
