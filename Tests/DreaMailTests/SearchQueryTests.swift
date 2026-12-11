import XCTest

/// The parser of Gmail's search syntax
/// (https://support.google.com/mail/answer/7190): one test per operator,
/// then grouping, precedence and negation.
final class SearchQueryTests: XCTestCase {

    private func root(_ raw: String) -> SearchNode { SearchQuery.parse(raw).root }
    private func t(_ term: SearchTerm) -> SearchNode { .term(term) }

    private static func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: y, month: m, day: d))!
    }

    // MARK: - Free text and phrases

    func testPlainWordsAreOneFullTextTerm() {
        XCTAssertEqual(root("quarterly report"), t(.text("quarterly report")))
        XCTAssertEqual(root(""), .all([]))
    }

    func testExactPhraseAndPlus() {
        XCTAssertEqual(root("\"dinner and movie tonight\""), t(.phrase("dinner and movie tonight")))
        XCTAssertEqual(root("+unicorn"), t(.phrase("unicorn")))
        // An unclosed quote runs to the end.
        XCTAssertEqual(root("\"open ended"), t(.phrase("open ended")))
    }

    func testColonInsideWordIsNotOperator() {
        XCTAssertEqual(root("re: meeting 10:30"), t(.text("re: meeting 10:30")))
        XCTAssertEqual(root("e-mail"), t(.text("e-mail")))
    }

    // MARK: - People, subject, files

    func testPeopleOperators() {
        XCTAssertEqual(root("from:alice@example.com"), t(.from("alice@example.com")))
        XCTAssertEqual(root("to:bob@example.com"), t(.to("bob@example.com")))
        XCTAssertEqual(root("cc:john@example.com"), t(.cc("john@example.com")))
        XCTAssertEqual(root("bcc:david@example.com"), t(.bcc("david@example.com")))
        XCTAssertEqual(root("from:me"), t(.from("me")))
    }

    func testQuotedValueKeepsSpacesAndEmptyValueIsDropped() {
        XCTAssertEqual(root("from:\"Alice Smith\" invoice"),
                       .all([t(.text("invoice")), t(.from("Alice Smith"))]))
        XCTAssertEqual(root("from: hello"), t(.text("hello")))
    }

    func testSubjectFilenameMessageId() {
        XCTAssertEqual(root("subject:dinner"), t(.subject("dinner")))
        XCTAssertEqual(root("filename:pdf"), t(.filename("pdf")))
        XCTAssertEqual(root("filename:homework.txt"), t(.filename("homework.txt")))
        XCTAssertEqual(root("rfc822msgid:200503292@example.com"),
                       t(.messageId("200503292@example.com")))
    }

    func testOperatorGroupAppliesToEachTerm() {
        XCTAssertEqual(root("subject:(dinner movie)"),
                       .all([t(.subject("dinner")), t(.subject("movie"))]))
        XCTAssertEqual(root("from:(amy OR david)"),
                       .any([t(.from("amy")), t(.from("david"))]))
        XCTAssertEqual(root("subject:{a b}"), .any([t(.subject("a")), t(.subject("b"))]))
    }

    func testOperatorsAreCaseInsensitive() {
        XCTAssertEqual(root("FROM:bob HAS:ATTACHMENT Label:Work"),
                       .all([t(.from("bob")), t(.hasAttachment), t(.label("Work"))]))
    }

    // MARK: - Labels and system names

    func testLabelOperator() {
        XCTAssertEqual(root("label:work label:\"Deal Flow\""),
                       .all([t(.label("work")), t(.label("Deal Flow"))]))
    }

    func testGmailSystemAliases() {
        XCTAssertEqual(root("label:unread"), t(.unread(true)))
        XCTAssertEqual(root("label:read"), t(.unread(false)))
        XCTAssertEqual(root("label:starred"), t(.label("STARRED")))
        XCTAssertEqual(root("label:inbox"), t(.label("INBOX")))
        XCTAssertEqual(root("label:important"), t(.label("IMPORTANT")))
        XCTAssertEqual(root("label:sent"), t(.label("SENT")))
        XCTAssertEqual(root("in:drafts"), t(.label("DRAFT")))
        XCTAssertEqual(root("label:trash"), t(.location(.trash)))
        XCTAssertEqual(root("label:spam"), t(.location(.spam)))
        XCTAssertEqual(root("is:starred"), t(.label("STARRED")))
        XCTAssertEqual(root("IS:IMPORTANT"), t(.label("IMPORTANT")))
        XCTAssertEqual(root("is:muted"), t(.muted))
        XCTAssertEqual(root("in:snoozed"), t(.snoozed))
        XCTAssertEqual(root("in:archive"), t(.archived))
        XCTAssertEqual(root("in:anywhere"), t(.location(.anywhere)))
        // `in:` takes a user label too.
        XCTAssertEqual(root("in:Work"), t(.label("Work")))
        // `archive` and `anywhere` are `in:` names only.
        XCTAssertEqual(root("label:archive"), t(.label("archive")))
    }

    func testCategories() {
        XCTAssertEqual(root("category:Updates category:primary"),
                       .all([t(.label("CATEGORY_UPDATES")), t(.label("CATEGORY_PERSONAL"))]))
        // No API label for these: Gmail answers.
        XCTAssertTrue(SearchQuery.parse("category:purchases").needsServer)
        XCTAssertTrue(SearchQuery.parse("category:reservations").needsServer)
    }

    func testHasOperators() {
        XCTAssertEqual(root("has:attachment tax"), .all([t(.text("tax")), t(.hasAttachment)]))
        XCTAssertEqual(root("has:userlabels"), t(.userLabels))
        XCTAssertEqual(root("has:nouserlabels"), .not(t(.userLabels)))
        for gmailOnly in ["has:drive", "has:document", "has:spreadsheet", "has:presentation",
                          "has:youtube", "has:yellow-star", "has:coffee", "is:coffee"] {
            XCTAssertTrue(SearchQuery.parse(gmailOnly).needsServer, gmailOnly)
        }
    }

    // MARK: - State and scope

    func testIsUnreadReadStarred() {
        XCTAssertEqual(SearchQuery.parse("is:unread").unread, true)
        XCTAssertEqual(SearchQuery.parse("is:read").unread, false)
        XCTAssertNil(SearchQuery.parse("hello").unread)
        XCTAssertTrue(SearchQuery.parse("is:starred").starred)
        XCTAssertTrue(SearchQuery.parse("label:starred").starred)
        XCTAssertFalse(SearchQuery.parse("starred").starred)
    }

    func testDefaultLocationExcludesTrashAndSpam() {
        let q = SearchQuery.parse("invoice")
        XCTAssertEqual(q.location, .standard)
        XCTAssertTrue(q.includesLocation(inTrash: false, inSpam: false))
        XCTAssertFalse(q.includesLocation(inTrash: true, inSpam: false))
        XCTAssertFalse(q.includesLocation(inTrash: false, inSpam: true))
    }

    func testLocationOperators() {
        let trash = SearchQuery.parse("in:trash quarterly")
        XCTAssertEqual(trash.location, .trash)
        XCTAssertTrue(trash.includesLocation(inTrash: true, inSpam: false))
        XCTAssertFalse(trash.includesLocation(inTrash: false, inSpam: false))
        XCTAssertEqual(SearchQuery.parse("IN:SPAM").location, .spam)
        XCTAssertEqual(SearchQuery.parse("in:anywhere report").location, .anywhere)
        XCTAssertEqual(SearchQuery.parse("in:trash OR in:spam").location, .anywhere)
        // A negated scope names none: the default exclusion stays.
        XCTAssertEqual(SearchQuery.parse("-in:trash invoice").location, .standard)
    }

    // MARK: - Dates

    func testAbsoluteDates() {
        let q = root("after:2026/07/01 before:2026-07-31 older:07/31/2026 newer:2026/07/02 report")
        XCTAssertEqual(q, .all([t(.text("report")),
                                t(.after(Self.day(2026, 7, 1))), t(.before(Self.day(2026, 7, 31))),
                                t(.before(Self.day(2026, 7, 31))), t(.after(Self.day(2026, 7, 2)))]))
    }

    func testInvalidDateStaysText() {
        XCTAssertEqual(root("after:notadate before:2026/13/40"),
                       t(.text("after:notadate before:2026/13/40")))
        for bad in ["after:2026/02/30", "after:2026/04/31", "after:2026/02/29",
                    "after:2026/00/10", "after:2026/07/00"] {
            XCTAssertEqual(root(bad), t(.text(bad)), bad)
        }
        XCTAssertEqual(root("after:2028/02/29"), t(.after(Self.day(2028, 2, 29))))
    }

    func testRelativeDates() {
        let now = Self.day(2026, 7, 15)
        let cal = Calendar.current
        func parsed(_ s: String) -> SearchNode { SearchQuery.parse(s, now: now).root }
        XCTAssertEqual(parsed("older_than:2d"), t(.before(cal.date(byAdding: .day, value: -2, to: now)!)))
        XCTAssertEqual(parsed("newer_than:3m"), t(.after(cal.date(byAdding: .month, value: -3, to: now)!)))
        XCTAssertEqual(parsed("older_than:1y"), t(.before(cal.date(byAdding: .year, value: -1, to: now)!)))
        XCTAssertEqual(parsed("newer_than:2w"), t(.text("newer_than:2w")))
        XCTAssertEqual(parsed("older_than:xd"), t(.text("older_than:xd")))
    }

    // MARK: - Gmail-only operators

    func testOperatorsLocalDataCannotAnswerNeedGmail() {
        for gmailOnly in ["larger:10M", "smaller:1m", "size:1000000", "list:info@example.com",
                          "deliveredto:me@example.com", "header:X-Foo:bar",
                          "holiday AROUND 10 vacation", "\"secret AROUND 25 birthday\"",
                          "invoice (from:amy OR larger:5M)", "-list:news@example.com"] {
            XCTAssertTrue(SearchQuery.parse(gmailOnly).needsServer, gmailOnly)
        }
        for local in ["from:amy", "\"around the world\"", "around 10 vacation", "label:work"] {
            XCTAssertFalse(SearchQuery.parse(local).needsServer, local)
        }
    }

    // MARK: - Boolean structure

    func testOrAndBraces() {
        XCTAssertEqual(root("from:amy OR from:david"), .any([t(.from("amy")), t(.from("david"))]))
        XCTAssertEqual(root("{from:amy from:david}"), .any([t(.from("amy")), t(.from("david"))]))
        XCTAssertEqual(root("from:amy AND to:david"), .all([t(.from("amy")), t(.to("david"))]))
        // Lower-case "or" is a word, as in Gmail.
        XCTAssertEqual(root("this or that"), t(.text("this or that")))
    }

    func testOrBindsTighterThanImplicitAnd() {
        XCTAssertEqual(root("a b OR c"),
                       .all([t(.text("a")), .any([t(.text("b")), t(.text("c"))])]))
        XCTAssertEqual(root("from:x OR from:y subject:z"),
                       .all([.any([t(.from("x")), t(.from("y"))]), t(.subject("z"))]))
    }

    func testParenthesesGroup() {
        XCTAssertEqual(root("(a OR b) (c OR d)"),
                       .all([.any([t(.text("a")), t(.text("b"))]),
                             .any([t(.text("c")), t(.text("d"))])]))
        XCTAssertEqual(root("(from:amy is:unread) OR has:attachment"),
                       .any([.all([t(.from("amy")), t(.unread(true))]), t(.hasAttachment)]))
    }

    func testNegation() {
        XCTAssertEqual(root("dinner -movie"), .all([t(.text("dinner")), .not(t(.text("movie")))]))
        XCTAssertEqual(root("-from:amy"), .not(t(.from("amy"))))
        XCTAssertEqual(root("-(a OR b)"), .not(.any([t(.text("a")), t(.text("b"))])))
        XCTAssertEqual(root("-\"exact words\""), .not(t(.phrase("exact words"))))
        // A lone "-" is a word.
        XCTAssertEqual(root("a - b"), t(.text("a - b")))
    }

    func testMalformedInputNeverTraps() {
        for raw in ["(", ")", "((a", "a))", "{", "}", "OR", "AND", "a OR", "OR b", "-", "+",
                    "-(", "from:(", "subject:()", "\"", "\"\"", "(((((((((("] {
            _ = SearchQuery.parse(raw)
        }
        // Pasted deep nesting: bounded, no stack overflow.
        let deep = String(repeating: "(", count: 20_000) + "a" + String(repeating: ")", count: 20_000)
        XCTAssertEqual(root(deep), t(.text("a")))
        XCTAssertEqual(root(String(repeating: "-", count: 20_001) + "a"), .not(t(.text("a"))))
        XCTAssertEqual(root("--a"), t(.text("a")))
        _ = root(String(repeating: "{", count: 20_000))
        XCTAssertEqual(root("(a b"), t(.text("a b")))
        XCTAssertEqual(root("a) b"), t(.text("a b")))
    }

    func testTokenizeKeepsQuotedOperatorValueTogether() {
        XCTAssertEqual(SearchQuery.tokenize("from:\"John Doe\" (x)"),
                       [.word("from:\"John Doe\""), .open, .word("x"), .close])
    }
}
