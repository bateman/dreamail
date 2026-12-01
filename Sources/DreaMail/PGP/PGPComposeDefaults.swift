import Foundation

/// The state Sign and Encrypt start in when a compose window opens, chosen
/// per account in Settings → OpenPGP keys (DEC-106). There is no Encrypt
/// without Sign: turning Encrypt on turns Sign on too.
///
/// Stored in UserDefaults under the account (`defaultsKey`);
/// `AccountLifecycle.accountDefaultsKeys` forgets it with the account.
/// With the switch off (`PGPFeatures`) it is never read.
enum PGPComposeDefault: String, CaseIterable, Identifiable {
    /// Stored as "none" (the first name of the case).
    case off = "none"
    case sign
    case signAndEncrypt

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "None"
        case .sign: return "Sign"
        case .signAndEncrypt: return "Sign and encrypt"
        }
    }

    static func defaultsKey(accountId: String) -> String {
        "pgpComposeDefault.\(accountId)"
    }

    /// `.off` when unset or unreadable.
    static func stored(accountId: String, _ defaults: UserDefaults = .standard) -> PGPComposeDefault {
        defaults.string(forKey: defaultsKey(accountId: accountId)).flatMap(Self.init(rawValue:)) ?? .off
    }

    /// `.off` removes the key: nothing is kept for the default value.
    static func store(_ value: PGPComposeDefault, accountId: String, _ defaults: UserDefaults = .standard) {
        guard !accountId.isEmpty else { return }
        if value == .off {
            defaults.removeObject(forKey: defaultsKey(accountId: accountId))
        } else {
            defaults.set(value.rawValue, forKey: defaultsKey(accountId: accountId))
        }
    }
}

/// Which Sign/Encrypt state a compose window takes from its From account's
/// default (DEC-106). Pure, so the cases are tested without a window.
enum PGPComposeStart {
    struct State: Equatable {
        var sign: Bool
        var encrypt: Bool
    }

    /// The state a window should take once the From address's signing key
    /// is known; nil when the default does not decide it, and the window
    /// keeps the state it has.
    ///
    /// - reopened: a Gmail draft, a draft saved on this Mac or offline, an
    ///   undone send, a scheduled or Outbox row: it keeps the state it was
    ///   saved with.
    /// - inheritsEncryption: a reply to or forward of an encrypted message
    ///   (or one holding decrypted content): it stays encrypted.
    /// - toggledByHand: the user turned Sign or Encrypt on or off in this
    ///   window; a manual choice is never overridden, From change included.
    /// - hasSigningKey: without a usable key for the From address the
    ///   default does nothing: no "can't sign" state comes from it, and a
    ///   From change to such an address turns nothing off unseen.
    /// - current: the window's state now. Encrypt already on is never
    ///   turned off by a default (a From change to an account set to None
    ///   or Sign): that would save and send in clear text the user saw as
    ///   encrypted (DEC-097). Only a manual toggle turns it off.
    static func state(reopened: Bool, inheritsEncryption: Bool, toggledByHand: Bool,
                      default value: PGPComposeDefault, hasSigningKey: Bool,
                      current: State) -> State? {
        guard !reopened, !inheritsEncryption, !toggledByHand, !current.encrypt,
              hasSigningKey else { return nil }
        switch value {
        case .off: return State(sign: false, encrypt: false)
        case .sign: return State(sign: true, encrypt: false)
        case .signAndEncrypt: return State(sign: true, encrypt: true)
        }
    }

    /// The window may not let text leave the Mac yet: its From account is
    /// set to Sign and encrypt and the key lookup that decides whether
    /// Encrypt comes on has not ended (at open, or after a From change).
    /// While true nothing is saved to Gmail or the Outbox and nothing is
    /// sent: a gate, not a race against the lookup.
    static func holdsPlaintext(pgpEnabled: Bool, lookupSettled: Bool, reopened: Bool,
                               inheritsEncryption: Bool, toggledByHand: Bool, encryptOn: Bool,
                               default value: PGPComposeDefault) -> Bool {
        pgpEnabled && !lookupSettled && !reopened && !inheritsEncryption && !toggledByHand
            && !encryptOn && value == .signAndEncrypt
    }
}
