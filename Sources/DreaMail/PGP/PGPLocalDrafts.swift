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
    var createdAt: Date
    var updatedAt: Date
    /// The quote decrypted from the encrypted message this one replies to
    /// or forwards, exactly as it was put in (v76, plan item 9): what
    /// turning Encrypt off must remove first. Nil: none.
    var decryptedQuote: String? = nil
    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    var effectiveFromEmail: String {
        fromEmail.isEmpty ? accountId : fromEmail
    }

    var attachments: [MIMEBuilder.Attachment] {
        (try? JSONDecoder().decode([MIMEBuilder.Attachment].self, from: attachmentsJSON)) ?? []
    }
}

/// A Gmail draft, in cleartext, that must go because its message is now
/// encrypted and kept on this Mac (v75). Recorded in the same transaction
/// as the local save and deleted only once Gmail no longer has the draft,
/// so it outlives the encrypted draft (sent, scheduled or discarded) and
/// any number of failed tries. Cascades with the draft's account.
struct PendingDraftDeletion: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "pendingDraftDeletion"
    var id: Int64?
    /// The Gmail account that holds the draft.
    var accountId: String
    /// The draft's message id in Gmail (`Message.gmailId`).
    var gmailMessageId: String
    /// Refusals that will not change by trying again (a 4xx other than
    /// 401, 408 and 429); the record is dropped at `maxPermanentFailures`.
    var permanentFailures: Int = 0
    var createdAt: Date
    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    /// The local id (`Message.id`) of the draft.
    var messageId: String { "\(accountId):\(gmailMessageId)" }
}

enum PGPLocalDrafts {
    /// v76: the decrypted quote a draft holds (`EncryptedDraft.decryptedQuote`).
    static func addDecryptedQuote(_ db: Database) throws {
        try db.alter(table: EncryptedDraft.databaseTableName) { t in t.add(column: "decryptedQuote", .text) }
    }

    static func createTables(_ db: Database) throws {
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
            t.column("createdAt", .datetime).notNull()
            t.column("updatedAt", .datetime).notNull().indexed()
        }
        try db.create(table: PendingDraftDeletion.databaseTableName) { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("accountId", .text).notNull()
                .references("account", onDelete: .cascade)
            t.column("gmailMessageId", .text).notNull()
            t.column("permanentFailures", .integer).notNull().defaults(to: 0)
            t.column("createdAt", .datetime).notNull()
            t.uniqueKey(["accountId", "gmailMessageId"])
        }
    }

    /// Every encrypted draft, newest first; none with the switch off, so a
    /// build without OpenPGP never reopens one in a compose window that
    /// would save it to Gmail and send it in cleartext.
    static func all(_ db: Database, enabled: Bool) throws -> [EncryptedDraft] {
        guard enabled else { return [] }
        return try EncryptedDraft.order(Column("updatedAt").desc).fetchAll(db)
    }

    /// The drafts of `accountId` (nil: every account), as Drafts lists
    /// them for the account picked in the sidebar.
    static func visible(_ drafts: [EncryptedDraft], accountId: String?) -> [EncryptedDraft] {
        guard let accountId else { return drafts }
        return drafts.filter { $0.accountId == accountId }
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

    /// Records that the Gmail draft `gmailMessageId` of `accountId` must
    /// go; once per draft.
    @discardableResult
    static func recordDeletion(_ db: Database, accountId: String, gmailMessageId: String,
                               now: Date = Date()) throws -> PendingDraftDeletion {
        if let known = try PendingDraftDeletion
            .filter(Column("accountId") == accountId && Column("gmailMessageId") == gmailMessageId)
            .fetchOne(db) {
            return known
        }
        var row = PendingDraftDeletion(id: nil, accountId: accountId, gmailMessageId: gmailMessageId,
                                       createdAt: now)
        try row.insert(db)
        row.id = db.lastInsertedRowID
        return row
    }

    static func pendingDeletions(_ db: Database) throws -> [PendingDraftDeletion] {
        try PendingDraftDeletion.order(Column("createdAt")).fetchAll(db)
    }

    /// Saves `draft` on this Mac and, in the same transaction, records the
    /// Gmail draft the message had (`retiring`) as to be deleted. A failed
    /// save throws and records nothing, so the Gmail draft stays while the
    /// text is nowhere else. The caller deletes it afterwards (`retire`).
    static func save(_ draft: EncryptedDraft,
                     retiring server: (accountId: String, gmailMessageId: String)?,
                     in writer: any DatabaseWriter) async throws
        -> (draft: EncryptedDraft, deletion: PendingDraftDeletion?) {
        let pending = draft
        let account = server?.accountId
        let gmailId = server?.gmailMessageId
        return try await writer.write { db -> (draft: EncryptedDraft, deletion: PendingDraftDeletion?) in
            let saved = try PGPLocalDrafts.write(db, pending)
            guard let account, let gmailId, !gmailId.isEmpty else { return (saved, nil) }
            return (saved, try PGPLocalDrafts.recordDeletion(db, accountId: account, gmailMessageId: gmailId))
        }
    }

    /// What became of one try to delete a recorded Gmail draft.
    enum RetireOutcome: Equatable {
        /// Gmail no longer has it: the record is gone.
        case deleted
        /// No network: kept, and the other records wait too.
        case offline
        /// Kept for the next try (server error, rate limit, sign-in).
        case waiting
        /// Refused for good `maxPermanentFailures` times: the record is
        /// dropped and the draft stays on Gmail.
        case gaveUp
    }

    static let maxPermanentFailures = 3

    /// A refusal that trying again will not change: a 4xx other than
    /// 401 (sign-in), 408 (timeout), 429 and a 403 that says rate limit
    /// (Gmail answers `rateLimitExceeded` / `userRateLimitExceeded` with
    /// 403). A 404 never gets here: a draft Gmail does not have is deleted
    /// already.
    static func isPermanent(_ error: Error) -> Bool {
        guard case GmailError.http(let code, let body)? = error as? GmailError else { return false }
        if code == 403 && MessageFetchFailureKind.isRateLimitBody(body) { return false }
        return (400..<500).contains(code) && ![401, 404, 408, 429].contains(code)
    }

    /// Tries `delete(accountId, gmailMessageId)` for `pending` (it throws
    /// when Gmail could not be asked or refused) and keeps the record
    /// unless the draft is gone, or was refused for good too often.
    static func retire(_ pending: PendingDraftDeletion, in writer: any DatabaseWriter,
                       delete: (String, String) async throws -> Void) async -> RetireOutcome {
        guard let id = pending.id else { return .waiting }
        do {
            try await delete(pending.accountId, pending.gmailMessageId)
        } catch {
            if OfflinePolicy.shouldDefer(error) { return .offline }
            guard isPermanent(error) else { return .waiting }
            let failures = pending.permanentFailures + 1
            let gaveUp = failures >= maxPermanentFailures
            try? await writer.write { db in
                if gaveUp {
                    _ = try PendingDraftDeletion.deleteOne(db, key: id)
                } else {
                    try db.execute(sql: "UPDATE pendingDraftDeletion SET permanentFailures = ? WHERE id = ?",
                                   arguments: [failures, id])
                }
            }
            return gaveUp ? .gaveUp : .waiting
        }
        try? await writer.write { db in _ = try PendingDraftDeletion.deleteOne(db, key: id) }
        return .deleted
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

    /// The top-level headers of `raw`, without parsing its body: only the
    /// bytes up to the first empty line (CRLF or LF), wherever it is.
    static func topHeaders(of raw: Data) -> RawMIMEPart {
        let crlf = raw.range(of: Data("\r\n\r\n".utf8))?.upperBound
        // A bare-LF block ends earlier than any CRLF one; searched only
        // that far.
        let lf = raw.range(of: Data("\n\n".utf8), in: raw.startIndex..<(crlf ?? raw.endIndex))?.upperBound
        let end = [crlf, lf].compactMap { $0 }.min() ?? raw.endIndex
        return RawMIME.parse(raw.subdata(in: raw.startIndex..<end))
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
