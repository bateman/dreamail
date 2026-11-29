import Foundation

// Size limit of a signed or encrypted message (scope C, DEC-097, analysis
// 5.3). Gmail's `messages.send` takes a raw message of up to 35 MB (the
// 25 MB of the web interface counts attachments only). With Encrypt on the
// message grows twice: the attachments are base64 inside the entity (about
// 4/3), and the ciphertext of that entity is armored again (4/3 and a line
// break every 64 characters). So the check is made on the message as it
// will go out, never on the files alone. Over the limit nothing is sent:
// never in cleartext, never with the files moved to Drive.

/// A signed or encrypted message over Gmail's limit. Nothing was sent.
enum PGPMessageSizeError: Error, Sendable, Equatable {
    /// `bytes`: the size of the message as it would go out, or, when the
    /// check was made before encrypting, the least it could be.
    case tooLarge(bytes: Int, encrypted: Bool)
}

enum PGPMessageSize {
    /// Gmail's limit for one raw message sent through the API: 35 MB,
    /// decimal.
    static let gmailLimitBytes = 35_000_000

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

    /// Before signing or encrypting: throws when the message could not fit
    /// whatever the library makes of it, so no key is unlocked and nothing
    /// is encrypted for a message that cannot go. The library does not
    /// compress, so the ciphertext is never shorter than the entity.
    static func checkEntity(bytes: Int, encrypting: Bool) throws {
        let least = encrypting ? armoredBytes(binaryBytes: bytes) : bytes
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

    /// Megabytes (decimal, as the limit) with one decimal, rounded up
    /// (never less than it is): "36.2".
    static func megabytes(_ bytes: Int) -> String {
        let tenths = (bytes + 99_999) / 100_000
        return "\(tenths / 10).\(tenths % 10)"
    }

    static var limitText: String { "\(gmailLimitBytes / 1_000_000) MB" }

    /// The text for a message over the limit (analysis 6.4).
    static func message(for error: PGPMessageSizeError) -> String {
        switch error {
        case .tooLarge(let bytes, let encrypted):
            let what = encrypted ? "with encryption the message is" : "the signed message is"
            return "Too large to send: \(what) about \(megabytes(bytes)) MB, "
                + "over Gmail’s \(limitText) message size limit. "
                + "Remove some attachments. The message was not sent."
        }
    }
}
