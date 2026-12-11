import XCTest
import GRDB

/// `SearchThreadQuery` is the committed-search thread query that
/// `MailStore.reloadThreads` runs. These tests execute the production SQL
/// against a migrated in-memory database, one operator at a time.
final class SearchThreadQueryTests: XCTestCase {

    // MARK: - Fixtures

    static let account = "a@x.com"
    static let otherAccount = "b@y.com"

    private func makeDB() throws -> DatabaseQueue {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        try q.write { db in
            for id in [Self.account, Self.otherAccount] {
                try Account(id: id, displayName: "A", historyId: nil,
                            lastSyncAt: nil, senderName: "").insert(db)
            }
        }
        return q
    }

    private static func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    /// One message of a seeded thread.
    struct Msg {
        var from = "Fred <fred@x.com>"
        var to = "me@x.com"
        var cc = ""
        var bcc = ""
        var date: Date = SearchThreadQueryTests.day(2026, 7, 10)
        var messageId: String?
        var attachments: [String] = []
    }

    /// Insert a thread and its messages. `lastDate` is the newest message.
    @discardableResult
    private func seed(_ db: Database, _ id: String,
                      account: String = SearchThreadQueryTests.account,
                      subject: String = "Hello",
                      fromDisplay: String = "Fred",
                      fromEmail: String = "fred@x.com",
                      labelIds: String = "INBOX",
                      userLabels: [String] = [],
                      isUnread: Bool = false,
                      hasAttachment: Bool = false,
                      inDrafts: Bool = false,
                      snoozeUntil: Date? = nil,
                      messages: [Msg] = [Msg()],
                      edit: (inout MailThread) -> Void = { _ in }) throws -> MailThread {
        let prefix = account == Self.account ? "a" : "b"
        let lastDate = messages.map(\.date).max() ?? Date()
        var t = MailThread(
            id: "\(prefix):\(id)", accountId: account, gmailThreadId: id,
            subject: subject, snippet: "sn", fromDisplay: fromDisplay,
            lastDate: lastDate, isUnread: isUnread, isStarred: false,
            inInbox: false, inTrash: false,
            labelIds: labelIds, snoozeUntil: snoozeUntil, participants: fromDisplay,
            messageCount: messages.count, hasAttachment: hasAttachment,
            reminderAt: nil)
        t.syncFlagsFromLabelIds()
        t.inTrash = t.labels.contains("TRASH")
        t.inDrafts = inDrafts
        t.fromEmail = fromEmail
        edit(&t)
        try t.insert(db)
        for (i, m) in messages.enumerated() {
            let mid = "\(t.id):m\(i)"
            try Message(
                id: mid, accountId: account, gmailId: "\(id)m\(i)",
                threadId: t.id, fromHeader: m.from, toHeader: m.to,
                ccHeader: m.cc, bccHeader: m.bcc, subject: subject, date: m.date,
                snippet: "sn", bodyText: "body", bodyHTML: nil,
                messageIdHeader: m.messageId ?? "<\(id)-\(i)@x>", referencesHeader: "",
                labelIds: labelIds, isUnread: isUnread,
                hasAttachment: !m.attachments.isEmpty).insert(db)
            for name in m.attachments {
                let row = AttachmentRow(
                    id: nil, messageId: mid, gmailAttachmentId: "att-\(name)",
                    filename: name, mimeType: "application/octet-stream", size: 10)
                try row.insert(db)
            }
        }
        for label in userLabels {
            try ThreadLabel(threadId: t.id, labelId: label).insert(db)
        }
        return t
    }

    private func ids(_ db: Database, _ search: String,
                     _ context: SearchThreadQuery.Context = .init(),
                     limit: Int = 500) throws -> [String] {
        try SearchThreadQuery.fetch(search: search, db: db, context: context,
                                    limit: limit).map(\.id)
    }

    private func label(_ name: String, _ gmailId: String,
                       account: String = SearchThreadQueryTests.account) -> LabelRow {
        LabelRow(id: "\(account):\(gmailId)", accountId: account,
                 gmailLabelId: gmailId, name: name, type: "user", color: nil)
    }

    // MARK: - Text and scope

    func testTextMatchesSubjectAndHidesTrashAndSpam() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "t1", subject: "Invoice from Acme")
            try seed(db, "t2", subject: "Invoice reminder", labelIds: "TRASH")
            try seed(db, "t3", subject: "Invoice offer", labelIds: "SPAM")
            try seed(db, "t4", subject: "Lunch plans")
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "invoice"), ["a:t1"])
            XCTAssertEqual(try ids(db, "invoice in:trash"), ["a:t2"])
            XCTAssertEqual(try ids(db, "invoice in:spam"), ["a:t3"])
            XCTAssertEqual(try ids(db, "invoice in:anywhere").sorted(),
                           ["a:t1", "a:t2", "a:t3"])
            XCTAssertEqual(try ids(db, "zzqqxx"), [])
            // No token at all: nothing matches, and no `MATCH NULL` error.
            XCTAssertEqual(try ids(db, "="), [])
            XCTAssertEqual(try ids(db, "\"--\""), [])
            XCTAssertEqual(try ids(db, "+;"), [])
            XCTAssertEqual(try ids(db, "invoice OR ="), ["a:t1"])
        }
    }

    /// An operator the parser does not know stays plain text: the words go
    /// to full-text search, they are never dropped.
    func testUnknownOperatorIsPlainText() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "t1", subject: "foo bar files")
            try seed(db, "t2", subject: "Lunch plans")
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "foo:bar"), ["a:t1"])
        }
    }

    /// An operator the local data cannot answer (`larger:`, no size is
    /// stored) lists exactly what Gmail's search returned, never a local
    /// guess, inside the default trash/spam scope.
    func testGmailOnlyQueryListsGmailResults() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "big", subject: "larger 5M files")
            try seed(db, "other", subject: "Lunch")
            try seed(db, "trashed", subject: "Old", labelIds: "TRASH")
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "larger:5M"), [], "nothing before Gmail answers")
            let gmail = SearchThreadQuery.Context(serverThreadIds: ["a:other", "a:trashed"])
            XCTAssertEqual(try ids(db, "larger:5M", gmail), ["a:other"])
            XCTAssertEqual(try ids(db, "larger:5M in:anywhere", gmail).sorted(),
                           ["a:other", "a:trashed"])
            // A local query ignores the Gmail list.
            XCTAssertEqual(try ids(db, "lunch", gmail), ["a:other"])
        }
    }

    // MARK: - Boolean structure

    func testOrNotAndParentheses() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "amy", subject: "Dinner", fromDisplay: "Amy", fromEmail: "amy@x.com",
                     messages: [Msg(from: "Amy <amy@x.com>")])
            try seed(db, "david", subject: "Movie", fromDisplay: "David", fromEmail: "david@x.com",
                     messages: [Msg(from: "David <david@x.com>")])
            try seed(db, "carl", subject: "Dinner movie", fromDisplay: "Carl", fromEmail: "carl@x.com",
                     messages: [Msg(from: "Carl <carl@x.com>")])
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "from:amy OR from:david").sorted(), ["a:amy", "a:david"])
            XCTAssertEqual(try ids(db, "{from:amy from:david}").sorted(), ["a:amy", "a:david"])
            XCTAssertEqual(try ids(db, "dinner -movie"), ["a:amy"])
            XCTAssertEqual(try ids(db, "-from:amy").sorted(), ["a:carl", "a:david"])
            // OR binds tighter: dinner AND (amy OR carl).
            XCTAssertEqual(try ids(db, "dinner from:amy OR from:carl").sorted(), ["a:amy", "a:carl"])
            XCTAssertEqual(try ids(db, "(from:amy OR from:david) -subject:dinner"), ["a:david"])
            XCTAssertEqual(try ids(db, "subject:(dinner movie)"), ["a:carl"])
            XCTAssertEqual(try ids(db, "-(dinner OR movie)"), [])
        }
    }

    func testExactPhrase() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "t1", subject: "Dinner and movie tonight")
            try seed(db, "t2", subject: "Movie and dinner")
            try seed(db, "t3", subject: "Unicorns")
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "\"dinner and movie\""), ["a:t1"])
            XCTAssertEqual(try ids(db, "dinner movie").sorted(), ["a:t1", "a:t2"])
            // `+word`: that word, no prefix match.
            XCTAssertEqual(try ids(db, "unicorn"), ["a:t3"])
            XCTAssertEqual(try ids(db, "+unicorn"), [])
            XCTAssertEqual(try ids(db, "+unicorns"), ["a:t3"])
        }
    }

    // MARK: - Accent folding

    func testAccentInsensitiveMatching() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "t1", subject: "Caffè al bar", fromDisplay: "José Núñez",
                     fromEmail: "jose@x.com", messages: [Msg(from: "José Núñez <jose@x.com>",
                                                             attachments: ["Menù.pdf"])])
            try seed(db, "t2", subject: "Tea time")
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "caffe"), ["a:t1"])
            XCTAssertEqual(try ids(db, "CAFFÈ"), ["a:t1"])
            XCTAssertEqual(try ids(db, "subject:caffe"), ["a:t1"])
            XCTAssertEqual(try ids(db, "subject:CAFFÈ"), ["a:t1"])
            XCTAssertEqual(try ids(db, "from:\"jose nunez\""), ["a:t1"])
            XCTAssertEqual(try ids(db, "filename:menu"), ["a:t1"])
            XCTAssertEqual(try ids(db, "\"caffe al\""), ["a:t1"])
        }
    }

    // MARK: - People and files

    func testCcBccAndMe() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "cc", messages: [Msg(cc: "Dan <dan@corp.com>")])
            try seed(db, "bcc", messages: [Msg(bcc: "dan@corp.com")])
            try seed(db, "mine", messages: [Msg(from: "Me <A@X.com>", to: "eve@corp.com")])
            try seed(db, "tome", messages: [Msg(to: "Me <a@x.com>")])
            // "ca@x.com" holds "a@x.com" but is someone else.
            try seed(db, "other", messages: [Msg(from: "Ca <ca@x.com>", to: "ca@x.com, b@y.com")])
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "cc:dan"), ["a:cc"])
            XCTAssertEqual(try ids(db, "bcc:dan"), ["a:bcc"])
            XCTAssertEqual(try ids(db, "from:me"), ["a:mine"])
            XCTAssertEqual(try ids(db, "to:me"), ["a:tome"])
        }
    }

    func testFilenameAndMessageId() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "pdf", messages: [Msg(messageId: "<200503292@example.com>",
                                               attachments: ["report.pdf"])])
            try seed(db, "txt", messages: [Msg(attachments: ["homework.txt"])])
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "filename:pdf"), ["a:pdf"])
            XCTAssertEqual(try ids(db, "filename:homework.txt"), ["a:txt"])
            XCTAssertEqual(try ids(db, "rfc822msgid:200503292@example.com"), ["a:pdf"])
            XCTAssertEqual(try ids(db, "rfc822msgid:<200503292@example.com>"), ["a:pdf"])
            XCTAssertEqual(try ids(db, "rfc822msgid:200503292"), [])
        }
    }

    // MARK: - State, scope and labels

    func testStateOperators() throws {
        let q = try makeDB()
        let future = Date().addingTimeInterval(86400)
        try q.write { db in
            try seed(db, "inbox", labelIds: "INBOX", userLabels: ["Label_1"])
            try seed(db, "archived", labelIds: "", isUnread: true)
            try seed(db, "muted", labelIds: "") { $0.mutedAt = Date() }
            try seed(db, "snoozed", labelIds: "", snoozeUntil: future)
            try seed(db, "trashed", labelIds: "TRASH")
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "in:archive").sorted(), ["a:archived", "a:muted", "a:snoozed"])
            XCTAssertEqual(try ids(db, "is:muted"), ["a:muted"])
            XCTAssertEqual(try ids(db, "in:snoozed"), ["a:snoozed"])
            XCTAssertEqual(try ids(db, "label:unread"), ["a:archived"])
            XCTAssertEqual(try ids(db, "label:inbox"), ["a:inbox"])
            XCTAssertEqual(try ids(db, "has:userlabels"), ["a:inbox"])
            XCTAssertEqual(try ids(db, "has:nouserlabels").sorted(),
                           ["a:archived", "a:muted", "a:snoozed"])
            XCTAssertEqual(try ids(db, "label:trash"), ["a:trashed"])
            XCTAssertEqual(try ids(db, "-in:trash label:inbox"), ["a:inbox"])
            XCTAssertEqual(try ids(db, "in:inbox OR in:trash").sorted(), ["a:inbox", "a:trashed"])
        }
    }

    func testRelativeDates() throws {
        let q = try makeDB()
        let now = Date()
        try q.write { db in
            try seed(db, "recent", messages: [Msg(date: now.addingTimeInterval(-86400))])
            try seed(db, "old", messages: [Msg(date: now.addingTimeInterval(-400 * 86400))])
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "newer_than:2d"), ["a:recent"])
            XCTAssertEqual(try ids(db, "older_than:1y"), ["a:old"])
            XCTAssertEqual(try ids(db, "older_than:1m"), ["a:old"])
            XCTAssertEqual(try ids(db, "newer_than:2y").sorted(), ["a:old", "a:recent"])
        }
    }

    // MARK: - Trust boundary

    /// The search text is user input: every value is bound, never spliced
    /// into the SQL. Classic injections match nothing and change nothing.
    func testSQLInjectionAttemptsAreInert() throws {
        let q = try makeDB()
        try q.write { db in
            _ = try seed(db, "t1", subject: "Hello")
        }
        // Operator values: bound as LIKE / IN arguments, so they find nothing.
        let operatorAttacks = [
            "from:\"x' OR 1=1 --\"", "label:\"a') OR ('1'='1\"", "rfc822msgid:\"x' OR '1'='1\"",
            "filename:\"%' OR 1=1 --\"", "cc:\"x%' --\"", "subject:\"'); DROP TABLE thread; --\"",
            "subject:(a' OR 'b) OR from:\"';--\"", "to:\"\\\" OR \"\"=\"",
        ]
        // Free text and structure: FTS patterns and groups, never SQL.
        let textAttacks = [
            "subject:'; DROP TABLE thread; --", "\") OR 1=1 --", "x' UNION SELECT * FROM account --",
            "-(\"; DELETE FROM message; --\")", "a)) OR ((1=1", "label:x') --",
        ]
        try q.read { db in
            for attack in operatorAttacks {
                XCTAssertEqual(try ids(db, attack), [], attack)
            }
            for attack in textAttacks {
                XCTAssertNoThrow(try ids(db, attack), attack)
            }
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM thread"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM message"), 1)
        }
    }

    func testAccountScope() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "t1", subject: "Invoice one")
            try seed(db, "t2", account: Self.otherAccount, subject: "Invoice two")
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "invoice").sorted(), ["a:t1", "b:t2"])
            XCTAssertEqual(try ids(db, "invoice", .init(accountId: Self.otherAccount)),
                           ["b:t2"])
        }
    }

    func testOrderIsNewestFirstWithIdTieBreakAndLimit() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "t1", subject: "Report", messages: [Msg(date: Self.day(2026, 7, 1))])
            try seed(db, "t2", subject: "Report", messages: [Msg(date: Self.day(2026, 7, 3))])
            try seed(db, "t3", subject: "Report", messages: [Msg(date: Self.day(2026, 7, 3))])
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "report"), ["a:t3", "a:t2", "a:t1"])
            XCTAssertEqual(try ids(db, "report", limit: 2), ["a:t3", "a:t2"])
        }
    }

    // MARK: - People and subject

    func testFromMatchesDisplayNameEmailAndOlderMessageHeader() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "t1", fromDisplay: "Alice Smith", fromEmail: "alice@corp.com",
                     messages: [Msg(from: "Alice Smith <alice@corp.com>")])
            // Newest sender is Bob; Carol wrote an older message.
            try seed(db, "t2", fromDisplay: "Bob", fromEmail: "bob@corp.com",
                     messages: [Msg(from: "Carol <carol@corp.com>", date: Self.day(2026, 7, 1)),
                                Msg(from: "Bob <bob@corp.com>", date: Self.day(2026, 7, 2))])
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "from:alice"), ["a:t1"])
            XCTAssertEqual(try ids(db, "from:\"alice smith\""), ["a:t1"])
            XCTAssertEqual(try ids(db, "from:alice@corp.com"), ["a:t1"])
            XCTAssertEqual(try ids(db, "from:carol@corp.com"), ["a:t2"])
            XCTAssertEqual(try ids(db, "from:nobody"), [])
        }
    }

    /// `_` and `%` are literal characters, not LIKE wildcards: the search
    /// "Find emails from" commits for `a_b@example.com` lists only that sender.
    func testFromToAndSubjectTreatLikeWildcardsAsLiterals() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "t1", fromDisplay: "A B", fromEmail: "a_b@example.com",
                     messages: [Msg(from: "A B <a_b@example.com>", to: "c%d@example.com")])
            try seed(db, "t2", subject: "100% done", fromDisplay: "A X", fromEmail: "axb@example.com",
                     messages: [Msg(from: "A X <axb@example.com>", to: "cxd@example.com")])
            try seed(db, "t3", subject: "a\\b", fromDisplay: "Star", fromEmail: "a*b@example.com",
                     messages: [Msg(from: "Star <a*b@example.com>")])
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, SenderSearch.query("a_b@example.com")), ["a:t1"])
            XCTAssertEqual(try ids(db, SenderSearch.query("a*b@example.com")), ["a:t3"])
            XCTAssertEqual(try ids(db, "from:%"), [])
            XCTAssertEqual(try ids(db, "to:c%d@example.com"), ["a:t1"])
            XCTAssertEqual(try ids(db, "subject:\"100%\""), ["a:t2"])
            XCTAssertEqual(try ids(db, "subject:0_"), [])
            XCTAssertEqual(try ids(db, "subject:a\\b"), ["a:t3"], "a backslash is literal too")
        }
    }

    func testToMatchesToCcAndBcc() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "t1", messages: [Msg(to: "dan@corp.com")])
            try seed(db, "t2", messages: [Msg(cc: "Dan <dan@corp.com>")])
            try seed(db, "t3", messages: [Msg(bcc: "dan@corp.com")])
            try seed(db, "t4", messages: [Msg(to: "erin@corp.com")])
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "to:dan").sorted(), ["a:t1", "a:t2", "a:t3"])
        }
    }

    func testSubjectOperator() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "t1", subject: "Q3 numbers final")
            try seed(db, "t2", subject: "Lunch plans")
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "subject:\"q3 numbers\""), ["a:t1"])
            XCTAssertEqual(try ids(db, "subject:lunch"), ["a:t2"])
        }
    }

    // MARK: - State

    func testUnreadAndReadWithKeepIds() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "t1", isUnread: true)
            try seed(db, "t2", isUnread: false)
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "is:unread"), ["a:t1"])
            XCTAssertEqual(try ids(db, "is:read"), ["a:t2"])
            XCTAssertEqual(try ids(db, "is:unread", .init(keepIds: ["a:t2"])).sorted(),
                           ["a:t1", "a:t2"])
        }
    }

    func testStarredWithStarKeepIds() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "t1", labelIds: "INBOX STARRED")
            try seed(db, "t2")
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "is:starred"), ["a:t1"])
            XCTAssertEqual(try ids(db, "is:starred", .init(starKeepIds: ["a:t2"])).sorted(),
                           ["a:t1", "a:t2"])
        }
    }

    func testHasAttachment() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "t1", hasAttachment: true)
            try seed(db, "t2")
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "has:attachment"), ["a:t1"])
        }
    }

    // MARK: - Dates

    /// Single-message threads: the message date is the thread date.
    func testAfterAndBeforeOnSingleMessageThreads() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "june", messages: [Msg(date: Self.day(2026, 6, 20))])
            try seed(db, "july", messages: [Msg(date: Self.day(2026, 7, 10))])
            try seed(db, "aug", messages: [Msg(date: Self.day(2026, 8, 5))])
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "after:2026/07/01"), ["a:aug", "a:july"])
            XCTAssertEqual(try ids(db, "before:2026/07/01"), ["a:june"])
            XCTAssertEqual(try ids(db, "after:2026/07/01 before:2026/08/01"), ["a:july"])
            // The lower bound is inclusive, the upper bound exclusive.
            XCTAssertEqual(try ids(db, "after:2026/07/10 before:2026/07/11"), ["a:july"])
            XCTAssertEqual(try ids(db, "before:2026/07/10"), ["a:june"])
        }
    }

    // MARK: - Labels

    func testLabelNameResolvesToUserLabelIds() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "t1", userLabels: ["Label_7"])
            try seed(db, "t2", userLabels: ["Label_8"])
            try seed(db, "t3")
        }
        let context = SearchThreadQuery.Context(
            labels: [label("Work", "Label_7"), label("Receipts", "Label_8")])
        try q.read { db in
            XCTAssertEqual(try ids(db, "label:work", context), ["a:t1"])
            XCTAssertEqual(try ids(db, "label:RECEIPTS", context), ["a:t2"])
            // Both labels must be present.
            XCTAssertEqual(try ids(db, "label:work label:receipts", context), [])
        }
    }

    func testUnknownLabelNameFallsBackToSystemLabel() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "t1", labelIds: "INBOX STARRED")
            try seed(db, "t2", labelIds: "SENT")
            try seed(db, "t3", labelIds: "INBOX IMPORTANT")
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "label:starred"), ["a:t1"])
            XCTAssertEqual(try ids(db, "label:starred", .init(starKeepIds: ["a:t2"])).sorted(),
                           ["a:t1", "a:t2"])
            XCTAssertEqual(try ids(db, "label:sent"), ["a:t2"])
            XCTAssertEqual(try ids(db, "label:important"), ["a:t3"])
            XCTAssertEqual(try ids(db, "label:nosuchlabel"), [])
        }
    }

    func testLabelChipQueryFindsNestedSpacedAndNonASCIILabels() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "nested", userLabels: ["Label_1"])
            try seed(db, "parent", userLabels: ["Label_2"])
            try seed(db, "accent", userLabels: ["Label_3"])
            try seed(db, "none")
        }
        let context = SearchThreadQuery.Context(labels: [
            label("Projects/Alpha Beta", "Label_1"),
            label("Projects", "Label_2"),
            label("Città Ñandú", "Label_3"),
        ])
        try q.read { db in
            let chip = { (id: String, name: String) in
                try self.ids(db, LabelChipSearch.query(labelId: id, name: name), context)
            }
            XCTAssertEqual(try chip("Label_1", "Projects/Alpha Beta"), ["a:nested"])
            // The parent's search does not take in its sublabels (Gmail's).
            XCTAssertEqual(try chip("Label_2", "Projects"), ["a:parent"])
            XCTAssertEqual(try chip("Label_3", "Città Ñandú"), ["a:accent"])
            // Typed by hand: any case, and the full name quoted still works.
            XCTAssertEqual(try ids(db, "label:PROJECTS-alpha-BETA", context), ["a:nested"])
            XCTAssertEqual(try ids(db, "label:\"Projects/Alpha Beta\"", context), ["a:nested"])
        }
    }

    func testSystemChipQueries() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "inbox", labelIds: "INBOX")
            try seed(db, "important", labelIds: "IMPORTANT")
            try seed(db, "updates", labelIds: "INBOX CATEGORY_UPDATES")
            try seed(db, "forums", labelIds: "CATEGORY_FORUMS")
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "in:inbox").sorted(), ["a:inbox", "a:updates"])
            XCTAssertEqual(try ids(db, "is:important"), ["a:important"])
            XCTAssertEqual(try ids(db, "category:updates"), ["a:updates"])
            XCTAssertEqual(try ids(db, "category:forums"), ["a:forums"])
            // A user label spelled like a system id does not take its place.
            let shadow = SearchThreadQuery.Context(labels: [label("Important", "Label_5")])
            XCTAssertEqual(try ids(db, "is:important", shadow), ["a:important"])
        }
    }

    // MARK: - Combination

    func testOperatorsCombineWithText() throws {
        let q = try makeDB()
        try q.write { db in
            try seed(db, "t1", subject: "Flight to SFO", fromDisplay: "Carol",
                     isUnread: true, hasAttachment: true)
            try seed(db, "t2", subject: "Flight to JFK", fromDisplay: "Carol")
            try seed(db, "t3", subject: "Flight to SFO", fromDisplay: "Dave",
                     isUnread: true, hasAttachment: true)
        }
        try q.read { db in
            XCTAssertEqual(try ids(db, "from:carol has:attachment is:unread flight sfo"),
                           ["a:t1"])
        }
    }
}
