import Foundation
import GRDB

// Drafts of encrypted messages (scope C, DEC-097, plan item 8): with
// Encrypt on, a draft is kept on this Mac only, in the encrypted database
// (analysis 6.5, option 1), never on Gmail and never in the Outbox, which
// uploads to Gmail. A Gmail draft the message had before Encrypt went on is
// deleted once the local copy is saved, as Gmail's "Discard draft" does.
// A queued encrypted message keeps only its encrypted bytes.

/// The draft of an encrypted message, on this Mac only (v75). Never
/// uploaded: nothing that writes Gmail drafts or the Outbox reads this
/// table. Cascades with the account.
struct EncryptedDraft: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "encryptedDraft"
    var id: Int64?
    var accountId: String
    var fromEmail: String
    var toHeader: String
    var ccHeader: String
    var bccHeader: String
    var subject: String
    var body: String
    var replyToMessageId: String?   // Message.id, for reply threading
    var forward: Bool
    var forwardAll: Bool
    var attachmentsJSON: Data       // JSON-encoded [MIMEBuilder.Attachment]
    /// `ComposeSignatureStyle.storageValue`; nil when none was recorded.
    var signatureStyle: String?
    /// Sign was on too (Encrypt turns it on; it can be turned off by hand).
    var signed: Bool
    /// The Gmail draft this message had before Encrypt went on, while it
    /// is still to be deleted from Gmail (the deletion failed, or has not
    /// run yet). Nil once it is gone.
    var serverDraftAccountId: String?
    var serverDraftGmailId: String?
    var createdAt: Date
    var updatedAt: Date
    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    var effectiveFromEmail: String {
        fromEmail.isEmpty ? accountId : fromEmail
    }

    var attachments: [MIMEBuilder.Attachment] {
        (try? JSONDecoder().decode([MIMEBuilder.Attachment].self, from: attachmentsJSON)) ?? []
    }

    /// The local id (`Message.id`) of the Gmail draft still to delete.
    var serverDraftMessageId: String? {
        guard let gmailId = serverDraftGmailId, !gmailId.isEmpty else { return nil }
        return "\(serverDraftAccountId ?? accountId):\(gmailId)"
    }
}

enum PGPLocalDrafts {
    static func createTable(_ db: Database) throws {
        try db.create(table: EncryptedDraft.databaseTableName) { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("accountId", .text).notNull()
                .references("account", onDelete: .cascade)
            t.column("fromEmail", .text).notNull().defaults(to: "")
            t.column("toHeader", .text).notNull()
            t.column("ccHeader", .text).notNull()
            t.column("bccHeader", .text).notNull()
            t.column("subject", .text).notNull()
            t.column("body", .text).notNull()
            t.column("replyToMessageId", .text)
            t.column("forward", .boolean).notNull().defaults(to: false)
            t.column("forwardAll", .boolean).notNull().defaults(to: false)
            t.column("attachmentsJSON", .blob).notNull()
            t.column("signatureStyle", .text)
            t.column("signed", .boolean).notNull().defaults(to: true)
            t.column("serverDraftAccountId", .text)
            t.column("serverDraftGmailId", .text)
            t.column("createdAt", .datetime).notNull()
            t.column("updatedAt", .datetime).notNull().indexed()
        }
    }

    /// Every encrypted draft, newest first; none with the switch off, so a
    /// build without OpenPGP never reopens one in a compose window that
    /// would save it to Gmail and send it in cleartext.
    static func all(_ db: Database, enabled: Bool) throws -> [EncryptedDraft] {
        guard enabled else { return [] }
        return try EncryptedDraft.order(Column("updatedAt").desc).fetchAll(db)
    }

    /// Writes `draft`: in place while its row is still there, otherwise
    /// as a new row (a discard elsewhere must not make the save fail with
    /// the text nowhere on disk). Only this database is written.
    static func write(_ db: Database, _ draft: EncryptedDraft) throws -> EncryptedDraft {
        try AccountLifecycle.requireLiveAccount(db, id: draft.accountId)
        var saved = draft
        var exists = false
        if let id = saved.id {
            exists = try EncryptedDraft.filter(Column("id") == id).fetchCount(db) > 0
        }
        if exists {
            try saved.update(db)
        } else {
            // Read the rowid back explicitly: every later save of the
            // window is keyed on it.
            saved.id = nil
            try saved.insert(db)
            saved.id = db.lastInsertedRowID
        }
        return saved
    }

    /// The Gmail draft of `id` is gone: forgets it, unless the row has
    /// meanwhile been given another one to delete.
    static func markServerDraftDeleted(_ db: Database, id: Int64, gmailId: String) throws {
        try db.execute(sql: """
            UPDATE encryptedDraft SET serverDraftAccountId = NULL, serverDraftGmailId = NULL
            WHERE id = ? AND serverDraftGmailId = ?
            """, arguments: [id, gmailId])
    }

    /// Rows whose earlier Gmail draft is still to be deleted.
    static func awaitingServerDelete(_ db: Database) throws -> [EncryptedDraft] {
        try EncryptedDraft.filter(Column("serverDraftGmailId") != nil).order(Column("createdAt")).fetchAll(db)
    }

    /// Saves `draft` on this Mac and only then, if it records a Gmail draft
    /// still to delete, asks `deleteServerDraft(accountId, gmailMessageId)`
    /// to delete it (true: gone, or already gone). A failed save throws and
    /// deletes nothing, so the text is always somewhere; a failed deletion
    /// leaves the row recording it, for the next save or the reconnect
    /// retry (`retryServerDraftDeletions`).
    static func save(_ draft: EncryptedDraft, in writer: any DatabaseWriter,
                     deleteServerDraft: (String, String) async -> Bool) async throws -> EncryptedDraft {
        let pending = draft
        var saved = try await writer.write { db in try PGPLocalDrafts.write(db, pending) }
        guard let id = saved.id, let gmailId = saved.serverDraftGmailId else { return saved }
        let account = saved.serverDraftAccountId ?? saved.accountId
        guard await deleteServerDraft(account, gmailId) else { return saved }
        try? await writer.write { db in
            try PGPLocalDrafts.markServerDraftDeleted(db, id: id, gmailId: gmailId)
        }
        saved.serverDraftAccountId = nil
        saved.serverDraftGmailId = nil
        return saved
    }

    /// `draft` with `server` (the Gmail draft the message had) recorded as
    /// still to delete. No server draft: whatever the row recorded stays.
    static func recording(serverDraftAccountId account: String?, gmailId: String?,
                          in draft: EncryptedDraft) -> EncryptedDraft {
        guard let gmailId, !gmailId.isEmpty else { return draft }
        var row = draft
        row.serverDraftAccountId = account
        row.serverDraftGmailId = gmailId
        return row
    }
}

// The texts, here so the views need nothing from `PGP/` but the record.
extension EncryptedDraft {
    /// The draft status while Encrypt is on (analysis 6.5), no longer
    /// than the footer's reserved slot (`ComposeDraftStatusLayout`); the
    /// help says the rest.
    static let savedLabel = "Saved locally"
    static let savedExplanation = "Drafts of encrypted messages are saved on this Mac only, "
        + "never to Gmail, so they don’t appear on your other devices."
    static let savedNotice = "Draft saved on this Mac only"
    static let discardedNotice = "Draft discarded"
    /// The heading of the encrypted drafts in Drafts.
    static let sectionTitle = "On this Mac only"
}

// MARK: - Queued encrypted messages (analysis 6.5)

extension ScheduledSend {
    /// The row's message is encrypted: it is sent as `rawMessage` and
    /// nothing else of it is needed. Read from the top headers alone: the
    /// Scheduled list asks for each row it draws.
    var holdsEncryptedRaw: Bool {
        guard let raw = rawMessage else { return false }
        let type = Self.topHeaders(of: raw).header("content-type")?.lowercased() ?? ""
        return type.hasPrefix("multipart/encrypted")
    }

    /// The top-level headers of `raw`, without reading its body: only the
    /// bytes up to the first empty line (CRLF or LF) are parsed.
    static func topHeaders(of raw: Data) -> RawMIMEPart {
        let head = raw.prefix(64 * 1024)
        let ends = [Data("\r\n\r\n".utf8), Data("\n\n".utf8)].compactMap { head.range(of: $0)?.upperBound }
        return RawMIME.parse(Data(head[head.startIndex..<(ends.min() ?? head.endIndex)]))
    }

    /// The row as stored: an encrypted message keeps only its encrypted
    /// bytes, with no cleartext body, recipients or attachments on disk
    /// (the subject, in clear in the message too, stays for the list and
    /// the notification). Any other row is unchanged.
    func keepingOnlyEncryptedRaw() -> ScheduledSend {
        guard holdsEncryptedRaw else { return self }
        var row = self
        row.toHeader = ""
        row.ccHeader = ""
        row.bccHeader = ""
        row.body = ""
        row.attachmentsJSON = ScheduledSend.encodeAttachments([])
        return row
    }

    /// The To line for the Scheduled list: of an encrypted row, read from
    /// the message's own headers (in clear, as Gmail sends them).
    var displayToHeader: String {
        guard holdsEncryptedRaw, let raw = rawMessage else { return toHeader }
        return PGPAttachments.decodeEncodedWords(Self.topHeaders(of: raw).header("to") ?? "")
    }

    /// v75: the encrypted rows written before it (#145) lose their
    /// cleartext columns. Raw SQL, so later model changes do not touch it.
    static func dropCleartextOfEncryptedRows(_ db: Database) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT id, rawMessage FROM scheduledSend WHERE rawMessage IS NOT NULL")
        let empty = ScheduledSend.encodeAttachments([])
        for row in rows {
            guard let raw: Data = row["rawMessage"], PGPComposeEncryption.isEncrypted(raw: raw) else { continue }
            let id: Int64 = row["id"]
            try db.execute(sql: """
                UPDATE scheduledSend
                SET toHeader = '', ccHeader = '', bccHeader = '', body = '', attachmentsJSON = ?
                WHERE id = ?
                """, arguments: [empty, id])
        }
    }
}
