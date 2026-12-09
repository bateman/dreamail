import AppKit
import Foundation
import GRDB

// MARK: - Records

struct Account: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "account"
    var id: String          // email address
    var displayName: String // user-facing label ("Personal", "Fund", …)
    var historyId: String?  // last synced Gmail historyId
    var lastSyncAt: Date?
    var senderName: String = ""   // real name shown to recipients on outgoing mail
    /// Local color of the account label (the avatar ring), `#rrggbb`; nil = default (`AccountLabelColor`).
    var labelColor: String? = nil
    /// Notifications about this account's mail show sender and subject
    /// (`NotificationContent`). Off for a new account (generic by default).
    var notificationDetails: Bool = false
    /// "Mail notifications": `MailNotificationMode` raw value, "all" by
    /// default (DEC-122). Kept as text so an unknown value cannot fail the
    /// whole row's decoding.
    var mailNotifications: String = MailNotificationMode.all.rawValue
}

struct MailThread: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "thread"
    var id: String          // "<account>:<gmailThreadId>"
    var accountId: String
    var gmailThreadId: String
    var subject: String
    var snippet: String
    var fromDisplay: String
    var lastDate: Date
    var isUnread: Bool
    var isStarred: Bool
    var inInbox: Bool
    var inTrash: Bool
    var labelIds: String    // space-separated Gmail label ids
    var snoozeUntil: Date?  // local snooze (client-side feature)
    var participants: String  // " .. "-joined display names, "me" for own sends
    var messageCount: Int
    var hasAttachment: Bool
    var reminderAt: Date?   // local follow-up reminder
    var reminderSetAt: Date? = nil  // thread activity cutoff for "remind if no reply"
    // Denormalized label/category flags — avoids scanning labelIds / messages
    // for common mailbox filters (Sent, Drafts, Promotions, Social).
    var inSent: Bool = false
    var inDrafts: Bool = false
    /// Tab placement for the Promotions row (and an Inbox hide). Set from the
    /// newest *INBOX-bearing* message at derive time — not from the union of
    /// `labelIds`, which keeps historical CATEGORY_PROMOTIONS on old invites.
    var inPromotions: Bool = false
    /// Same placement rule as `inPromotions`, for CATEGORY_SOCIAL.
    var inSocial: Bool = false
    /// True when any message still carries Gmail's SPAM label. Promotions/
    /// Social lists exclude these so they match gmail.com (spam is not a tab).
    var inSpam: Bool = false
    /// Lowercased email of the newest message's From (for VIP matching without scanning messages).
    var fromEmail: String = ""
    /// Space-separated unique lowercased From emails across all messages in
    /// the thread (for blocklist any-message match without scanning messages).
    var allFromEmails: String = ""
    /// Newest *inbound* message date (excludes pure outbound: SENT-without-INBOX,
    /// DRAFT, From=mailbox without INBOX). Nil when the thread has only own
    /// outbound. Not a list sort key: every list sorts, sections and pages on
    /// `lastDate`, the date the row shows (DEC-124, as Gmail). Used by
    /// "remind if no reply" (cancels only when this advances past
    /// `reminderSetAt`), snooze wake and new-mail notifications.
    var lastInboundDate: Date? = nil
    /// When the user muted the conversation on this Mac (v77), nil when not
    /// muted. Local only: the Gmail API has no usable mute (`MutedThreads`).
    var mutedAt: Date? = nil
    /// Some message looks OpenPGP-encrypted, by MIME structure only
    /// (v72): the list shows a padlock and "Encrypted message" in place of
    /// the snippet. Never a signature verdict.
    var isEncrypted: Bool = false
    /// `PersonalLevel` raw value of the newest inbound message (v100).
    var personalLevel: Int = 0

    var labels: [String] { labelIds.split(separator: " ").map(String.init) }

    /// User-label Gmail ids (`Label_*`) from the space-separated `labelIds`.
    var userLabelIds: [String] {
        labels.filter { $0.hasPrefix("Label_") }
    }

    /// Re-derive boolean flags from the space-separated `labelIds` string so
    /// local label mutations stay coherent with list/badge filters that use
    /// the denormalized columns.
    ///
    /// Does **not** touch `inPromotions` / `inSocial`: those are tab-placement
    /// flags from the newest INBOX-bearing message (`SyncEngine.tabCategoryFlags`),
    /// and `labelIds` is the historical union (still useful for search). Clobbering
    /// them from the union would hide personal replies under Promotions again
    /// after any optimistic mutation.
    ///
    /// Does **not** touch `inTrash` / `inDrafts` either: the union includes
    /// discarded `DRAFT TRASH` messages, and a naive `contains("TRASH")` would
    /// hide live inbox threads (see `SyncEngine.trashDraftFlags`). Explicit
    /// trash/draft mutations set those flags in `applyLabelMutation`; sync
    /// re-derives them from per-message labels.
    mutating func syncFlagsFromLabelIds() {
        let set = Set(labels)
        isStarred = set.contains("STARRED")
        inInbox = set.contains("INBOX")
        inSent = set.contains("SENT")
        inSpam = set.contains("SPAM")
    }

    /// Apply a local label add/remove and re-derive the denormalized flags.
    /// Seeds STARRED/INBOX from `isStarred`/`inInbox` first: those flags can
    /// be optimistically ahead of `labelIds` (star/archive/snooze mutate only
    /// the flag), and syncFlagsFromLabelIds would otherwise clobber them.
    /// Explicit CATEGORY_PROMOTIONS / CATEGORY_SOCIAL add/remove update tab
    /// placement; other mutations leave `inPromotions` / `inSocial` alone.
    /// Explicit TRASH / DRAFT add/remove update `inTrash` / `inDrafts` (not
    /// safe to recompute from the historical union — discarded drafts).
    mutating func applyLabelMutation(add: Set<String> = [], remove: Set<String> = []) {
        var set = Set(labels)
        if isStarred { set.insert("STARRED") } else { set.remove("STARRED") }
        if inInbox { set.insert("INBOX") } else { set.remove("INBOX") }
        set.subtract(remove)
        set.formUnion(add)
        labelIds = set.sorted().joined(separator: " ")
        syncFlagsFromLabelIds()
        if add.contains("TRASH") { inTrash = true }
        if remove.contains("TRASH") { inTrash = false }
        if add.contains("DRAFT") { inDrafts = true }
        if remove.contains("DRAFT") { inDrafts = false }
        if add.contains("CATEGORY_PROMOTIONS") { inPromotions = true }
        if remove.contains("CATEGORY_PROMOTIONS") { inPromotions = false }
        if add.contains("CATEGORY_SOCIAL") { inSocial = true }
        if remove.contains("CATEGORY_SOCIAL") { inSocial = false }
    }
}

struct Message: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "message"
    var id: String          // "<account>:<gmailMessageId>"
    var accountId: String
    var gmailId: String
    var threadId: String    // FK to MailThread.id
    var fromHeader: String
    var toHeader: String
    var ccHeader: String
    var bccHeader: String = ""
    var subject: String
    var date: Date
    var snippet: String
    /// Empty after v24 for rows written via upsert — body lives in `message_body`.
    /// Still populated in-memory by the parser before split on write.
    var bodyText: String
    var bodyHTML: String?
    var messageIdHeader: String   // RFC Message-ID, for reply threading
    var referencesHeader: String
    var labelIds: String
    var isUnread: Bool
    var hasAttachment: Bool
    /// Gmail `Authentication-Results` verdict (v29): true = aligned DMARC
    /// pass, false = no DMARC pass / explicit failure, nil = not recorded
    /// (pre-v29 rows). Guards VIP auto-load of remote images against
    /// From-header spoofing.
    var senderAuth: Bool? = nil
    /// The From domain an aligned DMARC pass vouched for (`header.from`,
    /// v99); nil without a pass and for rows from before v99. A contact's
    /// photo shows only for an address in this domain (DEC-161).
    var senderAuthDomain: String? = nil
    /// RFC 2369 `List-Unsubscribe` (v37). nil = not yet recorded (pre-v37
    /// rows); empty = parsed, no header. Drives the Gmail-style Unsubscribe
    /// control in the reading pane.
    var listUnsubscribe: String? = nil
    /// RFC 8058 `List-Unsubscribe-Post` (v37). Same nil/empty rule as
    /// `listUnsubscribe`. `"List-Unsubscribe=One-Click"` enables HTTPS POST.
    var listUnsubscribePost: String? = nil
    /// Raw `Reply-To` (v43). Same nil/empty rule as `listUnsubscribe`.
    /// Reply and Reply All target it instead of `fromHeader` when it has an
    /// address (`ReplyRecipients`).
    var replyToHeader: String? = nil
    /// Every `Delivered-To` value, newest hop first, joined with ", " (v47).
    /// Same nil/empty rule as `listUnsubscribe`. Tells which own address a
    /// Bcc, list, or forwarded message reached (`DeliveredAddress`).
    var deliveredTo: String? = nil
    /// Raw `Precedence` (v78), e.g. "bulk" or "list". Same nil/empty rule as
    /// `listUnsubscribe`. Tells bulk mail for the body-link unsubscribe
    /// fallback (`ListUnsubscribe.bodyLink`).
    var precedence: String? = nil
    /// Looks OpenPGP-encrypted by MIME structure alone (v72; `PGPDisplay.looksEncrypted`).
    /// Its `snippet` is then "Encrypted message", not ciphertext. Optional like
    /// the other late columns: earlier migrations read `Message` rows before
    /// the column exists, and nil (not recorded) reads as false.
    var isEncrypted: Bool? = nil
    /// Has a PGP/MIME signed or encrypted entity, by MIME structure alone
    /// (v79; `PGPStructure.structuralPaths`), whose structural parts are
    /// not stored as attachments: it tells `PGPDisplay.isCandidate` the
    /// message is worth checking without a `signature.asc` row. Nil = not
    /// recorded (rows from before v79, or a build with OpenPGP off).
    var isPGPMIME: Bool? = nil
    /// An emoji reaction's emoji (v88; `EmailReaction`), checked by the
    /// parser; nil for every other message and for rows from before v88.
    var reactionEmoji: String? = nil
    /// The message ID the reaction answers (its single `In-Reply-To`), set
    /// with `reactionEmoji` only.
    var reactionTo: String? = nil
    /// The snippet of an encrypted message (set by `MessageParser`).
    static let encryptedSnippet = "Encrypted message"
}

/// Off-row body storage (v24). Keeps fat HTML off the `message` row so header
/// projections and list joins stay cheap under SQLCipher.
struct MessageBody: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "message_body"
    var id: String { messageId }
    var messageId: String   // PK, FK → message
    var bodyText: String
    var bodyHTML: String?
}

/// User-label membership for a thread (v23). System labels stay on denorm
/// flags / `labelIds`; queries for `Label_*` use this junction instead of LIKE.
struct ThreadLabel: Codable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "thread_label"
    var threadId: String
    var labelId: String     // Gmail user label id, e.g. Label_42
}

struct AttachmentRow: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "attachment"
    var id: Int64?
    var messageId: String   // FK to Message.id
    var gmailAttachmentId: String
    var filename: String
    var mimeType: String
    var size: Int
    /// Normalized Content-ID (no angle brackets / `cid:` prefix), when the
    /// MIME part is referenced from HTML as `src="cid:…"`. Nil for ordinary
    /// downloadable attachments and for rows synced before v28.
    var contentId: String? = nil
    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    /// Sentinel `gmailAttachmentId` for inline `text/calendar` MIME parts that
    /// have no Gmail attachmentId (Outlook / Calendly). Download re-fetches the
    /// full message and re-extracts the part — there is no getAttachment handle.
    static let inlineCalendarAttachmentId = "inline:text/calendar"

    static func isInlineCalendarId(_ id: String) -> Bool {
        id == inlineCalendarAttachmentId
    }

    /// SwiftUI ForEach identity that stays unique when `id` is still nil.
    ///
    /// Parsed rows are not inserted yet, so every `id` is nil. ForEach on
    /// Identifiable then draws every chip as a copy of one file (two
    /// `image.png` chips, no PDF). Persist ids win; the part key is the
    /// fallback for a just-parsed list.
    var displayIdentity: String {
        if let id { return "row:\(id)" }
        return "part:\(messageId)|\(gmailAttachmentId)|\(filename)|\(size)|\(contentId ?? "")"
    }

    /// After a full re-parse + upsert, prefer the SQLite rows (they have
    /// unique `id`s). Fall back to the parse list when the write did not
    /// land, so the reading pane still has chips.
    static func readingPaneRows(parsed: [AttachmentRow],
                                persisted: [AttachmentRow]) -> [AttachmentRow] {
        persisted.isEmpty ? parsed : persisted
    }
}

struct SavedView: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "savedView"
    var id: Int64?
    var name: String
    var accountId: String?      // nil = all accounts
    var labelId: String?        // Gmail label id
    var unreadOnly: Bool
    var starredOnly: Bool
    var hasAttachmentOnly: Bool
    var senderContains: String
    var showArchived: Bool
    var excludePromotions: Bool
    var category: String?       // CATEGORY_PROMOTIONS / _SOCIAL / _UPDATES / _FORUMS
    /// Full FilterChips serialized as JSON. Present for views created via
    /// "Save as view…" (lossless); nil for views built in the ViewEditor form,
    /// which fall back to the structured fields above.
    var chipsJSON: Data? = nil
    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    static func empty() -> SavedView {
        SavedView(id: nil, name: "", accountId: nil, labelId: nil, unreadOnly: false,
                  starredOnly: false, hasAttachmentOnly: false, senderContains: "",
                  showArchived: false, excludePromotions: false, category: nil, chipsJSON: nil)
    }
}

struct Snippet: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "snippet"
    var id: Int64?
    var name: String
    var body: String
    /// Intro etiquette: inserting this snippet moves To → Bcc and Cc → To.
    var movesToBcc: Bool = false
    /// JSON array of account emails that may use this snippet. `nil` or `[]`
    /// means available on every account (the default).
    var accountIdsJSON: String? = nil
    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    /// Account emails this snippet is scoped to. Empty = all accounts.
    var accountIds: [String] {
        get {
            guard let raw = accountIdsJSON?.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([String].self, from: raw)
            else { return [] }
            return decoded
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        set {
            let cleaned = newValue
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if cleaned.isEmpty {
                accountIdsJSON = nil
            } else if let data = try? JSONEncoder().encode(cleaned),
                      let s = String(data: data, encoding: .utf8) {
                accountIdsJSON = s
            }
        }
    }

    /// Whether this snippet may appear while composing as `accountId`.
    /// Empty `accountId` is treated as "not yet resolved" and keeps every
    /// snippet visible (compose fills From before send is allowed).
    func isAvailable(for accountId: String) -> Bool {
        let ids = accountIds
        guard !ids.isEmpty else { return true }
        let target = accountId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return true }
        return ids.contains { $0.caseInsensitiveCompare(target) == .orderedSame }
    }

    /// Scope entries that still match a signed-in account (case-insensitive).
    /// Used to surface "removed account" orphans after sign-out.
    func accountIds(among knownAccountIds: [String]) -> (live: [String], removed: [String]) {
        let known = Set(knownAccountIds
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty })
        var live: [String] = []
        var removed: [String] = []
        for id in accountIds {
            if known.contains(id.lowercased()) {
                live.append(id)
            } else {
                removed.append(id)
            }
        }
        return (live, removed)
    }

    /// Case-insensitive name-or-body match, shared by the compose panel and
    /// the settings page so their search behavior can't drift apart.
    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty
            || name.localizedCaseInsensitiveContains(q)
            || body.localizedCaseInsensitiveContains(q)
    }

    /// One-line preview for list rows.
    var previewLine: String { body.replacingOccurrences(of: "\n", with: " ") }

    /// Stable identity for SwiftUI lists (optional DB id is nil for drafts).
    var listId: String {
        if let id { return "id-\(id)" }
        return "name-\(name.lowercased())"
    }
}

/// A composed message waiting for its send time. Gmail has no schedule-send
/// API, so the schedule is local: the app sends the message when it's due
/// (overdue ones go out on next launch).
struct ScheduledSend: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "scheduledSend"
    var id: Int64?
    var accountId: String
    /// From identity email (send-as or primary). Empty → treat as accountId
    /// (rows scheduled before v20).
    var fromEmail: String = ""
    var toHeader: String
    var ccHeader: String
    var bccHeader: String
    var subject: String
    var body: String
    var sendAt: Date
    var replyToMessageId: String?   // Message.id, for reply threading
    var forward: Bool
    var replacingDraftId: String?   // Message.id of the Gmail draft this replaces
    var attachmentsJSON: Data       // JSON-encoded [MIMEBuilder.Attachment]
    var createdAt: Date
    /// Stable RFC 2822 id used to deduplicate a replay after an ambiguous
    /// network timeout. Empty only for rows created before v40.
    var messageId: String = ""
    /// `ComposeSignatureStyle.storageValue` (v68); nil for older rows.
    var signatureStyle: String? = nil
    /// Sent as text/plain only: compose's Plain text mode (v101).
    var plainText: Bool = false
    /// Gmail label ids put on the sent message, space-separated (v101).
    var labelIds: String = ""
    /// The final message when it was OpenPGP-signed before it was queued
    /// (v74, DEC-097): sent as it is, so a scheduled send needs no
    /// passphrase. Nil: built from the fields above at send time.
    var rawMessage: Data? = nil
    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    /// Effective From address for MIME (send-as or the mailbox primary).
    var effectiveFromEmail: String {
        fromEmail.isEmpty ? accountId : fromEmail
    }

    var attachments: [MIMEBuilder.Attachment] {
        (try? JSONDecoder().decode([MIMEBuilder.Attachment].self, from: attachmentsJSON)) ?? []
    }

    static func encodeAttachments(_ attachments: [MIMEBuilder.Attachment]) -> Data {
        (try? JSONEncoder().encode(attachments)) ?? Data("[]".utf8)
    }
}

/// The Gmail side of an optimistic thread mutation. A value (not a closure)
/// so a change that fails offline can be persisted and replayed later.
enum RemoteThreadChange: Codable, Equatable, Sendable {
    case modify(add: [String] = [], remove: [String] = [])
    case trash
    /// Labels added or removed on these messages of the thread only
    /// (Gmail message ids, `messages.batchModify`): restoring the trashed
    /// messages of a conversation, or undoing a trash, must not touch the
    /// thread's other messages. Never a delete.
    case modifyMessages(ids: [String], add: [String] = [], remove: [String] = [])
    /// Changes that cannot fold into one request, sent in order.
    indirect case sequence([RemoteThreadChange])

    var addLabels: [String] {
        if case .modify(let add, _) = self { return add }
        return []
    }

    var removeLabels: [String] {
        if case .modify(_, let remove) = self { return remove }
        return []
    }

    /// Fold a later change into this one so a queue of offline edits to the
    /// same thread stays one request (star, then archive, then unstar → one
    /// modify). Trash wins over label edits; a later un-trash (add INBOX,
    /// remove TRASH) folds back into a modify.
    func merged(with next: RemoteThreadChange) -> RemoteThreadChange {
        switch (self, next) {
        case (_, .trash):
            return .trash
        case (.trash, .sequence(let steps)):
            // A trash queued, then its undo (`ThreadUndo.undoTrashRemote`:
            // un-trash, then re-trash what was trashed before). Only the
            // trash is dropped: the undo goes out whole, since its un-trash
            // reaches every message of the thread and the earlier deletions
            // must go back (right whether or not the trash reached Gmail:
            // a lost response is queued too).
            guard let first = steps.first, case .modify(_, let remove) = first,
                  remove.contains("TRASH") else { return Self.ordered([self, next]) }
            return next
        case (.sequence(let steps), _):
            // Fold into the last step when it can; otherwise append.
            guard let last = steps.last else { return next }
            let folded = last.merged(with: next)
            let tail: [RemoteThreadChange]
            if case .sequence(let parts) = folded { tail = parts } else { tail = [folded] }
            return Self.ordered(Array(steps.dropLast()) + tail)
        case (.modifyMessages(let ids, let add, let remove),
              .modifyMessages(let nextIds, let nextAdd, let nextRemove))
            where ids == nextIds:
            if case .modify(let a, let r) = RemoteThreadChange.modify(add: add, remove: remove)
                .merged(with: .modify(add: nextAdd, remove: nextRemove)) {
                return .modifyMessages(ids: ids, add: a, remove: r)
            }
            return Self.ordered([self, next])
        case (.modifyMessages, _), (_, .modifyMessages), (_, .sequence):
            return Self.ordered([self, next])
        case (.trash, .modify(let add, let remove)):
            if remove.contains("TRASH") {
                return .modify(add: add, remove: remove)
            }
            return .trash
        case (.modify(let add, let remove), .modify(let nextAdd, let nextRemove)):
            // A label toggled back cancels out (archive then undo → nothing
            // to send); everything else accumulates, without repeats.
            var mergedAdd = add.filter { !nextRemove.contains($0) }
            var mergedRemove = remove.filter { !nextAdd.contains($0) }
            for label in nextAdd where !remove.contains(label) && !mergedAdd.contains(label) {
                mergedAdd.append(label)
            }
            for label in nextRemove where !add.contains(label) && !mergedRemove.contains(label) {
                mergedRemove.append(label)
            }
            return .modify(add: mergedAdd, remove: mergedRemove)
        }
    }

    /// True when replaying this would be a no-op (a folded pair cancelled out).
    var isEmpty: Bool {
        switch self {
        case .modify(let add, let remove): return add.isEmpty && remove.isEmpty
        case .trash: return false
        case .modifyMessages(let ids, let add, let remove):
            return ids.isEmpty || (add.isEmpty && remove.isEmpty)
        case .sequence(let steps): return steps.allSatisfy(\.isEmpty)
        }
    }

    /// The steps in order, nested sequences flattened and no-ops dropped;
    /// a single step stands alone.
    static func ordered(_ steps: [RemoteThreadChange]) -> RemoteThreadChange {
        let flat = steps.flatMap { step -> [RemoteThreadChange] in
            if case .sequence(let inner) = step { return inner }
            return [step]
        }.filter { !$0.isEmpty }
        if flat.count == 1 { return flat[0] }
        return .sequence(flat)
    }
}

/// An optimistic thread mutation whose Gmail call failed offline (v39).
/// The local row already shows the result; this row makes sure Gmail gets it
/// once the network is back, instead of the next sync silently reverting it.
struct PendingThreadOp: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "pendingThreadOp"
    var id: Int64?
    var accountId: String
    var gmailThreadId: String
    var changeJSON: Data
    var createdAt: Date
    var updatedAt: Date
    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    var change: RemoteThreadChange? {
        try? JSONDecoder().decode(RemoteThreadChange.self, from: changeJSON)
    }

    static func encode(_ change: RemoteThreadChange) -> Data {
        (try? JSONEncoder().encode(change)) ?? Data()
    }

    /// Insert or fold into the existing row for the same thread.
    static func enqueue(_ db: Database, accountId: String, gmailThreadId: String,
                        change: RemoteThreadChange, now: Date = Date()) throws {
        let existing = try PendingThreadOp
            .filter(Column("accountId") == accountId && Column("gmailThreadId") == gmailThreadId)
            .fetchOne(db)
        if var row = existing {
            let merged = (row.change ?? .modify()).merged(with: change)
            if merged.isEmpty {
                _ = try row.delete(db)
                return
            }
            row.changeJSON = encode(merged)
            row.updatedAt = now
            try row.update(db)
        } else {
            guard !change.isEmpty else { return }
            let row = PendingThreadOp(id: nil, accountId: accountId,
                                      gmailThreadId: gmailThreadId,
                                      changeJSON: encode(change),
                                      createdAt: now, updatedAt: now)
            try row.insert(db)
        }
    }
}

/// A draft the user saved while Gmail was unreachable (v39). Lives in the
/// Outbox until it can be uploaded as a real Gmail draft; editing reopens it
/// in compose, and a successful upload deletes the row.
struct LocalDraft: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "localDraft"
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
    var forwardAll: Bool = false
    var replacingDraftId: String?   // Message.id of the Gmail draft this replaces
    var attachmentsJSON: Data
    var createdAt: Date
    var updatedAt: Date
    /// `ComposeSignatureStyle.storageValue` (v68); nil for older rows.
    var signatureStyle: String? = nil
    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    var effectiveFromEmail: String {
        fromEmail.isEmpty ? accountId : fromEmail
    }

    var attachments: [MIMEBuilder.Attachment] {
        (try? JSONDecoder().decode([MIMEBuilder.Attachment].self, from: attachmentsJSON)) ?? []
    }
}

/// On-device AI triage result for a thread (see MailStore.classifyInbox).
struct ThreadAICategory: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "threadAI"
    var threadId: String
    var category: String
    var id: String { threadId }
}

/// Persisted AI thread summary (MCP `set_thread_summary` / reading pane).
/// Survives restarts. A fingerprint records which sent messages it covers.
struct ThreadSummaryRow: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "threadSummary"
    var threadId: String
    var summary: String
    var model: String
    var updatedAt: Date
    /// Nil for older or externally supplied summaries whose coverage is unknown.
    var contentFingerprint: String? = nil
    var id: String { threadId }
}

/// One Ask AI chat conversation (v35). Messages cascade-delete with it.
struct ChatConversationRow: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "chatConversation"
    var id: String            // UUID string
    var title: String
    var providerID: String    // LLMProviderConfig.id UUID string
    var modelID: String
    var createdAt: Date
    var updatedAt: Date
    /// v48: true once the conversation records which accounts' mail it drew
    /// on (`chatConversationAccount`). Rows from before v48 read false and
    /// are deleted on any account removal (see `ChatProvenance`).
    var tracksAccounts: Bool = true
}

/// One message inside an Ask AI conversation (v35). Tool calls and results
/// are JSON strings ("[]" when none); usage tokens are assistant-only.
struct ChatMessageRow: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "chatMessage"
    var id: String            // UUID string
    var conversationId: String
    var role: String          // LLMRole.rawValue
    var text: String
    var toolCallsJSON: String     // JSON [LLMToolCall]; "[]" when none
    var toolResultsJSON: String   // JSON [LLMToolResult]; "[]" when none
    /// JSON [LLMThinkingBlock]; "[]" when none. Anthropic needs these on
    /// the next assistant turn when thinking is on.
    var thinkingBlocksJSON: String = "[]"
    var promptTokens: Int?        // usage, assistant rows only
    var completionTokens: Int?
    /// Anthropic prompt-cache usage (v41). Nil on older rows.
    var cacheCreationTokens: Int? = nil
    var cacheReadTokens: Int? = nil
    var createdAt: Date
}

struct LLMUsageRow: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "llmUsage"
    var id: String            // UUID string
    var task: String          // LLMTask.rawValue
    var providerID: String
    var model: String
    var promptTokens: Int
    var completionTokens: Int
    /// Anthropic prompt-cache usage (v41). Zero on older rows.
    var cacheCreationTokens: Int = 0
    var cacheReadTokens: Int = 0
    var createdAt: Date
}

/// A VIP sender: mail from this address pins to the Inbox Priority section.
/// Emails are stored lowercased; the list is global across accounts.
///
/// Multi-group membership lives in `vipSenderGroup`. `groupName` remains as a
/// denormalized "primary" (first) group for older rows and simple display paths.
struct VIPSender: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "vipSender"
    var email: String
    var groupName: String? = nil
    var id: String { email }
}

/// Many-to-many VIP group tags (v34). Cascade-deletes with the sender.
struct VIPSenderGroup: Codable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "vipSenderGroup"
    var email: String
    var groupName: String
}

/// A VIP group definition: persists even with no members, and `enabled`
/// pauses/resumes VIP status for every sender tagged with the group.
struct VIPGroupRow: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "vipGroup"
    var name: String
    var enabled: Bool = true
    var id: String { name }
}

/// A blocked sender: their threads are moved to Spam on sight
/// ("Block"). Emails are stored lowercased; global across accounts.
struct BlockedSender: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "blockedSender"
    var email: String
    var id: String { email }
}

struct LabelRow: Codable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "label"
    /// sortOrder for labels the user hasn't ordered yet: they sort after any
    /// explicitly ordered labels, alphabetically among themselves.
    static let unsorted = 1_000_000
    var id: String          // "<account>:<labelId>"
    var accountId: String
    var gmailLabelId: String
    var name: String
    var type: String
    /// Unused since the label color sheet became Gmail-only: kept, not read
    /// or written (shortcut: no migration).
    var color: String?
    var sortOrder: Int = LabelRow.unsorted
    /// Gmail's label color (`color.backgroundColor` / `color.textColor`),
    /// refreshed on every label sync; nil when the label has no color.
    var gmailBackgroundColor: String? = nil
    var gmailTextColor: String? = nil
    /// Gmail's `labelListVisibility` (`labelShow`, `labelShowIfUnread`,
    /// `labelHide`), refreshed on every label sync (v65). nil reads as
    /// `labelShow`, Gmail's default. Drives where the sidebar shows the label
    /// (`SidebarLabelTree`).
    var listVisibility: String? = nil
    /// Gmail's `messageListVisibility` (`show`, `hide`), refreshed on every
    /// label sync (v66). nil reads as `show`. A hidden label's chip is left
    /// off the rows of the message list, as in Gmail.
    var messageListVisibility: String? = nil
    /// Gmail's `colorPreset` (e.g. `LABEL_COLOR_PRESET_DARK_GREEN`), raw
    /// (v71); nil when Gmail sends none. Kept from a full read while the
    /// list sends nothing that contradicts it (`SyncEngine.applyLabels`).
    var gmailColorPreset: String? = nil
    /// Whether the stored preset (or its absence) comes from a full read
    /// (`labels.get`), not from the list alone (v71). Decides which labels
    /// the sync reads in full.
    var gmailColorReadInFull: Bool = false

    /// Clears the stored order of an account's user labels (`sortOrder` back
    /// to unsorted), so the sidebar and the organizer follow Gmail's order.
    /// Returns how many rows changed.
    @discardableResult
    static func clearStoredOrder(_ db: Database, accountId: String) throws -> Int {
        try LabelRow
            .filter(Column("accountId") == accountId && Column("type") == "user"
                    && Column("sortOrder") != unsorted)
            .updateAll(db, Column("sortOrder").set(to: unsorted))
    }

    /// Whether conversation rows show this label's chip.
    var showsInMessageList: Bool { messageListVisibility != "hide" }

    /// The colors a label is drawn with: Gmail's. The Mac-only `color` column
    /// is no longer read (shortcut: the stored values stay, unused).
    var displayColors: LabelColors { drawnGmailColors }

    /// Gmail's color as drawn: the stored pair, or the preset's pair when
    /// the stored one is absent or neutral (`GmailLabelColorPreset`).
    var drawnGmailColors: LabelColors {
        GmailLabelColorPreset.drawnColors(LabelColors(background: gmailBackgroundColor,
                                                      text: gmailTextColor),
                                          preset: gmailColorPreset)
    }

    /// Whether the label is drawn with a color from Gmail (pair or preset):
    /// what enables "Remove color".
    var hasGmailColor: Bool { drawnGmailColors.isColored }
}

// MARK: - Database

/// Shared by design: SyncEngine actors, the MainActor store and background
/// maintenance all reach the same pool. `dbPool` is itself thread-safe and the
/// pool lifecycle is guarded by `closeLock`.
final class AppDatabase: @unchecked Sendable {
    /// Not `try!`: a failed `try!` prints the error's full description (GRDB
    /// SQL text, file paths with the user name) to stderr and into the crash
    /// report. Log the category, then stop with a fixed message.
    static let shared: AppDatabase = {
        do {
            return try AppDatabase()
        } catch {
            NSLog("DreaMail: mail cache could not be opened: %@", DiagnosticLog.describe(error))
            fatalError("DreaMail: mail cache could not be opened")
        }
    }()
    // A pool (WAL), not a serial queue: concurrent readers (e.g. the live
    // search dropdown's per-keystroke FTS lookup) run on their own snapshot
    // connections instead of queuing behind a sync-engine write transaction.
    let dbPool: DatabasePool
    private enum Phase { case open, shuttingDown, closed }
    private var phase: Phase = .open
    private let closeLock = NSLock()
    /// On-disk location, kept so the WAL sidecar can be sized without asking
    /// SQLite (see `checkpointIfNeeded`).
    private let path: String
    /// What this launch may do with the cache. Anything but `.writable`
    /// means a legacy plaintext file waits for its one-time encryption
    /// (another instance holds it, or the conversion was busy): the pool is
    /// then read-only — SQLite refuses every write — so no new mail is stored
    /// unencrypted. The next launch retries the conversion and, once it
    /// succeeds, opens the encrypted file writable as usual. Fixed for the
    /// life of the process.
    let storageState: StorageState
    var allowsWrites: Bool { storageState.allowsWrites }

    /// Application Support directory that holds `mail.sqlite` (and discovery
    /// files such as `mcp.json`).
    var directoryURL: URL {
        URL(fileURLWithPath: path).deletingLastPathComponent()
    }

    convenience init() throws {
        let root = try FileManager.default.url(for: .applicationSupportDirectory,
                                               in: .userDomainMask, appropriateFor: nil, create: true)
        let environment = ProcessInfo.processInfo.environment
        let isUITest = environment["DREAMAIL_UI_TEST"] == "1"
        let isDeveloperDemo = environment["DREAMAIL_DEMO"] == "1"
        let dir = AppDatabase.storageDirectory(
            root: root,
            isUITest: isUITest,
            isDeveloperDemo: isDeveloperDemo
        )
        // UI automation gets a dedicated, disposable database. A developer's
        // signed-in Debug mailbox is never inspected, seeded, or removed.
        // Wiped only in the UI-test build (its own container); the variable
        // on any other build removes nothing.
        if UITestIdentity.allowsStateReset(environment: environment,
                                           bundleIdentifier: Bundle.main.bundleIdentifier),
           FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Real mail is encrypted with a Keychain-held key. The fictional demo
        // uses a fixed non-secret fixture key so an ad-hoc source build never
        // asks for Keychain access (and can be rebuilt freely).
        try self.init(path: dir.appendingPathComponent("mail.sqlite").path,
                      key: try AppDatabase.databaseKey(),
                      allowConversion: !AppDatabase.anotherInstanceIsRunning())
        // Writable means migrated, v64 included.
        if NotificationContent.retiresLegacySwitch(
            isRealMailbox: !isUITest && !isDeveloperDemo, migrated: allowsWrites) {
            NotificationContent.retireLegacySwitch(.standard)
        }
    }

    /// When the maintenance that keeps deleted content out of the files
    /// runs (see `scheduleScrub`). The tests inject their own.
    struct MaintenanceTiming {
        /// From a committed deletion (or the open) to the scrub of the log.
        var scrubDelay: TimeInterval = 5
        /// A log not truncated for this long is truncated at the next
        /// post-sync check even without a deletion: an update's earlier page
        /// images (text cleared from a draft) are in it too.
        var staleLogInterval: TimeInterval = 300
        /// Busy scrubs after which the next one waits for the readers
        /// (a barrier) instead of trying again behind them.
        var retriesBeforeBarrier = 3
        /// Longest wait between busy retries.
        var maxRetryDelay: TimeInterval = 60

        static let standard = MaintenanceTiming()
    }

    private let timing: MaintenanceTiming
    /// For `encryptSetAsideIfPlaintext`. The pool's connections hold it too.
    private let key: String

    /// Opens the cache at `path`. Visible to the hostless tests, which
    /// drive it with fixture files and keys instead of the Keychain.
    ///
    /// - Parameter beforeSwap: Test seam passed to `prepareDatabaseFile`.
    init(path: String, key: String, allowConversion: Bool,
         timing: MaintenanceTiming = .standard,
         beforeSwap: (String) throws -> Void = { _ in }) throws {
        self.path = path
        self.timing = timing
        self.key = key
        // Runs on the main thread at launch (`AppDatabase.shared`), before
        // the pool opens and before migrations. Usually one cheap probe; the
        // one-time plaintext or passphrase→raw-key conversion copies the whole
        // file (a few seconds for a ~400 MB mailbox), exactly once.
        let scheme = try Self.prepareDatabaseFile(
            path: path, key: key, allowConversion: allowConversion, beforeSwap: beforeSwap)
        do {
            let pool = try Self.openAndMigrate(path: path, key: key, scheme: scheme)
            dbPool = pool
            storageState = Self.initialStorageState(scheme: scheme, pool: pool)
            if storageState != .writable {
                NSLog("DreaMail: mail cache still plaintext; opened read-only (%@)",
                      "\(storageState)")
            }
        } catch where !Self.isTransientOpenError(error) {
            // The cache can't be opened — wrong key (keychain item lost or
            // rotated, e.g. a backup restore) or a corrupt file. Mail resyncs
            // from Gmail, so set it aside and start fresh instead of crashing
            // at launch; what only lived here (drafts, scheduled sends, queued
            // edits) stays in the set-aside copy. The fresh file is raw-keyed.
            // Transient failures (disk full, I/O, busy) are excluded: they say
            // nothing about the file, and wiping a healthy 400 MB cache for
            // them would be worse than failing this launch. Everything else,
            // including a migration that throws, still resets.
            NSLog("DreaMail: mail cache unreadable (%@); resetting", DiagnosticLog.describe(error))
            try Self.setAsideUnreadable(path: path)
            dbPool = try Self.openAndMigrate(path: path, key: key, scheme: .raw)
            storageState = .writable
        }
        // Read-only (plaintext awaiting encryption): nothing can be deleted,
        // and maintenance must not write to the file.
        if storageState.allowsWrites {
            dbPool.add(
                transactionObserver: DeletionObserver { [weak self] in self?.scheduleScrub() },
                extent: .databaseLifetime)
            // A crash, a force-quit or a busy quit checkpoint can leave
            // pre-delete page images in the log; nothing else would truncate
            // it before the next deletion, 16 MiB or a clean quit.
            scheduleScrub()
            scheduleStaleLogCheck()
        }
    }

    /// A read-only plaintext file is only worth showing when its schema is
    /// what this build reads. Migrations cannot run on it (they would
    /// write), so a file a migration behind would fail most queries and
    /// look like an empty mailbox.
    private static func initialStorageState(scheme: KeyScheme, pool: DatabasePool) -> StorageState {
        guard !scheme.allowsWrites else { return .writable }
        let current = (try? pool.read { db in try migrator.hasCompletedMigrations(db) }) ?? false
        return current ? .readOnly : .encryptionRequired
    }

    static func storageDirectory(
        root: URL,
        isUITest: Bool,
        isDeveloperDemo: Bool = false
    ) -> URL {
        let name: String
        if isUITest {
            name = "DreaMailUITests"
        } else if isDeveloperDemo {
            name = "DreaMailDemo"
        } else {
            name = "DreaMail"
        }
        return root.appendingPathComponent(name, isDirectory: true)
    }

    /// Abort in-flight statements so cancelled tasks can finish promptly
    /// during termination (long full-table scans like contacts rebuild).
    /// No-ops after a successful `close()` (interrupt on a closed pool can
    /// crash). Still runs after a *failed* close so we can unblock live
    /// statements and retry.
    func interrupt() {
        closeLock.lock()
        defer { closeLock.unlock() }
        guard phase != .closed else { return }
        dbPool.interrupt()
    }

    /// Mark that process termination has begun. Maintenance entry points
    /// refuse new work once this is set; call from `MailStore.executeTermination`
    /// before cancelling tracked tasks.
    func beginShutdown() {
        closeLock.lock()
        if phase == .open { phase = .shuttingDown }
        closeLock.unlock()
    }

    /// Close the pool once, after tracked background tasks have been cancelled
    /// and awaited. Must run before process exit so SQLCipher's atexit teardown
    /// (`sqlcipher_extra_shutdown`) does not race live reader connections.
    ///
    /// A busy pool stays eligible for interrupt and retry until close succeeds.
    func close() {
        closeLock.lock()
        defer { closeLock.unlock() }
        guard phase != .closed else { return }
        do {
            try dbPool.close()
            phase = .closed
        } catch {
            NSLog("DreaMail: dbPool.close failed: %@", DiagnosticLog.describe(error))
        }
    }

    /// Page cache, in kibibytes, expressed the way SQLite wants it (negative
    /// means KiB rather than a page count, so it stays correct if page_size
    /// ever changes).
    ///
    /// The default is ~2 MB, which is far too small in front of a mailbox
    /// cache that reaches hundreds of megabytes. Under SQLCipher every cache
    /// miss is not just a disk read but an AES decrypt plus an HMAC verify of
    /// the page, so the cache buys much more here than it would on a plain
    /// SQLite file.
    ///
    /// This is **per connection**, and `DatabasePool` opens one writer plus up
    /// to `maximumReaderCount` readers (5 by default) — so the ceiling is
    /// ~6× this number, not this number. SQLite grows the cache lazily to the
    /// limit, and a reader serving one list query touches nowhere near that
    /// many distinct pages, but the bound is what has to be defensible. 32 MB
    /// is 16× the default and keeps the worst case under 200 MB.
    static let pageCacheKiB = 32_768

    /// Opens the pool the app runs on. For `.plaintext` (encryption deferred)
    /// the pool is read-only and migrations are skipped: they would write,
    /// and the unencrypted file must not change until it is encrypted.
    /// Visible to the hostless tests, which open fixtures through it.
    static func openAndMigrate(
        path: String, key: String, scheme: KeyScheme
    ) throws -> DatabasePool {
        let config = connectionConfiguration(
            keyString: scheme.keyString(for: key),
            // Fail closed (F-02): enforced by SQLite on every connection, so
            // no caller can write plaintext mail by forgetting to check a flag.
            readonly: !scheme.allowsWrites)
        let pool = try DatabasePool(path: path, configuration: config)
        if scheme.allowsWrites {
            try migrator.migrate(pool)
            // Restores the index's secure-delete if anything left it off
            // (see SearchIndexDeletes). A read when it is on, as it should be.
            try pool.write { db in try SearchIndexDeletes.ensureSecureDelete(db) }
        }
        return pool
    }

    /// The configuration of every connection the app's pool opens, writer
    /// and readers alike: `prepareDatabase` runs on each new connection, so
    /// a per-connection setting made here cannot be forgotten on one.
    /// Visible to the hostless tests, which open unkeyed files with exactly
    /// this configuration to inspect what reaches the disk.
    static func connectionConfiguration(keyString: String?, readonly: Bool) -> Configuration {
        var config = Configuration()
        config.readonly = readonly
        config.prepareDatabase { db in
            if let keyString {
                try db.usePassphrase(keyString)
            }
            // Must follow the key: SQLCipher rejects most statements
            // on an un-keyed connection.
            // Deleted content is overwritten with zeros in the page, and a
            // freed page is zeroed before it joins the freelist, instead of
            // being only unlinked ("deleted means gone"). SQLCipher already
            // forces this on every keyed connection (`sqlcipherCodecAttach`
            // calls `sqlite3BtreeSecureDelete(…, 1)` in 4.7.0); saying it
            // here keeps it on if that ever changes, and on the unkeyed
            // connections a deferred plaintext cache is read through. A
            // connection setting: it writes nothing, so it is safe read-only.
            try db.execute(sql: "PRAGMA secure_delete = ON")
            try db.execute(sql: "PRAGMA cache_size = -\(pageCacheKiB)")
            // Sorts and temp b-trees (ORDER BY over the thread list, FTS
            // ranking) stay in memory instead of spilling to a temp file that
            // SQLCipher would have to encrypt on the way out.
            try db.execute(sql: "PRAGMA temp_store = MEMORY")
            // DatabasePool runs in WAL mode, where NORMAL is the documented
            // safe setting: a commit only appends to the WAL, and the fsync
            // moves to checkpoint time. A power loss can drop the last few
            // commits but never corrupts the file. The default (FULL) fsyncs
            // the WAL on every commit, which is most of the cost of the many
            // small sync write transactions. A crash loses only a suffix of
            // commits, in order, and SyncEngine commits historyId after the
            // rows it covers — so a lost suffix rolls historyId back with
            // those rows and the next pass re-fetches them from Gmail.
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
        }
        return config
    }

    // MARK: - WAL and file health

    /// One-time full `VACUUM`, then `auto_vacuum = INCREMENTAL` from here on.
    ///
    /// Migration v24 moved every message body out of the `message` row and
    /// blanked the old columns. That frees an enormous number of pages inside
    /// the file without shrinking it — on a real mailbox the file stayed at
    /// its pre-migration size, mostly free pages, which spreads live rows
    /// across far more pages than they need and costs an extra decrypt on
    /// every straddling read.
    ///
    /// `VACUUM` rewrites the file compactly. It is expensive (it copies the
    /// whole database) so it runs only when the file is not already in
    /// INCREMENTAL mode; afterwards incremental auto-vacuum keeps the file
    /// from re-bloating without ever needing another full pass.
    ///
    /// Gated on `PRAGMA auto_vacuum` (2 = INCREMENTAL) rather than a
    /// UserDefaults marker: `storageDirectory()` selects among DreaMail /
    /// DreaMailDemo / DreaMailUITests, which share one defaults domain in a
    /// given bundle. A side-channel marker set after vacuuming a tiny demo
    /// fixture would permanently skip the real mailbox — and after
    /// `setAsideUnreadable` replaces a corrupt file, the new file would
    /// inherit the old marker with `auto_vacuum` still NONE, making
    /// `incremental_vacuum` in `checkpoint()` a permanent no-op. The database
    /// header cannot desynchronize from the file it describes.
    ///
    /// Deliberately *not* part of opening the pool: on a large mailbox this
    /// takes tens of seconds, and on the open path that would be tens of
    /// seconds of launch with no window on screen. Call it from a background
    /// task once the app is up (`MailStore.runDeferredStartupWork`).
    func reclaimSpaceIfNeeded() {
        closeLock.lock()
        let blocked = phase != .open || !allowsWrites
        closeLock.unlock()
        guard !blocked else { return }
        do {
            // 0 = NONE, 1 = FULL, 2 = INCREMENTAL (SQLite).
            let mode = try dbPool.read { db in
                try Int.fetchOne(db, sql: "PRAGMA auto_vacuum") ?? 0
            }
            guard mode != 2 else { return }
            try dbPool.writeWithoutTransaction { db in
                // auto_vacuum only takes effect for a database that is
                // vacuumed after the mode is set, so order matters here.
                try db.execute(sql: "PRAGMA auto_vacuum = INCREMENTAL")
                try db.execute(sql: "VACUUM")
            }
        } catch {
            // Not fatal: a failed vacuum (no disk headroom, busy file, or an
            // interrupt during termination) leaves a working — merely larger
            // — database. Leave auto_vacuum non-INCREMENTAL so a later launch
            // retries from the file's own state.
            NSLog("DreaMail: vacuum failed: %@", DiagnosticLog.describe(error))
        }
    }

    /// Byte size of the write-ahead log, or 0 when there is none.
    var walSizeBytes: Int {
        let attributes = try? FileManager.default
            .attributesOfItem(atPath: path + "-wal")
        return (attributes?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// WAL past which a checkpoint is worth its cost. Small enough that the
    /// log never becomes a drag on reads, large enough that a steady sync
    /// isn't truncating the file every pass.
    static let checkpointThresholdBytes = 16 << 20   // 16 MiB

    /// Checkpoint only when the log has actually grown. Called after sync —
    /// cheap (a `stat`) in the common case where the WAL is already small, so
    /// it needs no timer of its own.
    func checkpointIfNeeded() {
        closeLock.lock()
        let blocked = phase != .open || !allowsWrites
        closeLock.unlock()
        guard !blocked else { return }
        guard Self.checkpointIsDue(walBytes: walSizeBytes,
                                   sinceLastTruncation: Date().timeIntervalSince(lastTruncation),
                                   staleAfter: timing.staleLogInterval) else { return }
        checkpoint()
    }

    /// A large log, or any log not truncated for `staleAfter`: an updated
    /// row's earlier page images stay in it until a truncation, and updates
    /// do not schedule a scrub (they come with every sync write). Watching
    /// updates of the content tables instead would checkpoint after every
    /// draft autosave; this costs one `stat` per sync pass and at most one
    /// small checkpoint per interval. Pure, for the tests.
    static func checkpointIsDue(walBytes: Int, sinceLastTruncation: TimeInterval,
                                staleAfter: TimeInterval) -> Bool {
        walBytes >= checkpointThresholdBytes
            || (walBytes > 0 && sinceLastTruncation >= staleAfter)
    }

    /// When the log was last truncated (or the pool opened), under scrubLock.
    private var lastTruncationStorage = Date()
    private var lastTruncation: Date {
        scrubLock.lock()
        defer { scrubLock.unlock() }
        return lastTruncationStorage
    }

    /// `checkpointIfNeeded` for callers on the main actor. The checkpoint
    /// itself is a blocking write; it must not run there.
    func checkpointIfNeededOffMain() async {
        await Task.detached(priority: .utility) { [self] in
            checkpointIfNeeded()
        }.value
    }

    /// The deferred one-time maintenance (`encryptSetAsideIfPlaintext`,
    /// `rebuildSearchIndexIfPending`, then `reclaimSpaceIfNeeded`) for
    /// callers on the main actor.
    func reclaimSpaceOffMain() async {
        await Task.detached(priority: .background) { [self] in
            encryptSetAsideIfPlaintext()
            rebuildSearchIndexIfPending()
            reclaimSpaceIfNeeded()
        }.value
    }

    /// The one-time rebuild of the full-text index that migration v49 asks
    /// for: it clears the terms that deletes made before secure-delete left
    /// in older segments. Deferred like the VACUUM above, for the same
    /// reason: at about 0.1 ms per message it would be seconds of launch
    /// with no window on a large mailbox. The rebuild and the removal of the
    /// request commit together, so an interrupted one runs again next time.
    func rebuildSearchIndexIfPending() {
        closeLock.lock()
        let blocked = phase != .open || !allowsWrites
        closeLock.unlock()
        guard !blocked else { return }
        do {
            try dbPool.write { db in
                try SearchIndexDeletes.rebuildIfPending(db)
            }
        } catch {
            // Not fatal: the request stays, and the next launch retries.
            NSLog("DreaMail: search index rebuild failed: %@", DiagnosticLog.describe(error))
        }
    }

    /// Checkpoint the write-ahead log and truncate it back to nothing.
    ///
    /// SQLite's passive auto-checkpoint only copies pages the readers have
    /// moved past, and it never shrinks the file. With a pool that keeps
    /// reader connections alive and a sync that reads continuously, the WAL
    /// can grow without bound — on a real mailbox it reached the same size as
    /// the database itself and survived app exit, so every launch paid WAL
    /// recovery and every read resolved pages through a huge WAL index.
    ///
    /// `TRUNCATE` blocks until it can checkpoint everything, so this is only
    /// called when nothing else should be running: at idle and on the way out.
    ///
    /// - Parameters:
    ///   - force: Allow the final checkpoint during shutdown, after the
    ///     tracked tasks finish and before the pool closes.
    ///   - waitForReaders: Run behind a barrier: wait for the readers in
    ///     flight and hold new ones off until the log is truncated, so a
    ///     steady stream of reads cannot keep it from completing.
    /// - Returns: True when the log was checkpointed in full and truncated.
    @discardableResult
    func checkpoint(force: Bool = false, waitForReaders: Bool = false) -> Bool {
        // Check-then-act deliberately releases closeLock before the write.
        // Holding closeLock across the write would deadlock against
        // interrupt(), which also acquires closeLock — a lock-holding
        // VACUUM/checkpoint would hang forever if quit interrupted mid-write.
        // The microsecond window where a maintenance write can straddle
        // close() is knowingly accepted.
        closeLock.lock()
        let current = phase
        closeLock.unlock()
        guard current != .closed, force || current == .open else { return false }
        // A read-only (still plaintext) cache has nothing to checkpoint.
        guard allowsWrites else { return false }
        do {
            let fold = { (db: Database) in
                try Self.foldAndTruncateLog(db, freePageLimit: Self.freePagesPerCheckpoint)
            }
            let truncated = waitForReaders
                ? try dbPool.barrierWriteWithoutTransaction(fold)
                : try dbPool.writeWithoutTransaction(fold)
            if truncated {
                scrubLock.lock()
                lastTruncationStorage = Date()
                scrubLock.unlock()
            }
            return truncated
        } catch {
            // A checkpoint that loses a race with a reader is normal and
            // harmless — the next idle pass gets it.
            NSLog("DreaMail: wal checkpoint failed: %@", DiagnosticLog.describe(error))
            return false
        }
    }

    /// Free pages released per routine checkpoint (4 MB at the default page
    /// size), so an idle pass never turns into a long stall.
    static let freePagesPerCheckpoint = 1000

    /// The body of `checkpoint`, on a connection the caller already holds.
    /// Visible to the hostless tests, which run it on unkeyed files.
    ///
    /// Freed pages are already zeroed (`secure_delete`), so releasing them
    /// only shrinks the file: a bounded batch per call is enough, and keeps a
    /// large deletion from holding the writer.
    ///
    /// - Parameter freePageLimit: Pages to release from the freelist.
    /// - Returns: True when every WAL frame reached the database file and the
    ///   log was truncated to zero bytes. False when a reader still needed
    ///   part of the log (SQLite reports that as a row, not an error).
    static func foldAndTruncateLog(_ db: Database, freePageLimit: Int) throws -> Bool {
        // Order matters: `incremental_vacuum` is itself a write, so running
        // it after the truncate would immediately re-grow the log we just
        // emptied. Freeing first lets the checkpoint fold those pages in
        // too, and the WAL ends at zero.
        try db.execute(sql: "PRAGMA incremental_vacuum(\(freePageLimit))")
        let result = try Row.fetchOne(db, sql: "PRAGMA wal_checkpoint(TRUNCATE)")
        let busy: Int = result?[0] ?? 1
        return busy == 0
    }

    // MARK: Scrub after a deletion

    /// Pending scrub state, guarded by `scrubLock`.
    private let scrubLock = NSLock()
    private var scrubScheduled = false
    private var scrubRetries = 0

    /// Receives the messages deleted since the last scrub, so the app can
    /// remove what it keeps of them outside the database (attachment
    /// copies, delivered notifications). Set by the app at launch; while it
    /// is nil the queue (`DeletedMessageResidue`) waits.
    var deletedMessageHandler: ((DeletedMessageResidue.Removal) -> Void)? {
        get { scrubLock.lock(); defer { scrubLock.unlock() }; return handlerStorage }
        set { scrubLock.lock(); handlerStorage = newValue; scrubLock.unlock() }
    }
    private var handlerStorage: ((DeletedMessageResidue.Removal) -> Void)?

    /// True while a scrub is scheduled. For the tests.
    var scrubIsPending: Bool {
        scrubLock.lock()
        defer { scrubLock.unlock() }
        return scrubScheduled
    }

    /// Called after every committed transaction that deleted a row
    /// (`DeletionObserver`). `secure_delete` zeroes the deleted content in
    /// the page, but the page images from before the delete stay in the
    /// write-ahead log until a checkpoint copies the zeroed pages back and
    /// truncates the log. Left to the size threshold (16 MiB) or to quit,
    /// that can take days; so a truncating checkpoint runs `scrubDelay`
    /// after the first delete, folding in every delete made meanwhile.
    /// Cheap when the log is small, which it is at that point.
    func scheduleScrub() {
        scrubLock.lock()
        defer { scrubLock.unlock() }
        guard !scrubScheduled else { return }
        scrubScheduled = true
        enqueueScrub(after: timing.scrubDelay)
    }

    private func enqueueScrub(after delay: TimeInterval) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.runScheduledScrub()
        }
    }

    /// Runs the scrub now. Called when the scheduled delay elapses; the
    /// tests call it directly instead of waiting.
    func runScheduledScrub() {
        // Cleared before the checkpoint: a delete committed while it runs
        // schedules the next one.
        scrubLock.lock()
        scrubScheduled = false
        let barrier = scrubRetries >= timing.retriesBeforeBarrier
        scrubLock.unlock()
        drainDeletedMessages()
        let truncated = checkpoint(waitForReaders: barrier)
        closeLock.lock()
        let open = phase == .open
        closeLock.unlock()
        scrubLock.lock()
        defer { scrubLock.unlock() }
        guard !truncated, open else {
            scrubRetries = 0
            return
        }
        // A reader still needed part of the log. Try again, backing off;
        // after `retriesBeforeBarrier` the next try waits for the readers.
        guard !scrubScheduled else { return }
        scrubScheduled = true
        scrubRetries += 1
        let backoff = timing.scrubDelay * pow(2, Double(min(scrubRetries, 6)))
        enqueueScrub(after: min(backoff, timing.maxRetryDelay))
    }

    /// Hands what the queued deletions left outside the database to
    /// `deletedMessageHandler`, then forgets the queue. In that order: a
    /// crash in between repeats the removal (harmless) instead of losing it.
    /// Only what is really gone is handed over (`DeletedMessageResidue.removal`).
    ///
    /// - Parameter force: Also during shutdown, before the final checkpoint
    ///   (the quit path), so a deletion just before quitting does not leave
    ///   its copies until the next launch.
    func drainDeletedMessages(force: Bool = false) {
        closeLock.lock()
        let current = phase
        closeLock.unlock()
        guard current != .closed, force || current == .open else { return }
        guard allowsWrites, let handler = deletedMessageHandler else { return }
        do {
            while true {
                let (items, removal) = try dbPool.read { db in
                    let items = try DeletedMessageResidue.pending(db)
                    return (items, try DeletedMessageResidue.removal(db, for: items))
                }
                guard !items.isEmpty else { return }
                if !removal.isEmpty { handler(removal) }
                try dbPool.write { db in try DeletedMessageResidue.forget(db, items) }
                if items.count < DeletedMessageResidue.batchSize { return }
            }
        } catch {
            // The queue stays; the next scrub retries.
        }
    }

    /// Checks the log every `staleLogInterval` even without a sync pass
    /// (offline, or no account), so an updated row's earlier page images do
    /// not wait for a deletion or quit. Stops once the pool shuts down.
    private func scheduleStaleLogCheck() {
        let interval = timing.staleLogInterval
        guard interval > 0 else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + interval) { [weak self] in
            guard let self else { return }
            self.closeLock.lock()
            let open = self.phase == .open
            self.closeLock.unlock()
            guard open else { return }
            self.checkpointIfNeeded()
            self.scheduleStaleLogCheck()
        }
    }

    /// Moves an unreadable database out of the way (kept as .unreadable for
    /// post-mortems and for what only lived there: drafts, scheduled sends,
    /// queued edits, snippets), replacing any previous one, along with its
    /// WAL sidecars. A plaintext one is encrypted later, off the launch path
    /// (`encryptSetAsideIfPlaintext`).
    private static func setAsideUnreadable(path: String) throws {
        let fm = FileManager.default
        let aside = path + ".unreadable"
        try? fm.removeItem(atPath: aside)
        try? fm.removeItem(atPath: aside + salvageFailedSuffix)
        try fm.moveItem(atPath: path, toPath: aside)
        for sidecar in ["-wal", "-shm"] {
            try? fm.removeItem(atPath: path + sidecar)
        }
    }

    /// Marks a plaintext `.unreadable` whose copy failed, so it is tried
    /// once, not at every launch. Removed with the file it describes.
    static let salvageFailedSuffix = ".salvage-failed"

    /// Encrypts a plaintext `.unreadable` (a damaged pre-encryption cache
    /// set aside by the reset path, now or by an earlier build): every table
    /// is copied into an encrypted file that replaces it (`salvagePlaintext`).
    /// When the copy cannot be made complete, the plaintext is kept as it
    /// was, because it may be the only copy of the user's drafts, and the
    /// attempt is recorded so it is not repeated. Part of the deferred
    /// startup work: it copies the whole file. The file is never opened by a
    /// running instance, so this is safe while another one runs.
    func encryptSetAsideIfPlaintext() {
        closeLock.lock()
        let open = phase == .open
        closeLock.unlock()
        guard open else { return }
        let fm = FileManager.default
        let aside = path + ".unreadable"
        let failed = aside + Self.salvageFailedSuffix
        guard Self.isPlaintext(aside), !fm.fileExists(atPath: failed) else { return }
        let tmp = aside + ".encrypting"
        guard Self.salvagePlaintext(from: aside, into: tmp, key: key) else {
            fm.createFile(atPath: failed, contents: nil)
            return
        }
        for sidecar in ["-wal", "-shm"] {
            try? fm.removeItem(atPath: aside + sidecar)
        }
        // rename(2) replaces the plaintext in one step.
        if rename(tmp, aside) != 0 {
            try? fm.removeItem(atPath: tmp)
        }
    }

    /// Copies every table of the plaintext file `source` into a new
    /// raw-keyed file `target`, and reports whether the copy is complete.
    /// The source is opened read-only, so nothing (not even WAL recovery)
    /// changes it. Complete means: the source passes `quick_check`, it has
    /// at least one table, and every table has as many rows in the copy as
    /// in the source. Otherwise `target` is removed. Rows only, no indexes or
    /// triggers: this is a copy to recover from, not a cache to open.
    /// Full-text tables are skipped (their content is in `message`); their
    /// shadow tables are plain tables and come along. Visible to the tests.
    static func salvagePlaintext(from source: String, into target: String, key: String) -> Bool {
        let fm = FileManager.default
        func discard() {
            for suffix in ["", "-journal", "-wal", "-shm"] {
                try? fm.removeItem(atPath: target + suffix)
            }
        }
        discard()
        do {
            var readOnly = Configuration()
            readOnly.readonly = true
            let plain = try DatabaseQueue(path: source, configuration: readOnly)
            defer { try? plain.close() }
            let tables: [(name: String, columns: [String], rows: Int)] = try plain.read { db in
                guard try String.fetchOne(db, sql: "PRAGMA quick_check") == "ok" else {
                    throw RekeyError.verificationFailed("quick_check")
                }
                return try Row.fetchAll(db, sql: """
                    SELECT name, sql FROM sqlite_master
                    WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
                    """).compactMap { table in
                    let name: String = table["name"]
                    let sql = (table["sql"] as String?) ?? ""
                    if sql.uppercased().hasPrefix("CREATE VIRTUAL") { return nil }
                    let columns = try Row.fetchAll(db, sql: "PRAGMA table_info(\(quotedIdentifier(name)))")
                        .map { $0["name"] as String }
                    let rows = try Int.fetchOne(
                        db, sql: "SELECT count(*) FROM \(quotedIdentifier(name))") ?? 0
                    return (name, columns, rows)
                }
            }
            guard !tables.isEmpty else { throw RekeyError.verificationFailed("empty") }

            var keyed = Configuration()
            let rawKey = rawKeyLiteral(key)
            keyed.prepareDatabase { db in try db.usePassphrase(rawKey) }
            let copy = try DatabaseQueue(path: target, configuration: keyed)
            defer { try? copy.close() }
            try copy.inTransaction { cdb in
                for table in tables {
                    let name = quotedIdentifier(table.name)
                    let columns = table.columns.map(quotedIdentifier).joined(separator: ", ")
                    try cdb.execute(sql: "CREATE TABLE \(name) (\(columns))")
                    let marks = Array(repeating: "?", count: table.columns.count).joined(separator: ", ")
                    let insert = try cdb.makeStatement(sql: "INSERT INTO \(name) VALUES (\(marks))")
                    try plain.read { db in
                        let rows = try Row.fetchCursor(db, sql: "SELECT * FROM \(name)")
                        while let row = try rows.next() {
                            try insert.execute(arguments: StatementArguments(Array(row.databaseValues)))
                        }
                    }
                }
                return .commit
            }
            let complete = try copy.read { db in
                try tables.allSatisfy { table in
                    try Int.fetchOne(db, sql: "SELECT count(*) FROM \(quotedIdentifier(table.name))")
                        == table.rows
                }
            }
            guard complete else { throw RekeyError.verificationFailed("row count") }
            return true
        } catch {
            discard()
            return false
        }
    }

    /// `name` as an SQL identifier. Names here come from a file's own
    /// schema, never from anything the user typed.
    private static func quotedIdentifier(_ name: String) -> String {
        "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// The launch opens a fictional mailbox (demo or UI test, the same
    /// flags as `storageDirectory`), not the real one. Its rows list none of
    /// the real accounts or keys, while the defaults domain, Keychain and
    /// attachment folders may still be the real app's (`make demo` runs the
    /// Debug app): nothing may be deleted or rewritten for being absent from
    /// it. Pure and visible to the hostless test target.
    static func isFixtureMailbox(environment: [String: String]) -> Bool {
        environment["DREAMAIL_DEMO"] == "1"
            || environment["DREAMAIL_UI_TEST"] == "1"
    }

    /// True for disposable, non-secret databases that must not touch a
    /// developer's Keychain. Pure and visible to the hostless test target.
    static func usesFixtureDatabaseKey(environment: [String: String]) -> Bool {
        isFixtureMailbox(environment: environment)
    }

    /// Random 256-bit key, hex-encoded, generated once and kept in the Keychain.
    /// Demo/UI-test mail is fictional, so it deliberately uses a fixed key and
    /// avoids creating a Keychain item under an unstable ad-hoc signature.
    private static func databaseKey() throws -> String {
        if usesFixtureDatabaseKey(environment: ProcessInfo.processInfo.environment) {
            return String(repeating: "00", count: 32)
        }
        return try Keychain.existingOrCreate(from: Keychain.read("db.key")) {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(
                kSecRandomDefault, bytes.count, &bytes
            ) == errSecSuccess else {
                throw KeychainError.status(errSecParam)
            }
            let key = bytes.map { String(format: "%02x", $0) }.joined()
            try Keychain.set(key, forKey: "db.key")
            return key
        }
    }

    /// A plaintext SQLite file starts with the magic "SQLite format 3\0";
    /// an SQLCipher file starts with a random salt.
    static func isPlaintext(_ path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path),
              let magic = try? handle.read(upToCount: 16) else { return false }
        try? handle.close()
        return magic.elementsEqual("SQLite format 3\u{0}".utf8)
    }

    // MARK: - Keying

    /// How a database file is keyed.
    ///
    /// The Keychain key is already 32 random bytes, so handing it to SQLCipher
    /// as a *passphrase* made every connection (writer and each pool reader,
    /// including the synchronous main-thread reads at launch) run PBKDF2-
    /// HMAC-SHA512 with 256,000 iterations to "stretch" a key that has full
    /// entropy already. SQLCipher's raw-key form, `x'<64 hex>'`, uses the
    /// bytes directly as the encryption key (salt still read from the file)
    /// and skips that derivation entirely.
    ///
    /// `.passphrase` survives only for files keyed before this change, and
    /// only as a fallback when the one-time conversion fails.
    enum KeyScheme: Equatable {
        case raw
        case passphrase
        /// Pre-encryption file whose conversion was deferred this launch.
        /// Opened read-only (see `allowsWrites`), never written.
        case plaintext

        /// Whether a pool opened with this scheme may write. Only encrypted
        /// files are writable: new mail never lands in a plaintext file.
        var allowsWrites: Bool { self != .plaintext }

        /// The string handed to `sqlite3_key` (via GRDB's `usePassphrase`),
        /// or nil for an unencrypted file.
        func keyString(for hexKey: String) -> String? {
            switch self {
            case .raw: return AppDatabase.rawKeyLiteral(hexKey)
            case .passphrase: return hexKey
            case .plaintext: return nil
            }
        }
    }

    /// How far this launch may use the cache (F-02). Pure, so the hostless
    /// tests pin the policy and the copy the app shows for it.
    enum StorageState: Equatable {
        /// Encrypted (or freshly created): the normal case.
        case writable
        /// Plaintext awaiting encryption, schema current: mail is readable,
        /// every local write is refused.
        case readOnly
        /// Plaintext awaiting encryption whose schema is behind this build.
        /// It cannot be migrated without writing it, and the current queries
        /// cannot read it, so the app shows no mailbox at all.
        case encryptionRequired

        var allowsWrites: Bool { self == .writable }
        /// False when presenting the mailbox would show an empty or broken
        /// inbox instead of the user's mail.
        var showsMailbox: Bool { self != .encryptionRequired }

        /// Persistent indicator. Not an error banner: nothing dismisses it
        /// and no later error replaces it while the state lasts.
        var statusMessage: String? {
            switch self {
            case .writable:
                return nil
            case .readOnly:
                return "Your mail cache isn't encrypted yet, so DreaMail is read-only: "
                    + "sync, scheduled sends, queued edits and Outbox drafts are paused, "
                    + "and changes aren't saved. Quit any other copy of DreaMail, "
                    + "then reopen DreaMail to finish encrypting."
            case .encryptionRequired:
                return "DreaMail has to encrypt its mail cache before it can show your mail. "
                    + "Nothing was synced or changed. Quit any other copy of DreaMail, "
                    + "then reopen DreaMail to finish encrypting."
            }
        }

        /// Shared notice for a local change refused in this state.
        var writeRefusal: String? {
            allowsWrites ? nil
                : "Not saved: DreaMail is read-only until its mail cache is encrypted. "
                    + "Quit any other copy of DreaMail, then reopen it."
        }
    }

    /// SQLCipher raw-key syntax. With exactly 64 hex digits SQLCipher reads
    /// the salt from the file header and uses these 32 bytes as the key, no
    /// KDF. (96 digits would embed the salt too; we want the per-file one.)
    static func rawKeyLiteral(_ hexKey: String) -> String {
        "x'\(hexKey)'"
    }

    /// Failures of the environment, not of the file: retrying later can
    /// succeed, so they must never route a healthy cache into set-aside.
    static func isTransientOpenError(_ error: Error) -> Bool {
        guard let error = error as? DatabaseError else { return false }
        switch error.resultCode {
        case .SQLITE_BUSY, .SQLITE_LOCKED, .SQLITE_FULL, .SQLITE_IOERR,
             .SQLITE_NOMEM, .SQLITE_CANTOPEN, .SQLITE_READONLY, .SQLITE_PERM,
             .SQLITE_PROTOCOL, .SQLITE_INTERRUPT:
            return true
        default:
            return false
        }
    }

    /// Another DreaMail process with this bundle id (and so this container
    /// and file) is running — e.g. the old build still open after an
    /// install. Converting would rename a new file under its open handles,
    /// and everything it wrote afterwards would land in an unlinked inode.
    private static func anotherInstanceIsRunning() -> Bool {
        guard let bundleId = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            .contains { $0.processIdentifier != me && !$0.isTerminated }
    }

    /// Brings the file at `path` to the raw-key scheme where possible and
    /// reports how it must be opened. Must run before any pool or migrator
    /// touches the file, and leaves no connection open behind it.
    ///
    /// - Missing file: nothing to do; SQLite creates it raw-keyed on open.
    /// - Plaintext (pre-encryption builds): encrypted straight to raw key.
    ///   If that is busy, or `allowConversion` is false, the file is left
    ///   untouched and `.plaintext` comes back, which `openAndMigrate` opens
    ///   read-only; the next launch retries.
    /// - Raw-keyed already: one probe, no KDF — the steady state.
    /// - Passphrase-keyed: converted once (see `convertPassphraseToRawKey`).
    ///   If that fails, or `allowConversion` is false (another instance holds
    ///   the file), the original is left untouched and opened with the
    ///   passphrase, so the app still works and the next launch retries.
    /// - Neither key works (lost key, corrupt file): `.raw`, so the caller's
    ///   open fails and its set-aside-and-start-fresh recovery runs.
    /// - A transient probe error (I/O, busy, disk full) is rethrown: it says
    ///   nothing about the key, and must not route a healthy file into the
    ///   caller's reset path.
    ///
    /// Only `mail.sqlite` itself is ever passed here; the `.unreadable`
    /// post-mortem copy and the `.encrypting` / `.rekeying` temporaries are
    /// never probed or converted.
    ///
    /// - Parameter beforeSwap: Test seam, called with the verified temporary
    ///   path right before it replaces the original. Throwing aborts the swap.
    static func prepareDatabaseFile(
        path: String,
        key: String,
        allowConversion: Bool = true,
        beforeSwap: (String) throws -> Void = { _ in }
    ) throws -> KeyScheme {
        guard FileManager.default.fileExists(atPath: path) else { return .raw }
        if isPlaintext(path) {
            guard allowConversion else { return .plaintext }
            do {
                try encryptInPlace(path: path, key: key, beforeSwap: beforeSwap)
            } catch RekeyError.busy {
                NSLog("DreaMail: plaintext cache busy; encryption deferred")
                return .plaintext
            } catch RekeyError.swapFailed(let code) {
                // The encrypted copy was made and verified, and only the
                // rename failed: nothing is wrong with the file. Stay
                // read-only (F-02) and retry next launch, as for busy;
                // `.raw` would send a healthy cache to the reset path.
                NSLog("DreaMail: plaintext cache encryption deferred (rename errno %d)", code)
                return .plaintext
            } catch where !isTransientOpenError(error) {
                // Damaged plaintext file: the raw open fails and resets.
                return .raw
            }
            return .raw
        }
        do {
            try probe(path: path, keyString: rawKeyLiteral(key))
            return .raw
        } catch let error as DatabaseError where error.resultCode == .SQLITE_NOTADB {
            // Wrong key for this file: expected for a passphrase-keyed one.
        } catch where !isTransientOpenError(error) {
            // Raw key read page 1 but the file is damaged further in
            // (SQLCipher reports a failed page HMAC as SQLITE_CORRUPT). Let
            // the caller's open fail and take the reset path.
            return .raw
        }
        do {
            try probe(path: path, keyString: key)
        } catch where !isTransientOpenError(error) {
            return .raw
        }
        guard allowConversion else {
            NSLog("DreaMail: another instance is running; raw-key conversion deferred")
            return .passphrase
        }
        do {
            try convertPassphraseToRawKey(path: path, key: key, beforeSwap: beforeSwap)
            return .raw
        } catch {
            NSLog("DreaMail: raw-key conversion failed (%@); opening with passphrase",
                  DiagnosticLog.describe(error))
            return .passphrase
        }
    }

    /// Opens `path` with `keyString`, reads the schema, and closes. SQLCipher
    /// only decrypts (and HMAC-checks) page 1 on the first read, so a wrong
    /// key surfaces here as `SQLITE_NOTADB`.
    private static func probe(path: String, keyString: String) throws {
        var config = Configuration()
        config.prepareDatabase { db in try db.usePassphrase(keyString) }
        let queue = try DatabaseQueue(path: path, configuration: config)
        defer { try? queue.close() }
        _ = try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_master")
        }
    }

    /// One-time migration: exports the plaintext database into a raw-key
    /// encrypted copy (sqlcipher_export) and swaps it into place.
    private static func encryptInPlace(path: String, key: String,
                                       beforeSwap: (String) throws -> Void) throws {
        let tmp = path + ".encrypting"
        try? FileManager.default.removeItem(atPath: tmp)
        let plain = try DatabaseQueue(path: path)
        // A failed export leaves no partial copy behind.
        var swapped = false
        defer {
            if !swapped {
                for suffix in ["", "-journal", "-wal", "-shm"] {
                    try? FileManager.default.removeItem(atPath: tmp + suffix)
                }
            }
        }
        try plain.inDatabase { db in
            try db.execute(sql: "ATTACH DATABASE ? AS encrypted KEY ?",
                           arguments: [tmp, rawKeyLiteral(key)])
            // Another connection on the WAL (a still-running old build) would
            // keep writing to the file this swap unlinks. Retry next launch.
            let checkpoint = try Row.fetchOne(db, sql: "PRAGMA wal_checkpoint(TRUNCATE)")
            if let busy: Int = checkpoint?[0], busy != 0 {
                throw RekeyError.busy
            }
            // Export does not carry auto_vacuum; set it on the empty target.
            try db.execute(sql: "PRAGMA encrypted.auto_vacuum = INCREMENTAL")
            try db.execute(sql: "SELECT sqlcipher_export('encrypted')")
            try db.execute(sql: "DETACH DATABASE encrypted")
        }
        try plain.close()
        try beforeSwap(tmp)
        for sidecar in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: path + sidecar)
        }
        // rename(2): `path` is always either the old file or the new one.
        guard rename(tmp, path) == 0 else {
            throw RekeyError.swapFailed(errno)
        }
        swapped = true
    }

    /// One-time migration of a passphrase-keyed file to the raw key.
    ///
    /// SQLCipher cannot change the KDF of a file in place (`PRAGMA rekey`
    /// keeps the passphrase semantics), so this exports into a fresh raw-key
    /// file, verifies that copy independently, and only then swaps it in.
    /// Every failure before the rename leaves the original exactly as it was;
    /// the temporary is always cleaned up.
    ///
    /// `sqlcipher_export` copies every table — including GRDB's
    /// `grdb_migrations`, which is what the migrator reads — plus indexes,
    /// triggers and FTS shadow tables. The header's `user_version` is set
    /// explicitly rather than relying on export's version-specific behavior
    /// (unused today — GRDB tracks migrations in its table — but cheap).
    private static func convertPassphraseToRawKey(
        path: String,
        key: String,
        beforeSwap: (String) throws -> Void
    ) throws {
        let fm = FileManager.default
        let tmp = path + ".rekeying"
        func removeTemporary() {
            for suffix in ["", "-journal", "-wal", "-shm"] {
                try? fm.removeItem(atPath: tmp + suffix)
            }
        }
        removeTemporary()
        do {
            var config = Configuration()
            config.prepareDatabase { db in try db.usePassphrase(key) }
            let old = try DatabaseQueue(path: path, configuration: config)
            let expected: (objects: Int, migrations: Int)
            do {
                expected = try old.writeWithoutTransaction { db in
                    // Fold the WAL into the main file first, so the file we
                    // later drop holds everything and no -wal content is
                    // stranded next to a file it no longer belongs to.
                    // A busy checkpoint means another connection still holds
                    // the WAL. Swapping the file under it would strand its
                    // later writes, so give up and retry next launch.
                    let checkpoint = try Row.fetchOne(
                        db, sql: "PRAGMA wal_checkpoint(TRUNCATE)")
                    if let busy: Int = checkpoint?[0], busy != 0 {
                        throw RekeyError.busy
                    }
                    let userVersion = try Int.fetchOne(db, sql: "PRAGMA main.user_version") ?? 0
                    try db.execute(sql: "ATTACH DATABASE ? AS rawkeyed KEY ?",
                                   arguments: [tmp, rawKeyLiteral(key)])
                    // Export does not carry auto_vacuum. Without this the copy
                    // is in NONE mode and reclaimSpaceIfNeeded runs a second
                    // full VACUUM of the file right after this one.
                    try db.execute(sql: "PRAGMA rawkeyed.auto_vacuum = INCREMENTAL")
                    try db.execute(sql: "SELECT sqlcipher_export('rawkeyed')")
                    try db.execute(sql: "PRAGMA rawkeyed.user_version = \(userVersion)")
                    try db.execute(sql: "DETACH DATABASE rawkeyed")
                    return try schemaFingerprint(db)
                }
            } catch {
                try? old.close()
                throw error
            }
            // Closing the last connection also removes the old -wal/-shm.
            try old.close()

            // Verify the copy on its own, with the raw key, before trusting it.
            var rawConfig = Configuration()
            let rawKey = rawKeyLiteral(key)
            rawConfig.prepareDatabase { db in try db.usePassphrase(rawKey) }
            let copy = try DatabaseQueue(path: tmp, configuration: rawConfig)
            let actual: (objects: Int, migrations: Int)
            do {
                actual = try copy.read { db in
                    let check = try String.fetchOne(db, sql: "PRAGMA quick_check")
                    guard check == "ok" else {
                        throw RekeyError.verificationFailed("quick_check: \(check ?? "nil")")
                    }
                    return try schemaFingerprint(db)
                }
            } catch {
                try? copy.close()
                throw error
            }
            try copy.close()
            guard actual == expected else {
                throw RekeyError.verificationFailed(
                    "schema \(actual) != \(expected)")
            }

            try beforeSwap(tmp)
            // The old file was checkpointed and closed cleanly, so any
            // sidecars left now are stale. Drop them *before* the swap: a
            // leftover -wal would otherwise be replayed onto the new file.
            for sidecar in ["-wal", "-shm"] {
                try? fm.removeItem(atPath: path + sidecar)
            }
            // rename(2) replaces the destination atomically: at every instant
            // `path` is either the complete old file or the complete new one.
            guard rename(tmp, path) == 0 else {
                throw RekeyError.swapFailed(errno)
            }
        } catch {
            removeTemporary()
            throw error
        }
        removeTemporary()
    }

    /// Cheap structural comparison between the source and exported copy:
    /// schema object count and applied GRDB migrations. Internal `sqlite_*`
    /// objects are excluded: export does not copy e.g. `sqlite_stat1`, and a
    /// mismatch there would fail every conversion attempt forever.
    private static func schemaFingerprint(_ db: Database) throws -> (objects: Int, migrations: Int) {
        let objects = try Int.fetchOne(db, sql:
            "SELECT count(*) FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'") ?? 0
        let migrations = try db.tableExists("grdb_migrations")
            ? (Int.fetchOne(db, sql: "SELECT count(*) FROM grdb_migrations") ?? 0)
            : 0
        return (objects, migrations)
    }

    enum RekeyError: Error {
        case busy
        case verificationFailed(String)
        case swapFailed(Int32)
    }

    /// Static so tests can migrate an in-memory database.
    static var migrator: DatabaseMigrator { migrator(defaults: .standard) }

    /// `defaults` holds the app-wide notification choice of earlier builds,
    /// which v64 copies onto every existing account.
    static func migrator(defaults: UserDefaults) -> DatabaseMigrator {
        // Read here: migration closures are @Sendable, UserDefaults is not.
        let legacyNotificationDetails = NotificationContent.legacyShowsDetails(defaults: defaults)
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            try db.create(table: "account") { t in
                t.primaryKey("id", .text)
                t.column("displayName", .text).notNull()
                t.column("historyId", .text)
                t.column("lastSyncAt", .datetime)
            }
            try db.create(table: "thread") { t in
                t.primaryKey("id", .text)
                t.column("accountId", .text).notNull().indexed()
                    .references("account", onDelete: .cascade)
                t.column("gmailThreadId", .text).notNull()
                t.column("subject", .text).notNull()
                t.column("snippet", .text).notNull()
                t.column("fromDisplay", .text).notNull()
                t.column("lastDate", .datetime).notNull().indexed()
                t.column("isUnread", .boolean).notNull()
                t.column("isStarred", .boolean).notNull()
                t.column("inInbox", .boolean).notNull().indexed()
                t.column("inTrash", .boolean).notNull()
                t.column("labelIds", .text).notNull()
                t.column("snoozeUntil", .datetime)
            }
            try db.create(table: "message") { t in
                t.primaryKey("id", .text)
                t.column("accountId", .text).notNull().indexed()
                    .references("account", onDelete: .cascade)
                t.column("gmailId", .text).notNull()
                t.column("threadId", .text).notNull().indexed()
                t.column("fromHeader", .text).notNull()
                t.column("toHeader", .text).notNull()
                t.column("ccHeader", .text).notNull()
                t.column("subject", .text).notNull()
                t.column("date", .datetime).notNull()
                t.column("snippet", .text).notNull()
                t.column("bodyText", .text).notNull()
                t.column("bodyHTML", .text)
                t.column("messageIdHeader", .text).notNull()
                t.column("referencesHeader", .text).notNull()
                t.column("labelIds", .text).notNull()
                t.column("isUnread", .boolean).notNull()
            }
            try db.create(table: "label") { t in
                t.primaryKey("id", .text)
                t.column("accountId", .text).notNull().indexed()
                    .references("account", onDelete: .cascade)
                t.column("gmailLabelId", .text).notNull()
                t.column("name", .text).notNull()
                t.column("type", .text).notNull()
            }
            try db.create(table: "snippet") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("body", .text).notNull()
            }
            // Full-text search over messages, kept in sync by triggers.
            try db.create(virtualTable: "message_fts", using: FTS5()) { t in
                t.synchronize(withTable: "message")
                t.column("subject")
                t.column("fromHeader")
                t.column("bodyText")
            }
        }
        m.registerMigration("v2") { db in
            try db.alter(table: "thread") { t in
                t.add(column: "participants", .text).notNull().defaults(to: "")
                t.add(column: "messageCount", .integer).notNull().defaults(to: 1)
                t.add(column: "hasAttachment", .boolean).notNull().defaults(to: false)
                t.add(column: "reminderAt", .datetime)
            }
            try db.alter(table: "message") { t in
                t.add(column: "hasAttachment", .boolean).notNull().defaults(to: false)
            }
            try db.create(table: "attachment") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("messageId", .text).notNull().indexed()
                    .references("message", onDelete: .cascade)
                t.column("gmailAttachmentId", .text).notNull()
                t.column("filename", .text).notNull()
                t.column("mimeType", .text).notNull()
                t.column("size", .integer).notNull()
            }
            try db.create(table: "savedView") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("accountId", .text)
                t.column("labelId", .text)
                t.column("unreadOnly", .boolean).notNull().defaults(to: false)
                t.column("starredOnly", .boolean).notNull().defaults(to: false)
                t.column("hasAttachmentOnly", .boolean).notNull().defaults(to: false)
                t.column("senderContains", .text).notNull().defaults(to: "")
                t.column("showArchived", .boolean).notNull().defaults(to: false)
                t.column("excludePromotions", .boolean).notNull().defaults(to: false)
                t.column("category", .text)
            }
        }
        m.registerMigration("v3") { db in
            try db.alter(table: "account") { t in
                t.add(column: "senderName", .text).notNull().defaults(to: "")
            }
        }
        m.registerMigration("v4") { db in
            try db.alter(table: "message") { t in
                t.add(column: "bccHeader", .text).notNull().defaults(to: "")
            }
        }
        m.registerMigration("v5") { db in
            try db.create(table: "scheduledSend") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("accountId", .text).notNull()
                t.column("toHeader", .text).notNull()
                t.column("ccHeader", .text).notNull()
                t.column("bccHeader", .text).notNull()
                t.column("subject", .text).notNull()
                t.column("body", .text).notNull()
                t.column("sendAt", .datetime).notNull().indexed()
                t.column("replyToMessageId", .text)
                t.column("forward", .boolean).notNull().defaults(to: false)
                t.column("replacingDraftId", .text)
                t.column("attachmentsJSON", .blob).notNull()
                t.column("createdAt", .datetime).notNull()
            }
        }
        // Local, on-device AI triage. Kept in its own table so re-deriving
        // thread metadata during sync never wipes a classification.
        m.registerMigration("v6") { db in
            try db.create(table: "threadAI") { t in
                t.column("threadId", .text).primaryKey()
                t.column("category", .text).notNull()
            }
        }
        // Lossless saved views: the full filter set, serialized as JSON.
        m.registerMigration("v7") { db in
            try db.alter(table: "savedView") { t in
                t.add(column: "chipsJSON", .blob)
            }
        }
        // "Remind if no reply": remember the thread's activity level when a
        // reminder is set, so the reminder can cancel itself if the thread moves.
        m.registerMigration("v8") { db in
            try db.alter(table: "thread") { t in
                t.add(column: "reminderSetAt", .datetime)
            }
        }
        // Move-to-bcc snippets (intro etiquette: To → Bcc, Cc → To on insert).
        m.registerMigration("v9") { db in
            try db.alter(table: "snippet") { t in
                t.add(column: "movesToBcc", .boolean).notNull().defaults(to: false)
            }
        }
        // Label colors (local hex override, seeded from Gmail's palette) and
        // user-defined ordering. Unordered labels sort after ordered ones,
        // hence the large default.
        m.registerMigration("v10") { db in
            try db.alter(table: "label") { t in
                t.add(column: "color", .text)
                t.add(column: "sortOrder", .integer).notNull().defaults(to: LabelRow.unsorted)
            }
        }
        // VIP senders: mail from these addresses pins to the Inbox Priority
        // section. Stored lowercased; global across accounts.
        m.registerMigration("v11") { db in
            try db.create(table: "vipSender") { t in
                t.primaryKey("email", .text)
            }
        }
        // Blocked senders: their threads leave the inbox for Spam, now and on
        // every future sync. Stored lowercased; global across accounts.
        m.registerMigration("v12") { db in
            try db.create(table: "blockedSender") { t in
                t.primaryKey("email", .text)
            }
        }
        // VIP groups: optional tag (founders, investors, family, …) per VIP sender.
        m.registerMigration("v13") { db in
            try db.alter(table: "vipSender") { t in
                t.add(column: "groupName", .text)
            }
        }
        // VIP group definitions: groups persist even when empty, and can be
        // toggled off to pause their members' VIP status without removing them.
        m.registerMigration("v14") { db in
            try db.create(table: "vipGroup") { t in
                t.primaryKey("name", .text)
                t.column("enabled", .boolean).notNull().defaults(to: true)
            }
        }
        // Rebuild message_fts with prefix indexes (2- and 3-char). The live
        // search dropdown queries prefixes on every keystroke (`FTS5Pattern
        // matchingAllPrefixesIn:`); without prefix indexes SQLite scans the
        // full term list for each short prefix — the exact hot path while
        // typing. Drop the old table + its sync triggers, recreate with
        // prefixes, and repopulate from `message`.
        m.registerMigration("v15") { db in
            try db.dropFTS5SynchronizationTriggers(forTable: "message_fts")
            try db.drop(table: "message_fts")
            try db.create(virtualTable: "message_fts", using: FTS5()) { t in
                t.synchronize(withTable: "message")
                t.column("subject")
                t.column("fromHeader")
                t.column("bodyText")
                t.prefixes = [2, 3]
            }
        }
        // Denormalized label flags + newest-from email on thread for fast
        // mailbox filters / VIP matching without scanning messages or
        // parsing labelIds strings on every list query.
        m.registerMigration("v16") { db in
            try db.alter(table: "thread") { t in
                t.add(column: "inSent", .boolean).notNull().defaults(to: false)
                t.add(column: "inDrafts", .boolean).notNull().defaults(to: false)
                t.add(column: "inPromotions", .boolean).notNull().defaults(to: false)
                t.add(column: "inSocial", .boolean).notNull().defaults(to: false)
                t.add(column: "fromEmail", .text).notNull().defaults(to: "")
            }
            // Token-aware label matches: labelIds is space-separated. Bound
            // each id with spaces (and allow start/end of string) so SENT
            // doesn't false-positive on a hypothetical *SENT* user label.
            try db.execute(sql: """
                UPDATE thread SET
                  inSent = (labelIds = 'SENT' OR labelIds LIKE 'SENT %'
                            OR labelIds LIKE '% SENT' OR labelIds LIKE '% SENT %'),
                  inDrafts = (labelIds = 'DRAFT' OR labelIds LIKE 'DRAFT %'
                              OR labelIds LIKE '% DRAFT' OR labelIds LIKE '% DRAFT %'),
                  inPromotions = (labelIds = 'CATEGORY_PROMOTIONS'
                                  OR labelIds LIKE 'CATEGORY_PROMOTIONS %'
                                  OR labelIds LIKE '% CATEGORY_PROMOTIONS'
                                  OR labelIds LIKE '% CATEGORY_PROMOTIONS %'),
                  inSocial = (labelIds = 'CATEGORY_SOCIAL'
                              OR labelIds LIKE 'CATEGORY_SOCIAL %'
                              OR labelIds LIKE '% CATEGORY_SOCIAL'
                              OR labelIds LIKE '% CATEGORY_SOCIAL %')
                """)
            // Newest message From → lowercased bare email (mirrors
            // MessageParser.emailAddress + lowercased). Angle-bracket form
            // first; else the whole header trimmed of brackets/spaces.
            try db.execute(sql: """
                UPDATE thread SET fromEmail = lower(coalesce((
                    SELECT CASE
                        WHEN instr(m.fromHeader, '<') > 0
                             AND instr(m.fromHeader, '>') > instr(m.fromHeader, '<')
                        THEN substr(m.fromHeader,
                                    instr(m.fromHeader, '<') + 1,
                                    instr(m.fromHeader, '>') - instr(m.fromHeader, '<') - 1)
                        ELSE trim(m.fromHeader, '<> ')
                    END
                    FROM message m
                    WHERE m.threadId = thread.id
                    ORDER BY m.date DESC
                    LIMIT 1
                ), ''))
                """)
        }
        // Trim message_fts: index subject + fromHeader only. Body text is
        // large and rarely hit from the live search dropdown; body search
        // falls back to server search (`searchAllGmail` / `searchServer`).
        // v33 re-adds toHeader/ccHeader so sent-without-reply is searchable.
        m.registerMigration("v17") { db in
            try db.dropFTS5SynchronizationTriggers(forTable: "message_fts")
            try db.drop(table: "message_fts")
            try db.create(virtualTable: "message_fts", using: FTS5()) { t in
                t.synchronize(withTable: "message")
                t.column("subject")
                t.column("fromHeader")
                t.prefixes = [2, 3]
            }
        }
        // Composite indexes for hot *list* queries at scale (MailStore.baseQuery
        // + ORDER BY lastDate DESC LIMIT N). Each index covers a denorm flag
        // filter, inTrash, and lastDate so SQLite can satisfy the ORDER BY
        // without sorting all matching rows (important for Sent etc. at 50k+).
        //
        // Not for fetchSidebarCounts: that path is a single full-table
        // `SELECT SUM(CASE …) FROM thread` with no WHERE — SQLite cannot use
        // these indexes for it. Badge/count speed needs a separate change
        // (per-count WHERE queries or partial indexes on isUnread).
        // Single-column inInbox / lastDate / accountId indexes already exist
        // from v1; these multi-column ones cut list page scans under SQLCipher.
        m.registerMigration("v18") { db in
            // Inbox list: inInbox=1 AND inTrash=0 ORDER BY lastDate DESC
            // (baseQuery .inbox / .account).
            try db.create(
                index: "thread_on_inInbox_inTrash_lastDate",
                on: "thread",
                columns: ["inInbox", "inTrash", "lastDate"])
            // Drafts list: inDrafts=1 AND inTrash=0 ORDER BY lastDate DESC.
            try db.create(
                index: "thread_on_inDrafts_inTrash_lastDate",
                on: "thread",
                columns: ["inDrafts", "inTrash", "lastDate"])
            // Sent list: inSent=1 AND inTrash=0 ORDER BY lastDate DESC.
            try db.create(
                index: "thread_on_inSent_inTrash_lastDate",
                on: "thread",
                columns: ["inSent", "inTrash", "lastDate"])
            // Promotions list: inPromotions=1 AND inTrash=0 ORDER BY lastDate DESC.
            try db.create(
                index: "thread_on_inPromotions_inTrash_lastDate",
                on: "thread",
                columns: ["inPromotions", "inTrash", "lastDate"])
            // Social list: inSocial=1 AND inTrash=0 ORDER BY lastDate DESC.
            try db.create(
                index: "thread_on_inSocial_inTrash_lastDate",
                on: "thread",
                columns: ["inSocial", "inTrash", "lastDate"])
            // Starred list: isStarred=1 AND inTrash=0 ORDER BY lastDate DESC.
            try db.create(
                index: "thread_on_isStarred_inTrash_lastDate",
                on: "thread",
                columns: ["isStarred", "inTrash", "lastDate"])
            // Account-scoped lists (ORDER BY lastDate). accountId alone is
            // indexed from v1; pairing with lastDate covers the common ORDER BY.
            try db.create(
                index: "thread_on_accountId_lastDate",
                on: "thread",
                columns: ["accountId", "lastDate"])
        }
        // v19: denormalized SPAM flag so Promotions/Social can exclude spam
        // without scanning labelIds (Gmail keeps CATEGORY_* on spam threads).
        m.registerMigration("v19") { db in
            try db.alter(table: "thread") { t in
                t.add(column: "inSpam", .boolean).notNull().defaults(to: false)
            }
            try db.execute(sql: """
                UPDATE thread SET
                  inSpam = (labelIds = 'SPAM'
                            OR labelIds LIKE 'SPAM %'
                            OR labelIds LIKE '% SPAM'
                            OR labelIds LIKE '% SPAM %')
                """)
        }

        // v20: remember which From identity a scheduled send uses (primary or
        // send-as). Empty string means "same as accountId" for old rows.
        m.registerMigration("v20") { db in
            try db.alter(table: "scheduledSend") { t in
                t.add(column: "fromEmail", .text).notNull().defaults(to: "")
            }
        }
        // v21: partial indexes for SidebarCounts per-predicate COUNT(*) queries.
        // The v18 composites help list ORDER BY lastDate; they do not help
        // full-table SUM(CASE) badge SQL. These partials make each count scan
        // only matching rows (unread inbox, starred, drafts, …).
        m.registerMigration("v21") { db in
            // Primary inbox unread, the count before category mail joined the
            // Inbox. No count query matches it any more; drop in a later
            // migration.
            try db.execute(sql: """
                CREATE INDEX thread_unread_primary_inbox
                ON thread(accountId)
                WHERE isUnread = 1 AND inTrash = 0 AND inSpam = 0 AND inInbox = 1
                  AND inPromotions = 0 AND inSocial = 0
                """)
            try db.execute(sql: """
                CREATE INDEX thread_unread_promotions
                ON thread(accountId)
                WHERE isUnread = 1 AND inTrash = 0 AND inSpam = 0 AND inInbox = 1
                  AND inPromotions = 1
                """)
            try db.execute(sql: """
                CREATE INDEX thread_unread_social
                ON thread(accountId)
                WHERE isUnread = 1 AND inTrash = 0 AND inSpam = 0 AND inInbox = 1
                  AND inSocial = 1
                """)
            try db.execute(sql: """
                CREATE INDEX thread_starred_active
                ON thread(accountId)
                WHERE isStarred = 1 AND inTrash = 0
                """)
            try db.execute(sql: """
                CREATE INDEX thread_drafts_active
                ON thread(accountId)
                WHERE inDrafts = 1 AND inTrash = 0
                """)
        }
        // v22: partial indexes for the two SidebarCounts paths that were still
        // full-table scans after v21 (reminders + snoozed). The snooze cutoff
        // (`snoozeUntil > now`) cannot live in the index WHERE; scanning only
        // the snoozed subset is enough.
        m.registerMigration("v22") { db in
            try db.execute(sql: """
                CREATE INDEX thread_has_reminder
                ON thread(accountId)
                WHERE reminderAt IS NOT NULL
                """)
            try db.execute(sql: """
                CREATE INDEX thread_snoozed_active
                ON thread(accountId)
                WHERE snoozeUntil IS NOT NULL AND inTrash = 0
                """)
        }
        // v23: user-label junction + allFromEmails for blocklist any-message match.
        m.registerMigration("v23") { db in
            try db.create(table: "thread_label") { t in
                t.column("threadId", .text).notNull()
                    .references("thread", onDelete: .cascade)
                t.column("labelId", .text).notNull()
                t.primaryKey(["threadId", "labelId"])
            }
            try db.create(
                index: "thread_label_on_labelId",
                on: "thread_label",
                columns: ["labelId"])
            try db.alter(table: "thread") { t in
                t.add(column: "allFromEmails", .text).notNull().defaults(to: "")
            }
            // Backfill junction from space-separated labelIds (user labels only).
            let rows = try Row.fetchAll(db, sql: "SELECT id, labelIds FROM thread")
            for row in rows {
                let tid: String = row["id"]
                let labelIds: String = row["labelIds"]
                for lab in labelIds.split(separator: " ").map(String.init)
                    where lab.hasPrefix("Label_") {
                    try db.execute(
                        sql: "INSERT OR IGNORE INTO thread_label (threadId, labelId) VALUES (?, ?)",
                        arguments: [tid, lab])
                }
            }
            // Backfill allFromEmails from message From headers.
            try db.execute(sql: """
                UPDATE thread SET allFromEmails = coalesce((
                    SELECT group_concat(email, ' ')
                    FROM (
                        SELECT DISTINCT lower(trim(
                            CASE
                                WHEN instr(m.fromHeader, '<') > 0
                                     AND instr(m.fromHeader, '>') > instr(m.fromHeader, '<')
                                THEN substr(m.fromHeader,
                                            instr(m.fromHeader, '<') + 1,
                                            instr(m.fromHeader, '>') - instr(m.fromHeader, '<') - 1)
                                ELSE trim(m.fromHeader, '<> ')
                            END
                        )) AS email
                        FROM message m
                        WHERE m.threadId = thread.id
                          AND instr(m.fromHeader, '@') > 0
                    )
                    WHERE email != ''
                ), '')
                """)
        }
        // v24: off-row message bodies. Copy then clear on-row columns so header
        // fetches no longer pay SQLCipher costs for large HTML.
        m.registerMigration("v24") { db in
            try db.create(table: "message_body") { t in
                t.primaryKey("messageId", .text)
                    .references("message", onDelete: .cascade)
                t.column("bodyText", .text).notNull().defaults(to: "")
                t.column("bodyHTML", .text)
            }
            try db.execute(sql: """
                INSERT INTO message_body (messageId, bodyText, bodyHTML)
                SELECT id, bodyText, bodyHTML FROM message
                """)
            // Prefer WHERE so already-empty rows (if any) skip the write. FTS
            // sync triggers still reindex subject+from for each updated row on
            // first launch of this migration — expected pause on large caches.
            try db.execute(sql: """
                UPDATE message SET bodyText = '', bodyHTML = NULL
                WHERE bodyText != '' OR bodyHTML IS NOT NULL
                """)
        }
        // v25: lastInboundDate for inbox sort / "remind if no reply" without
        // overloading lastDate (which Sent, Drafts, search, and row timestamps
        // need as newest-message date).
        m.registerMigration("v25") { db in
            try db.alter(table: "thread") { t in
                t.add(column: "lastInboundDate", .datetime)
            }
            // Helps inbox ORDER BY COALESCE(lastInboundDate, lastDate) at scale
            // when lastInboundDate is populated (partial-null still falls back).
            try db.create(
                index: "thread_on_inInbox_inTrash_lastInboundDate",
                on: "thread",
                columns: ["inInbox", "inTrash", "lastInboundDate"])
            // Date columns only — a full deriveThread would recompute label
            // denorm from message rows and wipe category flags that only
            // lived on the thread's labelIds (v16 backfill / Gmail gaps).
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, accountId FROM thread
                """)
            for row in rows {
                let threadKey: String = row["id"]
                let accountId: String = row["accountId"]
                let messages = try Message
                    .filter(Column("threadId") == threadKey)
                    .order(Column("date").desc)
                    .fetchAll(db)
                guard let newest = messages.first else {
                    try db.execute(sql: """
                        UPDATE thread SET lastInboundDate = NULL WHERE id = ?
                        """, arguments: [threadKey])
                    continue
                }
                let inbound = SyncEngine.lastInboundDate(
                    messages: messages, accountId: accountId)
                try db.execute(sql: """
                    UPDATE thread SET lastDate = ?, lastInboundDate = ? WHERE id = ?
                    """, arguments: [newest.date, inbound, threadKey])
            }
        }
        // v26: per-snippet account scope (nil/empty JSON = all accounts).
        m.registerMigration("v26") { db in
            try db.alter(table: "snippet") { t in
                t.add(column: "accountIdsJSON", .text)
            }
        }
        // v27: tab-category denorm from newest INBOX-bearing message (not the
        // historical labelIds union). Existing caches would otherwise keep
        // personal-reply threads stuck under Promotions/Social forever.
        // Raw SQL only — do not decode the live `Message` record here; a
        // future non-optional message column would break upgrades from ≤v26.
        m.registerMigration("v27") { db in
            let threadIds = try String.fetchAll(db, sql: "SELECT id FROM thread")
            for threadKey in threadIds {
                let labelStrings = try String.fetchAll(db, sql: """
                    SELECT labelIds FROM message
                    WHERE threadId = ?
                    ORDER BY date DESC
                    """, arguments: [threadKey])
                let tabs = SyncEngine.tabCategoryFlags(labelIdStrings: labelStrings)
                try db.execute(sql: """
                    UPDATE thread SET inPromotions = ?, inSocial = ? WHERE id = ?
                    """, arguments: [tabs.promotions, tabs.social, threadKey])
            }
        }
        // v28: Content-ID on attachments so HTML `cid:` images can be inlined
        // at render time (USPS Informed Delivery mailpiece scans, etc.).
        m.registerMigration("v28") { db in
            try db.alter(table: "attachment") { t in
                t.add(column: "contentId", .text)
            }
        }

        // Per-message Gmail Authentication-Results verdict for remote-image
        // policy (VIP auto-load fails closed on explicit auth failure).
        // NULL for pre-v29 rows: unjudged, keeps prior behavior.
        m.registerMigration("v29") { db in
            try db.alter(table: "message") { t in
                t.add(column: "senderAuth", .boolean)
            }
        }

        // v30: inTrash / inDrafts from per-message labels, not the historical
        // union. Discarded drafts (DRAFT+TRASH) used to pin inTrash and hide
        // live inbox threads from Inbox / All Mail / unread badges.
        // Raw SQL only — do not decode the live `Message` record here.
        m.registerMigration("v30") { db in
            let threadIds = try String.fetchAll(db, sql: "SELECT id FROM thread")
            for threadKey in threadIds {
                let labelStrings = try String.fetchAll(db, sql: """
                    SELECT labelIds FROM message
                    WHERE threadId = ?
                    """, arguments: [threadKey])
                // No messages: leave flags alone (orphan / mid-prune row).
                // trashDraftFlags([]) is (false, false) and would clear a
                // genuine trash denorm if we wrote it.
                guard !labelStrings.isEmpty else { continue }
                let flags = SyncEngine.trashDraftFlags(labelIdStrings: labelStrings)
                try db.execute(sql: """
                    UPDATE thread SET inTrash = ?, inDrafts = ? WHERE id = ?
                    """, arguments: [flags.inTrash, flags.inDrafts, threadKey])
            }
        }

        // v31: external-content FTS5 vocabulary for typo-tolerant local search
        // (FuzzySearch). `message_fts_vocab` is a view over the live FTS index.
        // WARNING: any future migration that DROP/rebuilds `message_fts` must
        // DROP `message_fts_vocab` first and recreate it after the new FTS
        // table exists — otherwise the vocab virtual table is left dangling.
        m.registerMigration("v31") { db in
            try db.execute(sql: """
                CREATE VIRTUAL TABLE message_fts_vocab
                USING fts5vocab('message_fts', 'row')
                """)
        }

        // v32: persisted AI thread summaries for MCP / reading pane.
        // Cascade with the thread so orphans never linger after prune.
        m.registerMigration("v32") { db in
            try db.create(table: "threadSummary") { t in
                t.column("threadId", .text).primaryKey()
                    .references("thread", onDelete: .cascade)
                t.column("summary", .text).notNull()
                t.column("model", .text).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
        }

        // v33: re-index toHeader + ccHeader on message_fts. v17 trimmed to
        // subject + fromHeader only; a sent-without-reply thread's counterparty
        // lives only in To/Cc, so recipient name/address search missed it.
        // DROP vocab first (see v31 WARNING), then rebuild FTS + vocab.
        m.registerMigration("v33") { db in
            try db.execute(sql: "DROP TABLE IF EXISTS message_fts_vocab")
            try db.dropFTS5SynchronizationTriggers(forTable: "message_fts")
            try db.drop(table: "message_fts")
            try db.create(virtualTable: "message_fts", using: FTS5()) { t in
                t.synchronize(withTable: "message")
                t.column("subject")
                t.column("fromHeader")
                t.column("toHeader")
                t.column("ccHeader")
                t.prefixes = [2, 3]
            }
            try db.execute(sql: """
                CREATE VIRTUAL TABLE message_fts_vocab
                USING fts5vocab('message_fts', 'row')
                """)
        }

        // v34: multi-group VIP tags. A sender can belong to several groups
        // (e.g. investors + board). Backfill from the single groupName column.
        m.registerMigration("v34") { db in
            try db.create(table: "vipSenderGroup") { t in
                t.column("email", .text).notNull()
                    .references("vipSender", onDelete: .cascade)
                t.column("groupName", .text).notNull()
                t.primaryKey(["email", "groupName"])
            }
            try db.execute(sql: """
                INSERT OR IGNORE INTO vipSenderGroup (email, groupName)
                SELECT email, TRIM(groupName) FROM vipSender
                WHERE groupName IS NOT NULL AND TRIM(groupName) != ''
                """)
        }
        // v35: Ask AI chat persistence. Conversations + messages; messages
        // cascade with their conversation. Tool calls/results stored as JSON
        // strings; usage tokens persisted for cost accounting.
        m.registerMigration("v35") { db in
            try db.create(table: "chatConversation") { t in
                t.column("id", .text).primaryKey()
                t.column("title", .text).notNull()
                t.column("providerID", .text).notNull()
                t.column("modelID", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(table: "chatMessage") { t in
                t.column("id", .text).primaryKey()
                t.column("conversationId", .text).notNull()
                    .references("chatConversation", onDelete: .cascade)
                t.column("role", .text).notNull()
                t.column("text", .text).notNull()
                t.column("toolCallsJSON", .text).notNull()
                t.column("toolResultsJSON", .text).notNull()
                t.column("promptTokens", .integer)
                t.column("completionTokens", .integer)
                t.column("createdAt", .datetime).notNull()
            }
            try db.execute(sql: """
                CREATE INDEX chatMessage_on_conversationId_createdAt
                ON chatMessage (conversationId, createdAt)
                """)
            // The conversation picker lists newest first.
            try db.execute(sql: """
                CREATE INDEX chatConversation_on_updatedAt
                ON chatConversation (updatedAt)
                """)
        }
        // v36: per-task LLM usage log for the 30-day spend summary.
        m.registerMigration("v36") { db in
            try db.create(table: "llmUsage") { t in
                t.column("id", .text).primaryKey()
                t.column("task", .text).notNull()
                t.column("providerID", .text).notNull()
                t.column("model", .text).notNull()
                t.column("promptTokens", .integer).notNull()
                t.column("completionTokens", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.execute(sql: """
                CREATE INDEX llmUsage_on_createdAt ON llmUsage(createdAt)
                """)
        }

        // v37: List-Unsubscribe headers for Gmail-style unsubscribe.
        // NULL for pre-v37 rows (unknown — lazy metadata fetch fills them).
        // Empty string means parsed and absent.
        m.registerMigration("v37") { db in
            try db.alter(table: "message") { t in
                t.add(column: "listUnsubscribe", .text)
                t.add(column: "listUnsubscribePost", .text)
            }
        }

        // v38: Anthropic thinking blocks (signature included) so a reload
        // can replay them on the next tool turn.
        m.registerMigration("v38") { db in
            try db.alter(table: "chatMessage") { t in
                t.add(column: "thinkingBlocksJSON", .text).notNull().defaults(to: "[]")
            }
        }

        // v39: offline queues. Thread edits made without a network land in
        // pendingThreadOp and replay before the next sync; drafts saved
        // without a network land in localDraft (the Outbox) until uploaded.
        m.registerMigration("v39") { db in
            try db.create(table: "pendingThreadOp") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("accountId", .text).notNull()
                t.column("gmailThreadId", .text).notNull()
                t.column("changeJSON", .blob).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.uniqueKey(["accountId", "gmailThreadId"])
            }
            try db.create(table: "localDraft") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("accountId", .text).notNull()
                t.column("fromEmail", .text).notNull().defaults(to: "")
                t.column("toHeader", .text).notNull()
                t.column("ccHeader", .text).notNull()
                t.column("bccHeader", .text).notNull()
                t.column("subject", .text).notNull()
                t.column("body", .text).notNull()
                t.column("replyToMessageId", .text)
                t.column("forward", .boolean).notNull().defaults(to: false)
                t.column("forwardAll", .boolean).notNull().defaults(to: false)
                t.column("replacingDraftId", .text)
                t.column("attachmentsJSON", .blob).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull().indexed()
            }
        }
        // v40: stable outgoing Message-ID for scheduled/offline sends, plus a
        // narrower FTS update trigger. Label-only message updates no longer
        // rewrite the subject/recipient index under SQLCipher.
        m.registerMigration("v40") { db in
            try db.alter(table: "scheduledSend") { t in
                t.add(column: "messageId", .text).notNull().defaults(to: "")
            }
            try db.execute(sql: "DROP TRIGGER IF EXISTS __message_fts_au")
            try db.execute(sql: """
                CREATE TRIGGER __message_fts_au
                AFTER UPDATE OF subject, fromHeader, toHeader, ccHeader ON message
                BEGIN
                    INSERT INTO message_fts(
                        message_fts, rowid, subject, fromHeader, toHeader, ccHeader)
                    VALUES(
                        'delete', old.rowid, old.subject, old.fromHeader,
                        old.toHeader, old.ccHeader);
                    INSERT INTO message_fts(
                        rowid, subject, fromHeader, toHeader, ccHeader)
                    VALUES(
                        new.rowid, new.subject, new.fromHeader,
                        new.toHeader, new.ccHeader);
                END
                """)
        }

        // v41: prompt-cache token counts. Cache reads and writes are priced
        // apart from plain input, so totals and spend need them stored.
        m.registerMigration("v41") { db in
            try db.alter(table: "chatMessage") { t in
                t.add(column: "cacheCreationTokens", .integer)
                t.add(column: "cacheReadTokens", .integer)
            }
            try db.alter(table: "llmUsage") { t in
                t.add(column: "cacheCreationTokens", .integer).notNull().defaults(to: 0)
                t.add(column: "cacheReadTokens", .integer).notNull().defaults(to: 0)
            }
        }
        // v42: sort indexes for the inbox-style lists. Inbox, Promotions,
        // Social, and the per-account inbox order by
        // `COALESCE(lastInboundDate, lastDate) DESC, id DESC`
        // (ThreadListQuery.orderSQL). The v18/v25 composites end in a plain
        // column, so SQLite could use them for the WHERE but still sorted
        // every matching row in a temp B-tree before LIMIT. An index ending
        // in the exact same expression lets it walk rows already in order
        // and stop after one page. The expression text must match the
        // query's byte for byte (modulo whitespace) or SQLite ignores it —
        // ThreadListIndexTests pins that with EXPLAIN QUERY PLAN.
        m.registerMigration("v42") { db in
            // Unified inbox: inInbox = 1 AND inTrash = 0 (+ snooze and
            // category-hide residual filters, which are not indexable).
            try db.execute(sql: """
                CREATE INDEX thread_inbox_sort
                ON thread(inInbox, inTrash,
                          COALESCE(lastInboundDate, lastDate) DESC, id DESC)
                """)
            // Per-account inbox (and the unified inbox with an account
            // selected): accountId leads so one account's page does not
            // walk past every other account's rows.
            try db.execute(sql: """
                CREATE INDEX thread_account_inbox_sort
                ON thread(accountId, inInbox, inTrash,
                          COALESCE(lastInboundDate, lastDate) DESC, id DESC)
                """)
            // Promotions / Social tabs: four fixed equality flags.
            try db.execute(sql: """
                CREATE INDEX thread_promotions_sort
                ON thread(inPromotions, inInbox, inTrash, inSpam,
                          COALESCE(lastInboundDate, lastDate) DESC, id DESC)
                """)
            try db.execute(sql: """
                CREATE INDEX thread_social_sort
                ON thread(inSocial, inInbox, inTrash, inSpam,
                          COALESCE(lastInboundDate, lastDate) DESC, id DESC)
                """)
            // Opening a thread and re-deriving it during sync both read
            // `WHERE threadId = ? ORDER BY date`. The v1 single-column
            // threadId index found the rows but still sorted them; this one
            // returns them in order. It fully covers the old index's lookups
            // (threadId is its prefix), so the old one goes — one fewer
            // B-tree to update on every message insert.
            try db.create(
                index: "message_on_threadId_date",
                on: "message",
                columns: ["threadId", "date"])
            try db.execute(sql: "DROP INDEX IF EXISTS message_on_threadId")
        }

        // v43: Reply-To header, so Reply targets it instead of From.
        // NULL for pre-v43 rows (unknown — the open-time metadata fetch that
        // fills List-Unsubscribe fills this too). Empty string means parsed
        // and absent.
        m.registerMigration("v43") { db in
            try db.alter(table: "message") { t in
                t.add(column: "replyToHeader", .text)
            }
        }

        // v45: sender denorm for threads whose From header the old
        // first-`<...>`-pair parser misread. A quoted display name such as
        // `"Boss <boss@trusted.com>" <attacker@evil.example>` stored the
        // decoy address in `fromEmail` / `allFromEmails`, which drive block,
        // VIP and split matching, and those columns are only rewritten when
        // sync next touches the thread. Only headers where the two parsers
        // can disagree are visited (a second `<`, or a `>` before the `<`).
        // Raw SQL only — do not decode the live `Message` record here.
        m.registerMigration("v45") { db in
            let threadIds = try String.fetchAll(db, sql: """
                SELECT DISTINCT threadId FROM message
                WHERE fromHeader LIKE '%<%<%' OR fromHeader LIKE '%>%<%'
                """)
            for threadKey in threadIds {
                let fromHeaders = try String.fetchAll(db, sql: """
                    SELECT fromHeader FROM message
                    WHERE threadId = ?
                    ORDER BY date DESC
                    """, arguments: [threadKey])
                guard let newest = fromHeaders.first else { continue }
                try db.execute(sql: """
                    UPDATE thread
                    SET fromEmail = ?, allFromEmails = ?, fromDisplay = ?
                    WHERE id = ?
                    """, arguments: [
                        MessageParser.emailAddress(newest).lowercased(),
                        ThreadLabels.allFromEmails(fromHeaders: fromHeaders),
                        MessageParser.displayName(fromHeader: newest),
                        threadKey,
                    ])
            }
        }

        // v46: cached reading-pane summaries can detect new replies without
        // expiring on a mark-read, label update, or draft autosave.
        m.registerMigration("v46") { db in
            try db.alter(table: "threadSummary") { t in
                t.add(column: "contentFingerprint", .text)
            }
        }

        // v47: Delivered-To chain, so the reading pane can say which own
        // address received a Bcc / list / forwarded message. NULL for
        // pre-v47 rows (the open-time metadata fetch fills it).
        m.registerMigration("v47") { db in
            try db.alter(table: "message") { t in
                t.add(column: "deliveredTo", .text)
            }
        }

        // v48: Ask AI chat provenance (F-04). The accounts whose mail a
        // conversation drew on, so removing an account deletes the chats
        // that may quote it. Older conversations have none recorded and keep
        // `tracksAccounts` 0: they are deleted on any removal.
        m.registerMigration("v48") { db in
            try db.alter(table: "chatConversation") { t in
                t.add(column: "tracksAccounts", .boolean).notNull().defaults(to: false)
            }
            try db.create(table: "chatConversationAccount") { t in
                t.column("conversationId", .text).notNull()
                    .references("chatConversation", onDelete: .cascade)
                t.column("accountId", .text).notNull()
                t.primaryKey(["conversationId", "accountId"])
            }
            try db.create(index: "chatConversationAccount_on_accountId",
                          on: "chatConversationAccount", columns: ["accountId"])
        }

        // v49: deleted terms leave the full-text index. By default FTS5
        // deletes by appending a delete marker, and the term stays in the
        // older segment until a merge happens to reach it. `secure-delete`
        // (FTS5 in SQLite 3.42+; SQLCipher 4.7.0 is 3.49.1) removes the
        // entry from its segment at delete time instead. It is stored in
        // the index's own config table.
        // WARNING: a migration that rebuilds `message_fts` must set it again
        // (SecureDeleteTests pins it on the current schema).
        // A `rebuild` then drops every index block (zeroed, secure_delete)
        // and indexes the current messages afresh, so nothing earlier deletes
        // left behind survives. Not `optimize`: it can keep deleted terms
        // (see SearchIndexDeletes). The rebuild is only requested here and
        // runs in the deferred startup work (`rebuildSearchIndexIfPending`):
        // on a large mailbox it takes seconds, and migrations run before the
        // first window.
        m.registerMigration("v49") { db in
            try db.execute(sql: """
                INSERT INTO message_fts(message_fts, rank) VALUES('secure-delete', 1)
                """)
            try SearchIndexDeletes.requestRebuild(db)
        }

        // v50: deleted messages are queued (ids only) so the copies kept
        // outside the database go too: attachment copies and delivered
        // notifications (`DeletedMessageResidue`). A trigger, so every way a
        // message row goes (sync, prune, discard, account cascade) is seen.
        m.registerMigration("v50") { db in
            try DeletedMessageResidue.createQueue(db)
        }

        // v51: Gmail's label colors get their own columns, refreshed on
        // every sync, and `color` keeps only local picks. Up to v50 `color`
        // was also seeded from Gmail's background color (and never updated
        // after), so a value that is not one of the organizer's swatches came
        // from Gmail: move it to `gmailBackgroundColor`, so pills keep their
        // color offline until the next label sync rewrites both columns.
        m.registerMigration("v51") { db in
            try db.alter(table: "label") { t in
                t.add(column: "gmailBackgroundColor", .text)
                t.add(column: "gmailTextColor", .text)
            }
            // The organizer palette as of v50 (`Color.labelPalette`), frozen
            // here so a later palette change cannot change this migration.
            let swatches = ["#EB5757", "#F2994A", "#DFAB01", "#27AE60", "#12A594", "#2D9CDB",
                            "#5E6AD2", "#9B51E0", "#E255A1", "#9F6B53", "#787774"]
            try db.execute(
                sql: """
                    UPDATE label SET gmailBackgroundColor = color, color = NULL
                    WHERE color IS NOT NULL
                      AND UPPER(color) NOT IN (\(swatches.map { _ in "?" }.joined(separator: ",")))
                    """,
                arguments: StatementArguments(swatches))
        }

        // v52: the color of an account's label pill, chosen in "Edit Account
        // Labels…". Local only (`#rrggbb`, NULL = default); it lives on the
        // account row, so removing the account removes it.
        m.registerMigration("v52") { db in
            try db.alter(table: "account") { t in
                t.add(column: "labelColor", .text)
            }
        }

        // v53 (after v52, the account label colour): each account's own
        // Google profile photo (downscaled PNG), kept with the account and
        // deleted with it (`AccountPhotoRecord`).
        m.registerMigration("v53") { db in
            try db.create(table: "accountPhoto") { t in
                t.primaryKey("accountId", .text)
                    .references("account", onDelete: .cascade)
                t.column("imageData", .blob)
                t.column("fetchedAt", .datetime).notNull()
                t.column("lastAttemptFailed", .boolean).notNull().defaults(to: false)
            }
        }

        // v54 (after v53, the account photo): the persistent inline-image
        // cache. The bytes of each `cid:` image part a message's HTML shows,
        // so a conversation opened before paints its images after a relaunch
        // without a Gmail request. Cascades with its attachment row, message
        // and account (`InlineImageCache`).
        m.registerMigration("v54") { db in
            try InlineImageCache.createTable(db)
        }
        // v55 (after v54, the inline-image cache): the persistent remote-image
        // cache. The bytes of each https image of a message opened with remote
        // images allowed, keyed by account, message and URL digest, so a later
        // open shows them without asking the sender again. Cascades with its
        // message and account (`RemoteImageCache`).
        m.registerMigration("v55") { db in
            try RemoteImageCache.createTable(db)
        }
        // v59 (v56–v58 are taken by work in parallel): the answers sent to
        // calendar invites, moved out of UserDefaults into the encrypted
        // database. Cascades with the message and the account
        // (`CalendarRSVPStore`).
        m.registerMigration("v59") { db in
            try CalendarRSVPStore.createTable(db)
        }
        // v60: conversations snoozed in Gmail itself (`GmailSnoozed`). The
        // Snoozed list and count read the flagged subset only.
        m.registerMigration("v60") { db in
            try db.alter(table: "thread") { t in
                t.add(column: "gmailSnoozed", .boolean).notNull().defaults(to: false)
            }
            try db.execute(sql: """
                CREATE INDEX thread_gmail_snoozed
                ON thread(accountId) WHERE gmailSnoozed = 1
                """)
        }

        // v61 (Google Calendar, step 4A; v56–v58 and v60 belong to other
        // open branches and register before it): the Calendar grant and the
        // chosen calendars, cascading from the account (`CalendarStore`). Written only by the Calendar integration, which
        // is off unless the build turns it on (`CalendarFeatures`).
        m.registerMigration("v61") { db in
            try CalendarStore.createTables(db)
        }
        // v62 (reserved for OpenPGP, step 4B; registered before v63 and v64,
        // which merged first): each account's OpenPGP certificates, cascading
        // from the account (`PGPKeyTable`). Secret keys are never stored
        // here, only in the Keychain; the row carries a flag. Written only
        // when the build turns OpenPGP on (`PGPFeatures`).
        m.registerMigration("v62") { db in
            try PGPKeyTable.createTable(db)
        }
        // v63 (v62 is reserved for the encryption work): the signatures of each account
        // and the default of each sending address, cascading from the
        // account (`SignatureStore`).
        m.registerMigration("v63") { db in
            try SignatureStore.createTables(db)
        }
        // v64 (v62 and v63 belong to other open branches): "Show sender and
        // subject in notifications" moves from one app-wide switch to each
        // account. It lives on the account row, so it goes with the account.
        // Every existing account takes the app-wide value once; a later
        // account starts off. The old key is read, not removed: the demo
        // and UI-test databases share the defaults domain and migrate on
        // their own, and the real one must still find it.
        m.registerMigration("v64") { db in
            try db.alter(table: "account") { t in
                t.add(column: "notificationDetails", .boolean).notNull().defaults(to: false)
            }
            if legacyNotificationDetails {
                try db.execute(sql: "UPDATE account SET notificationDetails = 1")
            }
        }

        // v65 (after v63 and v64): the Gmail-style sidebar. Gmail's per-label list visibility,
        // and two partial indexes for its counts: unread live mail (the
        // grouped per-label unread count joins `thread_label` from it) and
        // unread spam (the Spam row).
        m.registerMigration("v65") { db in
            try db.alter(table: "label") { t in
                t.add(column: "listVisibility", .text)
            }
            try db.execute(sql: """
                CREATE INDEX thread_unread_live
                ON thread(accountId)
                WHERE isUnread = 1 AND inTrash = 0 AND inSpam = 0
                """)
            try db.execute(sql: """
                CREATE INDEX thread_unread_spam
                ON thread(accountId)
                WHERE isUnread = 1 AND inSpam = 1
                """)
        }
        // v66 (after v65, before v67): Gmail's per-label message list
        // visibility, written from the sidebar's label menu and mirrored on
        // every label sync. No value reads as Gmail's default, `show`.
        m.registerMigration("v66") { db in
            try db.alter(table: "label") { t in
                t.add(column: "messageListVisibility", .text)
            }
        }
        // v67 (registered last): signatures
        // follow Gmail by themselves. Each copy keeps the address it came
        // from and whether it was edited here; Gmail's last version of each
        // address's signature is kept beside it. Both go with the account.
        m.registerMigration("v67") { db in
            try SignatureStore.addGmailSync(db)
        }
        // v68: how an Outbox draft's or a scheduled send's signature goes
        // out (`ComposeSignatureStyle`): a Gmail signature shown rendered in
        // compose stays rendered when the message is opened again or sent.
        m.registerMigration("v68") { db in
            try db.alter(table: "scheduledSend") { t in t.add(column: "signatureStyle", .text) }
            try db.alter(table: "localDraft") { t in t.add(column: "signatureStyle", .text) }
        }
        // v69: once reset the orders that only repeated the names in
        // code-point order. Empty now: v70 resets every user label, which
        // covers it. The registration stays so the migration history of
        // existing databases is unchanged.
        m.registerMigration("v69") { _ in }
        // v70: every user label back to unsorted, once. Until PR #100 any
        // drag stored an order for every label of the account, so no stored
        // order from before can be told from a deliberate one (v69's
        // "exactly code-point order" test missed a list with one swapped
        // pair). From now on a drag stores only the moved row's sibling
        // group; "Use Gmail's Order" in Organize Labels clears it again.
        m.registerMigration("v70") { db in
            try db.execute(sql: "UPDATE label SET sortOrder = ? WHERE type = 'user'",
                           arguments: [LabelRow.unsorted])
        }
        // v71: Gmail's label color preset, next to the two colors.
        m.registerMigration("v71") { db in
            try db.alter(table: "label") { t in
                t.add(column: "gmailColorPreset", .text)
                t.add(column: "gmailColorReadInFull", .boolean).notNull().defaults(to: false)
            }
        }
        // shortcut: rows from before v72 stay false until re-fetched in full;
        // backfill if the switch ships.
        // v72: a message that looks OpenPGP-encrypted (by structure only) and
        // the thread whose newest message does. Rows from before stay false
        // until their message is fetched again.
        m.registerMigration("v72") { db in
            // Nullable: nil is "not recorded", as for the other late message columns.
            try db.alter(table: "message") { t in
                t.add(column: "isEncrypted", .boolean)
            }
            try db.alter(table: "thread") { t in
                t.add(column: "isEncrypted", .boolean).notNull().defaults(to: false)
            }
        }
        // v73 (after v72): the OpenPGP key each sending address of an
        // account signs with (`PGPIdentityTable`). Cascades with the account
        // and with the key's row; empty with the switch off.
        m.registerMigration("v73") { db in
            try PGPIdentityTable.createTable(db)
        }
        // v74: the signed message of a queued send (`ScheduledSend.rawMessage`),
        // so the undo window, a scheduled send and a replay send exactly
        // the bytes signed before queueing. Nil for every other row.
        m.registerMigration("v74") { db in
            try db.alter(table: "scheduledSend") { t in t.add(column: "rawMessage", .blob) }
        }
        // v75: drafts of encrypted messages, on this Mac only
        // (`EncryptedDraft`, DEC-097), and the Gmail drafts they replace
        // that are still to delete (`PendingDraftDeletion`); both empty with
        // the switch off. A queued encrypted message keeps only its
        // encrypted bytes: the rows from before lose their cleartext columns
        // (the launch scrub then clears the old pages from the log).
        m.registerMigration("v75") { db in
            try PGPLocalDrafts.createTables(db)
            try ScheduledSend.dropCleartextOfEncryptedRows(db)
        }
        // v76: the decrypted quote an encrypted draft holds, so turning
        // Encrypt off on a reopened draft removes exactly it (plan item 9).
        m.registerMigration("v76") { db in
            try PGPLocalDrafts.addDecryptedQuote(db)
        }
        // v77: mute on this Mac only (`MutedThread`, mirrored by
        // `thread.mutedAt`), and the end of "Snoozed in Gmail" (the API
        // exposes no snooze, so `in:snoozed` never listed anything). Local
        // snoozes (`snoozeUntil`) are untouched. A conversation that still
        // carries Gmail's MUTED label counts as muted from now.
        m.registerMigration("v77") { db in
            try MutedThread.createTable(db)
            try db.alter(table: "thread") { t in
                t.add(column: "mutedAt", .datetime)
            }
            try db.execute(sql: """
                UPDATE thread SET mutedAt = strftime('%Y-%m-%d %H:%M:%f', 'now')
                WHERE ' ' || labelIds || ' ' LIKE '% MUTED %'
                """)
            try db.execute(sql: """
                INSERT INTO mutedThread (accountId, gmailThreadId, mutedAt)
                SELECT accountId, gmailThreadId, mutedAt FROM thread WHERE mutedAt IS NOT NULL
                """)
            try db.execute(sql: "DROP INDEX IF EXISTS thread_gmail_snoozed")
            try db.execute(sql: "ALTER TABLE thread DROP COLUMN gmailSnoozed")
        }
        // v78: `Precedence` header for the body-link unsubscribe fallback.
        // NULL = not recorded (the reading pane's metadata fetch fills it);
        // empty = parsed and absent, as for v37.
        m.registerMigration("v78") { db in
            try db.alter(table: "message") { t in
                t.add(column: "precedence", .text)
            }
        }
        // v79: PGP/MIME structural parts (`signature.asc`, `encrypted.asc`)
        // are no longer attachments. `isPGPMIME` records the structure the
        // parser saw; rows synced before keep their attachment rows until
        // `SyncEngine.repairPGPStructuralAttachments` reads them again.
        m.registerMigration("v79") { db in
            try db.alter(table: "message") { t in
                t.add(column: "isPGPMIME", .boolean)
            }
        }
        // v80: the Calendar side panel's cache (DEC-110): each account's
        // calendars with the panel's own choice, and the events of the shown
        // ones for today −7 / +30 days, replaced at each refresh. Both
        // cascade from the account; empty with the Calendar switch off.
        m.registerMigration("v80") { db in
            try CalendarPanelStore.createTables(db)
        }
        // v81: what the panel's edits need (ETag, guest permissions,
        // `locked`, `privateCopy`, the Meet link's state, the event's zone).
        // The cached events are read again at the next refresh.
        m.registerMigration("v81") { db in
            try CalendarPanelStore.addEditColumns(db)
        }
        // v82: whether a cached event is a copy Google answers nobody for
        // (the panel's RSVP). The cached events are read again.
        m.registerMigration("v82") { db in
            try CalendarPanelStore.addAnswerColumns(db)
        }
        // v83: "Mail notifications" of each account (DEC-122), as Gmail's
        // desktop notifications: every existing account keeps today's
        // behaviour, all new mail.
        m.registerMigration("v83") { db in
            try db.alter(table: "account") { t in
                t.add(column: "mailNotifications", .text).notNull()
                    .defaults(to: MailNotificationMode.all.rawValue)
            }
        }
        // v84: the Google Chat cache (DEC-119): connected accounts, their
        // spaces, members and newest messages, each cascading from the one
        // before and the first from `account`. Empty with the Chat switch
        // off.
        m.registerMigration("v84") { db in
            try ChatStore.createTables(db)
        }
        // v86: the inbox-style lists sort on `lastDate`, the date the row
        // shows, as every other list (DEC-124). The v42 indexes ended in
        // `COALESCE(lastInboundDate, lastDate)`; the same four now end in the
        // new key, so a page still walks an index (ThreadListIndexTests).
        m.registerMigration("v86") { db in
            for name in ["thread_inbox_sort", "thread_account_inbox_sort",
                         "thread_promotions_sort", "thread_social_sort"] {
                try db.execute(sql: "DROP INDEX IF EXISTS \(name)")
            }
            try db.execute(sql: """
                CREATE INDEX thread_inbox_sort
                ON thread(inInbox, inTrash, lastDate DESC, id DESC)
                """)
            try db.execute(sql: """
                CREATE INDEX thread_account_inbox_sort
                ON thread(accountId, inInbox, inTrash, lastDate DESC, id DESC)
                """)
            try db.execute(sql: """
                CREATE INDEX thread_promotions_sort
                ON thread(inPromotions, inInbox, inTrash, inSpam, lastDate DESC, id DESC)
                """)
            try db.execute(sql: """
                CREATE INDEX thread_social_sort
                ON thread(inSocial, inInbox, inTrash, inSpam, lastDate DESC, id DESC)
                """)
        }
        // v87: the Calendar panel editor's Busy / Free, visibility and
        // notifications, and each calendar's default notifications (DEC-131).
        // The cached events are read again.
        m.registerMigration("v87") { db in
            try CalendarPanelStore.addSettingsColumns(db)
        }
        // v88: emoji reactions (DEC-133). Rows synced before keep nil and
        // stay ordinary messages until read again in full.
        m.registerMigration("v88") { db in
            try db.alter(table: "message") { t in
                t.add(column: "reactionEmoji", .text)
                t.add(column: "reactionTo", .text)
            }
        }
        // v89: each cached Chat message's thread, so Reply in a named space
        // answers in it (DEC-141). Rows read before keep nil until polled.
        m.registerMigration("v89") { db in
            try ChatStore.addThreadColumn(db)
        }
        // v90: each cached Chat message's reaction counts (DEC-142).
        m.registerMigration("v90") { db in
            try ChatStore.addReactionsColumn(db)
        }
        // v91: each cached Chat message's rich links (DEC-143).
        m.registerMigration("v91") { db in
            try ChatStore.addRichLinksColumn(db)
        }
        // v92: each cached Chat message's attachments, and the images shown
        // for them (DEC-144).
        m.registerMigration("v92") { db in
            try ChatStore.addAttachments(db)
        }
        // v93: Chat people's photos, keyed by account and user (DEC-144).
        m.registerMigration("v93") { db in
            try ChatStore.addAvatars(db)
        }
        // v94: the Google Contacts cache (DEC-145): connected accounts with
        // their grant and sync tokens, and their saved and other contacts,
        // cascading from `account`. Empty without a Contacts consent.
        m.registerMigration("v94") { db in
            try ContactsStore.createTables(db)
        }
        // v95: linked web pages' previews, keyed by account and URL
        // (DEC-147).
        m.registerMigration("v95") { db in
            try ChatStore.addLinkPreviews(db)
        }
        // v96: Chat messages scheduled to send later from this Mac, cascading
        // from the Chat account (DEC-153).
        m.registerMigration("v96") { db in
            try ChatSchedule.createTable(db)
        }
        // v97: who each cached Chat message's @mentions name, so editing it
        // keeps them (DEC-154).
        m.registerMigration("v97") { db in
            try ChatStore.addMentionsColumn(db)
        }
        // v98: a copy of each compose card's text, written before every save
        // to Gmail, moved to the Outbox at launch if it survived (DEC-157).
        m.registerMigration("v98") { db in
            try DraftRecovery.createTable(db)
        }
        // v99: contacts' Google account ids, and their photos, fetched only
        // for people shown and cascading with each contact (DEC-161).
        m.registerMigration("v99") { db in
            try ContactPhotoStore.migrate(db)
            try db.alter(table: "message") { t in t.add(column: "senderAuthDomain", .text) }
        }
        // v100: the thread's personal level indicator (› / »), filled in for
        // the stored threads from their newest inbound message.
        m.registerMigration("v100") { db in
            try db.alter(table: "thread") { t in
                t.add(column: "personalLevel", .integer).notNull().defaults(to: 0)
            }
            var lastThread = ""
            let rows = try Row.fetchCursor(db, sql:
                "SELECT threadId, accountId, toHeader, ccHeader, fromHeader, labelIds, listUnsubscribe FROM message ORDER BY threadId, date DESC")
            while let r = try rows.next() {
                let threadId: String = r["threadId"]
                guard threadId != lastThread else { continue }
                let account: String = r["accountId"]
                let labels = Set((r["labelIds"] as String).split(whereSeparator: \.isWhitespace).map(String.init))
                // shortcut: an individually trashed message is skipped as in derive; a thread
                // trashed whole (derive keeps its messages) gets level 0 until it is derived again.
                if labels.contains("TRASH") { continue }
                let from = MessageParser.emailAddress(r["fromHeader"] as String).lowercased()
                // Same rule as `SyncEngine.isOwnOutbound`.
                if labels.contains("DRAFT") || (labels.contains("SENT") && !labels.contains("INBOX"))
                    || (from == account.lowercased() && !labels.contains("INBOX")) { continue }
                lastThread = threadId
                let level = PersonalLevel.of(to: r["toHeader"], cc: r["ccHeader"],
                                             listUnsubscribe: r["listUnsubscribe"], own: account)
                if level != .none {
                    try db.execute(sql: "UPDATE thread SET personalLevel = ? WHERE id = ?",
                                   arguments: [level.rawValue, threadId])
                }
            }
        }
        // v101: a scheduled message keeps compose's Plain text mode and the
        // labels picked in its "⋮" menu (Gmail's Label on send).
        m.registerMigration("v101") { db in
            try db.alter(table: "scheduledSend") { t in
                t.add(column: "plainText", .boolean).notNull().defaults(to: false)
                t.add(column: "labelIds", .text).notNull().defaults(to: "")
            }
        }
        return m
    }
}

// MARK: - Deletion observer

/// Reports each committed transaction that deleted at least one row, so
/// `AppDatabase` can scrub the deleted content out of the write-ahead log.
/// Watches deletes only: inserts and updates (every sync write) would turn
/// the scrub into a checkpoint after every transaction.
final class DeletionObserver: TransactionObserver {
    private let onDeletionCommitted: () -> Void
    private var sawDeletion = false

    init(_ onDeletionCommitted: @escaping () -> Void) {
        self.onDeletionCommitted = onDeletionCommitted
    }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
        if case .delete = eventKind { return true }
        return false
    }

    func databaseDidChange(with event: DatabaseEvent) {
        sawDeletion = true
        // One row is enough; skip the rest of this transaction's rows.
        stopObservingDatabaseChangesUntilNextTransaction()
    }

    func databaseDidCommit(_ db: Database) {
        guard sawDeletion else { return }
        sawDeletion = false
        onDeletionCommitted()
    }

    func databaseDidRollback(_ db: Database) {
        sawDeletion = false
    }
}

// MARK: - Shutdown ordering

/// Coordinates cancel → interrupt → await → close so GRDB/SQLCipher is not
/// torn down under active readers (EXC_BAD_ACCESS in sqlcipher_page_hmac).
enum DatabaseLifecycle {
    /// - Parameters:
    ///   - tasks: Unstructured database Tasks still holding the pool.
    ///   - interrupt: Abort long-running SQL (e.g. `DatabasePool.interrupt`).
    ///   - close: Release the pool after tasks have finished.
    static func shutDown(
        tasks: [Task<Void, Never>],
        interrupt: () -> Void,
        close: () -> Void
    ) async {
        for task in tasks { task.cancel() }
        interrupt()
        for task in tasks { await task.value }
        close()
    }

    /// Holds the in-flight termination task for `singleFlight`.
    /// MainActor-isolated so check/set of `task` is never concurrent.
    @MainActor
    final class FlightSlot {
        var task: Task<Void, Never>?
    }

    /// Single-flight wrapper matching `MailStore.prepareForTermination`:
    /// concurrent callers share one in-flight task and all await it, so a
    /// second quit cannot finish before the first close completes.
    ///
    /// `@MainActor` is load-bearing (SE-0338): a nonisolated async helper
    /// would hop to the concurrent executor, so two MainActor callers could
    /// both observe `slot.task == nil` and double-run `work`.
    @MainActor
    static func singleFlight(
        slot: FlightSlot,
        work: @escaping @MainActor () async -> Void
    ) async {
        if let existing = slot.task {
            await existing.value
            return
        }
        // No suspension between check and set — still on MainActor.
        let task = Task { @MainActor in
            await work()
        }
        slot.task = task
        await task.value
    }
}
