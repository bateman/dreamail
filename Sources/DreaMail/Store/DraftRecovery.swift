import Foundation
import GRDB

/// The text of a compose card, written before each save to Gmail (v98,
/// DEC-157). A refused autosave (re-authorization, 429, 5xx, a rejected
/// header) otherwise leaves it only in the card, and a crash or force quit
/// loses it. Not the Outbox: never listed, never uploaded. One row per
/// card, keyed by its request id; it goes once Gmail took the save, the
/// Outbox took the text, the card closed or Encrypt went on. At launch a
/// surviving copy moves into the Outbox. Cascades with the account.
struct DraftRecoveryCopy: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "draftRecoveryCopy"
    /// The compose card's `ComposeRequest.id`.
    var id: String
    var accountId: String
    /// The draft as the Outbox would hold it, without its files: a JSON
    /// `LocalDraft` (its `replacingDraftId` is the card's last Gmail draft).
    var content: Data
    /// The files, as `LocalDraft.attachmentsJSON`.
    var attachmentsJSON: Data
}

enum DraftRecovery {
    /// What a card's save to Gmail guards itself with.
    struct Copy {
        var id: UUID
        var draft: LocalDraft
        var attachments: [MIMEBuilder.Attachment]
    }

    static func createTable(_ db: Database) throws {
        try db.create(table: DraftRecoveryCopy.databaseTableName) { t in
            t.primaryKey("id", .text)
            t.column("accountId", .text).notNull()
                .references("account", onDelete: .cascade)
            t.column("content", .blob).notNull()
            t.column("attachmentsJSON", .blob).notNull()
        }
    }

    /// Writes (or overwrites) the copy of card `copy.id`. Encodes the files
    /// here, inside the write, not on the caller's actor.
    static func write(_ db: Database, _ copy: Copy) throws {
        try AccountLifecycle.requireLiveAccount(db, id: copy.draft.accountId)
        var draft = copy.draft
        draft.attachmentsJSON = Data()
        try DraftRecoveryCopy(id: copy.id.uuidString, accountId: draft.accountId,
                              content: JSONEncoder().encode(draft),
                              attachmentsJSON: ScheduledSend.encodeAttachments(copy.attachments)).save(db)
    }

    /// Deletes the copy of card `id`; true when there was one.
    @discardableResult
    static func delete(_ db: Database, id: UUID) throws -> Bool {
        try DraftRecoveryCopy.deleteOne(db, key: id.uuidString)
    }

    /// A card's save to Gmail: the copy is written and awaited before
    /// `create` runs, deleted once it returned, and kept when it throws.
    /// A failed write does not hold up the save. `scrub` follows every
    /// write and deletion (DEC-019).
    @MainActor
    static func guarding<T, Writer: DatabaseWriter>(
        _ copy: Copy?, in writer: Writer, scrub: () -> Void,
        create: () async throws -> T) async throws -> T {
        guard let copy else { return try await create() }
        do {
            try await writer.write { try write($0, copy) }
            scrub()
        } catch {
            NSLog("DreaMail: draft recovery copy not written (%@)", DiagnosticLog.describe(error))
        }
        let created = try await create()
        if (try? await writer.write { try delete($0, id: copy.id) }) == true { scrub() }
        return created
    }

    /// At launch: each surviving copy becomes an Outbox row, which the
    /// reconnect flush uploads in place of the card's last Gmail draft;
    /// then the copy goes. Returns the rows moved.
    @discardableResult
    static func moveToOutbox(_ db: Database) throws -> Int {
        var moved = 0
        for copy in try DraftRecoveryCopy.fetchAll(db) {
            if var draft = try? JSONDecoder().decode(LocalDraft.self, from: copy.content) {
                draft.attachmentsJSON = copy.attachmentsJSON
                // A card reopened from the Outbox updates its own row
                // (still there, or written again under its id).
                try draft.save(db)
                moved += 1
            }
            try copy.delete(db)
        }
        return moved
    }
}
