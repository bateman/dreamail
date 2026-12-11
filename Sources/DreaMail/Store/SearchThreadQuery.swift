import Foundation
import GRDB

/// Thread query for a committed search (the search branch of
/// `MailStore.reloadThreads`).
///
/// Extracted from `MailStore` so hostless unit tests run the production SQL
/// against an in-memory database — same pattern as `SearchFTS` and
/// `ThreadListQuery`. `MailStore` only snapshots its MainActor state into a
/// `Context` and calls `fetch`.
///
/// The `SearchQuery` tree becomes one WHERE clause. Every value the user
/// typed is a bound argument; only fixed column names and SQL written here
/// are interpolated (the search text is a trust boundary).
enum SearchThreadQuery {
    /// MainActor state the query needs, captured before the pool read.
    struct Context {
        /// Every known label (all accounts) for `label:` name resolution.
        var labels: [LabelRow] = []
        /// Threads just marked read/unread: they stay listed under
        /// `is:unread` / `is:read` (same as filter chips).
        var keepIds: [String] = []
        /// Just-unstarred threads: they stay under `is:starred` until the
        /// search is cleared (read-state keepIds parity).
        var starKeepIds: [String] = []
        /// Sidebar account focus; nil searches every account.
        var accountId: String?
        /// For a query only Gmail can answer (`SearchQuery.needsServer`):
        /// the threads Gmail's search returned for it ("Search all of Gmail").
        var serverThreadIds: [String] = []
    }

    /// Threads matching `search`, without ORDER BY / LIMIT.
    static func request(search: String, db: Database,
                        context: Context) throws -> QueryInterfaceRequest<MailThread> {
        let parsed = SearchQuery.parse(search)
        var q = MailThread.all()
        if parsed.needsServer {
            // The local data cannot answer it: list what Gmail returned,
            // within the scope the query names (a trashed row stays gone).
            q = q.filter(context.serverThreadIds.contains(Column("id")))
                .filter(sql: "(\(locationSQL(parsed.location)))")
        } else {
            SearchFold.install(db)
            let (sql, arguments) = try condition(parsed.root, db: db, context: context)
            q = q.filter(sql: "(\(sql))", arguments: arguments)
            // Gmail search excludes trash/spam unless the query names
            // in:trash / in:spam / in:anywhere. Without this, optimistic trash
            // removes the row and the async reload immediately brings it back.
            if parsed.location == .standard {
                q = q.filter(sql: "(\(locationSQL(.standard)))")
            }
        }
        if let accountId = context.accountId {
            q = q.filter(Column("accountId") == accountId)
        }
        return q
    }

    /// The SQL of one node of the parsed query.
    static func condition(_ node: SearchNode, db: Database,
                          context: Context) throws -> (String, StatementArguments) {
        switch node {
        case .all(let items), .any(let items):
            if items.isEmpty {
                if case .all = node { return ("1", []) }
                return ("0", [])
            }
            var parts: [String] = []
            var arguments = StatementArguments()
            for item in items {
                let (sql, args) = try condition(item, db: db, context: context)
                parts.append("(\(sql))")
                arguments += args
            }
            if case .all = node { return (parts.joined(separator: " AND "), arguments) }
            return (parts.joined(separator: " OR "), arguments)
        case .not(let inner):
            let (sql, arguments) = try condition(inner, db: db, context: context)
            return ("NOT (\(sql))", arguments)
        case .server:
            return ("0", [])  // never reached: `request` sends such queries to Gmail
        case .term(let term):
            return try condition(term, db: db, context: context)
        }
    }

    private static func condition(_ term: SearchTerm, db: Database,
                                  context: Context) throws -> (String, StatementArguments) {
        switch term {
        case .text(let text):
            return try SearchFTS.condition(db: db, text: text)
        case .phrase(let phrase):
            return SearchFTS.phraseCondition(phrase)
        case .from(let value):
            if value.lowercased() == "me" {
                // Sent from this account, or from one of its send-as aliases.
                return (messageExists("""
                    (\(mineSQL("message.fromHeader"))
                     OR (' ' || message.labelIds || ' ') LIKE '% SENT %')
                    """), [])
            }
            // fromDisplay/participants hold display names, so an email
            // query ("from:x@y.com") must also check the raw header.
            // Prefer denorm fromEmail when present; still check headers
            // for threads not yet backfilled.
            let p = foldedPattern(value)
            return ("""
                dm_fold(fromDisplay) LIKE ? ESCAPE '\\' OR dm_fold(participants) LIKE ? ESCAPE '\\'
                OR dm_fold(fromEmail) LIKE ? ESCAPE '\\'
                OR \(messageExists("dm_fold(message.fromHeader) LIKE ? ESCAPE '\\'"))
                """, [p, p, p, p])
        case .to(let value):
            // Gmail's to: covers every recipient field.
            return recipients(["toHeader", "ccHeader", "bccHeader"], value)
        case .cc(let value):
            return recipients(["ccHeader"], value)
        case .bcc(let value):
            return recipients(["bccHeader"], value)
        case .subject(let value):
            return ("dm_fold(subject) LIKE ? ESCAPE '\\'", [foldedPattern(value)])
        case .filename(let value):
            // `filename:pdf` finds the extension too: a contains match.
            return ("""
                EXISTS (SELECT 1 FROM message
                        JOIN attachment ON attachment.messageId = message.id
                        WHERE message.threadId = thread.id
                          AND dm_fold(attachment.filename) LIKE ? ESCAPE '\\')
                """, [foldedPattern(value)])
        case .messageId(let value):
            let bare = value.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            return (messageExists("message.messageIdHeader IN (?, ?)"), [bare, "<\(bare)>"])
        case .label(let name):
            // A label name resolves to Gmail label ids (it can exist on
            // several accounts), compared in Gmail's search spelling so
            // `label:projects-alpha-beta` finds "Projects/Alpha Beta". Gmail
            // matches the full name only: a sublabel's leaf name alone
            // ("alpha-beta") finds nothing. Unknown names fall back to the
            // raw token uppercased (matches nothing unless it is a system id).
            // System ids from `in:inbox`, `is:starred`, `category:` are taken
            // as they are: no user label can stand in for them.
            let wanted = LabelChipSearch.token(name)
            var ids = LabelChipSearch.systemLabelIds.contains(name) ? [] : context.labels
                .filter { LabelChipSearch.token($0.name) == wanted }
                .map(\.gmailLabelId)
            if ids.isEmpty { ids = [name.uppercased()] }
            return labelCondition(ids, starKeepIds: context.starKeepIds) ?? ("0", [])
        case .unread(let unread):
            return ("isUnread = ? OR id IN (\(placeholders(context.keepIds.count)))",
                    StatementArguments([unread]) + StatementArguments(context.keepIds))
        case .location(let location):
            return (locationSQL(location), [])
        case .archived:
            return ("inInbox = 0", [])
        case .snoozed:
            // Snoozed on this Mac: Gmail's API exposes no snooze of its own.
            return ("snoozeUntil IS NOT NULL AND snoozeUntil > ?", [Date()])
        case .muted:
            return ("mutedAt IS NOT NULL", [])
        case .hasAttachment:
            return ("hasAttachment = 1", [])
        case .userLabels:
            // `thread_label` holds user labels only (`ThreadLabels`).
            return ("EXISTS (SELECT 1 FROM thread_label WHERE thread_label.threadId = thread.id)", [])
        case .after(let date):
            return ("lastDate >= ?", [date])
        case .before(let date):
            return ("lastDate < ?", [date])
        }
    }

    private static func messageExists(_ predicate: String) -> String {
        "EXISTS (SELECT 1 FROM message WHERE message.threadId = thread.id AND \(predicate))"
    }

    /// `columns` are fixed names from this file, never user input.
    private static func recipients(_ columns: [String],
                                   _ value: String) -> (String, StatementArguments) {
        if value.lowercased() == "me" {
            let mine = columns.map { mineSQL("message.\($0)") }
            return (messageExists("(\(mine.joined(separator: " OR ")))"), [])
        }
        let like = columns.map { "dm_fold(message.\($0)) LIKE ? ESCAPE '\\'" }
        let p = foldedPattern(value)
        return (messageExists("(\(like.joined(separator: " OR ")))"),
                StatementArguments(Array(repeating: p, count: columns.count)))
    }

    /// `header` (a fixed column) names the message's own account as a whole
    /// address: `cal@x.com` is not `al@x.com`. Separators become spaces.
    private static func mineSQL(_ header: String) -> String {
        var h = "lower(\(header))"
        for sep in ["<", ">", ",", ";", "\""] { h = "replace(\(h), '\(sep)', ' ')" }
        return "instr(' ' || \(h) || ' ', ' ' || lower(message.accountId) || ' ') > 0"
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ",")
    }

    /// The mailbox scope as SQL (fixed text, no arguments).
    static func locationSQL(_ location: SearchQuery.Location) -> String {
        switch location {
        case .standard: return "inTrash = 0 AND inSpam = 0"
        // As the Trash view: partly trashed conversations too.
        case .trash: return TrashedMessages.inTrashViewSQL()
        case .spam: return "inSpam = 1"
        case .anywhere: return "1"
        }
    }

    /// `containsPattern` of the value folded like `dm_fold` folds the column.
    static func foldedPattern(_ value: String) -> String {
        containsPattern(SearchFold.fold(value))
    }

    /// A LIKE pattern (with `ESCAPE '\'`) for "contains `value`": `%`
    /// and `_` in the value are literal characters, as in Gmail's search,
    /// not wildcards (`from:"a_b@example.com"` must not match `axb@…`).
    static func containsPattern(_ value: String) -> String {
        var escaped = ""
        for ch in value {
            if ch == "\\" || ch == "%" || ch == "_" { escaped.append("\\") }
            escaped.append(ch)
        }
        return "%\(escaped)%"
    }

    /// One window of results. Search always ranks by newest message
    /// (`lastDate`), with `id` as the tie-break.
    static func fetch(search: String, db: Database, context: Context,
                      limit: Int) throws -> [MailThread] {
        try request(search: search, db: db, context: context)
            .order(Column("lastDate").desc, Column("id").desc)
            .limit(limit).fetchAll(db)
    }

    /// Threads that have any of `labelIds`, as SQL. Same rules as
    /// `MailStore.filterThreads(_:matchingLabelIds:starKeepIds:)`, which is
    /// App-bound and not in the hostless target: user labels (`Label_*`) use
    /// the `thread_label` junction; system / category labels use the denorm
    /// flags, else `labelIds LIKE`.
    static func labelCondition(_ ids: [String],
                               starKeepIds: [String] = []) -> (String, StatementArguments)? {
        guard !ids.isEmpty else { return nil }
        let user = ids.filter { $0.hasPrefix("Label_") }
        let system = ids.filter { !$0.hasPrefix("Label_") }
        var parts: [String] = []
        var args: [any DatabaseValueConvertible] = []
        if !user.isEmpty {
            let ors = user.map { _ in
                "EXISTS (SELECT 1 FROM thread_label WHERE threadId = thread.id AND labelId = ?)"
            }.joined(separator: " OR ")
            parts.append("(\(ors))")
            args.append(contentsOf: user)
        }
        for s in system {
            switch s {
            case "STARRED":
                if starKeepIds.isEmpty {
                    parts.append("isStarred = 1")
                } else {
                    parts.append("(isStarred = 1 OR id IN (\(placeholders(starKeepIds.count))))")
                    args.append(contentsOf: starKeepIds)
                }
            case "INBOX": parts.append("inInbox = 1")
            // A label filter, not the Trash view: no projected rows here,
            // so only conversations entirely in the trash.
            case "TRASH": parts.append("inTrash = 1")
            case "SENT": parts.append("inSent = 1")
            case "DRAFT": parts.append("inDrafts = 1")
            case "SPAM": parts.append("inSpam = 1")
            case "CATEGORY_PROMOTIONS": parts.append("inPromotions = 1")
            case "CATEGORY_SOCIAL": parts.append("inSocial = 1")
            default:
                parts.append("labelIds LIKE ?")
                args.append("%\(s)%")
            }
        }
        return ("(\(parts.joined(separator: " OR ")))", StatementArguments(args))
    }
}

/// Case and accent folding for the LIKE operators (`from:`, `subject:`,
/// `filename:`…), so `caffe` finds `caffè` as in Gmail. Full-text terms are
/// folded by the FTS tokenizer instead.
enum SearchFold {
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Registers `dm_fold(text)` on this connection when it is missing.
    /// Only then: GRDB traps if replacing a function fails, which SQLite
    /// does while a statement of the connection is running.
    static func install(_ db: Database) {
        guard (try? db.execute(sql: "SELECT dm_fold('')")) == nil else { return }
        db.add(function: DatabaseFunction("dm_fold", argumentCount: 1, pure: true) { values in
            String.fromDatabaseValue(values[0]).map(fold)
        })
    }
}
