import Foundation

// Types of the outbound calls of `OpenPGPEngine` (scope C, DEC-097): what
// the library offers, key generation, signing and encryption. They carry
// what the library established; the app decides what the user sees.

/// What the linked library offers outbound (`dm_pgp_capabilities`).
struct PGPCapabilities: Sendable, Equatable {
    let policyVersion: Int
    /// Profiles this build knows; one the library lists but this build does
    /// not know is left out.
    let profiles: [PGPKeyProfile]
    /// Operation names as the library lists them (`sign_detached`, ...).
    let operations: Set<String>
    /// Recipients per message, the sender included.
    let maxRecipients: Int
    /// Largest input `encrypt` and `signEncrypt` take.
    let maxPayloadBytes: Int
    /// Largest input `signDetached` takes.
    let maxSignedPayloadBytes: Int
    let defaultExpirySeconds: Int
    let defaults: Defaults

    /// What the library recommends the app does until the user chooses.
    struct Defaults: Sendable, Equatable {
        let sign: Bool
        let encrypt: Bool
        let signWhenEncrypting: Bool
        let encryptToSelf: Bool
        let passphraseCacheSeconds: Int
    }
}

/// The key types a new key is made with.
enum PGPKeyProfile: String, Sendable, Equatable, Codable {
    /// Ed25519 signing and X25519 encryption subkeys (the default).
    case modern
    /// ECDSA and ECDH on P-256.
    case nistCurves = "nist_curves"

    /// The choice in "Generate key…".
    var title: String {
        switch self {
        case .modern: return "Ed25519 / X25519 (recommended)"
        case .nistCurves: return "NIST P-256"
        }
    }

    /// What "Generate key…" starts on: the library's default where it
    /// offers it, otherwise the first it offers; nil when it offers none.
    static func initialChoice(in offered: [PGPKeyProfile]) -> PGPKeyProfile? {
        offered.contains(.modern) ? .modern : offered.first
    }
}

struct PGPKeyGenerationRequest: Sendable, Equatable {
    /// `Name <address>`.
    var userID: String
    var profile: PGPKeyProfile = .modern
    /// Nil: the library's default (two years). At most ten years.
    var expiresInSeconds: Int?
}

/// A key just made, held only by the caller. `secretKey` and `revocation`
/// are secrets: they go to the user's backup, the secret key also to the
/// Keychain; never to a log, the database or a file the user did not pick.
/// Its descriptions and mirror name the profile and byte counts only, so a
/// dump or the debugger never prints the key.
struct PGPGeneratedKey: Sendable, Equatable {
    let summary: PGPKeySummary
    let profile: PGPKeyProfile
    /// The armored certificate.
    let publicKey: Data
    /// The armored secret key, protected under the passphrase (Argon2id,
    /// AES-256-GCM).
    let secretKey: Data
    /// An armored certificate carrying the key's revocation: whoever holds
    /// it can revoke the key. Backup only.
    let revocation: Data
}

extension PGPGeneratedKey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String {
        "PGPGeneratedKey(\(summary.key.fingerprint), \(profile.rawValue), public \(publicKey.count) bytes, "
            + "secret \(secretKey.count) bytes, revocation \(revocation.count) bytes)"
    }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["description": description], displayStyle: .struct) }
}

/// A detached signature, armored (`BEGIN PGP SIGNATURE`).
struct PGPDetachedSignature: Sendable, Equatable {
    enum Hash: String, Sendable, Equatable {
        /// The only hash the library signs with today (policy v1).
        case sha256

        /// The `micalg` parameter of `multipart/signed` (RFC 3156).
        var micalg: String { "pgp-\(rawValue)" }
    }

    let armored: Data
    let hash: Hash
}

/// Who a message is encrypted to. The fingerprints are the app's decision
/// to trust those keys for those people (confirmed at import, DEC-064); the
/// engine never adds a key on its own. The sender is always a recipient.
struct PGPEncryptionRequest: Sendable, Equatable {
    /// The sender's key (primary fingerprint).
    let sender: PGPKeyReference
    /// Primary fingerprints of the recipients' keys.
    let recipients: [PGPKeyReference]
}

struct PGPEncryptionPlan: Sendable, Equatable {
    enum Cipher: String, Sendable, Equatable {
        case aes256, aes128
    }

    struct Recipient: Sendable, Equatable {
        /// The recipient's key (primary fingerprint).
        let key: PGPKeyReference
        /// The subkey the message is encrypted to.
        let encryptionKey: PGPKeyReference
    }

    /// AES in GCM mode, in a SEIPD v2 packet: nothing else is accepted.
    let cipher: Cipher
    /// Every recipient and the sender, once each.
    let recipients: [Recipient]
}

struct PGPEncryptedMessage: Sendable, Equatable {
    /// The armored OpenPGP message (`BEGIN PGP MESSAGE`).
    let armored: Data
    let plan: PGPEncryptionPlan
}

/// Why an outbound call failed: the library's own codes, one each, and two
/// of the app's (`unavailable`, `keysUnavailable`). None of them comes with
/// output, and none is a reason to send without the protection asked for.
enum PGPOutboundError: Error, Sendable, Equatable {
    /// No OpenPGP library in this build.
    case unavailable
    /// The stored keys could not be read (a locked or refused Keychain, a
    /// database error).
    case keysUnavailable
    /// The request was refused as written (a bad user ID, expiry or
    /// fingerprint, or the sender's certificate missing).
    case invalidOptions
    /// A key outside the outbound policy: an older algorithm or format, or a
    /// secret key not protected as generated keys are.
    case policyViolation
    case keyExpired
    case keyRevoked
    /// The sender's key has no usable signing subkey.
    case noSigningKey
    /// A recipient's key has no usable encryption subkey.
    case noEncryptionKey
    /// The passphrase does not unlock the key.
    case badPassphrase
    /// No passphrase was given.
    case passphraseRequired
    /// No stored certificate for a recipient (or the sender).
    case recipientKeyNotAccepted
    /// A recipient's key does not take SEIPD v2 with AES-GCM.
    case noCommonAlgorithm
    case randomnessUnavailable
    case tooLarge
    case malformed
    /// No stored secret key for the signer.
    case noSecretKey
    /// The library failed (or answered with a code this build does not know).
    case internalFailure
}

/// The notice for a key DreaMail cannot sign with or encrypt to (DEC-097:
/// only modern algorithms; typical GnuPG keys do not qualify). The verdicts
/// are the library's; this only words them.
enum PGPOutboundNotice {
    /// Nil when there is nothing to say: the key is not valid (its own
    /// state is shown instead), or it works. Signing matters only for the
    /// user's own (secret) keys.
    static func text(for key: PGPKeySummary, canEncrypt: Bool) -> String? {
        guard key.validity == .valid else { return nil }
        let cannotSign = key.hasSecretKey && !key.canSignOutbound
        switch (cannotSign, !canEncrypt) {
        case (true, true):
            return "This key can decrypt mail, but DreaMail can’t sign or encrypt with it: it uses an older format. Generate a new key to send protected mail."
        case (true, false):
            return "DreaMail can’t sign with this key: it needs an Ed25519 or P-256 signing subkey. Generate a new key to sign mail."
        case (false, true):
            return key.hasSecretKey
                ? "DreaMail can’t encrypt mail to this key, so nobody using DreaMail can send you encrypted mail with it: it uses an older format."
                : "DreaMail can’t send encrypted mail to this key: it uses an older format. You can still check its signatures."
        case (false, false):
            return nil
        }
    }
}

/// The algorithm line of a key's details in Settings, e.g.
/// "Ed25519 / X25519 · v6": the library's names, the primary key's first,
/// then those of the subkeys the outbound policy would use, each once, and
/// the primary key's version. Nil when
/// the library says nothing. Only words what the library stated.
enum PGPKeyAlgorithms {
    static func text(for key: PGPKeySummary) -> String? {
        var seen: Set<String> = []
        let names = key.algorithms
            .map { $0.hasPrefix("unknown_") ? "Unknown algorithm" : $0 }
            .filter { seen.insert($0).inserted }
        guard !names.isEmpty else { return nil }
        return names.joined(separator: " / ") + (key.version.map { " · v\($0)" } ?? "")
    }
}
