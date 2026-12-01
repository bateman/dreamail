#if canImport(DreaMailRPGP)
import Foundation

/// Run-time test keys that the linked library reads back.
///
/// rPGP 0.21.1 refuses about one Ed25519 key in 256 when it reads it back:
/// those whose secret seed starts with 0x00 (an import says `.malformed`).
/// Until the library is fixed (`docs/piano-sviluppo.md`, "Da verificare"),
/// a test that made such a key would fail by chance. So every key a test
/// makes at run time, with GnuPG or with the library, comes from `make`:
/// the secret key is read back as an import reads it, and only that
/// refusal (or a refusal of the generation the app itself retries on,
/// `PGPCenter.generateKey`) makes a new key. Every other failure fails the
/// test at once. At 1 in 256 per key, `attempts` refusals in a row do not
/// happen by chance: then the test fails, saying so.
enum RPGPAcceptedKeys {
    static let attempts = 8

    struct Refused: LocalizedError {
        let what: String
        var errorDescription: String? {
            "\(what): the library refused \(RPGPAcceptedKeys.attempts) new keys in a row as malformed. "
                + "rPGP 0.21.1's 0x00-seed defect refuses about 1 key in 256, so this is something else."
        }
    }

    /// Makes a key with `make` until the library reads its secret key back.
    /// `make` returns the key and its secret key as the library would read
    /// it; `discard` removes a refused key from wherever `make` put it.
    static func make<Key>(_ what: String,
                          _ make: () async throws -> (key: Key, secretKey: Data),
                          discard: (Key) async throws -> Void = { _ in }) async throws -> Key {
        let reader = RPGPEngine(bindings: LinkedRPGPBindings(), store: NoKeys())
        for _ in 1...attempts {
            let made: (key: Key, secretKey: Data)
            do {
                made = try await make()
            } catch PGPOutboundError.malformed {
                continue
            } catch PGPOutboundError.internalFailure {
                continue
            }
            do {
                _ = try await reader.readSecretKeys(made.secretKey)
                return made.key
            } catch PGPEngineError.malformed {
                try await discard(made.key)
            }
        }
        throw Refused(what: what)
    }

    /// Reading secret keys back stores nothing: this store is never used.
    private struct NoKeys: PGPKeyStore {
        func certificates() async throws -> Data { Data() }
        func certificate(_ key: PGPKeyReference) async throws -> Data? { nil }
        func secretKeys() async throws -> Data { Data() }
        func secretKey(_ key: PGPKeyReference) async throws -> Data? { nil }
        func passphrase() async throws -> Data { Data() }
        func addCertificates(_ keys: [PGPArmoredKey]) async throws {}
        func addSecretKeys(_ keys: [PGPArmoredKey]) async throws {}
        func remove(_ key: PGPKeyReference) async throws {}
    }
}
#endif
