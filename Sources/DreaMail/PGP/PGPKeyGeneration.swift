import Foundation
import GRDB

// Key generation (scope C, DEC-097, plan item 3): the identity table, the
// rules a new key's user ID and passphrase follow, and the backup the user
// must save before the key is kept.

/// The key an account signs with for one sending address (v73): one
/// address, one key. Cascades with the account and with the key's row
/// (DEC-019).
struct PGPIdentityRecord: Codable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "pgpIdentity"
    var accountId: String
    /// Lowercased (`PGPIdentityTable.normalized`).
    var address: String
    /// The key's primary fingerprint (`PGPKeyReference`).
    var fingerprint: String
}

enum PGPIdentityTable {
    static func createTable(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE pgpIdentity (
                accountId TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
                address TEXT NOT NULL,
                fingerprint TEXT NOT NULL,
                PRIMARY KEY (accountId, address),
                FOREIGN KEY (accountId, fingerprint)
                    REFERENCES pgpKey(accountId, fingerprint) ON DELETE CASCADE
            );
            CREATE INDEX pgpIdentity_on_accountId_fingerprint ON pgpIdentity(accountId, fingerprint);
            """)
    }

    /// Trimmed and lowercased, with the domain in its ASCII (IDNA,
    /// Punycode) form, so one address has one spelling.
    static func normalized(_ address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let at = trimmed.lastIndex(of: "@") else { return trimmed }
        let domain = String(trimmed[trimmed.index(after: at)...])
        guard !domain.allSatisfy(\.isASCII) else { return trimmed }
        var components = URLComponents()
        components.host = domain
        guard let ascii = components.encodedHost, ascii.allSatisfy(\.isASCII), !ascii.contains("%") else {
            return trimmed
        }
        return String(trimmed[..<at]) + "@" + ascii.lowercased()
    }

    /// Address → key, for one account.
    static func identities(_ db: Database, accountId: String) throws -> [String: PGPKeyReference] {
        let rows = try PGPIdentityRecord.filter(Column("accountId") == accountId).fetchAll(db)
        return Dictionary(rows.map { ($0.address, PGPKeyReference(fingerprint: $0.fingerprint)) },
                          uniquingKeysWith: { first, _ in first })
    }

    /// Makes `key` the account's key for `address`, replacing any other.
    static func set(_ db: Database, accountId: String, address: String, key: PGPKeyReference) throws {
        try db.execute(sql: """
            INSERT INTO pgpIdentity (accountId, address, fingerprint) VALUES (?, ?, ?)
            ON CONFLICT(accountId, address) DO UPDATE SET fingerprint = excluded.fingerprint
            """, arguments: [accountId, normalized(address), key.fingerprint])
    }

    /// Makes `key` the account's key for `address` only when the address
    /// has none, or its key is one of `replacing` (a key that can no longer
    /// sign), and only when `key`'s secret half is listed. A usable binding
    /// is never replaced.
    static func bindIfFree(_ db: Database, accountId: String, address: String, key: PGPKeyReference,
                           replacing: [String] = []) throws {
        let onConflict = replacing.isEmpty
            ? "DO NOTHING"
            : "DO UPDATE SET fingerprint = excluded.fingerprint WHERE pgpIdentity.fingerprint IN ("
                + Array(repeating: "?", count: replacing.count).joined(separator: ", ") + ")"
        try db.execute(sql: """
            INSERT INTO pgpIdentity (accountId, address, fingerprint)
            SELECT ?, ?, ? WHERE EXISTS (SELECT 1 FROM pgpKey
                                         WHERE accountId = ? AND fingerprint = ? AND hasSecretKey = 1)
            ON CONFLICT(accountId, address) \(onConflict)
            """, arguments: StatementArguments(
                [accountId, normalized(address), key.fingerprint, accountId, key.fingerprint] + replacing))
    }

    /// The account's sending addresses, normalized, in order; the account's
    /// own address when none are known yet.
    static func sendingAddresses(_ identities: [SendIdentity], accountId: String) -> [String] {
        var seen: Set<String> = []
        let list = identities.filter { $0.accountId == accountId }
            .map { normalized($0.email) }.filter { seen.insert($0).inserted }
        return list.isEmpty ? [normalized(accountId)] : list
    }

    /// Whether `key` can sign outgoing mail: valid, with a subkey the
    /// library signs with under its outbound policy.
    static func canSign(_ key: PGPKeySummary) -> Bool {
        key.validity == .valid && key.canSignOutbound
    }

    /// The addresses of `sending` that an imported secret key that can sign
    /// names in its user IDs: those it can become the key for.
    static func bindableAddresses(_ key: PGPKeySummary, sending: [String]) -> [String] {
        guard canSign(key) else { return [] }
        let own = Set(PGPSecurityRules.signerAddresses(key).map(normalized))
        return sending.map(normalized).filter(own.contains)
    }

    /// Also cascades with the account row and the key row; deleted by name
    /// so a removal does not depend on the foreign keys alone.
    static func forget(_ db: Database, accountId: String) throws {
        _ = try PGPIdentityRecord.filter(Column("accountId") == accountId).deleteAll(db)
    }

    static func forget(_ db: Database, accountId: String, key: PGPKeyReference) throws {
        _ = try PGPIdentityRecord.filter(Column("accountId") == accountId
                                             && Column("fingerprint") == key.fingerprint).deleteAll(db)
    }

    static func purgeOrphans(_ db: Database) throws {
        try db.execute(sql: """
            DELETE FROM pgpIdentity
            WHERE accountId NOT IN (SELECT id FROM account)
               OR NOT EXISTS (SELECT 1 FROM pgpKey k
                              WHERE k.accountId = pgpIdentity.accountId
                                AND k.fingerprint = pgpIdentity.fingerprint)
            """)
    }
}

enum PGPKeyGeneration {
    /// Shorter passphrases are refused before the library is called.
    static let minimumPassphraseLength = 8

    enum PassphraseProblem: Equatable {
        case tooShort, mismatch
    }

    /// Why the typed passphrase cannot be used, or nil.
    static func problem(passphrase: String, confirmation: String) -> PassphraseProblem? {
        if passphrase.count < minimumPassphraseLength { return .tooShort }
        if passphrase != confirmation { return .mismatch }
        return nil
    }

    /// `Name <address>`, or `<address>` without a name. Angle brackets and
    /// control characters (line breaks included) are dropped from the name:
    /// the library refuses a user ID that holds them.
    static func userID(name: String, address: String) -> String {
        let cleanName = String(name.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && $0 != "<" && $0 != ">"
        }).trimmingCharacters(in: .whitespaces)
        let cleanAddress = PGPIdentityTable.normalized(address)
        return cleanName.isEmpty ? "<\(cleanAddress)>" : "\(cleanName) <\(cleanAddress)>"
    }

    /// File names the save panels suggest.
    static func backupFileName(address: String, _ part: PGPKeyBackup.Part) -> String {
        switch part {
        case .secretKey: return "\(safeFileName(address)) OpenPGP secret key.asc"
        case .revocation: return "\(safeFileName(address)) OpenPGP revocation certificate.asc"
        }
    }

    /// "Export public key…": the address of the row (a sending address
    /// that uses the key, else its first user ID's), or the fingerprint
    /// when none leaves a letter or digit once cleaned. A correspondent's
    /// key states its own user IDs, hence the cleaning (`safeFileName`).
    static func publicKeyFileName(_ key: PGPKeySummary, identities: [String: PGPKeyReference]) -> String {
        let addresses = identities.filter { $0.value == key.key }.keys.sorted()
            + key.userIDs.map { MessageParser.emailAddress($0) }
        let name = addresses.lazy.map(safeFileName).first { $0.contains { $0.isLetter || $0.isNumber } }
            ?? safeFileName(key.key.fingerprint)
        return "\(name) OpenPGP public key.asc"
    }

    /// ASCII letters, digits and `@.-_` only (anything else becomes `_`),
    /// at most 100 bytes, no leading dot (the file would be hidden).
    private static func safeFileName(_ address: String) -> String {
        let kept = PGPIdentityTable.normalized(address).unicodeScalars.prefix(100).map { scalar -> Character in
            let c = Character(scalar)
            return scalar.isASCII && (c.isLetter || c.isNumber || "@.-_".contains(c)) ? c : "_"
        }
        return String(kept.drop { $0 == "." })
    }
}

/// What the user has saved of a key just made. The key is kept only once
/// both parts are saved: the library cannot export the secret key later,
/// and the revocation certificate exists only now (it never goes to the
/// Keychain, so whoever takes the Mac cannot revoke the key).
struct PGPKeyBackup: Equatable {
    enum Part: Hashable {
        case secretKey, revocation
    }

    /// A file written, by path and by identity (device and inode), so two
    /// names for one file (a case-insensitive volume, a hard link) are
    /// told apart from two files.
    private struct Saved: Equatable {
        let url: URL
        let device: dev_t
        let inode: ino_t
    }

    private var saved: [Part: Saved] = [:]

    var secretKeySaved: Bool { saved[.secretKey] != nil }
    var revocationSaved: Bool { saved[.revocation] != nil }

    var isComplete: Bool { secretKeySaved && revocationSaved }

    /// The bytes written for `part`. The revocation certificate is
    /// neutralized as GnuPG does it: a colon before the armor's BEGIN line,
    /// so importing the file as it is revokes nothing (GnuPG does not see
    /// the armor; DreaMail refuses it, `RPGPEngine.refuseNeutralized`), and
    /// a text that says how to use it.
    static func contents(_ part: Part, of key: PGPGeneratedKey) -> Data {
        switch part {
        case .secretKey:
            return key.secretKey
        case .revocation:
            var text = """
                This is the revocation certificate of the OpenPGP key
                \(key.summary.key.fingerprint).

                Importing it revokes the key, for good. Use it only if the key is lost
                or someone else may have it. Keep it apart from the secret key.

                To avoid an accidental use of this file, a colon has been inserted
                before the 5 dashes below. Remove this colon with a text editor
                before importing and publishing this revocation certificate.


                """
            for line in String(decoding: key.revocation, as: UTF8.self)
                .split(separator: "\n", omittingEmptySubsequences: false) {
                let mark = line.hasPrefix("-----BEGIN ") ? ":" : ""
                text += mark + String(line) + "\n"
            }
            if text.hasSuffix("\n\n") { text.removeLast() }
            return Data(text.utf8)
        }
    }

    /// Writes `part` of `key` to `url`, the file the user picked: created
    /// readable by the user only (an existing file is set to that mode),
    /// never through a symbolic link, flushed to disk, then read back; the
    /// part counts as saved only if the file holds exactly what was
    /// written. The file the other part went to is refused, whatever name
    /// it is given (one would overwrite the other).
    mutating func save(_ part: Part, of key: PGPGeneratedKey, to url: URL) throws {
        let data = Self.contents(part, of: key)
        let path = url.path
        var existing = stat()
        if lstat(path, &existing) == 0,
           saved.contains(where: { $0.key != part && $0.value.device == existing.st_dev
                                       && $0.value.inode == existing.st_ino }) {
            throw CocoaError(.fileWriteFileExists)
        }
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        var written = stat()
        do {
            defer { close(fd) }
            guard fchmod(fd, 0o600) == 0, fstat(fd, &written) == 0 else { throw CocoaError(.fileWriteUnknown) }
            try data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let n = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw CocoaError(.fileWriteUnknown) }
                    offset += n
                }
            }
            guard fsync(fd) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
        guard try Data(contentsOf: url) == data else { throw CocoaError(.fileWriteUnknown) }
        saved[part] = Saved(url: url, device: written.st_dev, inode: written.st_ino)
    }

    /// Forgets each part whose file no longer holds what was written (gone,
    /// replaced, overwritten by the other part): it must be saved again.
    mutating func recheck(of key: PGPGeneratedKey) {
        for (part, file) in saved where (try? Data(contentsOf: file.url)) != Self.contents(part, of: key) {
            saved[part] = nil
        }
    }
}

/// Why a generated key was not kept.
enum PGPKeyGenerationError: Error, Equatable {
    /// The backup is not complete: nothing is stored.
    case backupMissing
}
