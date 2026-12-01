import Foundation

// Signing in the compose window (scope C, DEC-097, plan item 6): the
// passphrase remembered for signing, and what the user reads when a message
// cannot be signed. The signing itself is `PGPCenter.signedMessage`.

/// Passphrases typed to sign, per account and key, in memory only, for
/// `lifetime` from their last use (DEC-097: five minutes). Never written to
/// disk, the database, the Keychain or a log. Apart from the reading
/// passphrases (`PGPPassphrases`), which keep their own rule. Also gone when
/// the screen locks or the Mac sleeps, the account goes, or its keys change.
final class PGPSigningPassphrases: @unchecked Sendable {
    static let lifetime: TimeInterval = 5 * 60

    private struct Entry {
        var passphrase: Data
        var lastUse: Date
    }

    private let lock = NSLock()
    private var entries: [PGPSecretKeyOwner: Entry] = [:]
    private let now: @Sendable () -> Date
    /// Runs the closure after the delay: the wipe of a passphrase nobody
    /// uses again.
    private let after: @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void

    /// `now` and `after` are for tests.
    init(now: @escaping @Sendable () -> Date = { Date() },
         after: @escaping @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void
            = { seconds, work in
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: work)
            }) {
        self.now = now
        self.after = after
    }

    /// The passphrase, if used less than `lifetime` ago; the use starts the
    /// five minutes again. An expired one is wiped here.
    func take(_ owner: PGPSecretKeyOwner) -> Data? {
        lock.lock(); defer { lock.unlock() }
        purgeLocked()
        guard var entry = entries[owner] else { return nil }
        entry.lastUse = now()
        entries[owner] = entry
        scheduleWipe()
        return entry.passphrase
    }

    /// Whether a fresh passphrase is there, without counting as a use.
    func has(_ owner: PGPSecretKeyOwner) -> Bool {
        lock.lock(); defer { lock.unlock() }
        purgeLocked()
        return entries[owner] != nil
    }

    /// Entries held right now, expired or not (tests).
    var storedCount: Int {
        lock.lock(); defer { lock.unlock() }
        return entries.count
    }

    func set(_ passphrase: Data, for owner: PGPSecretKeyOwner) {
        lock.lock(); defer { lock.unlock() }
        wipe(owner)
        entries[owner] = Entry(passphrase: passphrase, lastUse: now())
        scheduleWipe()
    }

    /// Every take and set starts five minutes: whatever follows (a failed
    /// signing included), the passphrase leaves memory when they are over.
    private func scheduleWipe() {
        after(Self.lifetime + 1) { [weak self] in self?.purgeExpired() }
    }

    func forget(_ owner: PGPSecretKeyOwner) {
        lock.lock(); defer { lock.unlock() }
        wipe(owner)
        entries[owner] = nil
    }

    func forget(accountId: String) {
        lock.lock(); defer { lock.unlock() }
        // Owners copied out first: wiping while the dictionary is being
        // iterated would zero a copy, not the stored bytes.
        for owner in Array(entries.keys) where owner.accountId == accountId {
            wipe(owner)
            entries[owner] = nil
        }
    }

    func forgetAll() {
        lock.lock(); defer { lock.unlock() }
        for owner in Array(entries.keys) { wipe(owner) }
        entries = [:]
    }

    /// Wipes what has expired; called on a timer too, so an unused
    /// passphrase does not wait for the next signing to leave memory.
    func purgeExpired() {
        lock.lock(); defer { lock.unlock() }
        purgeLocked()
    }

    private func purgeLocked() {
        let limit = now().addingTimeInterval(-Self.lifetime)
        let expired = Array(entries.keys).filter { entries[$0]!.lastUse <= limit }
        for owner in expired {
            wipe(owner)
            entries[owner] = nil
        }
    }

    /// Zeroes the stored bytes before letting go of them. Best effort, as in
    /// `PGPPassphrases`.
    private func wipe(_ owner: PGPSecretKeyOwner) {
        guard let count = entries[owner]?.passphrase.count, count > 0 else { return }
        entries[owner]?.passphrase.resetBytes(in: 0..<count)
    }
}

/// What the compose window says when a message cannot be signed. In every
/// case nothing was sent and the message stays in the window.
enum PGPComposeSigning {
    /// The bytes `MailStore.send` hands to Gmail: the signed message when
    /// there is one, exactly as signed (`build` is not called); otherwise
    /// `build`'s.
    static func outgoingRaw(signed: Data?, build: () -> Data) -> Data {
        if let signed { return signed }
        return build()
    }

    /// The signing errors that are answered by asking the passphrase again.
    static func asksForPassphrase(_ error: Error) -> Bool {
        switch error as? PGPOutboundError {
        case .badPassphrase?, .passphraseRequired?: return true
        default: return false
        }
    }

    /// Shown when Sign is on and there are Bcc recipients: a signed message
    /// goes over SMTP as it is, Bcc header included (DEC-104).
    static let bccRefused = "Bcc can't be used with a signed message: everyone would see who got a copy. "
        + "Move them to To or Cc, or remove them."

    /// The text for a failed signing (analysis 6.4).
    static func message(for error: Error) -> String {
        let notSent = "The message was not sent."
        if let error = error as? PGPMessageSizeError { return PGPMessageSize.message(for: error) }
        if let error = error as? PGPMIMEBuilder.BuildError {
            switch error {
            case .entityNotTransportSafe:
                return "DreaMail can’t sign this message as it is: an attachment’s name or type "
                    + "can’t be carried unchanged in a signed message. \(notSent)"
            case .bccNotAllowed:
                return bccRefused
            case .notArmored, .boundaryInContent:
                return "DreaMail couldn’t sign this message. \(notSent)"
            }
        }
        switch error as? PGPOutboundError {
        case .badPassphrase?, .passphraseRequired?:
            return "That passphrase didn’t unlock your key."
        case .keyExpired?:
            return "Your key can’t sign: it has expired. \(notSent)"
        case .keyRevoked?:
            return "Your key can’t sign: it was revoked. \(notSent)"
        case .noSigningKey?, .policyViolation?:
            return "DreaMail can’t sign with this key: it uses an older format. "
                + "Generate a new key in Settings › OpenPGP to send signed mail. \(notSent)"
        case .noSecretKey?, .invalidOptions?, .recipientKeyNotAccepted?:
            return "There’s no OpenPGP key to sign with for this address. \(notSent)"
        case .keysUnavailable?:
            return "Your OpenPGP key couldn’t be read just now. \(notSent)"
        case .tooLarge?:
            return "This message is too large to sign. \(notSent)"
        case .unavailable?:
            return "Signing isn’t available in this build. \(notSent)"
        default:
            return "DreaMail couldn’t sign this message. \(notSent)"
        }
    }
}
