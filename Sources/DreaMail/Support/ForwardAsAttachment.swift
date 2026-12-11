import Foundation

/// Gmail web's "Forward as attachment": a new message (empty To, a new
/// conversation) carrying each original exactly as Gmail holds it
/// (`format=raw`) as a `message/rfc822` file named after its subject.
/// The raw bytes are the message as received: an encrypted message stays
/// ciphertext, never its decrypted text. Pure — tested.
enum ForwardAsAttachment {
    static let mimeType = "message/rfc822"

    /// Gmail web's attachment limit: over it Gmail shares the files as
    /// Drive links, which DreaMail does not do, so it says so instead.
    static let gmailAttachmentLimitBytes = 25_000_000

    /// "Fwd: <subject>" for one message, as a forward; empty for several,
    /// as Gmail leaves it for the user to write.
    static func subject(for messages: [Message]) -> String {
        guard messages.count == 1, let subject = messages.first?.subject else { return "" }
        return subject.lowercased().hasPrefix("fwd:") ? subject : "Fwd: \(subject)"
    }

    /// The original as a compose attachment: "<subject>.eml", the name
    /// "Download message" suggests (`MessageActions.downloadFilename`).
    static func attachment(raw: Data, subject: String) -> MIMEBuilder.Attachment {
        .init(filename: MessageActions.downloadFilename(subject: subject), mimeType: mimeType, data: raw)
    }

    /// The notice when the attached messages are over Gmail's limit; nil
    /// within it.
    static func sizeNotice(_ attachments: [MIMEBuilder.Attachment]) -> String? {
        let total = attachments.reduce(0) { $0 + $1.data.count }
        guard total > gmailAttachmentLimitBytes else { return nil }
        return "The attached messages are over Gmail’s 25 MB attachment limit "
            + "and may not be sent. Remove some of them."
    }
}
