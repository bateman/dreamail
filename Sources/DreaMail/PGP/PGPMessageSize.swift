import Foundation

// Size limits of a signed or encrypted message (scope C, DEC-097, analysis
// 5.3). Gmail takes 25 MB per message, and with Encrypt on the message
// grows twice: the attachments are base64 inside the entity (about 4/3),
// and the ciphertext of that entity is armored again (4/3 and a line break
// every 64 characters). So the check is made on the message as it will go
// out, never on the files alone. Over the limit nothing is sent: never in
// cleartext, never with the files moved to Drive.

/// A signed or encrypted message over Gmail's limit. Nothing was sent.
enum PGPMessageSizeError: Error, Sendable, Equatable {
    /// `bytes`: the size of the message as it would go out, or, when the
    /// check was made before encrypting, the least it could be.
    case tooLarge(bytes: Int, encrypted: Bool)
}

enum PGPMessageSize {
    /// Gmail's limit for one message (25 MB, analysis 5.3), counted as the
    /// library counts its own (32 MiB said "32 MB").
    static let gmailLimitBytes = 25 * 1024 * 1024

    /// The files that a forward of an encrypted message carries in, and
    /// those a draft kept on this Mac holds: Gmail's attachment limit, the
    /// same 25 MB.
    static let attachmentLimitBytes = gmailLimitBytes

    /// Characters per armor line before its CRLF (the library's armor).
    static let armorLineLength = 64

    /// The armored length of `binaryBytes` bytes: base64, CRLF after every
    /// line, without the BEGIN/END lines. Never more than the library's.
    static func armoredBytes(binaryBytes: Int) -> Int {
        guard binaryBytes > 0 else { return 0 }
        let characters = (binaryBytes + 2) / 3 * 4
        let lines = (characters + armorLineLength - 1) / armorLineLength
        return characters + 2 * lines
    }

    /// The least an encrypted message of an entity of `entityBytes` can
    /// be: the library does not compress, so the ciphertext is never
    /// shorter than the entity, and it is armored.
    static func minimumEncryptedBytes(entityBytes: Int) -> Int {
        armoredBytes(binaryBytes: entityBytes)
    }

    /// Before signing or encrypting: throws when the message could not fit
    /// whatever the library makes of it, so no key is unlocked and nothing
    /// is encrypted for a message that cannot go.
    static func checkEntity(bytes: Int, encrypting: Bool) throws {
        let least = encrypting ? minimumEncryptedBytes(entityBytes: bytes) : bytes
        guard least <= gmailLimitBytes else {
            throw PGPMessageSizeError.tooLarge(bytes: least, encrypted: encrypting)
        }
    }

    /// The message as it will go out: throws when it is over the limit.
    static func checkFinal(_ raw: Data, encrypted: Bool) throws {
        guard raw.count <= gmailLimitBytes else {
            throw PGPMessageSizeError.tooLarge(bytes: raw.count, encrypted: encrypted)
        }
    }

    /// Megabytes with one decimal, rounded up (never less than it is), as
    /// the messages count them: "26.4".
    static func megabytes(_ bytes: Int) -> String {
        let tenths = (bytes * 10 + 1024 * 1024 - 1) / (1024 * 1024)
        return "\(tenths / 10).\(tenths % 10)"
    }

    static var limitText: String { "\(gmailLimitBytes / (1024 * 1024)) MB" }

    /// The text for a message over the limit (analysis 6.4).
    static func message(for error: PGPMessageSizeError) -> String {
        switch error {
        case .tooLarge(let bytes, let encrypted):
            let what = encrypted ? "with encryption the message is" : "the signed message is"
            return "Too large to send: \(what) about \(megabytes(bytes)) MB, over Gmail’s \(limitText) limit. "
                + "Remove some attachments. The message was not sent."
        }
    }

    // MARK: - Attachments carried in or kept

    /// `incoming` with the files taken from an encrypted message
    /// (`fromEncryptedOriginal`) kept, in order, only while all the files
    /// of the message (`existing`, and the other files of `incoming`) stay
    /// within `limit`; the other files are never left out.
    static func fitting(_ incoming: [MIMEBuilder.Attachment], besides existing: [MIMEBuilder.Attachment],
                        limit: Int = attachmentLimitBytes) -> (kept: [MIMEBuilder.Attachment], omitted: Int) {
        var total = bytes(of: existing) + bytes(of: incoming.filter { $0.fromEncryptedOriginal != true })
        var kept: [MIMEBuilder.Attachment] = []
        var omitted = 0
        for file in incoming {
            guard file.fromEncryptedOriginal == true else {
                kept.append(file)
                continue
            }
            if total + file.data.count <= limit {
                kept.append(file)
                total += file.data.count
            } else {
                omitted += 1
            }
        }
        return (kept, omitted)
    }

    /// The files a draft kept on this Mac holds: in order, while they stay
    /// within `limit`.
    static func forDraft(_ files: [MIMEBuilder.Attachment],
                         limit: Int = attachmentLimitBytes) -> (kept: [MIMEBuilder.Attachment], omitted: Int) {
        var total = 0
        var kept: [MIMEBuilder.Attachment] = []
        for file in files where total + file.data.count <= limit {
            kept.append(file)
            total += file.data.count
        }
        return (kept, files.count - kept.count)
    }

    static func bytes(of files: [MIMEBuilder.Attachment]) -> Int {
        files.reduce(0) { $0 + $1.data.count }
    }

    private static func attachments(_ count: Int) -> String {
        count == 1 ? "1 attachment" : "\(count) attachments"
    }

    private static func overLimit(_ count: Int) -> String {
        (count == 1 ? "it’d" : "they’d") + " exceed the \(limitText) attachment limit."
    }

    /// Files of an encrypted message left out of a forward.
    static func forwardOmitted(_ count: Int) -> String {
        let verb = count == 1 ? "wasn’t" : "weren’t"
        return "\(attachments(count)) from the encrypted message \(verb) added: " + overLimit(count)
    }

    /// Files left out of the draft kept on this Mac.
    static func draftOmitted(_ count: Int) -> String {
        "Saved on this Mac without \(attachments(count)): " + overLimit(count)
    }
}
