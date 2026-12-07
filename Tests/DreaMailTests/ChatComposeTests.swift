import GRDB
import XCTest

/// The Chat compose box's formatting and @mentions (DEC-150): the markup a
/// style writes, the mention list's query and filter, member names, the
/// text sent, the keys. No network.
@MainActor
final class ChatComposeTests: XCTestCase {

    private func apply(_ style: ChatCompose.Style, _ text: String, _ location: Int, _ length: Int) -> (String, NSRange) {
        let edit = ChatCompose.format(style, text: text, selection: NSRange(location: location, length: length))
        return ((text as NSString).replacingCharacters(in: edit.range, with: edit.replacement), edit.selection)
    }

    // MARK: - Emoticons

    /// The text after typing `typed` at the end of `before`, emoticon converted.
    private func typing(_ before: String, _ typed: String) -> String {
        let new = before + typed
        guard let edit = ChatCompose.emoticon(old: before, new: new, caret: (new as NSString).length) else { return new }
        XCTAssertEqual(edit.selection.location, (new as NSString).length - edit.range.length
                       + (edit.replacement as NSString).length, "the caret stays after the boundary")
        return (new as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }

    func testEveryEmoticonBecomesItsEmojiAtABoundary() {
        let table: [(String, String)] = [
            (":)", "🙂"), (":-)", "🙂"), (":(", "🙁"), (":-(", "🙁"), (":D", "😀"), (":-D", "😀"),
            (";)", "😉"), (";-)", "😉"), (":P", "😛"), (":p", "😛"), (":-P", "😛"), (":O", "😮"),
            (":o", "😮"), (":-O", "😮"), ("<3", "❤️"), (":'(", "😢"), ("XD", "😆"),
        ]
        for (emoticon, emoji) in table {
            XCTAssertEqual(typing("hi " + emoticon, " "), "hi " + emoji + " ", emoticon)
        }
        XCTAssertEqual(typing(":)", "\n"), "🙂\n", "a line break ends it too")
        XCTAssertEqual(typing("ok :D", "!"), "ok 😀!", "and punctuation")
        XCTAssertEqual(typing("ok :P", "."), "ok 😛.")
    }

    func testOnlyAWholeWordOutsideCodeConverts() {
        XCTAssertEqual(typing("a:b", " "), "a:b ")
        XCTAssertEqual(typing("x:Dy", " "), "x:Dy ")
        XCTAssertEqual(typing("hi:)", " "), "hi:) ", "not glued to a word")
        XCTAssertEqual(typing("http://", " "), "http:// ")
        XCTAssertEqual(typing("see https://example.com/:)", " "), "see https://example.com/:) ")
        XCTAssertEqual(typing("`code :)", " "), "`code :) ", "inside inline code")
        XCTAssertEqual(typing("`a` :)", " "), "`a` 🙂 ", "after closed inline code")
        XCTAssertEqual(typing("```\nlet x = :)", " "), "```\nlet x = :) ", "inside a code block")
        XCTAssertEqual(typing("```\nx\n```\n:)", " "), "```\nx\n```\n🙂 ", "after a closed block")
        XCTAssertEqual(typing(":", ")"), ":)", "no boundary yet")
    }

    func testOnlyOneTypedBoundaryConverts() {
        // ⌘Z after the conversion brings ":) " back: that must stay text.
        XCTAssertNil(ChatCompose.emoticon(old: "🙂 ", new: ":) ", caret: 3))
        XCTAssertNil(ChatCompose.emoticon(old: "🙂 ", new: ":-) ", caret: 4))
        // A paste is not typing.
        XCTAssertNil(ChatCompose.emoticon(old: "", new: ":) ", caret: 3))
        // A space typed before an emoticon, not after it.
        XCTAssertNil(ChatCompose.emoticon(old: "a:)", new: "a :)", caret: 2))
        // In the middle of the text: the caret stays after the space.
        let edit = ChatCompose.emoticon(old: "a :)b", new: "a :) b", caret: 5)
        XCTAssertEqual(edit, ChatCompose.Edit(range: NSRange(location: 2, length: 2), replacement: "🙂",
                                              selection: NSRange(location: 5, length: 0)))
    }

    func testSendingConvertsTheLastEmoticon() {
        let edit = ChatCompose.trailingEmoticon("thanks :)")
        XCTAssertEqual(edit?.range, NSRange(location: 7, length: 2))
        XCTAssertEqual(edit?.replacement, "🙂")
        XCTAssertNotNil(ChatCompose.trailingEmoticon("<3\n"))
        XCTAssertNil(ChatCompose.trailingEmoticon("a:)"))
        XCTAssertNil(ChatCompose.trailingEmoticon("`:)"))
        XCTAssertNil(ChatCompose.trailingEmoticon(""))
    }

    func testAPickedEmojiReplacesTheSelection() {
        let shell = ChatShell(demo: true)
        shell.drafts["s"] = "hello world"
        XCTAssertEqual(shell.insert("🙂", in: "s", replacing: NSRange(location: 6, length: 5)), 8)
        XCTAssertEqual(shell.drafts["s"], "hello 🙂")
        XCTAssertEqual(shell.insert("👍", in: "s", replacing: NSRange(location: 99, length: 3)), 10,
                       "a stale selection goes to the end")
        XCTAssertEqual(shell.drafts["s"], "hello 🙂👍")
    }

    // MARK: - Formatting

    func testInlineStylesWrapTheSelectionInChatMarkup() {
        XCTAssertEqual(apply(.bold, "say hello now", 4, 5).0, "say *hello* now")
        XCTAssertEqual(apply(.italic, "say hello now", 4, 5).0, "say _hello_ now")
        XCTAssertEqual(apply(.strike, "say hello now", 4, 5).0, "say ~hello~ now")
        XCTAssertEqual(apply(.code, "say hello now", 4, 5).0, "say `hello` now")
        let (text, selection) = apply(.bold, "say hello now", 4, 5)
        XCTAssertEqual((text as NSString).substring(with: selection), "hello", "the word stays selected")
        // What is sent parses back as the style.
        guard case .paragraph(let inlines)? = ChatMarkup.parse(text).first else { return XCTFail() }
        XCTAssertEqual(inlines, [.text("say ", []), .text("hello", .bold), .text(" now", [])])
    }

    func testMarkersGoInsideTheSpacesAndPerLine() {
        // Chat needs a non-space after an opener and before a closer.
        XCTAssertEqual(apply(.bold, "a  b c ", 1, 6).0, "a  *b c* ")
        XCTAssertEqual(apply(.italic, "one\ntwo", 0, 7).0, "_one_\n_two_", "a marker never spans lines")
        XCTAssertEqual(apply(.bold, "a   b", 1, 3).0, "a   b", "only spaces: nothing to wrap")
    }

    func testEmptySelectionInsertsAPairWithTheCaretBetween() {
        let (text, selection) = apply(.bold, "hi ", 3, 0)
        XCTAssertEqual(text, "hi **")
        XCTAssertEqual(selection, NSRange(location: 4, length: 0))
    }

    func testAWrappedSelectionIsUnwrapped() {
        XCTAssertEqual(apply(.bold, "say *hello* now", 5, 5).0, "say hello now", "markers around the selection")
        XCTAssertEqual(apply(.bold, "say *hello* now", 4, 7).0, "say hello now", "markers inside the selection")
        XCTAssertEqual(apply(.italic, "say *hello* now", 5, 5).0, "say *_hello_* now", "another style nests")
        let (outer, selection) = apply(.bold, "*_bold_*", 2, 4)
        XCTAssertEqual(outer, "_bold_", "a marker outside another comes off")
        XCTAssertEqual((outer as NSString).substring(with: selection), "bold")
        XCTAssertEqual(apply(.italic, "*_bold_*", 2, 4).0, "*bold*")
        XCTAssertEqual(apply(.strike, "*_bold_*", 2, 4).0, "*_~bold~_*", "not there: added")
    }

    func testCodeBlockStartsOnItsOwnLine() {
        XCTAssertEqual(apply(.codeBlock, "see x = 1", 4, 5).0, "see \n```\nx = 1\n```")
        let (text, selection) = apply(.codeBlock, "", 0, 0)
        XCTAssertEqual(text, "```\n\n```")
        XCTAssertEqual(selection, NSRange(location: 4, length: 0), "the caret inside the block")
        XCTAssertEqual(ChatMarkup.parse("```\nx = 1\n```"), [.code("x = 1")])
    }

    func testBulletsPrefixEachLineAndToggleOff() {
        XCTAssertEqual(apply(.bullet, "milk\neggs\nbread", 2, 5).0, "- milk\n- eggs\nbread")
        XCTAssertEqual(apply(.bullet, "- milk\n- eggs", 0, 13).0, "milk\neggs")
        let (text, selection) = apply(.bullet, "milk", 4, 0)
        XCTAssertEqual(text, "- milk")
        XCTAssertEqual(selection, NSRange(location: 6, length: 0))
        XCTAssertEqual(ChatMarkup.parse(apply(.bullet, "milk\neggs", 0, 9).0),
                       [.bullet([.text("milk", [])]), .bullet([.text("eggs", [])])])
    }

    func testLinkSelectsTheAddressToTypeAndKeepsTheLabelText() {
        let (text, selection) = apply(.link, "read the docs", 9, 4)
        XCTAssertEqual(text, "read the <https://|docs>")
        XCTAssertEqual((text as NSString).substring(with: selection), "https://")
        let typed = (text as NSString).replacingCharacters(in: selection, with: "https://example.com/d")
        guard case .paragraph(let inlines)? = ChatMarkup.parse(typed).first,
              case .link(let link)? = inlines.last else { return XCTFail("not a link: \(typed)") }
        XCTAssertEqual(link.text, "docs")
        XCTAssertEqual(link.url.absoluteString, "https://example.com/d")
        // `<` and `>` in the label would end the link early.
        XCTAssertEqual(apply(.link, "a<b>c", 0, 5).0, "<https://|abc>")
        XCTAssertEqual(apply(.link, "", 0, 0).0, "<https://>")
    }

    func testOutOfRangeSelectionIsClamped() {
        XCTAssertEqual(apply(.bold, "abc", 10, 4).0, "abc**")
    }

    // MARK: - Mentions

    func testMentionQueryOpensAfterAnAtSign() {
        XCTAssertEqual(ChatCompose.mentionQuery(text: "@", caret: 1)?.query, "")
        XCTAssertEqual(ChatCompose.mentionQuery(text: "hi @Ad", caret: 6).map { [$0.at] + [$0.query.count] }, [3, 2])
        XCTAssertEqual(ChatCompose.mentionQuery(text: "hi @Ada Ex", caret: 10)?.query, "Ada Ex")
        XCTAssertNil(ChatCompose.mentionQuery(text: "mail a@b", caret: 8), "not inside an address")
        XCTAssertNil(ChatCompose.mentionQuery(text: "@Ada Example ", caret: 13), "a pick's space closes it")
        XCTAssertNil(ChatCompose.mentionQuery(text: "@Ada\nx", caret: 6), "one line only")
        XCTAssertNil(ChatCompose.mentionQuery(text: "@" + String(repeating: "a", count: 41), caret: 42))
        XCTAssertNil(ChatCompose.mentionQuery(text: "", caret: 0))
    }

    func testFilterMatchesNameOrWordPrefixesIgnoringCaseAndAccents() {
        let people = [ChatMember(user: "users/1", name: "Ada Lovelace"),
                      ChatMember(user: "users/2", name: "Élodie Bo"),
                      ChatMember(user: "users/3", name: "Bob Ross")]
        XCTAssertEqual(ChatCompose.filter(people, query: "").count, 3)
        XCTAssertEqual(ChatCompose.filter(people, query: "lov").map(\.user), ["users/1"])
        XCTAssertEqual(ChatCompose.filter(people, query: "elo").map(\.user), ["users/2"])
        XCTAssertEqual(ChatCompose.filter(people, query: "BO").map(\.user), ["users/2", "users/3"])
        XCTAssertEqual(ChatCompose.filter(people, query: "ada lo").map(\.user), ["users/1"])
        XCTAssertTrue(ChatCompose.filter(people, query: "velace").isEmpty, "prefixes only")
    }

    func testMemberNameFallsBackToSenderNameThenId() {
        XCTAssertEqual(ChatCompose.name(display: "Ada", sender: "Ada S", user: "users/1"), "Ada")
        XCTAssertEqual(ChatCompose.name(display: "", sender: "Ada S", user: "users/1"), "Ada S")
        XCTAssertEqual(ChatCompose.name(display: nil, sender: nil, user: "users/123"), "123")
        XCTAssertEqual(ChatCompose.name(display: "\u{202E}Ada", sender: nil, user: "users/1"), "Ada",
                       "cleaned as every Chat name")
    }

    private func pick(_ token: String, _ user: String) -> ChatCompose.Pick { .init(token: token, user: user) }

    func testWireTurnsPickedNamesIntoUserTags() {
        let picks = [pick("@Ada Example", "users/1"), pick("@Ada", "users/2"), pick("@all", "users/all")]
        XCTAssertEqual(ChatCompose.wire("hi @Ada Example and @Ada!", picks: picks),
                       "hi <users/1> and <users/2>!", "the longest name first")
        XCTAssertEqual(ChatCompose.wire("@Adam and @Bo", picks: picks), "@Adam and @Bo",
                       "only where a picked name ends; typed names stay text")
        XCTAssertEqual(ChatCompose.wire("@all *now*", picks: picks), "<users/all> *now*")
        XCTAssertEqual(ChatCompose.wire("@Ada", picks: []), "@Ada")
    }

    func testSameNamePicksGoInOrderAndExtraNamesStayText() {
        let picks = [pick("@Sam Lee", "users/1"), pick("@Sam Lee", "users/2")]
        XCTAssertEqual(ChatCompose.wire("@Sam Lee and @Sam Lee", picks: picks), "<users/1> and <users/2>")
        XCTAssertEqual(ChatCompose.wire("@Sam Lee, @Sam Lee, @Sam Lee", picks: picks),
                       "<users/1>, <users/2>, @Sam Lee", "a typed one more has no pick: text")
    }

    func testMentionsInCodeStayText() {
        let picks = [pick("@Ada", "users/1"), pick("@Ada", "users/1")]
        XCTAssertEqual(ChatCompose.wire("`@Ada` @Ada", picks: picks), "`@Ada` <users/1>")
        XCTAssertEqual(ChatCompose.wire("```\n@Ada\n```\n@Ada", picks: picks), "```\n@Ada\n```\n<users/1>")
        XCTAssertEqual(ChatCompose.wire("it`s @Ada", picks: picks), "it`s <users/1>", "a lone backtick is no code")
    }

    func testListHintsSharedNamesAndLeavesOutAll() {
        let listed = ChatCompose.listed([ChatMember(user: "users/111234", name: "Sam Lee"),
                                         ChatMember(user: "users/995678", name: "sam lee"),
                                         ChatMember(user: "users/3", name: "Ada"),
                                         ChatMember(user: "users/4", name: "ALL")])
        XCTAssertEqual(listed.map(\.user), ["users/111234", "users/995678", "users/3"], "not one named all")
        XCTAssertEqual(listed.map(\.hint), ["…1234", "…5678", nil])
    }

    // MARK: - Shell

    private let garden = ChatDemo.account + "|spaces/demoGarden"
    private let ada = ChatDemo.account + "|spaces/demoAda"

    func testListOffersAllOnlyInNamedSpacesAndPickSendsTheTag() async throws {
        let net = ChatShellTests.FlakyTransport()
        let shell = ChatShell(demo: true, demoTransport: net.transport)
        shell.noteComposeChange(ada, text: "@", caret: 1)
        XCTAssertEqual(shell.mentionCandidates.map(\.user), ["users/demoAda"], "no @all in a DM")

        shell.drafts[garden] = "hey @de"
        shell.noteComposeChange(garden, text: "hey @de", caret: 7)
        XCTAssertEqual(shell.mentionCandidates.map(\.name), ["Dee Example"])
        shell.pickMention(textView: nil)
        XCTAssertNil(shell.mention)
        XCTAssertEqual(shell.drafts[garden], "hey @Dee Example ")

        shell.drafts[garden]! += "and @a"
        shell.noteComposeChange(garden, text: shell.drafts[garden]!, caret: (shell.drafts[garden]! as NSString).length)
        XCTAssertEqual(shell.mentionCandidates.map(\.user), ["users/all", "users/demoAda"])
        shell.moveMention(1)
        shell.moveMention(1)
        XCTAssertEqual(shell.mention?.highlighted, 0, "the highlight wraps")
        shell.pickMention(textView: nil)
        XCTAssertEqual(shell.drafts[garden], "hey @Dee Example and @all ")

        shell.noteComposeChange(garden, text: "@zz", caret: 3)
        XCTAssertNil(shell.mention, "no match: no list")

        await shell.send(garden)
        let body = try XCTUnwrap(net.requests.last?.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["text"] as? String, "hey <users/demoDee> and <users/all>")
        XCTAssertNil(shell.mentionPicks[garden], "the picks go with the draft")
        let sent = try XCTUnwrap(shell.messages[garden]?.last)
        XCTAssertEqual(ChatMarkup.plain(ChatMarkup.parse(sent.text, name: { shell.mentionName(self.garden, user: $0) })),
                       "hey @Dee Example and @all", "shown with the names")
        XCTAssertEqual(shell.space(garden)?.preview, "You: hey @Dee Example and @all")
    }

    func testTheListBelongsToTheOpenConversationOnly() {
        let shell = ChatShell(demo: true)
        shell.open(garden)
        shell.noteComposeChange(garden, text: "@", caret: 1)
        XCTAssertTrue(shell.mentionListShown)
        shell.open(ada)
        XCTAssertNil(shell.mention, "opening another conversation closes it")
        shell.noteComposeChange(garden, text: "@", caret: 1)
        XCTAssertFalse(shell.mentionListShown, "a list for a conversation not open takes no keys")
    }

    func testFormatWithoutAFieldEditsTheDraft() {
        let shell = ChatShell(demo: true)
        shell.drafts[ada] = "hello"
        shell.format(.bold, in: ada, textView: nil)
        XCTAssertEqual(shell.drafts[ada], "hello**", "no selection: a pair at the end")
    }

    func testForgetDropsTheAccountsPicks() {
        let shell = ChatShell(demo: true)
        shell.mentionPicks[garden] = [pick("@Dee Example", "users/demoDee")]
        shell.forget(accountId: ChatDemo.account)
        XCTAssertNil(shell.mentionPicks[garden])
    }

    // MARK: - Store

    func testMentionMembersAreTheSpacesPeopleButMeWithNameFallbacks() throws {
        let h = try ChatConnectTests.Harness()
        try h.connectedAccount(userName: "users/1")
        try h.seedSpace()   // spaces/OLD, a message from users/2 "Bo"
        try h.db.write { db in
            try ChatStore.saveMembers(db, accountId: ChatConnectTests.account, space: "spaces/OLD", members: [
                GChatUser(name: "users/1", displayName: "Me", type: "HUMAN"),
                GChatUser(name: "users/2", displayName: "", type: "HUMAN"),
                GChatUser(name: "users/3", displayName: "Ada", type: "HUMAN"),
                GChatUser(name: "users/4", displayName: nil, type: "HUMAN"),
                GChatUser(name: "users/9", displayName: "Helper", type: "BOT"),
                GChatUser(name: "users/x>y", displayName: "Odd", type: "HUMAN"),
            ], at: ChatConnectTests.clock)
        }
        let members = try h.db.read {
            try ChatStore.mentionMembers($0, accountId: ChatConnectTests.account, space: "spaces/OLD")
        }
        XCTAssertEqual(members, [ChatMember(user: "users/4", name: "4"), ChatMember(user: "users/3", name: "Ada"),
                                 ChatMember(user: "users/2", name: "Bo")])
    }

    // MARK: - Keys

    func testFormatShortcutsAndMentionKeysWhileTyping() {
        func route(_ code: UInt16, shift: Bool = false, command: Bool = false, editing: Bool = true,
                   mention: Bool = false) -> ChatPanelKeys.Route {
            ChatPanelKeys.route(keyCode: code, shift: shift, command: command, panelShown: true,
                                panelHasFocus: true, editingText: editing, mentionOpen: mention)
        }
        XCTAssertEqual(route(11, command: true), .format(.bold))
        XCTAssertEqual(route(34, command: true), .format(.italic))
        XCTAssertEqual(route(7, shift: true, command: true), .format(.strike))
        XCTAssertEqual(route(7, command: true), .panel, "⌘X stays Cut")
        XCTAssertEqual(route(11, command: true, editing: false), .panel, "not while not typing")
        XCTAssertEqual(route(36, shift: true, command: true), .newLine, "⌘⇧Return still adds a line")
        XCTAssertEqual(route(53, command: true), .leaveCompose, "⌘Esc still leaves the box")
        XCTAssertEqual(route(125, mention: true), .mentionMove(1))
        XCTAssertEqual(route(126, mention: true), .mentionMove(-1))
        XCTAssertEqual(route(36, mention: true), .mentionPick)
        XCTAssertEqual(route(48, mention: true), .mentionPick)
        XCTAssertEqual(route(36, shift: true, mention: true), .newLine)
        XCTAssertEqual(route(53, mention: true), .mentionClose)
        XCTAssertEqual(route(53), .leaveCompose, "without the list Esc leaves the box")
        XCTAssertEqual(route(36), .panel, "and Return sends")
    }
}
