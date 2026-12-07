import XCTest
import GRDB

/// Gmail's emoji reactions (DEC-133): the strict reading of the third-party
/// JSON part, where a reaction part may sit, the message the app sends, how
/// a conversation shows reactions, and when the user may react.
final class EmailReactionTests: XCTestCase {
    private let account = "you@example.com"
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func json(_ text: String) -> Data { Data(text.utf8) }

    // MARK: - The JSON part

    func testValidReactionsAreRead() {
        for emoji in ["👍", "👍🏽", "❤️", "🎉", "🇮🇹", "1️⃣", "✌🏽", "☝🏻", "⛹🏻‍♀️", "🕵🏻‍♂️", "👨‍👩‍👧‍👦", "🧑🏻‍💻",
                      "🏴\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}"] {
            XCTAssertEqual(EmailReaction.emoji(fromJSON: json("{\"emoji\":\"\(emoji)\",\"version\":1}")),
                           emoji, emoji)
        }
        XCTAssertEqual(EmailReaction.emoji(fromJSON: json(" { \"version\": 1, \"emoji\": \"\\ud83d\\udc4d\" } ")),
                       "👍", "escaped and reordered")
    }

    func testInvalidVersionIsRefused() {
        for version in ["\"1\"", "2", "0", "true", "null", "1.5", "[1]"] {
            XCTAssertNil(EmailReaction.emoji(fromJSON: json("{\"emoji\":\"👍\",\"version\":\(version)}")),
                         version)
        }
        XCTAssertNil(EmailReaction.emoji(fromJSON: json("{\"emoji\":\"👍\"}")), "no version")
    }

    func testAnythingButOneEmojiIsRefused() {
        for emoji in ["", " ", "👍👍", "👍 ", "a", "1", "#", "❤", "<b>x</b>", "👍\u{0301}", "1\u{FE0F}", "#\u{FE0F}", "👍\u{20E3}",
                      "👍\u{E0067}\u{E007F}", "🏴\u{E0067}", "\u{1F3F4}\u{E007F}x",
                      "\u{202E}👍", "\u{0007}", "👍\u{FE0E}x", "\u{200D}", "\u{FE0F}"] {
            XCTAssertNil(EmailReaction.emoji(fromJSON: EmailReaction.json(emoji: emoji)),
                         emoji.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " "))
        }
        XCTAssertNil(EmailReaction.emoji(fromJSON: json("{\"version\":1}")), "no emoji")
        XCTAssertNil(EmailReaction.emoji(fromJSON: json("{\"emoji\":1,\"version\":1}")))
        XCTAssertNil(EmailReaction.emoji(fromJSON: json("{\"emoji\":[\"👍\"],\"version\":1}")))
    }

    func testMalformedOrOversizedJSONIsRefused() {
        XCTAssertNil(EmailReaction.emoji(fromJSON: Data()))
        XCTAssertNil(EmailReaction.emoji(fromJSON: json("{\"emoji\":\"👍\",\"version\":1")))
        XCTAssertNil(EmailReaction.emoji(fromJSON: json("[\"👍\",1]")))
        XCTAssertNil(EmailReaction.emoji(fromJSON: Data([0xFF, 0xFE, 0x00])))
        let padding = String(repeating: " ", count: EmailReaction.maxJSONBytes)
        XCTAssertNil(EmailReaction.emoji(fromJSON: json("{\"emoji\":\"👍\",\"version\":1}" + padding)))
    }

    func testInReplyToMustBeOneMessageId() {
        XCTAssertEqual(EmailReaction.singleMessageId(" <a.b@example.com> "), "<a.b@example.com>")
        for value in ["", "a@example.com", "<>", "<a@x> <b@x>", "<a@x>,<b@x>", "<a <b@x>", "<a@x"] {
            XCTAssertNil(EmailReaction.singleMessageId(value), value)
        }
    }

    // MARK: - Where the part sits

    private func payload(_ json: String) throws -> GMessage.Part {
        try JSONDecoder().decode(GMessage.Part.self, from: Data(json.utf8))
    }

    private func reactionPart(_ emoji: String = "🎉", headers: String = "[]") -> String {
        let data = EmailReaction.json(emoji: emoji).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        return "{\"mimeType\":\"\(EmailReaction.mimeType)\",\"headers\":\(headers),\"body\":{\"data\":\"\(data)\"}}"
    }

    private let text = "{\"mimeType\":\"text/plain\",\"body\":{\"data\":\"aGk\"}}"
    private let html = "{\"mimeType\":\"text/html\",\"body\":{\"data\":\"aGk\"}}"

    func testReactionPartBetweenTheFallbacks() throws {
        let tree = try payload("{\"mimeType\":\"multipart/alternative\",\"parts\":[\(text),\(reactionPart()),\(html)]}")
        XCTAssertEqual(EmailReaction.emoji(in: tree), "🎉")
        let mixed = try payload("{\"mimeType\":\"multipart/mixed\",\"parts\":[{\"mimeType\":\"multipart/alternative\",\"parts\":[\(text),\(reactionPart("👍")),\(html)]}]}")
        XCTAssertEqual(EmailReaction.emoji(in: mixed), "👍", "inside a nested multipart")
        XCTAssertEqual(EmailReaction.emoji(in: try payload(reactionPart("❤️"))), "❤️", "the top part")
    }

    func testReactionPartThatIsNotOneIsIgnored() throws {
        let attachment = reactionPart(headers: "[{\"name\":\"Content-Disposition\",\"value\":\"attachment; filename=r.json\"}]")
        XCTAssertNil(EmailReaction.emoji(in: try payload("{\"mimeType\":\"multipart/mixed\",\"parts\":[\(text),\(attachment)]}")),
                     "an attachment")
        XCTAssertNil(EmailReaction.emoji(in: try payload("{\"mimeType\":\"multipart/mixed\",\"parts\":[\(text),{\"mimeType\":\"message/rfc822\",\"parts\":[\(reactionPart())]}]}")),
                     "inside an attached message")
        XCTAssertNil(EmailReaction.emoji(in: try payload("{\"mimeType\":\"multipart/alternative\",\"parts\":[\(text),{\"mimeType\":\"\(EmailReaction.mimeType)\",\"body\":{\"attachmentId\":\"x\",\"size\":30}},\(html)]}")),
                     "content left out of the payload")
        XCTAssertNil(EmailReaction.emoji(in: try payload("{\"mimeType\":\"multipart/alternative\",\"parts\":[\(text),\(html)]}")))
    }

    // MARK: - The message sent

    private func message(_ id: String, from: String = "Marcus Bell <marcus@example.com>",
                         to: String = "Alex <you@example.com>", cc: String = "",
                         hour: Double = 0, labels: String = "INBOX",
                         reaction: (String, String)? = nil) -> Message {
        var m = Message(id: "\(account):\(id)", accountId: account, gmailId: id,
                        threadId: "\(account):t1", fromHeader: from, toHeader: to, ccHeader: cc,
                        bccHeader: "", subject: "Intro", date: base.addingTimeInterval(hour * 3600),
                        snippet: "snippet-\(id)", bodyText: "", bodyHTML: nil,
                        messageIdHeader: "<\(id)@example.com>", referencesHeader: "<r0@example.com>",
                        labelIds: labels, isUnread: labels.contains("UNREAD"), hasAttachment: false)
        if let reaction {
            m.reactionEmoji = reaction.0
            m.reactionTo = reaction.1
        }
        return m
    }

    func testOutgoingReactionIsAReplyAllWithThePartBetweenTheFallbacks() throws {
        var count = 0
        let raw = EmailReaction.outgoing(
            emoji: "🎉", reactingTo: message("a", cc: "Sarah <sarah@example.com>"),
            from: "Alex Rivera <you@example.com>", accountId: account, ownAddresses: [account],
            messageId: "<new@example.com>", boundary: { count += 1; return "B\(count)" })
        let text = try XCTUnwrap(String(data: raw, encoding: .utf8))
        XCTAssertTrue(text.contains("\r\nTo: marcus@example.com\r\n"), text)
        XCTAssertTrue(text.contains("\r\nCc: sarah@example.com\r\n"), text)
        XCTAssertTrue(text.contains("\r\nSubject: Re: Intro\r\n"))
        XCTAssertTrue(text.contains("\r\nIn-Reply-To: <a@example.com>\r\n"))
        XCTAssertTrue(text.contains("\r\nReferences: <r0@example.com> <a@example.com>\r\n"))
        XCTAssertTrue(text.contains("\r\nMessage-ID: <new@example.com>\r\n"))
        let plain = try XCTUnwrap(text.range(of: "Content-Type: text/plain; charset=UTF-8"))
        let reaction = try XCTUnwrap(text.range(of: "Content-Type: \(EmailReaction.mimeType); charset=UTF-8"))
        let html = try XCTUnwrap(text.range(of: "Content-Type: text/html; charset=UTF-8"))
        XCTAssertLessThan(plain.lowerBound, reaction.lowerBound)
        XCTAssertLessThan(reaction.lowerBound, html.lowerBound)
        XCTAssertTrue(text.contains("multipart/alternative; boundary=\"pm-alt-B1\""))
        // The part's body decodes back to the same reaction.
        let afterHeaders = text[reaction.upperBound...].components(separatedBy: "\r\n")
        let encoded = try XCTUnwrap(afterHeaders.dropFirst(3).first)
        XCTAssertEqual(EmailReaction.emoji(fromJSON: try XCTUnwrap(Data(base64Encoded: encoded))), "🎉")
        XCTAssertEqual(String(data: EmailReaction.json(emoji: "🎉"), encoding: .utf8),
                       "{\"emoji\":\"🎉\",\"version\":1}")
    }

    func testFallbackEscapesTheName() {
        let html = EmailReaction.fallbackHTML(emoji: "👍", senderName: "<script>x</script>")
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertTrue(html.contains("&lt;script&gt;"))
        XCTAssertEqual(EmailReaction.subject(replyingTo: "RE: Intro"), "RE: Intro")
    }

    // MARK: - In a conversation

    func testReactionsLeaveTheConversationAndGroupByEmoji() {
        let messages = [
            message("a"),
            message("r1", from: "Sarah <sarah@example.com>", hour: 1, reaction: ("🎉", "<a@example.com>")),
            message("r2", from: "Alex <you@example.com>", hour: 2, labels: "SENT",
                    reaction: ("🎉", "<a@example.com>")),
            message("r3", from: "Sarah <sarah@example.com>", hour: 3, reaction: ("👍", "<a@example.com>")),
            message("r4", from: "Sarah <sarah@example.com>", hour: 4, reaction: ("🎉", "<a@example.com>")),
            message("orphan", from: "Sam <sam@example.com>", hour: 5, reaction: ("👍", "<gone@example.com>")),
        ]
        let split = EmailReaction.split(messages)
        XCTAssertEqual(split.shown.map(\.gmailId), ["a", "orphan"],
                       "a reaction whose message is not in the conversation stays a message")
        let reactions = try? XCTUnwrap(split.reactions["\(account):a"])
        XCTAssertEqual(reactions?.count, 4)
        let chips = EmailReaction.chips(reactions ?? [])
        XCTAssertEqual(chips.map(\.emoji), ["🎉", "👍"], "in the order they came")
        XCTAssertEqual(chips.map(\.count), [2, 1], "each person once per emoji")
        XCTAssertEqual(chips.map(\.includesOwn), [true, false])
        XCTAssertEqual(EmailReaction.ownCount(reactions ?? []), 1)
        XCTAssertEqual(chips.first?.reactors, ["Sarah <sarah@example.com>"], "the others")
    }

    /// Only Gmail's SENT label makes a reaction the user's: a From with the
    /// user's address, sent by someone else, is not "You".
    func testForgedOwnFromIsNotTheUser() {
        let messages = [
            message("a"),
            message("f", from: "Alex <you@example.com>", hour: 1, reaction: ("👍", "<a@example.com>")),
        ]
        let reactions = EmailReaction.split(messages).reactions["\(account):a"] ?? []
        XCTAssertEqual(EmailReaction.ownCount(reactions), 0)
        XCTAssertEqual(EmailReaction.chips(reactions).map(\.includesOwn), [false])
    }

    func testReactionWithAnAttachmentStaysAMessage() {
        var withFile = message("r", from: "Sarah <sarah@example.com>", hour: 1,
                               reaction: ("👍", "<a@example.com>"))
        withFile.hasAttachment = true
        XCTAssertEqual(EmailReaction.split([message("a"), withFile]).shown.map(\.gmailId), ["a", "r"])
    }

    func testChipsAreCapped() {
        let emoji = ["😀", "😃", "😄", "😁", "😆", "😅", "🤣", "😂", "🙂", "🙃", "😉", "😊",
                     "😇", "🥰", "😍", "🤩", "😘", "😗", "😚", "😙", "😋", "😛"]
        let reactions = emoji.enumerated().map { index, value in
            EmailReaction.Reaction(messageId: "r\(index)", emoji: value,
                                   fromHeader: "P <p\(index)@example.com>",
                                   date: base.addingTimeInterval(Double(index)))
        }
        XCTAssertEqual(EmailReaction.chips(reactions).count, EmailReaction.maxChips)
    }

    func testLocalReactionShowsUntilItsCopySyncs() {
        let local = EmailReaction.Reaction(messageId: "local:1", emoji: "👍",
                                           fromHeader: "Alex <you@example.com>", date: base, isOwn: true)
        let sarah = EmailReaction.Reaction(messageId: "r1", emoji: "👍",
                                           fromHeader: "Sarah <sarah@example.com>", date: base)
        XCTAssertEqual(EmailReaction.merged([sarah], local: [local]), [sarah, local])
        let synced = EmailReaction.Reaction(messageId: "r2", emoji: "👍",
                                            fromHeader: "Alex <you@example.com>", date: base, isOwn: true)
        XCTAssertEqual(EmailReaction.merged([sarah, synced], local: [local]), [sarah, synced])
    }

    // MARK: - When the user may react

    private func unavailable(_ m: Message, openPGP: Bool = false, own: Int = 0) -> EmailReaction.Unavailable? {
        EmailReaction.unavailable(m, accountId: account, ownAddresses: [account, "alias@example.com"],
                                  openPGP: openPGP, ownReactionCount: own)
    }

    func testLimits() {
        XCTAssertNil(unavailable(message("a")))
        XCTAssertNil(unavailable(message("a", to: "Sarah <sarah@example.com>", cc: "you@example.com")))
        XCTAssertNil(unavailable(message("a", from: "Alex <you@example.com>", to: "marcus@example.com")),
                     "the user's own message")
        var list = message("a")
        list.listUnsubscribe = "<mailto:leave@example.com>"
        XCTAssertEqual(unavailable(list), .mailingList)
        var bulk = message("a")
        bulk.precedence = "list"
        XCTAssertEqual(unavailable(bulk), .mailingList)
        let many = (1...20).map { "p\($0)@example.com" }.joined(separator: ", ")
        XCTAssertNil(unavailable(message("a", to: "you@example.com, " + (1...19).map { "p\($0)@example.com" }.joined(separator: ", "))))
        XCTAssertEqual(unavailable(message("a", to: "you@example.com, " + many)), .tooManyRecipients)
        XCTAssertEqual(unavailable(message("a", to: "undisclosed-recipients:;")), .bcc)
        var replyTo = message("a")
        replyTo.replyToHeader = "Desk <desk@example.com>"
        XCTAssertEqual(unavailable(replyTo), .replyToDiffers)
        replyTo.replyToHeader = "Marcus <MARCUS@example.com>"
        XCTAssertNil(unavailable(replyTo), "Reply-To naming the sender only")
        XCTAssertEqual(unavailable(message("a"), own: 20), .tooManyReactions)
        XCTAssertNil(unavailable(message("a"), own: 19))
        XCTAssertEqual(unavailable(message("a"), openPGP: true), .openPGP)
        var encrypted = message("a")
        encrypted.isEncrypted = true
        XCTAssertEqual(unavailable(encrypted), .openPGP)
        var signed = message("a")
        signed.isPGPMIME = true
        XCTAssertEqual(unavailable(signed), .openPGP)
        var noId = message("a")
        noId.messageIdHeader = ""
        XCTAssertEqual(unavailable(noId), .noMessageId)
    }

    /// Gmail's help: "You're in BCC" blocks a reaction, mail sent to an
    /// alias or forwarded to the account does not.
    func testAliasAndForwardedMailTakeAReaction() {
        XCTAssertNil(unavailable(message("a", to: "Alex <alias@example.com>")),
                     "sent to a send-as alias")
        var forwarded = message("a", to: "Alex <alex@forward.example>", cc: "sarah@example.com")
        forwarded.deliveredTo = "you@example.com, alex@forward.example"
        XCTAssertNil(unavailable(forwarded), "a forward through an address in To")
        var bcc = message("a", to: "sarah@example.com")
        bcc.deliveredTo = "you@example.com"
        XCTAssertEqual(unavailable(bcc), .bcc, "a Bcc copy names none of the hops")
        var bccViaForward = message("a", to: "undisclosed-recipients:;")
        bccViaForward.deliveredTo = "you@example.com, alex@forward.example"
        XCTAssertEqual(unavailable(bccViaForward), .bcc, "a Bcc to the forwarding address")
    }

    /// The account's own messages take a reaction, and so does one sent
    /// from an alias: Gmail web allows it (DEC-140, correcting DEC-139).
    func testOwnMessages() {
        XCTAssertNil(unavailable(message("a", from: "Alex <YOU@example.com>", to: "marcus@example.com")))
        let sent = "SENT INBOX"
        XCTAssertNil(unavailable(message("a", from: "Alex <alias@example.com>", to: "marcus@example.com",
                                         labels: sent)))
        XCTAssertNil(unavailable(message("a", from: "Alex <alias@example.com>", to: "you@example.com")))
        XCTAssertNil(unavailable(message("a", from: "Alex <alias@example.com>", to: "alex@other.example",
                                         labels: sent)),
                     "from an alias to another address of the user")
    }

    /// Without Gmail's SENT label a message from an alias (shared with
    /// others, or forged) takes everyone else's checks: a Bcc copy stays
    /// blocked, so a reaction never reveals the Bcc.
    func testAliasMessageNotSentByTheUserKeepsTheChecks() {
        XCTAssertEqual(unavailable(message("a", from: "Sales <alias@example.com>", to: "client@example.com")),
                       .bcc)
        var replyTo = message("a", from: "Sales <alias@example.com>", to: "you@example.com")
        replyTo.replyToHeader = "desk@example.com"
        XCTAssertEqual(unavailable(replyTo), .replyToDiffers)
    }

    // MARK: - Who the reaction goes to

    private func recipients(_ m: Message, own: Set<String> = ["alias@example.com"]) -> ReplyRecipients.Result {
        EmailReaction.recipients(reactingTo: m, accountId: account, ownAddresses: own)
    }

    func testReactionGoesToTheSenderAndEveryoneElse() {
        XCTAssertEqual(recipients(message("a", to: "you@example.com, Pat <pat@example.com>",
                                          cc: "sarah@example.com, alias@example.com")),
                       .init(to: ["marcus@example.com"], cc: ["pat@example.com", "sarah@example.com"]))
        XCTAssertEqual(recipients(message("a", to: "alias@example.com")),
                       .init(to: ["marcus@example.com"], cc: []), "sent to an alias")
    }

    func testOwnMessageReactionGoesToItsRecipients() {
        XCTAssertEqual(recipients(message("a", from: "Alex <you@example.com>",
                                          to: "Marcus <marcus@example.com>", cc: "sarah@example.com")),
                       .init(to: ["marcus@example.com"], cc: ["sarah@example.com"]))
    }

    /// As Reply all: a message from an alias has the alias in To, then its
    /// recipients, each once; one from the account itself goes to its
    /// recipients only.
    func testReactionToAnAliasMessageHoldsTheAlias() {
        let toOther = message("a", from: "Alex <alias@example.com>", to: "Alex <alex@other.example>")
        XCTAssertEqual(recipients(toOther), .init(to: ["alias@example.com", "alex@other.example"], cc: []))
        let toAll = message("a", from: "Alex <alias@example.com>", to: "alex@other.example, ALIAS@example.com",
                            cc: "sarah@example.com, alex@other.example")
        XCTAssertEqual(recipients(toAll), .init(to: ["alias@example.com", "alex@other.example"],
                                                cc: ["sarah@example.com"]))
        XCTAssertEqual(recipients(message("a", from: "Alex <alias@example.com>", to: "you@example.com")),
                       .init(to: ["alias@example.com"], cc: []), "to the account itself")
        XCTAssertEqual(recipients(message("a", from: "Alex <you@example.com>", to: "alex@other.example")),
                       .init(to: ["alex@other.example"], cc: []), "the account's own message")
    }

    /// Another linked account is just another person: its message gets the
    /// reaction, whatever the app's other mailboxes.
    func testSenderIsNeverLeftOut() {
        let other = message("a", from: "Alex at work <alex@work.example>", to: "you@example.com, pat@example.com")
        XCTAssertEqual(recipients(other).to, ["alex@work.example"])
        // Even when the set handed in wrongly holds the sender.
        XCTAssertEqual(recipients(other, own: ["alex@work.example"]).to,
                       ["alex@work.example", "pat@example.com"])
    }

    func testOutgoingReactionToAnAliasSenderNamesTheSender() throws {
        let raw = EmailReaction.outgoing(
            emoji: "👍", reactingTo: message("a", from: "Alex <alias@example.com>", to: "marcus@example.com"),
            from: "Alex <you@example.com>", accountId: account, ownAddresses: ["alias@example.com"],
            messageId: "<new@example.com>")
        let text = try XCTUnwrap(String(data: raw, encoding: .utf8))
        XCTAssertTrue(text.contains("\r\nTo: alias@example.com, marcus@example.com\r\n"), text)
    }

    // MARK: - Gmail's full emoji picker (DEC-139)

    func testEmojiCatalogHasGmailsCategoriesAndOnlySendableEmoji() {
        XCTAssertEqual(EmojiCatalog.groups.map(\.title),
                       ["Smileys & People", "Animals & Nature", "Food & Drink", "Activity",
                        "Travel & Places", "Objects", "Symbols", "Flags"])
        XCTAssertTrue(EmojiCatalog.groups.allSatisfy { !$0.emoji.isEmpty })
        let all = EmojiCatalog.groups.flatMap(\.emoji)
        XCTAssertGreaterThan(all.count, 1_800)
        XCTAssertEqual(Set(all.map(\.emoji)).count, all.count, "each emoji once")
        XCTAssertEqual(all.first?.emoji, "😀")
        for item in all {
            XCTAssertTrue(EmailReaction.isSingleEmoji(item.emoji), "\(item.name) is sendable")
            XCTAssertFalse(item.emoji.unicodeScalars.contains { (0x1F3FB...0x1F3FF).contains($0.value) },
                           "no skin-tone variant: \(item.name)")
        }
        XCTAssertTrue(EmojiCatalog.groups[7].emoji.contains { $0.name == "flag: Italy" })
        XCTAssertTrue(EmojiCatalog.quickReactions.allSatisfy { quick in all.contains { $0.emoji == quick } })
    }

    func testEmojiSearchMatchesEveryWordOfTheName() {
        XCTAssertEqual(EmojiCatalog.search("face with open mouth").map(\.emoji), ["🫢", "😮", "😦"],
                       "every word, in catalog order")
        XCTAssertTrue(EmojiCatalog.search("men's room").contains { $0.emoji == "🚹" }, "a typed apostrophe")
        XCTAssertTrue(EmojiCatalog.search("  OPEN   mouth ").contains { $0.emoji == "😮" })
        XCTAssertTrue(EmojiCatalog.search("pinata").contains { $0.emoji == "🪅" }, "accents ignored")
        XCTAssertEqual(EmojiCatalog.search(""), [])
        XCTAssertEqual(EmojiCatalog.search("no such emoji name"), [])
    }

    // MARK: - Parser, list and reading pane (app code)

    func testParserRecordsAReactionOnlyWithOneInReplyTo() throws {
        func gmessage(inReplyTo: String) throws -> GMessage {
            let headers = "[{\"name\":\"From\",\"value\":\"Sarah <sarah@example.com>\"},"
                + "{\"name\":\"In-Reply-To\",\"value\":\"\(inReplyTo)\"}]"
            return try JSONDecoder().decode(GMessage.self, from: Data("""
                {"id":"r1","threadId":"t1","labelIds":["INBOX"],"internalDate":"0",
                 "payload":{"mimeType":"multipart/alternative","headers":\(headers),
                            "parts":[\(text),\(reactionPart()),\(html)]}}
                """.utf8))
        }
        let (parsed, attachments) = MessageParser.parse(try gmessage(inReplyTo: "<a@example.com>"),
                                                        accountId: account, pgp: false)
        XCTAssertEqual(parsed.reactionEmoji, "🎉")
        XCTAssertEqual(parsed.reactionTo, "<a@example.com>")
        XCTAssertEqual(parsed.bodyText, "hi", "the fallback is the body")
        XCTAssertTrue(attachments.isEmpty, "the part is not an attachment")
        for value in ["", "<a@example.com> <b@example.com>"] {
            let (plain, _) = MessageParser.parse(try gmessage(inReplyTo: value), accountId: account, pgp: false)
            XCTAssertNil(plain.reactionEmoji, value)
            XCTAssertNil(plain.reactionTo, value)
        }
    }

    private func makeDB(_ messages: [Message]) throws -> DatabaseQueue {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        try q.write { db in
            try Account(id: self.account, displayName: "P", historyId: nil,
                        lastSyncAt: nil, senderName: "").save(db)
            for m in messages {
                try m.insert(db)
                try MessageBody(messageId: m.id, bodyText: "body", bodyHTML: nil).insert(db)
            }
            try SyncEngine.deriveThreads(db, for: ["\(self.account):t1"], accountId: self.account)
        }
        return q
    }

    /// Messages as Gmail sends them, parsed and stored through the sync
    /// write path on a fresh database.
    private func syncedDB(_ gmessages: [String]) throws -> DatabaseQueue {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        let items = try gmessages.map { json -> SyncEngine.PendingUpsert in
            let (m, a) = MessageParser.parse(try JSONDecoder().decode(GMessage.self, from: Data(json.utf8)),
                                             accountId: account, pgp: false)
            return SyncEngine.PendingUpsert(message: m, attachments: a)
        }
        try q.write { db in
            try Account(id: self.account, displayName: "P", historyId: nil,
                        lastSyncAt: nil, senderName: "").save(db)
            try SyncEngine.upsertDerivingThreads(db, items: items, accountId: self.account)
        }
        return q
    }

    private func gmessage(_ id: String, from: String, labels: [String], date: Int, snippet: String,
                          inReplyTo: String? = nil, parts: String) -> String {
        let reply = inReplyTo.map { ",{\"name\":\"In-Reply-To\",\"value\":\"\($0)\"}" } ?? ""
        let labelList = labels.map { "\"\($0)\"" }.joined(separator: ",")
        return """
            {"id":"\(id)","threadId":"t1","labelIds":[\(labelList)],"snippet":"\(snippet)",
             "internalDate":"\(date)",
             "payload":{"mimeType":"multipart/alternative","headers":[
               {"name":"From","value":"\(from)"},{"name":"Subject","value":"Intro"},
               {"name":"Message-ID","value":"<\(id)@example.com>"}\(reply)],
              "parts":[\(parts)]}}
            """
    }

    /// A reaction received counts like a reply for the conversation's place,
    /// as in Gmail (DEC-165): back in the Inbox, unread, first by its date,
    /// with Gmail's snippet. It stays a chip: not counted as a message.
    func testReceivedReactionBringsTheConversationBackToTheInbox() throws {
        let q = try syncedDB([
            gmessage("a", from: "Alex <you@example.com>", labels: ["SENT"], date: 1_800_000_000_000,
                     snippet: "Here is the intro", parts: "\(text),\(html)"),
            gmessage("r1", from: "Sarah <sarah@example.com>", labels: ["INBOX", "UNREAD", "CATEGORY_PERSONAL"],
                     date: 1_800_007_200_000, snippet: "🎉 Sarah reacted via Gmail",
                     inReplyTo: "<a@example.com>", parts: "\(text),\(reactionPart()),\(html)"),
        ])
        let inbox = try q.read { try ThreadListQuery.inbox(now: self.base).fetchAll($0) }
        let thread = try XCTUnwrap(inbox.first, "the conversation is in the Inbox")
        XCTAssertTrue(thread.isUnread)
        XCTAssertEqual(thread.lastDate, base.addingTimeInterval(7200))
        XCTAssertEqual(thread.lastInboundDate, base.addingTimeInterval(7200), "notifies as new mail")
        XCTAssertEqual(thread.snippet, "🎉 Sarah reacted via Gmail")
        XCTAssertEqual(thread.messageCount, 1, "the reaction is a chip, not a message")
        XCTAssertEqual(thread.participants, "me")
        let payload = try q.read {
            try ThreadDetailRepository.fetchPayload(threadId: "\(self.account):t1", db: $0)
        }
        XCTAssertEqual(payload.messages.map(\.gmailId), ["a"])
        XCTAssertEqual(payload.reactionsByMessageId["\(account):a"]?.map(\.emoji), ["🎉"])
    }

    /// The user's own reaction (SENT only) does not put the conversation in
    /// the Inbox, nor make it unread or look like a reply.
    func testOwnReactionDoesNotBringTheConversationToTheInbox() throws {
        let q = try makeDB([
            message("a", labels: ""),
            message("r1", from: "Alex <you@example.com>", to: "Marcus Bell <marcus@example.com>",
                    hour: 2, labels: "SENT", reaction: ("🎉", "<a@example.com>")),
        ])
        let thread = try XCTUnwrap(try q.read { try MailThread.fetchOne($0, key: "\(self.account):t1") })
        XCTAssertFalse(thread.inInbox)
        XCTAssertFalse(thread.isUnread)
        XCTAssertEqual(thread.lastInboundDate, base, "the original's date: no new-mail notification")
        XCTAssertEqual(thread.messageCount, 1)
    }

    /// A thread cached before DEC-165 (reaction left out of its place) is
    /// derived again by the one-time pass at launch, unless an edit is
    /// queued for it (its message rows predate the edit).
    func testCachedReactionThreadIsDerivedAgain() async throws {
        try await assertRederived(queuedEdit: false)
        try await assertRederived(queuedEdit: true)
    }

    private func assertRederived(queuedEdit: Bool) async throws {
        let q = try makeDB([
            message("a", labels: "SENT"),
            message("r1", from: "Sarah <sarah@example.com>", hour: 2, labels: "INBOX UNREAD",
                    reaction: ("🎉", "<a@example.com>")),
        ])
        try await q.write { db in
            try db.execute(sql: "UPDATE thread SET inInbox = 0, isUnread = 0, lastInboundDate = NULL")
            if queuedEdit {
                try PendingThreadOp.enqueue(db, accountId: self.account, gmailThreadId: "t1",
                                            change: .modify(add: [], remove: ["INBOX", "UNREAD"]))
            }
        }
        let engine = SyncEngine(accountId: account,
                                client: GmailClient(accountEmail: account,
                                                    testSession: URLSession(configuration: .ephemeral),
                                                    testAccessToken: "test-token"),
                                db: q)
        try await engine.rederiveReactionThreads()
        let row = try await q.read { try MailThread.fetchOne($0, key: "\(self.account):t1") }
        let thread = try XCTUnwrap(row)
        XCTAssertEqual(thread.inInbox, !queuedEdit)
        XCTAssertEqual(thread.isUnread, !queuedEdit)
        XCTAssertEqual(thread.lastInboundDate, queuedEdit ? nil : base.addingTimeInterval(7200))
    }

    func testReadingPanePayloadHoldsReactionsUnderTheirMessage() throws {
        let q = try makeDB([
            message("a"),
            message("r1", from: "Sarah <sarah@example.com>", hour: 1, reaction: ("🎉", "<a@example.com>")),
        ])
        let payload = try q.read {
            try ThreadDetailRepository.fetchPayload(threadId: "\(self.account):t1", db: $0)
        }
        XCTAssertEqual(payload.messages.map(\.gmailId), ["a"])
        XCTAssertEqual(payload.reactionsByMessageId["\(account):a"]?.map(\.emoji), ["🎉"])
        XCTAssertEqual(payload.suppressingDrafts(["\(account):a"]).reactionsByMessageId, [:])
    }
}
