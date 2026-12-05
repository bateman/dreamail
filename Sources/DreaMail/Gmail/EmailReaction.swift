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
        let scalars = Array(text.unicodeScalars)
        guard text.count == 1, text.utf8.count <= maxEmojiBytes,
              scalars.count <= maxEmojiScalars, let first = scalars.first else { return false }
        // A keycap: one of 0-9 # *, the emoji selector, the keycap mark.
        if scalars.count == 3, "0123456789#*".unicodeScalars.contains(first),
           scalars[1].value == 0xFE0F, scalars[2].value == 0x20E3 { return true }
        // Tag characters only in a tag flag: 🏴, tags, then the cancel tag.
        let tags = scalars.indices.filter { (0xE0020...0xE007F).contains(scalars[$0].value) }
        if !tags.isEmpty {
            guard first.value == 0x1F3F4, tags == Array(1..<scalars.count),
                  scalars.last?.value == 0xE007F, scalars.count >= 4 else { return false }
            return true
        }
        for (index, scalar) in scalars.enumerated() {
            switch scalar.value {
            case 0x200D:
                guard index > 0, index < scalars.count - 1 else { return false }
            case 0xFE0F:
                // Right after an emoji, never a selector of its own.
                guard index > 0, scalars[index - 1].properties.isEmoji else { return false }
            default:
                // Digits, # and * are "emoji" only inside a keycap.
                guard scalar.properties.isEmoji,
                      !"0123456789#*".unicodeScalars.contains(scalar) else { return false }
            }
        }
        if first.properties.isEmojiPresentation { return true }
        // Text-default emoji (❤, ✌) need the emoji selector or a skin tone
        // to show as emoji.
        return scalars.count > 1
            && (scalars[1].value == 0xFE0F || scalars[1].properties.isEmojiModifier)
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
        /// Sent by the user: the message carries Gmail's SENT label (a From
        /// alone can be forged), or it was sent in this session.
        var isOwn = false
    }

    /// One chip under a message: an emoji, how many reacted with it and who.
    struct Chip: Equatable, Identifiable {
        var id: String { emoji }
        let emoji: String
        /// Everyone else who reacted with it, earliest first, each once.
        let reactors: [String]
        let includesOwn: Bool
        var count: Int { reactors.count + (includesOwn ? 1 : 0) }
    }

    /// The conversation without its reaction messages, and the reactions by
    /// the local id of the message they react to. As Gmail: a reaction whose
    /// `In-Reply-To` names no message shown in the conversation (deleted,
    /// not synced) is shown as an ordinary message. Order is kept.
    static func split(_ messages: [Message]) -> (shown: [Message], reactions: [String: [Reaction]]) {
        var targetByMessageId: [String: String] = [:]
        for message in messages where !isReaction(message) {
            let key = message.messageIdHeader.trimmingCharacters(in: .whitespaces)
            if !key.isEmpty, targetByMessageId[key] == nil { targetByMessageId[key] = message.id }
        }
        var shown: [Message] = []
        var reactions: [String: [Reaction]] = [:]
        for message in messages {
            guard isReaction(message), let emoji = message.reactionEmoji,
                  let to = message.reactionTo,
                  let target = targetByMessageId[to], target != message.id else {
                shown.append(message)
                continue
            }
            reactions[target, default: []].append(Reaction(
                messageId: message.id, emoji: emoji,
                fromHeader: message.fromHeader, date: message.date,
                isOwn: message.labelIds.split(separator: " ").contains("SENT")))
        }
        return (shown, reactions)
    }

    /// A reaction carries nothing else worth showing: a message with a
    /// reaction part and attachments stays an ordinary message, so no file
    /// is hidden behind a chip.
    private static func isReaction(_ message: Message) -> Bool {
        message.reactionEmoji != nil && !message.hasAttachment
    }

    /// The chips under one message: one per emoji, in the order the emoji
    /// first came, each person counted once per emoji.
    /// The user's own reactions are counted once per emoji, apart from
    /// anyone else's (who are told apart by address); `reactors` lists the
    /// others. At most `maxChips` chips.
    static let maxChips = 20

    static func chips(_ reactions: [Reaction]) -> [Chip] {
        var order: [String] = []
        var reactors: [String: [String]] = [:]
        var seen: [String: Set<String>] = [:]
        var own: Set<String> = []
        for reaction in reactions.sorted(by: { $0.date < $1.date }) {
            if reactors[reaction.emoji] == nil {
                guard order.count < maxChips else { continue }
                order.append(reaction.emoji)
                reactors[reaction.emoji] = []
            }
            if reaction.isOwn {
                own.insert(reaction.emoji)
                continue
            }
            let address = MessageParser.emailAddress(reaction.fromHeader).lowercased()
            guard seen[reaction.emoji, default: []].insert(address).inserted else { continue }
            reactors[reaction.emoji, default: []].append(reaction.fromHeader)
        }
        return order.map { emoji in
            Chip(emoji: emoji, reactors: reactors[emoji] ?? [], includesOwn: own.contains(emoji))
        }
    }

    /// How many reactions the user sent to one message.
    static func ownCount(_ reactions: [Reaction]) -> Int {
        reactions.filter(\.isOwn).count
    }

    // MARK: - Sending

    /// Why a message offers no reaction (the button is disabled and its
    /// tooltip says why, as Gmail's). The limits of Gmail's help ("Reply to
    /// emails with emoji reactions", "Unable to send emoji reactions") and
    /// of Google's format page, plus DreaMail's own rule on encrypted or signed mail.
    enum Unavailable: Equatable {
        case noMessageId
        case mailingList
        case tooManyRecipients
        /// "You're in BCC": the mail reached the account through no address
        /// named in To or Cc.
        case bcc
        case replyToDiffers
        case tooManyReactions
        case openPGP

        var help: String {
            switch self {
            case .noMessageId: return "You can't react to this message"
            case .mailingList: return "You can't react to messages sent to a group or a mailing list"
            case .tooManyRecipients: return "You can't react to messages sent to more than \(EmailReaction.maxRecipients) recipients"
            case .bcc: return "You can't react to messages where you're in Bcc"
            case .replyToDiffers: return "You can't react because the sender set a different reply-to address"
            case .tooManyReactions: return "You can't send more than \(EmailReaction.maxReactionsPerUser) reactions to the same message"
            case .openPGP: return "You can't react to encrypted or signed messages"
            }
        }
    }

    /// Whether the user may react to `message`, by Gmail's limits plus
    /// DreaMail's own (DEC-133: never on encrypted or signed mail).
    /// `accountId` is the mailbox's own address, `ownAddresses` its send-as
    /// aliases (it too may be in the set).
    ///
    /// As Gmail, mail sent to one of the account's aliases, or to an address
    /// that forwards to the account, takes a reaction: only a Bcc copy does
    /// not. A copy counts as addressed to the user when To or Cc names one
    /// of the account's addresses, or an address of its `Delivered-To`
    /// chain (the hop a forward went through). The user's own messages,
    /// sent from the account's address, or from one of its aliases with
    /// Gmail's SENT label, skip the recipient checks: Gmail web lets the
    /// user react to a message sent from an alias (DEC-140, correcting
    /// DEC-139). Without SENT, a message from an alias (shared or forged)
    /// takes the checks of anyone else's.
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
        let account = accountId.lowercased()
        let own = Set(ownAddresses.map { $0.lowercased() }).union([account])
        let sender = MessageParser.emailAddress(message.fromHeader).lowercased()
        // An alias may be shared, and a From can be forged: a message from an
        // alias is the user's own only when Gmail filed it as sent.
        let mine = sender == account
            || (own.contains(sender) && message.labelIds.split(separator: " ").contains("SENT"))
        if !mine {
            let reached = own.union(DeliveredAddress.chainAddresses(message.deliveredTo))
            if !recipients.contains(where: reached.contains) { return .bcc }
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
    static func merged(_ synced: [Reaction], local: [Reaction]) -> [Reaction] {
        let ownEmoji = Set(synced.filter(\.isOwn).map(\.emoji))
        return synced + local.filter { !ownEmoji.contains($0.emoji) }
    }

    /// Who a reaction to `message` goes to: everyone Reply all would
    /// answer. `ownAddresses` are the account's addresses (its own and its
    /// send-as aliases), never another account's. The sender is always
    /// in To unless it is the account itself (the user's own message, which
    /// goes to its recipients), so a reaction never leaves out who wrote:
    /// a message sent from an alias has the alias in To, then its recipients.
    static func recipients(reactingTo message: Message, accountId: String,
                           ownAddresses: Set<String>) -> ReplyRecipients.Result {
        let own = Set(ownAddresses.map { $0.lowercased() }).union([accountId.lowercased()])
        var result = ReplyRecipients.compute(for: message, ownAddresses: own, replyAll: true)
        let sender = MessageParser.emailAddress(message.fromHeader)
        let named = Set((result.to + result.cc).map { $0.lowercased() })
        if sender.lowercased() != accountId.lowercased(), sender.contains("@"),
           !named.contains(sender.lowercased()) {
            result = ReplyRecipients.Result(to: [sender] + result.to, cc: result.cc)
        }
        return result
    }

    /// The whole reaction message to `message`: a reply to `recipients`, in
    /// its conversation, with the reaction part between its text and HTML
    /// fallbacks. `from` is the sender's From.
    static func outgoing(emoji: String, reactingTo message: Message, from: String,
                         accountId: String, ownAddresses: Set<String>, messageId: String,
                         boundary: () -> String = MIMEBuilder.newBoundary) -> Data {
        let addressees = recipients(reactingTo: message, accountId: accountId,
                                    ownAddresses: ownAddresses)
        let name = MessageParser.displayName(fromHeader: from)
        let envelope = MIMEBuilder.Envelope(
            from: from,
            to: addressees.to.joined(separator: ", "),
            cc: addressees.cc.joined(separator: ", "),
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
