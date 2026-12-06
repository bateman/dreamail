import Foundation
import GRDB

// The Google Contacts cache (DEC-145), in the encrypted database. Two
// tables: `contactAccount` (one row per connected account, its grant and
// sync tokens, cascading from `account`) and `contact` (the saved and other
// contacts, cascading from `contactAccount`). A disconnect deletes the
// account's row and with it every contact; removing the account does the
// same through `account`. `secure_delete` and the WAL scrub overwrite what
// goes (DEC-019). Nothing here is read by the search index, Ask AI, MCP or
// notifications, and nothing logs (as DEC-113, DEC-121).

struct ContactAccountRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    static let databaseTableName = "contactAccount"
    var accountId: String
    /// The granted Contacts scopes, space-separated.
    var scopes: String
    var savedSyncToken: String?
    var otherSyncToken: String?
}

struct ContactRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    static let databaseTableName = "contact"
    var accountId: String
    /// `people/{id}` or `otherContacts/{id}`.
    var resourceName: String
    var source: ContactSource
    var name: String
    /// Lowercased, one per line.
    var addresses: String
    var photoURL: String?
    var starred: Bool
    /// v99: the Google account id of a contact with a Google profile, the
    /// id Chat names the person by (DEC-161).
    var profileId: String?
}

enum ContactsStore {
    static func createTables(_ db: Database) throws {
        try db.create(table: ContactAccountRecord.databaseTableName) { t in
            t.primaryKey("accountId", .text).references("account", onDelete: .cascade)
            t.column("scopes", .text).notNull()
            t.column("savedSyncToken", .text)
            t.column("otherSyncToken", .text)
        }
        try db.create(table: ContactRecord.databaseTableName) { t in
            t.column("accountId", .text).notNull()
                .references(ContactAccountRecord.databaseTableName, onDelete: .cascade)
            t.column("resourceName", .text).notNull()
            t.column("source", .text).notNull()
            t.column("name", .text).notNull()
            t.column("addresses", .text).notNull()
            t.column("photoURL", .text)
            t.column("starred", .boolean).notNull()
            t.primaryKey(["accountId", "resourceName"])
        }
    }

    /// A new consent: the old rows and tokens go (the grant may differ),
    /// so the next sync is a full one.
    static func connect(_ db: Database, accountId: String, grant: ContactsGrant) throws {
        try forget(db, accountId: accountId)
        try ContactAccountRecord(accountId: accountId, scopes: grant.scopes.sorted().joined(separator: " "))
            .insert(db)
    }

    static func grants(_ db: Database) throws -> [String: ContactsGrant] {
        Dictionary(try ContactAccountRecord.fetchAll(db).map {
            ($0.accountId, ContactsGrant(grantedScopeField: $0.scopes))
        }, uniquingKeysWith: { a, _ in a })
    }

    static func syncToken(_ db: Database, accountId: String, source: ContactSource) throws -> String? {
        let row = try ContactAccountRecord.fetchOne(db, key: accountId)
        return source == .saved ? row?.savedSyncToken : row?.otherSyncToken
    }

    /// Writes one source's sync. Nothing when the account is no longer
    /// connected (disconnected or removed meanwhile).
    static func apply(_ db: Database, accountId: String, source: ContactSource,
                      outcome: PeopleSyncOutcome) throws {
        guard var account = try ContactAccountRecord.fetchOne(db, key: accountId) else { return }
        if outcome.full {
            try db.execute(sql: "DELETE FROM contact WHERE accountId = ? AND source = ?",
                           arguments: [accountId, source.rawValue])
        }
        for name in outcome.removed {
            try db.execute(sql: "DELETE FROM contact WHERE accountId = ? AND resourceName = ?",
                           arguments: [accountId, name])
        }
        for entry in outcome.upserts {
            try ContactRecord(accountId: accountId, resourceName: entry.resourceName, source: source,
                              name: entry.name, addresses: entry.addresses.joined(separator: "\n"),
                              photoURL: entry.photoURL, starred: entry.starred,
                              profileId: entry.profileId).save(db)
        }
        switch source {
        case .saved: account.savedSyncToken = outcome.nextSyncToken
        case .other: account.otherSyncToken = outcome.nextSyncToken
        }
        try account.update(db)
    }

    /// Every cached contact, one entry per address, in the Contacts panel's
    /// order (sorted once here, off the main thread).
    static func contacts(_ db: Database) throws -> [PeopleContact] {
        let all = try ContactRecord.fetchAll(db).flatMap { row in
            row.addresses.split(separator: "\n").map {
                PeopleContact(name: row.name, email: String($0), source: row.source, starred: row.starred,
                              accountId: row.accountId)
            }
        }
        return all.sorted(by: ContactsPanelModel.order)
    }

    /// Disconnect and account removal: the account's row, and through it
    /// every contact.
    static func forget(_ db: Database, accountId: String) throws {
        // Also cascades with each contact; deleted by name all the same.
        try db.execute(sql: "DELETE FROM contactPhoto WHERE accountId = ?", arguments: [accountId])
        try db.execute(sql: "DELETE FROM contact WHERE accountId = ?", arguments: [accountId])
        try db.execute(sql: "DELETE FROM contactAccount WHERE accountId = ?", arguments: [accountId])
    }
}
