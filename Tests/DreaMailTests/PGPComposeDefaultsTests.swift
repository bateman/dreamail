import XCTest

/// The per-account OpenPGP default for new messages (DEC-106): which
/// Sign/Encrypt state a compose window opens with, for each kind of window,
/// default, key availability, manual toggle and From change; and where the
/// setting is kept and forgotten.
final class PGPComposeDefaultsTests: XCTestCase {

    private typealias Start = PGPComposeStart.State
    private let off = Start(sign: false, encrypt: false)
    private let signed = Start(sign: true, encrypt: false)
    private let both = Start(sign: true, encrypt: true)

    private func start(reopened: Bool = false, inherits: Bool = false, byHand: Bool = false,
                       _ value: PGPComposeDefault, key: Bool = true,
                       now: Start = Start(sign: false, encrypt: false)) -> Start? {
        PGPComposeStart.state(reopened: reopened, inheritsEncryption: inherits, toggledByHand: byHand,
                              default: value, hasSigningKey: key, current: now)
    }

    /// New message, reply, reply all and forward are the same case for the
    /// decision: a fresh window that inherits nothing.
    func testAFreshWindowTakesTheDefaultWhenTheAddressHasAKey() {
        XCTAssertEqual(start(.none), off)
        XCTAssertEqual(start(.sign), signed)
        XCTAssertEqual(start(.signAndEncrypt), both)
    }

    /// No usable signing key: the default does nothing, so no red
    /// "can't sign" or "can't encrypt" state appears because of it.
    func testWithoutAKeyTheDefaultDoesNothing() {
        for value in PGPComposeDefault.allCases {
            XCTAssertEqual(start(value, key: false), off, value.rawValue)
        }
    }

    /// A reopened draft (Gmail, this Mac, Outbox), an undone send or a
    /// reopened scheduled row keeps the state it was saved with.
    func testAReopenedMessageKeepsItsSavedState() {
        for value in PGPComposeDefault.allCases {
            for key in [true, false] {
                XCTAssertNil(start(reopened: true, value, key: key), value.rawValue)
            }
        }
    }

    /// A reply to or forward of encrypted mail stays encrypted, whatever the
    /// default (even None, even without a key).
    func testAReplyToEncryptedMailKeepsItsInheritance() {
        for value in PGPComposeDefault.allCases {
            for key in [true, false] {
                XCTAssertNil(start(inherits: true, value, key: key), value.rawValue)
            }
        }
    }

    /// A manual toggle is never overridden: not when the key turns up after
    /// it, not at a From change.
    func testAManualToggleIsNeverOverridden() {
        for value in PGPComposeDefault.allCases {
            for key in [true, false] {
                XCTAssertNil(start(byHand: true, value, key: key), value.rawValue)
            }
        }
    }

    /// From change: the new account's default replaces the old one (the
    /// window asks again with the new account's default, key and the state
    /// it has), unless the user toggled by hand in between.
    func testAFromChangeAppliesTheNewAccountsDefault() {
        // A: Sign; B: Sign and encrypt, None, or no key.
        XCTAssertEqual(start(.signAndEncrypt, now: signed), both)
        XCTAssertEqual(start(.none, now: signed), off)
        XCTAssertEqual(start(.signAndEncrypt, key: false, now: signed), off, "never a red state")
        // A: None; B: Sign.
        XCTAssertEqual(start(.sign, now: off), signed)
        // Toggled by hand on A: B's default does not apply.
        XCTAssertNil(start(byHand: true, .none, now: signed))
    }

    /// Encrypt already on is never turned off by a default: changing From
    /// to an account set to None or Sign, or to an address without a key,
    /// would otherwise save and send in clear text shown as encrypted
    /// (DEC-097). The window stays as it is; only a manual toggle turns it
    /// off.
    func testADefaultNeverTurnsEncryptOff() {
        for value in PGPComposeDefault.allCases {
            for key in [true, false] {
                XCTAssertNil(start(value, key: key, now: both), "\(value.rawValue) key: \(key)")
            }
        }
    }

    // MARK: Storage

    private func freshDefaults() throws -> UserDefaults {
        let name = "PGPComposeDefaultsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return defaults
    }

    func testTheSettingIsPerAccountAndNoneByDefault() throws {
        let defaults = try freshDefaults()
        XCTAssertEqual(PGPComposeDefault.stored(accountId: "a@x.com", defaults), .none)
        PGPComposeDefault.store(.signAndEncrypt, accountId: "a@x.com", defaults)
        PGPComposeDefault.store(.sign, accountId: "b@x.com", defaults)
        XCTAssertEqual(PGPComposeDefault.stored(accountId: "a@x.com", defaults), .signAndEncrypt)
        XCTAssertEqual(PGPComposeDefault.stored(accountId: "b@x.com", defaults), .sign)
        // None keeps nothing.
        PGPComposeDefault.store(.none, accountId: "a@x.com", defaults)
        XCTAssertNil(defaults.object(forKey: PGPComposeDefault.defaultsKey(accountId: "a@x.com")))
        // An unknown value reads as None.
        defaults.set("encrypt", forKey: PGPComposeDefault.defaultsKey(accountId: "c@x.com"))
        XCTAssertEqual(PGPComposeDefault.stored(accountId: "c@x.com", defaults), .none)
        // No account: nothing stored.
        PGPComposeDefault.store(.sign, accountId: "", defaults)
        XCTAssertNil(defaults.object(forKey: PGPComposeDefault.defaultsKey(accountId: "")))
    }

    /// There is no Encrypt without Sign among the choices.
    func testTheChoicesAreNoneSignAndSignAndEncrypt() {
        XCTAssertEqual(PGPComposeDefault.allCases.map(\.title), ["None", "Sign", "Sign and encrypt"])
    }

    func testTheSettingIsForgottenWithTheAccount() throws {
        let defaults = try freshDefaults()
        PGPComposeDefault.store(.signAndEncrypt, accountId: "a@x.com", defaults)
        PGPComposeDefault.store(.sign, accountId: "b@x.com", defaults)
        AccountLifecycle.clearAccountDefaults(accountId: "a@x.com", defaults: defaults)
        XCTAssertEqual(PGPComposeDefault.stored(accountId: "a@x.com", defaults), .none)
        XCTAssertEqual(PGPComposeDefault.stored(accountId: "b@x.com", defaults), .sign)
    }

    // MARK: Wiring

    /// The window applies the default when the key lookup ends (which
    /// restarts at every From change), only with the switch on, and every
    /// manual Sign/Encrypt toggle marks the window as chosen by hand.
    func testComposeAppliesTheDefaultAfterTheKeyLookupAndRespectsManualToggles() throws {
        let compose = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/ComposeView.swift")
        let task = try XCTUnwrap(compose.range(of: ".task(id: \"\\(signingAccountId)|\\(signingAddress)\") {"))
        let taskEnd = try XCTUnwrap(compose.range(of: "\n        }\n", range: task.upperBound..<compose.endIndex))
        let taskBody = compose[task.upperBound..<taskEnd.lowerBound]
        let keySet = try XCTUnwrap(taskBody.range(of: "signKey = key"))
        let apply = try XCTUnwrap(taskBody.range(of: "applyPGPComposeDefault()"))
        XCTAssertLessThan(keySet.lowerBound, apply.lowerBound, "applied once the key is known")
        XCTAssertTrue(compose.contains("guard PGPFeatures.isEnabled, !didFinish, !isSigning,"))
        XCTAssertTrue(compose.contains("current: .init(sign: signOn, encrypt: encryptOn))"))
        // Suggested replies wait for the default on an encrypt-by-default
        // account, and are asked again once it settled.
        XCTAssertTrue(compose.contains("|| PGPComposeDefault.stored(accountId: signingAccountId) != .signAndEncrypt else { return }"))
        XCTAssertTrue(compose.contains("pgpDefaultSettled = true\n                suggestRepliesIfEligible()"))
        XCTAssertTrue(compose.contains("if start.encrypt && !encryptOn { toggleEncrypt() }"),
                      "the default turns Encrypt on, never off")
        // The sign button, the encrypt button and shortcut (both through
        // `requestEncryptToggle`), and the padlock popover's button.
        XCTAssertEqual(compose.components(separatedBy: "pgpToggledByHand = true").count - 1, 3)
        for entry in ["signOn.toggle()", "guard encryptOn && (encryptedOriginal || holdsDecryptedContent) else { return toggleEncrypt() }"] {
            let at = try XCTUnwrap(compose.range(of: entry), entry)
            let before = compose[compose.index(at.lowerBound, offsetBy: -80)..<at.lowerBound]
            XCTAssertTrue(before.contains("pgpToggledByHand = true"), entry)
        }
    }
}
