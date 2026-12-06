import CoreGraphics
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers

/// Fictional conversations for the demo inbox and the UI tests
/// (`DREAMAIL_DEMO=1`, `docs/chat-analysis.md` §17). Only `example.com`
/// people. Never the network: `transport` answers in memory.
enum ChatDemo {
    static let account = DemoSeed.account
    static let secondAccount = DemoSeed.secondAccount

    static func spaces(now: Date) -> [ChatSpaceItem] {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        let all = [
            ChatSpaceItem(accountId: account, name: "spaces/demoAda", kind: .directMessage,
                          displayName: "Ada Example", lastActive: ago(5),
                          preview: "Ada: Here is the report draft", unread: true),
            ChatSpaceItem(accountId: account, name: "spaces/demoBo", kind: .directMessage,
                          displayName: "Bo Example", lastActive: ago(90),
                          preview: "You: See you tomorrow", historyOff: true),
            ChatSpaceItem(accountId: account, name: "spaces/demoCy", kind: .directMessage,
                          displayName: "Cy Example", lastActive: ago(120),
                          preview: "Cy: Trip plan"),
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
        // A DM's other person: `spaces/demoAda` is with `users/demoAda`.
        return all.map { space in
            var space = space
            if space.kind == .directMessage { space.dmUser = "users/" + space.name.dropFirst("spaces/".count) }
            return space
        }
    }

    /// Whom the @mention list offers, by space; the user left out.
    static let members: [String: [ChatMember]] = {
        func m(_ first: String) -> ChatMember { ChatMember(user: "users/demo" + first, name: first + " Example") }
        return ["spaces/demoAda": [m("Ada")], "spaces/demoBo": [m("Bo")], "spaces/demoCy": [m("Cy")],
                "spaces/demoFay": [m("Fay")], "spaces/demoGus": [m("Gus")],
                "spaces/demoTrip": [m("Ada"), m("Bo"), m("Cy")],
                "spaces/demoGarden": [m("Ada"), m("Dee"), m("Eli"), m("Hal")],
                "spaces/demoBooks": [m("Bo"), m("Eli"), m("Fay")]]
    }()

    /// The demo's people with a photo, drawn here (never the network), by
    /// "account|users/{id}". Bo, Dee and Fay have none: initials.
    static func avatars() -> [String: Data] {
        let colors: [(String, String, (CGFloat, CGFloat, CGFloat))] = [
            (account, "users/demoAda", photoColor),
            (account, "users/demoCy", (0.10, 0.55, 0.55)),
            (account, "users/demoEli", (0.90, 0.60, 0.10)),
            (account, "users/demoMe", (0.20, 0.40, 0.85)),
            (secondAccount, "users/demoGus", (0.45, 0.30, 0.75)),
        ]
        var out: [String: Data] = [:]
        for (acct, user, color) in colors { out[acct + "|" + user] = portrait(color) }
        return out
    }

    /// Ada's background: the UI test finds it in her DM row.
    static let photoColor: (CGFloat, CGFloat, CGFloat) = (0.85, 0.25, 0.60)

    /// A head and shoulders on a flat color, 64 px.
    private static func portrait(_ color: (CGFloat, CGFloat, CGFloat)) -> Data? {
        let side = 64
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        ctx.setFillColor(red: 0.98, green: 0.92, blue: 0.85, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: 20, y: 30, width: 24, height: 24))
        ctx.fillEllipse(in: CGRect(x: 8, y: -20, width: 48, height: 44))
        guard let image = ctx.makeImage() else { return nil }
        return encode(image)
    }

    private static func encode(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    static func messages(now: Date) -> [String: [ChatMessageItem]] {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        func key(_ name: String, _ acct: String = account) -> String { acct + "|" + name }
        let all: [String: [ChatMessageItem]] = [
            key("spaces/demoAda"): [
                ChatMessageItem(id: "a1", senderName: "You", isOwn: true, senderUser: "users/demoMe", created: ago(20),
                                text: "Could you send the *report* when it is ready?"),
                ChatMessageItem(id: "a2", senderName: "Ada", isOwn: false, senderUser: "users/demoAda", created: ago(6),
                                text: "Here is the report draft: <https://docs.example.com/report|report>"),
                ChatMessageItem(id: "a3", senderName: "Ada", isOwn: false, senderUser: "users/demoAda", created: ago(5),
                                text: "", placeholder: "Attachment: report.pdf"),
                ChatMessageItem(id: "a5", senderName: "Ada", isOwn: false, senderUser: "users/demoAda", created: ago(5),
                                text: "The numbers are in this sheet",
                                richLinks: [ChatRichLink(kind: .drive,
                                                         uri: "https://docs.google.com/spreadsheets/d/demoSheet/edit")]),
                ChatMessageItem(id: "a4", senderName: "Ada", isOwn: false, senderUser: "users/demoAda", created: ago(5),
                                text: "Changes:\n* _new_ chart\n- ~old~ table removed\n```\ntotal = 42\n```",
                                edited: true),
            ],
            key("spaces/demoBo"): [
                ChatMessageItem(id: "b1", senderName: "Bo", isOwn: false, senderUser: "users/demoBo", created: ago(95),
                                text: "Meeting at `10:00`?"),
                ChatMessageItem(id: "b2", senderName: "You", isOwn: true, senderUser: "users/demoMe", created: ago(90),
                                text: "See you tomorrow"),
            ],
            // Images, a file and a Drive file (DEC-144); the fake transport
            // serves the media, drawn here.
            key("spaces/demoCy"): [
                ChatMessageItem(id: "c1", senderName: "Cy", isOwn: false, senderUser: "users/demoCy", created: ago(125),
                                text: "Photos from the hike",
                                attachments: [
                                    ChatAttachment(kind: .image, name: "lake.png", contentType: "image/png",
                                                   ref: Self.mediaPrefix + "lake"),
                                    ChatAttachment(kind: .image, name: "summit.png", contentType: "image/png",
                                                   ref: Self.mediaPrefix + "summit"),
                                ]),
                ChatMessageItem(id: "c2", senderName: "Cy", isOwn: false, senderUser: "users/demoCy", created: ago(121), text: "",
                                attachments: [
                                    ChatAttachment(kind: .file, name: "tickets.pdf", contentType: "application/pdf",
                                                   ref: Self.mediaPrefix + "tickets"),
                                ]),
                ChatMessageItem(id: "c3", senderName: "Cy", isOwn: false, senderUser: "users/demoCy", created: ago(120), text: "Trip plan",
                                attachments: [
                                    ChatAttachment(kind: .drive, name: "Trip plan",
                                                   contentType: "application/vnd.google-apps.document",
                                                   ref: "demoTripPlanDoc"),
                                ]),
            ],
            key("spaces/demoTrip"): [
                ChatMessageItem(id: "t1", senderName: "Ada", isOwn: false, senderUser: "users/demoAda", created: ago(250),
                                text: "Who books the train?"),
                ChatMessageItem(id: "t2", senderName: "Cy", isOwn: false, senderUser: "users/demoCy", created: ago(240),
                                text: "Tickets are booked, details on https://travel.example.com/trip_2027/tickets."),
            ],
            key("spaces/demoGarden"): [
                ChatMessageItem(id: "g1", senderName: "Dee", isOwn: false, senderUser: "users/demoDee", created: ago(40),
                                text: "", placeholder: "Message with a card"),
                // A link whose preview card comes from `linkTransport`.
                ChatMessageItem(id: "g3", senderName: "Dee", isOwn: false, senderUser: "users/demoDee", created: ago(35),
                                text: "Route for Saturday's walk: \(Self.linkPage)"),
                ChatMessageItem(id: "g2", senderName: "Dee", isOwn: false, senderUser: "users/demoDee", created: ago(30),
                                text: "@You can you bring the seeds?"),
            ],
            key("spaces/demoBooks"): [
                ChatMessageItem(id: "k1", senderName: "Eli", isOwn: false, senderUser: "users/demoEli", created: ago(60 * 27),
                                text: "Vote for the **next title**", syntax: .markdown,
                                threadName: "spaces/demoBooks/threads/k1"),
                ChatMessageItem(id: "k2", senderName: "Eli", isOwn: false, senderUser: "users/demoEli", created: ago(60 * 26),
                                text: "Next title in the thread", threadReply: true,
                                threadName: "spaces/demoBooks/threads/k1"),
            ],
            key("spaces/demoGus", secondAccount): [
                ChatMessageItem(id: "u1", senderName: "Gus", isOwn: false, senderUser: "users/demoGus", created: ago(15),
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

    /// The demo's media resource names.
    static let mediaPrefix = "demo-media/"

    /// What the fake media.download serves, drawn here (never the
    /// network): two landscapes as PNG, a one-page PDF, and what was
    /// uploaded in this run.
    static func media(_ resourceName: String) -> Data? {
        switch resourceName {
        case mediaPrefix + "lake": return png(sky: (0.45, 0.70, 0.95), land: (0.15, 0.45, 0.65))
        case mediaPrefix + "summit": return png(sky: (0.98, 0.75, 0.45), land: (0.40, 0.35, 0.30))
        case mediaPrefix + "tickets": return pdf()
        default: return uploaded.withLock { $0[resourceName] }
        }
    }

    /// The fake media.upload's files, in memory for the run.
    private static let uploaded = OSAllocatedUnfairLock(initialState: [String: Data]())

    /// The file part of a `multipart/related` upload body.
    static func uploadedFile(_ body: Data, boundary: String) -> Data? {
        guard let second = body.range(of: Data("\r\n--\(boundary)\r\n".utf8)),
              let headers = body.range(of: Data("\r\n\r\n".utf8), in: second.upperBound..<body.endIndex),
              let close = body.range(of: Data("\r\n--\(boundary)--".utf8), options: .backwards),
              close.lowerBound >= headers.upperBound else { return nil }
        return body.subdata(in: headers.upperBound..<close.lowerBound)
    }

    /// The fake media.upload: keeps the file, names it like the demo's
    /// media.
    private static func upload(_ request: URLRequest, url: URL) throws -> (Data, URLResponse) {
        guard request.httpMethod == "POST", url.path.hasSuffix("/attachments:upload"),
              ChatClient.isSpaceName(String(url.path.dropFirst("/upload/v1/".count).dropLast("/attachments:upload".count))),
              let body = request.httpBody,
              let boundary = request.value(forHTTPHeaderField: "Content-Type")?
                  .components(separatedBy: "boundary=").last,
              let file = uploadedFile(body, boundary: boundary) else { throw ChatError.badResponse }
        let name = mediaPrefix + "upload-" + UUID().uuidString.lowercased()
        uploaded.withLock { $0[name] = file }
        let json = try JSONSerialization.data(withJSONObject: [
            "attachmentDataRef": ["resourceName": name, "attachmentUploadToken": "demo-token"]])
        return (json, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    private static func png(sky: (CGFloat, CGFloat, CGFloat), land: (CGFloat, CGFloat, CGFloat)) -> Data? {
        let width = 480, height = 320
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(red: sky.0, green: sky.1, blue: sky.2, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: land.0, green: land.1, blue: land.2, alpha: 1)
        ctx.move(to: CGPoint(x: 0, y: 0))
        ctx.addLine(to: CGPoint(x: 0, y: 140))
        ctx.addLine(to: CGPoint(x: 180, y: 250))
        ctx.addLine(to: CGPoint(x: 300, y: 170))
        ctx.addLine(to: CGPoint(x: 400, y: 220))
        ctx.addLine(to: CGPoint(x: 480, y: 150))
        ctx.addLine(to: CGPoint(x: 480, y: 0))
        ctx.fillPath()
        guard let image = ctx.makeImage() else { return nil }
        return encode(image)
    }

    private static func pdf() -> Data? {
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        guard let consumer = CGDataConsumer(data: out),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        ctx.fill(CGRect(x: 20, y: 120, width: 260, height: 60))
        ctx.endPDFPage()
        ctx.closePDF()
        return out as Data
    }

    /// The demo's linked page, and what its fake site serves (DEC-147).
    static let linkPage = "https://trails.example.org/lake-loop"
    static let linkImage = "https://trails.example.org/images/lake-loop.png"
    /// The image's green: the UI test finds it in the card.
    static let linkImageSky: (CGFloat, CGFloat, CGFloat) = (0.45, 0.85, 0.35)

    /// The fake web for link previews: the page (its image relative, so
    /// it is resolved as a real one) and the image, drawn here; 404 for
    /// anything else. Every name "resolves" to a public address. Never the
    /// network.
    static let linkTransport = RemoteImageTransport(fetch: { request, _, _ in
        let url = request.url ?? URL(string: linkPage)!
        func reply(_ status: Int, _ type: String, _ body: Data?) -> (Data, URLResponse) {
            (body ?? Data(), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                             headerFields: ["Content-Type": type])!)
        }
        switch url.absoluteString {
        case linkPage:
            return reply(200, "text/html; charset=utf-8", Data("""
                <!doctype html><html><head><title>Lake Loop | Example Trails</title>
                <meta property="og:site_name" content="Example Trails">
                <meta property="og:title" content="Lake Loop &amp; Ridge Trail">
                <meta property="og:description" content="An easy 8 km walk around the lake, with a view from the ridge.">
                <meta property="og:image" content="/images/lake-loop.png">
                </head><body><h1>Lake Loop</h1></body></html>
                """.utf8))
        case linkImage:
            return reply(200, "image/png", png(sky: linkImageSky, land: (0.15, 0.45, 0.20)))
        default:
            return reply(404, "text/html", nil)
        }
    }, resolve: { _ in [[93, 184, 216, 34]] })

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
    /// empty answer. The fake media.upload keeps the file in memory.
    /// Refuses anything else.
    static let transport = ChatTransport { request in
        if let url = request.url, url.host == "chat.googleapis.com", url.path.hasPrefix("/upload/v1/") {
            return try ChatDemo.upload(request, url: url)
        }
        guard let url = request.url, url.host == "chat.googleapis.com", url.path.hasPrefix("/v1/") else {
            throw ChatError.badResponse
        }
        let path = String(url.path.dropFirst("/v1/".count))
        let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        if path.hasPrefix("media/") {
            guard request.httpMethod == "GET", let data = ChatDemo.media(String(path.dropFirst("media/".count))) else {
                throw ChatError.badResponse
            }
            return (data, ok)
        }
        if path.hasSuffix("/reactions"), ChatClient.isMessageName(String(path.dropLast("/reactions".count))) {
            guard request.httpMethod == "POST", let body = request.httpBody,
                  var json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                  (json["emoji"] as? [String: Any])?["unicode"] is String else { throw ChatError.badResponse }
            json["name"] = path + "/demo-" + UUID().uuidString.lowercased()
            return (try JSONSerialization.data(withJSONObject: json), ok)
        }
        // The fake messages.patch (text only) and .delete (DEC-154).
        if ChatClient.isMessageName(path) {
            if request.httpMethod == "DELETE" { return (Data("{}".utf8), ok) }
            guard request.httpMethod == "PATCH", url.query == "updateMask=text", let body = request.httpBody,
                  let text = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["text"] as? String
            else { throw ChatError.badResponse }
            let reply = ["name": path, "text": text, "lastUpdateTime": ChatClient.formatTime(Date())]
            return (try JSONSerialization.data(withJSONObject: reply), ok)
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
              json["text"] is String || json["attachment"] is [Any] else {
            throw ChatError.badResponse
        }
        json["name"] = String(url.path.dropFirst("/v1/".count)) + "/" + messageId
        let reply = try JSONSerialization.data(withJSONObject: json)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (reply, response)
    }
}
