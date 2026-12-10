import GRDB
import XCTest

final class ImportanceMarkersTests: XCTestCase {
    private let me = "me@x.com"

    private let alias = "me.alias@example.com"

    private func level(to: String, cc: String = "", unsub: String? = nil,
                       own: Set<String> = ["me@x.com"]) -> PersonalLevel {
        PersonalLevel.of(to: to, cc: cc, listUnsubscribe: unsub, own: own)
    }

    func testOnlyYouIsDoubleArrow() {
        XCTAssertEqual(level(to: "Me <ME@x.com>"), .onlyYou)
        XCTAssertEqual(PersonalLevel.onlyYou.glyph, "»")
    }

    func testYouAndOthersIsSingleArrow() {
        XCTAssertEqual(level(to: "me@x.com, a@y.com"), .group)
        XCTAssertEqual(level(to: "me@x.com", cc: "a@y.com"), .group)
        XCTAssertEqual(PersonalLevel.group.glyph, "›")
    }

    func testMailingListAndBccGetNoArrow() {
        XCTAssertEqual(level(to: "me@x.com", unsub: "<mailto:u@y.com>"), .none)
        XCTAssertEqual(level(to: "undisclosed-recipients:;"), .none)
        XCTAssertEqual(level(to: "list@y.com"), .none)
        XCTAssertNil(PersonalLevel.none.glyph)
    }

    /// Gmail counts its send-as aliases as "you" (DEC-196).
    func testSendAsAliasCountsAsYou() {
        let own: Set<String> = [me, alias]
        XCTAssertEqual(level(to: "Me <ME.Alias@example.com>"), .none, "unknown alias: no level")
        XCTAssertEqual(level(to: "Me <ME.Alias@example.com>", own: own), .onlyYou)
        XCTAssertEqual(level(to: "\(alias), me@x.com", own: own), .onlyYou, "only my own addresses")
        XCTAssertEqual(level(to: alias, cc: "a@y.com", own: own), .group)
        XCTAssertEqual(level(to: alias, unsub: "<mailto:u@y.com>", own: own), .none)
    }

    /// One marker, one text: "Important. Sent only to me".
    func testCombinedMarkerText() {
        XCTAssertEqual(ImportanceMarkers.accessibilityValue(important: true, level: .onlyYou),
                       "Important. Sent only to me")
        XCTAssertEqual(ImportanceMarkers.accessibilityValue(important: false, level: .group),
                       "Not important. Sent to me and others")
        XCTAssertEqual(ImportanceMarkers.accessibilityValue(important: true, level: .none), "Important")
        XCTAssertEqual(ImportanceMarkers.help(important: false, level: .none),
                       ImportanceMarkers.help(important: false))
        XCTAssertTrue(ImportanceMarkers.help(important: true, level: .onlyYou).hasPrefix("Sent only to me. "))
    }

    /// Storing a new alias list recomputes the stored levels of that account
    /// only, and derive then uses it; the same list again changes nothing.
    func testOwnAddressesChangeRecomputesStoredLevels() throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q)
        let other = "other@x.com"
        try q.write { db in
            for account in [me, other] {
                try db.execute(sql: "INSERT INTO account (id, displayName, senderName) VALUES (?, 'P', '')",
                               arguments: [account])
            }
            func add(_ account: String, _ t: String, to: String) throws {
                try db.execute(sql: """
                    INSERT INTO thread (id, accountId, gmailThreadId, subject, snippet, fromDisplay,
                        lastDate, isUnread, isStarred, inInbox, inTrash, labelIds, participants,
                        messageCount, hasAttachment)
                    VALUES (?, ?, ?, 'S', '', 'J', '2026-01-05 00:00:00', 0, 0, 1, 0, 'INBOX', 'J', 1, 0)
                    """, arguments: ["\(account):\(t)", account, t])
                try db.execute(sql: """
                    INSERT INTO message (id, accountId, gmailId, threadId, fromHeader, toHeader,
                        ccHeader, bccHeader, subject, date, snippet, bodyText, messageIdHeader,
                        referencesHeader, labelIds, isUnread, hasAttachment)
                    VALUES (?, ?, ?, ?, 'j@y.com', ?, '', '', 'S', '2026-01-01 00:00:00', '', '',
                        '<i@m>', '', 'INBOX', 0, 0)
                    """, arguments: ["\(account):m\(t)", account, "m\(t)", "\(account):\(t)", to])
            }
            try add(me, "a", to: alias)
            try add(me, "b", to: "\(alias), a@y.com")
            try add(other, "a", to: alias)
        }
        func levels() throws -> [String: Int] {
            try q.read { db in
                try Dictionary(uniqueKeysWithValues: Row.fetchAll(
                    db, sql: "SELECT id, personalLevel FROM thread").map { ($0["id"] as String, $0["personalLevel"] as Int) })
            }
        }
        XCTAssertEqual(try levels()["\(me):a"], 0)

        let changed = try q.write { db in try OwnAddresses.replace(db, accountId: self.me, with: [self.me, "ME.alias@example.com"]) }
        XCTAssertTrue(changed)
        var l = try levels()
        XCTAssertEqual(l["\(me):a"], PersonalLevel.onlyYou.rawValue)
        XCTAssertEqual(l["\(me):b"], PersonalLevel.group.rawValue)
        XCTAssertEqual(l["\(other):a"], 0, "another account's mail to that address is not its own")
        XCTAssertFalse(try q.write { db in try OwnAddresses.replace(db, accountId: self.me, with: [self.alias, self.me]) })

        // Derive reads the stored addresses too.
        try q.write { db in
            try db.execute(sql: "UPDATE thread SET personalLevel = 0")
            try SyncEngine.deriveThreads(db, for: ["\(self.me):a"], accountId: self.me)
        }
        XCTAssertEqual(try levels()["\(me):a"], PersonalLevel.onlyYou.rawValue)

        // An alias removed: its mail loses the level.
        try q.write { db in _ = try OwnAddresses.replace(db, accountId: self.me, with: [self.me]) }
        l = try levels()
        XCTAssertEqual(l["\(me):a"], 0)
        XCTAssertEqual(l["\(me):b"], 0)
    }

    func testMarkerState() {
        XCTAssertEqual(ImportanceMarkers.accessibilityValue(important: true), "Important")
        XCTAssertEqual(ImportanceMarkers.accessibilityValue(important: false), "Not important")
        XCTAssertNotEqual(ImportanceMarkers.help(important: true), ImportanceMarkers.help(important: false))
        XCTAssertTrue(ImportanceMarkers.markersDefault)
        XCTAssertFalse(ImportanceMarkers.indicatorsDefault)
    }

    func testDerivedThreadCarriesPersonalLevelOfNewestInboundMessage() throws {
        func m(_ id: String, to: String, labels: String, daysAgo: Double) -> Message {
            Message(id: "\(me):\(id)", accountId: me, gmailId: id, threadId: "\(me):t1",
                    fromHeader: "J <j@y.com>", toHeader: to, ccHeader: "", bccHeader: "",
                    subject: "S", date: Date(timeIntervalSinceNow: -daysAgo * 86_400),
                    snippet: "", bodyText: "", bodyHTML: nil, messageIdHeader: "",
                    referencesHeader: "", labelIds: labels, isUnread: false, hasAttachment: false)
        }
        let t = try XCTUnwrap(SyncEngine.deriveThread(
            threadKey: "\(me):t1", gmailThreadId: "t1", accountId: me,
            messages: [m("2", to: "j@y.com", labels: "SENT", daysAgo: 0),
                       m("1", to: "me@x.com", labels: "INBOX", daysAgo: 1)], existing: nil))
        XCTAssertEqual(t.personalLevel, PersonalLevel.onlyYou.rawValue)
    }
}
