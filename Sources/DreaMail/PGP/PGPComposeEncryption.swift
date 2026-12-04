import Foundation

// Encryption in the compose window (scope C, DEC-097, plan item 7): who of
// the recipients can read the message, what the window says about it, and
// the rule that an encrypted message never goes out any other way. The
// encryption itself is `PGPCenter.encryptedMessage`.

/// Whether one recipient (or the sender) can read an encrypted message.
enum PGPRecipientState: Sendable, Equatable {
    /// The account's stored key for the address takes encrypted mail.
    case ready(PGPKeyReference)
    /// No stored key names the address.
    case noKey
    /// More than one valid stored key names the address: DreaMail does not
    /// pick one (DEC-064 flags the clash at import).
    case severalKeys
    case expired
    case revoked
    /// A key in an older format, or one that does not take SEIPD v2 with
    /// AES-GCM (DEC-097).
    case unsupported
    /// Not known just now (the keys could not be read): never ready.
    case unchecked

    var key: PGPKeyReference? {
        if case .ready(let key) = self { return key }
        return nil
    }

    var isReady: Bool { key != nil }

    /// The short reason shown next to the address in the padlock popover.
    var label: String {
        switch self {
        case .ready: return "Can read it"
        case .noKey: return "No key"
        case .severalKeys: return "Several keys: remove the ones you don’t use"
        case .expired: return "Key expired"
        case .revoked: return "Key revoked"
        case .unsupported: return "Key in a format DreaMail can't encrypt to"
        case .unchecked: return "Couldn't check the key"
        }
    }

    /// The state a refused plan stands for. Nil for an error that is not a
    /// verdict on the key (cancellation).
    static func from(planError error: Error) -> PGPRecipientState? {
        if error is CancellationError { return nil }
        switch error as? PGPOutboundError {
        case .keyExpired?: return .expired
        case .keyRevoked?: return .revoked
        case .policyViolation?, .noCommonAlgorithm?, .noEncryptionKey?: return .unsupported
        case .recipientKeyNotAccepted?: return .noKey
        default: return .unchecked
        }
    }
}

struct PGPRecipientReadiness: Sendable, Equatable {
    /// The address as normalized (`PGPIdentityTable.normalized`).
    let address: String
    let state: PGPRecipientState
}

/// Who can read the message if it is encrypted now.
struct PGPEncryptionReadiness: Sendable, Equatable {
    /// The user's own key (encrypt to self, DEC-097). `.noKey` when the
    /// From address has none.
    let sender: PGPRecipientState
    /// Each To and Cc recipient, once, in order.
    let recipients: [PGPRecipientReadiness]

    /// Every recipient and the sender can read it, and there is someone to
    /// send to.
    var isReady: Bool {
        sender.isReady && !recipients.isEmpty && recipients.allSatisfy(\.state.isReady)
    }

    var notReady: [String] { recipients.filter { !$0.state.isReady }.map(\.address) }

    /// The recipients' keys, each once, without the sender's (the library
    /// always adds the sender).
    var recipientKeys: [PGPKeyReference] {
        var seen: Set<PGPKeyReference> = []
        if let own = sender.key { seen.insert(own) }
        return recipients.compactMap(\.state.key).filter { seen.insert($0).inserted }
    }
}

/// Why an encrypted message was not made. Nothing was sent.
enum PGPComposeEncryptionError: Error, Sendable, Equatable {
    /// These recipients cannot read it (analysis 5.2): the window says who.
    case recipientsNotReady([String])
    /// The user's own key cannot take the copy encrypted to self.
    case senderNotReady(PGPRecipientState)
    /// No To or Cc recipient.
    case noRecipients
    /// The library's plan did not cover exactly the recipients and the
    /// sender asked for.
    case planMismatch
}

enum PGPComposeEncryption {
    /// Shown under the subject while Encrypt is on (analysis 5.4): the
    /// library has no protected headers.
    static let subjectWarning = "The subject is not encrypted."

    /// Whether a queued message (`raw`, its final bytes) may come back into
    /// the compose window: never an encrypted one in a build without
    /// OpenPGP, where compose could not encrypt it again and would save and
    /// send it in cleartext.
    static func canReopenInCompose(raw: Data?, pgpEnabled: Bool) -> Bool {
        guard let raw else { return true }
        return pgpEnabled || !isEncrypted(raw: raw)
    }

    /// Whether a scheduled row may come back into the compose window: not
    /// an encrypted one, which keeps only its encrypted bytes (analysis
    /// 6.5), in any build.
    static func canReopenInCompose(row: ScheduledSend, pgpEnabled: Bool) -> Bool {
        !row.holdsEncryptedRaw && canReopenInCompose(raw: row.rawMessage, pgpEnabled: pgpEnabled)
    }

    /// A queued encrypted message keeps only its encrypted bytes (analysis
    /// 6.5), so there is nothing to reopen: it is sent now or deleted.
    static let cannotEditEncryptedNotice = "Only the encrypted copy of this message is kept, "
        + "so it can’t be edited. Send it now or delete it."
    static let keptInScheduledNotice = "The unsent message is kept in Scheduled."
    static let undoneWaitsNotice = "Not sent. It opens when you close the encrypted message."
    static let composeBusyNotice = "Send or close the encrypted message first: it couldn’t be saved on this Mac."

    /// Shown when Encrypt is on and there are Bcc recipients (DEC-097:
    /// refused for now, separate copies later).
    static let bccRefused = "Bcc can't be used with an encrypted message: everyone would see who got a copy. "
        + "Move them to To or Cc, or remove them."

    /// The To and Cc addresses an encrypted message goes to, normalized,
    /// each once, in order. The headers the message carries are the only
    /// source, so nobody it is addressed to is left out of the encryption.
    static func recipientAddresses(to: String, cc: String) -> [String] {
        var seen: Set<String> = []
        // `AddressHeader` reads the lists as the header writes them, so a
        // quoted name with `\"` and a comma is one recipient here too.
        return (AddressHeader.entries(to) + AddressHeader.entries(cc))
            .compactMap { $0.mailbox.map { PGPIdentityTable.normalized($0.address) } }
            .filter { seen.insert($0).inserted }
    }

    /// The addresses in a key's user IDs, normalized.
    static func addresses(of key: PGPKeySummary) -> Set<String> {
        Set(key.userIDs.map { PGPIdentityTable.normalized(MessageParser.emailAddress($0)) }
            .filter { $0.contains("@") })
    }

    /// The stored key for `address`: the one valid key naming it, or why
    /// there is none. The library still has the last word (`planEncryption`).
    static func candidate(for address: String, in keys: [PGPKeySummary]) -> PGPRecipientState {
        let naming = keys.filter { addresses(of: $0).contains(address) }
        let valid = naming.filter { $0.validity == .valid }
        if valid.count > 1 { return .severalKeys }
        if let only = valid.first { return .ready(only.key) }
        if naming.contains(where: { $0.validity == .revoked }) { return .revoked }
        if naming.contains(where: { $0.validity == .expired }) { return .expired }
        return naming.isEmpty ? .noKey : .unsupported
    }

    /// Whether `raw` is an encrypted PGP/MIME message (RFC 3156 §4).
    static func isEncrypted(raw: Data) -> Bool {
        let type = RawMIME.parse(raw).header("content-type")?.lowercased() ?? ""
        return type.hasPrefix("multipart/encrypted")
    }

    /// The line above the footer while Encrypt is on (analysis 6.3).
    static func statusLine(_ readiness: PGPEncryptionReadiness?, hasBcc: Bool) -> String {
        if hasBcc { return "Can’t encrypt with Bcc recipients" }
        guard let readiness else { return "Checking recipients’ keys…" }
        switch readiness.sender {
        case .ready: break
        case .noKey: return "Can’t encrypt: no OpenPGP key for this address"
        default: return "Can’t encrypt: your key — \(readiness.sender.label.lowercased())"
        }
        let missing = readiness.notReady
        if !missing.isEmpty {
            let head = missing.prefix(2).joined(separator: ", ")
            let more = missing.count > 2 ? " and \(missing.count - 2) more" : ""
            return "Can’t encrypt: no usable key for \(head)\(more)"
        }
        if readiness.recipients.isEmpty { return "Add a To or Cc recipient to encrypt" }
        let count = readiness.recipients.count
        return "Encrypted to \(count) recipient\(count == 1 ? "" : "s") and you"
    }

    /// The text for a failed encryption (analysis 6.4), `signing` when the
    /// message was also being signed. In every case nothing was sent and
    /// the message stays in the window.
    static func message(for error: Error, signing: Bool) -> String {
        let notSent = "The message was not sent."
        if let error = error as? PGPMessageSizeError { return PGPMessageSize.message(for: error) }
        if let error = error as? PGPComposeEncryptionError {
            switch error {
            case .recipientsNotReady(let addresses):
                return "Can’t encrypt to \(addresses.joined(separator: ", ")): no usable key. \(notSent)"
            case .senderNotReady(let state):
                return state == .noKey
                    ? "There’s no OpenPGP key for this address to encrypt with. \(notSent)"
                    : "Can’t encrypt: your key — \(state.label.lowercased()). \(notSent)"
            case .noRecipients:
                return "Add a To or Cc recipient to send an encrypted message. \(notSent)"
            case .planMismatch:
                return "DreaMail couldn’t protect this message. \(notSent)"
            }
        }
        if let error = error as? PGPMIMEBuilder.BuildError {
            switch error {
            case .bccNotAllowed:
                return bccRefused
            case .entityNotTransportSafe:
                return "DreaMail can’t encrypt this message as it is: an attachment’s name or type "
                    + "can’t be carried unchanged. \(notSent)"
            case .notArmored, .boundaryInContent:
                return "DreaMail couldn’t protect this message. \(notSent)"
            }
        }
        switch error as? PGPOutboundError {
        case .badPassphrase?, .passphraseRequired?:
            return "That passphrase didn’t unlock your key."
        case .noSigningKey?:
            return PGPComposeSigning.message(for: error)
        case .keyExpired?, .keyRevoked?, .policyViolation?:
            // Signing too: most likely the signing key, said as signing
            // alone says it. Otherwise a key the message is encrypted to.
            return signing ? PGPComposeSigning.message(for: error)
                : "Can’t encrypt to every recipient: a key isn’t usable. \(notSent)"
        case .recipientKeyNotAccepted?, .noCommonAlgorithm?, .noEncryptionKey?:
            return "Can’t encrypt to every recipient: a key isn’t usable. \(notSent)"
        case .noSecretKey?, .invalidOptions?:
            return "There’s no OpenPGP key for this address to encrypt with. \(notSent)"
        case .keysUnavailable?:
            return "Your OpenPGP keys couldn’t be read just now. \(notSent)"
        case .tooLarge?:
            return "Too large to encrypt (32 MB limit). \(notSent)"
        case .unavailable?:
            return "Encryption isn’t available in this build. \(notSent)"
        default:
            return "DreaMail couldn’t protect this message. \(notSent)"
        }
    }
}
