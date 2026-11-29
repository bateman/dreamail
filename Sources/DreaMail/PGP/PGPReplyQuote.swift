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

    /// What turning Encrypt off does to the message: its decrypted content
    /// goes first. `removesWhatYouWrote`: the quote was changed, so text the
    /// user wrote inside or below it goes too.
    static func encryptOffMessage(removesWhatYouWrote: Bool) -> String {
        let removed = removesWhatYouWrote
            ? "Its decrypted quoted text and attachments will be removed, "
                + "including what you wrote inside or below the quoted text."
            : "Its decrypted quoted text and attachments will be removed."
        return "The message you’re replying to or forwarding was encrypted. \(removed) "
            + "The draft is then saved to Gmail."
    }

    static let encryptOffConfirm = "Remove and Turn Off Encryption"

    /// Shown when the original could not be decrypted: the reply starts
    /// without its text, never with the ciphertext as a quote.
    static let quoteLeftOut = "The quoted text is left out: the encrypted message couldn’t be decrypted."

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
    /// the whole message is OpenPGP-encrypted, by its MIME structure alone.
    /// False with the switch off.
    func isEncryptedOriginal(_ message: Message) -> Bool {
        enabled && message.isEncrypted == true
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
