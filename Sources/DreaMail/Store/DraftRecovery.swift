import Foundation
import GRDB

/// The text of a compose card, written before each save to Gmail (v98,
/// DEC-157). A refused autosave (re-authorization, 429, 5xx, a rejected
/// header) otherwise leaves it only in the card, and a crash or force quit
/// loses it. Not the Outbox: never listed, never uploaded. One row per
/// card, keyed by its request id; it goes once Gmail took the save, the
/// Outbox took the text, or the card closed. At launch a surviving copy
/// moves into the Outbox. Cascades with the account.
struct DraftRecoveryCopy: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "draftRecoveryCopy"
    /// The compose card's `ComposeRequest.id`.
    var id: String
    var accountId: String
    /// `Message.id` of the Gmail draft the save replaces; nil for a new one.
    var draftId: String?
    /// The draft as the Outbox would hold it: a JSON `LocalDraft`.
    var content: Data
    var updatedAt: Date
}

enum DraftRecovery {
    static func createTable(_ db: Database) throws {
        try db.create(table: DraftRecoveryCopy.databaseTableName) { t in
            t.primaryKey("id", .text)
            t.column("accountId", .text).notNull()
                .references("account", onDelete: .cascade)
            t.column("draftId", .text)
            t.column("content", .blob).notNull()
            t.column("updatedAt", .datetime).notNull()
        }
    }

    /// Writes (or overwrites) the copy of card `id`.
    static func write(_ db: Database, id: UUID, draft: LocalDraft) throws {
        try AccountLifecycle.requireLiveAccount(db, id: draft.accountId)
        try DraftRecoveryCopy(id: id.uuidString, accountId: draft.accountId,
                              draftId: draft.replacingDraftId,
                              content: JSONEncoder().encode(draft),
                              updatedAt: draft.updatedAt).save(db)
    }

    /// Deletes the copy of card `id`; true when there was one.
    @discardableResult
    static func delete(_ db: Database, id: UUID) throws -> Bool {
        try DraftRecoveryCopy.deleteOne(db, key: id.uuidString)
    }

    /// At launch: each surviving copy newer than the Gmail draft it
    /// replaces (or with none cached) becomes an Outbox row, which the
    /// reconnect flush uploads; then every copy goes. Returns the rows moved.
    @discardableResult
    static func moveToOutbox(_ db: Database) throws -> Int {
        var moved = 0
        for copy in try DraftRecoveryCopy.fetchAll(db) {
            if var draft = try? JSONDecoder().decode(LocalDraft.self, from: copy.content) {
                let gmailDate = try copy.draftId.flatMap {
                    try Date.fetchOne(db, sql: "SELECT date FROM message WHERE id = ?", arguments: [$0])
                }
                if gmailDate.map({ copy.updatedAt > $0 }) ?? true {
                    // A card reopened from the Outbox updates its own row
                    // (still there, or written again under its id).
                    try draft.save(db)
                    moved += 1
                }
            }
            try copy.delete(db)
        }
        return moved
    }
}
