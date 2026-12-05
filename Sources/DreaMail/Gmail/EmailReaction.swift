import Foundation

/// Gmail's emoji reactions (DEC-133), in the format Google documents for
/// other mail clients (developers.google.com/workspace/gmail/reactions/format):
/// a reply in the same conversation whose `In-Reply-To` names the message
/// reacted to, with a `text/vnd.google.email-reaction+json` part
/// `{"emoji": "…", "version": 1}` between its text/plain and text/html
/// fallbacks.
///
/// The JSON comes from whoever sent the mail: it is read strictly (size,
/// version, exactly one emoji), never logged, and the emoji is only ever
/// shown as plain text.
enum EmailReaction {
    static let mimeType = "text/vnd.google.email-reaction+json"
    static let version = 1
    /// A valid part is a few dozen bytes; anything larger is not one.
    static let maxJSONBytes = 1_024
    /// The longest emoji sequences (a family with skin tones, a tag flag)
    /// stay under 50 bytes of UTF-8.
    static let maxEmojiBytes = 64
    static let maxEmojiScalars = 16
    /// Google's limits: at most 20 recipients in To and Cc, and at most 20
    /// reactions from one person to one message.
    static let maxRecipients = 20
    static let maxReactionsPerUser = 20

    // MARK: - Reading

    private struct Payload: Codable {
        let emoji: String
        let version: Int
    }

    /// The emoji of a reaction part, or nil when the part is not a valid
    /// reaction: malformed JSON, `version` missing, not the integer 1, or
    /// `emoji` not exactly one emoji.
    static func emoji(fromJSON data: Data) -> String? {
        guard !data.isEmpty, data.count <= maxJSONBytes,
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.version == version,
              isSingleEmoji(payload.emoji) else { return nil }
        return payload.emoji
    }

    /// Exactly one grapheme cluster, made only of emoji code points and the
    /// joiners, selectors, keycap and tag characters emoji sequences use
    /// (Unicode TS #51), and shown as an emoji: never a digit, a letter, a
    /// control character or markup.
    static func isSingleEmoji(_ text: String) -> Bool {
        let scalars = text.unicodeScalars
        guard text.count == 1, text.utf8.count <= maxEmojiBytes,
              scalars.count <= maxEmojiScalars, let first = scalars.first else { return false }
        for scalar in scalars {
            switch scalar.value {
            case 0x200D, 0xFE0F, 0x20E3, 0xE0020...0xE007F: continue
            default:
                guard scalar.properties.isEmoji else { return false }
            }
        }
        if first.properties.isEmojiPresentation { return true }
        // Text-default emoji (❤, ☺, keycaps) need the emoji selector or
        // the keycap mark to be shown as emoji.
        return first.properties.isEmoji
            && scalars.contains { $0.value == 0xFE0F || $0.value == 0x20E3 }
    }

    /// The single message ID of an `In-Reply-To` value (`<id@host>`), or nil
    /// when there is none or more than one: Google requires exactly one.
    static func singleMessageId(_ inReplyTo: String) -> String? {
        let value = inReplyTo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix("<"), value.hasSuffix(">"), value.count > 2 else { return nil }
        let inner = value.dropFirst().dropLast()
        guard !inner.contains(where: { $0 == "<" || $0 == ">" || $0.isWhitespace }) else { return nil }
        return value
    }

    /// The emoji of a message's reaction part (`payload` is the message's
    /// MIME tree), or nil. The part is the message's top part, or a part of
    /// a multipart (not inside an attached message) that is not an
    /// attachment. Its content must be in the payload: a part Gmail left
    /// out as an attachment is not read.
    static func emoji(in payload: GMessage.Part?) -> String? {
        guard let payload else { return nil }
        if let data = reactionData(payload) { return emoji(fromJSON: data) }
        return emojiInChildren(of: payload, depth: 0)
    }

    private static func emojiInChildren(of part: GMessage.Part, depth: Int) -> String? {
        guard depth < 8, (part.mimeType ?? "").lowercased().hasPrefix("multipart/") else { return nil }
        for child in part.parts ?? [] {
            if let data = reactionData(child) {
                guard !isAttachment(child) else { continue }
                return emoji(fromJSON: data)
            }
            if let found = emojiInChildren(of: child, depth: depth + 1) { return found }
        }
        return nil
    }

    private static func reactionData(_ part: GMessage.Part) -> Data? {
        guard let type = part.mimeType, type.lowercased() == mimeType,
              let encoded = part.body?.data, encoded.utf8.count <= maxJSONBytes * 2 else { return nil }
        return MessageParser.decodeBase64URLData(encoded)
    }

    private static func isAttachment(_ part: GMessage.Part) -> Bool {
        let disposition = part.headers?.first {
            $0.name.caseInsensitiveCompare("Content-Disposition") == .orderedSame
        }?.value ?? ""
        return disposition.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment")
    }

    // MARK: - In a conversation

    /// A reaction message, as shown under the message it reacts to.
    struct Reaction: Equatable, Hashable, Sendable {
        /// Local id of the reaction message.
        let messageId: String
        let emoji: String
        let fromHeader: String
        let date: Date
    }

    /// One chip under a message: an emoji, how many reacted with it and who.
    struct Chip: Equatable, Identifiable {
        var id: String { emoji }
        let emoji: String
        /// The `From` of each person who reacted, earliest first, each once.
        let reactors: [String]
        let includesOwn: Bool
        var count: Int { reactors.count }
    }

    /// The conversation without its reaction messages, and the reactions by
    /// the local id of the message they react to. As Gmail: a reaction whose
    /// `In-Reply-To` names no message shown in the conversation (deleted,
    /// not synced) is shown as an ordinary message. Order is kept.
    static func split(_ messages: [Message]) -> (shown: [Message], reactions: [String: [Reaction]]) {
        var targetByMessageId: [String: String] = [:]
        for message in messages where message.reactionEmoji == nil {
            let key = message.messageIdHeader.trimmingCharacters(in: .whitespaces)
            if !key.isEmpty, targetByMessageId[key] == nil { targetByMessageId[key] = message.id }
        }
        var shown: [Message] = []
        var reactions: [String: [Reaction]] = [:]
        for message in messages {
            guard let emoji = message.reactionEmoji, let to = message.reactionTo,
                  let target = targetByMessageId[to], target != message.id else {
                shown.append(message)
                continue
            }
            reactions[target, default: []].append(Reaction(
                messageId: message.id, emoji: emoji,
                fromHeader: message.fromHeader, date: message.date))
        }
        return (shown, reactions)
    }

    /// The chips under one message: one per emoji, in the order the emoji
    /// first came, each person counted once per emoji.
    static func chips(_ reactions: [Reaction], ownAddresses: Set<String>) -> [Chip] {
        let own = Set(ownAddresses.map { $0.lowercased() })
        var order: [String] = []
        var reactors: [String: [String]] = [:]
        var seen: [String: Set<String>] = [:]
        for reaction in reactions.sorted(by: { $0.date < $1.date }) {
            let address = MessageParser.emailAddress(reaction.fromHeader).lowercased()
            if reactors[reaction.emoji] == nil { order.append(reaction.emoji) }
            guard seen[reaction.emoji, default: []].insert(address).inserted else { continue }
            reactors[reaction.emoji, default: []].append(reaction.fromHeader)
        }
        return order.map { emoji in
            let list = reactors[emoji] ?? []
            return Chip(emoji: emoji, reactors: list,
                        includesOwn: list.contains {
                            own.contains(MessageParser.emailAddress($0).lowercased())
                        })
        }
    }

    /// How many reactions the user sent to one message.
    static func ownCount(_ reactions: [Reaction], ownAddresses: Set<String>) -> Int {
        let own = Set(ownAddresses.map { $0.lowercased() })
        return reactions.filter {
            own.contains(MessageParser.emailAddress($0.fromHeader).lowercased())
        }.count
    }

    // MARK: - Sending

    /// Why a message offers no reaction (the button is disabled and its
    /// tooltip says why, as Gmail's).
    enum Unavailable: Equatable {
        case noMessageId
        case mailingList
        case tooManyRecipients
        case notInToOrCc
        case alias
        case replyToDiffers
        case tooManyReactions
        case openPGP

        var help: String {
            switch self {
            case .noMessageId: return "You can't react to this message"
            case .mailingList: return "You can't react to messages sent to a group or a mailing list"
            case .tooManyRecipients: return "You can't react to messages sent to more than \(EmailReaction.maxRecipients) recipients"
            case .notInToOrCc: return "You can't react to messages where you're in Bcc"
            case .alias: return "You can't react to messages sent to one of your aliases"
            case .replyToDiffers: return "You can't react because the sender set a different reply-to address"
            case .tooManyReactions: return "You can't send more than \(EmailReaction.maxReactionsPerUser) reactions to the same message"
            case .openPGP: return "You can't react to encrypted or signed messages"
            }
        }
    }

    /// Whether the user may react to `message`, by Google's limits plus
    /// DreaMail's own (DEC-133: never on OpenPGP mail). `accountId` is the
    /// mailbox's own address, `ownAddresses` it and its send-as aliases.
    /// The user's own messages skip the checks about the user as a
    /// recipient (Bcc, alias, Reply-To).
    static func unavailable(_ message: Message, accountId: String, ownAddresses: Set<String>,
                            openPGP: Bool, ownReactionCount: Int) -> Unavailable? {
        if openPGP || message.isEncrypted == true || message.isPGPMIME == true { return .openPGP }
        if singleMessageId(message.messageIdHeader) == nil { return .noMessageId }
        let precedence = (message.precedence ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if !(message.listUnsubscribe ?? "").isEmpty || precedence == "list" || precedence == "bulk" {
            return .mailingList
        }
        let recipients = addresses(message.toHeader + "," + message.ccHeader)
        if Set(recipients).count > maxRecipients { return .tooManyRecipients }
        let own = Set(ownAddresses.map { $0.lowercased() }).union([accountId.lowercased()])
        let sender = MessageParser.emailAddress(message.fromHeader).lowercased()
        if !own.contains(sender) {
            if !recipients.contains(accountId.lowercased()) {
                return recipients.contains(where: own.contains) ? .alias : .notInToOrCc
            }
            let replyTo = Set(addresses(message.replyToHeader ?? ""))
            if !replyTo.isEmpty, replyTo != [sender] { return .replyToDiffers }
        }
        if ownReactionCount >= maxReactionsPerUser { return .tooManyReactions }
        return nil
    }

    private static func addresses(_ header: String) -> [String] {
        MessageParser.splitAddresses(header)
            .map { MessageParser.emailAddress($0).lowercased() }
            .filter { $0.contains("@") }
    }

    /// The reaction part's JSON, keys sorted: `{"emoji":"…","version":1}`.
    static func json(emoji: String) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(Payload(emoji: emoji, version: version))) ?? Data()
    }

    /// The text/plain fallback, for mail clients without reactions.
    static func fallbackText(emoji: String, senderName: String) -> String {
        "\(emoji)\n\n\(senderName) reacted to your message"
    }

    /// The text/html fallback. The name is escaped; the emoji is one emoji.
    static func fallbackHTML(emoji: String, senderName: String) -> String {
        "<div dir=\"auto\"><p style=\"font-size:32px;margin:0\">\(ComposeQuote.escapeHTML(emoji))</p>"
            + "<p>\(ComposeQuote.escapeHTML(senderName)) reacted to your message</p></div>"
    }

    /// The reaction sent in this session, merged into the synced ones:
    /// kept until Gmail's copy of it (the same emoji from the user) syncs.
    static func merged(_ synced: [Reaction], local: [Reaction],
                       ownAddresses: Set<String>) -> [Reaction] {
        let own = Set(ownAddresses.map { $0.lowercased() })
        let ownEmoji = Set(synced.filter {
            own.contains(MessageParser.emailAddress($0.fromHeader).lowercased())
        }.map(\.emoji))
        return synced + local.filter { !ownEmoji.contains($0.emoji) }
    }

    /// The whole reaction message to `message`: a reply to everyone Reply
    /// all would answer, in its conversation, with the reaction part
    /// between its text and HTML fallbacks. `from` is the sender's From.
    static func outgoing(emoji: String, reactingTo message: Message, from: String,
                         ownAddresses: Set<String>, messageId: String,
                         boundary: () -> String = MIMEBuilder.newBoundary) -> Data {
        let recipients = ReplyRecipients.compute(for: message, ownAddresses: ownAddresses,
                                                 replyAll: true)
        let name = MessageParser.displayName(fromHeader: from)
        let envelope = MIMEBuilder.Envelope(
            from: from,
            to: recipients.to.joined(separator: ", "),
            cc: recipients.cc.joined(separator: ", "),
            subject: subject(replyingTo: message.subject),
            inReplyTo: message.messageIdHeader,
            references: message.referencesHeader,
            messageId: messageId)
        let content = MIMEBuilder.Content(
            bodyText: fallbackText(emoji: emoji, senderName: name),
            bodyHTML: fallbackHTML(emoji: emoji, senderName: name),
            reactionJSON: json(emoji: emoji))
        return MIMEBuilder.build(envelope, content, boundary: boundary)
    }

    /// `Re: ` before the subject, unless it starts with it already.
    static func subject(replyingTo subject: String) -> String {
        subject.lowercased().hasPrefix("re:") ? subject : "Re: \(subject)"
    }
}
