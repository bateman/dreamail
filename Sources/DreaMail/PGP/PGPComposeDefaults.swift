import Foundation

/// The state Sign and Encrypt start in when a compose window opens, chosen
/// per account in Settings → OpenPGP keys (DEC-106). There is no Encrypt
/// without Sign: turning Encrypt on turns Sign on too.
///
/// Stored in UserDefaults under the account (`defaultsKey`);
/// `AccountLifecycle.accountDefaultsKeys` forgets it with the account.
/// With the switch off (`PGPFeatures`) it is never read.
enum PGPComposeDefault: String, CaseIterable, Identifiable {
    case none
    case sign
    case signAndEncrypt

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "None"
        case .sign: return "Sign"
        case .signAndEncrypt: return "Sign and encrypt"
        }
    }

    static func defaultsKey(accountId: String) -> String {
        "pgpComposeDefault.\(accountId)"
    }

    /// `.none` when unset or unreadable.
    static func stored(accountId: String, _ defaults: UserDefaults = .standard) -> PGPComposeDefault {
        defaults.string(forKey: defaultsKey(accountId: accountId)).flatMap(Self.init(rawValue:)) ?? .none
    }

    /// `.none` removes the key: nothing is kept for the default value.
    static func store(_ value: PGPComposeDefault, accountId: String, _ defaults: UserDefaults = .standard) {
        guard !accountId.isEmpty else { return }
        if value == .none {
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
    ///   default does nothing, so no "can't sign" state comes from it.
    static func state(reopened: Bool, inheritsEncryption: Bool, toggledByHand: Bool,
                      default value: PGPComposeDefault, hasSigningKey: Bool) -> State? {
        guard !reopened, !inheritsEncryption, !toggledByHand else { return nil }
        guard hasSigningKey else { return State(sign: false, encrypt: false) }
        switch value {
        case .none: return State(sign: false, encrypt: false)
        case .sign: return State(sign: true, encrypt: false)
        case .signAndEncrypt: return State(sign: true, encrypt: true)
        }
    }
}
