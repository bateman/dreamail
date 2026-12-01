import AppKit
import Foundation
import GRDB
import Observation

/// OpenPGP in the running app (step 4B, scope B): the check of the messages
/// the user opens, the passphrases typed this session, and the keys of each
/// account for Settings. Does nothing unless the build turns OpenPGP on
/// (`PGPFeatures.isEnabled`): every entry point returns first.
///
/// What it keeps is in memory only and per session: a message's raw form
/// and decrypted text are never written anywhere (not the database, the
/// search index, a log or a notification) and go when the app quits, the
/// account goes, the keys change, or the screen locks or the Mac sleeps.
@MainActor
@Observable
final class PGPCenter {
    /// What the view needs of a checked message, and nothing more: the
    /// plaintext, raw signed bytes and the rest of `PGPMessageSecurity` are
    /// dropped once this is built.
    struct Reading: Equatable, Sendable {
        let indicator: PGPIndicator
        let body: PGPBodyDisplay
        /// The text of an encrypted part decrypted on request.
        let separatePart: String?
        let signatures: [PGPSignatureLine]
        /// The attachments inside a message decrypted whole, names and sizes
        /// only (`PGPAttachments`): saved one at a time, on request.
        let attachments: PGPAttachmentListing
        /// Where the list shows this message's seal (`listSeals`), set only
        /// when the indicator earns it (`PGPDisplay.listSealSigner`).
        var listSeal: ListSeal?

        init(indicator: PGPIndicator, body: PGPBodyDisplay, separatePart: String?,
             signatures: [PGPSignatureLine], attachments: PGPAttachmentListing = .empty) {
            self.indicator = indicator
            self.body = body
            self.separatePart = separatePart
            self.signatures = signatures
            self.attachments = attachments
        }

        /// Built off the main actor: the plaintext can be tens of MiB.
        /// `displayedFrom` is the From the message card shows: the signed
        /// mark is given only when it names the address the signature
        /// vouches for.
        static func build(_ security: PGPMessageSecurity, displayedFrom: String) -> Reading {
            let indicator = PGPDisplay.bound(PGPSecurityRules.indicator(for: security),
                                             displayedFrom: displayedFrom)
            return Reading(indicator: indicator,
                           body: PGPDisplay.body(for: security, indicator: indicator),
                           separatePart: PGPDisplay.separatePart(for: security),
                           signatures: PGPDisplay.signatureLines(security),
                           attachments: Self.attachments(security, indicator: indicator))
        }

        /// Only for a message decrypted whole and shown in place: the
        /// attachments of a part decrypted on request, or of a message whose
        /// content is withheld, are not listed.
        static func attachments(_ security: PGPMessageSecurity,
                                indicator: PGPIndicator) -> PGPAttachmentListing {
            guard case .decrypted(let result, true) = security.encryption,
                  indicator.render.decryptedContent == .inline else { return .empty }
            return PGPAttachments.list(inEntity: result.plaintext)
        }
    }

    /// What the list row shows of a message: conversation, date (in
    /// milliseconds, as Gmail gives it, so a value read back from the
    /// database compares equal), sender address and snippet. The row gets
    /// the seal only when all match the conversation's newest message, so a
    /// message received in the same millisecond with another sender or text
    /// never shows next to someone else's seal.
    struct ListSealKey: Hashable, Sendable {
        let threadId: String
        let millis: Int64
        let fromEmail: String
        let snippet: String

        init(threadId: String, date: Date, fromHeader: String, snippet: String) {
            self.threadId = threadId
            millis = Self.millis(date)
            fromEmail = MessageParser.emailAddress(fromHeader).lowercased()
            self.snippet = snippet
        }

        /// The row's side: the thread's newest message as the list has it.
        init(thread: MailThread) {
            threadId = thread.id
            millis = Self.millis(thread.lastDate)
            fromEmail = thread.fromEmail
            snippet = thread.snippet
        }

        static func millis(_ date: Date) -> Int64 {
            Int64((date.timeIntervalSince1970 * 1000).rounded())
        }
    }

    /// A message's seal: where the row shows it, and the address the
    /// signature is bound to, for the tooltip and VoiceOver.
    struct ListSeal: Equatable, Sendable {
        let key: ListSealKey
        let signer: String
    }

    /// The messages whose reading earns the list's seal → the signer's
    /// address. Derived from `readings` alone (`refreshListSeals`, after
    /// every change to them), so it empties wherever they do (lock, sleep,
    /// keys, passphrase, account, eviction). Stored and reassigned only when
    /// it changes, so the list does not lay out again for readings that
    /// carry no seal. Only messages already checked: nothing is verified
    /// for the list.
    private(set) var listSeals: [ListSealKey: String] = [:]

    private func refreshListSeals() {
        var seals: [ListSealKey: String] = [:]
        if enabled {
            for case let seal? in readings.values.map(\.listSeal) { seals[seal.key] = seal.signer }
        }
        if seals != listSeals { listSeals = seals }
    }

    /// Settings → OpenPGP keys remembers the account it shows here.
    nonisolated static let settingsAccountKey = "settings.openPGP.account"
    /// A key file above this is refused before it is read in full.
    nonisolated static let maxKeyFileBytes = 1024 * 1024
    nonisolated static let maxKeysPerFile = 50

    /// By message id (`Message.id`).
    private(set) var readings: [String: Reading] = [:]
    /// Messages checked and found to carry no signed or encrypted OpenPGP
    /// structure (a key attachment, say): shown as any other message.
    private(set) var plain: Set<String> = []
    /// Messages that could not be checked just now (the raw message could
    /// not be fetched, the keys could not be read): a neutral "can't check"
    /// indicator, remote content still blocked, and another try at the next
    /// open. Never cached as a verdict.
    private(set) var uncheckable: Set<String> = []
    /// Bumped when readings are dropped because keys, a passphrase or the
    /// lock state changed: open cards check again. Not on eviction, so a
    /// pane with more candidates than the cache holds cannot loop.
    private(set) var generation = 0
    /// Bumped whenever an account's keys change, so Settings reloads.
    private(set) var keysRevision = 0
    /// Accounts and addresses `bindImportedKeys` looked at for a keys revision.
    @ObservationIgnored private var bindingsChecked: Set<String> = []
    /// The last passphrase tried for an account was wrong.
    private(set) var wrongPassphrase: Set<String> = []

    @ObservationIgnored private var inFlight: Set<String> = []
    let passphrases = PGPPassphrases()
    /// Signing passphrases, five minutes from last use (DEC-097).
    let signingPassphrases: PGPSigningPassphrases
    /// Bumped when signing passphrases are forgotten (lock, sleep, keys or
    /// account gone), so a signing that was in flight does not put one back.
    @ObservationIgnored private var signingEpoch = 0
    let secrets: any PGPSecretKeyStorage
    private let database: any DatabaseWriter
    let enabled: Bool
    private let makeEngine: (any PGPKeyStore) -> any OpenPGPEngine
    private let defaults: UserDefaults
    private let observers = ObserverTokens()
    /// Drops an account's OpenPGP sending permission (DEC-104).
    private let forgetSendPermission: (String) -> Void

    /// At most this many readings are kept; the oldest go first. Each
    /// holds at most `PGPDisplay.maxShownBytes` of text.
    private static let maxReadings = 256
    @ObservationIgnored private var order: [String] = []
    /// `isCandidate` per message, so the body scan runs once, not on every
    /// render of the card.
    @ObservationIgnored private var candidates: [String: Bool] = [:]

    /// `secrets` and `makeEngine` are for tests; the app uses the Keychain
    /// and this build's engine.
    init(database: any DatabaseWriter, enabled: Bool = PGPFeatures.isEnabled,
         secrets: any PGPSecretKeyStorage = KeychainPGPSecretKeys(),
         defaults: UserDefaults = .standard,
         signingPassphrases: PGPSigningPassphrases = PGPSigningPassphrases(),
         makeEngine: @escaping (any PGPKeyStore) -> any OpenPGPEngine = PGPEngines.engine(store:),
         forgetSendPermission: @escaping (String) -> Void = {
             Keychain.delete(SMTPSendAuthorization.keychainKey(accountId: $0))
         }) {
        self.database = database
        self.forgetSendPermission = forgetSendPermission
        self.signingPassphrases = signingPassphrases
        self.enabled = enabled
        self.secrets = secrets
        self.defaults = defaults
        self.makeEngine = makeEngine
        if enabled { forgetOnLockAndSleep() }
    }

    /// Passphrases and decrypted text leave memory when the screen locks or
    /// the Mac sleeps.
    private func forgetOnLockAndSleep() {
        let forget: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.lockedOrAsleep() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            observers.add(workspace, workspace.addObserver(forName: name, object: nil, queue: .main, using: forget))
        }
        let distributed = DistributedNotificationCenter.default()
        observers.add(distributed, distributed.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main, using: forget))
    }

    func lockedOrAsleep() {
        passphrases.forgetAll()
        forgetSigningPassphrases(accountId: nil)
        wrongPassphrase = []
        readings = [:]
        order = []
        refreshListSeals()
        generation &+= 1
    }

    /// Whether `message` may carry OpenPGP (`PGPDisplay.isCandidate`),
    /// scanned once per message and body. False with the switch off.
    func isCandidate(_ message: Message, attachments: [AttachmentRow]) -> Bool {
        guard enabled else { return false }
        let pgpMIME = message.isPGPMIME == true
        let key = "\(message.id)|\(message.bodyText.utf8.count)|\(attachments.count)|\(pgpMIME)"
        if let known = candidates[key] { return known }
        if candidates.count > 4096 { candidates = [:] }
        let found = PGPDisplay.isCandidate(bodyText: message.bodyText, attachments: attachments,
                                           pgpMIME: pgpMIME, enabled: true)
        candidates[key] = found
        return found
    }

    func engine(accountId: String) -> any OpenPGPEngine {
        makeEngine(DatabasePGPKeyStore(accountId: accountId, database: database,
                                       secrets: secrets, passphrases: passphrases))
    }

    // MARK: - Reading

    /// Checks `message` once, if it looks like OpenPGP: fetches its raw
    /// form and asks the engine. `decryptPart` is the user's explicit
    /// request to decrypt an encrypted part of a larger message.
    /// `fetchRaw` returns the raw message for a Gmail message id
    /// (`GmailClient.getRawMessage`).
    func check(_ message: Message, attachments: [AttachmentRow],
               fetchRaw: (String) async throws -> Data, decryptPart: Bool = false) async {
        guard enabled, isCandidate(message, attachments: attachments) else { return }
        guard decryptPart || (readings[message.id] == nil && !plain.contains(message.id)),
              !inFlight.contains(message.id) else { return }
        inFlight.insert(message.id)
        defer { inFlight.remove(message.id) }
        guard let raw = try? await fetchRaw(message.gmailId) else {
            uncheckable.insert(message.id)
            return
        }
        // Keys, a passphrase or the lock state may change while the engine
        // works (`generation`). A result computed before such a change is
        // never stored: the check runs again with what holds now.
        for _ in 0..<Self.maxAttempts {
            let started = generation
            let engine = engine(accountId: message.accountId)
            let checked = await PGPInspection.security(ofRaw: raw, engine: engine, enabled: enabled,
                                                       decryptPartOnRequest: decryptPart)
            guard generation == started else { continue }
            guard let security = checked else {
                uncheckable.remove(message.id)
                plain.insert(message.id)
                return
            }
            // The keys could not be read: no verdict, try again later.
            if case .failed(.keysUnavailable) = security.encryption {
                uncheckable.insert(message.id)
                return
            }
            if case .notChecked(.keysUnavailable) = security.signature {
                uncheckable.insert(message.id)
                return
            }
            let displayedFrom = message.fromHeader
            var reading = await Task.detached(priority: .userInitiated) {
                Reading.build(security, displayedFrom: displayedFrom)
            }.value
            if let signer = PGPDisplay.listSealSigner(reading.indicator, fromHeader: message.fromHeader) {
                reading.listSeal = ListSeal(
                    key: ListSealKey(threadId: message.threadId, date: message.date,
                                     fromHeader: message.fromHeader, snippet: message.snippet),
                    signer: signer)
            }
            guard generation == started else { continue }
            uncheckable.remove(message.id)
            store(reading, for: message.id)
            if case .failed(.passphraseRequired) = security.encryption,
               passphrases.passphrase(accountId: message.accountId) != nil {
                wrongPassphrase.insert(message.accountId)
            } else if case .decrypted = security.encryption {
                wrongPassphrase.remove(message.accountId)
            }
            return
        }
        // Still changing: no verdict now; the next open checks again.
        uncheckable.insert(message.id)
    }

    /// Checks restarted because keys or a passphrase changed meanwhile.
    private static let maxAttempts = 3

    /// Saves one attachment the pane listed for `message` to `destination`,
    /// which the user chose in a save panel just now. Nothing is kept from
    /// the first decryption: the message is fetched and decrypted again, and
    /// only the bytes of that attachment (same position, size and SHA-256)
    /// are written, to that file only, quarantined like any saved
    /// attachment (`PGPAttachments.write`). Never previewed, opened or
    /// revealed in the Finder. Throws with the switch off,
    /// for an attachment not listed now, and when the message no longer
    /// decrypts to it.
    func saveAttachment(_ attachment: PGPDecryptedAttachment, of message: Message, to destination: URL,
                        fetchRaw: (String) async throws -> Data) async throws {
        guard enabled, readings[message.id]?.attachments.shown.contains(attachment) == true else {
            throw PGPAttachmentError.unavailable
        }
        let raw: Data
        do {
            raw = try await fetchRaw(message.gmailId)
        } catch {
            throw PGPAttachmentError.unavailable
        }
        let security = await PGPInspection.security(ofRaw: raw, engine: engine(accountId: message.accountId),
                                                    enabled: enabled)
        guard let security, case .decrypted(let result, true) = security.encryption,
              PGPSecurityRules.indicator(for: security).render.decryptedContent == .inline else {
            throw PGPAttachmentError.unavailable
        }
        // The screen locked, the keys or the account changed meanwhile: the
        // pane no longer lists it, so nothing is written.
        guard readings[message.id]?.attachments.shown.contains(attachment) == true else {
            throw PGPAttachmentError.unavailable
        }
        try await Task.detached(priority: .userInitiated) {
            guard let data = PGPAttachments.data(of: attachment, inEntity: result.plaintext) else {
                throw PGPAttachmentError.changed
            }
            try PGPAttachments.write(data, to: destination)
        }.value
    }

    /// Remote content stays blocked for a message that may be OpenPGP
    /// until it is checked, and after, whenever the rules say so (EFAIL).
    func blocksRemoteContent(_ message: Message, candidate: Bool) -> Bool {
        guard enabled, candidate, !plain.contains(message.id) else { return false }
        return readings[message.id]?.indicator.render.blocksRemoteContent ?? true
    }

    private func store(_ reading: Reading, for id: String) {
        readings[id] = reading
        order.removeAll { $0 == id }
        order.append(id)
        while order.count > Self.maxReadings {
            readings[order.removeFirst()] = nil
        }
        refreshListSeals()
    }

    /// The passphrase for `accountId`'s secret keys, for this session. The
    /// messages that asked for it are checked again when next shown.
    func unlock(accountId: String, passphrase: String) {
        guard enabled else { return }
        passphrases.set(Data(passphrase.utf8), accountId: accountId)
        forgetReadings { $0.accountId == accountId }
    }

    // MARK: - Keys (Settings)

    func keys(accountId: String) async throws -> [PGPKeySummary] {
        guard enabled else { return [] }
        return try await engine(accountId: accountId).keys()
    }

    /// What a key file holds, stored nowhere, for the confirmation screen.
    /// Bounded: at most `maxKeyFileBytes` and `maxKeysPerFile`.
    func inspect(_ data: Data, accountId: String) async throws -> [PGPKeySummary] {
        guard enabled else { throw PGPEngineError.unavailable }
        guard data.count <= Self.maxKeyFileBytes else { throw PGPEngineError.tooLarge }
        let keys = try await engine(accountId: accountId).inspectKeys(data)
        guard keys.count <= Self.maxKeysPerFile else { throw PGPEngineError.tooLarge }
        return keys
    }

    /// Public keys from a file; with `secret`, secret keys (each still under
    /// its own passphrase) and their public halves. Only after the user
    /// confirmed what `inspect` showed; the same limits apply.
    ///
    /// A file that holds a secret key is refused as a public import (it
    /// would keep only the public half, and the key would not be "Your
    /// key"). A secret import counts only once every key's secret half reads
    /// back from the secret store; otherwise it fails, never "Imported".
    ///
    /// A secret key that can sign becomes the key of each of
    /// `sendingAddresses` its user IDs name (`plannedBindings`), so it can
    /// sign as a generated key does; an address's usable key is kept.
    func importKeys(_ data: Data, accountId: String, secret: Bool,
                    sendingAddresses: [String] = []) async throws -> [PGPKeySummary] {
        let inspected = try await inspect(data, accountId: accountId)
        if !secret && Self.holdsSecretKeys(data, inspected) { throw PGPKeyImportError.secretKeyInPublicImport }
        var store = DatabasePGPKeyStore(accountId: accountId, database: database,
                                        secrets: secrets, passphrases: passphrases)
        if secret, let plan = await plannedBindings(for: inspected, accountId: accountId,
                                                    sendingAddresses: sendingAddresses) {
            store.identityBindings = Dictionary(plan.bindings.map { ($0.key, $0.addresses) },
                                                uniquingKeysWith: { first, _ in first })
            store.replaceableKeys = plan.replaceable
        }
        let engine = makeEngine(store)
        // Also on a failure: a secret import stores certificates before the
        // secret halves, so a Keychain that refuses still changed the keys.
        defer { keysChanged(accountId: accountId) }
        let imported: [PGPKeySummary]
        do {
            imported = secret ? try await engine.importSecretKeys(data) : try await engine.importKeys(data)
        } catch is KeychainError {
            throw PGPEngineError.keysUnavailable
        }
        try await Self.checkListed(imported, secret: secret, by: engine)
        return imported
    }

    /// An import reports success only when the account's key list (what
    /// Settings shows) lists every imported key, as the user's own for a
    /// secret import.
    private static func checkListed(_ imported: [PGPKeySummary], secret: Bool,
                                    by engine: any OpenPGPEngine) async throws {
        let listed: [PGPKeySummary]
        do {
            listed = try await engine.keys()
        } catch is KeychainError {
            throw PGPEngineError.keysUnavailable
        }
        for key in imported {
            guard let row = listed.first(where: { $0.key == key.key }), !secret || row.hasSecretKey else {
                throw PGPKeyImportError.notListed
            }
        }
    }

    /// The file holds a secret key: the library says so, or it is armored
    /// as one (the backup DreaMail writes at generation is).
    nonisolated static func holdsSecretKeys(_ data: Data, _ keys: [PGPKeySummary]) -> Bool {
        keys.contains(where: \.hasSecretKey)
            || data.range(of: Data(("-----BEGIN PGP " + "PRIVATE KEY BLOCK-----").utf8)) != nil
    }

    /// "Export public key…": the stored certificate of `key`, byte for byte
    /// as the library re-serialized it when it was imported or generated
    /// (self-signatures and user IDs included). It comes from the database,
    /// which holds certificates only, never from the secret store; and it
    /// leaves only once `isPublicExport` holds for it, as the library reads
    /// it.
    func exportPublicKey(_ key: PGPKeyReference, accountId: String) async throws -> Data {
        guard enabled else { throw PGPEngineError.unavailable }
        let store = publicStore(accountId: accountId)
        guard let certificate = try await store.certificate(key) else { throw PGPKeyExportError.notStored }
        let read = try await makeEngine(store).inspectKeys(certificate)
        guard Self.isPublicExport(certificate, read, of: key) else { throw PGPKeyExportError.notPublic }
        return certificate
    }

    /// Read as exactly `key`, with no secret part (`holdsSecretKeys`); and,
    /// whitespace aside, one ASCII-armored public key block and nothing
    /// else: no second block, no bytes before BEGIN or after END (the
    /// library's armor reader skips those, so it would not see a secret
    /// packet there).
    nonisolated static func isPublicExport(_ data: Data, _ keys: [PGPKeySummary], of key: PGPKeyReference) -> Bool {
        guard keys.map(\.key) == [key], !holdsSecretKeys(data, keys) else { return false }
        let space: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]
        guard let start = data.firstIndex(where: { !space.contains($0) }),
              let last = data.lastIndex(where: { !space.contains($0) }) else { return false }
        let text = data[start...last]
        func count(_ marker: String) -> Int {
            let needle = Data(marker.utf8)
            var found = 0, from = data.startIndex
            while let range = data.range(of: needle, in: from..<data.endIndex) {
                found += 1
                from = range.upperBound
            }
            return found
        }
        return text.starts(with: Data("-----BEGIN PGP PUBLIC KEY BLOCK-----".utf8))
            && text.reversed().starts(with: Data("-----END PGP PUBLIC KEY BLOCK-----".utf8).reversed())
            && count("-----BEGIN PGP ") == 1 && count("-----END PGP ") == 1
    }

    /// Keys of `accountId` whose row says the secret half is stored but
    /// which `listed` (what `keys` returned) does not show as the user's
    /// own: their Keychain item is gone. Reads no secret data; a Keychain
    /// that cannot be read already failed `keys`.
    func missingSecretKeys(accountId: String, listed: [PGPKeySummary]) async throws -> Set<PGPKeyReference> {
        guard enabled else { return [] }
        let flagged = try await database.read { try PGPKeyTable.secretKeyReferences($0, accountId: accountId) }
        return flagged.subtracting(listed.filter(\.hasSecretKey).map(\.key))
    }

    /// Notices for keys this app cannot sign with or encrypt to (DEC-097),
    /// by key, for the confirmation screen: only the library's verdict on
    /// each key (`inspect`'s flags). Nothing is stored or changed. Empty
    /// with the switch off, and when the library offers no outbound
    /// profile: nothing is known then.
    func outboundNotices(for keys: [PGPKeySummary], accountId: String) async -> [PGPKeyReference: String] {
        guard await offersOutbound(accountId: accountId) else { return [:] }
        return Self.notices(keys) { $0.canEncryptOutbound }
    }

    /// The same for the stored keys, for the key list. Signing is the
    /// library's flag; whether the key takes encrypted mail is asked of
    /// the library as a dry run (`planEncryption` to the key alone), which
    /// reads no secret key and needs no passphrase. A key whose answer is
    /// not known (the store cannot be read) gets no notice.
    func outboundNotices(stored keys: [PGPKeySummary], accountId: String) async -> [PGPKeyReference: String] {
        guard !keys.isEmpty, await offersOutbound(accountId: accountId) else { return [:] }
        let engine = engine(accountId: accountId)
        var encrypts: [PGPKeyReference: Bool] = [:]
        for key in keys where key.validity == .valid {
            do {
                _ = try await engine.planEncryption(PGPEncryptionRequest(sender: key.key, recipients: []))
                encrypts[key.key] = true
            } catch PGPOutboundError.keysUnavailable, PGPOutboundError.unavailable {
                continue
            } catch is CancellationError {
                return [:]
            } catch {
                encrypts[key.key] = false
            }
        }
        return Self.notices(keys.filter { encrypts[$0.key] != nil }) { encrypts[$0.key] ?? true }
    }

    /// The key types the library can generate, as it lists them; none
    /// when OpenPGP is off or the library does not answer.
    func keyProfiles(accountId: String) async -> [PGPKeyProfile] {
        guard enabled, let capabilities = try? await engine(accountId: accountId).capabilities() else { return [] }
        return capabilities.profiles
    }

    private func offersOutbound(accountId: String) async -> Bool {
        let profiles = await keyProfiles(accountId: accountId)
        return !profiles.isEmpty
    }

    private static func notices(_ keys: [PGPKeySummary],
                                canEncrypt: (PGPKeySummary) -> Bool) -> [PGPKeyReference: String] {
        var notices: [PGPKeyReference: String] = [:]
        for key in keys {
            if let text = PGPOutboundNotice.text(for: key, canEncrypt: canEncrypt(key)) {
                notices[key.key] = text
            }
        }
        return notices
    }

    func delete(_ key: PGPKeyReference, accountId: String) async throws {
        guard enabled else { throw PGPEngineError.unavailable }
        defer { keysChanged(accountId: accountId) }
        try await engine(accountId: accountId).deleteKey(key)
        // No secret key left: the account can no longer sign, so the
        // full-mail permission for OpenPGP sending (DEC-104) goes too.
        // A database that cannot be read keeps it.
        if let owners = try? await database.read({ try PGPKeyTable.secretKeyOwners($0) }),
           !owners.contains(where: { $0.accountId == accountId }) {
            forgetSendPermission(accountId)
        }
    }

    /// What binding `candidates` (secret keys) would do: each that can sign
    /// becomes the key of the `sendingAddresses` its user IDs name whose key
    /// is missing or can no longer sign (gone, no secret half, expired,
    /// revoked, or refused by the outbound policy); the first candidate
    /// wins an address. `replaceable` are those unusable keys' fingerprints.
    /// A bound key the library cannot read counts as usable. Nil when the
    /// keys cannot be read.
    func plannedBindings(for candidates: [PGPKeySummary], accountId: String, sendingAddresses: [String]) async
        -> (bindings: [(key: PGPKeyReference, addresses: [String])], replaceable: [String])? {
        guard enabled else { return nil }
        guard let read = try? await database.read({ db in
            (try PGPKeyRecord.filter(Column("accountId") == accountId && Column("hasSecretKey") == true)
                .fetchAll(db),
             try PGPIdentityTable.identities(db, accountId: accountId))
        }) else { return nil }
        let (rows, bound) = read
        let secretRows = Dictionary(rows.map { ($0.fingerprint, $0) }, uniquingKeysWith: { first, _ in first })
        let engine = engine(accountId: accountId)
        var replaceable: Set<String> = []
        for fingerprint in Set(bound.values.map(\.fingerprint)) {
            guard let row = secretRows[fingerprint] else { replaceable.insert(fingerprint); continue }
            guard let listed = try? await engine.inspectKeys(row.certificate),
                  let key = listed.first(where: { $0.key.fingerprint == fingerprint }) else { continue }
            if !PGPIdentityTable.canSign(key) { replaceable.insert(fingerprint) }
        }
        var free = sendingAddresses.map(PGPIdentityTable.normalized).filter { address in
            bound[address].map { replaceable.contains($0.fingerprint) } ?? true
        }
        var bindings: [(key: PGPKeyReference, addresses: [String])] = []
        for key in candidates where !free.isEmpty {
            let addresses = PGPIdentityTable.bindableAddresses(key, sending: free)
                .filter { bound[$0] != key.key }
            guard !addresses.isEmpty else { continue }
            bindings.append((key: key.key, addresses: addresses))
            free.removeAll(where: addresses.contains)
        }
        return (bindings, replaceable.sorted())
    }

    /// Secret keys imported before an import bound them to an address: they
    /// are bound as an import now binds (`plannedBindings`). Idempotent;
    /// never replaces a usable binding; reads certificates only, no secret
    /// key; nothing over a fictional mailbox (demo, UI test). Errors bind
    /// nothing. With `oncePerRevision`, an account and set of addresses is
    /// looked at once until its keys change.
    func bindImportedKeys(accountId: String, sendingAddresses: [String], oncePerRevision: Bool = false,
                          environment: [String: String] = ProcessInfo.processInfo.environment) async {
        guard enabled, !AppDatabase.isFixtureMailbox(environment: environment) else { return }
        let checkKey = "\(accountId)|\(keysRevision)|" + sendingAddresses.sorted().joined(separator: ",")
        if oncePerRevision {
            guard !bindingsChecked.contains(checkKey) else { return }
            if bindingsChecked.count > 256 { bindingsChecked = [] }
            bindingsChecked.insert(checkKey)
        }
        guard let rows = try? await database.read({ db in
            try PGPKeyRecord.filter(Column("accountId") == accountId && Column("hasSecretKey") == true)
                .order(Column("addedAt"), Column("fingerprint")).fetchAll(db)
        }), !rows.isEmpty, !sendingAddresses.isEmpty else { return }
        let engine = engine(accountId: accountId)
        var candidates: [PGPKeySummary] = []
        for row in rows {
            guard let listed = try? await engine.inspectKeys(row.certificate) else { continue }
            candidates += listed.filter { $0.key.fingerprint == row.fingerprint }
        }
        guard let plan = await plannedBindings(for: candidates, accountId: accountId,
                                               sendingAddresses: sendingAddresses),
              !plan.bindings.isEmpty else { return }
        let changed = (try? await database.write { db -> Bool in
            var changed = false
            for binding in plan.bindings {
                for address in binding.addresses {
                    try PGPIdentityTable.bindIfFree(db, accountId: accountId, address: address,
                                                    key: binding.key, replacing: plan.replaceable)
                    changed = changed || db.changesCount > 0
                }
            }
            return changed
        }) ?? false
        if changed { keysRevision &+= 1 }
    }

    /// The key each sending address of `accountId` uses.
    func identities(accountId: String) async throws -> [String: PGPKeyReference] {
        guard enabled else { return [:] }
        return try await database.read { try PGPIdentityTable.identities($0, accountId: accountId) }
    }

    // MARK: - Key generation (scope C)

    /// Makes a new key for `address` under `passphrase` and stores nothing:
    /// the caller has the user save the backup, then calls `keep`. The key
    /// must read back as the key made, through the same path as an import
    /// (`readSecretKeys`); a failure of the
    /// library, or a key that does not read back (rPGP's 0x00 seed defect,
    /// about one Ed25519 key in 256), makes a new one, twice at most.
    func generateKey(accountId: String, name: String, address: String, profile: PGPKeyProfile = .modern,
                     passphrase: Data) async throws -> PGPGeneratedKey {
        guard enabled else { throw PGPOutboundError.unavailable }
        let request = PGPKeyGenerationRequest(userID: PGPKeyGeneration.userID(name: name, address: address),
                                              profile: profile)
        let engine = engine(accountId: accountId)
        for attempt in 1...Self.generationAttempts {
            try Task.checkCancellation()
            let last = attempt == Self.generationAttempts
            let key: PGPGeneratedKey
            do {
                key = try await engine.generateKey(request, passphrase: passphrase)
            } catch PGPOutboundError.internalFailure where !last {
                continue
            } catch PGPOutboundError.malformed where !last {
                continue
            }
            let readBack = try? await engine.readSecretKeys(key.secretKey)
            if readBack?.map(\.key) == [key.summary.key] { return key }
            if last { break }
        }
        throw PGPOutboundError.malformed
    }

    nonisolated static let generationAttempts = 3

    /// Stores a key `generateKey` made, as the account's key for `address`,
    /// only once `backup` is complete. Cancelling the backup is not calling
    /// this: nothing of the key is stored.
    func keep(_ key: PGPGeneratedKey, backup: PGPKeyBackup, accountId: String, address: String) async throws {
        guard enabled else { throw PGPOutboundError.unavailable }
        // The files must still hold the backup now (not deleted, replaced
        // or overwritten since they were saved).
        var checked = backup
        checked.recheck(of: key)
        guard checked.isComplete else { throw PGPKeyGenerationError.backupMissing }
        let store = DatabasePGPKeyStore(accountId: accountId, database: database,
                                        secrets: secrets, passphrases: passphrases)
        defer { keysChanged(accountId: accountId) }
        try await store.addGeneratedKey(key, address: address)
    }

    /// Results read with the old keys no longer stand.
    private func keysChanged(accountId: String) {
        keysRevision &+= 1
        forgetSigningPassphrases(accountId: accountId)
        forgetReadings { $0.accountId == accountId }
    }

    // MARK: - Signing in compose (scope C, plan item 6)

    /// The key `address` of `accountId` signs with: the identity's key
    /// (`pgpIdentity`), only when its secret half is stored. Nil with the
    /// switch off, without one, or when the keys cannot be read.
    func signingKey(accountId: String, address: String) async -> PGPKeyReference? {
        guard enabled else { return nil }
        let normalized = PGPIdentityTable.normalized(address)
        return try? await database.read { db -> PGPKeyReference? in
            guard let key = try PGPIdentityTable.identities(db, accountId: accountId)[normalized],
                  try PGPKeyRecord.filter(Column("accountId") == accountId
                                              && Column("fingerprint") == key.fingerprint
                                              && Column("hasSecretKey") == true).fetchCount(db) > 0
            else { return nil }
            return key
        }
    }

    /// Whether signing with `key` can go ahead without asking the
    /// passphrase (one typed less than five minutes ago).
    func hasSigningPassphrase(accountId: String, key: PGPKeyReference) -> Bool {
        enabled && signingPassphrases.has(PGPSecretKeyOwner(accountId: accountId, key: key))
    }

    /// The message signed by the key of `address` (RFC 3156
    /// `multipart/signed`): the content's entity signed exactly as it is
    /// sent, the hash the engine used as `micalg`. `passphrase` nil: the
    /// one remembered for signing; none throws `.passphraseRequired`.
    /// A passphrase that worked is remembered for five minutes; a wrong one
    /// is forgotten. Throws with no bytes on any failure: the caller sends
    /// nothing.
    func signedMessage(_ envelope: MIMEBuilder.Envelope, _ content: MIMEBuilder.Content,
                       accountId: String, address: String, passphrase: Data?) async throws -> Data {
        guard enabled else { throw PGPOutboundError.unavailable }
        // Sent over SMTP (DEC-104), the Bcc header would reach every
        // recipient: refused, like for an encrypted message.
        guard envelope.bcc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PGPMIMEBuilder.BuildError.bccNotAllowed
        }
        guard let key = await signingKey(accountId: accountId, address: address) else {
            throw PGPOutboundError.noSecretKey
        }
        let entity = try PGPMIMEBuilder.entity(content)
        // Over Gmail's limit (analysis 5.3): no key is unlocked.
        try PGPMessageSize.checkEntity(bytes: entity.bytes.count, encrypting: false)
        let signed: Data = try await withSigningPassphrase(accountId: accountId, key: key,
                                                           passphrase: passphrase) { engine in
            let signature = try await engine.signDetached(entity.bytes, signer: key)
            guard let micalg = PGPMIMEBuilder.Micalg(rawValue: signature.hash.micalg) else {
                throw PGPOutboundError.malformed
            }
            return try PGPMIMEBuilder.signed(envelope, entity: entity, signature: signature.armored,
                                             micalg: micalg)
        }
        try PGPMessageSize.checkFinal(signed, encrypted: false)
        return signed
    }

    /// Runs `body` with an engine whose store holds the signing passphrase
    /// of `key` (the one given, or the one remembered) for this call only.
    /// None throws `.passphraseRequired` before `body` runs. A passphrase
    /// `body` succeeded with is remembered for five minutes; one the engine
    /// refused is forgotten.
    private func withSigningPassphrase<T>(accountId: String, key: PGPKeyReference, passphrase: Data?,
                                          _ body: (any OpenPGPEngine) async throws -> T) async throws -> T {
        let owner = PGPSecretKeyOwner(accountId: accountId, key: key)
        guard let passphrase = passphrase ?? signingPassphrases.take(owner), !passphrase.isEmpty else {
            throw PGPOutboundError.passphraseRequired
        }
        // The engine reads the passphrase from its store: one that holds
        // this passphrase only, for this call only.
        let single = PGPPassphrases()
        single.set(passphrase, accountId: accountId)
        defer { single.forgetAll() }
        let engine = makeEngine(DatabasePGPKeyStore(accountId: accountId, database: database,
                                                    secrets: secrets, passphrases: single))
        let epoch = signingEpoch
        let result: T
        do {
            result = try await body(engine)
        } catch {
            if PGPComposeSigning.asksForPassphrase(error) { signingPassphrases.forget(owner) }
            throw error
        }
        if epoch == signingEpoch {
            signingPassphrases.set(passphrase, for: owner)
        }
        return result
    }

    // MARK: - Encryption in compose (scope C, plan item 7)

    /// An engine whose store holds no passphrase: planning and encrypting
    /// read certificates only, never a secret key.
    private func publicEngine(accountId: String) -> any OpenPGPEngine {
        makeEngine(publicStore(accountId: accountId))
    }

    private func publicStore(accountId: String) -> DatabasePGPKeyStore {
        DatabasePGPKeyStore(accountId: accountId, database: database,
                            secrets: secrets, passphrases: PGPPassphrases())
    }

    /// Who of `recipients` (and the sender, `address` of `accountId`) can
    /// read the message if it is encrypted now: per recipient, the one valid
    /// stored key naming the address (confirmed at import, DEC-064), checked
    /// by the library with a dry run (`planEncryption` to that key alone).
    /// Reads certificates only: no secret key, no passphrase. Nil with the
    /// switch off, or when cancelled.
    func encryptionReadiness(accountId: String, address: String,
                             recipients: [String]) async -> PGPEncryptionReadiness? {
        guard enabled else { return nil }
        guard let own = await signingKey(accountId: accountId, address: address) else {
            return PGPEncryptionReadiness(sender: .noKey, recipients: recipients.map {
                PGPRecipientReadiness(address: $0, state: .unchecked)
            })
        }
        let engine = publicEngine(accountId: accountId)
        func planned(_ keys: [PGPKeyReference]) async -> PGPRecipientState? {
            do {
                _ = try await engine.planEncryption(PGPEncryptionRequest(sender: own, recipients: keys))
                return PGPRecipientState.ready(keys.first ?? own)
            } catch {
                return PGPRecipientState.from(planError: error)
            }
        }
        guard let sender = await planned([]) else { return nil }
        let stored: [PGPKeySummary]
        do {
            let certificates = try await DatabasePGPKeyStore(accountId: accountId, database: database,
                                                             secrets: secrets, passphrases: PGPPassphrases())
                .certificates()
            stored = certificates.isEmpty ? [] : try await engine.inspectKeys(certificates)
        } catch is CancellationError {
            return nil
        } catch {
            return PGPEncryptionReadiness(sender: sender, recipients: recipients.map {
                PGPRecipientReadiness(address: $0, state: .unchecked)
            })
        }
        let ownAddress = PGPIdentityTable.normalized(address)
        var out: [PGPRecipientReadiness] = []
        for address in recipients {
            if Task.isCancelled { return nil }
            // The sender's own address uses the identity's key, whatever
            // other own keys name it.
            var state: PGPRecipientState = address == ownAddress ? .ready(own)
                : PGPComposeEncryption.candidate(for: address, in: stored)
            if sender.isReady, let key = state.key {
                guard let checked = await planned([key]) else { return nil }
                state = checked
            } else if !sender.isReady, state.isReady {
                // Not checkable while the sender's own key is not usable.
                state = .unchecked
            }
            out.append(PGPRecipientReadiness(address: address, state: state))
        }
        return PGPEncryptionReadiness(sender: sender, recipients: out)
    }

    /// The message encrypted (RFC 3156 `multipart/encrypted`) to every To
    /// and Cc recipient of `envelope` and to the sender (`address`), and
    /// with `sign` also signed inside the encryption by the sender's key.
    /// The recipients come from the envelope's own headers and are checked
    /// again here, whatever the window showed: one without a usable key,
    /// or any Bcc, throws before anything is encrypted. `passphrase` (for
    /// `sign` only) nil: the one remembered for signing. Throws with no
    /// bytes on any failure: the caller sends nothing, and never the
    /// message in cleartext.
    func encryptedMessage(_ envelope: MIMEBuilder.Envelope, _ content: MIMEBuilder.Content,
                          accountId: String, address: String, sign: Bool,
                          passphrase: Data?) async throws -> Data {
        guard enabled else { throw PGPOutboundError.unavailable }
        guard envelope.bcc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PGPMIMEBuilder.BuildError.bccNotAllowed
        }
        // The headers as the message will carry them (`MIMEBuilder.clean`),
        // so the plan covers exactly who it is addressed to.
        let recipients = PGPComposeEncryption.recipientAddresses(to: MIMEBuilder.clean(envelope.to),
                                                                 cc: MIMEBuilder.clean(envelope.cc))
        guard !recipients.isEmpty else { throw PGPComposeEncryptionError.noRecipients }
        guard let readiness = await encryptionReadiness(accountId: accountId, address: address,
                                                        recipients: recipients) else {
            throw CancellationError()
        }
        guard let sender = readiness.sender.key else {
            throw PGPComposeEncryptionError.senderNotReady(readiness.sender)
        }
        guard readiness.isReady else {
            throw PGPComposeEncryptionError.recipientsNotReady(readiness.notReady)
        }
        let request = PGPEncryptionRequest(sender: sender, recipients: readiness.recipientKeys)
        let entity = try PGPMIMEBuilder.entity(content)
        // Armor grows it again (analysis 5.3): one that cannot fit Gmail's
        // limit is not encrypted at all.
        try PGPMessageSize.checkEntity(bytes: entity.bytes.count, encrypting: true)
        let encrypted: PGPEncryptedMessage
        if sign {
            encrypted = try await withSigningPassphrase(accountId: accountId, key: sender,
                                                        passphrase: passphrase) { engine in
                try await engine.signEncrypt(entity.bytes, request)
            }
        } else {
            encrypted = try await publicEngine(accountId: accountId).encrypt(entity.bytes, request)
        }
        // Exactly the recipients asked for, and always the sender.
        guard Set(encrypted.plan.recipients.map(\.key)) == Set(request.recipients + [sender]) else {
            throw PGPComposeEncryptionError.planMismatch
        }
        let raw = try PGPMIMEBuilder.encrypted(envelope, ciphertext: encrypted.armored)
        // The message as Gmail gets it: over the limit, nothing goes (never
        // in cleartext, never with the files on Drive).
        try PGPMessageSize.checkFinal(raw, encrypted: true)
        return raw
    }

    /// `nil`: every account.
    private func forgetSigningPassphrases(accountId: String?) {
        signingEpoch &+= 1
        if let accountId {
            signingPassphrases.forget(accountId: accountId)
        } else {
            signingPassphrases.forgetAll()
        }
    }

    // MARK: - Accounts

    /// An account leaves: its passphrase and readings leave memory, and
    /// Settings forgets it was the account shown. Whatever the switch says.
    func forget(accountId: String) {
        if defaults.string(forKey: Self.settingsAccountKey) == accountId {
            defaults.removeObject(forKey: Self.settingsAccountKey)
        }
        passphrases.forget(accountId: accountId)
        forgetSigningPassphrases(accountId: accountId)
        wrongPassphrase.remove(accountId)
        forgetReadings { $0.accountId == accountId }
    }

    /// Message ids are `<account>:<gmailId>`.
    private func forgetReadings(where matches: (_ owner: (accountId: String, id: String)) -> Bool) {
        let gone = Set(readings.keys).union(plain).union(uncheckable).filter { id in
            let account = id.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
            return matches((account, id))
        }
        for id in gone { readings[id] = nil }
        plain.subtract(gone)
        uncheckable.subtract(gone)
        order.removeAll { gone.contains($0) }
        refreshListSeals()
        generation &+= 1
    }

    /// DEC-019, outside the database: the secret keys of a removed account,
    /// whatever the switch says (a build with it off still removes what a
    /// build with it on stored). Not isolated: called from the account
    /// removal's own task.
    nonisolated static func removeSecretKeys(accountId: String,
                                             secrets: any PGPSecretKeyStorage = KeychainPGPSecretKeys()) {
        try? secrets.deleteAll(accountId: accountId)
    }

    /// At launch, whatever the switch says: secret keys in the Keychain that
    /// the database no longer lists (a removal or delete cut short) are
    /// deleted. A database that cannot be read sweeps nothing, and neither
    /// does a fictional one (demo, UI test): it lists none of the real keys.
    nonisolated static func sweepSecretKeys(
        database: any DatabaseWriter,
        secrets: any PGPSecretKeyStorage = KeychainPGPSecretKeys(),
        environment: [String: String] = ProcessInfo.processInfo.environment) async {
        guard !AppDatabase.isFixtureMailbox(environment: environment) else { return }
        _ = try? await PGPSecretKeyLock.shared.run {
            let keep = try await database.read { try PGPKeyTable.secretKeyOwners($0) }
            try secrets.deleteAll(except: keep)
        }
    }
}

/// Notification observers, removed when their owner goes.
private final class ObserverTokens {
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    func add(_ center: NotificationCenter, _ token: NSObjectProtocol) {
        tokens.append((center, token))
    }

    deinit {
        for (center, token) in tokens { center.removeObserver(token) }
    }
}
