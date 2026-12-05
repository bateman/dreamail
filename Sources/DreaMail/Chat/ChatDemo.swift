import Foundation

/// Fictional conversations for the demo inbox and the UI tests
/// (`DREAMAIL_DEMO=1`, `docs/chat-analysis.md` §17). Only `example.com`
/// people. Never the network: `transport` answers in memory.
enum ChatDemo {
    static let account = DemoSeed.account
    static let secondAccount = DemoSeed.secondAccount

    static func spaces(now: Date) -> [ChatSpaceItem] {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        return [
            ChatSpaceItem(accountId: account, name: "spaces/demoAda", kind: .directMessage,
                          displayName: "Ada Example", lastActive: ago(5),
                          preview: "Ada: Here is the report draft", unread: true),
            ChatSpaceItem(accountId: account, name: "spaces/demoBo", kind: .directMessage,
                          displayName: "Bo Example", lastActive: ago(90),
                          preview: "You: See you tomorrow", historyOff: true),
            ChatSpaceItem(accountId: account, name: "spaces/demoTrip", kind: .groupChat,
                          displayName: "Ada, Bo, Cy", lastActive: ago(240),
                          preview: "Cy: Tickets are booked", memberCount: 3),
            ChatSpaceItem(accountId: account, name: "spaces/demoGarden", kind: .space,
                          displayName: "Garden club", lastActive: ago(30),
                          preview: "Dee: @You can you bring the seeds?", unread: true,
                          mentioned: true, memberCount: 12),
            ChatSpaceItem(accountId: account, name: "spaces/demoBooks", kind: .space,
                          displayName: "Book circle", lastActive: ago(60 * 26),
                          preview: "Eli: Next title in the thread", unread: true, memberCount: 8),
            // Never used (epoch): at the bottom, without time or preview.
            ChatSpaceItem(accountId: account, name: "spaces/demoFay", kind: .directMessage,
                          displayName: "Fay Example", lastActive: Date(timeIntervalSince1970: 0)),
            // A DM with a Chat app: never listed.
            ChatSpaceItem(accountId: account, name: "spaces/demoBot", kind: .directMessage,
                          displayName: "Helper app", lastActive: ago(1),
                          preview: "Helper app: Reminder", unread: true, isBotDm: true),
            // Listed only when the demo has its second account.
            ChatSpaceItem(accountId: secondAccount, name: "spaces/demoGus", kind: .directMessage,
                          displayName: "Gus Example", lastActive: ago(15),
                          preview: "Gus: Lunch on Friday?", unread: true),
        ]
    }

    static func messages(now: Date) -> [String: [ChatMessageItem]] {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        func key(_ name: String, _ acct: String = account) -> String { acct + "|" + name }
        let all: [String: [ChatMessageItem]] = [
            key("spaces/demoAda"): [
                ChatMessageItem(id: "a1", senderName: "You", isOwn: true, created: ago(20),
                                text: "Could you send the *report* when it is ready?"),
                ChatMessageItem(id: "a2", senderName: "Ada", isOwn: false, created: ago(6),
                                text: "Here is the report draft: <https://docs.example.com/report|report>"),
                ChatMessageItem(id: "a3", senderName: "Ada", isOwn: false, created: ago(5),
                                text: "", placeholder: "Attachment: report.pdf"),
                ChatMessageItem(id: "a5", senderName: "Ada", isOwn: false, created: ago(5),
                                text: "The numbers are in this sheet",
                                richLinks: [ChatRichLink(kind: .drive,
                                                         uri: "https://docs.google.com/spreadsheets/d/demoSheet/edit")]),
                ChatMessageItem(id: "a4", senderName: "Ada", isOwn: false, created: ago(5),
                                text: "Changes:\n* _new_ chart\n- ~old~ table removed\n```\ntotal = 42\n```",
                                edited: true),
            ],
            key("spaces/demoBo"): [
                ChatMessageItem(id: "b1", senderName: "Bo", isOwn: false, created: ago(95),
                                text: "Meeting at `10:00`?"),
                ChatMessageItem(id: "b2", senderName: "You", isOwn: true, created: ago(90),
                                text: "See you tomorrow"),
            ],
            key("spaces/demoTrip"): [
                ChatMessageItem(id: "t1", senderName: "Ada", isOwn: false, created: ago(250),
                                text: "Who books the train?"),
                ChatMessageItem(id: "t2", senderName: "Cy", isOwn: false, created: ago(240),
                                text: "Tickets are booked, details on https://travel.example.com/trip_2027/tickets."),
            ],
            key("spaces/demoGarden"): [
                ChatMessageItem(id: "g1", senderName: "Dee", isOwn: false, created: ago(40),
                                text: "", placeholder: "Message with a card"),
                ChatMessageItem(id: "g2", senderName: "Dee", isOwn: false, created: ago(30),
                                text: "@You can you bring the seeds?"),
            ],
            key("spaces/demoBooks"): [
                ChatMessageItem(id: "k1", senderName: "Eli", isOwn: false, created: ago(60 * 27),
                                text: "Vote for the **next title**", syntax: .markdown,
                                threadName: "spaces/demoBooks/threads/k1"),
                ChatMessageItem(id: "k2", senderName: "Eli", isOwn: false, created: ago(60 * 26),
                                text: "Next title in the thread", threadReply: true,
                                threadName: "spaces/demoBooks/threads/k1"),
            ],
            key("spaces/demoGus", secondAccount): [
                ChatMessageItem(id: "u1", senderName: "Gus", isOwn: false, created: ago(15),
                                text: "Lunch on Friday?"),
            ],
        ]
        return all.mapValues { items in
            items.map { item in
                var item = item
                item.reactions = (reactors[item.id] ?? []).map {
                    ChatReaction(emoji: $0.emoji, count: $0.names.count, mine: $0.names.contains("You"))
                }
                return item
            }
        }
    }

    /// Who reacted to the demo's messages, by message id.
    static let reactors: [String: [(emoji: String, names: [String])]] = [
        "a1": [("❤️", ["Ada"])],
        "a2": [("👍", ["You"])],
        "g2": [("😂", ["Dee", "Hal"])],
        "k1": [("👍", ["You", "Eli", "Fay"]), ("🎉", ["Eli"])],
        // More chips than one line of the card holds: they wrap.
        "t2": ["🎉", "✈️", "🚆", "👍", "❤️", "😂", "🙌", "🔥", "💯", "👏", "😮", "🙏"].map { (emoji: $0, names: ["Ada"]) }
            + [(emoji: "😀", names: ["Ada", "Bo", "You"])],
    ]

    /// The fake `spaces.messages.create`: echoes the message back, named
    /// from its `messageId`, as Google returns the created message. The
    /// fake reactions.create and .delete: the reaction back, named; an
    /// empty answer. Refuses anything else.
    static let transport = ChatTransport { request in
        guard let url = request.url, url.host == "chat.googleapis.com", url.path.hasPrefix("/v1/") else {
            throw ChatError.badResponse
        }
        let path = String(url.path.dropFirst("/v1/".count))
        let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        if path.hasSuffix("/reactions"), ChatClient.isMessageName(String(path.dropLast("/reactions".count))) {
            guard request.httpMethod == "POST", let body = request.httpBody,
                  var json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                  (json["emoji"] as? [String: Any])?["unicode"] is String else { throw ChatError.badResponse }
            json["name"] = path + "/demo-" + UUID().uuidString.lowercased()
            return (try JSONSerialization.data(withJSONObject: json), ok)
        }
        if ChatClient.isReactionName(path) {
            guard request.httpMethod == "DELETE" else { throw ChatError.badResponse }
            return (Data("{}".utf8), ok)
        }
        guard request.httpMethod == "POST", url.path.hasSuffix("/messages"),
              let messageId = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                  .queryItems?.first(where: { $0.name == "messageId" })?.value,
              let body = request.httpBody,
              var json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              json["text"] is String else {
            throw ChatError.badResponse
        }
        json["name"] = String(url.path.dropFirst("/v1/".count)) + "/" + messageId
        let reply = try JSONSerialization.data(withJSONObject: json)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (reply, response)
    }
}
