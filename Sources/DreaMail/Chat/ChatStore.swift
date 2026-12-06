import Foundation
import GRDB

// The Chat cache (`docs/chat-analysis.md` §9.3, DEC-119), in the encrypted
// database. Four tables, each cascading from the one before it:
// `googleChatAccount` (one row per connected account, itself cascading from
// `account`), its spaces, their members and their newest messages. A
// disconnect deletes the account's row and with it everything; removing the
// account does the same through `account`. `secure_delete` and the WAL
// scrub overwrite what goes (DEC-019).
//
// The names say "googleChat": `chatConversation` and `chatMessage` are Ask
// AI's own tables. Nothing here is read by the search index, Ask AI, MCP or
// notifications, and nothing logs (DEC-121).

struct ChatAccountRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    static let databaseTableName = "googleChatAccount"
    var accountId: String
    /// `users/{id}` of the account: tells its own messages apart.
    var userName: String?
    /// Last complete poll: the staleness note.
    var polledAt: Date?
    /// When Google stopped accepting the grant: the cache stays read-only
    /// for `ChatStore.lostGrantLifetime`, then goes (DEC-119).
    var lostAt: Date?
}

struct ChatSpaceRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    static let databaseTableName = "googleChatSpace"
    var accountId: String
    /// `spaces/{space}`.
    var name: String
    /// "SPACE" | "GROUP_CHAT" | "DIRECT_MESSAGE".
    var kind: String
    /// The space's own name, display-safe; empty for DMs.
    var displayName: String
    var lastActive: Date?
    var lastRead: Date?
    var historyOff: Bool
    var botDm: Bool
    var memberCount: Int?
    /// Last read of the whole cached window (§9.3, daily).
    var reconciledAt: Date?
    /// Last read of the members (DMs and group chats only).
    var membersAt: Date?
}

struct ChatMemberRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    static let databaseTableName = "googleChatMember"
    var accountId: String
    var spaceName: String
    /// `users/{id}`.
    var userName: String
    var displayName: String
    var isHuman: Bool
}

struct ChatMessageRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    static let databaseTableName = "googleChatMessage"
    var accountId: String
    var spaceName: String
    /// `spaces/{space}/messages/{message}`.
    var name: String
    /// `users/{id}`, when Google names the sender.
    var senderName: String?
    var senderDisplayName: String?
    var created: Date
    var updated: Date?
    /// Display-safe, at most `ChatText.messageLimit` scalars.
    var text: String
    /// "Message with a card", "Attachment: report.pdf".
    var placeholder: String?
    var threadReply: Bool
    /// An @mention of the account's user.
    var mentionsMe: Bool
    /// `spaces/{space}/threads/{thread}`: Reply in a named space answers
    /// in it (v89; nil in rows read before).
    var threadName: String? = nil
    /// Google's count per emoji (v90; stored as JSON, nil without any).
    var reactions: [ChatReaction]? = nil
    /// Google objects linked in the message (v91; stored as JSON, nil without any).
    var richLinks: [ChatRichLink]? = nil
    /// Images, files, Drive files and GIFs (v92; stored as JSON, nil without any).
    var attachments: [ChatAttachment]? = nil
    /// Who each "@Name" in `text` mentions, in order (v97; JSON). Nil in
    /// rows read before, and for a text without "@" (DEC-154).
    var mentions: [ChatCompose.Pick]? = nil
}

/// A message's image as the panel shows it (v92): an uploaded image's
/// thumbnail, re-encoded, or a GIF as its host served it. Cascades with its
/// message, so every purge of the cache deletes it too.
struct ChatImageRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    static let databaseTableName = "googleChatImage"
    var accountId: String
    var messageName: String
    /// `ChatAttachment.ref`.
    var ref: String
    var mimeType: String
    var byteCount: Int
    var storedAt: Date
    var data: Data
}

/// A person's Google photo (v93), from the `avatarUrl` a message's sender
/// or a membership gave, fetched and downscaled as the account photo
/// (`AccountPhotoFetcher`: allowlisted hosts, no token, no cookies).
/// Cascades with the Chat account row; the hourly purge drops people no
/// member row or message names any more.
struct ChatAvatarRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    static let databaseTableName = "googleChatAvatar"
    var accountId: String
    /// `users/{id}`.
    var userName: String
    /// The latest URL Google gave, already allowlisted.
    var url: String
    /// PNG; nil before the first fetch that worked.
    var imageData: Data?
    /// Last attempt that finished; nil: never fetched.
    var fetchedAt: Date?
    var lastAttemptFailed = false
}

/// A linked page's preview (v95, DEC-147), by account and normalized URL;
/// a row without a title remembers that the page has none. Cascades with
/// the Chat account row; the hourly purge drops rows past
/// `ChatLinkPreviews.lifetime`.
struct ChatLinkPreviewRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    static let databaseTableName = "googleChatLinkPreview"
    var accountId: String
    var url: String
    var fetchedAt: Date
    var title: String?
    var siteName: String?
    var summary: String?
    var imageData: Data?
    var byteCount: Int

    var preview: ChatLinkPreview? {
        title.map { ChatLinkPreview(siteName: siteName, title: $0, summary: summary, image: imageData) }
    }
}

enum ChatStore {
    /// DEC-119: the newest 200 messages per conversation, at most 30 days,
    /// 24 hours where the history is off.
    static let maxMessages = 200
    static let maxAge: TimeInterval = 30 * 24 * 3600
    static let historyOffAge: TimeInterval = 24 * 3600
    /// A grant that needs reconnecting keeps its cache this long (§7).
    static let lostGrantLifetime: TimeInterval = 7 * 24 * 3600

    static func createTables(_ db: Database) throws {
        try db.create(table: ChatAccountRecord.databaseTableName) { t in
            t.primaryKey("accountId", .text).references("account", onDelete: .cascade)
            t.column("userName", .text)
            t.column("polledAt", .datetime)
            t.column("lostAt", .datetime)
        }
        try db.create(table: ChatSpaceRecord.databaseTableName) { t in
            t.column("accountId", .text).notNull()
                .references(ChatAccountRecord.databaseTableName, onDelete: .cascade)
            t.column("name", .text).notNull()
            t.column("kind", .text).notNull()
            t.column("displayName", .text).notNull()
            t.column("lastActive", .datetime)
            t.column("lastRead", .datetime)
            t.column("historyOff", .boolean).notNull()
            t.column("botDm", .boolean).notNull()
            t.column("memberCount", .integer)
            t.column("reconciledAt", .datetime)
            t.column("membersAt", .datetime)
            t.primaryKey(["accountId", "name"])
        }
        try db.create(table: ChatMemberRecord.databaseTableName) { t in
            t.column("accountId", .text).notNull()
            t.column("spaceName", .text).notNull()
            t.column("userName", .text).notNull()
            t.column("displayName", .text).notNull()
            t.column("isHuman", .boolean).notNull()
            t.primaryKey(["accountId", "spaceName", "userName"])
            t.foreignKey(["accountId", "spaceName"], references: ChatSpaceRecord.databaseTableName,
                         onDelete: .cascade)
        }
        try db.create(table: ChatMessageRecord.databaseTableName) { t in
            t.column("accountId", .text).notNull()
            t.column("spaceName", .text).notNull()
            t.column("name", .text).notNull()
            t.column("senderName", .text)
            t.column("senderDisplayName", .text)
            t.column("created", .datetime).notNull()
            t.column("updated", .datetime)
            t.column("text", .text).notNull()
            t.column("placeholder", .text)
            t.column("threadReply", .boolean).notNull()
            t.column("mentionsMe", .boolean).notNull()
            t.primaryKey(["accountId", "name"])
            t.foreignKey(["accountId", "spaceName"], references: ChatSpaceRecord.databaseTableName,
                         onDelete: .cascade)
        }
        try db.create(index: "googleChatMessage_space_created", on: ChatMessageRecord.databaseTableName,
                      columns: ["accountId", "spaceName", "created"])
    }

    /// v89: each message's thread, for replies in named spaces.
    static func addThreadColumn(_ db: Database) throws {
        try db.alter(table: ChatMessageRecord.databaseTableName) { t in
            t.add(column: "threadName", .text)
        }
    }

    /// v90: each message's reaction counts.
    static func addReactionsColumn(_ db: Database) throws {
        try db.alter(table: ChatMessageRecord.databaseTableName) { t in
            t.add(column: "reactions", .text)
        }
    }

    /// v91: each message's rich links (Drive, Meet, Calendar, Chat, Gmail).
    /// v97: who each message's @mentions name, to edit it (DEC-154).
    static func addMentionsColumn(_ db: Database) throws {
        try db.alter(table: ChatMessageRecord.databaseTableName) { t in
            t.add(column: "mentions", .text)
        }
    }

    static func addRichLinksColumn(_ db: Database) throws {
        try db.alter(table: ChatMessageRecord.databaseTableName) { t in
            t.add(column: "richLinks", .text)
        }
    }

    /// v92: each message's attachments, and the images shown for them.
    static func addAttachments(_ db: Database) throws {
        try db.alter(table: ChatMessageRecord.databaseTableName) { t in
            t.add(column: "attachments", .text)
        }
        try db.create(table: ChatImageRecord.databaseTableName) { t in
            t.column("accountId", .text).notNull()
            t.column("messageName", .text).notNull()
            t.column("ref", .text).notNull()
            t.column("mimeType", .text).notNull()
            t.column("byteCount", .integer).notNull()
            t.column("storedAt", .datetime).notNull()
            // Last: the small columns stay in the row's own page.
            t.column("data", .blob).notNull()
            t.primaryKey(["accountId", "messageName", "ref"])
            t.foreignKey(["accountId", "messageName"], references: ChatMessageRecord.databaseTableName,
                         columns: ["accountId", "name"], onDelete: .cascade)
        }
    }

    /// v93: people's photos (`ChatAvatarRecord`).
    static func addAvatars(_ db: Database) throws {
        try db.create(table: ChatAvatarRecord.databaseTableName) { t in
            t.column("accountId", .text).notNull()
                .references(ChatAccountRecord.databaseTableName, onDelete: .cascade)
            t.column("userName", .text).notNull()
            t.column("url", .text).notNull()
            t.column("imageData", .blob)
            t.column("fetchedAt", .datetime)
            t.column("lastAttemptFailed", .boolean).notNull().defaults(to: false)
            t.primaryKey(["accountId", "userName"])
        }
    }

    /// v95: linked pages' previews (`ChatLinkPreviewRecord`).
    static func addLinkPreviews(_ db: Database) throws {
        try db.create(table: ChatLinkPreviewRecord.databaseTableName) { t in
            t.column("accountId", .text).notNull()
                .references(ChatAccountRecord.databaseTableName, onDelete: .cascade)
            t.column("url", .text).notNull()
            t.column("fetchedAt", .datetime).notNull()
            t.column("title", .text)
            t.column("siteName", .text)
            t.column("summary", .text)
            t.column("byteCount", .integer).notNull()
            t.column("imageData", .blob)
            t.primaryKey(["accountId", "url"])
        }
    }

    // MARK: Link previews

    /// The stored preview of `url` (or its "no preview"), while fresh.
    static func linkPreview(_ db: Database, accountId: String, url: String, now: Date) throws -> ChatLinkPreviewRecord? {
        try ChatLinkPreviewRecord.filter(Column("accountId") == accountId && Column("url") == url
                                         && Column("fetchedAt") >= now.addingTimeInterval(-ChatLinkPreviews.lifetime))
            .fetchOne(db)
    }

    /// Keeps a preview (nil: the page has none) for a connected account,
    /// then drops the oldest past the budget.
    static func saveLinkPreview(_ db: Database, accountId: String, url: String, preview: ChatLinkPreview?,
                                at: Date, budget: Int = ChatLinkPreviews.budgetBytes) throws {
        guard try ChatAccountRecord.exists(db, key: accountId) else { return }
        let bytes = (preview?.image?.count ?? 0) + url.utf8.count + (preview?.title.utf8.count ?? 0)
            + (preview?.siteName?.utf8.count ?? 0) + (preview?.summary?.utf8.count ?? 0)
        try ChatLinkPreviewRecord(accountId: accountId, url: url, fetchedAt: at, title: preview?.title,
                                  siteName: preview?.siteName, summary: preview?.summary,
                                  imageData: preview?.image, byteCount: bytes).save(db)
        try db.execute(sql: """
            DELETE FROM googleChatLinkPreview WHERE rowid IN (
                SELECT rowid FROM (
                    SELECT rowid, SUM(byteCount) OVER (ORDER BY fetchedAt DESC, rowid DESC) AS total
                    FROM googleChatLinkPreview)
                WHERE total > ?)
            """, arguments: [budget])
    }

    /// "Deleted means gone": a preview no cached message of its account
    /// links to any more (deleted, expired, purged) goes too.
    static func purgeUnlinkedPreviews(_ db: Database) throws {
        let stored = try Row.fetchAll(db, sql: "SELECT accountId, url FROM googleChatLinkPreview")
        guard !stored.isEmpty else { return }
        var linked: Set<String> = []
        for row in try Row.fetchAll(db, sql: """
            SELECT accountId, text FROM googleChatMessage WHERE text LIKE '%https:%'
            """) {
            let accountId: String = row["accountId"], text: String = row["text"]
            for url in ChatMarkup.linkURLs(ChatMarkup.parse(text, syntax: .chat)) {
                if let key = ChatLinkPreviews.normalized(url) { linked.insert(accountId + "|" + key) }
            }
        }
        for row in stored {
            let accountId: String = row["accountId"], url: String = row["url"]
            guard !linked.contains(accountId + "|" + url) else { continue }
            _ = try ChatLinkPreviewRecord.deleteOne(db, key: ["accountId": accountId, "url": url])
        }
    }

    // MARK: Photos

    /// Drawn at 32 pt: 64 retina pixels.
    static let avatarPixels = 64

    /// Keeps the photo URL each person comes with. Only an allowlisted URL
    /// counts; a person without one keeps the last one known. A new URL is
    /// fetched at the next refresh (24 h), not at once: Google may give a
    /// new spelling of the same photo on every read.
    static func noteAvatars(_ db: Database, accountId: String, users: [GChatUser]) throws {
        for user in users {
            guard let userName = user.name, userName.hasPrefix("users/"),
                  let url = AccountPhotoPolicy.validatedURL(user.avatarUrl) else { continue }
            try db.execute(sql: """
                INSERT INTO googleChatAvatar (accountId, userName, url) VALUES (?, ?, ?)
                ON CONFLICT(accountId, userName) DO UPDATE SET url = excluded.url
                WHERE googleChatAvatar.url IS NOT excluded.url
                """, arguments: [accountId, userName, url.absoluteString])
        }
    }

    /// The photos due a refresh, never-fetched first.
    static func dueAvatars(_ db: Database, accountId: String, now: Date) throws -> [ChatAvatarRecord] {
        try ChatAvatarRecord.filter(Column("accountId") == accountId)
            .order(Column("fetchedAt")).fetchAll(db)
            .filter { AccountPhotoPolicy.isDue(fetchedAt: $0.fetchedAt, failed: $0.lastAttemptFailed,
                                               hasImage: $0.imageData != nil, now: now) }
    }

    /// One attempt's result, kept only while the row still has the URL
    /// fetched. A failure keeps the photo already stored.
    static func saveAvatar(_ db: Database, accountId: String, userName: String, url: String,
                           image: Data?, at: Date) throws {
        if let image {
            try db.execute(sql: """
                UPDATE googleChatAvatar SET imageData = ?, fetchedAt = ?, lastAttemptFailed = 0
                WHERE accountId = ? AND userName = ? AND url = ?
                """, arguments: [image, at, accountId, userName, url])
        } else {
            try db.execute(sql: """
                UPDATE googleChatAvatar SET fetchedAt = ?, lastAttemptFailed = 1
                WHERE accountId = ? AND userName = ? AND url = ?
                """, arguments: [at, accountId, userName, url])
        }
    }

    /// Stored photos by "account|users/{id}".
    static func avatarImages(_ db: Database) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for row in try ChatAvatarRecord.filter(Column("imageData") != nil).fetchAll(db) {
            if let data = row.imageData { out[row.accountId + "|" + row.userName] = data }
        }
        return out
    }

    // MARK: Images

    /// Image bytes kept for Chat in all.
    static let imageBudgetBytes = 100 * 1_024 * 1_024

    /// `mimeType` of a row with no bytes: an image that can never be shown
    /// (too large, not an image), not downloaded again. It goes with its
    /// message like the others.
    static let refusedImage = ""

    static func image(_ db: Database, accountId: String, message: String, ref: String) throws -> ChatImageRecord? {
        try ChatImageRecord.fetchOne(db, key: ["accountId": accountId, "messageName": message, "ref": ref])
    }

    /// Keeps an image (or its refusal) of a message still cached, with
    /// `ref` among its attachments; then the oldest images go past the
    /// budget. Nothing is written otherwise: a message deleted while the
    /// download ran never comes back.
    static func saveImage(_ db: Database, accountId: String, message: String, ref: String,
                          mimeType: String, data: Data, at: Date, budget: Int = imageBudgetBytes) throws {
        guard data.isEmpty == (mimeType == refusedImage), data.count <= ChatAttachments.maxImageBytes,
              let row = try ChatMessageRecord.fetchOne(db, key: ["accountId": accountId, "name": message]),
              (row.attachments ?? []).contains(where: { $0.ref == ref && $0.isImage }) else { return }
        try ChatImageRecord(accountId: accountId, messageName: message, ref: ref, mimeType: mimeType,
                            byteCount: data.count, storedAt: at, data: data).save(db)
        // shortcut: the oldest stored go first, not the least recently
        // shown; add a "used" mark if the budget is reached in practice.
        try db.execute(sql: """
            DELETE FROM googleChatImage WHERE rowid IN (
                SELECT rowid FROM (
                    SELECT rowid, SUM(byteCount) OVER (ORDER BY storedAt DESC, rowid DESC) AS total
                    FROM googleChatImage)
                WHERE total > ?)
            """, arguments: [budget])
    }

    /// A message just sent, from Google's answer, so it shows before the
    /// next poll. Nothing when the conversation is no longer cached.
    static func saveSent(_ db: Database, accountId: String, space: String, message: GChatMessage,
                         userName: String?) throws {
        guard message.name.hasPrefix(space + "/messages/"),
              try ChatSpaceRecord.fetchOne(db, key: ["accountId": accountId, "name": space]) != nil,
              let record = record(message, accountId: accountId, space: space, userName: userName) else { return }
        try record.save(db)
    }

    /// One of the user's own cached messages, by name: what may be edited
    /// or deleted (DEC-154). Nil for anyone else's, or when the account's
    /// id is not known.
    static func ownMessage(_ db: Database, accountId: String, name: String) throws -> ChatMessageRecord? {
        guard let me = try account(db, accountId: accountId)?.userName,
              let row = try ChatMessageRecord.fetchOne(db, key: ["accountId": accountId, "name": name]),
              row.senderName == me else { return nil }
        return row
    }

    /// The text Google now has for an edited message, shown "Edited" at
    /// once; the next read brings Google's copy.
    static func saveEdited(_ db: Database, accountId: String, name: String, text: String,
                           mentions: [ChatCompose.Pick]?, at: Date) throws {
        guard var row = try ChatMessageRecord.fetchOne(db, key: ["accountId": accountId, "name": name]) else { return }
        row.text = ChatText.body(text)
        row.mentions = mentions
        row.updated = at
        try row.update(db)
        // A link taken out of the text takes its preview along.
        try purgeUnlinkedPreviews(db)
    }

    /// A deleted message goes with its images (cascade) and the link
    /// previews no other message links to ("deleted means gone").
    static func deleteMessage(_ db: Database, accountId: String, name: String) throws {
        _ = try ChatMessageRecord.deleteOne(db, key: ["accountId": accountId, "name": name])
        try purgeUnlinkedPreviews(db)
    }

    // MARK: Connection

    /// A consent accepted: the account's row, kept (with its cache) when it
    /// reconnects after losing the grant.
    static func connect(_ db: Database, accountId: String, userName: String?) throws {
        try db.execute(sql: """
            INSERT INTO googleChatAccount (accountId, userName) VALUES (?, ?)
            ON CONFLICT(accountId) DO UPDATE SET userName = excluded.userName, lostAt = NULL
            """, arguments: [accountId, userName])
    }

    /// Disconnect: the row goes, and every space, member and message with
    /// it.
    static func forget(_ db: Database, accountId: String) throws {
        _ = try ChatAccountRecord.deleteOne(db, key: accountId)
    }

    static func account(_ db: Database, accountId: String) throws -> ChatAccountRecord? {
        try ChatAccountRecord.fetchOne(db, key: accountId)
    }

    /// Google refused the account or the app: the cache goes at once, the
    /// row stays so the panel can say why (DEC-119).
    static func wipe(_ db: Database, accountId: String) throws {
        _ = try ChatSpaceRecord.filter(Column("accountId") == accountId).deleteAll(db)
        _ = try ChatAvatarRecord.filter(Column("accountId") == accountId).deleteAll(db)
        _ = try ChatLinkPreviewRecord.filter(Column("accountId") == accountId).deleteAll(db)
    }

    static func markPolled(_ db: Database, accountId: String, at: Date) throws {
        try db.execute(sql: "UPDATE googleChatAccount SET polledAt = ?, lostAt = NULL WHERE accountId = ?",
                       arguments: [at, accountId])
    }

    /// The grant needs reconnecting: the clock of `lostGrantLifetime`
    /// starts at the first time it is seen.
    static func markLost(_ db: Database, accountId: String, at: Date) throws {
        try db.execute(sql: "UPDATE googleChatAccount SET lostAt = ? WHERE accountId = ? AND lostAt IS NULL",
                       arguments: [at, accountId])
    }

    // MARK: Writes after a poll

    /// The complete space list: new spaces come in, listed ones are
    /// updated (their read state, members and reconciliation kept), the
    /// others go with their messages. Returns the names of the spaces whose
    /// last activity moved, or that are new. Nothing is written for an
    /// account no longer connected.
    @discardableResult
    static func saveSpaces(_ db: Database, accountId: String, spaces: [GChatSpace]) throws -> Set<String> {
        guard try account(db, accountId: accountId) != nil else { return [] }
        let existing = Dictionary(
            try ChatSpaceRecord.filter(Column("accountId") == accountId).fetchAll(db).map { ($0.name, $0) },
            uniquingKeysWith: { a, _ in a })
        let listed = Dictionary(spaces.filter { ChatClient.isSpaceName($0.name) }.map { ($0.name, $0) },
                                uniquingKeysWith: { a, _ in a })
        for gone in existing.keys where listed[gone] == nil {
            _ = try ChatSpaceRecord.deleteOne(db, key: ["accountId": accountId, "name": gone])
        }
        var moved = Set<String>()
        for (name, space) in listed {
            let old = existing[name]
            let lastActive = space.lastActiveTime.flatMap(ChatClient.parseTime)
            if old == nil || old?.lastActive != lastActive { moved.insert(name) }
            try ChatSpaceRecord(
                accountId: accountId, name: name, kind: space.spaceType ?? "SPACE",
                displayName: ChatText.line(space.displayName ?? ""),
                lastActive: lastActive, lastRead: old?.lastRead,
                historyOff: space.spaceHistoryState == "HISTORY_OFF", botDm: space.singleUserBotDm == true,
                memberCount: space.membershipCount?.joinedDirectHumanUserCount,
                reconciledAt: old?.reconciledAt, membersAt: old?.membersAt
            ).save(db)
        }
        return moved
    }

    /// The space left (404): it goes with its messages.
    static func deleteSpace(_ db: Database, accountId: String, space: String) throws {
        _ = try ChatSpaceRecord.deleteOne(db, key: ["accountId": accountId, "name": space])
    }

    static func saveReadState(_ db: Database, accountId: String, space: String, lastRead: Date?) throws {
        try db.execute(sql: "UPDATE googleChatSpace SET lastRead = ? WHERE accountId = ? AND name = ?",
                       arguments: [lastRead, accountId, space])
    }

    /// Puts back the read time a refused mark-read replaced, only if the
    /// row still holds the one written then.
    static func restoreReadState(_ db: Database, accountId: String, space: String, lastRead: Date?,
                                 ifStill written: Date) throws {
        try db.execute(sql: """
            UPDATE googleChatSpace SET lastRead = ? WHERE accountId = ? AND name = ? AND lastRead = ?
            """, arguments: [lastRead, accountId, space, written])
    }

    static func saveMembers(_ db: Database, accountId: String, space: String, members: [GChatUser],
                            at: Date) throws {
        guard try ChatSpaceRecord.fetchOne(db, key: ["accountId": accountId, "name": space]) != nil else { return }
        _ = try ChatMemberRecord
            .filter(Column("accountId") == accountId && Column("spaceName") == space).deleteAll(db)
        for user in members {
            guard let userName = user.name, !userName.isEmpty else { continue }
            try ChatMemberRecord(accountId: accountId, spaceName: space, userName: userName,
                                 displayName: ChatText.line(user.displayName ?? ""),
                                 isHuman: user.type != "BOT").save(db)
        }
        try noteAvatars(db, accountId: accountId, users: members)
        try db.execute(sql: "UPDATE googleChatSpace SET membersAt = ? WHERE accountId = ? AND name = ?",
                       arguments: [at, accountId, space])
    }

    /// The newest `pageSize` messages as Google returned them (newest
    /// first, deleted ones included): they replace the cached rows of the
    /// span they cover. A deleted message's row goes ("deleted means gone",
    /// DEC-019), and so does a cached one Google no longer lists in that
    /// span. Fewer than `pageSize` messages is the whole history: every
    /// other row goes. A read of the whole window (`ChatClient.cacheWindow`),
    /// or of the whole history, counts as the reconciliation (§9.3).
    static func saveMessages(_ db: Database, accountId: String, space: String, messages: [GChatMessage],
                             pageSize: Int, userName: String?, at: Date) throws {
        guard try ChatSpaceRecord.fetchOne(db, key: ["accountId": accountId, "name": space]) != nil else { return }
        var kept: [ChatMessageRecord] = []
        var deleted: [String] = []
        for message in messages where message.name.hasPrefix(space + "/messages/") {
            if message.deletionMetadata != nil {
                deleted.append(message.name)
            } else if let record = record(message, accountId: accountId, space: space, userName: userName) {
                kept.append(record)
            }
        }
        let changesBefore = db.totalChangesCount
        let scope = ChatMessageRecord.filter(Column("accountId") == accountId && Column("spaceName") == space)
        _ = try scope.filter(deleted.contains(Column("name"))).deleteAll(db)
        // A full page covers back to its oldest message, deleted ones
        // included: older rows may still exist on Google.
        let covered = messages.count >= pageSize
            ? messages.compactMap { $0.createTime.flatMap(ChatClient.parseTime) }.min() ?? .distantFuture
            : nil
        var stale = scope.filter(!kept.map(\.name).contains(Column("name")))
        if let covered { stale = stale.filter(Column("created") >= covered) }
        _ = try stale.deleteAll(db)
        // Only rows that differ are written: the open conversation is read
        // every 3 s and mostly brings back what is cached (DEC-152).
        let cached = Dictionary(try scope.filter(kept.map(\.name).contains(Column("name"))).fetchAll(db)
            .map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        // Compared as stored: a date read back can differ below the
        // millisecond the column keeps.
        for record in kept where try cached[record.name]?.databaseDictionary != record.databaseDictionary {
            try record.save(db)
        }
        try noteAvatars(db, accountId: accountId, users: messages.compactMap { message in
            message.deletionMetadata == nil && message.name.hasPrefix(space + "/messages/") ? message.sender : nil
        })
        // A short read that changed nothing leaves `reconciledAt` alone: at
        // worst the daily reconciliation reads the window once more, and
        // that read (`cacheWindow`) always counts.
        let unchanged = db.totalChangesCount == changesBefore
        if pageSize >= ChatClient.cacheWindow || (messages.count < pageSize && !unchanged) {
            try db.execute(sql: "UPDATE googleChatSpace SET reconciledAt = ? WHERE accountId = ? AND name = ?",
                           arguments: [at, accountId, space])
        }
    }

    /// The row a message becomes, display-safe; nil without a time.
    static func record(_ message: GChatMessage, accountId: String, space: String,
                       userName: String?) -> ChatMessageRecord? {
        guard let created = message.createTime.flatMap(ChatClient.parseTime) else { return nil }
        let updated = message.lastUpdateTime.flatMap(ChatClient.parseTime)
        // What the panel cannot show stays a placeholder.
        let (attachments, others) = ChatAttachments.extract(message)
        let files = others.filter { !$0.isEmpty }
        var placeholder: String?
        if !(message.cardsV2 ?? []).isEmpty {
            placeholder = "Message with a card"
        } else if !files.isEmpty {
            placeholder = ChatText.line("Attachment: " + files.joined(separator: ", "), limit: 500)
        } else if !others.isEmpty {
            placeholder = "Attachment"
        }
        let rich = ChatRichLinks.extract(message)
        let mentionsMe = userName.map { me in
            (message.annotations ?? []).contains { $0.type == "USER_MENTION" && $0.userMention?.user?.name == me }
        } ?? false
        return ChatMessageRecord(
            accountId: accountId, spaceName: space, name: message.name,
            senderName: message.sender?.name,
            senderDisplayName: message.sender?.displayName.map { ChatText.line($0) },
            created: created, updated: updated.flatMap { $0 > created ? $0 : nil },
            text: ChatText.body(rich.text), placeholder: placeholder,
            threadReply: message.threadReply == true, mentionsMe: mentionsMe,
            threadName: message.thread?.name.flatMap { ChatClient.isThreadName($0, in: space) ? $0 : nil },
            reactions: Optional(ChatReactions.summaries(message)).flatMap { $0.isEmpty ? nil : $0 },
            richLinks: rich.links.isEmpty ? nil : rich.links,
            attachments: attachments.isEmpty ? nil : attachments,
            mentions: mentions(message, text: message.text ?? ""))
    }

    /// Google's USER_MENTION annotations as picks: the "@Name" each covers
    /// (a UTF-16 range into `text`) and whom it names, in text order. Nil
    /// for a text without "@".
    static func mentions(_ message: GChatMessage, text: String) -> [ChatCompose.Pick]? {
        guard text.contains("@") else { return nil }
        let units = Array(text.utf16)
        return (message.annotations ?? [])
            .filter { $0.type == "USER_MENTION" }
            .sorted { ($0.startIndex ?? 0) < ($1.startIndex ?? 0) }
            .compactMap { annotation -> ChatCompose.Pick? in
                guard let user = annotation.userMention?.user?.name, user.hasPrefix("users/"),
                      let start = annotation.startIndex, let length = annotation.length,
                      start >= 0, length > 1, start + length <= units.count else { return nil }
                let token = String(decoding: units[start..<start + length], as: UTF16.self)
                return token.hasPrefix("@") ? ChatCompose.Pick(token: token, user: user) : nil
            }
    }

    // MARK: Purges

    /// At launch, whatever the network: the retention rules; with the
    /// switch off, the whole cache, which nothing could purge or disconnect
    /// in such a build (DEC-019).
    static func purgeAtLaunch(_ db: Database, enabled: Bool, now: Date) throws {
        guard enabled else {
            try db.execute(sql: "DELETE FROM googleChatAccount")
            return
        }
        try purge(db, now: now)
    }

    /// The retention rules, without the network (§9.3): at launch and on a
    /// timer, whatever the grant or the connection. Messages older than 30
    /// days, older than 24 hours where the history is off, past the newest
    /// 200 of their space; and the whole cache of an account whose grant
    /// was lost more than 7 days ago.
    static func purge(_ db: Database, now: Date) throws {
        try db.execute(sql: "DELETE FROM googleChatMessage WHERE created < ?",
                       arguments: [now.addingTimeInterval(-maxAge)])
        try db.execute(sql: """
            DELETE FROM googleChatMessage
            WHERE created < ?
              AND EXISTS (SELECT 1 FROM googleChatSpace s
                          WHERE s.accountId = googleChatMessage.accountId
                            AND s.name = googleChatMessage.spaceName AND s.historyOff)
            """, arguments: [now.addingTimeInterval(-historyOffAge)])
        try db.execute(sql: """
            DELETE FROM googleChatMessage
            WHERE rowid IN (
                SELECT rowid FROM (
                    SELECT rowid, ROW_NUMBER() OVER (PARTITION BY accountId, spaceName
                                                     ORDER BY created DESC, name DESC) AS rank
                    FROM googleChatMessage)
                WHERE rank > ?)
            """, arguments: [maxMessages])
        try db.execute(sql: """
            DELETE FROM googleChatSpace
            WHERE accountId IN (SELECT accountId FROM googleChatAccount WHERE lostAt < ?)
            """, arguments: [now.addingTimeInterval(-lostGrantLifetime)])
        try db.execute(sql: "DELETE FROM googleChatLinkPreview WHERE fetchedAt < ?",
                       arguments: [now.addingTimeInterval(-ChatLinkPreviews.lifetime)])
        try purgeUnlinkedPreviews(db)
        // Photos of people no cached member row or message names any more.
        try db.execute(sql: """
            DELETE FROM googleChatAvatar
            WHERE (accountId, userName) NOT IN (
                SELECT accountId, userName FROM googleChatMember
                UNION
                SELECT accountId, senderName FROM googleChatMessage WHERE senderName IS NOT NULL)
            """)
    }

    // MARK: Reads

    /// Every cached conversation as the list shows it: its name (a DM's
    /// from its other member), last message, unread and mention state.
    static func spaces(_ db: Database) throws -> [ChatSpaceItem] {
        let accounts = Dictionary(try ChatAccountRecord.fetchAll(db).map { ($0.accountId, $0) },
                                  uniquingKeysWith: { a, _ in a })
        let rows = try ChatSpaceRecord.fetchAll(db)
        let members = Dictionary(grouping: try ChatMemberRecord.fetchAll(db)) { $0.accountId + "|" + $0.spaceName }
        let newest = try ChatMessageRecord.fetchAll(db, sql: """
            SELECT m.* FROM googleChatMessage m
            JOIN (SELECT accountId, spaceName, MAX(created) AS c FROM googleChatMessage
                  GROUP BY accountId, spaceName) n
              ON m.accountId = n.accountId AND m.spaceName = n.spaceName AND m.created = n.c
            """)
        let last = Dictionary(newest.map { ($0.accountId + "|" + $0.spaceName, $0) }, uniquingKeysWith: { a, _ in a })
        // Messages from someone else after the read time; own messages
        // never count (§12). Without the account's id, all count.
        let unreadRows = try Row.fetchAll(db, sql: """
            SELECT m.accountId, m.spaceName, MAX(m.mentionsMe) AS mention
            FROM googleChatMessage m
            JOIN googleChatSpace s ON s.accountId = m.accountId AND s.name = m.spaceName
            JOIN googleChatAccount a ON a.accountId = m.accountId
            WHERE (a.userName IS NULL OR m.senderName IS NULL OR m.senderName != a.userName)
              AND (s.lastRead IS NULL OR m.created > s.lastRead)
            GROUP BY m.accountId, m.spaceName
            """)
        var unread: [String: Bool] = [:]
        for row in unreadRows {
            let account: String = row["accountId"], space: String = row["spaceName"]
            unread[account + "|" + space] = (row["mention"] as Int?) == 1
        }
        return rows.map { row in
            let key = row.accountId + "|" + row.name
            let me = accounts[row.accountId]?.userName
            let kind = Self.kind(row.kind)
            let names = members[key] ?? []
            let isUnread: Bool
            if last[key] != nil {
                isUnread = unread[key] != nil
            } else {
                // Nothing cached yet: the PR 1 rule, on activity alone.
                isUnread = row.lastActive.map { $0.timeIntervalSince1970 > 0 && $0 > (row.lastRead ?? .distantPast) }
                    ?? false
            }
            return ChatSpaceItem(
                accountId: row.accountId, name: row.name, kind: kind,
                displayName: displayName(row, kind: kind, members: names, me: me),
                lastActive: row.lastActive,
                preview: last[key].map { preview($0, me: me, members: names) },
                unread: isUnread, mentioned: unread[key] == true,
                isBotDm: row.botDm, historyOff: row.historyOff, memberCount: row.memberCount,
                dmUser: kind == .directMessage
                    ? names.first { $0.isHuman && $0.userName != me }?.userName : nil)
        }
    }

    /// One conversation's cached messages, oldest first.
    static func messages(_ db: Database, accountId: String, space: String) throws -> [ChatMessageItem] {
        guard let row = try ChatSpaceRecord.fetchOne(db, key: ["accountId": accountId, "name": space]) else {
            return []
        }
        let me = try account(db, accountId: accountId)?.userName
        let members = try ChatMemberRecord
            .filter(Column("accountId") == accountId && Column("spaceName") == space).fetchAll(db)
        let records = try ChatMessageRecord
            .filter(Column("accountId") == accountId && Column("spaceName") == space)
            .order(Column("created"), Column("name")).fetchAll(db)
        return records.map { record in
            let own = me != nil && record.senderName == me
            return ChatMessageItem(
                id: record.name, senderName: own ? "You" : senderName(record, members: members),
                isOwn: own, senderUser: record.senderName, created: record.created, text: record.text,
                edited: record.updated != nil, placeholder: record.placeholder,
                threadReply: record.threadReply, threadName: record.threadName,
                reactions: record.reactions ?? [], richLinks: record.richLinks ?? [],
                attachments: record.attachments ?? [], mentions: record.mentions,
                unread: !own && record.created > (row.lastRead ?? .distantPast))
        }
    }

    /// The newest message's time: what marking read sends.
    static func newestMessage(_ db: Database, accountId: String, space: String) throws -> Date? {
        try Date.fetchOne(db, sql: """
            SELECT MAX(created) FROM googleChatMessage WHERE accountId = ? AND spaceName = ?
            """, arguments: [accountId, space])
    }

    static func kind(_ spaceType: String) -> ChatSpaceKind {
        switch spaceType {
        case "DIRECT_MESSAGE": return .directMessage
        case "GROUP_CHAT": return .groupChat
        default: return .space
        }
    }

    /// The space's own name; for a DM its other member, for an unnamed
    /// group chat the other members' first names ("Ada, Bo, Cy", §10.3).
    static func displayName(_ row: ChatSpaceRecord, kind: ChatSpaceKind, members: [ChatMemberRecord],
                            me: String?) -> String {
        if !row.displayName.isEmpty { return row.displayName }
        let others = members.filter { $0.isHuman && $0.userName != me && !$0.displayName.isEmpty }
            .map(\.displayName)
        switch kind {
        case .directMessage:
            return others.first ?? kind.title
        case .groupChat, .space:
            let first = others.map { $0.split(separator: " ").first.map(String.init) ?? $0 }
            return first.isEmpty ? kind.title : first.joined(separator: ", ")
        }
    }

    static func senderName(_ record: ChatMessageRecord, members: [ChatMemberRecord]) -> String {
        if let name = record.senderName,
           let member = members.first(where: { $0.userName == name && !$0.displayName.isEmpty }) {
            return member.displayName
        }
        if let name = record.senderDisplayName, !name.isEmpty { return name }
        return "Someone"
    }

    /// The names the cache knows for `users`: a member's, else one a
    /// message gave its sender. Who reacted (§10.4).
    static func displayNames(_ db: Database, accountId: String, users: [String]) throws -> [String: String] {
        var out: [String: String] = [:]
        let members = try ChatMemberRecord
            .filter(Column("accountId") == accountId && users.contains(Column("userName"))).fetchAll(db)
        for member in members where !member.displayName.isEmpty { out[member.userName] = member.displayName }
        let senders = try ChatMessageRecord
            .filter(Column("accountId") == accountId && users.contains(Column("senderName"))
                    && Column("senderDisplayName") != nil).fetchAll(db)
        for record in senders {
            guard let user = record.senderName, out[user] == nil,
                  let name = record.senderDisplayName, !name.isEmpty else { continue }
            out[user] = name
        }
        return out
    }

    /// The people the compose box's @mention list offers (DEC-150): the
    /// space's cached human members but the account itself, named by
    /// `ChatCompose.name` (member, then sender name, then id), by name.
    static func mentionMembers(_ db: Database, accountId: String, space: String) throws -> [ChatMember] {
        let me = try account(db, accountId: accountId)?.userName
        let rows = try ChatMemberRecord
            .filter(Column("accountId") == accountId && Column("spaceName") == space && Column("isHuman") == true)
            // Only `users/{digits}`: the name goes into the `<users/…>` sent.
            .fetchAll(db).filter { $0.userName != me && ChatClient.isUserName($0.userName) }
        let senders = try displayNames(db, accountId: accountId, users: rows.map(\.userName))
        return rows.map { row in
            ChatMember(user: row.userName,
                       name: ChatCompose.name(display: row.displayName, sender: senders[row.userName], user: row.userName))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// "Ada: text", "You: text", one plain line.
    static func preview(_ record: ChatMessageRecord, me: String?, members: [ChatMemberRecord]) -> String {
        let own = me != nil && record.senderName == me
        let who = own ? "You" : senderName(record, members: members).split(separator: " ").first.map(String.init)
            ?? "Someone"
        let files = (record.attachments ?? []).map(\.name).joined(separator: ", ")
        let body = record.text.isEmpty ? (record.placeholder ?? files) : ChatMarkup.plain(ChatMarkup.parse(record.text))
        return ChatText.line(who + ": " + body)
    }
}
