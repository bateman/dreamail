#if canImport(DreaMailRPGP)
import Foundation

/// GnuPG test keys that the linked library reads back.
///
/// GnuPG exports a legacy v4 EdDSA secret key without a passphrase as a
/// 256-bit MPI that keeps a leading 0x00 byte; rPGP 0.21.1 then fails the
/// checksum and the import says `.malformed`, about once in 256 keys
/// (dreamail-openpgp issue #16, rpgp/rpgp#901). Protected exports and the
/// library's own v6 keys are not affected. Until the library is fixed, a
/// test that imported such a key would fail by chance, so every GnuPG key a
/// test makes comes from `make`: only that refusal makes a new key; every
/// other failure fails the test at once, and so do `attempts` refusals in
/// a row (about 1 in 256³ by chance).
enum RPGPAcceptedKeys {
    static let attempts = 3

    struct Refused: LocalizedError {
        let what: String
        var errorDescription: String? {
            "\(what): the library refused \(RPGPAcceptedKeys.attempts) new keys in a row as malformed. "
                + "GnuPG's padded-MPI encoding (rpgp#901) is refused about 1 time in 256, so this is something else."
        }
    }

    /// Makes a key with `make` until the library reads its secret key back.
    /// `make` returns the key and its secret key as a test will import it;
    /// `discard` removes a refused key from wherever `make` put it.
    static func make<Key>(_ what: String,
                          _ make: () async throws -> (key: Key, secretKey: Data),
                          discard: (Key) async throws -> Void) async throws -> Key {
        let reader = RPGPEngine(bindings: LinkedRPGPBindings(), store: NoKeys())
        for _ in 1...attempts {
            let made = try await make()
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
