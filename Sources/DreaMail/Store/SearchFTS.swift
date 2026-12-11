import Foundation
import GRDB

/// Full-text part of the committed-search thread query.
///
/// Extracted from `MailStore.reloadThreads` so hostless unit tests run the
/// production SQL (same pattern as `CategoryHide`).
///
/// The match used to be pulled into Swift as a thread-id array and bound
/// back as `id IN (?, ?, …)`. A short prefix ("a", "re") matches most of a
/// large mailbox, and past SQLITE_MAX_VARIABLE_NUMBER that statement fails —
/// and the reload's `try?` turned the failure into an empty result list.
/// It also round-tripped every id through Swift for nothing. Now the match
/// stays in SQL as a subquery, so there is no bind limit and SQLite can stop
/// once the outer LIMIT is filled.
enum SearchFTS {
    /// Thread ids whose messages match the FTS pattern bound to `?`.
    /// A deleted message of a live conversation does not make it match
    /// (`TrashedMessages`).
    static let matchingThreadIdsSQL = """
        SELECT message.threadId FROM message
        JOIN message_fts ON message_fts.rowid = message.rowid
        JOIN thread AS fts_thread ON fts_thread.id = message.threadId
        WHERE message_fts MATCH ?
          AND \(TrashedMessages.shownSQL(thread: "fts_thread"))
        """

    /// Restrict `query` to threads with a message matching `text`.
    static func filter(_ query: QueryInterfaceRequest<MailThread>,
                       db: Database,
                       text: String) throws -> QueryInterfaceRequest<MailThread> {
        let (sql, arguments) = try condition(db: db, text: text)
        return query.filter(sql: sql, arguments: arguments)
    }

    /// SQL condition: threads with a message holding the exact `phrase`
    /// (Gmail's `"…"` and `+word`): no prefix, no fuzzy expansion. A phrase
    /// with no token (`"--"`) matches nothing: binding its nil pattern would
    /// be `MATCH NULL`, which FTS5 rejects as a syntax error.
    static func phraseCondition(_ phrase: String) -> (String, StatementArguments) {
        guard let pattern = FTS5Pattern(matchingPhrase: phrase) else { return ("0", []) }
        return ("thread.id IN (\(matchingThreadIdsSQL))", [pattern])
    }

    /// SQL condition: threads with a message matching `text`.
    ///
    /// Strict prefix FTS first; fuzzy only when that matches nothing, so typo
    /// expansion never dilutes exact/prefix hits. When neither applies, the
    /// strict pattern stays bound and the filter matches nothing — the same
    /// empty result the old empty id list produced. Text with no token
    /// (`=`, `--`) matches nothing too, without binding NULL: `MATCH NULL`
    /// is an FTS5 syntax error. The index folds case and accents (unicode61
    /// keeps `remove_diacritics` on by default), so `caffe` finds `caffè`,
    /// as in Gmail.
    static func condition(db: Database, text: String) throws -> (String, StatementArguments) {
        guard let strict = FTS5Pattern(matchingAllPrefixesIn: text) else { return ("0", []) }
        var pattern = strict
        // EXISTS stops at the first hit — the cheap way to ask "empty?".
        let strictHits = try Bool.fetchOne(
            db, sql: "SELECT EXISTS (\(matchingThreadIdsSQL))",
            arguments: [strict]) ?? false
        if !strictHits,
           let fuzzy = try FuzzySearch.expandedPattern(db: db, text: text) {
            pattern = fuzzy
        }
        return ("thread.id IN (\(matchingThreadIdsSQL))", [pattern])
    }
}
