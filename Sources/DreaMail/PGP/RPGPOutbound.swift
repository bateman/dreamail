import Foundation
#if canImport(DreaMailRPGP)
import DreaMailRPGP
#endif

/// The outbound half of `RPGPEngine` (scope C, DEC-097), over the library's
/// outbound policy v1 (`docs/OUTBOUND.md` in dreamail-openpgp).
///
/// Keys come from the store at each call, only those the call needs: the
/// signer's secret key and certificate, the certificates of the sender and
/// the recipients named. The passphrase comes from the store too, and goes
/// to the library in its own argument, never inside the JSON options.
///
/// The calls run one at a time on a serial queue of their own, off the main
/// thread and the cooperative pool: unlocking a key costs Argon2id with
/// 64 MiB, so several at once would only add memory.
extension RPGPEngine {
    /// The library's limit for `encrypt` and `signEncrypt` (`max_payload`).
    static let maxEncryptPayloadBytes = 32 * 1024 * 1024

    static let outboundQueue = DispatchQueue(label: "io.github.bateman.DreaMail.rpgp.outbound",
                                             qos: .userInitiated)

    func capabilities() async throws -> PGPCapabilities {
        let reply = try await call(on: Self.outboundQueue) { $0.capabilities() }
        guard let capabilities = try RPGPOutboundReply.decode(reply.json).capabilities else {
            throw PGPOutboundError.malformed
        }
        return capabilities.value
    }

    func generateKey(_ request: PGPKeyGenerationRequest, passphrase: Data) async throws -> PGPGeneratedKey {
        let options = try RPGPOutboundOptions.encode(RPGPOutboundOptions.Generation(request))
        let now = unixNow
        let material = try await call(on: Self.outboundQueue) { $0.generateKey(options, passphrase, now) }
        let reply = try RPGPOutboundReply.decode(material.json)
        guard let key = reply.key, reply.profile == request.profile.rawValue,
              !material.publicKey.isEmpty, !material.secretKey.isEmpty, !material.revocation.isEmpty
        else { throw PGPOutboundError.malformed }
        return PGPGeneratedKey(summary: key.summary, profile: request.profile, publicKey: material.publicKey,
                               secretKey: material.secretKey, revocation: material.revocation)
    }

    func signDetached(_ data: Data, signer: PGPKeyReference) async throws -> PGPDetachedSignature {
        guard data.count <= Self.maxInputBytes else { throw PGPOutboundError.tooLarge }
        let (secret, passphrase) = try await unlockable(signer)
        let certificate = try await stored { try await store.certificate(signer) } ?? Data()
        let now = unixNow
        let reply = try await call(on: Self.outboundQueue) {
            $0.signDetached(data, certificate, secret, passphrase, RPGPOutboundOptions.signing, now)
        }
        let decoded = try RPGPOutboundReply.decode(reply.json)
        guard let hash = decoded.hash.flatMap(PGPDetachedSignature.Hash.init(rawValue:)),
              RPGPOutboundReply.isArmor(reply.data, "SIGNATURE") else {
            throw PGPOutboundError.malformed
        }
        return PGPDetachedSignature(armored: reply.data, hash: hash)
    }

    func planEncryption(_ request: PGPEncryptionRequest) async throws -> PGPEncryptionPlan {
        let (certs, options) = try await encryptionInputs(request)
        let now = unixNow
        let reply = try await call(on: Self.outboundQueue) { $0.planEncryption(certs, options, now) }
        return try RPGPOutboundReply.decode(reply.json).checkedPlan(for: request)
    }

    func encrypt(_ data: Data, _ request: PGPEncryptionRequest) async throws -> PGPEncryptedMessage {
        guard data.count <= Self.maxEncryptPayloadBytes else { throw PGPOutboundError.tooLarge }
        let (certs, options) = try await encryptionInputs(request)
        let now = unixNow
        let reply = try await call(on: Self.outboundQueue) { $0.encrypt(data, certs, options, now) }
        return try RPGPOutboundReply.message(reply, for: request, signed: false)
    }

    func signEncrypt(_ data: Data, _ request: PGPEncryptionRequest) async throws -> PGPEncryptedMessage {
        guard data.count <= Self.maxEncryptPayloadBytes else { throw PGPOutboundError.tooLarge }
        let (secret, passphrase) = try await unlockable(request.sender)
        let (certs, options) = try await encryptionInputs(request)
        let now = unixNow
        let reply = try await call(on: Self.outboundQueue) {
            $0.signEncrypt(data, certs, options, secret, passphrase, RPGPOutboundOptions.signing, now)
        }
        return try RPGPOutboundReply.message(reply, for: request, signed: true)
    }

    /// The signer's secret key and the passphrase; no library call without
    /// a stored secret key.
    private func unlockable(_ signer: PGPKeyReference) async throws -> (Data, Data) {
        guard let secret = try await stored({ try await store.secretKey(signer) }) else {
            throw PGPOutboundError.noSecretKey
        }
        let passphrase = try await stored { try await store.passphrase() }
        return (secret, passphrase)
    }

    /// The stored certificates of the sender and the recipients, each once
    /// (the library refuses a key given twice), and the options. A key with
    /// no certificate is left out: the library then refuses the request
    /// (`recipientKeyNotAccepted`).
    private func encryptionInputs(_ request: PGPEncryptionRequest) async throws -> (Data, Data) {
        var seen: Set<PGPKeyReference> = []
        var certs = Data()
        for key in [request.sender] + request.recipients {
            guard seen.insert(key).inserted else { continue }
            if let cert = try await stored({ try await store.certificate(key) }) {
                certs.append(cert)
            }
        }
        let options = try RPGPOutboundOptions.encode(RPGPOutboundOptions.Encryption(request))
        return (certs, options)
    }

    /// A store read: its failure reads as `.keysUnavailable`, so the caller
    /// never mistakes it for the library's verdict on a key.
    private func stored<T>(_ read: () async throws -> T) async throws -> T {
        do {
            return try await read()
        } catch let error as PGPOutboundError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PGPOutboundError.keysUnavailable
        }
    }
}

/// What `dm_pgp_generate_key` returns: four buffers, copied out of the
/// library's before it frees (and zeroes) them. Described by byte counts
/// only, as `PGPGeneratedKey`.
struct RPGPKeyMaterial: Sendable, Equatable {
    let json: Data
    let publicKey: Data
    let secretKey: Data
    let revocation: Data
}

extension RPGPKeyMaterial: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String {
        "RPGPKeyMaterial(json \(json.count) bytes, public \(publicKey.count) bytes, "
            + "secret \(secretKey.count) bytes, revocation \(revocation.count) bytes)"
    }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["description": description], displayStyle: .struct) }
}

/// The JSON options of the outbound calls (schema version 1). Never a
/// passphrase or key material.
enum RPGPOutboundOptions {
    /// The newest usable signing subkey of the signer.
    static let signing = Data("{}".utf8)

    struct Generation: Encodable {
        let schemaVersion = 1
        let userID: String
        let profile: PGPKeyProfile
        let expiresInSeconds: Int?

        init(_ request: PGPKeyGenerationRequest) {
            userID = request.userID
            profile = request.profile
            expiresInSeconds = request.expiresInSeconds
        }

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version"
            case userID = "user_id"
            case profile
            case expiresInSeconds = "expires_in_secs"
        }
    }

    struct Encryption: Encodable {
        let schemaVersion = 1
        let recipientFingerprints: [String]
        let senderFingerprint: String

        /// Each recipient once and without the sender, whom the library
        /// always adds: its recipient limit then counts each key once. A
        /// message only to the sender names the sender, as the library
        /// needs one recipient.
        init(_ request: PGPEncryptionRequest) {
            var seen: Set<PGPKeyReference> = [request.sender]
            let others = request.recipients.filter { seen.insert($0).inserted }
            recipientFingerprints = (others.isEmpty ? [request.sender] : others).map(\.fingerprint)
            senderFingerprint = request.sender.fingerprint
        }

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version"
            case recipientFingerprints = "recipient_fingerprints"
            case senderFingerprint = "sender_fingerprint"
        }
    }

    static func encode<T: Encodable>(_ options: T) throws -> Data {
        do {
            return try JSONEncoder().encode(options)
        } catch {
            throw PGPOutboundError.invalidOptions
        }
    }
}

/// The library's JSON answer to an outbound call (`rust/src/outbound_ffi.rs`
/// in dreamail-openpgp). Fields this build does not read are ignored.
struct RPGPOutboundReply: Decodable {
    struct Capabilities: Decodable {
        struct Defaults: Decodable {
            let sign: Bool
            let encrypt: Bool
            let signWhenEncrypting: Bool
            let encryptToSelf: Bool
            let passphraseCacheSecs: Int

            enum CodingKeys: String, CodingKey {
                case sign, encrypt
                case signWhenEncrypting = "sign_when_encrypting"
                case encryptToSelf = "encrypt_to_self"
                case passphraseCacheSecs = "passphrase_cache_secs"
            }
        }

        let policyVersion: Int
        let profiles: [String]
        let operations: [String]
        let maxRecipients: Int
        let maxPayload: Int
        let maxSignedPayload: Int
        let defaultExpirySecs: Int
        let clientDefaults: Defaults

        enum CodingKeys: String, CodingKey {
            case profiles, operations
            case policyVersion = "policy_version"
            case maxRecipients = "max_recipients"
            case maxPayload = "max_payload"
            case maxSignedPayload = "max_signed_payload"
            case defaultExpirySecs = "default_expiry_secs"
            case clientDefaults = "client_defaults"
        }

        var value: PGPCapabilities {
            PGPCapabilities(
                policyVersion: policyVersion, profiles: profiles.compactMap(PGPKeyProfile.init(rawValue:)),
                operations: Set(operations), maxRecipients: maxRecipients, maxPayloadBytes: maxPayload,
                maxSignedPayloadBytes: maxSignedPayload, defaultExpirySeconds: defaultExpirySecs,
                defaults: .init(sign: clientDefaults.sign, encrypt: clientDefaults.encrypt,
                                signWhenEncrypting: clientDefaults.signWhenEncrypting,
                                encryptToSelf: clientDefaults.encryptToSelf,
                                passphraseCacheSeconds: clientDefaults.passphraseCacheSecs))
        }
    }

    struct Plan: Decodable {
        struct Recipient: Decodable {
            let fingerprint: String
            let encryptionKeyFingerprint: String

            enum CodingKeys: String, CodingKey {
                case fingerprint
                case encryptionKeyFingerprint = "encryption_key_fingerprint"
            }
        }

        let cipher: String
        let aead: String
        let seipdVersion: Int
        let recipients: [Recipient]

        enum CodingKeys: String, CodingKey {
            case cipher, aead, recipients
            case seipdVersion = "seipd_version"
        }
    }

    let ok: Bool
    let error: String?
    let capabilities: Capabilities?
    let plan: Plan?
    let key: RPGPReply.Key?
    let profile: String?
    let hash: String?

    /// Decodes a reply; one that says `ok: false` becomes its error.
    static func decode(_ json: Data) throws -> RPGPOutboundReply {
        guard let reply = try? JSONDecoder().decode(RPGPOutboundReply.self, from: json) else {
            throw PGPOutboundError.malformed
        }
        guard reply.ok else { throw failure(reply.error) }
        return reply
    }

    /// One case per library code; an unknown code is not trusted to mean
    /// anything milder than a failure.
    static func failure(_ code: String?) -> PGPOutboundError {
        switch code {
        case "invalid_options": return .invalidOptions
        case "policy_violation": return .policyViolation
        case "key_expired": return .keyExpired
        case "key_revoked": return .keyRevoked
        case "no_signing_key": return .noSigningKey
        case "no_encryption_key": return .noEncryptionKey
        case "bad_passphrase": return .badPassphrase
        case "passphrase_required": return .passphraseRequired
        case "recipient_key_not_accepted": return .recipientKeyNotAccepted
        case "no_common_algorithm": return .noCommonAlgorithm
        case "randomness_unavailable": return .randomnessUnavailable
        case "too_large": return .tooLarge
        case "malformed": return .malformed
        case "no_secret_key": return .noSecretKey
        default: return .internalFailure
        }
    }

    /// The plan, only if it is what was asked: SEIPD v2 with AES-GCM, and
    /// exactly the sender and the recipients requested, each once. Anything
    /// else (a recipient dropped or added, the sender missing) is refused.
    func checkedPlan(for request: PGPEncryptionRequest) throws -> PGPEncryptionPlan {
        guard let plan, plan.seipdVersion == 2, plan.aead == "gcm",
              let cipher = PGPEncryptionPlan.Cipher(rawValue: plan.cipher) else {
            throw PGPOutboundError.malformed
        }
        let recipients = plan.recipients.map {
            PGPEncryptionPlan.Recipient(key: PGPKeyReference(fingerprint: $0.fingerprint),
                                        encryptionKey: PGPKeyReference(fingerprint: $0.encryptionKeyFingerprint))
        }
        let keys = recipients.map(\.key)
        guard Set(keys) == Set([request.sender] + request.recipients), Set(keys).count == keys.count else {
            throw PGPOutboundError.malformed
        }
        return PGPEncryptionPlan(cipher: cipher, recipients: recipients)
    }

    /// An encrypted message: armor, the plan asked for, and with `signed`
    /// the library's statement of the signature's hash.
    static func message(_ reply: RPGPRawReply, for request: PGPEncryptionRequest,
                        signed: Bool) throws -> PGPEncryptedMessage {
        let decoded = try decode(reply.json)
        let plan = try decoded.checkedPlan(for: request)
        guard isArmor(reply.data, "MESSAGE"), !signed || decoded.hash == "sha256" else {
            throw PGPOutboundError.malformed
        }
        return PGPEncryptedMessage(armored: reply.data, plan: plan)
    }

    /// Output that does not start as the armor asked for is never handed
    /// on: whatever it holds, it is not what the call promises.
    static func isArmor(_ data: Data, _ kind: String) -> Bool {
        data.starts(with: Data("-----BEGIN PGP \(kind)-----".utf8))
    }
}

#if canImport(DreaMailRPGP)
/// The outbound C functions. Each input is borrowed for the one call; each
/// result is copied out and freed (and zeroed) before returning.
extension LinkedRPGPBindings {
    func capabilities() -> RPGPRawReply {
        Self.take(dm_pgp_capabilities())
    }

    func generateKey(_ options: Data, _ passphrase: Data, _ now: Int64) -> RPGPKeyMaterial {
        let result = Self.inputs([options, passphrase]) { dm_pgp_generate_key($0[0], $0[1], now) }
        defer { dm_pgp_free_key_material(result) }
        return RPGPKeyMaterial(json: Self.copy(result.json), publicKey: Self.copy(result.public_key),
                               secretKey: Self.copy(result.secret_key), revocation: Self.copy(result.revocation))
    }

    func signDetached(_ data: Data, _ certs: Data, _ secretKey: Data, _ passphrase: Data,
                      _ options: Data, _ now: Int64) -> RPGPRawReply {
        Self.take(Self.inputs([data, certs, secretKey, passphrase, options]) {
            dm_pgp_sign_detached($0[0], $0[1], $0[2], $0[3], $0[4], now)
        })
    }

    func planEncryption(_ certs: Data, _ options: Data, _ now: Int64) -> RPGPRawReply {
        Self.take(Self.inputs([certs, options]) { dm_pgp_plan_encryption($0[0], $0[1], now) })
    }

    func encrypt(_ data: Data, _ certs: Data, _ options: Data, _ now: Int64) -> RPGPRawReply {
        Self.take(Self.inputs([data, certs, options]) { dm_pgp_encrypt($0[0], $0[1], $0[2], now) })
    }

    func signEncrypt(_ data: Data, _ certs: Data, _ options: Data, _ secretKey: Data,
                     _ passphrase: Data, _ signingOptions: Data, _ now: Int64) -> RPGPRawReply {
        Self.take(Self.inputs([data, certs, options, secretKey, passphrase, signingOptions]) {
            dm_pgp_sign_encrypt($0[0], $0[1], $0[2], $0[3], $0[4], $0[5], now)
        })
    }

    /// Calls `body` with every input borrowed as a `DMInput`, each valid
    /// for the whole call (nested `withUnsafeBytes`, nothing copied).
    private static func inputs<R>(_ data: [Data], _ body: ([DMInput]) -> R) -> R {
        nested(data[...], [], body)
    }

    private static func nested<R>(_ rest: ArraySlice<Data>, _ borrowed: [DMInput],
                                  _ body: ([DMInput]) -> R) -> R {
        guard let first = rest.first else { return body(borrowed) }
        return first.withUnsafeBytes { buffer in
            nested(rest.dropFirst(), borrowed + [DMInput(ptr: ptr(buffer), len: buffer.count)], body)
        }
    }
}
#endif
