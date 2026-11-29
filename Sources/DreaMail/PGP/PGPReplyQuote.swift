import Foundation

// Reply to and forward of an encrypted message (scope C, DEC-097, plan item
// 9, analysis 5.1 and 6.6). The compose window starts with Encrypt on, and
// turning it off is a separate, confirmed step. The quoted text and the
// forwarded files are the decrypted ones: Gmail's copy holds only the
// ciphertext. They stay in the compose window and in a draft saved on this
// Mac (both encrypted at rest), and leave only inside the encrypted message.

/// The decrypted content a reply or forward quotes.
struct PGPQuotedOriginal: Sendable {
    /// The text the reading pane shows. Nil when the message has none.
    let text: String?
    /// The files inside the message (only when asked for).
    let attachments: [MIMEBuilder.Attachment]
    /// Files inside the message that could not be carried along.
    let omittedAttachments: Int
}

/// The message to reply to or forward could not be decrypted now.
enum PGPReplyQuoteError: Error, Equatable, LocalizedError {
    case notDecrypted

    var errorDescription: String? { "the encrypted message couldn’t be decrypted" }
}

enum PGPReplyQuote {
    /// Asked before Encrypt goes off for a reply to or forward of an
    /// encrypted message (analysis 5.1).
    static func encryptOffTitle(forward: Bool) -> String {
        forward ? "Forward this message unencrypted?" : "Send your reply unencrypted?"
    }

    /// What turning Encrypt off does to the message: the decrypted content
    /// goes first. The whole quote goes, also the parts of a conversation
    /// that were not encrypted; what the user wrote stays.
    static let encryptOffMessage = "The message you’re replying to or forwarding was encrypted. "
        + "The quoted text (the whole quoted conversation, if you forward one) and the attachments "
        + "taken from the encrypted message will be removed; what you wrote stays. "
        + "The draft is then saved to Gmail."

    static let encryptOffConfirm = "Remove and Turn Off Encryption"

    /// The same question when the message holds nothing decrypted (its
    /// quote was left out, or a draft saved before this was recorded).
    static let encryptOffNothingToRemove = "The message you’re replying to or forwarding was encrypted. "
        + "This message will be sent unencrypted, and the draft is then saved to Gmail."
    static let encryptOffPlainConfirm = "Turn Off Encryption"

    /// The decrypted quote can't be told apart from the user's text any
    /// more: Encrypt stays on, nothing is removed.
    static let cannotRemove = "The decrypted text was changed, so it can’t be removed safely. "
        + "Delete it yourself or start a new message."

    /// Shown when the original could not be decrypted: the reply starts
    /// without its text, never with the ciphertext as a quote.
    static let quoteLeftOut = "The quoted text is left out: the encrypted message couldn’t be decrypted."
    static let forwardLeftOut = "The forwarded text and attachments are left out: "
        + "the encrypted message couldn’t be decrypted."

    /// Files inside the decrypted message that could not be carried along.
    static func attachmentsOmitted(_ count: Int) -> String {
        "Some attachments couldn’t be loaded: \(count) inside the encrypted message couldn’t be read."
    }

    /// The quote of a reply or forward of `sources` (the original, or a
    /// conversation oldest first). An encrypted message (`isEncrypted`) is
    /// quoted from its decrypted text in `texts`; one without is left out
    /// (a reply quotes nothing, a forward keeps its header block without
    /// text). The same shape as `ReplyComposer.plainQuote` and
    /// `ForwardComposer.forwardBlock`, so a plain quote is unchanged.
    static func quote(of sources: [Message], texts: [String: String], forward: Bool,
                      isEncrypted: (Message) -> Bool) -> String {
        let shown = sources.map { message -> Message? in
            guard isEncrypted(message) else { return message }
            return texts[message.id].map { Self.quotable(message, text: $0) }
        }
        if forward {
            let parts = zip(sources, shown).map { source, message in
                ForwardComposer.Part(message: message ?? Self.quotable(source, text: ""))
            }
            return ForwardComposer.forwardBlock(parts: parts)
        }
        guard let message = shown.first ?? nil else { return "" }
        return ReplyComposer.plainQuote(of: message)
    }

    /// What turning Encrypt off leaves of the message text.
    enum Removal: Equatable {
        /// The editor's text and the collapsed quote afterwards: the
        /// decrypted quote is gone, what the user wrote is kept.
        case kept(body: String, quotedTail: String)
        /// The decrypted quote was changed: it can't be told apart from what
        /// the user wrote, so nothing is removed and Encrypt stays on.
        case refused
    }

    /// The text without `quote`, the decrypted quote put in the message
    /// (nil: none). Only that exact text is removed, collapsed or inline,
    /// with the blank lines around it: no guess at where a quote starts.
    /// Whatever is left (all of it, when the quote is not there as it was
    /// put in) must hold none of its decrypted text
    /// (`keepsDecryptedText`), or the removal is refused.
    static func removing(_ quote: String?, body: String, quotedTail: String) -> Removal {
        guard let quote, !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .kept(body: body, quotedTail: quotedTail)
        }
        let full = quotedTail.isEmpty ? body : body + "\n\n" + quotedTail
        let rest: String
        if quotedTail == quote {
            rest = body
        } else if let range = full.range(of: quote, options: .backwards) {
            var head = String(full[..<range.lowerBound])
            while head.last?.isNewline == true { head.removeLast() }
            var tail = String(full[range.upperBound...])
            while tail.first?.isNewline == true { tail.removeFirst() }
            rest = tail.isEmpty ? head : (head.isEmpty ? tail : head + "\n\n" + tail)
        } else {
            // Not there as it was put in: changed, or deleted by the user.
            rest = full
        }
        return keepsDecryptedText(of: quote, in: rest) ? .refused : .kept(body: rest, quotedTail: "")
    }

    /// Whether `text` still holds some of the quoted text of `quote`: any
    /// three words in a row of it (all of them, if fewer), compared without
    /// "> " marks, line breaks, runs of spaces or case, so a reflowed,
    /// lightly edited or copied passage still counts. The attribution and
    /// the forwarded-message headers are not compared. A false match only
    /// refuses the removal, which is the safe side.
    static func keepsDecryptedText(of quote: String, in text: String) -> Bool {
        let content = quote.components(separatedBy: .newlines).filter { !isHeaderLine($0) }
        let quoted = words(content.joined(separator: "\n"))
        guard !quoted.isEmpty else { return false }
        let haystack = " " + words(text).joined(separator: " ") + " "
        let length = min(3, quoted.count)
        return (0...(quoted.count - length)).contains { start in
            haystack.contains(" " + quoted[start..<(start + length)].joined(separator: " ") + " ")
        }
    }

    /// The words of `text`, lower case, without "> " marks at line starts.
    static func words(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).flatMap { line in
            line.drop(while: { $0 == ">" || $0.isWhitespace }).lowercased()
                .split(whereSeparator: { $0.isWhitespace }).map(String.init)
        }
    }

    /// A reply's attribution or a forwarded message's header line.
    private static func isHeaderLine(_ line: String) -> Bool {
        if line == ForwardComposer.marker { return true }
        if ["From: ", "Date: ", "Subject: ", "To: ", "Cc: "].contains(where: { line.hasPrefix($0) }) { return true }
        return line.hasPrefix("On ") && line.hasSuffix(" wrote:")
    }

    /// A copy of `message` with `text` as its body and no HTML: what the
    /// reply and forward quotes are built from (`ReplyComposer`,
    /// `ForwardComposer`), so they never read Gmail's copy of the body.
    /// Line ends as the editor has them: the decrypted MIME text keeps CRLF.
    static func quotable(_ message: Message, text: String) -> Message {
        var copy = message
        copy.bodyText = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        copy.bodyHTML = nil
        return copy
    }

    /// The decrypted content of an encrypted message, built off the main
    /// actor. Nil unless the whole message was decrypted and shown in place.
    static func quoted(_ security: PGPMessageSecurity, displayedFrom: String,
                       withAttachments: Bool) -> PGPQuotedOriginal? {
        guard case .decrypted(let result, true) = security.encryption else { return nil }
        let reading = PGPCenter.Reading.build(security, displayedFrom: displayedFrom)
        guard reading.indicator.render.decryptedContent == .inline else { return nil }
        let text: String?
        if case .text(let shown) = reading.body { text = shown } else { text = nil }
        guard withAttachments else {
            return PGPQuotedOriginal(text: text, attachments: [], omittedAttachments: 0)
        }
        var files: [MIMEBuilder.Attachment] = []
        var omitted = reading.attachments.notShown
        for listed in reading.attachments.shown {
            if let data = PGPAttachments.data(of: listed, inEntity: result.plaintext) {
                files.append(MIMEBuilder.Attachment(filename: listed.filename, mimeType: listed.mimeType,
                                                    data: data, fromEncryptedOriginal: true))
            } else {
                omitted += 1
            }
        }
        return PGPQuotedOriginal(text: text, attachments: files, omittedAttachments: omitted)
    }
}

extension PGPCenter {
    /// Whether a reply to or forward of `message` starts with Encrypt on:
    /// the whole message is OpenPGP-encrypted, by its MIME structure as
    /// recorded at sync, or, for one whose structure was not recorded
    /// (synced before v72, or by a build with OpenPGP off), by the reading
    /// pane's check of it now. Always false with the switch off.
    func isEncryptedOriginal(_ message: Message) -> Bool {
        guard enabled else { return false }
        if message.isEncrypted == true { return true }
        guard let indicator = readings[message.id]?.indicator else { return false }
        // Decrypted whole, or encrypted whole and not decrypted.
        return indicator.showsLock || indicator.render.decryptedContent == .withheld
    }

    /// The decrypted text the reading pane holds for `message` now, if it
    /// shows one in place.
    func cachedQuoteText(for message: Message) -> String? {
        guard isEncryptedOriginal(message), case .text(let text)? = readings[message.id]?.body else { return nil }
        return text
    }

    /// `message` decrypted again for a reply or forward: its text and, with
    /// `withAttachments`, the files inside it. Nothing is kept here. Nil
    /// with the switch off, for a message that is not encrypted, and when
    /// it does not decrypt now (no key, no passphrase, the keys or the lock
    /// state changed meanwhile).
    func decryptedOriginal(_ message: Message, withAttachments: Bool,
                           fetchRaw: (String) async throws -> Data) async -> PGPQuotedOriginal? {
        guard isEncryptedOriginal(message), let raw = try? await fetchRaw(message.gmailId) else { return nil }
        let started = generation
        let security = await PGPInspection.security(ofRaw: raw, engine: engine(accountId: message.accountId),
                                                    enabled: enabled)
        guard let security, generation == started else { return nil }
        let displayedFrom = message.fromHeader
        let quoted = await Task.detached(priority: .userInitiated) {
            PGPReplyQuote.quoted(security, displayedFrom: displayedFrom, withAttachments: withAttachments)
        }.value
        // The screen locked or the keys changed meanwhile: nothing comes out.
        return generation == started ? quoted : nil
    }
}
